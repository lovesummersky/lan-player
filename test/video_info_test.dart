import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:webdav_player/core/dolby_vision.dart';
import 'package:webdav_player/core/video_info.dart';

void main() {
  group('分辨率分级', () {
    test('3840×2160 判成 4K', () {
      const info = VideoInfo(width: 3840, height: 2160);
      expect(info.resolutionLabel, '4K');
      expect(info.is4K, isTrue);
    });

    test('4096×2160（DCI 4K）也算 4K', () {
      expect(const VideoInfo(width: 4096, height: 2160).resolutionLabel, '4K');
    });

    test('2560×1440 是 2K，不能标成 4K', () {
      const info = VideoInfo(width: 2560, height: 1440);
      expect(info.resolutionLabel, '2K');
      expect(info.is4K, isFalse);
    });

    test('1920×1080 是 1080P', () {
      expect(const VideoInfo(width: 1920, height: 1080).resolutionLabel, '1080P');
    });

    test('1280×720 是 720P', () {
      expect(const VideoInfo(width: 1280, height: 720).resolutionLabel, '720P');
    });

    test('手机竖拍的 1080×1920 也要判成 1080P，不能因为宽度小就降级', () {
      expect(const VideoInfo(width: 1080, height: 1920).resolutionLabel, '1080P');
    });

    test('竖拍的 2160×3840 判成 4K', () {
      expect(const VideoInfo(width: 2160, height: 3840).resolutionLabel, '4K');
    });

    test('640×480 是 SD', () {
      expect(const VideoInfo(width: 640, height: 480).resolutionLabel, 'SD');
    });
  });

  group('帧率显示', () {
    test('整数帧率不带小数', () {
      expect(const VideoInfo(width: 1920, height: 1080, fps: 60).fpsText,
          '60 fps');
      expect(const VideoInfo(width: 1920, height: 1080, fps: 30).fpsText,
          '30 fps');
    });

    test('23.976 保留两位，不能显示成 24', () {
      expect(
        const VideoInfo(width: 1920, height: 1080, fps: 23.976).fpsText,
        '23.98 fps',
      );
    });

    test('29.97 / 59.94 这类也保留小数', () {
      expect(const VideoInfo(width: 1920, height: 1080, fps: 29.97).fpsText,
          '29.97 fps');
      expect(const VideoInfo(width: 1920, height: 1080, fps: 59.94).fpsText,
          '59.94 fps');
    });

    test('帧率未知时不显示，不要显示 0 fps', () {
      expect(const VideoInfo(width: 1920, height: 1080).fpsText, '');
      expect(const VideoInfo(width: 1920, height: 1080, fps: 0).fpsText, '');
    });
  });

  group('码率显示', () {
    test('大于 1000kbps 用 Mbps', () {
      expect(
        const VideoInfo(width: 3840, height: 2160, bitrateKbps: 48200)
            .bitrateText,
        '48.2 Mbps',
      );
    });

    test('小码率保持 kbps', () {
      expect(
        const VideoInfo(width: 1280, height: 720, bitrateKbps: 800).bitrateText,
        '800 kbps',
      );
    });

    test('没有码率就不显示', () {
      expect(const VideoInfo(width: 1920, height: 1080).bitrateText, '');
    });
  });

  group('HDR 识别', () {
    test('gamma 是 pq 判成 HDR10', () {
      final info = VideoInfo.from(const VideoParams(
        w: 3840,
        h: 2160,
        gamma: 'pq',
        primaries: 'bt.2020',
      ));
      expect(info.hdrLabel, 'HDR10');
      expect(info.isHdr, isTrue);
    });

    test('gamma 是 hlg 判成 HLG', () {
      final info = VideoInfo.from(const VideoParams(
        w: 3840,
        h: 2160,
        gamma: 'hlg',
      ));
      expect(info.hdrLabel, 'HLG');
    });

    test('普通 bt.709 SDR 不能误判成 HDR', () {
      final info = VideoInfo.from(const VideoParams(
        w: 1920,
        h: 1080,
        gamma: 'bt.1886',
        primaries: 'bt.709',
        sigPeak: 1.0,
      ));
      expect(info.hdrLabel, isNull);
      expect(info.isHdr, isFalse);
    });

    test('gamma 没标但色域是 bt.2020 且亮度峰值高，兜底判成 HDR', () {
      final info = VideoInfo.from(const VideoParams(
        w: 3840,
        h: 2160,
        primaries: 'bt.2020',
        sigPeak: 4.0,
      ));
      expect(info.hdrLabel, 'HDR');
    });
  });

  group('摘要行', () {
    test('参数齐全时按「尺寸 · 帧率 · 色彩 · 码率」拼', () {
      const info = VideoInfo(
        width: 3840,
        height: 2160,
        fps: 23.976,
        bitrateKbps: 48200,
        hdrLabel: 'HDR10',
      );
      expect(info.summary, '3840×2160 · 23.98 fps · HDR10 · 48.2 Mbps');
    });

    test('只有尺寸时不会留下多余的分隔符', () {
      expect(const VideoInfo(width: 1920, height: 1080).summary, '1920×1080');
    });
  });

  group('copyWith', () {
    test('补上 fps 和码率，其他字段不动', () {
      final base = VideoInfo.from(const VideoParams(
        w: 3840,
        h: 2160,
        gamma: 'pq',
        hwPixelformat: 'nv12',
      ));
      final filled = base.copyWith(fps: 59.94, bitrateKbps: 60000);

      expect(filled.fps, 59.94);
      expect(filled.bitrateKbps, 60000);
      expect(filled.hdrLabel, 'HDR10', reason: 'HDR 标记不该丢');
      expect(filled.hardwareDecode, isTrue, reason: '硬解标记不该丢');
    });
  });

  group('杜比视界', () {
    const dv8 = DolbyVisionInfo(profile: 8, level: 6, compatibilityId: 1);
    const dv5 = DolbyVisionInfo(profile: 5, level: 6);

    test('色彩行优先写杜比视界，而不是笼统的 HDR10', () {
      const info = VideoInfo(
        width: 3840,
        height: 2160,
        hdrLabel: 'HDR10',
        dolbyVision: dv8,
      );
      expect(info.colorLabel, '杜比视界 Profile 8');
      expect(info.isHdr, isTrue);
    });

    test('摘要行不重复：有杜比视界就不再标 HDR10', () {
      const info = VideoInfo(
        width: 3840,
        height: 2160,
        fps: 23.976,
        bitrateKbps: 48200,
        hdrLabel: 'HDR10',
        dolbyVision: dv8,
      );
      expect(info.summary, '3840×2160 · 23.98 fps · 杜比视界 P8 · 48.2 Mbps');
      expect(info.technicalSummary, '3840×2160 · 23.98 fps · 48.2 Mbps',
          reason: '界面上单独挂了徽章，技术摘要里不该再出现色彩');
    });

    test('withDolbyVision 只换 DV 字段，其他都保留', () {
      const base = VideoInfo(
        width: 1920,
        height: 1080,
        fps: 24,
        bitrateKbps: 8000,
        hdrLabel: 'HLG',
        hardwareDecode: true,
      );
      final withDv = base.withDolbyVision(dv5);

      expect(withDv.dolbyVision?.profile, 5);
      expect(withDv.width, 1920);
      expect(withDv.fps, 24);
      expect(withDv.hdrLabel, 'HLG');
      expect(withDv.hardwareDecode, isTrue);

      final cleared = withDv.withDolbyVision(null);
      expect(cleared.dolbyVision, isNull, reason: '切集时要把上一集的 DV 清掉');
      expect(cleared.hdrLabel, 'HLG');
    });

    test('copyWith 不会把 DV 信息弄丢', () {
      const info = VideoInfo(width: 3840, height: 2160, dolbyVision: dv8);
      expect(info.copyWith(fps: 60).dolbyVision?.profile, 8);
    });
  });
}
