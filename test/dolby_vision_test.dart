import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:webdav_player/core/dolby_vision.dart';
import 'package:webdav_player/data/server_config.dart';
import 'package:webdav_player/data/webdav_client.dart';

/// 造一段 DV 配置记录，布局和 dvcC / dvvC 的载荷一致
Uint8List config({
  int profile = 8,
  int level = 6,
  bool bl = true,
  bool el = false,
  bool rpu = true,
  int compat = 1,
  int major = 1,
  int minor = 0,
}) {
  final b = Uint8List(24);
  b[0] = major;
  b[1] = minor;
  b[2] = (profile << 1) | (level >> 5);
  b[3] = ((level & 0x1f) << 3) |
      ((rpu ? 1 : 0) << 2) |
      ((el ? 1 : 0) << 1) |
      (bl ? 1 : 0);
  b[4] = (compat & 0x0f) << 4;
  return b;
}

List<int> marker(String type) => type.codeUnits;

void main() {
  group('配置记录解析', () {
    test('Profile 8.1：单层 + RPU，兼容层是 HDR10', () {
      final bytes = [...marker('dvcC'), ...config()];
      final info = DolbyVisionProbe.scanBytes(bytes)!;

      expect(info.profile, 8);
      expect(info.level, 6);
      expect(info.blPresent, isTrue);
      expect(info.elPresent, isFalse);
      expect(info.rpuPresent, isTrue);
      expect(info.fallbackLabel, 'HDR10');
      expect(info.hasFallback, isTrue);
      expect(info.shortLabel, 'P8');
    });

    test('Profile 5：没有兼容层，要报警', () {
      final bytes = [
        ...marker('dvcC'),
        ...config(profile: 5, level: 6, rpu: true, compat: 0),
      ];
      final info = DolbyVisionProbe.scanBytes(bytes)!;

      expect(info.profile, 5);
      expect(info.fallbackLabel, isNull);
      expect(info.hasFallback, isFalse, reason: 'P5 的 IPT-PQ 基础层不能当 HDR10 用');
      expect(info.note, contains('偏'));
    });

    test('Profile 7 蓝光双层：带 EL，兼容层 HDR10', () {
      final bytes = [
        ...marker('dvcC'),
        ...config(profile: 7, level: 6, el: true, compat: 6),
      ];
      final info = DolbyVisionProbe.scanBytes(bytes)!;

      expect(info.profile, 7);
      expect(info.elPresent, isTrue);
      expect(info.layerLabel, contains('双层'));
      expect(info.fallbackLabel, 'HDR10');
    });

    test('Profile 8.4 走 HLG 兼容层', () {
      final bytes = [
        ...marker('dvvC'),
        ...config(profile: 8, level: 9, compat: 4),
      ];
      final info = DolbyVisionProbe.scanBytes(bytes)!;
      expect(info.level, 9);
      expect(info.fallbackLabel, 'HLG');
    });

    test('Profile 5 就算 compat 位被误写成 1，也不能当成 HDR10', () {
      // 封装错误的 P5 片源真的存在。如果这里返回 HDR10，橙色告警会消失，
      // 用户看到一片紫绿还以为播放器坏了
      final bytes = [
        ...marker('dvcC'),
        ...config(profile: 5, level: 6, compat: 1),
      ];
      final info = DolbyVisionProbe.scanBytes(bytes)!;
      expect(info.profile, 5);
      expect(info.fallbackLabel, isNull);
      expect(info.hasFallback, isFalse);
    });

    test('Level 13 这种高位 level 也能解出来', () {
      final bytes = [...marker('dvcC'), ...config(level: 13)];
      expect(DolbyVisionProbe.scanBytes(bytes)!.level, 13);
    });
  });

  group('误判防护', () {
    test('没有标记就返回 null', () {
      expect(DolbyVisionProbe.scanBytes(List.filled(4096, 0)), isNull);
    });

    test('标记后面跟着垃圾数据时跳过，继续往后找', () {
      final junk = List<int>.filled(40, 0xAB);
      final bytes = [
        ...marker('dvcC'), // 假标记，载荷不是合法的配置记录
        ...junk,
        ...marker('dvvC'),
        ...config(profile: 8, compat: 1),
      ];
      final info = DolbyVisionProbe.scanBytes(bytes)!;
      expect(info.profile, 8, reason: '不能被前面的假标记带偏');
    });

    test('版本号不是 1 的记录不认', () {
      final bytes = [...marker('dvcC'), ...config(major: 2)];
      expect(DolbyVisionProbe.scanBytes(bytes), isNull);
    });

    test('profile 超出范围不认', () {
      final bytes = [...marker('dvcC'), ...config(profile: 40)];
      expect(DolbyVisionProbe.scanBytes(bytes), isNull);
    });

    test('载荷被截断时返回 null，不抛异常', () {
      final bytes = [...marker('dvcC'), ...config().sublist(0, 3)];
      expect(DolbyVisionProbe.scanBytes(bytes), isNull);
    });
  });

  group('文案', () {
    test('P8 的说明要提到 HDR10 兼容层', () {
      const info = DolbyVisionInfo(profile: 8, level: 6, compatibilityId: 1);
      expect(info.note, contains('HDR10'));
      expect(info.profileLabel, 'Profile 8');
      expect(info.levelLabel, 'Level 6');
    });

    test('未知 profile 也能给出兜底文案', () {
      const info = DolbyVisionInfo(profile: 10, level: 5);
      expect(info.note, isNotEmpty);
      expect(info.hasFallback, isFalse);
    });
  });

  group('端到端探测（真起一个 HTTP 服务）', () {
    late HttpServer server;
    late String baseUrl;
    late int requestCount;

    /// 把文件内容放在内存里，按 Range 头切片返回，模拟一个正常的 WebDAV
    Future<void> serve(List<int> body) async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      baseUrl = 'http://127.0.0.1:${server.port}';
      requestCount = 0;
      server.listen((req) {
        requestCount++;
        final range = req.headers.value('range');
        if (range == null) {
          req.response.statusCode = 200;
          req.response.add(body);
          req.response.close();
          return;
        }

        int start;
        int end;
        final suffix = RegExp(r'bytes=-(\d+)$').firstMatch(range);
        if (suffix != null) {
          // bytes=-N：最后 N 字节，探测文件尾用的就是这种
          final n = int.parse(suffix.group(1)!);
          start = body.length > n ? body.length - n : 0;
          end = body.length - 1;
        } else {
          final m = RegExp(r'bytes=(\d+)-(\d+)').firstMatch(range)!;
          start = int.parse(m.group(1)!);
          end = int.parse(m.group(2)!).clamp(0, body.length - 1);
        }
        req.response.statusCode = 206;
        req.response.add(body.sublist(start, end + 1));
        req.response.close();
      });
    }

    tearDown(() async => server.close(force: true));

    WebDavClient client() => WebDavClient(
          ServerConfig(id: 't', name: 't', baseUrl: baseUrl),
        );

    test('文件头里的 dvcC 能被扫出来，结果按路径缓存', () async {
      final body = <int>[
        ...List<int>.filled(4096, 0x11),
        ...marker('dvcC'),
        ...config(profile: 8, level: 6, compat: 1),
        ...List<int>.filled(4096, 0x22),
      ];
      await serve(body);

      final c = client();
      addTearDown(c.dispose);
      final probe = DolbyVisionProbe(c);

      final info = await probe.probe('/dv.mkv', fileSize: body.length);
      expect(info!.profile, 8);
      expect(info.level, 6);
      expect(info.fallbackLabel, 'HDR10');

      await probe.probe('/dv.mkv', fileSize: body.length);
      expect(requestCount, 1, reason: '同一个文件不该重复扫');
    });

    test('头里没有就去看文件尾（moov 放最后的 MP4）', () async {
      final tail = <int>[
        ...List<int>.filled(1024, 0x33),
        ...marker('dvvC'),
        ...config(profile: 5, level: 6, compat: 0),
      ];
      // 5MB 的「片子」，DV 配置记录在最后 1KB
      final body = <int>[
        ...List<int>.filled(5 << 20, 0x44),
        ...tail,
      ];
      await serve(body);

      final c = client();
      addTearDown(c.dispose);

      final info =
          await DolbyVisionProbe(c).probe('/tail.mp4', fileSize: body.length);
      expect(info!.profile, 5);
      expect(info.hasFallback, isFalse);
      expect(requestCount, 2, reason: '先扫头，没扫到再扫尾');
    });

    test('普通片子返回 null，不会瞎猜', () async {
      final body = List<int>.filled(1 << 20, 0x55);
      await serve(body);

      final c = client();
      addTearDown(c.dispose);

      final info = await DolbyVisionProbe(c).probe('/sdr.mkv',
          fileSize: body.length);
      expect(info, isNull);
    });
  });
}
