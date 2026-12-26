import 'dart:async';
import 'dart:convert';

import 'legado_url_spec.dart'
    show legadoOptionBool, legadoOptionDelayMs, legadoOptionRetry;
import 'source_http.dart';

/// Synchronous-bridge plumbing for `java.ajax` & friends.
///
/// QuickJS evaluates source rules synchronously on the main isolate,
/// while Dart HTTP is async, and a Dart exception must never unwind
/// through the QuickJS FFI callback. So the bridge is replay-based:
///
/// 1. A host ajax call that has no cached response records a pending
///    [JsAjaxRequest] and returns an empty sentinel to JS; the rest
///    of that evaluation is discarded by Dart.
/// 2. [runWithAjaxReplay] performs the request asynchronously
///    (through the guarded source HTTP stack), stores the response
///    in the [JsAjaxCache], then re-runs the whole operation.
/// 3. On the replay the same ajax call hits the cache and JS
///    continues with the real body.
///
/// Consequences, by design: rule JS must be deterministic enough
/// that re-running it reaches the same ajax calls in the same order
/// (true for Legado rules in practice; `source.setVariable` writes
/// may repeat with the same value), and each distinct ajax request
/// costs one extra operation replay. Fetches and total wall time
/// are capped, and the QuickJS CPU budget is shared across replays
/// by the caller.

/// One HTTP request issued from source JS (`java.ajax`/`connect`/
/// `post`/`head`/`ajaxAll`/`getStrResponse`).
class JsAjaxRequest {
  const JsAjaxRequest({
    required this.url,
    this.method = 'GET',
    this.body,
    this.headers = const <String, String>{},
    this.charset,
    this.kind = 'ajax',
    this.timeoutMs,
    this.responseType,
    this.webView = false,
    this.webJs,
    this.webViewDelayMs,
    this.retry = 0,
    this.proxy,
    this.js,
    this.bodyJs,
  });

  final String url;
  final String method;
  final String? body;
  final Map<String, String> headers;
  final String? charset;

  /// Per-call timeout requested by JS (`java.ajax(url, 5000)` or an options
  /// object/JSON `timeout`). Null keeps the engine's normal operation budget.
  /// `java.get/post/head` default to the Jsoup 30 s value when this is null.
  final int? timeoutMs;

  /// Legado URL-option `type`. A non-null value asks SourceHttp to expose the
  /// final entity bytes as lower-case hex (legacy `json`/`form` values still
  /// also imply their old Content-Type convenience in the parser).
  final String? responseType;

  bool get returnsHex => responseType != null;

  /// Legado URL option `webView`: fetch through the built-in WebView
  /// and take the rendered source (after [webJs]) as the body.
  final bool webView;
  final String? webJs;
  final int? webViewDelayMs;

  /// Legado URL option `retry`: extra attempts on transport failure
  /// or 502/503/504 (clamped at parse time).
  final int retry;

  /// Legado URL option `proxy`: raw source-specified proxy text,
  /// validated by `parseSourceProxy` at fetch time.
  final String? proxy;

  /// Legado URL option `js`: pre-request script; `result` is bound to
  /// [url], a returned string replaces it, a returned object
  /// overrides request options. Cleared once applied so replays and
  /// retries never re-run it for the same fetch.
  final String? js;

  /// Legado Max URL option `bodyJs`: post-response script;
  /// `result`/`src` bind the body, `baseUrl` the final URL, and a
  /// returned string replaces the body (XML responses skip it).
  /// Unlike [js] it is never cleared: page fetches cache the raw
  /// response and re-apply it on every replay for determinism.
  final String? bodyJs;

  /// `ajax`/`connect`/`post`/`head`/`refetch` — part of the cache
  /// identity so a loginCheckJs re-request never collides with the
  /// original page fetch of the same URL.
  final String kind;

  String get cacheKey {
    final headerKeys = headers.keys.toList()..sort();
    return jsonEncode(<dynamic>[
      kind,
      method.toUpperCase(),
      url,
      body ?? '',
      charset ?? '',
      responseType ?? '\u0001none',
      timeoutMs ?? 0,
      webView,
      webJs ?? '',
      webViewDelayMs ?? 0,
      retry,
      proxy ?? '',
      js ?? '',
      bodyJs ?? '',
      for (final k in headerKeys) <String>[k.toLowerCase(), headers[k]!],
    ]);
  }

  JsAjaxRequest copyWith({
    String? url,
    String? method,
    String? body,
    bool clearBody = false,
    Map<String, String>? headers,
    String? charset,
    String? kind,
    int? timeoutMs,
    String? responseType,
    bool? webView,
    String? webJs,
    int? webViewDelayMs,
    int? retry,
    String? proxy,
    bool clearProxy = false,
    String? js,
    bool clearJs = false,
    String? bodyJs,
    bool clearBodyJs = false,
  }) => JsAjaxRequest(
    url: url ?? this.url,
    method: method ?? this.method,
    body: clearBody ? null : (body ?? this.body),
    headers: headers ?? this.headers,
    charset: charset ?? this.charset,
    kind: kind ?? this.kind,
    timeoutMs: timeoutMs ?? this.timeoutMs,
    responseType: responseType ?? this.responseType,
    webView: webView ?? this.webView,
    webJs: webJs ?? this.webJs,
    webViewDelayMs: webViewDelayMs ?? this.webViewDelayMs,
    retry: retry ?? this.retry,
    proxy: clearProxy ? null : (proxy ?? this.proxy),
    js: clearJs ? null : (js ?? this.js),
    bodyJs: clearBodyJs ? null : (bodyJs ?? this.bodyJs),
  );

  @override
  String toString() => 'JsAjaxRequest($kind $method $url)';
}

class JsAjaxResponse {
  const JsAjaxResponse({
    required this.url,
    required this.statusCode,
    required this.body,
    this.headers = const <String, String>{},
    this.headerValues = const <String, List<String>>{},
    this.reasonPhrase = '',
    this.elapsedMilliseconds = 0,
  });

  /// Builds the bridge response from a guarded HTTP result. [body] overrides
  /// the default, which is the already decoded/hex-encoded `result.body`.
  factory JsAjaxResponse.fromHttpResult(
    SourceHttpResult result, {
    String? body,
  }) => JsAjaxResponse(
    url: result.url,
    statusCode: result.statusCode,
    body: body ?? result.body,
    headers: result.headers,
    headerValues: result.headerValues,
    reasonPhrase: result.reasonPhrase,
    elapsedMilliseconds: result.elapsedMilliseconds,
  );

  final String url;
  final int statusCode;
  final String body;
  final Map<String, String> headers;

  /// Repeated final-hop headers (e.g. all `Set-Cookie` values).
  final Map<String, List<String>> headerValues;
  final String reasonPhrase;
  final int elapsedMilliseconds;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'url': url,
    'code': statusCode,
    'body': body,
    'headers': headers,
    'message': reasonPhrase,
    'headerValues': headerValues,
    'callTime': elapsedMilliseconds,
  };
}

/// Control-flow signal: JS needs [request] fetched before the
/// operation can continue. Thrown only on the Dart side, never
/// through the QuickJS FFI callback.
class NeedJsAjax implements Exception {
  NeedJsAjax(this.request, {this.slot = -1});
  final JsAjaxRequest request;

  /// Position of this request in the current replay transcript, assigned by
  /// [JsAjaxCache.lookup]. [runWithAjaxReplay] stores the fetched response
  /// under the same slot so the next pass resumes in order.
  final int slot;
  @override
  String toString() => 'NeedJsAjax($request)';
}

/// Response cache for one public source operation.
///
/// A host ajax miss aborts the JS evaluation and [runWithAjaxReplay]
/// re-runs the whole operation after fetching. Modern jsLibs sign
/// requests with timestamps or persisted random device ids, so the
/// replayed call is usually not byte-identical to the fetched one.
/// Responses are therefore matched by their *position* in the run
/// (a transcript of the Nth HTTP request), which reproduces Legado's
/// single-pass synchronous bridge: every pass issues the same sequence
/// of calls, only volatile fields differ. A cached error for the same
/// position is rethrown as [JsAjaxFetchException].
///
/// [beginOperation] clears the transcript before a new operation,
/// [beginRun] rewinds the cursor for the next replay pass.
class JsAjaxCache {
  final List<_JsAjaxSlot> _slots = <_JsAjaxSlot>[];
  int _cursor = 0;

  void clear() {
    _slots.clear();
    _cursor = 0;
  }

  void beginOperation() {
    _slots.clear();
    _cursor = 0;
  }

  void beginRun() => _cursor = 0;

  int get size => _slots.length;

  _JsAjaxSlot _slotAt(int index) {
    while (_slots.length <= index) {
      _slots.add(_JsAjaxSlot());
    }
    return _slots[index];
  }

  /// Returns the cached response, rethrows a cached fetch error as
  /// [JsAjaxFetchException], or throws [NeedJsAjax] on a miss.
  JsAjaxResponse lookup(JsAjaxRequest request) {
    final index = _cursor++;
    final slot = _slotAt(index);
    final error = slot.error;
    if (error != null) throw JsAjaxFetchException(error);
    final response = slot.response;
    if (response != null) return response;
    slot.request = request;
    throw NeedJsAjax(request, slot: index);
  }

  /// Like [lookup] but returns null on a miss instead of throwing
  /// [NeedJsAjax] (used for the engine's own page fetches, which
  /// are async and can simply go to the network).
  JsAjaxResponse? lookupOrNull(JsAjaxRequest request) {
    final index = _cursor++;
    final slot = _slotAt(index);
    slot.request ??= request;
    final error = slot.error;
    if (error != null) throw JsAjaxFetchException(error);
    return slot.response;
  }

  /// Stores [response] in the slot [lookup] missed (or the slot the cursor
  /// just passed when [slot] is negative).
  void store(JsAjaxRequest request, JsAjaxResponse response, {int slot = -1}) {
    final index = slot >= 0 ? slot : (_cursor > 0 ? _cursor - 1 : 0);
    _slotAt(index)
      ..request = request
      ..response = response
      ..error = null;
  }

  void storeError(JsAjaxRequest request, String message, {int slot = -1}) {
    final index = slot >= 0 ? slot : (_cursor > 0 ? _cursor - 1 : 0);
    _slotAt(index)
      ..request = request
      ..response = null
      ..error = message;
  }

  /// Stores a response fetched outside the lookup flow (engine page
  /// fetch) in the slot its [lookupOrNull] just consumed.
  void storeFetched(JsAjaxRequest request, JsAjaxResponse response) =>
      store(request, response);
}

class _JsAjaxSlot {
  JsAjaxRequest? request;
  JsAjaxResponse? response;
  String? error;
}

/// A cached ajax fetch failure. The JS prelude decides its exposure: Legado's
/// `java.ajax`/`connect` return an error string/StrResponse instead of
/// throwing, while its Jsoup-style `get`/`post`/`head` throw.
class JsAjaxFetchException implements Exception {
  JsAjaxFetchException(this.message);
  final String message;
  @override
  String toString() => message;
}

typedef JsAjaxFetcher = Future<JsAjaxResponse> Function(JsAjaxRequest request);

/// One `java.getVerificationCode(imageUrl)` call from source JS:
/// the user must read the captcha image and type the code.
class JsVerificationRequest {
  const JsVerificationRequest({required this.imageUrl});
  final String imageUrl;
  String get cacheKey => 'verification\n$imageUrl';
  @override
  String toString() => 'JsVerificationRequest($imageUrl)';
}

/// Control-flow signal: JS needs a captcha code from the user.
/// Thrown only on the Dart side, like [NeedJsAjax].
class NeedJsVerification implements Exception {
  NeedJsVerification(this.request);
  final JsVerificationRequest request;
  @override
  String toString() => 'NeedJsVerification($request)';
}

/// Shows the captcha prompt; returns the typed code, or null
/// when the user cancels (replayed into JS as a thrown error).
typedef JsVerificationHandler = Future<String?> Function(
  JsVerificationRequest request,
);

/// One `java.startBrowser` / `startBrowserAwait` call from source JS. The app
/// opens the page in the built-in browser, harvests its cookies into the
/// source cookie jar, and only then replays the operation.
class JsBrowserRequest {
  const JsBrowserRequest({
    required this.url,
    this.title = '',
    this.awaitResult = true,
  });
  final String url;
  final String title;
  final bool awaitResult;

  String get cacheKey =>
      'browser\n${awaitResult ? 'await' : 'open'}\n$url\n$title';

  @override
  String toString() => 'JsBrowserRequest($url)';
}

/// Control-flow signal: JS opened the source browser page and needs the
/// operation replayed after the user finishes (cookies harvested).
class NeedJsBrowser implements Exception {
  NeedJsBrowser(this.request);
  final JsBrowserRequest request;
  @override
  String toString() => 'NeedJsBrowser($request)';
}

class JsBrowserResult {
  const JsBrowserResult({
    required this.url,
    this.body = '',
    this.statusCode = 200,
    this.reasonPhrase = 'OK',
  });

  final String url;
  final String body;
  final int statusCode;
  final String reasonPhrase;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'url': url,
    'body': body,
    'code': statusCode,
    'statusCode': statusCode,
    'message': reasonPhrase,
    'headers': const <String, String>{},
    'headerValues': const <String, List<String>>{},
    'callTime': 0,
  };
}

typedef JsBrowserHandler = Future<JsBrowserResult?> Function(
  JsBrowserRequest request,
);

/// Browser results for one operation, occurrence-keyed like
/// [JsAjaxCache] so a replay after another ajax call reuses the
/// already-completed browser page instead of reopening it.
class JsBrowserCache {
  final Map<String, String> _results = <String, String>{};
  final Map<String, String> _errors = <String, String>{};
  final Map<String, int> _occurrences = <String, int>{};

  void clear() {
    _results.clear();
    _errors.clear();
    _occurrences.clear();
  }

  void beginRun() => _occurrences.clear();

  String _nextKey(JsBrowserRequest request) {
    final base = request.cacheKey;
    final occ = _occurrences[base] ?? 0;
    _occurrences[base] = occ + 1;
    return '$base#$occ';
  }

  String lookup(JsBrowserRequest request) {
    final key = _nextKey(request);
    final error = _errors[key];
    if (error != null) throw JsAjaxFetchException(error);
    final result = _results[key];
    if (result == null) throw NeedJsBrowser(request);
    return result;
  }

  void store(JsBrowserRequest request, JsBrowserResult result) {
    final base = request.cacheKey;
    final occ = (_occurrences[base] ?? 1) - 1;
    _results['$base#${occ < 0 ? 0 : occ}'] = jsonEncode(result.toJson());
  }

  void storeError(JsBrowserRequest request, String message) {
    final base = request.cacheKey;
    final occ = (_occurrences[base] ?? 1) - 1;
    _errors['$base#${occ < 0 ? 0 : occ}'] = message;
  }
}

/// One `java.webView` / `java.webViewGetSource` call from source JS,
/// or one page fetch carrying the Legado `webView` URL option. The
/// page is loaded in the built-in WebView (http/https only, no app
/// JS bridge, bounded time) and the rendered source — or the [js]
/// result inside the page — becomes the body. Cookies are synced
/// with the source cookie jar in both directions by the handler.
class JsWebViewRequest {
  const JsWebViewRequest({
    this.html,
    this.url = '',
    this.js,
    this.sourceRegex,
    this.overrideUrlRegex,
    this.delayMs,
    this.headers = const <String, String>{},
    this.useCookieJar = true,
    this.timeoutMs,
    this.title = '',
  });

  /// Inline HTML to render instead of fetching [url] (Legado's
  /// `java.webView(html, url, js)` first argument); [url] then acts
  /// as the base URL. Null/empty loads [url] over the network.
  final String? html;
  final String url;

  /// Script evaluated in the loaded page; a non-empty result
  /// replaces the page source as the body.
  final String? js;

  /// `webViewGetSource` sourceRegex: keep waiting (until timeout)
  /// until the page source matches.
  final String? sourceRegex;

  /// `webViewGetSource` overrideUrlRegex: a navigation URL matching
  /// this completes the load with that URL as the body.
  final String? overrideUrlRegex;

  /// Extra wait after page load before taking the source.
  final int? delayMs;
  final Map<String, String> headers;
  final bool useCookieJar;

  /// Overall load budget; the handler clamps it to a hard cap.
  final int? timeoutMs;

  /// Source name shown on the loading capsule.
  final String title;

  String get cacheKey => jsonEncode(<dynamic>[
    'webview',
    html ?? '',
    url,
    js ?? '',
    sourceRegex ?? '',
    overrideUrlRegex ?? '',
    delayMs ?? 0,
    timeoutMs ?? 0,
  ]);

  @override
  String toString() => 'JsWebViewRequest($url)';
}

/// Control-flow signal: JS needs a WebView page loaded before the
/// operation can continue. Thrown only on the Dart side.
class NeedJsWebView implements Exception {
  NeedJsWebView(this.request);
  final JsWebViewRequest request;
  @override
  String toString() => 'NeedJsWebView($request)';
}

class JsWebViewResult {
  const JsWebViewResult({
    required this.url,
    required this.body,
    this.statusCode = 200,
    this.elapsedMilliseconds = 0,
  });

  final String url;
  final String body;
  final int statusCode;
  final int elapsedMilliseconds;

  JsAjaxResponse toAjaxResponse() => JsAjaxResponse(
    url: url,
    statusCode: statusCode,
    body: body,
    reasonPhrase: statusCode == 200 ? 'OK' : '',
    elapsedMilliseconds: elapsedMilliseconds,
  );

  Map<String, dynamic> toJson() => <String, dynamic>{
    'url': url,
    'body': body,
    'code': statusCode,
    'statusCode': statusCode,
    'message': statusCode == 200 ? 'OK' : '',
    'headers': const <String, String>{},
    'headerValues': const <String, List<String>>{},
    'callTime': elapsedMilliseconds,
  };
}

/// WebView load failure with a user-facing message. [retryable]
/// feeds the Legado `retry` option: timeouts and main-frame load
/// errors may succeed on another attempt; user cancel, blocked
/// targets and oversized pages will not.
class JsWebViewException implements Exception {
  JsWebViewException(this.message, {this.retryable = true});
  final String message;
  final bool retryable;
  @override
  String toString() => message;
}

/// Loads one WebView page; throws [JsWebViewException] on
/// failure/timeout/cancel. Implemented by the app overlay loader
/// (source_webview.dart) or injected by tests.
typedef JsWebViewHandler = Future<JsWebViewResult> Function(
  JsWebViewRequest request,
);

/// WebView results for one operation, occurrence-keyed like
/// [JsBrowserCache] so replays reuse the loaded page.
class JsWebViewCache {
  final Map<String, String> _results = <String, String>{};
  final Map<String, String> _errors = <String, String>{};
  final Map<String, int> _occurrences = <String, int>{};

  void clear() {
    _results.clear();
    _errors.clear();
    _occurrences.clear();
  }

  void beginRun() => _occurrences.clear();

  String _nextKey(JsWebViewRequest request) {
    final base = request.cacheKey;
    final occ = _occurrences[base] ?? 0;
    _occurrences[base] = occ + 1;
    return '$base#$occ';
  }

  String lookup(JsWebViewRequest request) {
    final key = _nextKey(request);
    final error = _errors[key];
    if (error != null) throw JsAjaxFetchException(error);
    final result = _results[key];
    if (result == null) throw NeedJsWebView(request);
    return result;
  }

  void store(JsWebViewRequest request, JsWebViewResult result) {
    final base = request.cacheKey;
    final occ = (_occurrences[base] ?? 1) - 1;
    _results['$base#${occ < 0 ? 0 : occ}'] = jsonEncode(result.toJson());
  }

  void storeError(JsWebViewRequest request, String message) {
    final base = request.cacheKey;
    final occ = (_occurrences[base] ?? 1) - 1;
    _errors['$base#${occ < 0 ? 0 : occ}'] = message;
  }
}

/// Runs [attempt] with the Legado `retry` policy: up to [retry]
/// extra attempts when the attempt throws a retryable error or
/// returns a retryable result (502/503/504). [isRetryableError] /
/// [isRetryableResult] decide; replay control-flow signals
/// ([NeedJsAjax] and friends) must never be retried — the default
/// error predicate only retries [SourceHttpException]s flagged
/// retryable. Backoff doubles from [baseDelay], capped at 2 s, and
/// [deadline] stops further attempts. The last error/result wins.
Future<T> runWithSourceRetry<T>(
  Future<T> Function(int attempt) attempt, {
  required int retry,
  bool Function(Object error)? isRetryableError,
  bool Function(T result)? isRetryableResult,
  Duration baseDelay = const Duration(milliseconds: 400),
  DateTime? deadline,
  Future<void> Function(Duration delay)? sleep,
}) async {
  final retryError =
      isRetryableError ??
      (Object e) =>
          (e is SourceHttpException && e.retryable) ||
          (e is JsWebViewException && e.retryable);
  var attemptIndex = 0;
  while (true) {
    T result;
    try {
      result = await attempt(attemptIndex);
    } catch (e) {
      if (attemptIndex >= retry || !retryError(e)) rethrow;
      attemptIndex++;
      if (!await _retryPause(attemptIndex, baseDelay, deadline, sleep)) {
        rethrow;
      }
      continue;
    }
    if (attemptIndex >= retry || !(isRetryableResult?.call(result) ?? false)) {
      return result;
    }
    attemptIndex++;
    if (!await _retryPause(attemptIndex, baseDelay, deadline, sleep)) {
      return result;
    }
  }
}

Future<bool> _retryPause(
  int attemptIndex,
  Duration baseDelay,
  DateTime? deadline,
  Future<void> Function(Duration delay)? sleep,
) async {
  var delay = baseDelay * (1 << (attemptIndex - 1));
  const cap = Duration(seconds: 2);
  if (delay > cap) delay = cap;
  if (deadline != null && DateTime.now().add(delay).isAfter(deadline)) {
    return false;
  }
  await (sleep?.call(delay) ?? Future<void>.delayed(delay));
  return deadline == null || DateTime.now().isBefore(deadline);
}

/// Captcha answers for one operation, occurrence-keyed like
/// [JsAjaxCache] so replays reproduce the same sequence and a
/// rule asking twice (fresh image each time) prompts twice.
class JsVerificationCache {
  final Map<String, String> _codes = <String, String>{};
  final Map<String, String> _errors = <String, String>{};
  final Map<String, int> _occurrences = <String, int>{};

  void clear() {
    _codes.clear();
    _errors.clear();
    _occurrences.clear();
  }

  void beginRun() => _occurrences.clear();

  String _nextKey(JsVerificationRequest request) {
    final base = request.cacheKey;
    final occ = _occurrences[base] ?? 0;
    _occurrences[base] = occ + 1;
    return '$base#$occ';
  }

  String lookup(JsVerificationRequest request) {
    final key = _nextKey(request);
    final error = _errors[key];
    if (error != null) throw JsAjaxFetchException(error);
    final code = _codes[key];
    if (code == null) throw NeedJsVerification(request);
    return code;
  }

  void store(JsVerificationRequest request, String code) {
    final base = request.cacheKey;
    final occ = (_occurrences[base] ?? 1) - 1;
    _codes['$base#${occ < 0 ? 0 : occ}'] = code;
  }

  void storeError(JsVerificationRequest request, String message) {
    final base = request.cacheKey;
    final occ = (_occurrences[base] ?? 1) - 1;
    _errors['$base#${occ < 0 ? 0 : occ}'] = message;
  }
}

/// Runs [action], replaying it after each ajax fetch JS asks for.
///
/// [fetcher] performs the real (guarded) HTTP request; its errors
/// are cached and rethrown into JS on the replay rather than
/// failing the operation outright. [maxFetches] and [deadline]
/// bound the loop; exceeding either throws [StateError] with a
/// user-facing message via [limitMessage].
Future<T> runWithAjaxReplay<T>(
  Future<T> Function() action, {
  required JsAjaxCache cache,
  required JsAjaxFetcher fetcher,
  int maxFetches = 32,
  DateTime? deadline,
  String Function()? limitMessage,
  JsVerificationCache? verificationCache,
  JsVerificationHandler? verificationHandler,
  JsBrowserCache? browserCache,
  JsBrowserHandler? browserHandler,
  JsWebViewCache? webViewCache,
  JsWebViewHandler? webViewHandler,
}) async {
  var fetches = 0;
  var effectiveDeadline = deadline;
  cache.beginOperation();
  while (true) {
    cache.beginRun();
    verificationCache?.beginRun();
    browserCache?.beginRun();
    webViewCache?.beginRun();
    try {
      return await action();
    } on NeedJsBrowser catch (need) {
      final bCache = browserCache;
      final handler = browserHandler;
      if (bCache == null || handler == null) {
        throw StateError('当前环境无法打开内置浏览器页面');
      }
      fetches++;
      if (fetches > maxFetches) {
        throw StateError(limitMessage?.call() ?? '书源 JS 请求次数过多或操作超时');
      }
      final watch = Stopwatch()..start();
      JsBrowserResult? result;
      Object? failure;
      try {
        result = await handler(need.request);
      } catch (e) {
        failure = e;
      }
      watch.stop();
      if (effectiveDeadline != null) {
        effectiveDeadline = effectiveDeadline.add(watch.elapsed);
      }
      if (failure != null) {
        bCache.storeError(need.request, _fetchErrorMessage(failure));
      } else if (result == null) {
        bCache.storeError(need.request, '未能打开内置浏览器页面');
      } else {
        bCache.store(need.request, result);
      }
    } on NeedJsWebView catch (need) {
      // java.webView / webViewGetSource: load the page in the
      // built-in WebView, then replay with the source cached. The
      // load counts against the operation deadline (handler caps
      // its own timeout), unlike captcha/browser user think-time.
      final wCache = webViewCache;
      final handler = webViewHandler;
      if (wCache == null || handler == null) {
        throw StateError('当前环境无法使用内置浏览器加载书源页面');
      }
      fetches++;
      if (fetches > maxFetches ||
          (effectiveDeadline != null &&
              DateTime.now().isAfter(effectiveDeadline))) {
        throw StateError(limitMessage?.call() ?? '书源 JS 请求次数过多或操作超时');
      }
      try {
        final result = await handler(need.request);
        wCache.store(need.request, result);
      } catch (e) {
        wCache.storeError(need.request, _fetchErrorMessage(e));
      }
    } on NeedJsVerification catch (need) {
      // Captcha prompt: user think-time must not eat the
      // operation wall-clock budget, so the deadline slides by
      // however long the prompt was open. Cancellation is
      // cached and replayed into JS as a thrown error.
      final vCache = verificationCache;
      final handler = verificationHandler;
      if (vCache == null || handler == null) {
        throw StateError('当前环境无法显示图形验证码弹窗');
      }
      fetches++;
      if (fetches > maxFetches) {
        throw StateError(limitMessage?.call() ?? '书源 JS 请求次数过多或操作超时');
      }
      final watch = Stopwatch()..start();
      String? code;
      Object? failure;
      try {
        code = await handler(need.request);
      } catch (e) {
        failure = e;
      }
      watch.stop();
      if (effectiveDeadline != null) {
        effectiveDeadline = effectiveDeadline.add(watch.elapsed);
      }
      if (failure != null) {
        vCache.storeError(need.request, _fetchErrorMessage(failure));
      } else if (code == null || code.trim().isEmpty) {
        vCache.storeError(need.request, '用户取消了图形验证码输入');
      } else {
        vCache.store(need.request, code.trim());
      }
    } on NeedJsAjax catch (need) {
      var current = need;
      while (true) {
        fetches++;
        if (fetches > maxFetches ||
            (effectiveDeadline != null &&
                DateTime.now().isAfter(effectiveDeadline))) {
          throw StateError(limitMessage?.call() ?? '书源 JS 请求次数过多或操作超时');
        }
        try {
          final response = await fetcher(current.request);
          cache.store(current.request, response, slot: current.slot);
          break;
        } on NeedJsVerification catch (inner) {
          // loginCheckJs asked for a captcha mid-fetch: prompt
          // now, then retry the outer fetch; its loginCheckJs
          // hits the verification cache on the retry.
          final vCache = verificationCache;
          final handler = verificationHandler;
          if (vCache == null || handler == null) {
            cache.storeError(
              current.request,
              '当前环境无法显示图形验证码弹窗',
              slot: current.slot,
            );
            break;
          }
          final watch = Stopwatch()..start();
          String? code;
          Object? failure;
          try {
            code = await handler(inner.request);
          } catch (e) {
            failure = e;
          }
          watch.stop();
          if (effectiveDeadline != null) {
            effectiveDeadline = effectiveDeadline.add(watch.elapsed);
          }
          if (failure != null) {
            vCache.storeError(inner.request, _fetchErrorMessage(failure));
          } else if (code == null || code.trim().isEmpty) {
            vCache.storeError(inner.request, '用户取消了图形验证码输入');
          } else {
            vCache.store(inner.request, code.trim());
          }
          // Retry same outer request without consuming a fetch
          // slot beyond the one already counted. Reset the
          // verification occurrence counters so the retried
          // loginCheckJs replays its captcha sequence from the
          // cached answers instead of prompting again.
          vCache.beginRun();
          fetches--;
        } on NeedJsBrowser catch (inner) {
          // loginCheckJs opened the source's login page; show it, then
          // retry the outer fetch with cookies harvested.
          final bCache = browserCache;
          final handler = browserHandler;
          if (bCache == null || handler == null) {
            cache.storeError(
              current.request,
              '当前环境无法打开内置浏览器页面',
              slot: current.slot,
            );
            break;
          }
          final watch = Stopwatch()..start();
          JsBrowserResult? result;
          Object? failure;
          try {
            result = await handler(inner.request);
          } catch (e) {
            failure = e;
          }
          watch.stop();
          if (effectiveDeadline != null) {
            effectiveDeadline = effectiveDeadline.add(watch.elapsed);
          }
          if (failure != null) {
            bCache.storeError(inner.request, _fetchErrorMessage(failure));
          } else if (result == null) {
            bCache.storeError(inner.request, '未能打开内置浏览器页面');
          } else {
            bCache.store(inner.request, result);
          }
          bCache.beginRun();
          fetches--;
        } on NeedJsWebView catch (inner) {
          // loginCheckJs loaded a page via java.webView; do it now,
          // then retry the outer fetch with the result cached.
          final wCache = webViewCache;
          final handler = webViewHandler;
          if (wCache == null || handler == null) {
            cache.storeError(
              current.request,
              '当前环境无法使用内置浏览器加载书源页面',
              slot: current.slot,
            );
            break;
          }
          try {
            final result = await handler(inner.request);
            wCache.store(inner.request, result);
          } catch (e) {
            wCache.storeError(inner.request, _fetchErrorMessage(e));
          }
          wCache.beginRun();
          fetches--;
        } on NeedJsAjax catch (inner) {
          // The fetch itself ran JS (loginCheckJs) that needs
          // another request first. Fetch that inner request now;
          // the outer slot stays uncached, so the replay re-issues
          // it and its loginCheckJs then hits the inner cache.
          current = inner;
        } catch (e) {
          cache.storeError(
            current.request,
            _fetchErrorMessage(e),
            slot: current.slot,
          );
          break;
        }
      }
    }
  }
}

String _fetchErrorMessage(Object e) {
  final s = e.toString().trim();
  return s.isEmpty ? '网络请求失败' : s;
}

/// Option keys of Legado's `UrlOption` plus Moli's `timeout` extension. A map
/// with none of these keys is the header-map overload used by `connect`, `get`,
/// `head`, and `post`.
const Set<String> _jsOptionKeys = <String>{
  'method',
  'body',
  'headers',
  'charset',
  'type',
  'timeout',
  'retry',
  'webview',
  'webjs',
  'bodyjs',
  'dnsip',
  'js',
  'serverid',
  'webviewdelaytime',
  'proxy',
};

Map<String, dynamic> _optionMapOf(dynamic value) {
  if (value is Map) return Map<String, dynamic>.from(value);
  if (value is String && value.trimLeft().startsWith('{')) {
    try {
      final decoded = jsonDecode(value);
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } catch (_) {}
  }
  return <String, dynamic>{};
}

Map<String, dynamic> _normalizedOptionMap(Map<dynamic, dynamic> raw) {
  return <String, dynamic>{
    for (final entry in raw.entries)
      entry.key.toString().toLowerCase(): entry.value,
  };
}

String? _bodyTextOf(dynamic value) {
  if (value == null) return null;
  if (value is String) return value;
  if (value is Map || value is List) {
    try {
      return jsonEncode(value);
    } catch (_) {
      return value.toString();
    }
  }
  return value.toString();
}

int? _positiveTimeoutMs(dynamic value) {
  if (value == null) return null;
  num? parsed = value is num ? value : num.tryParse(value.toString().trim());
  if (parsed == null || !parsed.isFinite || parsed <= 0) return null;
  final rounded = parsed.round();
  return rounded > 0 ? rounded : 1;
}

bool _isStructuredBody(String text) {
  final trimmed = text.trim();
  if (trimmed.isEmpty) return false;
  try {
    jsonDecode(trimmed);
    return true;
  } catch (_) {}
  return trimmed.startsWith('<') && !trimmed.startsWith('<<');
}

bool _isXmlBody(String text) {
  final trimmed = text.trimLeft();
  return trimmed.startsWith('<') && !trimmed.startsWith('<<');
}

/// Parses the arguments of a JS ajax-family call into a request.
///
/// Supported shapes:
/// * `ajax(url)`, `ajax('url,{"method":"POST",...}')`, `ajax(url, options)`,
///   `ajax(url, timeoutMs)`, and options as a JSON string or object;
/// * `connect(url[, headersOrOptions[, timeoutMs]])`;
/// * `get(url[, headersOrOptions[, timeoutMs]])`;
/// * `head(url[, headersOrOptions[, timeoutMs]])`;
/// * `post(url, body[, headersOrOptions[, timeoutMs]])`.
///
/// Bare maps and header-map JSON strings are merged over [baseHeaders]
/// case-insensitively. [resolveUrl] absolutizes relative URLs. Query/form
/// parameter encoding follows `AnalyzeUrl`: it uses [charset] (or UTF-8) for
/// raw non-ASCII/reserved fields, while already-encoded query strings and
/// structured JSON/XML bodies stay untouched.
JsAjaxRequest parseJsAjaxRequest({
  required String kind,
  required dynamic urlArg,
  dynamic optionsArg,
  dynamic bodyArg,
  dynamic timeoutArg,
  required String Function(String url) resolveUrl,
  Map<String, String> baseHeaders = const <String, String>{},
}) {
  var url = (urlArg ?? '').toString().trim();
  var options = <String, dynamic>{};

  void absorbOptions(dynamic raw) {
    if (raw == null) return;
    final Map<String, dynamic> decoded;
    if (raw is Map) {
      decoded = Map<String, dynamic>.from(raw);
    } else if (raw is String && raw.trimLeft().startsWith('{')) {
      try {
        final value = jsonDecode(raw);
        if (value is! Map) return;
        decoded = Map<String, dynamic>.from(value);
      } catch (_) {
        return;
      }
    } else {
      return;
    }
    if (decoded.isEmpty) return;
    final isOptions = decoded.keys.any(
      (key) => _jsOptionKeys.contains(key.toString().toLowerCase()),
    );
    if (isOptions) {
      options = <String, dynamic>{...options, ..._normalizedOptionMap(decoded)};
      return;
    }
    // Legado connect(url, headerJson) and the bare header-map overloads.
    final mergedHeaders = <String, dynamic>{
      ..._optionMapOf(options['headers']),
      ...decoded,
    };
    options = <String, dynamic>{...options, 'headers': mergedHeaders};
  }

  // url,{json options/headers} suffix (same grammar as rule URLs).
  var idx = url.lastIndexOf(',{');
  while (idx >= 0) {
    try {
      final decoded = jsonDecode(url.substring(idx + 1));
      if (decoded is Map) {
        options = <String, dynamic>{};
        absorbOptions(decoded);
        url = url.substring(0, idx).trim();
        break;
      }
    } catch (_) {}
    idx = url.lastIndexOf(',{', idx - 1);
  }

  absorbOptions(optionsArg);
  if (optionsArg is num ||
      (optionsArg is String && num.tryParse(optionsArg.trim()) != null)) {
    final timeout = _positiveTimeoutMs(optionsArg);
    if (timeout != null) options['timeout'] = timeout;
  }

  final headers = <String, String>{};
  void putHeader(String name, dynamic value) {
    final lower = name.toLowerCase();
    final replaced = headers.keys
        .where((key) => key.toLowerCase() == lower)
        .toList();
    for (final key in replaced) {
      headers.remove(key);
    }
    headers[name] = value?.toString() ?? '';
  }

  baseHeaders.forEach(putHeader);
  _optionMapOf(options['headers']).forEach(putHeader);
  bool hasHeader(String lowerName) =>
      headers.keys.any((key) => key.toLowerCase() == lowerName);

  final responseType = options['type']?.toString();
  final rawCharset = options['charset']?.toString().trim();
  final charset = rawCharset == null || rawCharset.isEmpty ? null : rawCharset;
  var method = (options['method'] ?? '').toString().trim().toUpperCase();
  if (method.isEmpty) {
    method = switch (kind) {
      'post' => 'POST',
      'head' => 'HEAD',
      _ => 'GET',
    };
  }
  var body = _bodyTextOf(bodyArg) ?? _bodyTextOf(options['body']);
  if (method == 'POST' && !hasHeader('content-type')) {
    final content = body ?? '';
    if (_isStructuredBody(content)) {
      headers['Content-Type'] = _isXmlBody(content)
          ? 'application/xml'
          : 'application/json';
    } else {
      body = SourceHttp.encodeForm(content, charset);
      headers['Content-Type'] = 'application/x-www-form-urlencoded';
    }
  }
  // Preserve Moli's old convenience: type=json/form implied a request content
  // type. Legado's actual response-type meaning (raw bytes as hex) is still
  // applied by SourceHttp whenever responseType is non-null.
  if (responseType != null &&
      responseType.isNotEmpty &&
      !hasHeader('content-type')) {
    if (responseType == 'json') headers['Content-Type'] = 'application/json';
    if (responseType == 'form') {
      headers['Content-Type'] = 'application/x-www-form-urlencoded';
    }
  }

  var timeoutMs = _positiveTimeoutMs(timeoutArg);
  timeoutMs ??= _positiveTimeoutMs(options['timeout']);
  if (timeoutMs == null &&
      const <String>{'get', 'post', 'head'}.contains(kind)) {
    timeoutMs = 30000;
  }

  // Encode before resolveUrl: Dart's Uri.resolve percent-encodes non-ASCII as
  // UTF-8, which would prevent honoring a GBK/GB2312 request charset.
  final queryReady = method == 'POST'
      ? url
      : SourceHttp.encodeUrlQuery(url, charset);
  String? optionText(String name) {
    final value = options[name];
    if (value == null) return null;
    final text = value.toString().trim();
    return text.isEmpty ? null : text;
  }

  return JsAjaxRequest(
    url: resolveUrl(queryReady),
    method: method,
    body: body,
    headers: headers,
    charset: charset,
    kind: kind,
    timeoutMs: timeoutMs,
    responseType: responseType,
    webView: legadoOptionBool(options['webview']),
    webJs: optionText('webjs'),
    webViewDelayMs: legadoOptionDelayMs(options['webviewdelaytime']),
    retry: legadoOptionRetry(options['retry']),
    proxy: optionText('proxy'),
    js: optionText('js'),
    bodyJs: optionText('bodyjs'),
  );
}

/// Sentinel prefixes returned to JS for pending/failed ajax calls.
/// The pending case is always discarded by the replay loop; the
/// error case is turned into a JS throw by the prelude.
// QuickJS FFI stops a returned C string at NUL, so the in-band markers must not
// start with U+0000: use the STX/ETX control-character framing instead.
const String jsAjaxPendingMarker = '\u0001MOLI_AJAX_PENDING\u0001';
const String jsAjaxErrorMarker = '\u0001MOLI_AJAX_ERROR\u0001';
const String jsBrowserPendingMarker = '\u0001MOLI_BROWSER_PENDING\u0001';
const String jsWebViewPendingMarker = '\u0001MOLI_WEBVIEW_PENDING\u0001';

/// Maps a loginCheckJs return value to a replacement response, or
/// null to keep the original. Legado expects a StrResponse-like
/// object (`{body, url, code, headers}`); a plain string is taken
/// as the new body. Anything else (undefined, the untouched
/// `result` echo is handled by identity of body+url) keeps the
/// original response.
JsAjaxResponse? loginCheckReplacement(dynamic value, JsAjaxResponse original) {
  if (value is String) {
    if (value.isEmpty || value == original.body) return null;
    return JsAjaxResponse(
      url: original.url,
      statusCode: original.statusCode,
      body: value,
      headers: original.headers,
      headerValues: original.headerValues,
      reasonPhrase: original.reasonPhrase,
      elapsedMilliseconds: original.elapsedMilliseconds,
    );
  }
  if (value is Map) {
    final body = value['body'];
    if (body is! String) return null;
    final url = (value['url'] ?? '').toString();
    final code = value['code'] ?? value['statusCode'];
    if (body == original.body && (url.isEmpty || url == original.url)) {
      return null;
    }
    final headers = <String, String>{...original.headers};
    final rawHeaders = value['headers'];
    if (rawHeaders is Map) {
      for (final e in rawHeaders.entries) {
        headers[e.key.toString()] = e.value.toString();
      }
    }
    return JsAjaxResponse(
      url: url.isEmpty ? original.url : url,
      statusCode: code is num ? code.toInt() : original.statusCode,
      body: body,
      headers: headers,
      headerValues: original.headerValues,
      reasonPhrase: original.reasonPhrase,
      elapsedMilliseconds: original.elapsedMilliseconds,
    );
  }
  return null;
}
