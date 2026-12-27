import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

/// 系统 HTTP 代理（通用能力，不绑定扩展）：Android 侧 MainActivity 的
/// system_proxy 通道按 LinkProperties.httpProxy → ProxySelector →
/// JVM 属性的顺序读出系统代理（Wi-Fi 代理 / Clash 等 VPN 的
/// setHttpProxy 都落在第一项）。Dart 的 HttpClient 不会自动跟随，
/// 扩展请求与扩展导入拉取都必须显式装上 [SystemProxy.findProxy]，
/// 否则系统代理模式下请求直连、被站点按出口 IP 拦截（403）。
///
/// 刷新策略：请求前 [SystemProxy.ensureFresh] 节流刷新（5 秒内只读
/// 一次通道），切换代理 App / 节点无需重启。通道读失败保留上次
/// 路由，不静默掉回直连；只有明确读到「无代理」才清除。无系统
/// 代理时回退环境变量（桌面/开发环境），回环地址永远直连。

/// 一次系统代理读取结果。host 为空表示无 HTTP 代理
/// （type 为 none / pac）。
class SystemProxyInfo {
  const SystemProxyInfo({
    this.host,
    this.port = 0,
    this.nonProxyHosts = '',
    this.source = '',
    this.type = 'none',
  });

  final String? host;
  final int port;

  /// `|` 或 `,` 分隔的排除名单，条目可为精确 host、`*.example.com`、
  /// `.example.com` 或 `*`（Java http.nonProxyHosts 习惯）。
  final String nonProxyHosts;

  /// 来源说明（系统网络代理 / ProxySelector / 系统属性），日志用。
  final String source;

  /// http | pac | none
  final String type;

  bool get hasProxy =>
      host != null && host!.trim().isNotEmpty && port > 0 && port <= 65535;

  String get description => hasProxy
      ? '经代理 ${host!.trim()}:$port${source.isEmpty ? '' : '（$source）'}'
      : type == 'pac'
      ? '直连（系统为 PAC 代理，暂不支持）'
      : '直连（无系统 HTTP 代理）';

  static SystemProxyInfo fromChannel(Map<dynamic, dynamic>? raw) {
    if (raw == null) return const SystemProxyInfo();
    final host = raw['host']?.toString().trim();
    return SystemProxyInfo(
      host: (host == null || host.isEmpty) ? null : host,
      port: (raw['port'] as num?)?.toInt() ?? 0,
      nonProxyHosts: raw['nonProxyHosts']?.toString() ?? '',
      source: raw['source']?.toString() ?? '',
      type: raw['type']?.toString() ?? 'none',
    );
  }
}

/// 一次请求的实际路由：findProxy 指令 + 日志说明。
class ProxyRoute {
  const ProxyRoute(this.directive, this.description);

  /// HttpClient.findProxy 返回值：`PROXY host:port` 或 `DIRECT`。
  final String directive;

  /// 如「经代理 127.0.0.1:7890（系统网络代理）」/「直连（无系统 HTTP 代理）」。
  final String description;

  bool get viaProxy => directive.startsWith('PROXY ');
}

/// host 是否命中 nonProxyHosts 名单（纯函数，可测）。
bool hostMatchesNonProxy(String host, String nonProxyHosts) {
  final h = host.trim().toLowerCase();
  if (h.isEmpty) return false;
  for (final raw in nonProxyHosts.split(RegExp(r'[|,]'))) {
    final pattern = raw.trim().toLowerCase();
    if (pattern.isEmpty) continue;
    if (pattern == '*') return true;
    if (pattern.startsWith('*.')) {
      final suffix = pattern.substring(1); // .example.com
      if (h.endsWith(suffix)) return true;
    } else if (pattern.startsWith('.')) {
      if (h == pattern.substring(1) || h.endsWith(pattern)) return true;
    } else if (pattern.startsWith('*')) {
      if (h.endsWith(pattern.substring(1))) return true;
    } else if (h == pattern) {
      return true;
    }
  }
  return false;
}

bool _isLoopback(String host) {
  final h = host.trim().toLowerCase();
  return h == 'localhost' ||
      h.endsWith('.localhost') ||
      h == '::1' ||
      h == '[::1]' ||
      h.startsWith('127.');
}

/// 环境变量代理（http_proxy/https_proxy/all_proxy + no_proxy），
/// 纯函数：无系统代理时的回退，桌面/开发环境用。
ProxyRoute? _envRoute(Uri url, Map<String, String> env) {
  String? pick(List<String> keys) {
    for (final k in keys) {
      final v = env[k]?.trim();
      if (v != null && v.isNotEmpty) return v;
    }
    return null;
  }

  final noProxy = pick(['no_proxy', 'NO_PROXY']) ?? '';
  if (hostMatchesNonProxy(url.host, noProxy)) {
    return const ProxyRoute('DIRECT', '直连（no_proxy 排除）');
  }
  final raw = url.scheme == 'https'
      ? pick(['https_proxy', 'HTTPS_PROXY', 'all_proxy', 'ALL_PROXY'])
      : pick(['http_proxy', 'HTTP_PROXY', 'all_proxy', 'ALL_PROXY']);
  if (raw == null) return null;
  final uri = Uri.tryParse(raw.contains('://') ? raw : 'http://$raw');
  if (uri == null || uri.host.isEmpty) return null;
  // 只支持 HTTP 代理；socks 等不冒充 HTTP 代理交给 HttpClient。
  if (uri.scheme != 'http' && uri.scheme != 'https') return null;
  final port = uri.hasPort ? uri.port : 8080;
  return ProxyRoute('PROXY ${uri.host}:$port', '经代理 ${uri.host}:$port（环境变量）');
}

/// 计算某 URL 的实际路由（纯函数，可测）：回环直连 → 系统代理
/// （含 nonProxyHosts 排除）→ 环境变量 → 直连。
ProxyRoute proxyRouteFor(
  Uri url,
  SystemProxyInfo? info, {
  Map<String, String>? environment,
}) {
  if (_isLoopback(url.host)) {
    return const ProxyRoute('DIRECT', '直连（回环地址）');
  }
  if (info != null && info.hasProxy) {
    if (hostMatchesNonProxy(url.host, info.nonProxyHosts)) {
      return const ProxyRoute('DIRECT', '直连（nonProxyHosts 排除）');
    }
    return ProxyRoute(
      'PROXY ${info.host!.trim()}:${info.port}',
      info.description,
    );
  }
  final env = _envRoute(url, environment ?? Platform.environment);
  if (env != null) return env;
  return ProxyRoute('DIRECT', info?.description ?? '直连（无系统 HTTP 代理）');
}

class SystemProxy {
  SystemProxy._();

  static const MethodChannel _channel = MethodChannel(
    'com.moli.reader/system_proxy',
  );
  static const Duration _minInterval = Duration(seconds: 5);

  static SystemProxyInfo? _info;
  static DateTime? _lastAttempt;
  static Future<void>? _inFlight;

  /// 最近一次读到的系统代理（null = 还没读到）。
  static SystemProxyInfo? get current => _info;

  /// 状态说明（日志/诊断用）。
  static String get status => _info?.description ?? '尚未检测系统代理（按环境变量/直连）';

  /// 请求前调用：节流刷新缓存（5 秒内不重复读通道）。
  static Future<void> ensureFresh() {
    final last = _lastAttempt;
    if (last != null && DateTime.now().difference(last) < _minInterval) {
      return Future.value();
    }
    return _inFlight ??= _read().whenComplete(() => _inFlight = null);
  }

  static Future<void> _read() async {
    _lastAttempt = DateTime.now();
    try {
      final raw = await _channel
          .invokeMethod<Map<dynamic, dynamic>>('getProxy')
          .timeout(const Duration(milliseconds: 900));
      // 明确读到结果（含无代理）才更新；通道异常保留上次路由。
      _info = SystemProxyInfo.fromChannel(raw);
    } catch (_) {
      // 非 Android / 通道未注册 / 超时：保留旧值，回退环境变量/直连。
    }
  }

  /// 某 URL 的实际路由（用当前缓存，不触发刷新）。
  static ProxyRoute routeFor(Uri url) => proxyRouteFor(url, _info);

  /// HttpClient.findProxy 回调。
  static String findProxy(Uri url) => routeFor(url).directive;

  /// 给 HttpClient 装上系统代理路由。
  static void applyTo(HttpClient client) {
    client.findProxy = findProxy;
  }

  /// 测试注入：直接设定缓存并视为刚刷新过。
  static void debugSetInfo(SystemProxyInfo? info) {
    _info = info;
    _lastAttempt = DateTime.now();
  }

  static void resetForTest() {
    _info = null;
    _lastAttempt = null;
    _inFlight = null;
  }
}
