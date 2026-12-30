import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:archive/archive.dart' as archive_pkg;
import 'package:crypto/crypto.dart' as crypto;
import 'package:fast_gbk/fast_gbk.dart';

import '../../third_party/quickjs/quickjs_runtime2.dart';
import 'extension_crypto.dart';
import 'extension_http.dart';
import 'extension_models.dart';
import 'extension_prelude.dart';
import 'system_proxy.dart';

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

  /// 扩展未自带 UA 时的默认 UA（prelude 里 navigator.userAgent 同值）。
  static const defaultUserAgent =
      'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/126.0 Mobile Safari/537.36';

  QuickJsRuntime2? _js;
  bool _loaded = false;

  /// 运行时按钮缓存：详情 build 每帧读 buttons，旧实现每 build
  /// 都 JS 求值+解码，且首次 build 同步加载整份扩展脚本（转场
  /// 掉帧）。JS 执行（call/emit/加载）后置脏，下次读重取一次。
  List<ExtensionButton>? _buttonsCache;
  int _callSeq = 0;
  final _pendingCalls = <int, Completer<dynamic>>{};
  Map<String, dynamic>? _storageCache;
  final List<ExtensionLogEntry> logs = [];

  /// JS setTimeout/setInterval 的宿主 Timer（id → Timer）。
  final Map<int, Timer> _timers = {};

  /// localStorage 增量落盘串行队列，避免并发 sync 互相覆盖。
  Future<void> _localStorageQueue = Future.value();

  /// 等待 localStorage 等异步持久化落盘（dispose 前/测试用）。
  Future<void> flushStorage() => _localStorageQueue;

  /// 清除本扩展全部 Cookie（jar 按扩展隔离，只动自己的
  /// __cookies，不碰 localStorage/其他扩展）。返回清除的
  /// 站点（host）数。先等 localStorage 队列落盘，避免
  /// 排队中的增量同步把旧 jar 写回。
  Future<int> clearCookies() async {
    await _localStorageQueue;
    final store = await _storage();
    final jar = store['__cookies'];
    final count = jar is Map ? jar.length : 0;
    if (count == 0 && !store.containsKey('__cookies')) return 0;
    store.remove('__cookies');
    await _persistStorage();
    _log('已清除 Cookie（$count 个站点）');
    return count;
  }

  /// 本扩展在某 URL 站点的 Cookie 头串（openUrl 打开网页时
  /// 预置进内置浏览器，带扩展登录态）。无则 null。
  Future<String?> cookieHeaderForUrl(String url) async {
    final store = await _storage();
    final jar = (store['__cookies'] as Map?) ?? const {};
    return cookieForHost(jar, cookieHostKey(url));
  }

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

  /// Cookie jar 的 key 是 host（小写），不是完整 URL：旧版
  /// setCookie 以完整 URL 为 key、_http 按 host 查，cookie 永远
  /// 发不出去。入参可为完整 URL 或裸 host。
  static String cookieHostKey(String urlOrHost) {
    final input = urlOrHost.trim();
    final host = Uri.tryParse(input)?.host ?? '';
    if (host.isNotEmpty) return host.toLowerCase();
    // 裸 host（可能带端口/路径）：剥掉 scheme、路径与端口。
    var bare = input.replaceFirst(RegExp(r'^[a-zA-Z][a-zA-Z0-9+.-]*://'), '');
    bare = bare.split('/').first.split('?').first;
    if (bare.startsWith('[')) {
      final end = bare.indexOf(']');
      if (end > 0) return bare.substring(0, end + 1).toLowerCase();
    }
    return bare.split(':').first.toLowerCase();
  }

  /// 读 jar 中某 host 的 cookie，兼容旧版完整 URL key。
  static String? cookieForHost(Map<dynamic, dynamic> jar, String host) {
    final direct = jar[host.toLowerCase()];
    if (direct is String && direct.isNotEmpty) return direct;
    for (final entry in jar.entries) {
      final key = '${entry.key}';
      if (key.contains('://') &&
          cookieHostKey(key) == host.toLowerCase() &&
          entry.value is String &&
          (entry.value as String).isNotEmpty) {
        return entry.value as String;
      }
    }
    return null;
  }

  /// 合并 cookie 串（新值按名覆盖旧值），避免 Set-Cookie 把
  /// setCookie 预置的 cookie（如 __cn_v）整串冲掉。
  static String mergeCookies(String? existing, String incoming) {
    final byName = <String, String>{};
    final order = <String>[];
    void addAll(String? raw) {
      if (raw == null) return;
      for (final part in raw.split(';')) {
        final pair = part.trim();
        final eq = pair.indexOf('=');
        if (eq <= 0) continue;
        final name = pair.substring(0, eq).trim();
        if (!byName.containsKey(name)) order.add(name);
        byName[name] = pair;
      }
    }

    addAll(existing);
    addAll(incoming);
    return [for (final name in order) byName[name]!].join('; ');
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

    final prelude = js.evaluate(extensionPrelude, name: '<moli-prelude>');
    if (prelude.isError) {
      throw ExtensionException('宿主 API 初始化失败：${prelude.stringResult}');
    }
    // localStorage 种子必须在扩展脚本执行前预载：脚本顶层同步
    // getItem 要能读到上次的值。call/emit 会先 await 存储加载；
    // 同步入口（buttons）未预载时种子为空，增量落盘不会覆盖旧键。
    final seed = _storageCache?['__localStorage'];
    js.evaluate(
      'moli.env.extensionVersion = ${jsonEncode(extension.config.version)};'
      '${allowNetwork ? '' : '__moliNoNetwork = true;'}'
      '__moliLocalStorageSeed(${jsonEncode(seed is Map ? seed : const {})});',
    );
    final result = js.evaluate(extension.script, name: '<$id>');
    if (result.isError) {
      throw ExtensionException(
        '扩展脚本加载失败：${result.stringResult}',
        extensionId: id,
      );
    }
    _loaded = true;
    _buttonsCache = null;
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
      case 'timer.set':
        final spec = (jsonDecode(arg) as Map).cast<String, dynamic>();
        final timerId = (spec['id'] as num).toInt();
        final ms = (spec['ms'] as num).toInt();
        _timers.remove(timerId)?.cancel();
        void fire() {
          final js = _js;
          if (js == null) return;
          js.setExecutionTimeout(300000);
          final r = js.evaluate('__moliTimerFire($timerId)');
          if (r.isError) _log('定时器回调失败：${r.stringResult}');
          js.executePendingJob();
        }

        _timers[timerId] = spec['interval'] == true
            ? Timer.periodic(Duration(milliseconds: ms), (_) => fire())
            : Timer(Duration(milliseconds: ms), () {
                _timers.remove(timerId);
                fire();
              });
        return '';
      case 'timer.clear':
        _timers.remove(int.tryParse(arg))?.cancel();
        return '';
      case 'crypto.randomBytes':
        final count = int.tryParse(arg) ?? 0;
        if (count < 0 || count > 65536) {
          throw const ExtensionException('getRandomValues 单次最多 65536 字节');
        }
        final random = Random.secure();
        return base64Encode([
          for (var i = 0; i < count; i++) random.nextInt(256),
        ]);
      case 'crypto.digest':
        final spec = (jsonDecode(arg) as Map).cast<String, dynamic>();
        final data = base64Decode('${spec['dataBase64'] ?? ''}');
        final digest = switch ('${spec['algo']}'.toUpperCase()) {
          'SHA-1' => crypto.sha1.convert(data),
          'SHA-256' => crypto.sha256.convert(data),
          'SHA-384' => crypto.sha384.convert(data),
          'SHA-512' => crypto.sha512.convert(data),
          'MD5' => crypto.md5.convert(data),
          final other => throw ExtensionException(
            'crypto.subtle.digest 不支持算法 $other（支持 SHA-1/256/384/512）',
          ),
        };
        return base64Encode(digest.bytes);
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
        final host = cookieHostKey('${payload['url']}');
        jar[host] = mergeCookies(
          cookieForHost(jar, host),
          '${payload['cookie']}',
        );
        // 清掉同 host 的旧版完整 URL key，避免双份残留。
        jar.removeWhere(
          (key, _) => key.contains('://') && cookieHostKey(key) == host,
        );
        store['__cookies'] = jar;
        await _persistStorage();
        return true;
      case 'http.getCookie':
        final store = await _storage();
        final jar = (store['__cookies'] as Map?) ?? const {};
        return cookieForHost(jar, cookieHostKey('${payload['url']}')) ?? '';
      case 'localStorage.sync':
        // 增量落盘：串行排队，按 set/remove/clear 应用到
        // __localStorage，不整表覆盖（未预载种子时也不丢旧键）。
        final sync = _localStorageQueue.then((_) async {
          final store = await _storage();
          final data =
              (store['__localStorage'] as Map?)?.cast<String, dynamic>() ??
              <String, dynamic>{};
          if (payload['clear'] == true) data.clear();
          final set = (payload['set'] as Map?) ?? const {};
          set.forEach((k, v) => data['$k'] = '$v');
          final remove = (payload['remove'] as List?) ?? const [];
          for (final k in remove) {
            data.remove('$k');
          }
          store['__localStorage'] = data;
          await _persistStorage();
        });
        _localStorageQueue = sync.catchError((Object e) {
          _log('localStorage 持久化失败：$e');
        });
        await sync;
        return true;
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
      case 'crypto.hmacMd5':
      case 'crypto.hmacSha1':
      case 'crypto.hmacSha256':
        final hmac = crypto.Hmac(
          name == 'crypto.hmacMd5'
              ? crypto.md5
              : name == 'crypto.hmacSha1'
              ? crypto.sha1
              : crypto.sha256,
          utf8.encode('${payload['key']}'),
        );
        return hmac.convert(utf8.encode('${payload['message']}')).toString();
      case 'crypto.aesEncrypt':
      case 'crypto.aesDecrypt':
      case 'crypto.desEncrypt':
      case 'crypto.desDecrypt':
        // data/iv 为 base64，key 为 UTF-8 字符串，返回 base64。
        var dataB64 = '${payload['data'] ?? ''}';
        var ivB64 = '${payload['iv'] ?? ''}';
        if (payload['ivPrefix'] == true) {
          // 密文前一分组为 IV（AES 16 字节/DES 8 字节），宿主侧切分
          final block = name.startsWith('crypto.des') ? 8 : 16;
          final raw = base64Decode(dataB64);
          if (raw.length <= block) {
            throw const ExtensionException('密文过短，无法切分 IV');
          }
          ivB64 = base64Encode(raw.sublist(0, block));
          dataB64 = base64Encode(raw.sublist(block));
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
          '${name.startsWith('crypto.des') ? 'DES' : 'AES'}/$mode/PKCS5Padding',
          '${payload['key'] ?? ''}',
          name.endsWith('Encrypt'),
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
          if (name == 'ui.openUrl') {
            // 未显式给 cookies 时带上本扩展在目标站点的
            // Cookie jar，内置浏览器打开即扩展登录态。
            final explicit = '${payload['cookies'] ?? payload['cookie'] ?? ''}'
                .trim();
            final jar = await cookieHeaderForUrl('${payload['url'] ?? ''}');
            if (jar != null && jar.isNotEmpty) {
              payload = {...payload, 'cookies': mergeCookies(jar, explicit)};
            }
          }
          return handler(name, payload);
        }
        throw ExtensionException('未知宿主调用 $name');
    }
  }

  /// 宿主直取字节（漫画页/验证码）：Dart 侧直接走原生 OkHttp
  /// 通道拿 Uint8List，不经 QuickJS、不拼 base64 字符串——旧
  /// __moliFetchBase64 每图要 JS 拼二进制串+btoa+JSON 回传+
  /// Dart 解码，数 MB 字符串在主线程/JS 线程反复拷贝，是条漫
  /// 滚动中出图一顿的主因。Cookie/UA/代理与扩展 fetch 同一套。
  Future<List<int>> fetchBytes(
    String url, {
    Map<String, String> headers = const {},
  }) async {
    if (!allowNetwork) {
      throw const ExtensionException('导入校验阶段禁止网络请求');
    }
    final r = await _performHttp({
      'method': 'GET',
      'url': url,
      'options': {'headers': headers},
    });
    if (r.response.status < 200 || r.response.status >= 300) {
      throw ExtensionException('图片请求失败 HTTP ${r.response.status} $url');
    }
    return r.response.bodyBytes;
  }

  Future<Map<String, dynamic>> _http(Map<String, dynamic> payload) async {
    final r = await _performHttp(payload);
    final response = r.response;
    final bytes = response.bodyBytes;
    final options =
        (payload['options'] as Map?)?.cast<String, dynamic>() ??
        const <String, dynamic>{};
    final contentType = response.header('content-type') ?? '';
    final charsetMatch = RegExp(
      r'charset=([\w-]+)',
      caseSensitive: false,
    ).firstMatch(contentType);
    final charset = (charsetMatch?.group(1) ?? 'utf-8').toLowerCase();
    final text = (charset.contains('gbk') || charset.contains('gb2312'))
        ? gbk.decode(bytes)
        : utf8.decode(bytes, allowMalformed: true);
    if (response.status >= 400) {
      final excerpt = text.length > 8000
          ? '${text.substring(0, 8000)}…（共 ${text.length} 字符，已截断）'
          : text;
      _log('HTTP ${response.status} 响应体：$excerpt');
    }
    return {
      'status': response.status,
      'statusText': response.statusText,
      'headers': {
        for (final entry in response.headers.entries)
          entry.key: entry.value.join(', '),
      },
      'body': text,
      if (options['wantBytes'] == true) 'bodyBase64': base64Encode(bytes),
      'url': r.finalUrl.toString(),
      'redirected': response.redirected,
    };
  }

  Future<
    ({
      ExtensionHttpResponse response,
      Uri finalUrl,
      Uri url,
      String method,
      String userAgent,
      ProxyRoute route,
      Stopwatch sw,
      List<String> cookieNames,
    })
  >
  _performHttp(Map<String, dynamic> payload) async {
    final method = '${payload['method'] ?? 'GET'}'.toUpperCase();
    final url = Uri.parse('${payload['url']}');
    final options =
        (payload['options'] as Map?)?.cast<String, dynamic>() ??
        const <String, dynamic>{};
    final timeoutMs = (options['timeout'] as num?)?.toInt() ?? 300000;
    // 系统代理：请求前节流刷新（Clash 系统代理模式等），路由同时
    // 给原生通道（proxyHost/proxyPort）与 Dart 回退（findProxy）。
    await SystemProxy.ensureFresh();
    final route = SystemProxy.routeFor(url);
    final proxy = proxyFromDirective(route.directive);
    final sw = Stopwatch()..start();

    // 组装请求头：扩展显式头优先；UA 缺省补浏览器 UA（Dart
    // HttpClient 预置 Dart/x.y UA，站点按 UA 拦 403，旧代码
    // 「UA 为空才设」永不触发）。Cookie jar 按扩展隔离、host
    // 维度，显式 Cookie 头按名优先，jar 补齐不覆盖。
    final headers = <String, String>{};
    ((options['headers'] as Map?) ?? const {}).forEach((k, v) {
      headers['$k'] = '$v';
    });
    String? headerValue(String name) {
      for (final entry in headers.entries) {
        if (entry.key.toLowerCase() == name) return entry.value;
      }
      return null;
    }

    final userAgent = headerValue('user-agent') ?? defaultUserAgent;
    if (headerValue('user-agent') == null) {
      headers['User-Agent'] = userAgent;
    }
    final store = await _storage();
    final jar = (store['__cookies'] as Map?) ?? const {};
    final mergedCookie = mergeCookies(
      cookieForHost(jar, url.host),
      headerValue('cookie') ?? '',
    );
    var cookieNames = const <String>[];
    if (mergedCookie.isNotEmpty) {
      headers.removeWhere((k, _) => k.toLowerCase() == 'cookie');
      headers['Cookie'] = mergedCookie;
      cookieNames = [
        for (final part in mergedCookie.split(';'))
          part.trim().split('=').first.trim(),
      ];
    }

    // 请求体：form / bodyBase64 / body 三选一，与旧实现一致。
    List<int>? bodyBytes;
    final form = options['form'];
    final bodyBase64 = options['bodyBase64'];
    final body = options['body'];
    if (form is Map) {
      final encoded = form.entries
          .map(
            (e) =>
                '${Uri.encodeQueryComponent('${e.key}')}=${Uri.encodeQueryComponent('${e.value}')}',
          )
          .join('&');
      headers.removeWhere((k, _) => k.toLowerCase() == 'content-type');
      headers['Content-Type'] =
          'application/x-www-form-urlencoded; charset=utf-8';
      bodyBytes = utf8.encode(encoded);
    } else if (bodyBase64 is String && bodyBase64.isNotEmpty) {
      bodyBytes = base64Decode(bodyBase64);
    } else if (body != null) {
      bodyBytes = utf8.encode('$body');
    }

    final request = ExtensionHttpRequest(
      method: method,
      url: url,
      headers: headers,
      bodyBytes: bodyBytes,
      timeoutMs: timeoutMs,
      followRedirects: options['followRedirects'] != false,
      proxyHost: proxy?.host,
      proxyPort: proxy?.port,
      proxyType: proxy == null ? null : 'http',
    );
    try {
      // Android 优先原生 OkHttp（TLS 指纹与 Legado 一致；Dart
      // HttpClient 指纹被爱下等站点 WAF 拦 403，真机实测）。
      // 通道不可用（云端/桌面）回退 Dart；原生网络错误不回退，
      // 避免重复请求掩盖真实失败。
      ExtensionHttpResponse response;
      try {
        response = await ExtensionHttp.requestViaNative(request);
      } on ExtensionHttpUnavailable {
        response = await ExtensionHttp.requestViaDart(
          request,
          defaultUserAgent: defaultUserAgent,
        );
      }
      final bytes = response.bodyBytes;
      final finalUrl = response.url.host.isEmpty ? url : response.url;
      // 收 Set-Cookie 进 jar（按名合并，不冲掉预置 cookie）
      final pairs = response.setCookies
          .map((c) => c.split(';').first.trim())
          .where((c) => c.contains('='))
          .toList();
      if (pairs.isNotEmpty) {
        final mutableJar =
            (store['__cookies'] as Map?)?.cast<String, dynamic>() ??
            <String, dynamic>{};
        final host = finalUrl.host.toLowerCase();
        mutableJar[host] = mergeCookies(
          cookieForHost(mutableJar, host),
          pairs.join('; '),
        );
        mutableJar.removeWhere(
          (key, _) => key.contains('://') && cookieHostKey(key) == host,
        );
        store['__cookies'] = mutableJar;
        await _persistStorage();
      }
      _log(
        'HTTP $method ${url.host}${url.path} → ${response.status} '
        '（${bytes.length} 字节，${sw.elapsedMilliseconds}ms，'
        '${response.engine}，${route.description}，UA: $userAgent'
        '${cookieNames.isEmpty ? '' : '，cookie: ${cookieNames.join(',')}'}）',
      );
      return (
        response: response,
        finalUrl: finalUrl,
        url: url,
        method: method,
        userAgent: userAgent,
        route: route,
        sw: sw,
        cookieNames: cookieNames,
      );
    } on TimeoutException {
      throw ExtensionException(
        'HTTP $method ${url.host}${url.path} 超时（${timeoutMs}ms，'
        '${route.description}，UA: $userAgent）',
      );
    } on ExtensionHttpException catch (e) {
      throw ExtensionException(
        'HTTP $method ${url.host}${url.path} 网络失败'
        '（${route.description}，UA: $userAgent）：${e.message}',
      );
    } catch (e) {
      if (e is ExtensionException) rethrow;
      throw ExtensionException(
        'HTTP $method ${url.host}${url.path} 网络失败'
        '（${route.description}，UA: $userAgent）：$e',
      );
    }
  }

  /// 调用扩展函数，返回 JSON 归一化后的值。
  Future<dynamic> call(String functionName, List<dynamic> args) async {
    // 先预载存储（localStorage 种子），再加载扩展脚本。
    if (!_loaded) await _storage();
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
    _buttonsCache = null;
    try {
      final value = await completer.future.timeout(const Duration(minutes: 10));
      final count = value is List
          ? '${value.length} 条'
          : value is String
          ? '${value.length} 字符'
          : '完成';
      _log('$functionName → $count（${sw.elapsedMilliseconds}ms）');
      _buttonsCache = null;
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
    if (!_loaded) await _storage();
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
    _buttonsCache = null;
    try {
      final result = await completer.future.timeout(const Duration(minutes: 2));
      _buttonsCache = null;
      return result;
    } catch (e) {
      _pendingCalls.remove(callId);
      _log('事件 $event 处理失败：$e');
      return null;
    }
  }

  /// 异步确保脚本已加载（预载 storage 后同步求值）。详情页在
  /// 加载路径调用，build 只读 [buttons] 缓存。
  Future<void> ensureLoaded() async {
    if (!_loaded) await _storage();
    _ensureLoaded();
  }

  /// 运行时注册的按钮（moli.ui.addButton）。未加载时返回空，
  /// 绝不在 build 里同步加载脚本；加载由 call/emit 在加载路径
  /// 完成，按钮随下一次 setState 出现。
  List<ExtensionButton> runtimeButtons() {
    if (!_loaded) return const [];
    final cached = _buttonsCache;
    if (cached != null) return cached;
    final r = _js!.evaluate('JSON.stringify(__moliButtons)');
    if (r.isError) return const [];
    final decoded = jsonDecode(r.stringResult) as List;
    final buttons = [
      for (final b in decoded)
        if (b is Map) ExtensionButton.fromJson(b.cast<String, dynamic>()),
    ];
    _buttonsCache = buttons;
    return buttons;
  }

  List<ExtensionButton> get buttons => [
    ...extension.config.buttons,
    ...runtimeButtons(),
  ];

  void dispose() {
    for (final timer in _timers.values) {
      timer.cancel();
    }
    _timers.clear();
    _js?.dispose();
    _js = null;
    _loaded = false;
    _buttonsCache = null;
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
        'book' ||
        'comic' ||
        'audio' ||
        'video' ||
        'aggregate' => ['search', 'getChapters', 'getContent'],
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
}
