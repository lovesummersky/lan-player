import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:webdav_player/data/server_config.dart';
import 'package:webdav_player/data/webdav_client.dart';

/// 用假服务器验证「连不上时到底报什么错」。
///
/// 这类错误信息是这个 app 最容易出问题的地方：用户看到的提示如果不对，
/// 就会去改密码、改端口，白折腾半天。所以每一条都要有测试盯着。
void main() {
  late HttpServer server;
  late String baseUrl;
  late List<String> seenUserAgents;

  const multistatus = '''<?xml version="1.0" encoding="utf-8"?>
<D:multistatus xmlns:D="DAV:">
  <D:response>
    <D:href>/</D:href>
    <D:propstat>
      <D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop>
      <D:status>HTTP/1.1 200 OK</D:status>
    </D:propstat>
  </D:response>
  <D:response>
    <D:href>/a.mp4</D:href>
    <D:propstat>
      <D:prop><D:resourcetype/><D:getcontentlength>1024</D:getcontentlength></D:prop>
      <D:status>HTTP/1.1 200 OK</D:status>
    </D:propstat>
  </D:response>
</D:multistatus>''';

  Future<void> serve(void Function(HttpRequest req) handler) async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    baseUrl = 'http://127.0.0.1:${server.port}';
    seenUserAgents = [];
    server.listen((req) {
      seenUserAgents.add(req.headers.value('user-agent') ?? '');
      handler(req);
    });
  }

  tearDown(() async => server.close(force: true));

  WebDavClient makeClient({String? url}) => WebDavClient(
        ServerConfig(id: 't', name: 't', baseUrl: url ?? baseUrl),
      );

  test('请求带 User-Agent，不能用 Dart 默认的（IIS 会直接回 404）', () async {
    await serve((req) {
      req.response.statusCode = 207;
      req.response.headers.contentType =
          ContentType('application', 'xml', charset: 'utf-8');
      req.response.write(multistatus);
      req.response.close();
    });

    final c = makeClient();
    addTearDown(c.dispose);
    await c.testConnection();

    expect(seenUserAgents, isNotEmpty);
    for (final ua in seenUserAgents) {
      expect(ua, isNot(startsWith('Dart/')), reason: '默认 UA 会被部分服务器拦掉');
      expect(ua, contains('LANPlayer'));
    }
  });

  test('http 被 301 跳到 https 时，要提示改成 https，而不是「不是 WebDAV」', () async {
    await serve((req) {
      req.response.statusCode = 301;
      req.response.headers.set('location', 'https://192.168.1.10:5006/');
      req.response.close();
    });

    final c = makeClient();
    addTearDown(c.dispose);

    await expectLater(
      c.testConnection(),
      throwsA(isA<WebDavException>().having(
        (e) => e.message,
        'message',
        allOf(contains('重定向'), contains('https://192.168.1.10:5006')),
      )),
    );
  });

  test('同源补尾斜杠的 301 要跟着走，不能当错误', () async {
    await serve((req) {
      if (req.uri.path == '/') {
        req.response.statusCode = 301;
        req.response.headers.set('location', '/dav/');
        req.response.close();
        return;
      }
      req.response.statusCode = 207;
      req.response.headers.contentType =
          ContentType('application', 'xml', charset: 'utf-8');
      req.response.write(multistatus.replaceAll('<D:href>/a.mp4', '<D:href>/dav/a.mp4'));
      req.response.close();
    });

    final c = makeClient();
    addTearDown(c.dispose);

    final entries = await c.list('/');
    expect(entries, isNotEmpty, reason: '跟随同源重定向后应该能列到内容');
  });

  test('404 的提示要指向「地址多写了路径」，不是笼统的失败', () async {
    await serve((req) {
      req.response.statusCode = 404;
      req.response.close();
    });

    final c = makeClient();
    addTearDown(c.dispose);

    await expectLater(
      c.testConnection(),
      throwsA(isA<WebDavException>()
          .having((e) => e.message, 'message', contains('路径不存在'))),
    );
  });

  test('普通 HTTP 服务器（501）要提示「这不是 WebDAV」', () async {
    await serve((req) {
      req.response.statusCode = 501;
      req.response.close();
    });

    final c = makeClient();
    addTearDown(c.dispose);

    await expectLater(
      c.testConnection(),
      throwsA(isA<WebDavException>()
          .having((e) => e.message, 'message', contains('不是 WebDAV'))),
    );
  });

  test('macOS / iOS 的 BSD errno 61 也要给出端口提示', () {
    // GitHub 的 macOS runner 上真实踩到过：BSD 的 ECONNREFUSED 是 61，
    // 只认 Linux 的 111 就会退化成「Connection refused」，用户不知道该改什么。
    const e = SocketException(
      'Connection refused',
      osError: OSError('Connection refused', 61),
    );
    final hint = WebDavClient.describeSocketError(
      e,
      Uri.parse('http://127.0.0.1:5005'),
    );
    expect(hint, contains('5005'));
    expect(hint, contains('端口'));
  });

  test('端口没开时要提示端口可能写错，而不是甩一串英文异常', () async {
    // 先占一个端口再关掉，保证这个端口确实没人监听
    final probe = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final deadPort = probe.port;
    await probe.close(force: true);

    final c = makeClient(url: 'http://127.0.0.1:$deadPort');
    addTearDown(c.dispose);

    await expectLater(
      c.testConnection(),
      throwsA(isA<WebDavException>().having(
        (e) => e.message,
        'message',
        allOf(contains('$deadPort'), contains('端口')),
      )),
    );
  });

  test('认证头是标准 Basic，用户名密码里有中文也不炸', () async {
    final c = WebDavClient(const ServerConfig(
      id: 't',
      name: 't',
      baseUrl: 'http://127.0.0.1:1',
      username: '张三',
      password: 'p@ss:word',
    ));
    addTearDown(c.dispose);

    final header = c.authHeaders['Authorization']!;
    expect(header, startsWith('Basic '));
    final decoded = utf8.decode(base64Decode(header.substring(6)));
    expect(decoded, '张三:p@ss:word');
  });

  group('readRange（杜比视界探测用）', () {
    test('服务器支持 Range 时只拿要的那一段', () async {
      final body = List<int>.generate(4 << 20, (i) => i & 0xFF);
      await serve((req) {
        expect(req.headers.value('range'), 'bytes=0-1023');
        req.response.statusCode = 206;
        req.response.add(body.sublist(0, 1024));
        req.response.close();
      });

      final c = makeClient();
      addTearDown(c.dispose);

      final bytes = await c.readRange('/a.mp4', length: 1024);
      expect(bytes.length, 1024);
      expect(bytes[0], 0);
      expect(bytes[255], 255);
    });

    test('服务器不认 Range、回整个文件时，读到长度就断开，不会把整部片拉下来',
        () async {
      // 8MB 的「电影」，故意慢一点发（每 64KB 停 20ms），
      // 如果实现退化成「读完再截断」，要 2.5 秒才结束，这里会卡住
      final body = List<int>.filled(8 << 20, 0x5A);
      var wroteAll = false;
      await serve((req) async {
        req.response.statusCode = 200;
        try {
          for (var i = 0; i < body.length; i += 64 << 10) {
            final end = (i + (64 << 10)).clamp(0, body.length);
            req.response.add(body.sublist(i, end));
            await req.response.flush();
            await Future<void>.delayed(const Duration(milliseconds: 20));
          }
          wroteAll = true;
        } catch (_) {
          // 客户端提前断开，写不进去是预期行为
        }
        try {
          await req.response.close();
        } catch (_) {}
      });

      final c = makeClient();
      addTearDown(c.dispose);

      final bytes = await c.readRange('/a.mp4', length: 512 << 10);

      expect(bytes.length, 512 << 10);
      expect(bytes.every((b) => b == 0x5A), isTrue);
      expect(wroteAll, isFalse, reason: '客户端应该在读够之后主动断开');
    });

    test('4xx 要翻译成能看懂的中文，而不是把状态码甩出来', () async {
      await serve((req) {
        req.response.statusCode = 404;
        req.response.close();
      });

      final c = makeClient();
      addTearDown(c.dispose);

      await expectLater(
        c.readRange('/missing.mkv'),
        throwsA(isA<WebDavException>()
            .having((e) => e.message, 'message', contains('404'))),
      );
    });
  });
}
