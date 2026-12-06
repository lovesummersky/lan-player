import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/theme.dart';
import '../data/app_store.dart';
import '../data/server_config.dart';
import '../data/webdav_client.dart';

class ServerEditPage extends StatefulWidget {
  const ServerEditPage({super.key, this.server});

  final ServerConfig? server;

  @override
  State<ServerEditPage> createState() => _ServerEditPageState();
}

class _ServerEditPageState extends State<ServerEditPage> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _name;
  late final TextEditingController _url;
  late final TextEditingController _user;
  late final TextEditingController _pass;

  bool _allowInsecure = false;
  bool _testing = false;
  String? _testResult;
  bool _testOk = false;

  @override
  void initState() {
    super.initState();
    final s = widget.server;
    _name = TextEditingController(text: s?.name ?? '');
    _url = TextEditingController(text: s?.baseUrl ?? '');
    _user = TextEditingController(text: s?.username ?? '');
    _pass = TextEditingController(text: s?.password ?? '');
    _allowInsecure = s?.allowInsecureTls ?? false;
  }

  @override
  void dispose() {
    _name.dispose();
    _url.dispose();
    _user.dispose();
    _pass.dispose();
    super.dispose();
  }

  ServerConfig _build() {
    final url = ServerConfig.normalizeUrl(_url.text);
    var name = _name.text.trim();
    if (name.isEmpty) {
      final host = Uri.tryParse(url)?.host ?? url;
      name = host.isEmpty ? 'WebDAV' : host;
    }
    return ServerConfig(
      id: widget.server?.id ??
          DateTime.now().microsecondsSinceEpoch.toString(),
      name: name,
      baseUrl: url,
      username: _user.text.trim(),
      password: _pass.text,
      allowInsecureTls: _allowInsecure,
    );
  }

  Future<void> _test() async {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    setState(() {
      _testing = true;
      _testResult = null;
    });

    final client = WebDavClient(_build());
    try {
      final info = await client.testConnection();
      if (mounted) {
        setState(() {
          _testOk = true;
          _testResult = info;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _testOk = false;
          _testResult = e.toString();
        });
      }
    } finally {
      client.dispose();
      if (mounted) setState(() => _testing = false);
    }
  }

  Future<void> _save() async {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    final server = _build();
    // 存到本地：不落盘的话重启 app 服务器就丢了
    await context.read<AppStore>().saveServer(server);
    if (mounted) Navigator.of(context).pop(server);
  }

  @override
  Widget build(BuildContext context) {
    final isEdit = widget.server != null;

    return Scaffold(
      appBar: AppBar(title: Text(isEdit ? '编辑服务器' : '添加服务器')),
      body: Form(
        key: _formKey,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
          children: [
            _label('服务器地址'),
            TextFormField(
              controller: _url,
              keyboardType: TextInputType.url,
              autocorrect: false,
              decoration: const InputDecoration(
                hintText: 'http://192.168.1.10:5005',
                prefixIcon: Icon(Icons.link_rounded),
              ),
              validator: (v) {
                if (v == null || v.trim().isEmpty) return '地址不能为空';
                final url = ServerConfig.normalizeUrl(v);
                final uri = Uri.tryParse(url);
                if (uri == null || uri.host.isEmpty) return '地址格式不对';
                return null;
              },
              onChanged: (_) => setState(() => _testResult = null),
            ),
            const SizedBox(height: 8),
            Text(
              '群晖：http://IP:5005  威联通：http://IP:5005  Alist：http://IP:5244/dav',
              style: TextStyle(
                  fontSize: 11.5, color: Colors.white.withValues(alpha: 0.35)),
            ),
            if (_url.text.trim().toLowerCase().startsWith('https://') &&
                !_allowInsecure)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Row(
                  children: [
                    Icon(Icons.info_outline_rounded,
                        size: 14, color: Colors.amber.withValues(alpha: 0.85)),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        'https 地址：NAS 基本都用自签名证书，记得打开下面的开关',
                        style: TextStyle(
                            fontSize: 11.5,
                            color: Colors.amber.withValues(alpha: 0.85)),
                      ),
                    ),
                  ],
                ),
              ),
            const SizedBox(height: 20),
            _label('名称（可选）'),
            TextFormField(
              controller: _name,
              decoration: const InputDecoration(
                hintText: '家里的 NAS',
                prefixIcon: Icon(Icons.badge_outlined),
              ),
            ),
            const SizedBox(height: 20),
            _label('用户名'),
            TextFormField(
              controller: _user,
              autocorrect: false,
              decoration: const InputDecoration(
                hintText: '匿名访问可留空',
                prefixIcon: Icon(Icons.person_outline_rounded),
              ),
            ),
            const SizedBox(height: 20),
            _label('密码'),
            TextFormField(
              controller: _pass,
              obscureText: true,
              decoration: const InputDecoration(
                hintText: '••••••',
                prefixIcon: Icon(Icons.lock_outline_rounded),
              ),
            ),
            const SizedBox(height: 12),
            SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              value: _allowInsecure,
              activeThumbColor: kAccent,
              title: const Text('允许自签名 HTTPS 证书', style: TextStyle(fontSize: 14)),
              subtitle: Text(
                'NAS 默认证书不被信任时打开',
                style: TextStyle(
                    fontSize: 12, color: Colors.white.withValues(alpha: 0.4)),
              ),
              onChanged: (v) => setState(() => _allowInsecure = v),
            ),
            if (_testResult != null) ...[
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: (_testOk ? const Color(0xFF2ECC71) : Colors.redAccent)
                      .withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      _testOk
                          ? Icons.check_circle_outline_rounded
                          : Icons.error_outline_rounded,
                      size: 18,
                      color: _testOk
                          ? const Color(0xFF2ECC71)
                          : Colors.redAccent,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        _testResult!,
                        style: const TextStyle(fontSize: 12.5, height: 1.5),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 26),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _testing ? null : _test,
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, 50),
                      side: BorderSide(color: Colors.white.withValues(alpha: 0.14)),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14)),
                    ),
                    icon: _testing
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.wifi_tethering_rounded, size: 18),
                    label: Text(_testing ? '测试中…' : '测试连接'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton(
                    onPressed: _save,
                    child: Text(isEdit ? '保存' : '保存并进入'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _label(String text) => Padding(
        padding: const EdgeInsets.only(bottom: 8, left: 4),
        child: Text(
          text,
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w500,
            color: Colors.white.withValues(alpha: 0.55),
          ),
        ),
      );
}
