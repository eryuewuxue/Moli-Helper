import 'dart:async';
import 'dart:convert';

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
  });

  final String url;
  final String method;
  final String? body;
  final Map<String, String> headers;
  final String? charset;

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
      for (final k in headerKeys) <String>[k.toLowerCase(), headers[k]!],
    ]);
  }

  JsAjaxRequest copyWith({String? kind}) => JsAjaxRequest(
    url: url,
    method: method,
    body: body,
    headers: headers,
    charset: charset,
    kind: kind ?? this.kind,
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
  });

  final String url;
  final int statusCode;
  final String body;
  final Map<String, String> headers;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'url': url,
    'code': statusCode,
    'body': body,
    'headers': headers,
  };
}

/// Control-flow signal: JS needs [request] fetched before the
/// operation can continue. Thrown only on the Dart side, never
/// through the QuickJS FFI callback.
class NeedJsAjax implements Exception {
  NeedJsAjax(this.request);
  final JsAjaxRequest request;
  @override
  String toString() => 'NeedJsAjax($request)';
}

/// Response cache for one public source operation.
///
/// Entries are keyed by request spec plus an occurrence counter:
/// the Nth identical ajax call within one run maps to the Nth
/// cached response, so a rule that deliberately polls the same URL
/// twice still gets two fetches, while replays reproduce the exact
/// same sequence. [beginRun] resets the counters before each replay.
class JsAjaxCache {
  final Map<String, JsAjaxResponse> _responses = <String, JsAjaxResponse>{};
  final Map<String, String> _errors = <String, String>{};
  final Map<String, int> _occurrences = <String, int>{};

  void clear() {
    _responses.clear();
    _errors.clear();
    _occurrences.clear();
  }

  void beginRun() => _occurrences.clear();

  int get size => _responses.length + _errors.length;

  String _nextKey(JsAjaxRequest request) {
    final base = request.cacheKey;
    final occ = _occurrences[base] ?? 0;
    _occurrences[base] = occ + 1;
    return '$base#$occ';
  }

  /// Returns the cached response, rethrows a cached fetch error as
  /// [JsAjaxFetchException], or throws [NeedJsAjax] on a miss.
  JsAjaxResponse lookup(JsAjaxRequest request) {
    final key = _nextKey(request);
    final error = _errors[key];
    if (error != null) throw JsAjaxFetchException(error);
    final response = _responses[key];
    if (response == null) throw NeedJsAjax(request);
    return response;
  }

  /// Like [lookup] but returns null on a miss instead of throwing
  /// [NeedJsAjax] (used for the engine's own page fetches, which
  /// are async and can simply go to the network).
  JsAjaxResponse? lookupOrNull(JsAjaxRequest request) {
    final key = _nextKey(request);
    final error = _errors[key];
    if (error != null) throw JsAjaxFetchException(error);
    return _responses[key];
  }

  void store(JsAjaxRequest request, JsAjaxResponse response) {
    // The occurrence that missed is the one just consumed by
    // lookup(); store under that same slot.
    final base = request.cacheKey;
    final occ = (_occurrences[base] ?? 1) - 1;
    _responses['$base#${occ < 0 ? 0 : occ}'] = response;
  }

  void storeError(JsAjaxRequest request, String message) {
    final base = request.cacheKey;
    final occ = (_occurrences[base] ?? 1) - 1;
    _errors['$base#${occ < 0 ? 0 : occ}'] = message;
  }

  /// Stores a response fetched outside the lookup flow (engine page
  /// fetch) under the occurrence slot just consumed by
  /// [lookupOrNull].
  void storeFetched(JsAjaxRequest request, JsAjaxResponse response) =>
      store(request, response);
}

/// A cached ajax fetch failure, replayed into JS as a thrown error
/// (Legado's java.ajax throws on transport failure; sources may
/// catch it).
class JsAjaxFetchException implements Exception {
  JsAjaxFetchException(this.message);
  final String message;
  @override
  String toString() => message;
}

typedef JsAjaxFetcher = Future<JsAjaxResponse> Function(JsAjaxRequest request);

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
}) async {
  var fetches = 0;
  while (true) {
    cache.beginRun();
    try {
      return await action();
    } on NeedJsAjax catch (need) {
      var current = need;
      while (true) {
        fetches++;
        if (fetches > maxFetches ||
            (deadline != null && DateTime.now().isAfter(deadline))) {
          throw StateError(limitMessage?.call() ?? '书源 JS 请求次数过多或操作超时');
        }
        try {
          final response = await fetcher(current.request);
          cache.store(current.request, response);
          break;
        } on NeedJsAjax catch (inner) {
          // The fetch itself ran JS (loginCheckJs) that needs
          // another request first. Fetch that inner request now;
          // the outer slot stays uncached, so the replay re-issues
          // it and its loginCheckJs then hits the inner cache.
          current = inner;
        } catch (e) {
          cache.storeError(current.request, _fetchErrorMessage(e));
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

/// Parses the arguments of a JS ajax-family call into a request.
///
/// Supported shapes (Legado protocol):
/// * `ajax(url)` / `ajax('url,{method,body,headers,charset}')`
/// * `ajax(url, {method, body, headers, charset})` (object options)
/// * `connect(url)` / `connect(url, headersMap)` /
///   `connect(url, {method, body, headers})`
/// * `post(url, body)` / `post(url, body, headersMap)`
/// * `head(url)`
///
/// [resolveUrl] absolutizes relative URLs; [baseHeaders] (the
/// source's `header`) are merged under per-call headers.
JsAjaxRequest parseJsAjaxRequest({
  required String kind,
  required dynamic urlArg,
  dynamic optionsArg,
  dynamic bodyArg,
  required String Function(String url) resolveUrl,
  Map<String, String> baseHeaders = const <String, String>{},
}) {
  var url = (urlArg ?? '').toString().trim();
  var options = <String, dynamic>{};

  // url,{json options} suffix (same grammar as rule URLs).
  var idx = url.lastIndexOf(',{');
  while (idx >= 0) {
    try {
      final decoded = jsonDecode(url.substring(idx + 1));
      if (decoded is Map) {
        options = Map<String, dynamic>.from(decoded);
        url = url.substring(0, idx).trim();
        break;
      }
    } catch (_) {}
    idx = url.lastIndexOf(',{', idx - 1);
  }

  if (optionsArg is Map) {
    final map = Map<String, dynamic>.from(optionsArg);
    const optionKeys = {'method', 'body', 'headers', 'charset', 'type'};
    if (map.keys.any(optionKeys.contains)) {
      options = <String, dynamic>{...options, ...map};
    } else if (map.isNotEmpty) {
      // Bare header map, e.g. connect(url, {'Referer': ...}).
      options = <String, dynamic>{
        ...options,
        'headers': <String, dynamic>{
          if (options['headers'] is Map)
            ...Map<String, dynamic>.from(options['headers'] as Map),
          ...map,
        },
      };
    }
  } else if (optionsArg is String && optionsArg.trim().startsWith('{')) {
    try {
      final decoded = jsonDecode(optionsArg);
      if (decoded is Map) {
        options = <String, dynamic>{
          ...options,
          ...Map<String, dynamic>.from(decoded),
        };
      }
    } catch (_) {}
  }

  final headers = <String, String>{...baseHeaders};
  final rawHeaders = options['headers'];
  if (rawHeaders is Map) {
    for (final e in rawHeaders.entries) {
      headers[e.key.toString()] = e.value.toString();
    }
  }
  final type = options['type']?.toString();
  if (type != null &&
      type.isNotEmpty &&
      !headers.keys.any((k) => k.toLowerCase() == 'content-type')) {
    if (type == 'json') headers['Content-Type'] = 'application/json';
    if (type == 'form') {
      headers['Content-Type'] = 'application/x-www-form-urlencoded';
    }
  }

  var method = (options['method'] ?? '').toString().toUpperCase();
  if (method.isEmpty) {
    method = switch (kind) {
      'post' => 'POST',
      'head' => 'HEAD',
      _ => 'GET',
    };
  }
  final body = bodyArg?.toString() ?? options['body']?.toString();
  if (kind == 'post' &&
      body != null &&
      !headers.keys.any((k) => k.toLowerCase() == 'content-type')) {
    headers['Content-Type'] = 'application/x-www-form-urlencoded';
  }

  return JsAjaxRequest(
    url: resolveUrl(url),
    method: method,
    body: body,
    headers: headers,
    charset: options['charset']?.toString(),
    kind: kind,
  );
}

/// Sentinel prefixes returned to JS for pending/failed ajax calls.
/// The pending case is always discarded by the replay loop; the
/// error case is turned into a JS throw by the prelude.
const String jsAjaxPendingMarker = '\u0000MOLI_AJAX_PENDING\u0000';
const String jsAjaxErrorMarker = '\u0000MOLI_AJAX_ERROR\u0000';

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
    );
  }
  return null;
}
