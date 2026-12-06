import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:webdav_player/data/server_config.dart';
import 'package:webdav_player/data/webdav_client.dart';

/// WebDAV 功能自检（会真的连服务器，默认跳过）。
///
/// 用法：
/// ```bash
/// WEBDAV_TEST_URL=http://192.168.1.10:5005 \
/// WEBDAV_TEST_USER=admin WEBDAV_TEST_PASS=xxx \
/// flutter test test/webdav_live_test.dart
/// ```
///
/// 想连匿名服务器就不传 USER/PASS。
/// 如果服务器需要认证，还会额外校验「错误密码必须报 401」。
void main() {
  final env = Platform.environment;
  final baseUrl = env['WEBDAV_TEST_URL'];
  final user = env['WEBDAV_TEST_USER'] ?? '';
  final pass = env['WEBDAV_TEST_PASS'] ?? '';

  ServerConfig config({String? url, String? u, String? p}) => ServerConfig(
        id: 'live-test',
        name: 'live-test',
        baseUrl: url ?? baseUrl!,
        username: u ?? user,
        password: p ?? pass,
      );

  // 没配服务器地址就直接跳过整组。否则 `flutter test`（跑全部）会在这里抛 null，
  // CI 和新克隆仓库的人一上来就是红的。
  if (baseUrl == null) {
    test('真机自检', () {}, skip: '未设置 WEBDAV_TEST_URL，跳过（用法见文件头注释）');
    return;
  }

  group('WebDAV 连通性', () {
    late WebDavClient client;

    setUp(() => client = WebDavClient(config()));
    tearDown(() => client.dispose());

    test('PROPFIND Depth:0 能握手成功', () async {
      await client.testConnection();
    });

    test('列根目录，文件夹排在文件前面', () async {
      final entries = await client.list('/');
      expect(entries, isNotEmpty, reason: '根目录是空的？确认填的是 WebDAV 根路径');

      final dirCount = entries.where((e) => e.isDirectory).length;
      final firstFileIndex = entries.indexWhere((e) => !e.isDirectory);
      if (dirCount > 0 && firstFileIndex >= 0) {
        expect(firstFileIndex, greaterThanOrEqualTo(dirCount),
            reason: '排序规则被破坏了');
      }
      // 文件名不能是空串，也不能带着路径分隔符（说明 href 没解析干净）
      for (final e in entries) {
        expect(e.name, isNotEmpty);
        expect(e.name.contains('/'), isFalse);
        expect(e.path.startsWith('/'), isTrue);
        expect(e.path.endsWith('/'), isFalse);
      }
    });

    test('能进子目录', () async {
      final root = await client.list('/');
      final dir = root.where((e) => e.isDirectory).firstOrNull;
      if (dir == null) {
        markTestSkipped('根目录没有子文件夹，跳过');
        return;
      }
      final children = await client.list(dir.path);
      for (final c in children) {
        expect(c.path.startsWith(dir.path), isTrue, reason: '子项的 path 应该带上父目录');
      }
    });

    test('路径不存在时报 404，而不是静默返回空列表', () async {
      await expectLater(
        client.list('/__不存在的目录__'),
        throwsA(isA<WebDavException>()
            .having((e) => e.statusCode, 'statusCode', 404)),
      );
    });

    test('中文 + 空格文件名能取到内容（字幕下载路径）', () async {
      final root = await client.list('/');
      final dir = root.where((e) => e.isDirectory).firstOrNull;
      if (dir == null) {
        markTestSkipped('没有子目录可测');
        return;
      }
      final files = await client.list(dir.path);
      final small = files
          .where(
              (e) => !e.isDirectory && e.size > 0 && e.size < 2 * 1024 * 1024)
          .firstOrNull;
      if (small == null) {
        markTestSkipped('没有小文件可测（放个字幕文件再跑）');
        return;
      }
      final bytes = await client.readFile(small.path);
      expect(bytes.length, small.size,
          reason: '读到的字节数和 PROPFIND 报的 getcontentlength 不一致，'
              '通常是中文路径编码没对上');
    });

    test('视频文件支持 Range 请求（决定能不能拖进度条）', () async {
      final root = await client.list('/');
      dynamic video;
      for (final dir in root.where((e) => e.isDirectory)) {
        final files = await client.list(dir.path);
        video =
            files.where((e) => e.isVideo && e.size > 1024 * 1024).firstOrNull;
        if (video != null) break;
      }
      if (video == null) {
        markTestSkipped('没找到 >1MB 的视频，跳过 Range 测试');
        return;
      }

      final uri = Uri.parse(client.urlForPath(video.path as String));
      final http = HttpClient();
      final request = await http.openUrl('GET', uri);
      client.authHeaders.forEach((k, v) => request.headers.set(k, v));
      request.headers.set('Range', 'bytes=1048576-1049599');
      final response = await request.close();
      final body = await response.fold<List<int>>([], (a, b) => a..addAll(b));
      http.close();

      expect(response.statusCode, 206, reason: '服务端不支持 Range，播放器无法精确 seek');
      expect(body.length, 1024);
    });
  });

  group('认证', () {
    test('用户名密码正确能访问', () async {
      if (user.isEmpty) {
        markTestSkipped('未提供 WEBDAV_TEST_USER');
        return;
      }
      final client = WebDavClient(config());
      addTearDown(client.dispose);
      await client.testConnection();
    });

    test('密码错误报 401，且提示能看懂', () async {
      if (user.isEmpty) {
        markTestSkipped('未提供 WEBDAV_TEST_USER');
        return;
      }
      final client = WebDavClient(config(p: '${pass}_wrong'));
      addTearDown(client.dispose);
      try {
        await client.testConnection();
        fail('错误密码居然通过了');
      } on WebDavException catch (e) {
        expect(e.statusCode, 401);
        expect(e.message, contains('认证失败'));
      }
    });
  });

  group('边界情况', () {
    test('把子目录当根地址（Alist 的 /dav、NAS 的共享文件夹）', () async {
      final probe = WebDavClient(config());
      final root = await probe.list('/');
      probe.dispose();

      final dir = root.where((e) => e.isDirectory).firstOrNull;
      if (dir == null) {
        markTestSkipped('根目录没有子文件夹，跳过');
        return;
      }

      // 用子目录当 baseUrl，再列 "/"，应该列出该子目录的内容
      final sub = WebDavClient(config(url: '$baseUrl${dir.path}'));
      addTearDown(sub.dispose);

      final children = await sub.list('/');
      final expected = await WebDavClient(config()).list(dir.path);
      expect(children.length, expected.length, reason: 'baseUrl 带子路径时路径解析错位了');
      for (final c in children) {
        expect(c.path.startsWith('/'), isTrue);
        expect(c.path.contains(dir.name), isFalse,
            reason: '子路径应该被剥离，而不是留在 path 里');
      }
    });

    test('地址没写 http:// 也能用', () async {
      final bare = baseUrl.replaceFirst(RegExp(r'^https?://'), '');
      final client = WebDavClient(config(url: bare));
      addTearDown(client.dispose);
      await client.testConnection();
    });

    test('普通 HTTP 服务器给出「不支持 WebDAV」而不是崩溃', () async {
      final plain = env['WEBDAV_TEST_PLAIN_URL'];
      if (plain == null) {
        markTestSkipped('未提供 WEBDAV_TEST_PLAIN_URL');
        return;
      }
      final client = WebDavClient(config(url: plain));
      addTearDown(client.dispose);
      try {
        await client.testConnection();
        fail('普通 HTTP 服务器不该通过 WebDAV 握手');
      } on WebDavException catch (e) {
        expect(e.message, contains('不是 WebDAV'));
      }
    });
  });
}
