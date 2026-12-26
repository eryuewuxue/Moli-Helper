import 'dart:convert';
import 'dart:io';

/// App 内手动代理（批次5）。
///
/// 优先级（高→低）：书源 URL 选项里自带的 `proxy`（单请求）＞
/// 这里的手动设置 ＞ Android 系统代理 ＞ 直连。
/// 模式：[ManualProxyMode.system] 跟随系统（默认，原有行为）；
/// [ManualProxyMode.direct] 强制直连（忽略系统代理）；
/// [ManualProxyMode.manual] 手动 HTTP / SOCKS5。
///
/// 手动代理是用户自己填的（常见 127.0.0.1:7890 的 Clash/Mihomo），
/// 因此允许回环/局域网地址——与书源自带代理（不可信、只许公网）
/// 不同；目标站点仍受网络守卫校验，不会因此打开内网访问。
/// HTTP 代理暂不支持账号密码（Dart HttpClient 的代理凭据需 realm
/// 匹配，无法可靠预填）；需要认证时用 SOCKS5（支持账号密码）。
/// 密码随设置存 app_settings（与登录信息同级），完整备份会包含它，
/// 设置页有明示。
enum ManualProxyMode { system, direct, manual }

enum ManualProxyType { http, socks5 }

class ManualProxyConfig {
  const ManualProxyConfig({
    this.mode = ManualProxyMode.system,
    this.type = ManualProxyType.http,
    this.host = '',
    this.port = 0,
    this.username = '',
    this.password = '',
    this.nonProxyHosts = '',
  });

  final ManualProxyMode mode;
  final ManualProxyType type;
  final String host;
  final int port;
  final String username;
  final String password;

  /// 不走代理的主机，`|` 或 `,` 分隔，支持 `*.example.com`。
  final String nonProxyHosts;

  bool get isManual => mode == ManualProxyMode.manual;
  bool get isDirect => mode == ManualProxyMode.direct;

  String get authority => host.contains(':') ? '[$host]:$port' : '$host:$port';

  String get description => switch (mode) {
    ManualProxyMode.system => '跟随系统代理',
    ManualProxyMode.direct => '强制直连（忽略系统代理）',
    ManualProxyMode.manual =>
      '手动${type == ManualProxyType.socks5 ? ' SOCKS5' : ' HTTP'} 代理 $authority',
  };

  /// 校验：返回错误文案，null = 可用。仅手动模式校验地址。
  String? validate() {
    if (!isManual) return null;
    final h = host.trim();
    if (h.isEmpty) return '请填写代理主机';
    if (h.contains('://') || h.contains('/') || h.contains(' ')) {
      return '代理主机只填地址，不要带 http:// 或路径';
    }
    if (h.contains('@')) return '账号请填在账号栏，不要写进主机';
    if (port <= 0 || port > 65535) return '代理端口应在 1–65535 之间';
    if (type == ManualProxyType.http && username.trim().isNotEmpty) {
      return 'HTTP 代理暂不支持账号密码，需要认证请改用 SOCKS5';
    }
    if (username.length > 255 || password.length > 255) {
      return '账号或密码过长';
    }
    final literal = InternetAddress.tryParse(h);
    if (literal == null &&
        !RegExp(r'^[A-Za-z0-9._\-]+$').hasMatch(h) &&
        !h.contains(':')) {
      return '代理主机格式不正确';
    }
    return null;
  }

  /// [uri] 是否命中不走代理列表。
  bool bypasses(Uri uri) {
    final host = uri.host.toLowerCase();
    for (final raw in nonProxyHosts.split(RegExp(r'[|,]'))) {
      final pattern = raw.trim().toLowerCase();
      if (pattern.isEmpty) continue;
      if (pattern == host) return true;
      if (pattern.startsWith('*.') && host.endsWith(pattern.substring(1))) {
        return true;
      }
    }
    return false;
  }

  ManualProxyConfig copyWith({
    ManualProxyMode? mode,
    ManualProxyType? type,
    String? host,
    int? port,
    String? username,
    String? password,
    String? nonProxyHosts,
  }) {
    return ManualProxyConfig(
      mode: mode ?? this.mode,
      type: type ?? this.type,
      host: host ?? this.host,
      port: port ?? this.port,
      username: username ?? this.username,
      password: password ?? this.password,
      nonProxyHosts: nonProxyHosts ?? this.nonProxyHosts,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'mode': mode.name,
    'type': type.name,
    'host': host,
    'port': port,
    'username': username,
    'password': password,
    'nonProxyHosts': nonProxyHosts,
  };

  static ManualProxyConfig tryParse(String? raw) {
    if (raw == null || raw.trim().isEmpty) return const ManualProxyConfig();
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return const ManualProxyConfig();
      ManualProxyMode mode = ManualProxyMode.system;
      for (final value in ManualProxyMode.values) {
        if (value.name == decoded['mode']) mode = value;
      }
      var type = ManualProxyType.http;
      for (final value in ManualProxyType.values) {
        if (value.name == decoded['type']) type = value;
      }
      final config = ManualProxyConfig(
        mode: mode,
        type: type,
        host: (decoded['host'] ?? '').toString().trim(),
        port: decoded['port'] is num ? (decoded['port'] as num).toInt() : 0,
        username: (decoded['username'] ?? '').toString(),
        password: (decoded['password'] ?? '').toString(),
        nonProxyHosts: (decoded['nonProxyHosts'] ?? '').toString(),
      );
      // A stored manual config that no longer validates must not
      // silently break every source request: fall back to system.
      if (config.validate() != null) {
        return config.copyWith(mode: ManualProxyMode.system);
      }
      return config;
    } catch (_) {
      return const ManualProxyConfig();
    }
  }

  @override
  bool operator ==(Object other) =>
      other is ManualProxyConfig &&
      other.mode == mode &&
      other.type == type &&
      other.host == host &&
      other.port == port &&
      other.username == username &&
      other.password == password &&
      other.nonProxyHosts == nonProxyHosts;

  @override
  int get hashCode =>
      Object.hash(mode, type, host, port, username, password, nonProxyHosts);
}
