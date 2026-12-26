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

  /// Test seam for [setCookies].
  static Future<bool> Function(String url, String cookieHeader)?
  setOverrideForTest;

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

  /// Writes a `name=value; name2=value2` cookie header into the
  /// WebView cookie store for [url] (jar → WebView direction, so a
  /// source login session applies inside the WebView channel).
  /// Returns false when the platform channel is unavailable.
  static Future<bool> setCookies(String url, String cookieHeader) async {
    final override = setOverrideForTest;
    if (override != null) return override(url, cookieHeader);
    try {
      final result = await _channel.invokeMethod<bool>('setCookies', {
        'url': url,
        'cookies': cookieHeader,
      });
      return result ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }
}
