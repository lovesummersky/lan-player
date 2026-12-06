import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'history_entry.dart';
import 'server_config.dart';

/// 全局状态：服务器列表 + 播放记录
class AppStore extends ChangeNotifier {
  static const _kServers = 'servers_v1';
  static const _kHistory = 'history_v1';
  static const _maxHistory = 60;

  final List<ServerConfig> _servers = [];
  final List<HistoryEntry> _history = [];

  List<ServerConfig> get servers => List.unmodifiable(_servers);
  List<HistoryEntry> get history => List.unmodifiable(_history);

  bool get isEmpty => _servers.isEmpty;

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();

    final serversRaw = prefs.getString(_kServers);
    if (serversRaw != null) {
      try {
        final list = jsonDecode(serversRaw) as List<dynamic>;
        _servers
          ..clear()
          ..addAll(list.map(
              (e) => ServerConfig.fromJson(e as Map<String, dynamic>)));
      } catch (_) {
        // 配置损坏就当没有，别让用户开不了 app
      }
    }

    final historyRaw = prefs.getString(_kHistory);
    if (historyRaw != null) {
      try {
        final list = jsonDecode(historyRaw) as List<dynamic>;
        _history
          ..clear()
          ..addAll(list.map(
              (e) => HistoryEntry.fromJson(e as Map<String, dynamic>)));
      } catch (_) {}
    }

    notifyListeners();
  }

  ServerConfig? serverById(String id) {
    for (final s in _servers) {
      if (s.id == id) return s;
    }
    return null;
  }

  Future<void> saveServer(ServerConfig server) async {
    final index = _servers.indexWhere((s) => s.id == server.id);
    if (index >= 0) {
      _servers[index] = server;
    } else {
      _servers.add(server);
    }
    await _persistServers();
    notifyListeners();
  }

  Future<void> removeServer(String id) async {
    _servers.removeWhere((s) => s.id == id);
    _history.removeWhere((h) => h.serverId == id);
    await _persistServers();
    await _persistHistory();
    notifyListeners();
  }

  List<HistoryEntry> historyFor(String serverId) =>
      _history.where((h) => h.serverId == serverId).toList();

  HistoryEntry? progressFor(String serverId, String path) {
    for (final h in _history) {
      if (h.serverId == serverId && h.path == path) return h;
    }
    return null;
  }

  /// 更新播放进度（同一文件只保留一条）
  Future<void> recordProgress({
    required String serverId,
    required String path,
    required String title,
    required Duration position,
    required Duration duration,
  }) async {
    if (duration.inMilliseconds <= 0) return;

    final entry = HistoryEntry(
      serverId: serverId,
      path: path,
      title: title,
      positionMs: position.inMilliseconds,
      durationMs: duration.inMilliseconds,
      updatedAt: DateTime.now(),
    );

    _history.removeWhere((h) => h.serverId == serverId && h.path == path);
    _history.insert(0, entry);
    if (_history.length > _maxHistory) {
      _history.removeRange(_maxHistory, _history.length);
    }
    await _persistHistory();
    notifyListeners();
  }

  Future<void> removeHistory(String serverId, String path) async {
    _history.removeWhere((h) => h.serverId == serverId && h.path == path);
    await _persistHistory();
    notifyListeners();
  }

  Future<void> clearHistory() async {
    _history.clear();
    await _persistHistory();
    notifyListeners();
  }

  Future<void> _persistServers() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _kServers,
      jsonEncode(_servers.map((s) => s.toJson()).toList()),
    );
  }

  Future<void> _persistHistory() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _kHistory,
      jsonEncode(_history.map((h) => h.toJson()).toList()),
    );
  }
}
