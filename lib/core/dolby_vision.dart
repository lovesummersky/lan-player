import '../data/webdav_client.dart';

/// 杜比视界（Dolby Vision）片源的识别。
///
/// 为什么不用 mpv 自己报？当前打包进来的 libmpv 是 v0.36 系列，`track-list/N/
/// dolby-vision-profile` 这个属性还没进代码，`video-params` 里也不带 DV 信息，
/// 问内核问不出来。但 DV 的配置记录（MP4 的 `dvcC` / `dvvC` box，MKV 的
/// BlockAddIDType）在容器里就是明文的 4 字节类型 + 定长载荷，读文件头几 MB
/// 扫一遍就能拿到 profile / level —— 比换内核便宜太多。
///
/// 扫描是「尽力而为」：moov 放在文件尾的 MP4、Tracks 元素被推到很后面的
/// MKV 都可能扫不到，扫不到就当不知道，不影响播放。
class DolbyVisionInfo {
  const DolbyVisionInfo({
    required this.profile,
    required this.level,
    this.blPresent = true,
    this.elPresent = false,
    this.rpuPresent = true,
    this.compatibilityId = 0,
  });

  /// 4 / 5 / 7 / 8 / 9 / 10 / 20，见 Dolby 的 profile 定义
  final int profile;

  /// 1..13，DV 的 level 和分辨率 / 帧率挂钩（Level 6 ≈ 4K30，Level 9 ≈ 4K60）
  final int level;

  /// 基础层（Base Layer）：真正的图像数据，通常就是一条 HDR10 / HLG / SDR 视频
  final bool blPresent;

  /// 增强层（Enhancement Layer）：Profile 7 蓝光那种额外的残差层
  final bool elPresent;

  /// 动态元数据（RPU）
  final bool rpuPresent;

  /// dv_bl_signal_compatibility_id：0 无兼容层 / 1 HDR10 / 2 SDR / 4 HLG / 6 蓝光
  final int compatibilityId;

  /// 徽章上用的短标签：P5 / P8
  String get shortLabel => 'P$profile';

  String get profileLabel => 'Profile $profile';

  String get levelLabel => 'Level $level';

  /// 双层还是单层
  String get layerLabel {
    if (elPresent) return '双层（BL + EL + RPU）';
    if (rpuPresent) return '单层（BL + RPU）';
    return '单层（BL）';
  }

  /// 拿不到动态元数据时，能不能退化成普通视频正常播。
  ///
  /// 这是整件事的关键：Profile 8 / 7 的基础层本身就是 HDR10，播放链路不认识
  /// DV 也能出正确的画面，只是少了逐帧的亮度映射；Profile 5 的基础层是
  /// IPT-PQ（不是 YCbCr），不认识 DV 的解码器会把它当普通 YCbCr 解释，
  /// 出来就是发紫 / 发绿。所以「兼容层有没有」决定了要不要给用户报警。
  String? get fallbackLabel {
    // Profile 5 的基础层是 IPT-PQ，无论配置记录里的 compat 位写了什么，
    // 它都没有可用的兼容层。这里必须先挡掉，否则一个封装错误的 P5 片源
    // （compat 位误写 1）会被当成 HDR10，橙色告警直接消失。
    if (profile == 5) return null;
    switch (compatibilityId) {
      case 1:
      case 6:
        return 'HDR10';
      case 2:
        return 'SDR';
      case 4:
        return 'HLG';
    }
    if (profile == 7 || profile == 8) return 'HDR10';
    return null;
  }

  bool get hasFallback => fallbackLabel != null;

  /// 画质面板里那句解释，按 profile 说人话
  String get note {
    switch (profile) {
      case 5:
        return '单层 IPT-PQ，没有 HDR10 兼容层。播放链路必须真的会解杜比视界'
            '动态元数据，否则颜色会明显偏（发紫或发绿），这不是播放器能靠'
            '调滤镜绕过去的。';
      case 7:
        return '蓝光双层（BL + EL + RPU）。EL 是增强残差，按基础层播就是一条'
            '标准 HDR10，画面正常，只是少了逐帧亮度映射。';
      case 8:
        final layer = fallbackLabel ?? 'HDR10';
        return '单层 + 动态元数据，基础层就是 $layer。不支持的设备按 $layer 播'
            '也不会偏色，支持的话能多出逐帧亮度映射。';
      default:
        return '基础层${hasFallback ? '可作为 ${fallbackLabel!} 正常播放' : '没有兼容层'}。';
    }
  }

  @override
  String toString() =>
      'DolbyVision(profile: $profile, level: $level, '
      'bl: $blPresent, el: $elPresent, rpu: $rpuPresent, compat: $compatibilityId)';
}

/// 扫容器头找杜比视界配置记录，并按路径缓存结果。
class DolbyVisionProbe {
  DolbyVisionProbe(this._client);

  final WebDavClient _client;

  /// 文件头扫多少字节。DV 的配置记录在 MP4 里属于 moov，在 MKV 里属于 Tracks，
  /// 正常压片工具都会放在文件最前面，3MB 足够覆盖（还顺带能扫到封面图之后）。
  static const int _headBytes = 3 << 20;

  /// 头里没扫到就再试文件尾（非 faststart 的 MP4 会把 moov 放最后）。
  /// 4K 片的 stbl 动辄几 MB，1MB 的窗口经常不够。
  static const int _tailBytes = 4 << 20;

  final Map<String, DolbyVisionInfo?> _cache = {};
  final Map<String, Future<DolbyVisionInfo?>> _running = {};

  /// 同一个文件只扫一次。`null` 表示「扫过了，不是 DV」。
  Future<DolbyVisionInfo?> probe(String path, {int fileSize = 0}) {
    if (_cache.containsKey(path)) return Future.value(_cache[path]);
    return _running.putIfAbsent(path, () async {
      try {
        final info = await _scan(path, fileSize);
        _cache[path] = info;
        return info;
      } catch (_) {
        // 探测失败是常态（服务器不支持 Range、网络抖），不能影响播放。
        // 不写缓存，下次进这个文件再试。
        return null;
      } finally {
        _running.remove(path);
      }
    });
  }

  Future<DolbyVisionInfo?> _scan(String path, int fileSize) async {
    final head = await _client.readRange(path, start: 0, length: _headBytes);
    final fromHead = scanBytes(head);
    if (fromHead != null) return fromHead;

    // 整个文件还没一个头窗口大，说明已经全读过了，不用再看尾巴
    if (fileSize > 0 && fileSize <= _headBytes) return null;

    // 用 suffix range（bytes=-N）要最后 N 字节：不依赖 PROPFIND 报的
    // content-length，服务器没报 size 时也能扫尾
    final tail = await _client.readTail(path, length: _tailBytes);
    return scanBytes(tail);
  }

  /// 在字节流里找 `dvcC` / `dvvC` 标记并解析后面的配置记录。
  ///
  /// 纯函数，方便单测。找不到返回 null。
  static DolbyVisionInfo? scanBytes(List<int> bytes) {
    for (var i = 0; i + 8 < bytes.length; i++) {
      if (!_isMarker(bytes, i)) continue;
      final info = parseConfig(bytes, i + 4);
      // 撞上随机数据也会匹配到 4 个 ASCII 字符，靠后面的字段做校验，
      // 校验不过就继续往后找，别因为一次误判就认定没有 DV。
      if (info != null) return info;
    }
    return null;
  }

  static bool _isMarker(List<int> b, int i) {
    if (b[i] != 0x64 || b[i + 1] != 0x76) return false; // 'dv'
    if (b[i + 3] != 0x43) return false; // 'C'
    return b[i + 2] == 0x63 || b[i + 2] == 0x76; // 'c' = dvcC / 'v' = dvvC
  }

  /// 解析 24 字节的 DV 配置记录（dvcC / dvvC 载荷）。
  ///
  /// 位布局（Dolby 的 DolbyVisionConfigurationRecord）：
  /// ```
  /// dv_version_major            8
  /// dv_version_minor            8
  /// dv_profile                  7
  /// dv_level                    6
  /// rpu_present_flag            1
  /// el_present_flag             1
  /// bl_present_flag             1
  /// dv_bl_signal_compatibility_id 4
  /// reserved                    28
  /// ```
  static DolbyVisionInfo? parseConfig(List<int> b, int offset) {
    if (offset + 5 > b.length) return null;

    final major = b[offset];
    final minor = b[offset + 1];
    if (major != 1 || minor > 15) return null;

    final profile = b[offset + 2] >> 1;
    final level = ((b[offset + 2] & 0x01) << 5) | (b[offset + 3] >> 3);
    final rpu = (b[offset + 3] >> 2) & 0x01;
    final el = (b[offset + 3] >> 1) & 0x01;
    final bl = b[offset + 3] & 0x01;
    final compat = b[offset + 4] >> 4;

    if (profile < 1 || profile > 20) return null;
    if (level < 1 || level > 13) return null;
    // 三层标志全 0 的记录不存在，多半是误判
    if (bl == 0 && el == 0 && rpu == 0) return null;

    return DolbyVisionInfo(
      profile: profile,
      level: level,
      blPresent: bl == 1,
      elPresent: el == 1,
      rpuPresent: rpu == 1,
      compatibilityId: compat,
    );
  }
}
