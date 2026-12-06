import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../core/dolby_vision.dart';
import '../core/format.dart';
import '../core/theme.dart';
import '../data/app_store.dart';
import '../data/server_config.dart';
import '../data/webdav_client.dart';
import '../data/webdav_entry.dart';
import 'player_page.dart';

enum _SortMode { name, size, modified }

class BrowserPage extends StatefulWidget {
  const BrowserPage({super.key, required this.server, this.path = '/'});

  final ServerConfig server;
  final String path;

  @override
  State<BrowserPage> createState() => _BrowserPageState();
}

class _BrowserPageState extends State<BrowserPage> {
  late final WebDavClient _client;
  late final DolbyVisionProbe _dvProbe;
  late String _path;

  List<WebDavEntry>? _entries;
  String? _error;
  bool _loading = false;
  bool _searching = false;
  bool _grid = false;
  String _query = '';
  _SortMode _sort = _SortMode.name;

  final _searchController = TextEditingController();

  /// 详情弹窗里每重建一次都会重新 build，这里把 Future 存下来，
  /// 免得「检测中…」反复闪。
  final Map<String, Future<DolbyVisionInfo?>> _dvFutures = {};

  @override
  void initState() {
    super.initState();
    _client = WebDavClient(widget.server);
    _dvProbe = DolbyVisionProbe(_client);
    _path = widget.path;
    _load();
  }

  @override
  void dispose() {
    _searchController.dispose();
    _client.dispose();
    super.dispose();
  }

  bool get _isRoot => _path == '/' || _path.isEmpty;

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final list = await _client.list(_path);
      if (!mounted) return;
      setState(() {
        _entries = list;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
        _entries ??= <WebDavEntry>[];
      });
    }
  }

  void _enter(WebDavEntry dir) {
    setState(() {
      _path = dir.path;
      _entries = null;
      _query = '';
      _searchController.clear();
      _searching = false;
    });
    _load();
  }

  void _goUp() {
    if (_isRoot) return;
    final segs = _path.split('/').where((s) => s.isNotEmpty).toList();
    if (segs.isNotEmpty) segs.removeLast();
    setState(() {
      _path = segs.isEmpty ? '/' : '/${segs.join('/')}';
      _entries = null;
    });
    _load();
  }

  void _goTo(String path) {
    setState(() {
      _path = path;
      _entries = null;
    });
    _load();
  }

  List<WebDavEntry> get _visible {
    var list = List<WebDavEntry>.from(_entries ?? const []);
    if (_query.isNotEmpty) {
      final q = _query.toLowerCase();
      list = list.where((e) => e.name.toLowerCase().contains(q)).toList();
    }
    switch (_sort) {
      case _SortMode.name:
        list.sort((a, b) {
          if (a.isDirectory != b.isDirectory) return a.isDirectory ? -1 : 1;
          return a.name.toLowerCase().compareTo(b.name.toLowerCase());
        });
      case _SortMode.size:
        list.sort((a, b) => b.size.compareTo(a.size));
      case _SortMode.modified:
        list.sort((a, b) {
          final at = a.modified?.millisecondsSinceEpoch ?? 0;
          final bt = b.modified?.millisecondsSinceEpoch ?? 0;
          return bt.compareTo(at);
        });
    }
    return list;
  }

  void _openEntry(WebDavEntry entry) {
    if (entry.isDirectory) {
      _enter(entry);
      return;
    }
    if (!entry.isPlayable) {
      _toast('这个格式播放器不支持：.${entry.extension}');
      return;
    }

    final playlist = _visible.where((e) => e.isPlayable).toList();
    final index = playlist.indexWhere((e) => e.path == entry.path);
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => PlayerPage(
          server: widget.server,
          playlist: playlist.isEmpty ? [entry] : playlist,
          initialIndex: index < 0 ? 0 : index,
          allEntries: _entries ?? const [],
        ),
      ),
    );
  }

  void _toast(String message) {
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final crumbs = _path.split('/').where((s) => s.isNotEmpty).toList();

    return PopScope(
      canPop: _isRoot,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) _goUp();
      },
      child: Scaffold(
        appBar: AppBar(
          titleSpacing: 0,
          title: _searching
              ? TextField(
                  controller: _searchController,
                  autofocus: true,
                  decoration: const InputDecoration(
                    hintText: '在当前文件夹搜索…',
                    border: InputBorder.none,
                    filled: false,
                  ),
                  onChanged: (v) => setState(() => _query = v),
                )
              : Text(
                  crumbs.isEmpty ? widget.server.name : crumbs.last,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
          actions: [
            IconButton(
              tooltip: '搜索',
              icon: Icon(_searching ? Icons.close_rounded : Icons.search_rounded),
              onPressed: () {
                setState(() {
                  _searching = !_searching;
                  if (!_searching) {
                    _query = '';
                    _searchController.clear();
                  }
                });
              },
            ),
            PopupMenuButton<_SortMode>(
              tooltip: '排序',
              icon: const Icon(Icons.sort_rounded),
              onSelected: (v) => setState(() => _sort = v),
              itemBuilder: (_) => const [
                PopupMenuItem(value: _SortMode.name, child: Text('按名称')),
                PopupMenuItem(value: _SortMode.size, child: Text('按大小')),
                PopupMenuItem(value: _SortMode.modified, child: Text('按时间')),
              ],
            ),
            IconButton(
              tooltip: '切换视图',
              icon: Icon(_grid ? Icons.view_list_rounded : Icons.grid_view_rounded),
              onPressed: () => setState(() => _grid = !_grid),
            ),
          ],
        ),
        body: Column(
          children: [
            _Breadcrumbs(
              serverName: widget.server.name,
              segments: crumbs,
              onTap: (depth) {
                if (depth == 0) {
                  _goTo('/');
                } else {
                  _goTo('/${crumbs.take(depth).join('/')}');
                }
              },
            ),
            const Divider(height: 1),
            Expanded(child: _buildBody()),
          ],
        ),
      ),
    );
  }

  Widget _buildBody() {
    if (_loading && _entries == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null && (_entries?.isEmpty ?? true)) {
      return _ErrorView(message: _error!, onRetry: _load);
    }

    final items = _visible;
    if (items.isEmpty) {
      return RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          children: [
            SizedBox(height: MediaQuery.of(context).size.height * 0.22),
            Icon(Icons.folder_open_rounded,
                size: 46, color: Colors.white.withValues(alpha: 0.2)),
            const SizedBox(height: 14),
            Center(
              child: Text(
                _query.isEmpty ? '这个文件夹是空的' : '没有匹配「$_query」的内容',
                style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.45), fontSize: 14),
              ),
            ),
          ],
        ),
      );
    }

    if (_grid) {
      return RefreshIndicator(
        onRefresh: _load,
        child: GridView.builder(
          padding: const EdgeInsets.all(16),
          gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: 190,
            mainAxisSpacing: 12,
            crossAxisSpacing: 12,
            childAspectRatio: 1.35,
          ),
          itemCount: items.length,
          itemBuilder: (context, i) => _GridTile(
            entry: items[i],
            onTap: () => _openEntry(items[i]),
            onLongPress: () => _showDetails(items[i]),
          ),
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: _load,
      child: ListView.separated(
        physics: const AlwaysScrollableScrollPhysics(),
        itemCount: items.length,
        separatorBuilder: (_, __) => const Divider(height: 1, indent: 76),
        itemBuilder: (context, i) => _EntryTile(
          entry: items[i],
          serverId: widget.server.id,
          onTap: () => _openEntry(items[i]),
          onLongPress: () => _showDetails(items[i]),
        ),
      ),
    );
  }

  void _showDetails(WebDavEntry entry) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: kSurface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(22, 18, 22, 22),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(entry.name,
                  style: const TextStyle(
                      fontSize: 16, fontWeight: FontWeight.w600)),
              const SizedBox(height: 12),
              _kv('路径', entry.path),
              if (!entry.isDirectory) _kv('大小', formatBytes(entry.size)),
              if (entry.modified != null) _kv('修改时间', formatDate(entry.modified)),
              if (entry.contentType != null) _kv('类型', entry.contentType!),
              if (entry.isPlayable)
                FutureBuilder<DolbyVisionInfo?>(
                  // 长按详情才扫，列表里不预先探测——一部片扫 3MB，
                  // 一屏 50 个文件就是 150MB 流量
                  future: _dvFutures.putIfAbsent(
                    entry.path,
                    () => _dvProbe.probe(entry.path, fileSize: entry.size),
                  ),
                  builder: (context, snap) {
                    if (snap.connectionState != ConnectionState.done) {
                      return _kv('杜比视界', '检测中…');
                    }
                    final dv = snap.data;
                    if (dv == null) return _kv('杜比视界', '未检测到');
                    return _kv(
                      '杜比视界',
                      '${dv.profileLabel} · ${dv.levelLabel} · ${dv.layerLabel}',
                    );
                  },
                ),
              const SizedBox(height: 16),
              Row(
                children: [
                  if (entry.isPlayable)
                    Expanded(
                      child: FilledButton.icon(
                        onPressed: () {
                          Navigator.pop(ctx);
                          _openEntry(entry);
                        },
                        icon: const Icon(Icons.play_arrow_rounded),
                        label: const Text('播放'),
                      ),
                    ),
                  if (entry.isPlayable) const SizedBox(width: 10),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () {
                        Clipboard.setData(
                            ClipboardData(text: _client.urlForPath(entry.path)));
                        Navigator.pop(ctx);
                        _toast('直链已复制（部分服务器需要带账号访问）');
                      },
                      icon: const Icon(Icons.link_rounded, size: 18),
                      label: const Text('复制直链'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _kv(String k, String v) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 76,
              child: Text(k,
                  style: TextStyle(
                      fontSize: 12.5,
                      color: Colors.white.withValues(alpha: 0.4))),
            ),
            Expanded(
              child: Text(v,
                  style: const TextStyle(fontSize: 12.5, height: 1.5)),
            ),
          ],
        ),
      );
}

class _Breadcrumbs extends StatelessWidget {
  const _Breadcrumbs({
    required this.serverName,
    required this.segments,
    required this.onTap,
  });

  final String serverName;
  final List<String> segments;
  final ValueChanged<int> onTap;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 44,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        children: [
          _crumb(context, serverName, 0, segments.isEmpty),
          for (var i = 0; i < segments.length; i++) ...[
            Icon(Icons.chevron_right_rounded,
                size: 16, color: Colors.white.withValues(alpha: 0.25)),
            _crumb(context, segments[i], i + 1, i == segments.length - 1),
          ],
        ],
      ),
    );
  }

  Widget _crumb(BuildContext context, String text, int depth, bool current) {
    return Center(
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: () => onTap(depth),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          child: Text(
            text,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: current ? FontWeight.w600 : FontWeight.w400,
              color: current ? Colors.white : Colors.white.withValues(alpha: 0.5),
            ),
          ),
        ),
      ),
    );
  }
}

class _EntryTile extends StatelessWidget {
  const _EntryTile({
    required this.entry,
    required this.serverId,
    required this.onTap,
    required this.onLongPress,
  });

  final WebDavEntry entry;
  final String serverId;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  @override
  Widget build(BuildContext context) {
    final store = context.watch<AppStore>();
    final progress =
        entry.isPlayable ? store.progressFor(serverId, entry.path) : null;

    return ListTile(
      onTap: onTap,
      onLongPress: onLongPress,
      contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 6),
      leading: _EntryIcon(entry: entry),
      title: Text(
        entry.name,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontSize: 14.5, height: 1.3),
      ),
      subtitle: Padding(
        padding: const EdgeInsets.only(top: 4),
        child: Row(
          children: [
            if (entry.isDirectory)
              Text('文件夹',
                  style: TextStyle(
                      fontSize: 11.5,
                      color: Colors.white.withValues(alpha: 0.4)))
            else ...[
              Text(
                formatBytes(entry.size),
                style: TextStyle(
                    fontSize: 11.5,
                    color: Colors.white.withValues(alpha: 0.4)),
              ),
              if (entry.modified != null) ...[
                Text(' · ',
                    style: TextStyle(
                        fontSize: 11.5,
                        color: Colors.white.withValues(alpha: 0.25))),
                Text(
                  formatDate(entry.modified),
                  style: TextStyle(
                      fontSize: 11.5,
                      color: Colors.white.withValues(alpha: 0.4)),
                ),
              ],
            ],
            if (progress != null && progress.progress > 0.01) ...[
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                decoration: BoxDecoration(
                  color: kAccent.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(5),
                ),
                child: Text(
                  '已看 ${(progress.progress * 100).toStringAsFixed(0)}%',
                  style: const TextStyle(
                      fontSize: 10, color: kAccent, height: 1.6),
                ),
              ),
            ],
          ],
        ),
      ),
      trailing: entry.isDirectory
          ? Icon(Icons.chevron_right_rounded,
              color: Colors.white.withValues(alpha: 0.3))
          : null,
    );
  }
}

class _GridTile extends StatelessWidget {
  const _GridTile({
    required this.entry,
    required this.onTap,
    required this.onLongPress,
  });

  final WebDavEntry entry;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: kSurface,
      borderRadius: BorderRadius.circular(14),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _EntryIcon(entry: entry, size: 38),
              const Spacer(),
              Text(
                entry.name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12.5, height: 1.3),
              ),
              const SizedBox(height: 3),
              Text(
                entry.isDirectory ? '文件夹' : formatBytes(entry.size),
                style: TextStyle(
                    fontSize: 10.5,
                    color: Colors.white.withValues(alpha: 0.35)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _EntryIcon extends StatelessWidget {
  const _EntryIcon({required this.entry, this.size = 44});

  final WebDavEntry entry;
  final double size;

  @override
  Widget build(BuildContext context) {
    late final IconData icon;
    late final Color color;

    if (entry.isDirectory) {
      icon = Icons.folder_rounded;
      color = const Color(0xFFFFC062);
    } else if (entry.isVideo) {
      icon = Icons.movie_rounded;
      color = kAccent;
    } else if (entry.isSubtitle) {
      icon = Icons.subtitles_rounded;
      color = const Color(0xFF4FD1C5);
    } else if (entry.isAudio) {
      icon = Icons.audiotrack_rounded;
      color = const Color(0xFF7BD88F);
    } else {
      icon = Icons.insert_drive_file_rounded;
      color = Colors.white54;
    }

    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(size * 0.3),
      ),
      child: Icon(icon, color: color, size: size * 0.52),
    );
  }
}

class _ErrorView extends StatelessWidget {
  const _ErrorView({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.cloud_off_rounded,
                size: 48, color: Colors.white.withValues(alpha: 0.25)),
            const SizedBox(height: 16),
            Text(
              message,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 13,
                height: 1.6,
                color: Colors.white.withValues(alpha: 0.55),
              ),
            ),
            const SizedBox(height: 20),
            OutlinedButton.icon(
              onPressed: onRetry,
              icon: const Icon(Icons.refresh_rounded, size: 18),
              label: const Text('重试'),
            ),
          ],
        ),
      ),
    );
  }
}
