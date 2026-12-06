/// 可播放的视频容器 / 编码（libmpv 几乎全吃，这里只用来做 UI 区分）
const Set<String> kVideoExtensions = {
  'mp4', 'mkv', 'mov', 'm4v', 'webm', 'avi', 'flv', 'wmv',
  'ts', 'm2ts', 'mpg', 'mpeg', 'rmvb', 'rm', 'ogv', '3gp',
  'iso', 'mts', 'vob', 'asf',
};

const Set<String> kSubtitleExtensions = {
  'srt', 'ass', 'ssa', 'vtt', 'sub', 'idx', 'sup', 'smi',
};

const Set<String> kAudioExtensions = {
  'mp3', 'flac', 'aac', 'm4a', 'wav', 'opus', 'ogg', 'ape', 'dsf', 'dff',
};

const Set<String> kImageExtensions = {
  'jpg', 'jpeg', 'png', 'webp', 'gif', 'bmp', 'heic',
};

bool isVideoFile(String name) => kVideoExtensions.contains(_ext(name));
bool isSubtitleFile(String name) => kSubtitleExtensions.contains(_ext(name));
bool isAudioFile(String name) => kAudioExtensions.contains(_ext(name));
bool isImageFile(String name) => kImageExtensions.contains(_ext(name));

/// 能丢进播放器的东西（视频 + 音频）
bool isPlayableFile(String name) => isVideoFile(name) || isAudioFile(name);

String _ext(String name) {
  final i = name.lastIndexOf('.');
  return i <= 0 ? '' : name.substring(i + 1).toLowerCase();
}
