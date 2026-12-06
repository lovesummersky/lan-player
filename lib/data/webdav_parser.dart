import 'dart:io';

import 'package:xml/xml.dart';

import 'webdav_entry.dart';

/// 解析 PROPFIND 的 207 Multi-Status 响应。
///
/// 各家 WebDAV 服务端（群晖 / 威联通 / Alist / nginx-dav / Apache mod_dav）
/// 返回的 XML 前缀和 href 形式都不一样，所以这里统一按 localName 匹配，
/// 不依赖 `D:` 这种命名空间前缀。
List<WebDavEntry> parseMultiStatus(
  String xmlBody, {
  required String currentPath,
  String basePath = '',
}) {
  final XmlDocument doc;
  try {
    doc = XmlDocument.parse(xmlBody);
  } catch (_) {
    throw const FormatException('不是合法的 WebDAV 响应');
  }

  // 很多服务器出错时返回的是 HTML 页面，它也能被当 XML 解析成功，
  // 必须校验根节点，否则会静默返回空目录
  if (doc.rootElement.localName != 'multistatus') {
    throw const FormatException('响应不是 multistatus');
  }

  final result = <WebDavEntry>[];
  final selfPath = normalizePath(currentPath);

  for (final element in doc.descendants.whereType<XmlElement>()) {
    if (element.localName != 'response') continue;

    final hrefEl = _child(element, 'href');
    final href = hrefEl?.innerText.trim() ?? '';
    if (href.isEmpty) continue;

    // 目录的 href 通常带尾斜杠，统一去掉，否则拼 URL 会多一条斜杠
    final path = normalizePath(pathFromHref(href, basePath: basePath));
    if (path == selfPath) continue; // 跳过目录自身

    XmlElement? prop;
    for (final ps in element.children.whereType<XmlElement>()) {
      if (ps.localName != 'propstat') continue;
      final status = _child(ps, 'status')?.innerText ?? '';
      if (status.contains('200')) {
        prop = _child(ps, 'prop');
        break;
      }
    }
    prop ??= _child(element, 'prop');
    if (prop == null) continue;

    final resourceType = _child(prop, 'resourcetype');
    final isDir = resourceType != null &&
        resourceType.children
            .whereType<XmlElement>()
            .any((e) => e.localName == 'collection');

    var name = _child(prop, 'displayname')?.innerText.trim() ?? '';
    if (name.isEmpty) {
      final segs = path.split('/').where((s) => s.isNotEmpty).toList();
      name = segs.isEmpty ? path : segs.last;
    }

    result.add(WebDavEntry(
      path: path,
      name: name,
      isDirectory: isDir,
      size: int.tryParse(
            _child(prop, 'getcontentlength')?.innerText.trim() ?? '',
          ) ??
          0,
      modified: _parseHttpDate(
        _child(prop, 'getlastmodified')?.innerText.trim(),
      ),
      contentType: _child(prop, 'getcontenttype')?.innerText.trim(),
    ));
  }
  return result;
}

/// href 可能是绝对 URL、带服务器前缀的绝对路径，也可能已被 percent-encode
String pathFromHref(String href, {String basePath = ''}) {
  var raw = href;
  if (raw.contains('://')) {
    raw = Uri.parse(raw).path;
  }
  raw = _decodeSafe(raw);
  if (!raw.startsWith('/')) raw = '/$raw';

  if (basePath.isNotEmpty && basePath != '/') {
    if (raw.toLowerCase().startsWith(basePath.toLowerCase())) {
      raw = raw.substring(basePath.length);
    }
  }
  if (raw.isEmpty) raw = '/';
  if (!raw.startsWith('/')) raw = '/$raw';
  return raw;
}

/// 逐段 percent-encode，避免文件名里的空格 / 中文 / # 把 URL 弄坏
String encodePath(String path) {
  final clean = path.startsWith('/') ? path : '/$path';
  return clean.split('/').map(Uri.encodeComponent).join('/');
}

String normalizePath(String path) {
  var p = path;
  while (p.length > 1 && p.endsWith('/')) {
    p = p.substring(0, p.length - 1);
  }
  return p.isEmpty ? '/' : p;
}

XmlElement? _child(XmlElement parent, String localName) {
  for (final e in parent.children.whereType<XmlElement>()) {
    if (e.localName == localName) return e;
  }
  return null;
}

String _decodeSafe(String value) {
  try {
    return Uri.decodeComponent(value);
  } catch (_) {
    return value;
  }
}

DateTime? _parseHttpDate(String? text) {
  if (text == null || text.isEmpty) return null;
  try {
    return HttpDate.parse(text).toLocal();
  } catch (_) {
    return DateTime.tryParse(text);
  }
}
