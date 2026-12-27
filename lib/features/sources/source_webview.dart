import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../core/app_theme.dart';
import '../../widgets/floating_button.dart';
import '../../widgets/moli_spinner.dart';
import '../browser/webview_cookies.dart';
import 'legado_js_bridge.dart';
import 'source_http.dart';
import 'source_verification.dart' show moliNavigatorKey;

/// Built-in WebView channel for book sources: the Legado `webView`
/// URL option and `java.webView` / `java.webViewGetSource`.
///
/// Isolation contract:
/// * http/https only; local-network hostnames and non-public IP
///   literals are blocked on every navigation, and the initial
///   target's DNS answers are validated public before loading
///   (redirect hostnames are re-checked synchronously; the WebView
///   resolves them itself, so this is a floor, not DNS pinning).
/// * No JavaScript channel/bridge into the app is installed: page JS
///   runs in the WebView sandbox only. Nothing here bypasses a
///   paywall, login or access control — the page loads with the
///   source's own headers/cookies exactly as the site serves it, and
///   a captcha/login wall simply yields that page's source (or a
///   timeout), never a solved challenge.
/// * One load at a time, hard timeout cap, body size cap, and a
///   visible 茉莉 loading capsule with a cancel button while the
///   (otherwise invisible) page loads at full viewport size.
/// * Cookies sync both ways with the source cookie jar: jar cookies
///   are injected before the load, WebView cookies (HttpOnly
///   included, via the native CookieManager) are harvested after.

const int sourceWebViewDefaultTimeoutMs = 120000;
const int sourceWebViewMaxTimeoutMs = 300000;
const int sourceWebViewMaxBodyBytes = 8 * 1024 * 1024;

/// Clamps a requested WebView load budget: default 120 s, hard cap
/// 300 s (anti-hang only; slow sources get ample time), and always room for the post-load [delayMs] plus extraction.
int clampSourceWebViewTimeoutMs(int? requestedMs, {int? delayMs}) {
  var timeout = requestedMs ?? sourceWebViewDefaultTimeoutMs;
  if (timeout < 5000) timeout = 5000;
  if (timeout > sourceWebViewMaxTimeoutMs) {
    timeout = sourceWebViewMaxTimeoutMs;
  }
  final delay = delayMs ?? 0;
  if (delay > 0 && timeout < delay + 5000) {
    timeout = delay + 5000;
    if (timeout > sourceWebViewMaxTimeoutMs) {
      timeout = sourceWebViewMaxTimeoutMs;
    }
  }
  return timeout;
}

/// Decodes a `runJavaScriptReturningResult` value. Android returns
/// JSON-encoded strings (`"abc"`), iOS returns the string itself;
/// numbers/booleans stringify, null/undefined become empty.
String decodeWebViewJsResult(Object? raw) {
  if (raw == null) return '';
  if (raw is String) {
    final text = raw.trim();
    if (text == 'null' || text == 'undefined') return '';
    if (text.length >= 2 && text.startsWith('"') && text.endsWith('"')) {
      try {
        final decoded = jsonDecode(text);
        if (decoded is String) return decoded;
      } catch (_) {}
    }
    return raw;
  }
  return raw.toString();
}

/// Whether [source] satisfies a `webViewGetSource` sourceRegex.
/// An invalid (for Dart) pattern counts as satisfied: returning the
/// page beats hanging until timeout on a regex-dialect difference.
bool webViewSourceMatches(String source, String? sourceRegex) {
  if (sourceRegex == null || sourceRegex.isEmpty) return true;
  try {
    return RegExp(sourceRegex, dotAll: true).hasMatch(source);
  } on FormatException {
    return true;
  }
}

/// Whether [url] satisfies a `webViewGetSource` overrideUrlRegex.
bool webViewUrlMatches(String url, String? overrideUrlRegex) {
  if (overrideUrlRegex == null || overrideUrlRegex.isEmpty) return false;
  try {
    return RegExp(overrideUrlRegex).hasMatch(url);
  } on FormatException {
    return false;
  }
}

Future<void> _webViewTail = Future<void>.value();

/// Default [JsWebViewHandler]: loads the page in an overlay WebView
/// above the current screen. Loads are serialised so two sources
/// never stack invisible pages.
Future<JsWebViewResult> promptSourceWebView(
  JsWebViewRequest request, {
  String sourceName = '',
}) {
  final previous = _webViewTail;
  final gate = Completer<void>();
  _webViewTail = gate.future;
  return previous
      .then((_) => _loadSourceWebView(request, sourceName: sourceName))
      .whenComplete(gate.complete);
}

Future<JsWebViewResult> _loadSourceWebView(
  JsWebViewRequest request, {
  required String sourceName,
}) async {
  final overlay = moliNavigatorKey.currentState?.overlay;
  if (overlay == null) {
    throw JsWebViewException('当前环境无法使用内置浏览器加载书源页面', retryable: false);
  }
  final completer = Completer<JsWebViewResult>();
  late final OverlayEntry entry;
  var removed = false;
  void removeEntry() {
    if (removed) return;
    removed = true;
    try {
      entry.remove();
    } catch (_) {}
  }

  entry = OverlayEntry(
    builder: (_) => _SourceWebViewOverlay(
      request: request,
      sourceName: sourceName,
      onComplete: (result, error) {
        removeEntry();
        if (completer.isCompleted) return;
        if (error != null) {
          completer.completeError(error);
        } else {
          completer.complete(result);
        }
      },
    ),
  );
  overlay.insert(entry);
  // Safety net: a platform WebView that fails to construct must
  // never hang the source operation past its own timeout budget.
  final budgetMs =
      clampSourceWebViewTimeoutMs(request.timeoutMs, delayMs: request.delayMs) +
      10000;
  return completer.future.timeout(
    Duration(milliseconds: budgetMs),
    onTimeout: () {
      removeEntry();
      throw JsWebViewException('书源网页加载超时，请检查网络后重试');
    },
  );
}

class _SourceWebViewOverlay extends StatefulWidget {
  const _SourceWebViewOverlay({
    required this.request,
    required this.sourceName,
    required this.onComplete,
  });

  final JsWebViewRequest request;
  final String sourceName;
  final void Function(JsWebViewResult? result, Object? error) onComplete;

  @override
  State<_SourceWebViewOverlay> createState() => _SourceWebViewOverlayState();
}

class _SourceWebViewOverlayState extends State<_SourceWebViewOverlay> {
  late final WebViewController _controller;
  final Set<String> _visitedUrls = <String>{};
  final Stopwatch _watch = Stopwatch()..start();
  Timer? _timeoutTimer;
  Timer? _pollTimer;
  Timer? _errorTimer;
  bool _completing = false;
  bool _pageFinished = false;
  bool _delayWaited = false;
  String _lastSource = '';
  String _lastUrl = '';
  String? _mainFrameError;

  JsWebViewRequest get _request => widget.request;

  @override
  void initState() {
    super.initState();
    _lastUrl = _request.url;
    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setNavigationDelegate(
        NavigationDelegate(
          onNavigationRequest: (navigation) {
            final url = navigation.url;
            final uri = Uri.tryParse(url);
            if (uri == null || !SourceNetworkGuard.isAllowedWebViewUrl(uri)) {
              return NavigationDecision.prevent;
            }
            _visitedUrls.add(url);
            if (webViewUrlMatches(url, _request.overrideUrlRegex)) {
              unawaited(_complete(url: url, body: url));
            }
            return NavigationDecision.navigate;
          },
          onPageStarted: (url) {
            _visitedUrls.add(url);
            _lastUrl = url;
          },
          onPageFinished: (url) {
            _visitedUrls.add(url);
            _lastUrl = url;
            _pageFinished = true;
            _errorTimer?.cancel();
            if (webViewUrlMatches(url, _request.overrideUrlRegex)) {
              unawaited(_complete(url: url, body: url));
              return;
            }
            unawaited(_extract());
          },
          onWebResourceError: (error) {
            if (error.isForMainFrame != true || _pageFinished) return;
            _mainFrameError = error.description;
            // Grace period: some sites error the main frame and then
            // redirect/recover; only fail if nothing finishes.
            _errorTimer?.cancel();
            _errorTimer = Timer(const Duration(milliseconds: 900), () {
              if (!_pageFinished && _lastSource.isEmpty) {
                unawaited(_fail(JsWebViewException('书源网页加载失败，请检查网络后重试')));
              }
            });
          },
        ),
      );
    final timeoutMs = clampSourceWebViewTimeoutMs(
      _request.timeoutMs,
      delayMs: _request.delayMs,
    );
    _timeoutTimer = Timer(Duration(milliseconds: timeoutMs), _onTimeout);
    unawaited(_start());
  }

  @override
  void dispose() {
    _timeoutTimer?.cancel();
    _pollTimer?.cancel();
    _errorTimer?.cancel();
    super.dispose();
  }

  Map<String, String> get _loadHeaders {
    const blocked = <String>{
      'host',
      'content-length',
      'connection',
      'proxy-connection',
      'proxy-authorization',
      'accept-encoding',
    };
    final headers = <String, String>{};
    for (final entry in _request.headers.entries) {
      final key = entry.key.trim();
      if (key.isEmpty || entry.value.isEmpty) continue;
      if (blocked.contains(key.toLowerCase())) continue;
      headers[key] = entry.value;
    }
    return headers;
  }

  String? get _headerUserAgent {
    for (final entry in _request.headers.entries) {
      if (entry.key.toLowerCase() == 'user-agent' &&
          entry.value.trim().isNotEmpty) {
        return entry.value.trim();
      }
    }
    return null;
  }

  Future<void> _start() async {
    try {
      final html = _request.html;
      final urlText = _request.url.trim();
      final uri = urlText.isEmpty ? null : Uri.tryParse(urlText);
      final userAgent = _headerUserAgent;
      if (userAgent != null) {
        await _controller.setUserAgent(userAgent);
      }
      if (html != null && html.isNotEmpty) {
        // Inline HTML: url is only the base for relative resources
        // and cookie scope; validate it the same way when present.
        if (uri != null && uri.hasScheme) {
          await SourceHttp.networkGuard.validateWebViewTarget(uri);
          await _injectCookies(uri);
        }
        await _controller.loadHtmlString(
          html,
          baseUrl: uri != null && uri.hasScheme ? urlText : null,
        );
        return;
      }
      if (uri == null || !uri.hasScheme) {
        throw JsWebViewException('书源网页地址不正确', retryable: false);
      }
      await SourceHttp.networkGuard.validateWebViewTarget(uri);
      if (_completing) return;
      await _injectCookies(uri);
      if (_completing) return;
      _visitedUrls.add(urlText);
      await _controller.loadRequest(uri, headers: _loadHeaders);
    } on SourceNetworkBlocked catch (e) {
      await _fail(JsWebViewException(e.message, retryable: false));
    } on JsWebViewException catch (e) {
      await _fail(e);
    } catch (_) {
      await _fail(JsWebViewException('书源网页加载失败，请检查网络后重试'));
    }
  }

  /// Jar cookies (plus an explicit Cookie header) into the WebView
  /// cookie store before loading, so a logged-in session applies.
  Future<void> _injectCookies(Uri uri) async {
    if (!_request.useCookieJar) return;
    final parts = <String>[];
    final jarCookie = SourceHttp.cookieJar.headerFor(uri);
    if (jarCookie.isNotEmpty) parts.add(jarCookie);
    for (final entry in _request.headers.entries) {
      if (entry.key.toLowerCase() == 'cookie' &&
          entry.value.trim().isNotEmpty) {
        parts.add(entry.value.trim());
      }
    }
    if (parts.isEmpty) return;
    try {
      await WebViewCookies.setCookies(
        uri.toString(),
        parts.join('; '),
      ).timeout(const Duration(milliseconds: 900), onTimeout: () => false);
    } catch (_) {}
  }

  /// WebView cookies back into the jar (HttpOnly included via the
  /// native CookieManager; document.cookie is the fallback).
  Future<void> _harvestCookies() async {
    if (!_request.useCookieJar) return;
    final urls = <String>{..._visitedUrls, _lastUrl};
    for (final url in urls) {
      final uri = Uri.tryParse(url);
      if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
        continue;
      }
      try {
        var cookies = await WebViewCookies.getCookies(url)
            .timeout(const Duration(milliseconds: 900), onTimeout: () => null);
        if ((cookies == null || cookies.trim().isEmpty) && url == _lastUrl) {
          final raw = await _controller
              .runJavaScriptReturningResult('document.cookie')
              .timeout(const Duration(milliseconds: 900), onTimeout: () => '');
          cookies = decodeWebViewJsResult(raw);
        }
        if (cookies != null && cookies.trim().isNotEmpty) {
          SourceHttp.cookieJar.storeFromJs(uri, cookies);
        }
      } catch (_) {}
    }
  }

  Future<String> _pageSource() async {
    final raw = await _controller
        .runJavaScriptReturningResult(
          'document.documentElement ? document.documentElement.outerHTML : ""',
        )
        .timeout(const Duration(seconds: 5), onTimeout: () => '');
    return decodeWebViewJsResult(raw);
  }

  Future<void> _extract() async {
    if (_completing) return;
    final delayMs = _request.delayMs ?? 0;
    if (delayMs > 0 && !_delayWaited) {
      _delayWaited = true;
      await Future<void>.delayed(Duration(milliseconds: delayMs));
      if (_completing || !mounted) return;
    }
    String source;
    try {
      source = await _pageSource();
    } catch (_) {
      source = '';
    }
    if (_completing) return;
    if (source.isNotEmpty) _lastSource = source;
    if (!webViewSourceMatches(source, _request.sourceRegex)) {
      // Page is still rendering the wanted content; poll until the
      // overall timeout instead of returning a half-built page.
      _pollTimer?.cancel();
      _pollTimer = Timer(const Duration(milliseconds: 600), () {
        unawaited(_extract());
      });
      return;
    }
    var body = source;
    final js = _request.js?.trim() ?? '';
    if (js.isNotEmpty) {
      try {
        final raw = await _controller
            .runJavaScriptReturningResult(js)
            .timeout(const Duration(seconds: 10), onTimeout: () => '');
        final result = decodeWebViewJsResult(raw);
        if (result.isNotEmpty) body = result;
      } catch (_) {
        // A failing webJs falls back to the page source, matching
        // Legado's best-effort in-page script handling.
      }
    }
    if (_completing) return;
    if (body.isEmpty && _mainFrameError == null) {
      _pollTimer?.cancel();
      _pollTimer = Timer(const Duration(milliseconds: 600), () {
        unawaited(_extract());
      });
      return;
    }
    await _complete(url: _lastUrl, body: body);
  }

  void _onTimeout() {
    if (_completing) return;
    if (_lastSource.isNotEmpty) {
      // Best effort: a rendered page that never matched the source
      // regex still goes back to the rules instead of an error.
      unawaited(_complete(url: _lastUrl, body: _lastSource));
    } else {
      unawaited(_fail(JsWebViewException('书源网页加载超时，请检查网络后重试')));
    }
  }

  Future<void> _complete({required String url, required String body}) async {
    if (_completing) return;
    _completing = true;
    _timeoutTimer?.cancel();
    _pollTimer?.cancel();
    _errorTimer?.cancel();
    if (utf8.encode(body).length > sourceWebViewMaxBodyBytes) {
      await _harvestCookies().timeout(
        const Duration(seconds: 3),
        onTimeout: () {},
      );
      widget.onComplete(null, JsWebViewException('书源网页内容过大', retryable: false));
      return;
    }
    try {
      await _harvestCookies().timeout(
        const Duration(seconds: 3),
        onTimeout: () {},
      );
    } catch (_) {}
    widget.onComplete(
      JsWebViewResult(
        url: url,
        body: body,
        elapsedMilliseconds: _watch.elapsedMilliseconds,
      ),
      null,
    );
  }

  Future<void> _fail(JsWebViewException error) async {
    if (_completing) return;
    _completing = true;
    _timeoutTimer?.cancel();
    _pollTimer?.cancel();
    _errorTimer?.cancel();
    try {
      await _harvestCookies().timeout(
        const Duration(seconds: 3),
        onTimeout: () {},
      );
    } catch (_) {}
    widget.onComplete(null, error);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final host = Uri.tryParse(_request.url)?.host ?? '';
    final label = widget.sourceName.isNotEmpty
        ? widget.sourceName
        : (_request.title.isNotEmpty ? _request.title : host);
    return Stack(
      children: [
        // Full-viewport page so layout/JS behave as in the built-in
        // browser, but invisible and non-interactive: the capsule
        // below is the only visible, tappable part.
        Positioned.fill(
          child: IgnorePointer(
            child: Opacity(
              opacity: 0.01,
              child: WebViewWidget(controller: _controller),
            ),
          ),
        ),
        Positioned(
          left: 16,
          right: 16,
          bottom: 18,
          child: SafeArea(
            top: false,
            child: Center(
              child: MoliFloatingCapsule(
                key: const ValueKey('source-webview-loading'),
                hugWidth: true,
                padding: const EdgeInsets.fromLTRB(16, 0, 6, 0),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const SizedBox(
                      width: 18,
                      height: 18,
                      child: MoliSpinner(strokeWidth: 2),
                    ),
                    const SizedBox(width: 10),
                    Flexible(
                      child: Text(
                        label.isEmpty ? '书源网页加载中' : '书源网页加载中 · $label',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: MoliType.sans(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: scheme.onSurface,
                        ),
                      ),
                    ),
                    IconButton(
                      key: const ValueKey('source-webview-cancel'),
                      tooltip: '取消加载',
                      icon: const Icon(Icons.close_rounded, size: 18),
                      color: scheme.onSurfaceVariant,
                      onPressed: () => unawaited(
                        _fail(
                          JsWebViewException('用户取消了书源网页加载', retryable: false),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
