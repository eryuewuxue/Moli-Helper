import 'package:flutter/services.dart';
import 'package:webview_flutter/webview_flutter.dart';

/// 内置浏览器 Cookie 回读回调：官网登录后把当前站点 Cookie
/// 头串同步给打开网页的扩展（batch247）。
typedef BrowserCookieSink = Future<void> Function(Uri url, String cookieHeader);

const _channel = MethodChannel('com.moli.reader/webview_cookies');

/// 读 WebView 在 [url] 下的原始 Cookie 头串。
///
/// Android 走原生 CookieManager.getCookie 原样返回：
/// webview_flutter 的 getCookies 按 `=` 切分只取末段，
/// 登录 token 常含 base64 `=` 填充会被截坏。原生通道
/// 不可用时回退插件解析（值含等号时可能不完整）。
Future<String?> readWebViewCookieHeader(Uri url) async {
  try {
    final raw = await _channel
        .invokeMethod<String>('getCookie', {'url': url.toString()})
        .timeout(const Duration(seconds: 2));
    return raw?.trim();
  } catch (_) {
    try {
      final cookies = await WebViewCookieManager()
          .getCookies(domain: url)
          .timeout(const Duration(seconds: 2));
      if (cookies.isEmpty) return '';
      return cookies.map((c) => '${c.name}=${c.value}').join('; ');
    } catch (_) {
      return null;
    }
  }
}
