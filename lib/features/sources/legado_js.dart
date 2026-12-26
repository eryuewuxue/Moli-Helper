import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;

import '../../third_party/quickjs/js_eval_result.dart';
import '../../third_party/quickjs/quickjs_runtime2.dart';
import 'legado_crypto.dart';
import 'legado_js_bridge.dart';
import 'legado_js_prelude.dart';

export 'legado_js_bridge.dart'
    show
        JsAjaxCache,
        JsAjaxRequest,
        JsAjaxResponse,
        JsBrowserCache,
        JsBrowserHandler,
        JsBrowserRequest,
        JsBrowserResult,
        JsVerificationCache,
        JsVerificationHandler,
        JsVerificationRequest,
        NeedJsAjax,
        NeedJsBrowser,
        NeedJsVerification;

/// Raised when a Legado JS rule fails or exceeds the runtime budget.
class LegadoJsException implements Exception {
  LegadoJsException(this.message);
  final String message;
  @override
  String toString() => 'LegadoJsException: $message';
}

/// Binds an HTTP response as a Legado `StrResponse` wrapper instead of a
/// plain JSON map. `loginCheckJs` receives this binding as `result`, so both
/// legacy property access (`result.body`) and Legado methods
/// (`result.isSuccessful()`, `result.headers().get(...)`) work.
class LegadoJsResponseBinding {
  const LegadoJsResponseBinding(this.response);
  final JsAjaxResponse response;
}

/// Marks a JS binding that must behave like a Java/Kotlin Map (`.get`,
/// `.get()`, `.put`, `.containsKey` plus ordinary property access/JSON).
class JsJavaMap {
  const JsJavaMap(this.values);
  final Map<String, dynamic> values;
}

/// Small synchronous bridge between a Legado book source's JS and Dart.
///
/// Every call creates its own QuickJS runtime (the jsLib may declare globals
/// and state), installs the host functions the prelude expects, evaluates
/// [legadoJsPrelude] and the source's jsLib, then runs rule snippets.
/// Evaluation is synchronous; JS-issued HTTP (`java.ajax` etc.) goes
/// through the replay bridge in legado_js_bridge.dart: a cache miss
/// records a pending request, [eval] throws [NeedJsAjax] on the Dart
/// side (never through the FFI callback, and even if the rule's own
/// try/catch swallowed the sentinel), and the caller fetches and
/// replays the operation.
class LegadoJs {
  LegadoJs({
    required this.jsLib,
    required this.sourceKey,
    required this.readVariable,
    required this.writeVariable,
    this.ajaxCache,
    this.verificationCache,
    this.resolveAjaxUrl,
    this.ajaxBaseHeaders = const <String, String>{},
    this.ajaxBaseHeadersProvider,
    this.cookieGet,
    this.cookieSet,
    this.cookieRemove,
    this.readLoginInfo,
    this.writeLoginInfo,
    this.readLoginHeader,
    this.writeLoginHeader,
    this.browserCache,
    this.readSourceValue,
    this.writeSourceValue,
    this.androidId,
  });

  final String jsLib;
  final String sourceKey;
  final String? Function() readVariable;
  final void Function(String value) writeVariable;

  /// Replay cache shared with the engine operation; null disables
  /// JS HTTP (ajax then throws a plain unsupported error into JS).
  final JsAjaxCache? ajaxCache;

  /// Replay cache for `java.getVerificationCode` captcha
  /// answers; null disables the prompt (JS then throws).
  final JsVerificationCache? verificationCache;
  final String Function(String url)? resolveAjaxUrl;
  final Map<String, String> ajaxBaseHeaders;

  /// Resolved source headers for JS-issued requests. When supplied it is read
  /// per call so dynamic header rules and freshly stored login headers apply
  /// to java.ajax/connect without recreating the JS runtime.
  final Map<String, String> Function()? ajaxBaseHeadersProvider;

  Map<String, String> get _baseHeaders =>
      ajaxBaseHeadersProvider?.call() ?? ajaxBaseHeaders;
  final String Function(String url)? cookieGet;
  final void Function(String url, String cookie)? cookieSet;
  final void Function(String url)? cookieRemove;

  /// Saved login form values as a JSON string (Legado
  /// source.getLoginInfo / putLoginInfo).
  final String? Function()? readLoginInfo;
  final void Function(String value)? writeLoginInfo;

  /// Login header JSON stored by `source.putLoginHeader` and read by
  /// `source.getLoginHeader` / `getLoginHeaderMap` (Legado BaseSource).
  final String? Function()? readLoginHeader;
  final void Function(String value)? writeLoginHeader;

  /// Replay cache for `java.startBrowserAwait` pages; null disables the
  /// built-in browser request (JS receives an unsupported error).
  final JsBrowserCache? browserCache;

  /// Per-source key/value storage behind `source.get(key)` / `source.put`.
  final String Function(String key)? readSourceValue;
  final void Function(String key, String value)? writeSourceValue;

  /// Stable device identifier exposed as `java.androidId()`.
  final String Function()? androidId;

  /// Messages from java.toast / java.longToast during the last
  /// evaluations (login actions report results this way).
  final List<String> toastMessages = <String>[];

  /// The request/response loginCheckJs is currently checking, set
  /// by the engine so `java.getStrResponse()` can re-issue it.
  JsAjaxRequest? currentRequest;

  /// First ajax request recorded during the current evaluation.
  NeedJsAjax? _pendingAjax;

  /// First captcha request recorded during the current
  /// evaluation, same replay contract as [_pendingAjax].
  NeedJsVerification? _pendingVerification;

  /// First browser-page request recorded during the current evaluation.
  NeedJsBrowser? _pendingBrowser;

  /// Header mutations applied through `java.getHeaderMap()` for the current
  /// request (used by loginCheckJs before `java.getStrResponse()`).
  final Map<String, String> _headerOverrides = <String, String>{};

  /// Previous values of `source.put(key, …)` writes made during the current
  /// [eval]. When an evaluation ends with a pending native request the pass
  /// is discarded and the operation replays, so those writes must not leak
  /// state into the replay (e.g. an auth-failure retry guard timestamp that
  /// would otherwise suppress the retry after the login browser closes).
  final Map<String, String> _sourceWriteJournal = <String, String>{};

  /// Upper bound for one guarded source operation (search, TOC, content …).
  static const int executionTimeoutMs = 15000;

  /// QuickJS heap limit. Host-side decoded objects and Dart CPU work are not
  /// part of the JS heap, so this is a sandbox layer rather than an RPC cap.
  static const int memoryLimitBytes = 64 * 1024 * 1024;
  static const String _timeoutMessage = '书源 JavaScript 执行超时（单次操作预算 15 秒）';

  QuickJsRuntime2? _rt;
  final Set<String> _boundNames = <String>{};

  // Several eval() calls (one per field/chapter) share this budget while the
  // engine is inside one public operation. Zero depth means direct callers
  // (unit tests, host setup) keep the per-evaluation QuickJS timeout.
  int _budgetDepth = 0;
  int _budgetRemainingMicros = executionTimeoutMs * 1000;
  final Stopwatch _evalWatch = Stopwatch();

  /// Set by `java.refreshExplore()` inside a select action: the explore URL
  /// rule should be re-evaluated so the category list reflects new state.
  bool refreshExploreRequested = false;

  /// Set by `java.reLoginView([deltaUp])` / `java.reUiView([deltaUp])` inside
  /// a login action: the login panel re-evaluates its `loginUi` expression.
  bool reLoginViewRequested = false;

  /// `deltaUp` argument of the last `reLoginView`/`reUiView` call: true keeps
  /// existing row text and only rebuilds changed rows.
  bool reLoginViewDelta = false;

  /// Set by `java.upLoginData(map)` inside a login action: the panel mirrors
  /// the freshly written `source.getLoginInfo()` values.
  bool upLoginDataRequested = false;

  bool get isOpen => _rt != null;

  /// Share [executionTimeoutMs] of synchronous JavaScript CPU across all
  /// evaluations until the matching [endOperation].
  void beginOperation() {
    if (_budgetDepth == 0) {
      _budgetRemainingMicros = executionTimeoutMs * 1000;
      _rt?.setExecutionTimeout(executionTimeoutMs);
    }
    _budgetDepth++;
  }

  void endOperation() {
    if (_budgetDepth == 0) return;
    _budgetDepth--;
    if (_budgetDepth == 0) {
      _budgetRemainingMicros = executionTimeoutMs * 1000;
      _rt?.setExecutionTimeout(null);
    }
  }

  JsEvalResult _evaluate(String code) {
    final rt = _rt!;
    final budgeted = _budgetDepth > 0;
    if (budgeted) {
      if (_budgetRemainingMicros <= 0) {
        throw LegadoJsException(_timeoutMessage);
      }
      // Ceiling: native timeout is measured in whole milliseconds.
      rt.setExecutionTimeout((_budgetRemainingMicros + 999) ~/ 1000);
    }
    _evalWatch
      ..reset()
      ..start();
    late final JsEvalResult res;
    try {
      res = rt.evaluate(code);
    } finally {
      _evalWatch.stop();
      if (budgeted) {
        _budgetRemainingMicros -= _evalWatch.elapsedMicroseconds;
        if (_budgetRemainingMicros < 0) _budgetRemainingMicros = 0;
      }
    }
    final interrupted =
        res.isError && res.stringResult.toLowerCase().contains('interrupted');
    if (interrupted ||
        (budgeted && _budgetRemainingMicros <= 0 && res.isError)) {
      _budgetRemainingMicros = 0;
      throw LegadoJsException(_timeoutMessage);
    }
    return res;
  }

  void _open() {
    if (_rt != null) return;
    final rt = QuickJsRuntime2(
      timeout: executionTimeoutMs,
      memoryLimit: memoryLimitBytes,
    );
    _rt = rt;
    final setter = _evaluate('(name, fn) => { globalThis[name] = fn; }')
        .rawResult;
    if (setter is! JSInvokable) {
      throw LegadoJsException('QuickJS 宿主函数初始化失败');
    }
    setter.invoke([
      '__hostMd5Hex',
      (dynamic hex) {
        final s = hex as String;
        final input = <int>[
          for (var i = 0; i + 1 < s.length; i += 2)
            int.parse(s.substring(i, i + 2), radix: 16),
        ];
        return crypto.md5.convert(input).toString();
      },
    ]);
    setter.invoke([
      '__hostRsaDecrypt',
      (dynamic spkiB64, dynamic chunkB64) =>
          _rsaDecrypt(spkiB64 as String, chunkB64 as String),
    ]);
    setter.invoke([
      '__hostHmacHex',
      (dynamic algorithm, dynamic dataHex, dynamic keyHex) =>
          LegadoCrypto.hmacHex(
            '${algorithm ?? ''}',
            '${dataHex ?? ''}',
            '${keyHex ?? ''}',
          ),
    ]);
    setter.invoke([
      '__hostSymmetricCrypto',
      (
        dynamic transformation,
        dynamic key,
        dynamic encrypt,
        dynamic outputFormat,
        dynamic inputHex,
      ) => LegadoCrypto.symmetric(
        '${transformation ?? ''}',
        '${key ?? ''}',
        encrypt == true,
        '${outputFormat ?? 'hex'}',
        '${inputHex ?? ''}',
      ),
    ]);
    setter.invoke([
      '__hostRsaSign',
      (dynamic pkcs8B64, dynamic message, dynamic algorithm) =>
          LegadoCrypto.rsaSignBase64(
            '${pkcs8B64 ?? ''}',
            '${message ?? ''}',
            '${algorithm ?? 'SHA1WithRSA'}',
          ),
    ]);
    setter.invoke(['__hostGetVariable', () => readVariable() ?? '']);
    setter.invoke([
      '__hostSetVariable',
      (dynamic v) => writeVariable('${v ?? ''}'),
    ]);
    setter.invoke(['__hostAjax', (dynamic json) => _hostAjax('${json ?? ''}')]);
    setter.invoke([
      '__hostGetStrResponse',
      (dynamic url) => _hostGetStrResponse(url?.toString()),
    ]);
    setter.invoke([
      '__hostCookieGet',
      (dynamic url) => cookieGet?.call('${url ?? ''}') ?? '',
    ]);
    setter.invoke([
      '__hostCookieSet',
      (dynamic url, dynamic cookie) =>
          cookieSet?.call('${url ?? ''}', '${cookie ?? ''}'),
    ]);
    setter.invoke([
      '__hostCookieRemove',
      (dynamic url) => cookieRemove?.call('${url ?? ''}'),
    ]);
    setter.invoke(['__hostGetLoginInfo', () => readLoginInfo?.call() ?? '']);
    setter.invoke([
      '__hostPutLoginInfo',
      (dynamic v) => writeLoginInfo?.call('${v ?? ''}'),
    ]);
    setter.invoke([
      '__hostGetLoginHeader',
      () => readLoginHeader?.call() ?? '',
    ]);
    setter.invoke([
      '__hostPutLoginHeader',
      (dynamic v) => writeLoginHeader?.call('${v ?? ''}'),
    ]);
    setter.invoke([
      '__hostVerificationCode',
      (dynamic url) => _hostVerificationCode('${url ?? ''}'),
    ]);
    setter.invoke([
      '__hostStartBrowser',
      (dynamic json) => _hostStartBrowser('${json ?? ''}'),
    ]);
    setter.invoke(['__hostAndroidId', () => androidId?.call() ?? '']);
    setter.invoke(['__hostSourceGet', (dynamic key) => _hostSourceGet(key)]);
    setter.invoke([
      '__hostSourcePut',
      (dynamic key, dynamic value) => _hostSourcePut(key, value),
    ]);
    setter.invoke(['__hostGetHeaderMap', () => _hostGetHeaderMap()]);
    setter.invoke([
      '__hostSetHeader',
      (dynamic name, dynamic value) =>
          _hostSetHeader('${name ?? ''}', '${value ?? ''}'),
    ]);
    setter.invoke([
      '__hostToast',
      (dynamic v) {
        final text = '${v ?? ''}'.trim();
        if (text.isNotEmpty) toastMessages.add(text);
      },
    ]);
    _runRaw(
      'globalThis.__moliRefreshExplore = false;'
      'globalThis.__moliReLoginView = false;'
      'globalThis.__moliReLoginDelta = false;'
      'globalThis.__moliUpLoginData = false;'
      'globalThis.__moliSourceKey = ${_jsJson(sourceKey)};',
    );
    final pre = _runRaw(legadoJsPrelude);
    if (pre != null && pre['ok'] == false) {
      throw LegadoJsException('JS 兼容层失败: ${pre['error']}');
    }
    if (jsLib.trim().isNotEmpty) {
      final lib = _runRaw(jsLib);
      final pending = _pendingAjax;
      if (pending != null) {
        // jsLib issued ajax at load time and aborted partway;
        // drop the runtime so the replay re-runs jsLib from the
        // top with the response cached.
        _pendingAjax = null;
        dispose();
        throw pending;
      }
      final pendingVerification = _pendingVerification;
      if (pendingVerification != null) {
        _pendingVerification = null;
        dispose();
        throw pendingVerification;
      }
      if (lib != null && lib['ok'] == false) {
        throw LegadoJsException('书源 jsLib 执行失败: ${lib['error']}');
      }
    }
  }

  Map<String, dynamic>? _runRaw(String code) {
    final res = _evaluate(code);
    if (res.isError) return {'ok': false, 'error': res.stringResult};
    return null;
  }

  String _jsJson(dynamic value) {
    final s = jsonEncode(value);
    return s.replaceAll('\u2028', '\\u2028').replaceAll('\u2029', '\\u2029');
  }

  void _bind(Map<String, dynamic>? bindings) {
    final names = <String>{..._boundNames, ...?bindings?.keys};
    final buf = StringBuffer();
    for (final name in names) {
      buf.write('globalThis[');
      buf.write(_jsJson(name));
      buf.write('] = ');
      final value = bindings != null && bindings.containsKey(name)
          ? bindings[name]
          : null;
      if (bindings != null && bindings.containsKey(name)) {
        if ((name == 'infoMap' || name == 'loginInfo') && value is Map) {
          buf.write('__moliMap(');
          buf.write(_jsJson(Map<String, dynamic>.from(value)));
          buf.write(')');
        } else {
          buf.write(_bindingLiteral(value));
        }
      } else {
        buf.write('undefined');
      }
      buf.write(';');
    }
    _boundNames.addAll(names);
    if (buf.isNotEmpty) {
      final r = _evaluate(buf.toString());
      if (r.isError) {
        throw LegadoJsException('绑定变量失败: ${r.stringResult}');
      }
    }
  }

  /// Wrap an HTTP response for `loginCheckJs` bindings. Pass the returned
  /// value as `'result': js.bindResponse(response)` to [eval].
  LegadoJsResponseBinding bindResponse(JsAjaxResponse response) =>
      LegadoJsResponseBinding(response);

  String _bindingLiteral(dynamic value) {
    if (value is JsJavaMap) {
      return '__moliMap(${_jsJson(value.values)})';
    }
    if (value is LegadoJsResponseBinding) {
      return '__moliStrResponse(${_jsJson(value.response.toJson())})';
    }
    if (value is JsAjaxResponse) {
      return '__moliStrResponse(${_jsJson(value.toJson())})';
    }
    if (value is Map) {
      final map = Map<String, dynamic>.from(value);
      // Backwards-compatible fallback for callers still binding the old
      // plain login-check result. Only response-shaped maps are wrapped.
      if (map['body'] is String &&
          (map.containsKey('code') || map.containsKey('statusCode')) &&
          map.containsKey('headers') &&
          (map.containsKey('url') || map.containsKey('statusCode'))) {
        return '__moliStrResponse(${_jsJson(map)})';
      }
    }
    return _jsJson(value);
  }

  /// Host side of java.ajax/connect/post/head/ajaxAll. Returns the
  /// body string for `ajax`, a JSON response object for the rest,
  /// or a sentinel marker for pending/failed requests. Never
  /// throws: a Dart exception must not unwind through QuickJS.
  String _hostAjax(String json) {
    try {
      final cache = ajaxCache;
      if (cache == null) {
        return '$jsAjaxErrorMarker此版本暂不支持在 JS 中使用 java.ajax';
      }
      final args = jsonDecode(json);
      if (args is! Map) return '${jsAjaxErrorMarker}java.ajax 参数不正确';
      final kind = (args['kind'] ?? 'ajax').toString();
      final request = parseJsAjaxRequest(
        kind: kind,
        urlArg: args['url'],
        optionsArg: args['options'],
        bodyArg: args['body'],
        timeoutArg: args['timeout'],
        resolveUrl: resolveAjaxUrl ?? (u) => u,
        baseHeaders: _baseHeaders,
      );
      return _ajaxResult(kind, request);
    } catch (e) {
      return '$jsAjaxErrorMarker$e';
    }
  }

  String _hostGetStrResponse(String? url) {
    try {
      final cache = ajaxCache;
      if (cache == null) {
        return jsonEncode({'__moliError': '此版本暂不支持 java.getStrResponse'});
      }
      final JsAjaxRequest request;
      if (url != null && url.trim().isNotEmpty) {
        request = parseJsAjaxRequest(
          kind: 'connect',
          urlArg: url,
          resolveUrl: resolveAjaxUrl ?? (u) => u,
          baseHeaders: _baseHeaders,
        );
      } else {
        final current = currentRequest;
        if (current == null) {
          return jsonEncode({'__moliError': 'java.getStrResponse 没有当前请求可重发'});
        }
        // Re-issue the checked request (now with any cookie or header
        // loginCheckJs just set); kind keeps it cache-distinct from the
        // original page fetch.
        final mergedHeaders = <String, String>{...current.headers};
        _headerOverrides.forEach((name, value) {
          mergedHeaders.removeWhere(
            (key, _) => key.toLowerCase() == name.toLowerCase(),
          );
          mergedHeaders[name] = value;
        });
        request = current.copyWith(kind: 'refetch', headers: mergedHeaders);
      }
      return _ajaxResult('connect', request);
    } catch (e) {
      return jsonEncode({'__moliError': '$e'});
    }
  }

  String _ajaxResult(String kind, JsAjaxRequest request) {
    final cache = ajaxCache!;
    try {
      final response = cache.lookup(request);
      if (kind == 'ajax') return response.body;
      return jsonEncode(<String, dynamic>{
        ...response.toJson(),
        'method': request.method,
      });
    } on NeedJsAjax catch (need) {
      _pendingAjax ??= need;
      if (kind == 'ajax') return jsAjaxPendingMarker;
      return jsonEncode({
        '__moliPending': true,
        'body': '',
        'url': request.url,
        'code': 0,
        'statusCode': 0,
        'headers': <String, String>{},
        'headerValues': <String, List<String>>{},
        'message': '',
        'callTime': 0,
        'method': request.method,
      });
    } on JsAjaxFetchException catch (e) {
      if (const <String>{'ajax', 'get', 'post', 'head'}.contains(kind)) {
        return '$jsAjaxErrorMarker${e.message}';
      }
      // Legado's java.connect catches request exceptions and returns
      // `StrResponse(analyzeUrl.url, stackTrace)`: a body carrying the error
      // with synthesized code 200/message OK. getStrResponse currently goes
      // through this branch too and therefore also yields that response.
      return jsonEncode(<String, dynamic>{
        'url': request.url,
        'code': 200,
        'statusCode': 200,
        'body': e.message,
        'headers': <String, String>{},
        'headerValues': <String, List<String>>{},
        'message': 'OK',
        'reasonPhrase': 'OK',
        'callTime': 0,
        'elapsedMilliseconds': 0,
      });
    }
  }

  /// Host side of java.startBrowser / startBrowserAwait. Never throws
  /// through the FFI callback; misses record a pending browser request
  /// that [eval] turns into [NeedJsBrowser] after the script unwinds.
  String _hostStartBrowser(String json) {
    try {
      final cache = browserCache;
      if (cache == null) {
        return '$jsAjaxErrorMarker此版本暂不支持书源内置浏览器';
      }
      final args = jsonDecode(json);
      if (args is! Map) return '$jsAjaxErrorMarker java.startBrowser 参数不正确';
      final request = JsBrowserRequest(
        url: (args['url'] ?? '').toString().trim(),
        title: (args['title'] ?? '').toString(),
        awaitResult: args['awaitResult'] == true,
      );
      if (request.url.isEmpty) {
        return '$jsAjaxErrorMarker浏览器地址为空';
      }
      try {
        return cache.lookup(request);
      } on NeedJsBrowser catch (need) {
        _pendingBrowser ??= need;
        return jsBrowserPendingMarker;
      }
    } on JsAjaxFetchException catch (e) {
      return '$jsAjaxErrorMarker${e.message}';
    } catch (e) {
      return '$jsAjaxErrorMarker$e';
    }
  }

  String _hostSourceGet(dynamic key) {
    try {
      return readSourceValue?.call('${key ?? ''}') ?? '';
    } catch (_) {
      return '';
    }
  }

  String _hostSourcePut(dynamic key, dynamic value) {
    final name = '${key ?? ''}';
    try {
      if (!_sourceWriteJournal.containsKey(name)) {
        _sourceWriteJournal[name] = readSourceValue?.call(name) ?? '';
      }
      writeSourceValue?.call(name, '${value ?? ''}');
    } catch (_) {}
    return '${value ?? ''}';
  }

  /// Restores `source.put` values recorded during an evaluation that ended
  /// with a pending request (the view is rolled back for the replay pass).
  void _rollbackSourceWrites() {
    if (_sourceWriteJournal.isEmpty) return;
    final entries = _sourceWriteJournal.entries.toList(growable: false);
    _sourceWriteJournal.clear();
    for (final entry in entries) {
      try {
        writeSourceValue?.call(entry.key, entry.value);
      } catch (_) {}
    }
  }

  String _hostGetHeaderMap() {
    final merged = <String, String>{};
    final base = currentRequest?.headers ?? _baseHeaders;
    merged.addAll(base);
    merged.addAll(_headerOverrides);
    try {
      return jsonEncode(merged);
    } catch (_) {
      return '{}';
    }
  }

  void _hostSetHeader(String name, String value) {
    final key = name.trim();
    if (key.isEmpty) return;
    _headerOverrides.removeWhere(
      (existing, _) => existing.toLowerCase() == key.toLowerCase(),
    );
    _headerOverrides[key] = value;
  }

  /// Host side of java.getVerificationCode(imageUrl). Returns
  /// the user-typed code, an empty sentinel while the prompt is
  /// pending (discarded by the replay loop), or an error marker
  /// the prelude turns into a JS throw (including user cancel).
  /// Never throws through the QuickJS FFI callback.
  String _hostVerificationCode(String rawUrl) {
    try {
      final cache = verificationCache;
      if (cache == null) {
        return '$jsAjaxErrorMarker当前环境无法显示图形验证码弹窗';
      }
      final url = (resolveAjaxUrl ?? (u) => u)(rawUrl.trim());
      if (url.isEmpty) {
        return '$jsAjaxErrorMarker图形验证码图片地址为空';
      }
      return cache.lookup(JsVerificationRequest(imageUrl: url));
    } on NeedJsVerification catch (need) {
      _pendingVerification ??= need;
      return jsAjaxPendingMarker;
    } on JsAjaxFetchException catch (e) {
      return '$jsAjaxErrorMarker${e.message}';
    } catch (e) {
      return '$jsAjaxErrorMarker$e';
    }
  }

  /// Evaluate a rule snippet, returning the script completion value.
  ///
  /// Throws [NeedJsAjax] if the snippet issued an ajax request
  /// with no cached response yet; the caller fetches it and
  /// replays the operation.
  dynamic eval(String code, {Map<String, dynamic>? bindings}) {
    _pendingAjax = null;
    _pendingVerification = null;
    _pendingBrowser = null;
    _headerOverrides.clear();
    _sourceWriteJournal.clear();
    _open();
    _bind(bindings);
    reLoginViewRequested = false;
    reLoginViewDelta = false;
    upLoginDataRequested = false;
    final wrapped =
        'globalThis.__moliReLoginView = false; globalThis.__moliReLoginDelta = false; globalThis.__moliUpLoginData = false; '
        '(function(){ try { var __moliV = (0, eval)(${_jsJson(code)}); '
        'if (__moliV instanceof String || (typeof __moliJavaString !== "undefined" && __moliV instanceof __moliJavaString)) __moliV = String(__moliV); '
        'return JSON.stringify({ok:true, value: (__moliV === undefined ? null : __moliV)}, function(k, v){ return typeof v === "bigint" ? v.toString() : v; }); '
        '} catch (e) { return JSON.stringify({ok:false, error: String((e && e.message) || e) + "\\n" + String((e && e.stack) || "")}); } })()';
    final res = _evaluate(wrapped);
    final pending = _pendingAjax;
    _pendingAjax = null;
    if (pending != null) {
      _rollbackSourceWrites();
      throw pending;
    }
    final pendingVerification = _pendingVerification;
    _pendingVerification = null;
    if (pendingVerification != null) {
      _rollbackSourceWrites();
      throw pendingVerification;
    }
    final pendingBrowser = _pendingBrowser;
    _pendingBrowser = null;
    if (pendingBrowser != null) {
      _rollbackSourceWrites();
      throw pendingBrowser;
    }
    _sourceWriteJournal.clear();
    if (res.isError) {
      throw LegadoJsException(res.stringResult);
    }
    final raw = res.rawResult;
    if (raw is! String) {
      throw LegadoJsException('JS 返回了无法解析的结果');
    }
    final decoded = jsonDecode(raw);
    if (decoded is Map && decoded['ok'] == false) {
      throw LegadoJsException('${decoded['error']}');
    }
    if (_rt != null) {
      final flag = _evaluate('globalThis.__moliRefreshExplore === true');
      if (flag.rawResult == true) refreshExploreRequested = true;
      final loginFlag = _evaluate(
        'JSON.stringify([globalThis.__moliReLoginView === true, '
        'globalThis.__moliReLoginDelta === true, '
        'globalThis.__moliUpLoginData === true])',
      );
      final loginRaw = loginFlag.rawResult;
      if (loginRaw is String) {
        try {
          final flags = jsonDecode(loginRaw);
          if (flags is List && flags.length == 3) {
            if (flags[0] == true) reLoginViewRequested = true;
            if (flags[1] == true) reLoginViewDelta = true;
            if (flags[2] == true) upLoginDataRequested = true;
          }
        } catch (_) {}
      }
    }
    return (decoded as Map)['value'];
  }

  void dispose() {
    final rt = _rt;
    _rt = null;
    if (rt == null) return;
    try {
      rt.dispose();
    } catch (_) {
      // A reference-leak complaint from QuickJS must never fail a request.
    }
  }

  // ---- RSA (RSA/ECB/PKCS1Padding public-key decryption) ----
  static String _rsaDecrypt(String spkiB64, String chunkB64) {
    final spki = base64Decode(spkiB64);
    final (n, e) = _parseRsaPublicKey(spki);
    final chunk = base64Decode(chunkB64);
    final k = (n.bitLength + 7) ~/ 8;
    final c = _bytesToBigInt(chunk);
    if (c >= n) throw LegadoJsException('RSA 密文超出模数范围');
    final m = c.modPow(e, n);
    var hex = m.toRadixString(16);
    if (hex.length > k * 2) hex = hex.substring(hex.length - k * 2);
    hex = hex.padLeft(k * 2, '0');
    final bytes = Uint8List(k);
    for (var i = 0; i < k; i++) {
      bytes[i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
    }
    // PKCS#1 v1.5 block types. A public-key "decrypt" (the reverse RSA
    // convention some Legado sources use) produces type 1 padding: 00 01 FF…FF 00 M.
    // Ordinary private-key decryption produces type 2: 00 02 non-zero PS 00 M.
    final blockType = bytes.length > 1 ? bytes[1] : -1;
    if (bytes.length < 11 ||
        bytes[0] != 0x00 ||
        (blockType != 0x01 && blockType != 0x02)) {
      throw LegadoJsException('RSA 解密填充无效');
    }
    var sep = -1;
    for (var i = 2; i < bytes.length; i++) {
      if (bytes[i] == 0) {
        sep = i;
        break;
      }
    }
    if (sep < 10) throw LegadoJsException('RSA 解密填充缺少分隔符');
    if (blockType == 0x01) {
      for (var i = 2; i < sep; i++) {
        if (bytes[i] != 0xff) throw LegadoJsException('RSA 解密填充无效');
      }
    }
    // Cipher.doFinal returns bytes, not text.  A single UTF-8 character can
    // straddle two RSA blocks; decoding each chunk here would insert U+FFFD.
    // Return a lossless hex transport and let the prelude accumulate all
    // chunks before java.lang.String(..., 'UTF-8') decodes them together.
    final plain = bytes.sublist(sep + 1);
    final hexOut = StringBuffer();
    for (final byte in plain) {
      hexOut.write(byte.toRadixString(16).padLeft(2, '0'));
    }
    return hexOut.toString();
  }

  static BigInt _bytesToBigInt(List<int> b) {
    var r = BigInt.zero;
    for (final x in b) {
      r = (r << 8) | BigInt.from(x & 0xff);
    }
    return r;
  }

  static (BigInt, BigInt) _parseRsaPublicKey(Uint8List der) {
    var i = 0;
    int readTag() => der[i++];
    int readLen() {
      var len = der[i++];
      if (len & 0x80 != 0) {
        final n = len & 0x7f;
        len = 0;
        for (var k = 0; k < n; k++) {
          len = (len << 8) | der[i++];
        }
      }
      return len;
    }

    // Outer SEQUENCE { algorithm, BIT STRING }
    if (readTag() != 0x30) throw LegadoJsException('RSA 公钥格式错误');
    readLen();
    // algorithm SEQUENCE: skip its content
    readTag();
    final algLen = readLen();
    i += algLen;
    // BIT STRING: unused-bits byte then RSAPublicKey SEQUENCE
    if (readTag() != 0x03) throw LegadoJsException('RSA 公钥格式错误');
    readLen();
    i++; // unused bits = 0
    if (readTag() != 0x30) throw LegadoJsException('RSA 公钥格式错误');
    readLen();
    if (readTag() != 0x02) throw LegadoJsException('RSA 模数缺失');
    final nLen = readLen();
    final nBytes = der.sublist(i, i + nLen);
    i += nLen;
    if (readTag() != 0x02) throw LegadoJsException('RSA 指数缺失');
    final eLen = readLen();
    final eBytes = der.sublist(i, i + eLen);
    return (_bytesToBigInt(nBytes), _bytesToBigInt(eBytes));
  }
}
