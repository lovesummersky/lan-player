import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

import 'server_config.dart';
import 'webdav_entry.dart';
import 'webdav_parser.dart';

class WebDavException implements Exception {
  const WebDavException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  @override
  String toString() => message;
}

/// 极简 WebDAV 客户端：只做三件事——列目录、读文件、测连接。
///
/// 没用现成的 webdav_client 包：它对 href 的解析假设太强，群晖 / 威联通 /
/// Alist 的返回格式各不相同，自己按 localName 解析反而更稳。
class WebDavClient {
  WebDavClient(this.config, {http.Client? client})
      : _client = client ?? _buildClient(config);

  final ServerConfig config;
  final http.Client _client;

  static http.Client _buildClient(ServerConfig config) {
    final inner = HttpClient()
      ..connectionTimeout = const Duration(seconds: 12)
      ..idleTimeout = const Duration(seconds: 15);
    if (config.allowInsecureTls) {
      inner.badCertificateCallback = (cert, host, port) => true;
    }
    return IOClient(inner);
  }

  Uri get baseUri => Uri.parse(ServerConfig.normalizeUrl(config.baseUrl));

  /// 服务器根路径，可能是 '' 或 '/dav'。
  ///
  /// 注意：`Uri.path` 返回的是 percent-encoded 形式（中文子路径会变成
  /// `/%E5%89%A7%E9%9B%86`），必须解码后才能和 PROPFIND 里的 href 比对，
  /// 否则 baseUrl 带中文子目录时前缀剥离会失效。
  String get basePath {
    final encoded = baseUri.path;
    if (encoded.isEmpty || encoded == '/') return '';
    return encoded.split('/').map(_decodeSegment).join('/');
  }

  Map<String, String> get authHeaders {
    if (config.username.isEmpty && config.password.isEmpty) {
      return const {};
    }
    final token =
        base64Encode(utf8.encode('${config.username}:${config.password}'));
    return {'Authorization': 'Basic $token'};
  }

  /// 所有请求共用的头。
  ///
  /// 必须显式带 User-Agent：Windows IIS 的 WebDAV 会拒绝 Dart 默认 UA，
  /// 直接回 404，界面上看着像「路径不存在」，实际是 UA 被拦。
  Map<String, String> get _commonHeaders => {
        ...authHeaders,
        'User-Agent': 'LANPlayer/1.0 (WebDAV Client)',
      };

  /// mpv 拉流时带的头（部分 NAS 会按 User-Agent 拒绝请求）
  Map<String, String> get playbackHeaders => {
        ..._commonHeaders,
        'User-Agent': 'VLC/3.0.20 LibVLC/3.0.20',
      };

  /// 相对路径（/电影/a.mkv）→ 完整可访问 URL（逐段编码，中文/空格/# 都安全）
  String urlForPath(String path) {
    final base = basePath.isEmpty ? '' : encodePath(basePath);
    final rel = encodePath(path.isEmpty ? '/' : path);
    return '${baseUri.origin}$base$rel';
  }

  String _decodeSegment(String segment) {
    try {
      return Uri.decodeComponent(segment);
    } catch (_) {
      return segment;
    }
  }

  /// PROPFIND 列目录
  Future<List<WebDavEntry>> list(String path) async {
    const body = '''<?xml version="1.0" encoding="utf-8"?>
<d:propfind xmlns:d="DAV:">
  <d:prop>
    <d:displayname/>
    <d:resourcetype/>
    <d:getcontentlength/>
    <d:getlastmodified/>
    <d:getcontenttype/>
  </d:prop>
</d:propfind>''';

    final response = await _request('PROPFIND', path, depth: '1', body: body);
    if (response.statusCode != 207 && response.statusCode != 200) {
      throw _httpError(response.statusCode);
    }

    final List<WebDavEntry> entries;
    try {
      entries = parseMultiStatus(
        response.body,
        currentPath: path,
        basePath: basePath,
      );
    } on FormatException {
      throw const WebDavException('服务器返回的不是 WebDAV 响应，确认地址指向 WebDAV 根目录');
    }

    entries.sort((a, b) {
      if (a.isDirectory != b.isDirectory) return a.isDirectory ? -1 : 1;
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
    return entries;
  }

  /// 测连接：先 PROPFIND Depth 0 确认对面真是 WebDAV，再列一次根目录，
  /// 返回一句人能看懂的结果（连上了、里面有什么）。
  Future<String> testConnection() async {
    const body = '<?xml version="1.0"?><d:propfind xmlns:d="DAV:">'
        '<d:prop><d:resourcetype/></d:prop></d:propfind>';
    final response = await _request('PROPFIND', '/', depth: '0', body: body);
    if (response.statusCode != 207 && response.statusCode != 200) {
      throw _httpError(response.statusCode);
    }

    // 能握手但列不出东西，通常说明 baseUrl 指到了子目录或根目录为空，
    // 这种情况不该算「连不上」，但要说清楚，否则用户以为是密码问题。
    try {
      final entries = await list('/');
      final dirs = entries.where((e) => e.isDirectory).length;
      final files = entries.length - dirs;
      return '连接成功：根目录 ${entries.length} 项（$dirs 个文件夹 / $files 个文件）';
    } on WebDavException {
      rethrow;
    } catch (_) {
      return '连接成功，WebDAV 可用';
    }
  }

  /// 读整个文件（只用于字幕这类小文件）
  Future<List<int>> readFile(String path) async {
    final response = await _request('GET', path);
    if (response.statusCode != 200) throw _httpError(response.statusCode);
    return response.bodyBytes;
  }

  /// 只取文件的一段（杜比视界配置、容器头信息这类「瞄一眼就够」的活）。
  ///
  /// 这里必须防两手：
  /// 1. 服务器不认 `Range` 时会直接回 200 + 整个文件，一部 4K 片子几十 GB，
  ///    照单全收就等于把「探测」变成了「下载」。所以读到 [length] 字节就
  ///    主动断开，连接随之取消。
  /// 2. 服务器收下 Range 却迟迟不发数据（或者一次吐一点点）时，不能让
  ///    调用方永远挂着 —— 用空闲超时兜底，拿到多少算多少。
  Future<List<int>> readRange(
    String path, {
    int start = 0,
    int length = 1 << 20,
  }) =>
      _readSlice(
        path,
        start == 0 ? 'bytes=0-${length - 1}' : 'bytes=$start-${start + length - 1}',
        length,
        // start=0 时服务器忽略 Range 也没关系，回来的正好是文件头
        acceptFullResponse: start == 0,
      );

  /// 读文件最后 [length] 字节（suffix range）。不依赖 content-length，
  /// 服务器没在 PROPFIND 里报 size 时也能用。
  Future<List<int>> readTail(String path, {int length = 4 << 20}) => _readSlice(
        path,
        'bytes=-$length',
        length,
        // 服务器忽略 Range 会从头开始发，对「读文件尾」毫无意义
        acceptFullResponse: false,
      );

  Future<List<int>> _readSlice(
    String path,
    String range,
    int length, {
    required bool acceptFullResponse,
  }) async {
    final request = http.Request('GET', Uri.parse(urlForPath(path)));
    request.headers.addAll(_commonHeaders);
    request.headers['Range'] = range;

    final streamed = await _send(request);
    final code = streamed.statusCode;
    if (code != 200 && code != 206) {
      await streamed.stream.drain<void>();
      throw _httpError(code);
    }

    if (code == 200 && !acceptFullResponse) {
      // 服务器无视了 Range，把整个文件的开头推过来了。这里不能 drain
      // （那就是真下载了），直接取消订阅，连接跟着关掉。
      await streamed.stream.listen(null).cancel();
      return const <int>[];
    }

    final builder = BytesBuilder(copy: false);
    try {
      await for (final chunk in streamed.stream.timeout(_idleTimeout)) {
        builder.add(chunk);
        if (builder.length >= length) break;
      }
    } on TimeoutException {
      // 服务器卡住了：已经拿到的部分照样返回，别把探测挂死
    }
    final bytes = builder.takeBytes();
    return bytes.length > length ? bytes.sublist(0, length) : bytes;
  }

  /// 单次读流的最长空闲时间
  static const Duration _idleTimeout = Duration(seconds: 15);

  Future<http.Response> _request(
    String method,
    String path, {
    String? depth,
    String? body,
  }) async {
    var uri = Uri.parse(urlForPath(path));
    var hops = 0;

    while (true) {
      final request = http.Request(method, uri);
      request.headers.addAll(_commonHeaders);
      if (depth != null) request.headers['Depth'] = depth;
      if (body != null) {
        request.headers['Content-Type'] = 'application/xml; charset=utf-8';
        request.bodyBytes = utf8.encode(body);
      }
      // 关掉自动重定向：http 包跟随 301 时会把 PROPFIND 降级成 GET，
      // 拿回一个 HTML 200，最后报「不是 WebDAV 响应」——把真正的原因盖掉了。
      // 群晖从 http 跳到 https 就是这种表现，必须自己判断。
      request.followRedirects = false;

      final streamed = await _send(request);
      final code = streamed.statusCode;
      final location = streamed.headers['location'];

      if (_isRedirect(code)) {
        final next = location == null ? null : uri.resolve(location);
        final sameOrigin = next != null &&
            next.scheme == uri.scheme &&
            next.host == uri.host &&
            next.port == uri.port;

        // 只跟随同源的规范化跳转（目录补尾斜杠这种）。
        // 跨协议 / 跨主机一律不跟：http→https 跟过去会撞证书，
        // 跳登录页跟过去会拿回 HTML，最后都变成一个看不懂的错。
        if (sameOrigin && hops < 3) {
          hops++;
          await streamed.stream.drain<void>();
          uri = next;
          continue;
        }

        throw WebDavException(
          '服务器把请求重定向到了 ${next?.toString() ?? '未知地址'}（HTTP $code）。\n'
          '这不是 WebDAV 的正常行为，通常是协议或端口写错了'
          '（比如 NAS 只开了 https，你却填了 http）。\n'
          '请直接把地址改成上面那个再试。',
          statusCode: code,
        );
      }

      return http.Response.fromStream(streamed);
    }
  }

  bool _isRedirect(int code) =>
      code == 301 || code == 302 || code == 303 || code == 307 || code == 308;

  Future<http.StreamedResponse> _send(http.BaseRequest request) async {
    try {
      return await _client.send(request).timeout(const Duration(seconds: 20));
    } on HandshakeException {
      throw const WebDavException(
        'HTTPS 证书校验失败。群晖 / 威联通默认用自签名证书，'
        '把下面的「允许自签名 HTTPS 证书」打开再试；或者改用 http 端口。',
      );
    } on SocketException catch (e) {
      throw WebDavException(_socketHint(e, request.url));
    } on TimeoutException {
      throw WebDavException(
        '连接超时：${request.url.host}:${request.url.port} 没有响应。\n'
        '要么不在同一局域网，要么端口被防火墙拦了。',
      );
    } on http.ClientException catch (e) {
      throw WebDavException('请求失败：${e.message}');
    }
  }

  /// 给测试用的入口：各平台 errno 不一样（macOS/iOS 是 BSD 的 61，Linux 是 111，
  /// Windows 是 10061），构造一个 SocketException 就能验证各分支的文案。
  static String describeSocketError(SocketException e, Uri uri) =>
      _socketHint(e, uri);

  /// 把 SocketException 翻译成「下一步该改什么」
  static String _socketHint(SocketException e, Uri uri) {
    final target = '${uri.host}:${uri.port}';
    final msg = e.message;

    if (msg.contains('Failed host lookup') || msg.contains('nodename')) {
      return '找不到主机 $target。\n'
          '如果填的是 nas.local 这类主机名，换成 IP 地址（在路由器后台能看到）。';
    }

    // Linux/Android 用 errno，macOS/iOS 是 BSD 的 errno（数值不一样！），
    // Windows 用 WSA 错误码。漏掉 BSD 那组，真机上就会甩一句
    // 「Connection refused」给用户，而不是告诉他去查端口。
    final code = e.osError?.errorCode;
    switch (code) {
      case 61: // ECONNREFUSED（macOS / iOS / BSD）
      case 111: // ECONNREFUSED（Linux / Android）
      case 10061: // WSAECONNREFUSED（Windows）
        return '服务器拒绝连接（$target）。\n'
            '① 端口写错了？群晖 / 威联通是 5005(http)、5006(https)，Alist 默认 5244；\n'
            '② NAS 上 WebDAV 服务没启动？群晖要在「套件中心」装 WebDAV Server 并启用；\n'
            '③ 协议写错了？试试把 http 换成 https（或反过来）。';
      case 60: // ETIMEDOUT（macOS / iOS / BSD）
      case 110: // ETIMEDOUT（Linux / Android）
      case 113: // EHOSTUNREACH（Linux / Android）
      case 65: // EHOSTUNREACH（macOS / iOS / BSD）
      case 10060: // WSAETIMEDOUT（Windows）
        return '网络不通（$target）。\n'
            '手机和 NAS 要在同一个 Wi-Fi 下；路由器如果开了「AP 隔离」也会连不上。';
      case 51: // ENETUNREACH（macOS / iOS / BSD）
      case 101: // ENETUNREACH（Linux / Android）
      case 10051: // WSAENETUNREACH（Windows）
        return '网络不可达（$target）。检查手机连的是不是那个局域网。';
    }
    return '连不上 $target：${e.osError?.message ?? msg}';
  }

  WebDavException _httpError(int code) {
    switch (code) {
      case 400:
        return const WebDavException(
            '服务器拒绝了请求（400）。有些 NAS 会拦截非 Windows 客户端，'
            '检查 WebDAV 服务是否限制了来源 IP。',
            statusCode: 400);
      case 401:
        return const WebDavException(
          '认证失败（401）：用户名或密码不对。\n'
          '群晖要用 DSM 的登录账号（不是邮箱、不是手机号），'
          '并且该账号要有 WebDAV 权限。',
          statusCode: 401,
        );
      case 403:
        return const WebDavException(
            '无权限访问（403）。账号密码对了，但这个目录不给这个账号看。',
            statusCode: 403);
      case 404:
        return const WebDavException(
          '路径不存在（404）。\n'
          '地址可能多写了路径：群晖填 http://IP:5005，不要带 /webdav 或共享文件夹名。',
          statusCode: 404,
        );
      case 405:
      case 501:
        return WebDavException(
          '这个地址不是 WebDAV（HTTP $code）。\n'
          '确认该端口跑的是 WebDAV 服务，而不是 DSM 网页、Alist 首页或普通 HTTP 服务器。',
          statusCode: code,
        );
      case 502:
      case 503:
        return WebDavException(
            '服务器暂时不可用（HTTP $code），可能是 NAS 正在忙或反向代理挂了',
            statusCode: code);
      default:
        return WebDavException('服务器返回 HTTP $code', statusCode: code);
    }
  }

  void dispose() => _client.close();
}
