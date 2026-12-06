/// 一条播放记录（用于「继续观看」和续播）
class HistoryEntry {
  const HistoryEntry({
    required this.serverId,
    required this.path,
    required this.title,
    required this.positionMs,
    required this.durationMs,
    required this.updatedAt,
  });

  final String serverId;
  final String path;
  final String title;
  final int positionMs;
  final int durationMs;
  final DateTime updatedAt;

  double get progress {
    if (durationMs <= 0) return 0;
    return (positionMs / durationMs).clamp(0.0, 1.0);
  }

  Duration get position => Duration(milliseconds: positionMs);
  Duration get duration => Duration(milliseconds: durationMs);

  bool get canResume =>
      positionMs > 10000 && durationMs > 0 && progress < 0.95;

  Map<String, dynamic> toJson() => {
        'serverId': serverId,
        'path': path,
        'title': title,
        'positionMs': positionMs,
        'durationMs': durationMs,
        'updatedAt': updatedAt.millisecondsSinceEpoch,
      };

  factory HistoryEntry.fromJson(Map<String, dynamic> json) => HistoryEntry(
        serverId: json['serverId'] as String,
        path: json['path'] as String,
        title: (json['title'] as String?) ?? '',
        positionMs: (json['positionMs'] as num?)?.toInt() ?? 0,
        durationMs: (json['durationMs'] as num?)?.toInt() ?? 0,
        updatedAt: DateTime.fromMillisecondsSinceEpoch(
          (json['updatedAt'] as num?)?.toInt() ?? 0,
        ),
      );
}
