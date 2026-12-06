/// 一堆纯函数格式化工具，避免引入 intl 增加包体积。
String formatBytes(int bytes) {
  if (bytes <= 0) return '—';
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var size = bytes.toDouble();
  var unit = 0;
  while (size >= 1024 && unit < units.length - 1) {
    size /= 1024;
    unit++;
  }
  final text = size >= 100 || unit == 0
      ? size.toStringAsFixed(0)
      : size.toStringAsFixed(1);
  return '$text ${units[unit]}';
}

String _two(int n) => n.toString().padLeft(2, '0');

/// 00:12 / 1:02:33
String formatDuration(Duration d) {
  if (d.inMilliseconds < 0) return '00:00';
  final h = d.inHours;
  final m = d.inMinutes.remainder(60);
  final s = d.inSeconds.remainder(60);
  if (h > 0) {
    return '$h:${_two(m)}:${_two(s)}';
  }
  return '${_two(m)}:${_two(s)}';
}

String formatDate(DateTime? d) {
  if (d == null) return '';
  final now = DateTime.now();
  if (d.year == now.year) {
    return '${_two(d.month)}-${_two(d.day)} ${_two(d.hour)}:${_two(d.minute)}';
  }
  return '${d.year}-${_two(d.month)}-${_two(d.day)}';
}

/// 从文件名去掉扩展名，用于匹配同名字幕
String stripExtension(String name) {
  final i = name.lastIndexOf('.');
  return i <= 0 ? name : name.substring(0, i);
}

String extensionOf(String name) {
  final i = name.lastIndexOf('.');
  return i <= 0 || i == name.length - 1
      ? ''
      : name.substring(i + 1).toLowerCase();
}
