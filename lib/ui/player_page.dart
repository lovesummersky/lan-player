import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';

import '../core/dolby_vision.dart';
import '../core/format.dart';
import '../core/theme.dart';
import '../core/video_info.dart';
import '../data/app_store.dart';
import '../data/history_entry.dart';
import '../data/server_config.dart';
import '../data/webdav_client.dart';
import '../data/webdav_entry.dart';

class PlayerPage extends StatefulWidget {
  const PlayerPage({
    super.key,
    required this.server,
    required this.playlist,
    this.initialIndex = 0,
    this.allEntries = const [],
  });

  final ServerConfig server;
  final List<WebDavEntry> playlist;
  final int initialIndex;

  /// 当前目录的全部条目，用来找同名字幕
  final List<WebDavEntry> allEntries;

  @override
  State<PlayerPage> createState() => _PlayerPageState();
}

class _PlayerPageState extends State<PlayerPage> {
  late final WebDavClient _client;
  late final DolbyVisionProbe _dvProbe;
  late final Player _player;
  late final VideoController _controller;
  late final AppStore _store;

  final List<StreamSubscription<dynamic>> _subs = [];
  final ValueNotifier<Duration> _position = ValueNotifier(Duration.zero);
  final ValueNotifier<Duration> _duration = ValueNotifier(Duration.zero);
  final ValueNotifier<bool> _playing = ValueNotifier(false);
  final ValueNotifier<bool> _buffering = ValueNotifier(false);
  final ValueNotifier<List<SubtitleTrack>> _subTracks =
      ValueNotifier(const []);
  final ValueNotifier<List<AudioTrack>> _audioTracks = ValueNotifier(const []);

  /// 当前片源的画质参数，null 表示还没拿到（刚进页面时）
  final ValueNotifier<VideoInfo?> _videoInfo = ValueNotifier(null);

  int _index = 0;
  double _speed = 1.0;
  bool _controlsVisible = true;
  bool _immersive = false;
  bool _dragging = false;
  bool _qualityBoost = false;

  /// HDR / 杜比视界片源做动态峰值计算的色调映射（默认开，SDR 片源不受影响）
  bool _hdrToneMap = true;

  /// 当前片源的杜比视界信息，null 表示不是 DV 或还没探测出来
  DolbyVisionInfo? _dv;

  /// 已经探测过的文件路径，避免重复拉文件头
  String? _dvProbedPath;

  /// 已经提醒过的片源，避免每集都弹一次「颜色会偏」
  final Set<String> _dvWarned = {};

  Duration _dragFrom = Duration.zero;
  Duration _dragTo = Duration.zero;
  double _volume = 100;

  Timer? _hideTimer;
  Timer? _saveTimer;
  final List<WebDavEntry> _externalSubs = [];

  @override
  void initState() {
    super.initState();
    _store = context.read<AppStore>();
    _client = WebDavClient(widget.server);
    _dvProbe = DolbyVisionProbe(_client);
    _index = widget.initialIndex
        .clamp(0, widget.playlist.length - 1)
        .toInt();

    _player = Player(
      configuration: const PlayerConfiguration(
        title: 'LAN Player',
        // 4K 高码率留足缓冲，不然拖动进度条会卡
        bufferSize: 96 * 1024 * 1024,
        libass: true,
      ),
    );
    _controller = VideoController(_player);

    _bindStreams();
    _collectExternalSubs();
    _openCurrent(initial: true);

    _hideTimer = Timer(const Duration(seconds: 4), _hideControls);
    _saveTimer = Timer.periodic(const Duration(seconds: 5), (_) => _saveProgress());

    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    SystemChrome.setPreferredOrientations(const [
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
      DeviceOrientation.portraitUp,
    ]);
  }

  void _bindStreams() {
    _subs.add(_player.stream.playing.listen((v) => _playing.value = v));
    _subs.add(_player.stream.position.listen((v) {
      if (!_dragging) _position.value = v;
    }));
    _subs.add(_player.stream.duration.listen((v) => _duration.value = v));
    _subs.add(_player.stream.buffering.listen((v) => _buffering.value = v));
    _subs.add(_player.stream.tracks.listen((t) {
      _subTracks.value = t.subtitle;
      _audioTracks.value = t.audio;
    }));
    _subs.add(_player.stream.completed.listen((done) {
      if (done) _onCompleted();
    }));
    _subs.add(_player.stream.error.listen((message) {
      if (!mounted || message.isEmpty) return;
      _toast('播放出错：$message');
    }));
    _subs.add(_player.stream.videoParams.listen(_onVideoParams));
  }

  /// 视频参数一变就更新画质标识。切集、切音轨、硬解开关都会触发。
  Future<void> _onVideoParams(VideoParams p) async {
    final w = p.w ?? 0;
    final h = p.h ?? 0;
    if (w <= 0 || h <= 0) return;

    final base = VideoInfo.from(p).withDolbyVision(_dv);
    _videoInfo.value = base;

    // fps 和码率不在 VideoParams 里，得单独问 mpv。
    // container-fps 是容器标称值（23.976 这种），比实测值更适合展示。
    final fps = await _readMpvNumber('container-fps');
    final bitrate = await _readMpvNumber('video-bitrate');

    // 读属性是异步的，回来时可能已经切到下一集了，别把旧数据盖上去
    final current = _videoInfo.value;
    if (current == null) return;
    if (current.width != w || current.height != h) return;

    _videoInfo.value = current.copyWith(
      fps: fps,
      // mpv 的 video-bitrate 单位是 bit/s，不是 kbit/s，
      // 直接当 kbps 用会显示成「6261 Mbps」这种明显离谱的数字
      bitrateKbps: bitrate == null ? null : (bitrate / 1000).round(),
    );

    // 等首帧真的出来了再去读文件头：探测要拉 3MB，和起播缓冲抢带宽的话
    // 弱 Wi-Fi 上会把首帧拖慢
    _maybeProbeDolbyVision();
  }

  /// 每个文件只探一次（probe 内部还有一层缓存，这里只是别重复触发）
  void _maybeProbeDolbyVision() {
    final entry = widget.playlist[_index];
    if (_dvProbedPath == entry.path) return;
    _dvProbedPath = entry.path;
    unawaited(_detectDolbyVision(entry));
  }

  /// 杜比视界探测。
  ///
  /// 走容器头扫描而不是问 mpv：当前打包的 libmpv（v0.36 系列）没有
  /// `track-list/N/dolby-vision-profile` 属性，问不出 profile。
  /// 探测是异步的，回来时可能已经切到下一集，所以要拿路径再核一次。
  Future<void> _detectDolbyVision(WebDavEntry entry) async {
    final info = await _dvProbe.probe(entry.path, fileSize: entry.size);
    if (!mounted) return;
    if (widget.playlist[_index].path != entry.path) return;

    _dv = info;
    final current = _videoInfo.value;
    if (current != null) _videoInfo.value = current.withDolbyVision(info);
    if (info == null) return;

    // Profile 5 没有兼容层，放出来必然偏色。这种「看着像播放器坏了」的事
    // 必须当场说清楚，不然用户只会觉得这个 App 播不了 4K。
    if (!info.hasFallback && _dvWarned.add(entry.path)) {
      _toast('杜比视界 Profile 5：没有 HDR10 兼容层，当前播放内核还原不了'
          '动态元数据，画面颜色会偏（发紫 / 发绿）。');
    }
  }

  /// HDR / 杜比视界的色调映射。
  ///
  /// media_kit 默认把 `hdr-compute-peak` 关掉，HDR10 片源在 SDR 屏上会按
  /// 固定峰值压，暗部容易糊成一片。开成 bt.2390 + 动态峰值后，逐帧按实际
  /// 亮度压，高光滚降自然得多。杜比视界的 Profile 7 / 8 基础层就是 HDR10，
  /// 走的也是这条路。
  Future<void> _applyColorSettings() async {
    final platform = _player.platform;
    if (platform is! NativePlayer) return;
    try {
      await platform.setProperty(
          'tone-mapping', _hdrToneMap ? 'bt.2390' : 'auto');
      await platform.setProperty(
          'hdr-compute-peak', _hdrToneMap ? 'yes' : 'no');
    } catch (_) {
      // 老内核可能不认 bt.2390，回落到 auto 也别中断播放
    }
  }

  Future<void> _setHdrToneMap(bool on) async {
    setState(() => _hdrToneMap = on);
    await _applyColorSettings();
  }

  Future<double?> _readMpvNumber(String name) async {
    final platform = _player.platform;
    if (platform is! NativePlayer) return null;
    try {
      final raw = await platform.getProperty(name);
      final value = double.tryParse(raw);
      return (value == null || value <= 0) ? null : value;
    } catch (_) {
      return null;
    }
  }

  /// 让 mpv 也接受自签名证书。
  ///
  /// mpv 不读 Dart 的 badCertificateCallback，是两套独立校验。不设这个属性，
  /// 用户会看到「连接测试成功、目录也能列，但一播放就报错」，很难自己想明白。
  Future<void> _applyTlsSetting() async {
    if (!widget.server.allowInsecureTls) return;
    final platform = _player.platform;
    if (platform is! NativePlayer) return;
    try {
      await platform.setProperty('tls-verify', 'no');
    } catch (_) {
      // 个别老版本 mpv 没有这个属性，忽略即可，不要影响播放
    }
  }

  /// 高质量上采样。
  ///
  /// 这里必须说清楚：**它不是把 1080P 变成 4K**。片源只有那么多像素，
  /// 放大只是插值，细节不会凭空长出来。能改善的是「怎么放大」——
  /// mpv 默认用双线性，糊成一片；换成 ewa_lanczossharp 后边缘锐利得多，
  /// 在 4K 屏上肉眼可见。代价是 GPU 负载上升，低端机会掉帧。
  Future<void> _setQualityBoost(bool on) async {
    setState(() => _qualityBoost = on);

    final platform = _player.platform;
    if (platform is! NativePlayer) return;

    // 一组参数一起改，别让画面卡在半套配置的中间态
    final settings = on
        ? const {
            'scale': 'ewa_lanczossharp',
            'cscale': 'ewa_lanczossharp',
            'dscale': 'mitchell',
            'correct-downscaling': 'yes',
            'linear-downscaling': 'no',
            'sigmoid-upscaling': 'yes',
            'deband': 'yes',
          }
        : const {
            'scale': 'bilinear',
            'cscale': 'bilinear',
            'dscale': 'bilinear',
            'correct-downscaling': 'no',
            'linear-downscaling': 'yes',
            'sigmoid-upscaling': 'no',
            'deband': 'no',
          };

    try {
      for (final entry in settings.entries) {
        await platform.setProperty(entry.key, entry.value);
      }
    } catch (e) {
      // 个别 mpv 构建缺某个滤镜。不能因此中断播放，但也不能装作成功
      _toast('画质设置未生效：$e');
    }
  }

  void _collectExternalSubs() {
    _externalSubs.clear();
    for (final e in widget.allEntries) {
      if (e.isSubtitle) _externalSubs.add(e);
    }
  }

  Future<void> _openCurrent({bool initial = false}) async {
    final entry = widget.playlist[_index];
    var start = Duration.zero;

    if (initial) {
      final record = _store.progressFor(widget.server.id, entry.path);
      if (record != null && record.canResume) {
        final choice = await _askResume(record);
        if (choice != null) start = choice;
      }
    }

    final media = Media(
      _client.urlForPath(entry.path),
      httpHeaders: _client.playbackHeaders,
      start: start > Duration.zero ? start : null,
    );
    // 杜比视界信息属于上一集，先清掉；真正的探测等首帧出来再做
    _dv = null;
    _videoInfo.value = _videoInfo.value?.withDolbyVision(null);

    // 必须在 open 之前设置：mpv 有自己的一套 TLS 校验，
    // Dart 侧放行自签名证书并不会同步过去。漏了这步的表现是
    // 「目录能列出来，一点播放就黑屏 / 报错」。
    await _applyTlsSetting();
    await _applyColorSettings();
    await _player.open(media, play: true);
    await _player.setRate(_speed);
    await _player.setVolume(_volume);

    // 同名外挂字幕自动挂载
    final sub = _matchSubtitle(entry);
    if (sub != null) {
      unawaited(_loadSubtitle(sub, silent: true));
    }
  }

  WebDavEntry? _matchSubtitle(WebDavEntry video) {
    for (final s in _externalSubs) {
      if (s.baseName.toLowerCase() == video.baseName.toLowerCase()) return s;
    }
    return null;
  }

  Future<Duration?> _askResume(HistoryEntry record) {
    final position = record.position;
    final duration = record.duration;
    return showDialog<Duration>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('继续上次播放？'),
        content: Text(
          '上次看到 ${formatDuration(position)} / ${formatDuration(duration)}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, Duration.zero),
            child: const Text('从头开始'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, position),
            child: const Text('继续播放'),
          ),
        ],
      ),
    );
  }

  Future<void> _loadSubtitle(WebDavEntry sub, {bool silent = false}) async {
    try {
      final bytes = await _client.readFile(sub.path);
      final dir = await getTemporaryDirectory();
      final safeName = sub.name.replaceAll(RegExp(r'[^\w.\-]'), '_');
      final file = File('${dir.path}/sub_${sub.path.hashCode}_$safeName');
      await file.writeAsBytes(bytes, flush: true);
      await _player.setSubtitleTrack(
        SubtitleTrack.uri(file.path, title: sub.name),
      );
      if (!silent) _toast('字幕已加载：${sub.name}');
    } catch (e) {
      if (!silent) _toast('字幕加载失败：$e');
    }
  }

  void _onCompleted() {
    if (_index < widget.playlist.length - 1) {
      setState(() => _index++);
      _openCurrent();
      _toast('自动播放下一集');
    } else {
      _showControls();
    }
  }

  void _saveProgress() {
    final total = _duration.value;
    if (total.inMilliseconds <= 0) return;
    final current = _position.value;
    final entry = widget.playlist[_index];

    // 刚点开就退出的，不写记录
    if (current < const Duration(seconds: 3)) return;

    // 看完了就清掉，别让「继续观看」堆一堆 99% 的片子。
    // 用比例而不是固定 10 秒，否则短片会被误判成「已看完」
    if (current.inMilliseconds >= total.inMilliseconds * 0.95) {
      _store.removeHistory(widget.server.id, entry.path);
      return;
    }

    _store.recordProgress(
      serverId: widget.server.id,
      path: entry.path,
      title: entry.name,
      position: current,
      duration: total,
    );
  }

  void _showControls() {
    _hideTimer?.cancel();
    if (!_controlsVisible) setState(() => _controlsVisible = true);
    _hideTimer = Timer(const Duration(seconds: 4), _hideControls);
  }

  void _hideControls() {
    if (!mounted) return;
    if (_dragging) return;
    setState(() => _controlsVisible = false);
  }

  void _toggleControls() {
    if (_controlsVisible) {
      _hideTimer?.cancel();
      setState(() => _controlsVisible = false);
    } else {
      _showControls();
    }
  }

  Future<void> _togglePlay() async {
    await _player.playOrPause();
    _showControls();
  }

  void _seekBy(Duration delta) {
    final total = _duration.value;
    var target = _position.value + delta;
    if (target < Duration.zero) target = Duration.zero;
    if (total > Duration.zero && target > total) target = total;
    _player.seek(target);
    _position.value = target;
    _showControls();
  }

  void _toggleImmersive() {
    setState(() => _immersive = !_immersive);
    if (_immersive) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
      SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
    } else {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
        DeviceOrientation.portraitUp,
      ]);
    }
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  void dispose() {
    _saveProgress();
    _hideTimer?.cancel();
    _saveTimer?.cancel();
    for (final s in _subs) {
      s.cancel();
    }
    _player.dispose();
    _client.dispose();
    _position.dispose();
    _duration.dispose();
    _playing.dispose();
    _buffering.dispose();
    _subTracks.dispose();
    _audioTracks.dispose();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    SystemChrome.setPreferredOrientations(DeviceOrientation.values);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final entry = widget.playlist[_index];

    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        children: [
          Positioned.fill(
            child: Video(
              controller: _controller,
              controls: NoVideoControls,
              fit: BoxFit.contain,
            ),
          ),

          // 手势层：单击显隐、双击快进快退、横向拖动、右侧上下滑音量
          Positioned.fill(
            child: LayoutBuilder(
              builder: (context, constraints) => GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _toggleControls,
                onDoubleTapDown: (details) {
                  final dx = details.localPosition.dx;
                  final w = constraints.maxWidth;
                  if (dx < w * 0.35) {
                    _seekBy(const Duration(seconds: -10));
                  } else if (dx > w * 0.65) {
                    _seekBy(const Duration(seconds: 10));
                  } else {
                    _togglePlay();
                  }
                },
                onDoubleTap: () {},
                onHorizontalDragStart: (details) {
                  _dragFrom = _position.value;
                  _dragTo = _dragFrom;
                  setState(() => _dragging = true);
                },
                onHorizontalDragUpdate: (details) {
                  final total = _duration.value;
                  if (total.inMilliseconds <= 0) return;
                  final deltaMs = (details.primaryDelta ?? 0) /
                      constraints.maxWidth *
                      total.inMilliseconds *
                      1.6;
                  var next = _dragTo + Duration(milliseconds: deltaMs.round());
                  if (next < Duration.zero) next = Duration.zero;
                  if (next > total) next = total;
                  setState(() => _dragTo = next);
                },
                onHorizontalDragEnd: (_) {
                  _player.seek(_dragTo);
                  _position.value = _dragTo;
                  setState(() => _dragging = false);
                  _showControls();
                },
                onVerticalDragUpdate: (details) {
                  if (details.localPosition.dx < constraints.maxWidth * 0.5) {
                    return;
                  }
                  _volume = (_volume - (details.primaryDelta ?? 0) * 0.6)
                      .clamp(0.0, 150.0)
                      .toDouble();
                  _player.setVolume(_volume);
                  _showControls();
                },
              ),
            ),
          ),

          if (_dragging)
            Center(
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 22, vertical: 14),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.72),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Text(
                  '${formatDuration(_dragTo)} / ${formatDuration(_duration.value)}',
                  style: const TextStyle(
                      fontSize: 18, fontWeight: FontWeight.w600),
                ),
              ),
            ),

          ValueListenableBuilder<bool>(
            valueListenable: _buffering,
            builder: (context, buffering, _) {
              if (!buffering) return const SizedBox.shrink();
              return const Center(
                child: SizedBox(
                  width: 42,
                  height: 42,
                  child: CircularProgressIndicator(strokeWidth: 2.5),
                ),
              );
            },
          ),

          _buildControls(entry),
        ],
      ),
    );
  }

  Widget _buildControls(WebDavEntry entry) {
    return AnimatedOpacity(
      opacity: _controlsVisible ? 1 : 0,
      duration: const Duration(milliseconds: 220),
      child: IgnorePointer(
        ignoring: !_controlsVisible,
        child: Stack(
          children: [
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: Container(
                padding: const EdgeInsets.fromLTRB(8, 8, 8, 26),
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Color(0xCC000000), Colors.transparent],
                  ),
                ),
                child: SafeArea(
                  bottom: false,
                  child: Row(
                    children: [
                      IconButton(
                        icon: const Icon(Icons.arrow_back_rounded),
                        onPressed: () => Navigator.of(context).pop(),
                      ),
                      Expanded(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              entry.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                  fontSize: 14.5, fontWeight: FontWeight.w500),
                            ),
                            const SizedBox(height: 3),
                            _buildQualityBadge(),
                          ],
                        ),
                      ),
                      if (_index < widget.playlist.length - 1)
                        TextButton.icon(
                          onPressed: () {
                            setState(() => _index++);
                            _openCurrent();
                          },
                          icon: const Icon(Icons.skip_next_rounded, size: 20),
                          label: const Text('下一集'),
                        ),
                    ],
                  ),
                ),
              ),
            ),
            Center(
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _roundButton(
                    Icons.replay_10_rounded,
                    () => _seekBy(const Duration(seconds: -10)),
                    size: 30,
                  ),
                  const SizedBox(width: 28),
                  ValueListenableBuilder<bool>(
                    valueListenable: _playing,
                    builder: (context, playing, _) => _roundButton(
                      playing
                          ? Icons.pause_rounded
                          : Icons.play_arrow_rounded,
                      _togglePlay,
                      size: 42,
                      filled: true,
                    ),
                  ),
                  const SizedBox(width: 28),
                  _roundButton(
                    Icons.forward_10_rounded,
                    () => _seekBy(const Duration(seconds: 10)),
                    size: 30,
                  ),
                ],
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: Container(
                padding: const EdgeInsets.fromLTRB(16, 40, 16, 8),
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.bottomCenter,
                    end: Alignment.topCenter,
                    colors: [Color(0xD9000000), Colors.transparent],
                  ),
                ),
                child: SafeArea(
                  top: false,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _buildSeekBar(),
                      Row(
                        children: [
                          ValueListenableBuilder<bool>(
                            valueListenable: _playing,
                            builder: (context, playing, _) => IconButton(
                              icon: Icon(playing
                                  ? Icons.pause_rounded
                                  : Icons.play_arrow_rounded),
                              onPressed: _togglePlay,
                            ),
                          ),
                          TextButton(
                            onPressed: _showSpeedSheet,
                            child: Text('${_speed}x',
                                style: const TextStyle(fontSize: 13)),
                          ),
                          const Spacer(),
                          IconButton(
                            tooltip: '音轨',
                            icon: const Icon(Icons.graphic_eq_rounded, size: 22),
                            onPressed: _showAudioSheet,
                          ),
                          IconButton(
                            tooltip: '字幕',
                            icon: const Icon(Icons.subtitles_outlined, size: 22),
                            onPressed: _showSubtitleSheet,
                          ),
                          IconButton(
                            tooltip: '画质',
                            icon: Icon(
                              _qualityBoost
                                  ? Icons.auto_awesome_rounded
                                  : Icons.hd_outlined,
                              size: 22,
                              color: _qualityBoost ? kAccent : null,
                            ),
                            onPressed: _showQualitySheet,
                          ),
                          IconButton(
                            tooltip: _immersive ? '退出全屏' : '全屏',
                            icon: Icon(
                              _immersive
                                  ? Icons.fullscreen_exit_rounded
                                  : Icons.fullscreen_rounded,
                              size: 24,
                            ),
                            onPressed: _toggleImmersive,
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 标题下面那行：分辨率标签 + 尺寸 + 帧率 + HDR + 码率。
  /// 它在控制层里，所以会和进度条一起淡出。
  Widget _buildQualityBadge() {
    return ValueListenableBuilder<VideoInfo?>(
      valueListenable: _videoInfo,
      builder: (context, info, _) {
        if (info == null) return const SizedBox(height: 14);
        return Row(
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
              decoration: BoxDecoration(
                color: info.is4K
                    ? kAccent
                    : Colors.white.withValues(alpha: 0.16),
                borderRadius: BorderRadius.circular(4),
              ),
              child: Text(
                info.resolutionLabel,
                style: TextStyle(
                  fontSize: 10,
                  height: 1.6,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.2,
                  color: info.is4K ? Colors.black : Colors.white,
                ),
              ),
            ),
            const SizedBox(width: 7),
            if (info.dolbyVision != null) ...[
              _dvBadge(info.dolbyVision!),
              const SizedBox(width: 7),
            ],
            Flexible(
              child: Text(
                info.dolbyVision != null
                    ? info.technicalSummary
                    : info.summary,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11,
                  color: Colors.white.withValues(alpha: 0.6),
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
            if (_qualityBoost) ...[
              const SizedBox(width: 5),
              Icon(Icons.auto_awesome_rounded,
                  size: 11, color: kAccent.withValues(alpha: 0.9)),
            ],
          ],
        );
      },
    );
  }

  /// 杜比视界徽章：金色底，P5 这种没有兼容层的用橙色 + 叹号，一眼能看出
  /// 「这个片子在我这儿可能不对味」。
  Widget _dvBadge(DolbyVisionInfo dv) {
    final unsupported = !dv.hasFallback;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: unsupported
              ? const [Color(0xFFFFC078), Color(0xFFE08A3C)]
              : const [Color(0xFFF6E3B4), Color(0xFFC79A4B)],
        ),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '杜比视界 ${dv.shortLabel}',
            style: const TextStyle(
              fontSize: 10,
              height: 1.6,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.2,
              color: Color(0xFF1A1204),
            ),
          ),
          if (unsupported) ...[
            const SizedBox(width: 3),
            const Icon(Icons.priority_high_rounded,
                size: 9, color: Color(0xFF3A1D00)),
          ],
        ],
      ),
    );
  }

  Widget _buildSeekBar() {
    return Row(
      children: [
        ValueListenableBuilder<Duration>(
          valueListenable: _position,
          builder: (context, pos, _) => Text(
            formatDuration(_dragging ? _dragTo : pos),
            style: const TextStyle(
                fontSize: 12, fontFeatures: [FontFeature.tabularFigures()]),
          ),
        ),
        Expanded(
          child: ValueListenableBuilder<Duration>(
            valueListenable: _duration,
            builder: (context, total, _) {
              final max = total.inMilliseconds.toDouble();
              final current =
                  (_dragging ? _dragTo : _position.value).inMilliseconds.toDouble();
              return SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  trackHeight: 3,
                  thumbShape:
                      const RoundSliderThumbShape(enabledThumbRadius: 7),
                  overlayShape:
                      const RoundSliderOverlayShape(overlayRadius: 16),
                  activeTrackColor: kAccent,
                  inactiveTrackColor: Colors.white.withValues(alpha: 0.22),
                  thumbColor: Colors.white,
                ),
                child: Slider(
                  value: max <= 0 ? 0 : current.clamp(0.0, max).toDouble(),
                  max: max <= 0 ? 1 : max,
                  onChanged: max <= 0
                      ? null
                      : (v) {
                          setState(() {
                            _dragging = true;
                            _dragTo = Duration(milliseconds: v.round());
                          });
                        },
                  onChangeEnd: (v) {
                    final target = Duration(milliseconds: v.round());
                    _player.seek(target);
                    _position.value = target;
                    setState(() => _dragging = false);
                    _showControls();
                  },
                ),
              );
            },
          ),
        ),
        ValueListenableBuilder<Duration>(
          valueListenable: _duration,
          builder: (context, total, _) => Text(
            formatDuration(total),
            style: const TextStyle(
                fontSize: 12, fontFeatures: [FontFeature.tabularFigures()]),
          ),
        ),
      ],
    );
  }

  Widget _roundButton(IconData icon, VoidCallback onTap,
      {double size = 30, bool filled = false}) {
    return Material(
      color: filled ? Colors.white.withValues(alpha: 0.16) : Colors.transparent,
      shape: const CircleBorder(),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: Padding(
          padding: EdgeInsets.all(size * 0.22),
          child: Icon(icon, size: size, color: Colors.white),
        ),
      ),
    );
  }

  void _showQualitySheet() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: kSurface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) => SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('画质',
                    style:
                        TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                const SizedBox(height: 14),
                ValueListenableBuilder<VideoInfo?>(
                  valueListenable: _videoInfo,
                  builder: (context, info, _) {
                    if (info == null) {
                      return Text('正在读取视频信息…',
                          style: TextStyle(
                              fontSize: 12.5,
                              color: Colors.white.withValues(alpha: 0.45)));
                    }
                    final dv = info.dolbyVision;
                    return Column(
                      children: [
                        _infoRow('片源',
                            '${info.resolutionLabel}　${info.width}×${info.height}'),
                        _infoRow(
                            '帧率', info.fpsText.isEmpty ? '未知' : info.fpsText),
                        _infoRow('色彩', info.colorLabel),
                        if (dv != null)
                          _infoRow(
                            '杜比视界',
                            '${dv.profileLabel} · ${dv.levelLabel} · ${dv.layerLabel}',
                          ),
                        if (dv != null)
                          _infoRow('兼容层', dv.fallbackLabel ?? '无'),
                        _infoRow('码率',
                            info.bitrateText.isEmpty ? '未知' : info.bitrateText),
                        _infoRow(
                            '解码', info.hardwareDecode ? '硬件解码' : '软件解码'),
                        if (dv != null) _dvNote(dv),
                      ],
                    );
                  },
                ),
                const SizedBox(height: 6),
                Divider(color: Colors.white.withValues(alpha: 0.08)),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  value: _hdrToneMap,
                  activeThumbColor: kAccent,
                  title: const Text('HDR 动态色调映射',
                      style: TextStyle(fontSize: 14)),
                  subtitle: Text(
                    '按每帧的实际峰值亮度压高光（bt.2390），HDR10 和杜比视界的'
                    '基础层都吃这套。关掉就退回固定峰值，暗部容易糊、高光容易'
                    '直接切平。SDR 片源不受影响。',
                    style: TextStyle(
                      fontSize: 11.5,
                      height: 1.55,
                      color: Colors.white.withValues(alpha: 0.45),
                    ),
                  ),
                  onChanged: (v) async {
                    await _setHdrToneMap(v);
                    setSheetState(() {});
                  },
                ),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  value: _qualityBoost,
                  activeThumbColor: kAccent,
                  title: const Text('高质量上采样',
                      style: TextStyle(fontSize: 14)),
                  subtitle: Text(
                    '1080P 不会真的变成 4K —— 片源只有那么多像素，放大只是插值。'
                    '开启后改用 ewa_lanczossharp 缩放并去色带，在 4K 屏上比默认的'
                    '双线性放大锐利得多。代价是 GPU 更吃力，低端机可能掉帧。',
                    style: TextStyle(
                      fontSize: 11.5,
                      height: 1.55,
                      color: Colors.white.withValues(alpha: 0.45),
                    ),
                  ),
                  onChanged: (v) async {
                    await _setQualityBoost(v);
                    setSheetState(() {});
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 画质面板里的杜比视界说明。这段不是凑字数——P5 偏色、P8 正常，
  /// 用户不看这段就只能靠猜。
  Widget _dvNote(DolbyVisionInfo dv) {
    final warn = !dv.hasFallback;
    final tint = warn ? const Color(0xFFFF9E45) : kAccent;
    final fb = dv.fallbackLabel;
    final detail = fb == null
        ? '这条播放链路解不了它的动态元数据，画面颜色会偏。'
            '换个 Profile 8 的版本，或者交给电视 / 盒子的杜比视界解码器放。'
        : '本机播放内核走的是 libmpv 的 OpenGL 渲染接口（vo=gpu），'
            '杜比视界的动态元数据要 gpu-next / libplacebo 才解得开，'
            '所以会按 $fb 兼容层播：画面是对的，只是少了逐帧亮度映射。';
    return Container(
      margin: const EdgeInsets.only(top: 2, bottom: 10),
      padding: const EdgeInsets.fromLTRB(11, 9, 11, 10),
      decoration: BoxDecoration(
        color: tint.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: tint.withValues(alpha: 0.22)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            warn ? Icons.warning_amber_rounded : Icons.info_outline_rounded,
            size: 14,
            color: tint.withValues(alpha: 0.9),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '${dv.note}\n\n$detail',
              style: TextStyle(
                fontSize: 11.5,
                height: 1.6,
                color: Colors.white.withValues(alpha: 0.5),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _infoRow(String label, String value) => Padding(
        padding: const EdgeInsets.only(bottom: 9),
        child: Row(
          children: [
            SizedBox(
              width: 52,
              child: Text(
                label,
                style: TextStyle(
                    fontSize: 12.5,
                    color: Colors.white.withValues(alpha: 0.45)),
              ),
            ),
            Expanded(
              child: Text(
                value,
                style: const TextStyle(
                  fontSize: 12.5,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ],
        ),
      );

  void _showSpeedSheet() {
    const speeds = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0, 3.0];
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: kSurface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 14),
              child: Text('播放速度',
                  style: TextStyle(fontWeight: FontWeight.w600)),
            ),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final s in speeds)
                  ChoiceChip(
                    label: Text('${s}x'),
                    selected: _speed == s,
                    onSelected: (_) {
                      setState(() => _speed = s);
                      _player.setRate(s);
                      Navigator.pop(ctx);
                    },
                  ),
              ],
            ),
            const SizedBox(height: 18),
          ],
        ),
      ),
    );
  }

  void _showAudioSheet() {
    final tracks = _audioTracks.value;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: kSurface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 14),
              child: Text('音轨', style: TextStyle(fontWeight: FontWeight.w600)),
            ),
            if (tracks.isEmpty)
              const Padding(
                padding: EdgeInsets.only(bottom: 24),
                child: Text('没有可切换的音轨'),
              )
            else
              for (final t in tracks)
                ListTile(
                  title: Text(t.title ?? t.language ?? '音轨 ${t.id}'),
                  subtitle: Text(t.language ?? ''),
                  onTap: () {
                    _player.setAudioTrack(t);
                    Navigator.pop(ctx);
                  },
                ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  void _showSubtitleSheet() {
    final embedded = _subTracks.value
        .where((t) => t.id != 'no' && t.id != 'auto')
        .toList();
    final matched = _externalSubs
        .where((s) =>
            s.baseName.toLowerCase() ==
            widget.playlist[_index].baseName.toLowerCase())
        .toList();

    showModalBottomSheet<void>(
      context: context,
      backgroundColor: kSurface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 14),
              child:
                  Text('字幕', style: TextStyle(fontWeight: FontWeight.w600)),
            ),
            ListTile(
              leading: const Icon(Icons.block_rounded),
              title: const Text('关闭字幕'),
              onTap: () {
                _player.setSubtitleTrack(SubtitleTrack.no());
                Navigator.pop(ctx);
              },
            ),
            for (final t in embedded)
              ListTile(
                leading: const Icon(Icons.subtitles_rounded),
                title: Text(t.title ?? t.language ?? '内嵌字幕 ${t.id}'),
                subtitle: const Text('内嵌'),
                onTap: () {
                  _player.setSubtitleTrack(t);
                  Navigator.pop(ctx);
                },
              ),
            for (final s in matched)
              ListTile(
                leading: const Icon(Icons.file_present_rounded),
                title: Text(s.name),
                subtitle: const Text('外挂 · 同目录'),
                onTap: () {
                  Navigator.pop(ctx);
                  _loadSubtitle(s);
                },
              ),
            if (embedded.isEmpty && matched.isEmpty)
              const Padding(
                padding: EdgeInsets.fromLTRB(20, 8, 20, 28),
                child: Text(
                  '没找到字幕。把 .srt / .ass 文件和视频放同一目录、同名，重新进入播放就会自动挂载。',
                  style: TextStyle(fontSize: 12.5, height: 1.6),
                ),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }
}
