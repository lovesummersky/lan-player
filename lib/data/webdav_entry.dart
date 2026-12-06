import '../core/format.dart';
import '../core/video_formats.dart';

/// WebDAV 目录里的一个条目（文件或文件夹）
class WebDavEntry {
  const WebDavEntry({
    required this.path,
    required this.name,
    required this.isDirectory,
    this.size = 0,
    this.modified,
    this.contentType,
  });

  /// 相对于服务器根目录的路径，始终以 / 开头
  final String path;
  final String name;
  final bool isDirectory;
  final int size;
  final DateTime? modified;
  final String? contentType;

  String get extension => isDirectory ? '' : extensionOf(name);

  bool get isVideo => !isDirectory && isVideoFile(name);
  bool get isSubtitle => !isDirectory && isSubtitleFile(name);
  bool get isAudio => !isDirectory && isAudioFile(name);
  bool get isPlayable => !isDirectory && isPlayableFile(name);

  /// 去掉扩展名的名字，用来匹配同名字幕
  String get baseName => stripExtension(name);
}
