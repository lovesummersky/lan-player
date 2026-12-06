import 'package:flutter_test/flutter_test.dart';
import 'package:webdav_player/data/webdav_parser.dart';

void main() {
  group('parseMultiStatus', () {
    test('群晖风格：D: 前缀 + 中文 percent-encoded href', () {
      const xml = '''<?xml version="1.0" encoding="utf-8"?>
<D:multistatus xmlns:D="DAV:">
  <D:response>
    <D:href>/dav/</D:href>
    <D:propstat>
      <D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop>
      <D:status>HTTP/1.1 200 OK</D:status>
    </D:propstat>
  </D:response>
  <D:response>
    <D:href>/dav/%E7%94%B5%E5%BD%B1/</D:href>
    <D:propstat>
      <D:prop>
        <D:displayname>电影</D:displayname>
        <D:resourcetype><D:collection/></D:resourcetype>
        <D:getlastmodified>Wed, 03 Dec 2025 10:22:31 GMT</D:getlastmodified>
      </D:prop>
      <D:status>HTTP/1.1 200 OK</D:status>
    </D:propstat>
  </D:response>
  <D:response>
    <D:href>/dav/%E7%94%B5%E5%BD%B1/Dune%202024%204K.mkv</D:href>
    <D:propstat>
      <D:prop>
        <D:displayname>Dune 2024 4K.mkv</D:displayname>
        <D:resourcetype/>
        <D:getcontentlength>21474836480</D:getcontentlength>
        <D:getlastmodified>Thu, 04 Dec 2025 08:00:00 GMT</D:getlastmodified>
      </D:prop>
      <D:status>HTTP/1.1 200 OK</D:status>
    </D:propstat>
  </D:response>
</D:multistatus>''';

      final entries = parseMultiStatus(xml, currentPath: '/', basePath: '/dav');

      expect(entries.length, 2, reason: '目录自身要被过滤掉');
      expect(entries[0].isDirectory, isTrue);
      expect(entries[0].path, '/电影');
      expect(entries[0].name, '电影');

      expect(entries[1].isDirectory, isFalse);
      expect(entries[1].path, '/电影/Dune 2024 4K.mkv');
      expect(entries[1].size, 21474836480);
      expect(entries[1].isVideo, isTrue);
      expect(entries[1].modified?.toUtc().year, 2025);
    });

    test('Alist 风格：绝对 URL + 小写命名空间 + 无 displayname', () {
      const xml = '''<?xml version="1.0"?>
<d:multistatus xmlns:d="DAV:">
  <d:response>
    <d:href>http://192.168.1.5:5244/dav/movie/</d:href>
    <d:propstat>
      <d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop>
      <d:status>HTTP/1.1 200 OK</d:status>
    </d:propstat>
  </d:response>
  <d:response>
    <d:href>http://192.168.1.5:5244/dav/movie/a.mp4</d:href>
    <d:propstat>
      <d:prop>
        <d:resourcetype/>
        <d:getcontentlength>1024</d:getcontentlength>
      </d:prop>
      <d:status>HTTP/1.1 200 OK</d:status>
    </d:propstat>
  </d:response>
</d:multistatus>''';

      final entries = parseMultiStatus(xml, currentPath: '/', basePath: '/dav');
      expect(entries.length, 2, reason: '根目录下有一个子目录和一个文件');
      expect(entries[0].path, '/movie');
      expect(entries[1].path, '/movie/a.mp4');
      expect(entries[1].name, 'a.mp4', reason: '没有 displayname 时从路径取名');
    });

    test('当前目录为子目录时，只返回子项', () {
      const xml = '''<?xml version="1.0"?>
<d:multistatus xmlns:d="DAV:">
  <d:response>
    <d:href>/dav/movie/</d:href>
    <d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop>
      <d:status>HTTP/1.1 200 OK</d:status></d:propstat>
  </d:response>
  <d:response>
    <d:href>/dav/movie/b.mkv</d:href>
    <d:propstat><d:prop><d:resourcetype/>
      <d:getcontentlength>10</d:getcontentlength></d:prop>
      <d:status>HTTP/1.1 200 OK</d:status></d:propstat>
  </d:response>
</d:multistatus>''';

      final entries =
          parseMultiStatus(xml, currentPath: '/movie', basePath: '/dav');
      expect(entries.length, 1);
      expect(entries.single.path, '/movie/b.mkv');
    });

    test('非 XML 内容抛 FormatException', () {
      expect(
        () => parseMultiStatus('<html>404</html>', currentPath: '/'),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('encodePath', () {
    test('中文、空格、井号都按段编码', () {
      expect(encodePath('/电影/Dune 2024 #1.mkv'),
          '/%E7%94%B5%E5%BD%B1/Dune%202024%20%231.mkv');
    });

    test('保留路径分隔符', () {
      expect(encodePath('/a/b/c.mp4'), '/a/b/c.mp4');
    });
  });

  group('pathFromHref', () {
    test('去掉 basePath 前缀', () {
      expect(pathFromHref('/dav/x/y.mkv', basePath: '/dav'), '/x/y.mkv');
    });

    test('已经是根路径时保持 /', () {
      expect(pathFromHref('/dav', basePath: '/dav'), '/');
    });

    test('basePath 是中文时也能剥离（href 是 percent-encoded）', () {
      expect(
        pathFromHref('/%E5%89%A7%E9%9B%86/S01E01.mkv', basePath: '/剧集'),
        '/S01E01.mkv',
      );
    });
  });

  group('normalizePath', () {
    test('去掉尾部斜杠', () {
      expect(normalizePath('/a/b/'), '/a/b');
      expect(normalizePath('/'), '/');
    });
  });
}
