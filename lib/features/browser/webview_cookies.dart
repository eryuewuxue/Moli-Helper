import 'package:flutter/services.dart';

/// Reads WebView cookies through Android's native
/// `CookieManager`, which — unlike `document.cookie` — also
/// returns HttpOnly cookies, so WebView login sessions land in
/// the source cookie jar complete (Legado does the same).
///
/// Returns the `name=value; name2=value2` string for [url], or
/// null when the platform channel is unavailable (non-Android,
/// tests) so callers can fall back to `document.cookie`.
class WebViewCookies {
  WebViewCookies._();

  static const MethodChannel _channel = MethodChannel(
    'com.moli.reader/webview_cookies',
  );

  /// Test seam.
  static Future<String?> Function(String url)? overrideForTest;

  static Future<String?> getCookies(String url) async {
    final override = overrideForTest;
    if (override != null) return override(url);
    try {
      final result = await _channel.invokeMethod<String>('getCookies', {
        'url': url,
      });
      final cookies = result?.trim() ?? '';
      return cookies.isEmpty ? null : cookies;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }
}
