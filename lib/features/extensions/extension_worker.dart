import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:math';

import 'package:archive/archive.dart' as archive_pkg;
import 'package:crypto/crypto.dart' as crypto;
import 'package:fast_gbk/fast_gbk.dart';

import '../../third_party/quickjs/quickjs_runtime2.dart';
import 'extension_crypto.dart';
import 'extension_models.dart';
import 'extension_prelude.dart';

/// QuickJS 后台 worker（batch116 起后台 isolate，batch117 改
/// 单 isolate 多 session）：全部扩展共用一个后台 isolate，
/// 每扩展一个独立 QuickJS runtime（session），JS 在 worker
/// 线程串行执行，await fetch/UI 等待期间不占线程，聚合搜索
/// 网络等待全并行，UI 线程永不跑 JS。主 isolate 只做消息
/// 往返与平台能力代理（OkHttp 通道、存储、Cookie jar、UI）。
///
/// batch117 实测约束：多个 QuickJS runtime 在不同线程同时
/// 执行会互相污染（并发 evaluate 抛异常/挂死、宿主回调进错
/// isolate），v0.0.70 每扩展一个 isolate 因此好多扩展打开/
/// 搜索一直加载。单 worker 线程串行 JS 与 v0.0.69 前主线程
/// 串行语义一致，只是搬离 UI 线程。channel 回调每 runtime
/// 用 NativeCallable.isolateLocal（见 ffi.dart）。
///
/// 协议（List 消息，第二项恒为 extensionId）：
/// 主→worker：load / call / hostResult / query / shutdown
/// worker→主：ready / loaded / result / host / log / timers /
///            queryResult / fatal
@pragma('vm:entry-point')
void extensionWorkerMain(SendPort mainPort) {
  _ExtensionWorkerManager(mainPort).run();
}

/// worker 内本地完成的异步宿主调用：纯 Dart 计算，不回主线程。
const _localHostCalls = {
  'crypto.hmacMd5',
  'crypto.hmacSha1',
  'crypto.hmacSha256',
  'crypto.aesEncrypt',
  'crypto.aesDecrypt',
  'crypto.desEncrypt',
  'crypto.desDecrypt',
  'archive.unzipText',
};

class _ExtensionWorkerManager {
  _ExtensionWorkerManager(this._main);

  final SendPort _main;
  final ReceivePort _port = ReceivePort();
  final Map<String, _ExtensionSession> _sessions = {};

  /// 消息串行链：JS 执行段在 worker 线程逐个跑，不并发。
  Future<void> _chain = Future.value();

  void run() {
    _main.send(['ready', _port.sendPort]);
    _port.listen((message) {
      final list = message as List;
      _enqueue(list.length > 1 ? '${list[1]}' : null, () => _handle(list));
    });
  }

  void _enqueue(String? extensionId, void Function() task) {
    _chain = _chain.then((_) => task()).catchError((
      Object e,
      StackTrace stack,
    ) {
      _main.send(['fatal', extensionId, '$e\n$stack']);
    });
  }

  void _handle(List message) {
    final extensionId = message[1] as String;
    switch (message[0]) {
      case 'load':
        _sessions.remove(extensionId)?.shutdown();
        final session = _ExtensionSession(
          _main,
          extensionId,
          (task) => _enqueue(extensionId, task),
        );
        _sessions[extensionId] = session;
        session.load(
          script: message[2] as String,
          allowNetwork: message[3] as bool,
          seed: (message[4] as Map).cast<String, dynamic>(),
          executionTimeoutMs: message[5] as int,
          appVersion: message.length > 6 ? '${message[6]}' : '',
        );
      case 'call':
        final session = _sessions[extensionId];
        if (session == null) {
          _main.send([
            'result',
            extensionId,
            message[2],
            false,
            '扩展运行时未加载',
            const [],
          ]);
          return;
        }
        session.call(
          id: message[2] as int,
          kind: message[3] as String,
          name: message[4] as String,
          args: message[5],
          argsIsJson: message[6] as bool,
        );
      case 'hostResult':
        _sessions[extensionId]?.resolveHost(
          message[2] as int,
          message[3] as bool,
          message[4],
        );
      case 'query':
        final session = _sessions[extensionId];
        if (session == null) {
          _main.send([
            'queryResult',
            extensionId,
            message[2],
            false,
            '扩展运行时未加载',
          ]);
          return;
        }
        session.query(message[2] as int, message[3] as String);
      case 'shutdown':
        _sessions.remove(extensionId)?.shutdown();
    }
  }
}

class _ExtensionSession {
  _ExtensionSession(this._main, this._extensionId, this._enqueue);

  final SendPort _main;
  final String _extensionId;
  final void Function(void Function()) _enqueue;
  QuickJsRuntime2? _js;
  int _executionTimeoutMs = 300000;
  final Map<int, Timer> _timers = {};

  /// 在途 call/emit id（__hostDone 回来时移除）：interrupt 异常
  /// 绕过 JS try/catch 变成未捕获 rejection、__hostDone 永不
  /// 回调，靠这里把在途调用明确报错而不是挂到 call 超时。
  final Set<int> _pendingCallIds = {};

  void _log(String message) => _main.send(['log', _extensionId, message]);

  void shutdown() {
    for (final timer in _timers.values) {
      timer.cancel();
    }
    _timers.clear();
    _js?.dispose();
    _js = null;
  }

  List<dynamic> _buttonsSnapshot() {
    final js = _js;
    if (js == null) return const [];
    final r = js.evaluate('JSON.stringify(__moliButtons)');
    if (r.isError) return const [];
    try {
      final decoded = jsonDecode(r.stringResult);
      return decoded is List ? decoded : const [];
    } catch (_) {
      return const [];
    }
  }

  void load({
    required String script,
    required bool allowNetwork,
    required Map<String, dynamic> seed,
    required int executionTimeoutMs,
    String appVersion = '',
  }) {
    _executionTimeoutMs = executionTimeoutMs;
    try {
      final js = QuickJsRuntime2(
        timeout: executionTimeoutMs,
        // 后台 isolate 线程原生栈小于主线程：1MB 栈限在深递归
        // 时可能先撞原生栈底（云端实测 depth2000 segfault），
        // 768KB 让 QuickJS 先抛 stack overflow 而不是崩进程
        // （云端 depth1000 可过、2000 优雅报错）；顶层入口
        // 重设 stack top 见 ffi.dart batch126。
        stackSize: 768 * 1024,
        memoryLimit: 256 * 1024 * 1024,
        hostPromiseRejectionHandler: (reason) {
          _log('未捕获 Promise 异常：$reason');
          if ('$reason'.contains('interrupted') && _pendingCallIds.isNotEmpty) {
            final ids = List.of(_pendingCallIds);
            _pendingCallIds.clear();
            for (final pendingId in ids) {
              _main.send([
                'result',
                _extensionId,
                pendingId,
                false,
                '扩展 JS 执行超过 CPU 上限 ${executionTimeoutMs}ms 被打断'
                    '（死循环或超长同步计算）',
                null,
              ]);
            }
          }
        },
      );
      _js = js;
      final setGlobal = js
          .evaluate('(key, val) => { this[key] = val; }')
          .rawResult;
      void bind(String name, Function fn) {
        (setGlobal as dynamic).invoke([name, fn]);
      }

      bind('__hostCall', (String name, String payloadJson, num callId) {
        _hostCall(name, payloadJson, callId.toInt());
      });
      bind('__hostDone', (num callId, String resultJson) {
        _pendingCallIds.remove(callId.toInt());
        // 结果 JSON 在 worker 解码，主线程只收对象图，不再
        // jsonDecode 大正文/大目录。
        final decoded = jsonDecode(resultJson) as Map<String, dynamic>;
        if (decoded['ok'] == true) {
          _main.send([
            'result',
            _extensionId,
            callId.toInt(),
            true,
            decoded['value'],
            _buttonsSnapshot(),
          ]);
        } else {
          _main.send([
            'result',
            _extensionId,
            callId.toInt(),
            false,
            '${decoded['error']}',
            _buttonsSnapshot(),
          ]);
        }
      });
      bind('__hostSync', (String name, String arg) => _handleSync(name, arg));

      final prelude = js.evaluate(extensionPrelude, name: '<moli-prelude>');
      if (prelude.isError) {
        throw ExtensionException('宿主 API 初始化失败：${prelude.stringResult}');
      }
      // localStorage 种子必须在扩展脚本执行前预载：脚本顶层同步
      // getItem 要能读到上次的值（主侧 load 前已 await 存储）。
      js.evaluate(
        '${allowNetwork ? '' : '__moliNoNetwork = true;'}'
        // moli.env.appVersion 在扩展脚本执行前注入真实版本号。
        'moli.env.appVersion = ${jsonEncode(appVersion)};'
        '__moliLocalStorageSeed(${jsonEncode(seed)});',
      );
      final result = js.evaluate(script, name: '<$_extensionId>');
      if (result.isError) {
        throw ExtensionException(
          '扩展脚本加载失败：${result.stringResult}',
          extensionId: _extensionId,
        );
      }
      js.executePendingJob();
      _main.send(['loaded', _extensionId, true, null, _buttonsSnapshot()]);
    } catch (e) {
      _main.send(['loaded', _extensionId, false, '$e', const []]);
    }
  }

  void call({
    required int id,
    required String kind,
    required String name,
    required Object? args,
    required bool argsIsJson,
  }) {
    // args JSON 编码在 worker 做，不占主线程；emit 的 ctx 是
    // args[0]（主侧统一按参数表发送）。
    final argsJson = argsIsJson
        ? (kind == 'emit'
              ? jsonEncode((jsonDecode(args as String) as List).first)
              : args as String)
        : jsonEncode(kind == 'emit' ? (args as List).first : args);
    final js = _js;
    if (js == null) {
      _main.send(['result', _extensionId, id, false, '扩展运行时未加载', const []]);
      return;
    }
    _pendingCallIds.add(id);
    js.setExecutionTimeout(_executionTimeoutMs);
    final entry = kind == 'emit' ? '__moliEmit' : '__moliCall';
    final r = js.evaluate(
      '$entry($id, ${jsonEncode(name)}, ${jsonEncode(argsJson)})',
    );
    if (r.isError) {
      _pendingCallIds.remove(id);
      _main.send([
        'result',
        _extensionId,
        id,
        false,
        kind == 'emit' ? r.stringResult : '$name 调用失败：${r.stringResult}',
        _buttonsSnapshot(),
      ]);
      return;
    }
    js.executePendingJob();
  }

  void query(int reqId, String what) {
    final js = _js;
    if (js == null) {
      _main.send(['queryResult', _extensionId, reqId, false, '扩展运行时未加载']);
      return;
    }
    try {
      js.setExecutionTimeout(_executionTimeoutMs);
      final code = switch (what) {
        'config' =>
          '''
JSON.stringify({
  config: (typeof config !== 'undefined' ? config : null),
  fns: {
    search: typeof search, explore: typeof explore,
    getDetail: typeof getDetail, getChapters: typeof getChapters,
    getContent: typeof getContent, getEpisodes: typeof getEpisodes,
    getPlayUrl: typeof getPlayUrl, synthesize: typeof synthesize
  }
})''',
        _ => throw ExtensionException('未知查询 $what'),
      };
      final r = js.evaluate(code);
      if (r.isError) {
        _main.send(['queryResult', _extensionId, reqId, false, r.stringResult]);
        return;
      }
      _main.send([
        'queryResult',
        _extensionId,
        reqId,
        true,
        jsonDecode(r.stringResult),
      ]);
    } catch (e) {
      _main.send(['queryResult', _extensionId, reqId, false, '$e']);
    }
  }

  /// JS __moliHost 异步调用：纯计算本地完成，其余转发主 isolate
  /// 代理（fetch/存储/Cookie/UI），结果经 hostResult 回来。
  void _hostCall(String name, String payloadJson, int callId) {
    if (_localHostCalls.contains(name)) {
      try {
        final payload = (jsonDecode(payloadJson) as Map)
            .cast<String, dynamic>();
        resolveHost(callId, true, _dispatchLocal(name, payload));
      } catch (e) {
        _log('宿主调用 $name 失败：$e');
        resolveHost(callId, false, '$e');
      }
      return;
    }
    _main.send(['host', _extensionId, callId, name, payloadJson]);
  }

  void resolveHost(int callId, bool ok, Object? value) {
    final js = _js;
    if (js == null) return;
    Object? resolved = value;
    if (ok && value is Map && value['__moliHttpRaw'] == true) {
      // HTTP 响应体字节经 TransferableTypedData 零拷贝过来，
      // charset 解码/base64 在 worker 做，不压主线程帧。
      try {
        resolved = _decodeHttpRaw(value.cast<String, dynamic>());
      } catch (e) {
        ok = false;
        resolved = '$e';
      }
    }
    final result = ok
        ? {'ok': true, 'value': resolved}
        : {'ok': false, 'error': '$resolved'};
    js.setExecutionTimeout(_executionTimeoutMs);
    final r = js.evaluate(
      '__moliResolve($callId, ${jsonEncode(jsonEncode(result))})',
    );
    if (r.isError) _log('回传宿主结果失败：${r.stringResult}');
    js.executePendingJob();
  }

  Map<String, dynamic> _decodeHttpRaw(Map<String, dynamic> raw) {
    final transferable = raw['bodyBytes'] as TransferableTypedData;
    final bytes = transferable.materialize().asUint8List();
    final headers = (raw['headers'] as Map).cast<String, dynamic>();
    final contentType = '${raw['contentType'] ?? ''}';
    final charsetMatch = RegExp(
      r'charset=([\w-]+)',
      caseSensitive: false,
    ).firstMatch(contentType);
    final charset = (charsetMatch?.group(1) ?? 'utf-8').toLowerCase();
    final text =
        (charset.contains('gbk') ||
            charset.contains('gb2312') ||
            charset.contains('gb18030'))
        ? gbk.decode(bytes, allowMalformed: true)
        : utf8.decode(bytes, allowMalformed: true);
    final status = raw['status'] as int;
    if (status >= 400) {
      final excerpt = text.length > 8000
          ? '${text.substring(0, 8000)}…（共 ${text.length} 字符，已截断）'
          : text;
      _log('HTTP $status 响应体：$excerpt');
    }
    return {
      'status': status,
      'statusText': raw['statusText'],
      'headers': headers,
      'body': text,
      if (raw['wantBytes'] == true) 'bodyBase64': base64Encode(bytes),
      'url': raw['url'],
      'redirected': raw['redirected'],
    };
  }

  Object? _dispatchLocal(String name, Map<String, dynamic> payload) {
    switch (name) {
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
        throw ExtensionException('未知本地宿主调用 $name');
    }
  }

  /// __hostSync：同步语义在 worker 内自洽（纯计算 + worker
  /// Dart Timer），不往返主线程，扩展同步调用习惯不变。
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
      case 'text.decodeGbk':
        // TextDecoder('gbk') 同步宿主解码（batch257）：入
        // base64 原字节，出 base64(utf8 文本)，fatal 时非法
        // 序列抛错、否则 U+FFFD 替换（与浏览器语义一致）。
        final spec = (jsonDecode(arg) as Map).cast<String, dynamic>();
        final bytes = base64Decode('${spec['dataBase64'] ?? ''}');
        final text = gbk.decode(bytes, allowMalformed: spec['fatal'] != true);
        return base64Encode(utf8.encode(text));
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
          // 定时器回调也是 JS 执行段：进 worker 串行链
          // （batch117 单线程串行），不与其它扩展 JS 并发。
          _enqueue(() {
            final js = _js;
            if (js == null) return;
            js.setExecutionTimeout(_executionTimeoutMs);
            final r = js.evaluate('__moliTimerFire($timerId)');
            if (r.isError) _log('定时器回调失败：${r.stringResult}');
            js.executePendingJob();
            _main.send(['timers', _extensionId, _timers.length]);
          });
        }

        _timers[timerId] = spec['interval'] == true
            ? Timer.periodic(Duration(milliseconds: ms), (_) => fire())
            : Timer(Duration(milliseconds: ms), () {
                _timers.remove(timerId);
                fire();
              });
        _main.send(['timers', _extensionId, _timers.length]);
        return '';
      case 'timer.clear':
        _timers.remove(int.tryParse(arg))?.cancel();
        _main.send(['timers', _extensionId, _timers.length]);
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
}
