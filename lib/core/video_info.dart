import 'package:media_kit/media_kit.dart';

import 'dolby_vision.dart';

/// 视频画面的关键参数，用来在界面上标清楚「这到底是什么画质」。
///
/// 注意：这里的分辨率是**片源分辨率**，不是屏幕输出分辨率。
/// 1080P 的片子在任何屏幕上都是 1080P，放大到 4K 只是插值，不会多出细节。
class VideoInfo {
  const VideoInfo({
    required this.width,
    required this.height,
    this.fps,
    this.bitrateKbps,
    this.hdrLabel,
    this.hardwareDecode = false,
    this.dolbyVision,
  });

  final int width;
  final int height;

  /// 容器标称帧率，来自 mpv 的 container-fps
  final double? fps;

  /// 视频码率（kbps），来自 mpv 的 video-bitrate
  final int? bitrateKbps;

  /// 非空表示 HDR，值是 HDR10 / HLG 这类标签
  final String? hdrLabel;

  final bool hardwareDecode;

  /// 杜比视界信息，来自容器头扫描（mpv 这一版问不出来）
  final DolbyVisionInfo? dolbyVision;

  /// 用长边判定，手机竖拍的视频也不会分错
  int get _longSide => width >= height ? width : height;

  bool get is4K => _longSide >= 3800;

  String get resolutionLabel {
    if (_longSide >= 3800) return '4K';
    if (_longSide >= 2500) return '2K';
    if (_longSide >= 1900) return '1080P';
    if (_longSide >= 1200) return '720P';
    if (_longSide >= 800) return '576P';
    return 'SD';
  }

  bool get isHdr => hdrLabel != null || dolbyVision != null;

  /// 画质面板里「色彩」那一行
  String get colorLabel {
    final dv = dolbyVision;
    if (dv != null) return '杜比视界 ${dv.profileLabel}';
    return hdrLabel ?? 'SDR';
  }

  String get fpsText {
    final f = fps;
    if (f == null || f <= 0.01) return '';
    // 23.976 / 29.97 这类要保留小数，整数帧率不要显示 .00
    final rounded = f.roundToDouble();
    if ((f - rounded).abs() < 0.01) return '${rounded.toInt()} fps';
    return '${f.toStringAsFixed(2)} fps';
  }

  String get bitrateText {
    final k = bitrateKbps;
    if (k == null || k <= 0) return '';
    if (k >= 1000) return '${(k / 1000).toStringAsFixed(1)} Mbps';
    return '$k kbps';
  }

  /// 一行摘要：3840×2160 · 23.98 fps · 杜比视界 P8 · 48.2 Mbps
  String get summary {
    final parts = <String>['$width×$height'];
    if (fpsText.isNotEmpty) parts.add(fpsText);
    final dv = dolbyVision;
    if (dv != null) {
      // 有杜比视界就不再重复标 HDR10，它的基础层本来就是 HDR10
      parts.add('杜比视界 ${dv.shortLabel}');
    } else if (hdrLabel != null) {
      parts.add(hdrLabel!);
    }
    if (bitrateText.isNotEmpty) parts.add(bitrateText);
    return parts.join(' · ');
  }

  /// 不带色彩标签的摘要。界面上杜比视界单独挂了徽章，再用 [summary] 会重复。
  String get technicalSummary {
    final parts = <String>['$width×$height'];
    if (fpsText.isNotEmpty) parts.add(fpsText);
    if (bitrateText.isNotEmpty) parts.add(bitrateText);
    return parts.join(' · ');
  }

  VideoInfo copyWith({double? fps, int? bitrateKbps}) => VideoInfo(
        width: width,
        height: height,
        fps: fps ?? this.fps,
        bitrateKbps: bitrateKbps ?? this.bitrateKbps,
        hdrLabel: hdrLabel,
        hardwareDecode: hardwareDecode,
        dolbyVision: dolbyVision,
      );

  /// 探测结果回来得比 mpv 的参数晚，用它把 DV 信息补进去
  VideoInfo withDolbyVision(DolbyVisionInfo? dv) => VideoInfo(
        width: width,
        height: height,
        fps: fps,
        bitrateKbps: bitrateKbps,
        hdrLabel: hdrLabel,
        hardwareDecode: hardwareDecode,
        dolbyVision: dv,
      );

  factory VideoInfo.from(VideoParams p) {
    final w = p.w ?? 0;
    final h = p.h ?? 0;
    return VideoInfo(
      width: w,
      height: h,
      hdrLabel: _hdrLabel(p),
      hardwareDecode: (p.hwPixelformat ?? '').isNotEmpty,
    );
  }

  /// HDR 判断靠 mpv 的 gamma / primaries 标记
  static String? _hdrLabel(VideoParams p) {
    final gamma = (p.gamma ?? '').toLowerCase();
    final primaries = (p.primaries ?? '').toLowerCase();

    if (gamma.contains('pq') || gamma.contains('smpte2084')) return 'HDR10';
    if (gamma.contains('hlg')) return 'HLG';
    // 有些片源 gamma 标得不规范，靠色域 + 亮度峰值兜底
    if (primaries.contains('bt.2020') && (p.sigPeak ?? 1.0) > 1.5) {
      return 'HDR';
    }
    return null;
  }
}
