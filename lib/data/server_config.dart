import 'dart:convert';

/// 一台 WebDAV 服务器的配置
class ServerConfig {
  const ServerConfig({
    required this.id,
    required this.name,
    required this.baseUrl,
    this.username = '',
    this.password = '',
    this.allowInsecureTls = false,
  });

  final String id;
  final String name;

  /// 形如 http://192.168.1.10:5005/dav
  final String baseUrl;
  final String username;
  final String password;

  /// 允许自签名 HTTPS 证书（群晖 / 威联通默认证书常见）
  final bool allowInsecureTls;

  ServerConfig copyWith({
    String? name,
    String? baseUrl,
    String? username,
    String? password,
    bool? allowInsecureTls,
  }) {
    return ServerConfig(
      id: id,
      name: name ?? this.name,
      baseUrl: baseUrl ?? this.baseUrl,
      username: username ?? this.username,
      password: password ?? this.password,
      allowInsecureTls: allowInsecureTls ?? this.allowInsecureTls,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'baseUrl': baseUrl,
        'username': username,
        // 只做混淆，不做加密：本地配置，别指望它防住拿到设备的人
        'password': base64Encode(utf8.encode(password)),
        'allowInsecureTls': allowInsecureTls,
      };

  factory ServerConfig.fromJson(Map<String, dynamic> json) {
    var pwd = '';
    try {
      pwd = utf8.decode(base64Decode((json['password'] as String?) ?? ''));
    } catch (_) {
      pwd = '';
    }
    return ServerConfig(
      id: json['id'] as String,
      name: (json['name'] as String?) ?? 'WebDAV',
      baseUrl: (json['baseUrl'] as String?) ?? '',
      username: (json['username'] as String?) ?? '',
      password: pwd,
      allowInsecureTls: (json['allowInsecureTls'] as bool?) ?? false,
    );
  }

  /// 补全协议头、去掉末尾斜杠
  static String normalizeUrl(String input) {
    var url = input.trim();
    if (url.isEmpty) return url;
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      url = 'http://$url';
    }
    while (url.endsWith('/')) {
      url = url.substring(0, url.length - 1);
    }
    return url;
  }
}
