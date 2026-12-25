import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;

import '../../third_party/quickjs/quickjs_runtime2.dart';
import 'legado_js_prelude.dart';

/// Raised when a Legado JS rule fails or exceeds the runtime budget.
class LegadoJsException implements Exception {
  LegadoJsException(this.message);
  final String message;
  @override
  String toString() => 'LegadoJsException: $message';
}

/// Small synchronous bridge between a Legado book source's JS and Dart.
///
/// Every call creates its own QuickJS runtime (the jsLib may declare globals
/// and state), installs the host functions the prelude expects, evaluates
/// [legadoJsPrelude] and the source's jsLib, then runs rule snippets.
/// All calls are synchronous: the source's rules only do pure computation
/// (xxtea/md5/RSA). HTTP has already happened in Dart.
class LegadoJs {
  LegadoJs({
    required this.jsLib,
    required this.sourceKey,
    required this.readVariable,
    required this.writeVariable,
  });

  final String jsLib;
  final String sourceKey;
  final String? Function() readVariable;
  final void Function(String value) writeVariable;

  QuickJsRuntime2? _rt;
  final Set<String> _boundNames = <String>{};

  /// Set by `java.refreshExplore()` inside a select action: the explore URL
  /// rule should be re-evaluated so the category list reflects new state.
  bool refreshExploreRequested = false;

  bool get isOpen => _rt != null;

  void _open() {
    if (_rt != null) return;
    final rt = QuickJsRuntime2(timeout: 15000);
    _rt = rt;
    final setter = rt
        .evaluate('(name, fn) => { globalThis[name] = fn; }')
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
      (dynamic spkiB64, dynamic chunkB64) => _rsaDecrypt(
        spkiB64 as String,
        chunkB64 as String,
      ),
    ]);
    setter.invoke(['__hostGetVariable', () => readVariable() ?? '']);
    setter.invoke(['__hostSetVariable', (dynamic v) => writeVariable('${v ?? ''}')]);
    _runRaw('globalThis.__moliRefreshExplore = false;');
    final pre = _runRaw(legadoJsPrelude);
    if (pre != null && pre['ok'] == false) {
      throw LegadoJsException('JS 兼容层失败: ${pre['error']}');
    }
    if (jsLib.trim().isNotEmpty) {
      final lib = _runRaw(jsLib);
      if (lib != null && lib['ok'] == false) {
        throw LegadoJsException('书源 jsLib 执行失败: ${lib['error']}');
      }
    }
  }

  Map<String, dynamic>? _runRaw(String code) {
    final rt = _rt!;
    final res = rt.evaluate(code);
    if (res.isError) return {'ok': false, 'error': res.stringResult};
    return null;
  }

  String _jsJson(dynamic value) {
    final s = jsonEncode(value);
    return s
        .replaceAll('\u2028', '\\u2028')
        .replaceAll('\u2029', '\\u2029');
  }

  void _bind(Map<String, dynamic>? bindings) {
    final names = <String>{..._boundNames, ...?bindings?.keys};
    final buf = StringBuffer();
    for (final name in names) {
      buf.write('globalThis[');
      buf.write(_jsJson(name));
      buf.write('] = ');
      buf.write(
        bindings != null && bindings.containsKey(name)
            ? _jsJson(bindings[name])
            : 'undefined',
      );
      buf.write(';');
    }
    _boundNames.addAll(names);
    if (buf.isNotEmpty) {
      final r = _rt!.evaluate(buf.toString());
      if (r.isError) {
        throw LegadoJsException('绑定变量失败: ${r.stringResult}');
      }
    }
  }

  /// Evaluate a rule snippet, returning the script completion value.
  dynamic eval(String code, {Map<String, dynamic>? bindings}) {
    _open();
    _bind(bindings);
    final wrapped =
        '(function(){ try { var __moliV = (0, eval)(${_jsJson(code)}); '
        'if (__moliV instanceof String || (typeof __moliJavaString !== "undefined" && __moliV instanceof __moliJavaString)) __moliV = String(__moliV); '
        'return JSON.stringify({ok:true, value: (__moliV === undefined ? null : __moliV)}, function(k, v){ return typeof v === "bigint" ? v.toString() : v; }); '
        '} catch (e) { return JSON.stringify({ok:false, error: String((e && e.message) || e) + "\\n" + String((e && e.stack) || "")}); } })()';
    final res = _rt!.evaluate(wrapped);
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
      final flag = _rt!.evaluate('globalThis.__moliRefreshExplore === true');
      if (flag.rawResult == true) refreshExploreRequested = true;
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
    // PKCS#1 v1.5: 0x00 0x02 PS 0x00 M
    if (bytes.length < 11 || bytes[0] != 0x00 || bytes[1] != 0x02) {
      throw LegadoJsException('RSA 解密填充无效');
    }
    var sep = -1;
    for (var i = 2; i < bytes.length; i++) {
      if (bytes[i] == 0) {
        sep = i;
        break;
      }
    }
    if (sep < 0) throw LegadoJsException('RSA 解密填充缺少分隔符');
    return utf8.decode(bytes.sublist(sep + 1), allowMalformed: true);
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