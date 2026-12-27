import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart' as archive_pkg;
import 'package:crypto/crypto.dart' as crypto;
import 'package:fast_gbk/fast_gbk.dart';

import '../../third_party/quickjs/quickjs_runtime2.dart';
import 'extension_crypto.dart';
import 'extension_models.dart';

/// 扩展宿主回调：存储与 UI 由上层注入，运行时本身不碰数据库/界面。
typedef ExtensionStorageLoad = Future<Map<String, dynamic>> Function();
typedef ExtensionStorageSave = Future<void> Function(Map<String, dynamic>);
typedef ExtensionUiHandler = Future<dynamic> Function(
  String action,
  Map<String, dynamic> payload,
);

class ExtensionLogEntry {
  const ExtensionLogEntry(this.time, this.extensionId, this.message);
  final DateTime time;
  final String extensionId;
  final String message;
  @override
  String toString() => '[${time.toIso8601String()}] $extensionId · $message';
}

/// 一个扩展一个 QuickJS 作用域：Cookie/storage 按扩展隔离，
/// 诊断日志不静默（函数名、耗时、返回条数、异常原文、HTTP 状态）。
class ExtensionRuntime {
  ExtensionRuntime(
    this.extension, {
    required this.loadStorage,
    required this.saveStorage,
    this.uiHandler,
    this.allowNetwork = true,
    this.onLog,
  });

  final InstalledExtension extension;
  final ExtensionStorageLoad loadStorage;
  final ExtensionStorageSave saveStorage;
  final ExtensionUiHandler? uiHandler;

  /// 导入提取阶段为 false：只读 config 与函数表，禁网络。
  final bool allowNetwork;
  final void Function(ExtensionLogEntry)? onLog;

  QuickJsRuntime2? _js;
  bool _loaded = false;
  int _callSeq = 0;
  final _pendingCalls = <int, Completer<dynamic>>{};
  Map<String, dynamic>? _storageCache;
  final List<ExtensionLogEntry> logs = [];

  String get id => extension.config.id;

  void _log(String message) {
    final entry = ExtensionLogEntry(DateTime.now(), id, message);
    logs.add(entry);
    if (logs.length > 500) logs.removeRange(0, logs.length - 500);
    onLog?.call(entry);
  }

  Future<Map<String, dynamic>> _storage() async =>
      _storageCache ??= await loadStorage();

  Future<void> _persistStorage() async {
    if (_storageCache != null) await saveStorage(_storageCache!);
  }

  void _ensureLoaded() {
    if (_loaded) return;
    final js = QuickJsRuntime2(timeout: 300000, memoryLimit: 256 * 1024 * 1024);
    _js = js;
    final setGlobal = js
        .evaluate('(key, val) => { this[key] = val; }')
        .rawResult;
    void bind(String name, Function fn) {
      (setGlobal as dynamic).invoke([name, fn]);
    }

    bind('__hostCall', (String name, String payloadJson, num callId) {
      unawaited(_handleHostCall(name, payloadJson, callId.toInt()));
    });
    bind('__hostDone', (num callId, String resultJson) {
      final completer = _pendingCalls.remove(callId.toInt());
      if (completer == null || completer.isCompleted) return;
      final decoded = jsonDecode(resultJson) as Map<String, dynamic>;
      if (decoded['ok'] == true) {
        completer.complete(decoded['value']);
      } else {
        completer.completeError(
          ExtensionException('${decoded['error']}', extensionId: id),
        );
      }
    });
    bind('__hostSync', (String name, String arg) => _handleSync(name, arg));

    final prelude = js.evaluate(_prelude, name: '<moli-prelude>');
    if (prelude.isError) {
      throw ExtensionException('宿主 API 初始化失败：${prelude.stringResult}');
    }
    js.evaluate(
      'moli.env.extensionVersion = ${jsonEncode(extension.config.version)};'
      '${allowNetwork ? '' : '__moliNoNetwork = true;'}',
    );
    final result = js.evaluate(extension.script, name: '<$id>');
    if (result.isError) {
      throw ExtensionException(
        '扩展脚本加载失败：${result.stringResult}',
        extensionId: id,
      );
    }
    _loaded = true;
    _log('扩展已加载 v${extension.config.version}');
  }

  String _handleSync(String name, String arg) {
    switch (name) {
      case 'log':
        _log(arg);
        return '';
      case 'crypto.md5':
        return crypto.md5.convert(utf8.encode(arg)).toString();
      case 'crypto.sha1':
        return crypto.sha1.convert(utf8.encode(arg)).toString();
      case 'crypto.sha256':
        return crypto.sha256.convert(utf8.encode(arg)).toString();
      case 'crypto.base64Encode':
        return base64Encode(utf8.encode(arg));
      case 'crypto.base64Decode':
        return utf8.decode(base64Decode(arg));
      case 'crypto.hexEncode':
        return utf8
            .encode(arg)
            .map((b) => b.toRadixString(16).padLeft(2, '0'))
            .join();
      case 'crypto.hexDecode':
        final bytes = <int>[];
        for (var i = 0; i + 1 < arg.length; i += 2) {
          bytes.add(int.parse(arg.substring(i, i + 2), radix: 16));
        }
        return utf8.decode(bytes);
      case 'bytes.base64DecodeLatin1':
        return latin1.decode(base64Decode(arg));
      case 'bytes.base64EncodeLatin1':
        return base64Encode(latin1.encode(arg));
      default:
        throw ExtensionException('未知同步宿主调用 $name');
    }
  }

  Future<void> _handleHostCall(
    String name,
    String payloadJson,
    int callId,
  ) async {
    Map<String, dynamic> result;
    try {
      final payload = (jsonDecode(payloadJson) as Map).cast<String, dynamic>();
      final value = await _dispatchHost(name, payload);
      result = {'ok': true, 'value': value};
    } catch (e) {
      result = {'ok': false, 'error': '$e'};
      _log('宿主调用 $name 失败：$e');
    }
    final js = _js;
    if (js == null) return;
    js.setExecutionTimeout(300000);
    final r = js.evaluate(
      '__moliResolve($callId, ${jsonEncode(jsonEncode(result))})',
    );
    if (r.isError) _log('回传宿主结果失败：${r.stringResult}');
    js.executePendingJob();
  }

  Future<dynamic> _dispatchHost(
    String name,
    Map<String, dynamic> payload,
  ) async {
    switch (name) {
      case 'http':
        if (!allowNetwork) {
          throw const ExtensionException('导入校验阶段禁止网络请求');
        }
        return _http(payload);
      case 'http.setCookie':
        final store = await _storage();
        final jar =
            (store['__cookies'] as Map?)?.cast<String, dynamic>() ??
            <String, dynamic>{};
        jar['${payload['url']}'] = '${payload['cookie']}';
        store['__cookies'] = jar;
        await _persistStorage();
        return true;
      case 'http.getCookie':
        final store = await _storage();
        final jar = (store['__cookies'] as Map?) ?? const {};
        return jar['${payload['url']}'] ?? '';
      case 'storage.get':
        final store = await _storage();
        return store['${payload['key']}'] ?? payload['default'];
      case 'storage.set':
        final store = await _storage();
        store['${payload['key']}'] = payload['value'];
        final size = jsonEncode(store).length;
        if (size > 10 * 1024 * 1024) {
          throw const ExtensionException('扩展存储超过 10MB 上限');
        }
        await _persistStorage();
        return true;
      case 'storage.remove':
        final store = await _storage();
        store.remove('${payload['key']}');
        await _persistStorage();
        return true;
      case 'crypto.hmacSha256':
        final hmac = crypto.Hmac(
          crypto.sha256,
          utf8.encode('${payload['key']}'),
        );
        return hmac.convert(utf8.encode('${payload['message']}')).toString();
      case 'crypto.aesEncrypt':
      case 'crypto.aesDecrypt':
        // data/iv 为 base64，key 为 UTF-8 字符串，返回 base64。
        var dataB64 = '${payload['data'] ?? ''}';
        var ivB64 = '${payload['iv'] ?? ''}';
        if (payload['ivPrefix'] == true) {
          // 密文前 16 字节为 IV（常见格式），宿主侧切分避免 JS 字节串损坏
          final raw = base64Decode(dataB64);
          if (raw.length <= 16) {
            throw const ExtensionException('AES 密文过短，无法切分 IV');
          }
          ivB64 = base64Encode(raw.sublist(0, 16));
          dataB64 = base64Encode(raw.sublist(16));
        }
        final mode = '${payload['mode'] ?? 'CBC'}';
        final inputHex = base64Decode(dataB64)
            .map((b) => b.toRadixString(16).padLeft(2, '0'))
            .join();
        final ivHex = ivB64.isEmpty
            ? ''
            : base64Decode(ivB64)
                  .map((b) => b.toRadixString(16).padLeft(2, '0'))
                  .join();
        return MoliCrypto.symmetric(
          'AES/$mode/PKCS5Padding',
          '${payload['key'] ?? ''}',
          name == 'crypto.aesEncrypt',
          'base64',
          inputHex,
          ivHex: ivHex,
        );
      case 'archive.unzipText':
        final bytes = base64Decode('${payload['data'] ?? ''}');
        final zip = archive_pkg.ZipDecoder().decodeBytes(bytes);
        final parts = <String>[];
        for (final file in zip.files) {
          if (!file.isFile) continue;
          final lower = file.name.toLowerCase();
          if (lower.endsWith('.html') ||
              lower.endsWith('.xhtml') ||
              lower.endsWith('.txt')) {
            parts.add(utf8.decode(file.content, allowMalformed: true));
          }
        }
        return parts.join('\n');
      default:
        if (name.startsWith('ui.')) {
          final handler = uiHandler;
          if (handler == null) {
            throw ExtensionException('当前环境不支持 $name');
          }
          return handler(name, payload);
        }
        throw ExtensionException('未知宿主调用 $name');
    }
  }

  Future<Map<String, dynamic>> _http(Map<String, dynamic> payload) async {
    final method = '${payload['method'] ?? 'GET'}'.toUpperCase();
    final url = Uri.parse('${payload['url']}');
    final options =
        (payload['options'] as Map?)?.cast<String, dynamic>() ??
        const <String, dynamic>{};
    final timeoutMs = (options['timeout'] as num?)?.toInt() ?? 300000;
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 60)
      ..findProxy = HttpClient.findProxyFromEnvironment;
    final sw = Stopwatch()..start();
    try {
      final request = await client
          .openUrl(method, url)
          .timeout(Duration(milliseconds: timeoutMs));
      request.followRedirects = true;
      request.maxRedirects = 10;
      final headers = (options['headers'] as Map?) ?? const {};
      headers.forEach((k, v) => request.headers.set('$k', '$v'));
      if (request.headers.value(HttpHeaders.userAgentHeader) == null) {
        request.headers.set(
          HttpHeaders.userAgentHeader,
          'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 '
          '(KHTML, like Gecko) Chrome/126.0 Mobile Safari/537.36',
        );
      }
      // Cookie jar（按扩展隔离，host 维度）
      final store = await _storage();
      final jar = (store['__cookies'] as Map?) ?? const {};
      final cookie = jar[url.host];
      if (cookie is String && cookie.isNotEmpty) {
        request.headers.set(HttpHeaders.cookieHeader, cookie);
      }
      final body = options['body'];
      final form = options['form'];
      if (form is Map) {
        final encoded = form.entries
            .map(
              (e) =>
                  '${Uri.encodeQueryComponent('${e.key}')}=${Uri.encodeQueryComponent('${e.value}')}',
            )
            .join('&');
        request.headers.contentType = ContentType(
          'application',
          'x-www-form-urlencoded',
          charset: 'utf-8',
        );
        request.write(encoded);
      } else if (body != null) {
        request.write('$body');
      }
      final response = await request.close().timeout(
        Duration(milliseconds: timeoutMs),
      );
      final bytes = await response
          .fold<List<int>>(<int>[], (a, b) => a..addAll(b))
          .timeout(Duration(milliseconds: timeoutMs));
      // 收 Set-Cookie 进 jar
      final setCookies = response.headers[HttpHeaders.setCookieHeader];
      if (setCookies != null && setCookies.isNotEmpty) {
        final pairs = setCookies
            .map((c) => c.split(';').first.trim())
            .where((c) => c.contains('='))
            .toList();
        if (pairs.isNotEmpty) {
          final mutableJar =
              (store['__cookies'] as Map?)?.cast<String, dynamic>() ??
              <String, dynamic>{};
          mutableJar[url.host] = pairs.join('; ');
          store['__cookies'] = mutableJar;
          await _persistStorage();
        }
      }
      final charset =
          response.headers.contentType?.charset?.toLowerCase() ?? 'utf-8';
      final text = (charset.contains('gbk') || charset.contains('gb2312'))
          ? gbk.decode(bytes)
          : utf8.decode(bytes, allowMalformed: true);
      _log(
        'HTTP $method ${url.host}${url.path} → ${response.statusCode} '
        '（${bytes.length} 字节，${sw.elapsedMilliseconds}ms）',
      );
      return {
        'status': response.statusCode,
        'headers': {
          for (final name in response.headers.toString().split('\n'))
            if (name.contains(':'))
              name.split(':').first.trim().toLowerCase(): name
                  .split(':')
                  .skip(1)
                  .join(':')
                  .trim(),
        },
        'body': text,
        'url': url.toString(),
      };
    } on TimeoutException {
      throw ExtensionException(
        'HTTP $method ${url.host}${url.path} 超时（${timeoutMs}ms）',
      );
    } catch (e) {
      if (e is ExtensionException) rethrow;
      throw ExtensionException('HTTP $method ${url.host}${url.path} 网络失败：$e');
    } finally {
      client.close(force: true);
    }
  }

  /// 调用扩展函数，返回 JSON 归一化后的值。
  Future<dynamic> call(String functionName, List<dynamic> args) async {
    _ensureLoaded();
    final callId = ++_callSeq;
    final completer = Completer<dynamic>();
    _pendingCalls[callId] = completer;
    final sw = Stopwatch()..start();
    _js!.setExecutionTimeout(300000);
    final r = _js!.evaluate(
      '__moliCall($callId, ${jsonEncode(functionName)}, '
      '${jsonEncode(jsonEncode(args))})',
    );
    if (r.isError) {
      _pendingCalls.remove(callId);
      throw ExtensionException(
        '$functionName 调用失败：${r.stringResult}',
        extensionId: id,
        functionName: functionName,
      );
    }
    _js!.executePendingJob();
    try {
      final value = await completer.future.timeout(const Duration(minutes: 10));
      final count = value is List
          ? '${value.length} 条'
          : value is String
          ? '${value.length} 字符'
          : '完成';
      _log('$functionName → $count（${sw.elapsedMilliseconds}ms）');
      return value;
    } on TimeoutException {
      _pendingCalls.remove(callId);
      _log('$functionName 超时（已等 10 分钟）');
      throw ExtensionException(
        '$functionName 超时（已等 10 分钟）',
        extensionId: id,
        functionName: functionName,
      );
    } catch (e) {
      _log('$functionName 失败：$e');
      rethrow;
    }
  }

  /// 广播事件给扩展 handler，返回 handler 指令（可为 null）。
  Future<dynamic> emit(String event, Map<String, dynamic> ctx) async {
    _ensureLoaded();
    final callId = ++_callSeq;
    final completer = Completer<dynamic>();
    _pendingCalls[callId] = completer;
    _js!.setExecutionTimeout(300000);
    final r = _js!.evaluate(
      '__moliEmit($callId, ${jsonEncode(event)}, '
      '${jsonEncode(jsonEncode(ctx))})',
    );
    if (r.isError) {
      _pendingCalls.remove(callId);
      _log('事件 $event 失败：${r.stringResult}');
      return null;
    }
    _js!.executePendingJob();
    try {
      return await completer.future.timeout(const Duration(minutes: 2));
    } catch (e) {
      _pendingCalls.remove(callId);
      _log('事件 $event 处理失败：$e');
      return null;
    }
  }

  /// 运行时注册的按钮（moli.ui.addButton）+ config 静态按钮。
  List<ExtensionButton> runtimeButtons() {
    _ensureLoaded();
    final r = _js!.evaluate('JSON.stringify(__moliButtons)');
    if (r.isError) return const [];
    final decoded = jsonDecode(r.stringResult) as List;
    return [
      for (final b in decoded)
        if (b is Map) ExtensionButton.fromJson(b.cast<String, dynamic>()),
    ];
  }

  List<ExtensionButton> get buttons => [
    ...extension.config.buttons,
    ...runtimeButtons(),
  ];

  void dispose() {
    _js?.dispose();
    _js = null;
    _loaded = false;
  }

  /// 导入校验：沙盒执行脚本顶层，提取 config 与函数表。
  /// 网络禁用；失败抛带 JS 异常原文的 FormatException。
  static ExtensionConfig extractConfig(String script) {
    final probe = InstalledExtension(
      config: const ExtensionConfig(
        id: '__probe__',
        name: 'probe',
        version: '0',
        type: 'book',
      ),
      script: script,
    );
    final runtime = ExtensionRuntime(
      probe,
      loadStorage: () async => {},
      saveStorage: (_) async {},
      allowNetwork: false,
    );
    try {
      runtime._ensureLoaded();
      final r = runtime._js!.evaluate('''
JSON.stringify({
  config: (typeof config !== 'undefined' ? config : null),
  fns: {
    search: typeof search, explore: typeof explore,
    getDetail: typeof getDetail, getChapters: typeof getChapters,
    getContent: typeof getContent, getEpisodes: typeof getEpisodes,
    getPlayUrl: typeof getPlayUrl
  }
})''');
      if (r.isError) {
        throw FormatException('扩展校验失败：${r.stringResult}');
      }
      final decoded = jsonDecode(r.stringResult) as Map<String, dynamic>;
      final rawConfig = decoded['config'];
      if (rawConfig is! Map) {
        throw const FormatException('扩展缺少顶层 var config = {...} 声明');
      }
      final config = ExtensionConfig.fromJson(
        rawConfig.cast<String, dynamic>(),
      );
      final fns = (decoded['fns'] as Map).cast<String, dynamic>();
      final required = switch (config.type) {
        'book' || 'comic' => ['search', 'getChapters', 'getContent'],
        _ => ['search', 'getEpisodes', 'getPlayUrl'],
      };
      if (config.categories.isNotEmpty) required.add('explore');
      final missing = [
        for (final f in required)
          if (fns[f] != 'function') f,
      ];
      if (missing.isNotEmpty) {
        throw FormatException('扩展 ${config.name} 缺少必填函数：${missing.join('、')}');
      }
      return config;
    } on ExtensionException catch (e) {
      throw FormatException(e.message);
    } finally {
      runtime.dispose();
    }
  }

  static const _prelude = r'''
var __moliPending = {}, __moliSeq = 0, __moliHandlers = {}, __moliButtons = [], __moliNoNetwork = false;
function __moliHost(name, payload) {
  return new Promise(function (resolve, reject) {
    var id = ++__moliSeq;
    __moliPending[id] = { resolve: resolve, reject: reject };
    __hostCall(name, JSON.stringify(payload || {}), id);
  });
}
function __moliResolve(id, json) {
  var p = __moliPending[id];
  if (!p) return;
  delete __moliPending[id];
  var r = JSON.parse(json);
  if (r.ok) p.resolve(r.value); else p.reject(new Error(r.error));
}
function __moliWrapRes(r) {
  r.json = function () { return JSON.parse(r.body); };
  r.text = function () { return r.body; };
  return r;
}
async function __moliDispatch(name, ctx) {
  var hs = __moliHandlers[name] || [];
  var out = null;
  for (var i = 0; i < hs.length; i++) {
    var r = await hs[i](ctx);
    if (r !== undefined && r !== null) out = r;
  }
  return out;
}
function __moliCall(id, name, argsJson) {
  (async function () {
    try {
      var fn = globalThis[name];
      if (typeof fn !== 'function') throw new Error('扩展未实现函数 ' + name);
      var v = await fn.apply(null, JSON.parse(argsJson));
      __hostDone(id, JSON.stringify({ ok: true, value: v === undefined ? null : v }));
    } catch (e) {
      __hostDone(id, JSON.stringify({ ok: false, error: String((e && e.message) || e) + '\n' + String((e && e.stack) || '') }));
    }
  })();
}
function __moliEmit(id, name, ctxJson) {
  (async function () {
    try {
      var v = await __moliDispatch(name, JSON.parse(ctxJson));
      __hostDone(id, JSON.stringify({ ok: true, value: v === undefined ? null : v }));
    } catch (e) {
      __hostDone(id, JSON.stringify({ ok: false, error: String((e && e.message) || e) + '\n' + String((e && e.stack) || '') }));
    }
  })();
}
if (typeof atob === 'undefined') {
  var atob = function (s) { return __hostSync('bytes.base64DecodeLatin1', String(s)); };
}
if (typeof btoa === 'undefined') {
  var btoa = function (s) { return __hostSync('bytes.base64EncodeLatin1', String(s)); };
}
var moli = {
  archive: {
    unzipText: function (base64Data) {
      return __moliHost('archive.unzipText', { data: String(base64Data) });
    }
  },
  http: {
    get: function (url, options) {
      if (__moliNoNetwork) throw new Error('导入校验阶段禁止网络请求');
      return __moliHost('http', { method: 'GET', url: url, options: options || {} }).then(__moliWrapRes);
    },
    post: function (url, options) {
      if (__moliNoNetwork) throw new Error('导入校验阶段禁止网络请求');
      return __moliHost('http', { method: 'POST', url: url, options: options || {} }).then(__moliWrapRes);
    },
    setCookie: function (url, cookie) { return __moliHost('http.setCookie', { url: url, cookie: cookie }); },
    getCookie: function (url) { return __moliHost('http.getCookie', { url: url }); }
  },
  storage: {
    get: function (key, def) { return __moliHost('storage.get', { key: key, 'default': def === undefined ? null : def }); },
    set: function (key, value) { return __moliHost('storage.set', { key: key, value: value }); },
    remove: function (key) { return __moliHost('storage.remove', { key: key }); }
  },
  cache: {
    get: async function (key) {
      var v = await moli.storage.get('__cache:' + key, null);
      if (!v || (v.exp && v.exp < Date.now())) return null;
      return v.value;
    },
    set: function (key, value, ttlSeconds) {
      return moli.storage.set('__cache:' + key,
        { value: value, exp: ttlSeconds ? Date.now() + ttlSeconds * 1000 : 0 });
    }
  },
  ui: {
    toast: function (message) { return __moliHost('ui.toast', { message: String(message) }); },
    confirm: function (o) { return __moliHost('ui.confirm', o || {}); },
    prompt: function (o) { return __moliHost('ui.prompt', o || {}); },
    select: function (o) { return __moliHost('ui.select', o || {}); },
    addButton: function (b) { __moliButtons.push(b); return Promise.resolve(true); }
  },
  crypto: {
    md5: function (s) { return __hostSync('crypto.md5', String(s)); },
    sha1: function (s) { return __hostSync('crypto.sha1', String(s)); },
    sha256: function (s) { return __hostSync('crypto.sha256', String(s)); },
    hmacSha256: function (key, message) {
      return __moliHost('crypto.hmacSha256', { key: String(key), message: String(message) });
    },
    aesEncrypt: function (o) { return __moliHost('crypto.aesEncrypt', o || {}); },
    aesDecrypt: function (o) { return __moliHost('crypto.aesDecrypt', o || {}); },
    base64Encode: function (s) { return __hostSync('crypto.base64Encode', String(s)); },
    base64Decode: function (s) { return __hostSync('crypto.base64Decode', String(s)); },
    hexEncode: function (s) { return __hostSync('crypto.hexEncode', String(s)); },
    hexDecode: function (s) { return __hostSync('crypto.hexDecode', String(s)); }
  },
  event: {
    on: function (name, handler) {
      (__moliHandlers[name] = __moliHandlers[name] || []).push(handler);
    },
    off: function (name, handler) {
      var hs = __moliHandlers[name] || [];
      __moliHandlers[name] = hs.filter(function (h) { return h !== handler; });
    },
    emit: function (name, payload) { return __moliDispatch(name, payload || {}); }
  },
  log: function () {
    __hostSync('log', Array.prototype.map.call(arguments, String).join(' '));
  },
  env: { platform: 'android', appVersion: '', extensionVersion: '' }
};
''';
}
