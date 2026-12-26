import 'package:flutter/services.dart';

import 'source_http.dart';

/// Discovers the Android system HTTP proxy once at startup and installs it
/// into [SourceHttp]. The built-in WebView picks up the system proxy by
/// itself; Dart's [HttpClient] does not, so every book-source request would
/// otherwise bypass a VPN/HTTP-proxy app and fail on proxy-only sites.
///
/// Also refreshes on demand (e.g. when the user toggles their proxy app)
/// because [ensureLoaded] can be called again after [reset].
class SourceSystemProxy {
  SourceSystemProxy._();

  static const MethodChannel _channel = MethodChannel(
    'com.moli.reader/system_proxy',
  );

  static bool _loaded = false;

  static void reset() => _loaded = false;

  static Future<void> ensureLoaded({bool force = false}) async {
    if (_loaded && !force) return;
    _loaded = true;
    try {
      final raw = await _channel
          .invokeMethod<Map<dynamic, dynamic>>('getProxy')
          .timeout(const Duration(milliseconds: 900));
      final host = raw?['host']?.toString().trim() ?? '';
      final port = (raw?['port'] as num?)?.toInt() ?? 0;
      if (host.isNotEmpty && port > 0 && port <= 65535) {
        SourceHttp.proxyOverride = (host: host, port: port);
        SourceHttp.proxyNonProxyHosts = raw?['nonProxyHosts']?.toString() ?? '';
      } else {
        SourceHttp.proxyOverride = null;
        SourceHttp.proxyNonProxyHosts = '';
      }
    } catch (_) {
      // Desktop / test builds have no Android channel: keep direct mode.
    }
  }
}
