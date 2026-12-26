import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'manual_proxy_config.dart';
import 'source_http.dart';

/// Discovers the Android system HTTP proxy and installs it into
/// [SourceHttp]. The built-in WebView picks up the system proxy by
/// itself; Dart's [HttpClient] does not, so every book-source request
/// would otherwise bypass an HTTP-proxy app and fail on proxy-only sites.
///
/// TUN-mode VPNs (Clash/Mihomo default) usually expose no HTTP proxy at
/// all: traffic is captured at the IP layer and DNS answers are Fake-IPs,
/// which the network guard prefers so the tunnel can recover the domain.
/// In that mode [status] legitimately reads 直连 here while the
/// recent-route diagnostics show `VPN/TUN Fake-IP …` per request.
///
/// Refresh policy: once at startup, again whenever the app returns to
/// the foreground, and (throttled to [_minInterval]) before book-source
/// requests via [SourceHttp.proxyRefresher]. Toggling a proxy app or
/// switching nodes therefore takes effect without restarting Moli. A
/// failed channel read keeps the previous routing instead of silently
/// dropping to direct; only an explicit "no proxy" answer clears it.
class SourceSystemProxy {
  SourceSystemProxy._();

  static const MethodChannel _channel = MethodChannel(
    'com.moli.reader/system_proxy',
  );

  static const Duration _minInterval = Duration(seconds: 5);

  /// Observable status line for Settings → 书源 → 代理状态.
  static final ValueNotifier<String> status = ValueNotifier<String>('尚未检测');

  static bool _loaded = false;
  static DateTime? _lastRead;
  static Future<void>? _inFlight;
  static _ResumeObserver? _observer;

  static void reset() {
    _loaded = false;
    _lastRead = null;
  }

  static Future<void> ensureLoaded({bool force = false}) async {
    SourceHttp.proxyRefresher = refreshIfStale;
    _observer ??= _ResumeObserver()..attach();
    if (_loaded && !force) return;
    await _read();
  }

  /// Throttled refresh used before source requests and on resume.
  static Future<void> refreshIfStale() async {
    final last = _lastRead;
    if (last != null && DateTime.now().difference(last) < _minInterval) {
      return;
    }
    await _read();
  }

  /// Unthrottled refresh for the Settings diagnostics row tap.
  static Future<void> refreshNow() => _read();

  static Future<void> _read() {
    return _inFlight ??= _doRead().whenComplete(() => _inFlight = null);
  }

  static Future<void> _doRead() async {
    _lastRead = DateTime.now();
    try {
      final raw = await _channel
          .invokeMethod<Map<dynamic, dynamic>>('getProxy')
          .timeout(const Duration(milliseconds: 900));
      _loaded = true;
      final host = raw?['host']?.toString().trim() ?? '';
      final port = (raw?['port'] as num?)?.toInt() ?? 0;
      final source = raw?['source']?.toString() ?? '';
      if (host.isNotEmpty && port > 0 && port <= 65535) {
        SourceHttp.setProxy((
          host: host,
          port: port,
        ), nonProxyHosts: raw?['nonProxyHosts']?.toString() ?? '');
        status.value =
            '${SourceHttp.proxyDescription}${source.isEmpty ? '' : '（$source）'}';
      } else {
        SourceHttp.setProxy(null);
        // 手动代理/强制直连时状态行显示实际生效的路由，而非系统值。
        status.value = SourceHttp.manualProxy.mode != ManualProxyMode.system
            ? SourceHttp.proxyDescription
            : raw?['type']?.toString() == 'pac'
            ? '系统为 PAC 代理（书源暂不支持，按直连）'
            : '直连（无系统 HTTP 代理）';
      }
    } catch (_) {
      if (!_loaded) status.value = '直连（无系统 HTTP 代理）';
    }
  }
}

class _ResumeObserver with WidgetsBindingObserver {
  void attach() => WidgetsBinding.instance.addObserver(this);

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(SourceSystemProxy.refreshIfStale());
    }
  }
}
