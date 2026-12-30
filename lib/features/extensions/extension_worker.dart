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

/// QuickJS 后台 worker（batch116）：每扩展一个后台 isolate，
/// 脚本解析/执行、prelude、__hostSync 纯计算（crypto/定时器/
/// 日志）、AES/DES/HMAC/archive 与 HTTP 响应体解码都在这里跑，
/// 主 isolate 只做消息往返与平台能力代理（OkHttp 通道、存储、
/// Cookie jar、UI 动作，见 extension_runtime.dart）。
///
/// FFI 约束实测：QuickJS 桥的 channel 回调是同线程同步回调
/// （Pointer.fromFunction），worker 在自己线程里 jsEval、原生
/// 同步回调回 worker 的 Dart 闭包，自洽可用（云端 Linux 桥
/// 真跑验证；真机同 .so 同机制，待真机验收）。
///
/// 协议（List 消息）：
/// 主→worker：load / call / hostResult / query / shutdown
/// worker→主：ready / loaded / result / host / log / timers /
///            queryResult / fatal
void extensionWorkerMain(SendPort mainPort) {
  final worker = _ExtensionWorker(mainPort);
  worker.run();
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

class _ExtensionWorker {
  _ExtensionWorker(this._main);

  final SendPort _main;
  final ReceivePort _port = ReceivePort();
  QuickJsRuntime2? _js;
  int _executionTimeoutMs = 300000;
  final Map<int, Timer> _timers = {};

  /// 在途 call/emit id（__hostDone 回来时移除）：interrupt 异常
  /// 绕过 JS try/catch 变成未捕获 rejection、__hostDone 永不
  /// 回调，靠这里把在途调用明确报错而不是挂到 call 超时。
  final Set<int> _pendingCallIds = {};

  void run() {
    _main.send(['ready', _port.sendPort]);
    _port.listen((message) {
      try {
        _handle(message as List);
      } catch (e) {
        _main.send(['fatal', '$e']);
      }
    });
  }

  void _log(String message) => _main.send(['log', message]);

  void _handle(List message) {
    switch (message[0]) {
      case 'load':
        _load(
          script: message[1] as String,
          version: message[2] as String,
          allowNetwork: message[3] as bool,
          seed: (message[4] as Map).cast<String, dynamic>(),
          executionTimeoutMs: message[5] as int,
          extensionId: message[6] as String,
        );
      case 'call':
        _call(
          id: message[1] as int,
          kind: message[2] as String,
          name: message[3] as String,
          args: message[4],
          argsIsJson: message[5] as bool,
        );
      case 'hostResult':
        _resolveHost(message[1] as int, message[2] as bool, message[3]);
      case 'query':
        _query(message[1] as int, message[2] as String);
      case 'shutdown':
        _shutdown();
    }
  }

  void _shutdown() {
    for (final timer in _timers.values) {
      timer.cancel();
    }
    _timers.clear();
    _js?.dispose();
    _js = null;
    _port.close();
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

  void _load({
    required String script,
    required String version,
    required bool allowNetwork,
    required Map<String, dynamic> seed,
    required int executionTimeoutMs,
    required String extensionId,
  }) {
    _executionTimeoutMs = executionTimeoutMs;
    try {
      final js = QuickJsRuntime2(
        timeout: executionTimeoutMs,
        memoryLimit: 256 * 1024 * 1024,
        hostPromiseRejectionHandler: (reason) {
          _log('未捕获 Promise 异常：$reason');
          if ('$reason'.contains('interrupted') && _pendingCallIds.isNotEmpty) {
            final ids = List.of(_pendingCallIds);
            _pendingCallIds.clear();
            for (final pendingId in ids) {
              _main.send([
                'result',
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
            callId.toInt(),
            true,
            decoded['value'],
            _buttonsSnapshot(),
          ]);
        } else {
          _main.send([
            'result',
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
        'moli.env.extensionVersion = ${jsonEncode(version)};'
        '${allowNetwork ? '' : '__moliNoNetwork = true;'}'
        '__moliLocalStorageSeed(${jsonEncode(seed)});',
      );
      final result = js.evaluate(script, name: '<$extensionId>');
      if (result.isError) {
        throw ExtensionException(
          '扩展脚本加载失败：${result.stringResult}',
          extensionId: extensionId,
        );
      }
      js.executePendingJob();
      _main.send(['loaded', true, null, _buttonsSnapshot()]);
    } catch (e) {
      _main.send(['loaded', false, '$e', const []]);
    }
  }

  void _call({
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
      _main.send(['result', id, false, '扩展运行时未加载', const []]);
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
        id,
        false,
        kind == 'emit' ? r.stringResult : '$name 调用失败：${r.stringResult}',
        _buttonsSnapshot(),
      ]);
      return;
    }
    js.executePendingJob();
  }

  void _query(int reqId, String what) {
    final js = _js;
    if (js == null) {
      _main.send(['queryResult', reqId, false, '扩展运行时未加载']);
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
    getPlayUrl: typeof getPlayUrl
  }
})''',
        _ => throw ExtensionException('未知查询 $what'),
      };
      final r = js.evaluate(code);
      if (r.isError) {
        _main.send(['queryResult', reqId, false, r.stringResult]);
        return;
      }
      _main.send(['queryResult', reqId, true, jsonDecode(r.stringResult)]);
    } catch (e) {
      _main.send(['queryResult', reqId, false, '$e']);
    }
  }

  /// JS __moliHost 异步调用：纯计算本地完成，其余转发主 isolate
  /// 代理（fetch/存储/Cookie/UI），结果经 hostResult 回来。
  void _hostCall(String name, String payloadJson, int callId) {
    if (_localHostCalls.contains(name)) {
      try {
        final payload = (jsonDecode(payloadJson) as Map)
            .cast<String, dynamic>();
        _resolveHost(callId, true, _dispatchLocal(name, payload));
      } catch (e) {
        _log('宿主调用 $name 失败：$e');
        _resolveHost(callId, false, '$e');
      }
      return;
    }
    _main.send(['host', callId, name, payloadJson]);
  }

  void _resolveHost(int callId, bool ok, Object? value) {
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
    final text = (charset.contains('gbk') || charset.contains('gb2312'))
        ? gbk.decode(bytes)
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
          js.setExecutionTimeout(_executionTimeoutMs);
          final r = js.evaluate('__moliTimerFire($timerId)');
          if (r.isError) _log('定时器回调失败：${r.stringResult}');
          js.executePendingJob();
          _main.send(['timers', _timers.length]);
        }

        _timers[timerId] = spec['interval'] == true
            ? Timer.periodic(Duration(milliseconds: ms), (_) => fire())
            : Timer(Duration(milliseconds: ms), () {
                _timers.remove(timerId);
                fire();
              });
        _main.send(['timers', _timers.length]);
        return '';
      case 'timer.clear':
        _timers.remove(int.tryParse(arg))?.cancel();
        _main.send(['timers', _timers.length]);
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
