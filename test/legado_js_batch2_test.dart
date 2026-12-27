import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/features/sources/book_source.dart';
import 'package:moli_reader/features/sources/legado_engine.dart';
import 'package:moli_reader/features/sources/legado_js.dart';
import 'package:moli_reader/features/sources/legado_js_host.dart';
import 'package:moli_reader/features/sources/source_http.dart';

/// Null when QuickJS can actually evaluate here; otherwise the skip
/// reason (the cloud VM has no QuickJS native bridge).
String? _quickJsSkip() {
  final js = LegadoJs(
    jsLib: '',
    sourceKey: 'probe',
    readVariable: () => '',
    writeVariable: (_) {},
  );
  try {
    return js.eval('1+1') == 2 ? null : 'QuickJS eval probe failed';
  } catch (e) {
    return 'QuickJS native bridge unavailable here: $e';
  } finally {
    js.dispose();
  }
}

// Throwaway 1024-bit test keypair (OpenSSL-generated for this test).
const _rsaPrivatePkcs8 =
    'MIICeAIBADANBgkqhkiG9w0BAQEFAASCAmIwggJeAgEAAoGBANV5b97rNsISlxLIWB+NnTh8Fetz7aIeVlpt4ZrjZFmj3UZVJJwtr4vFIcfheyCz/HI7Kr02AvxOL3WrEcvQ1WTb/FA8N416oHHBeSavHtwET9JNYHYNyV7XSX1wf9Blf8tXpNJ4G0PM6NWLvYVr5OZj2nZrA0jiU2nyE7V8gDhnAgMBAAECgYEAmYEHVs7gw1FG3TS/WYElqvZfdL4aBNe31LLq5cvZ3zOb6/VRrBSWBPWuQuL6/RsvzpyJMSHjp7Y5Hm3zEBKNPvb4MWCt0mcrCHCcwfJqSZqP+8ioLoW2DckuaFGYCfRt/lD3Ld/lS71KWvasQrYIFz5oCjdNalHFkWPBm6Egg+ECQQD04UcEzht1tqs9YyLmZFAs78Lg2oaTCqeoFzhOxnM0HTbuoSU5AEi4MrEfhd1l/29sPk0jYfCg+yW1/LiXqRAZAkEA3ysR8l9V5YHLJWrMWNsTDl+fsKTLilJP+dFtO4lCLmXKo/qLxy1BwFDMA0VIpF9QXOzew4qxwB+GntTsmqKcfwJBAI9LnFFVgoAZio77ihqjrL7+9ly5w3IcFAuquspuGk/uoIx3Q97dKbCQCVHW9b2QAdWnh2AjGbo5/NFHt4UX61ECQFU8dwtSfFU/QJ7W7puVeO7JeQ2Xs6HuFFu/MHBH2X4tJLuCqzZ0w6M3eORa5wbY3LHRSrf21jMiF2G8w23AY/MCQQDqDcw3KDbojG5FQ0C1qDCqsiYvswcEDIVq0eYFdwoUeLIY+30qEII2R0IFrcNXSrYjq9lWtjkgbTIngysvro5Z';
const _rsaPublicSpki =
    'MIGfMA0GCSqGSIb3DQEBAQUAA4GNADCBiQKBgQDVeW/e6zbCEpcSyFgfjZ04fBXrc+2iHlZabeGa42RZo91GVSScLa+LxSHH4Xsgs/xyOyq9NgL8Ti91qxHL0NVk2/xQPDeNeqBxwXkmrx7cBE/STWB2Dcle10l9cH/QZX/LV6TSeBtDzOjVi72Fa+TmY9p2awNI4lNp8hO1fIA4ZwIDAQAB';
const _rsaPublicPkcs1 =
    'MIGJAoGBANV5b97rNsISlxLIWB+NnTh8Fetz7aIeVlpt4ZrjZFmj3UZVJJwtr4vFIcfheyCz/HI7Kr02AvxOL3WrEcvQ1WTb/FA8N416oHHBeSavHtwET9JNYHYNyV7XSX1wf9Blf8tXpNJ4G0PM6NWLvYVr5OZj2nZrA0jiU2nyE7V8gDhnAgMBAAE=';

/// `hello legado` encrypted by OpenSSL (PKCS#1 v1.5, public key).
const _rsaOpenSslCipher =
    'za6dlud38Or0mS8tfREVLp7CCc0WtWUu11LOgJnT4ptcfESXZLXiaRR7f6K1v8Ik2IwegbSRHZrJk85h1QjqrZHjnWNxTzIoh2w59MBM3Fz4NNccMnNhutHAJy6jB7TPlbl32OYlia0kdWdtIACx4Z3jUde2AQ8tuHuX5GbhX40=';

void main() {
  group('JS budget', () {
    test('respondTime widens the operation budget within hard caps', () {
      expect(LegadoJsBudget.operationMs(0), 300000);
      expect(LegadoJsBudget.operationMs(5000), 60000);
      expect(LegadoJsBudget.operationMs(90000), 90000);
      expect(LegadoJsBudget.operationMs(999999), 600000);
      expect(LegadoJsBudget.singleEvalMs(999999), 300000);
      expect(LegadoJsBudget.singleEvalMs(1000), 1000);
    });

    test('jsLib loading has its own size-scaled budget', () {
      expect(LegadoJsBudget.jsLibMs(0), 30000);
      // 番茄-scale 46 KB jsLib.
      expect(LegadoJsBudget.jsLibMs(46 * 1024), greaterThan(30000));
      expect(LegadoJsBudget.jsLibMs(10 * 1024 * 1024), 120000);
    });

    test('LegadoJs exposes respondTime-derived budgets', () {
      final js = LegadoJs(
        jsLib: 'x' * (46 * 1024),
        sourceKey: 's',
        readVariable: () => '',
        writeVariable: (_) {},
        respondTimeMs: 90000,
      );
      expect(js.operationTimeoutMs, 90000);
      expect(js.jsLibTimeoutMs, greaterThan(30000));
      expect(js.jsLibLoaded, isFalse);
    });
  });

  group('cache saveTime / file cache', () {
    late Directory tempDir;
    late int nowMs;
    late Map<String, String> disk;
    late LegadoJsCache cache;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('moli_cache_test');
      nowMs = 1000000;
      disk = <String, String>{};
      cache = LegadoJsCache(
        sourceKey: 'https://example.com/source',
        readValue: (key) => disk[key] ?? '',
        writeValue: (key, value) => disk[key] = value,
        cacheDirectoryProvider: () => tempDir.path,
        nowMs: () => nowMs,
      );
    });

    tearDown(() {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    test('memory and disk entries expire after saveTime seconds', () {
      cache.putMemory('k', 'v', 10);
      cache.put('k', 'v', 10);
      expect(cache.getMemory('k'), 'v');
      expect(cache.get('k'), 'v');
      nowMs += 10001;
      expect(cache.getMemory('k'), '');
      expect(cache.get('k'), '');
      // Expired disk entry is deleted, not just hidden.
      expect(
        File(cache.filePathFor('k', namespace: 'disk')!).existsSync(),
        isFalse,
      );
    });

    test('saveTime 0 keeps entries forever', () {
      cache.put('k', 'v');
      cache.putFile('f', 'v');
      nowMs += 365 * 24 * 3600 * 1000;
      expect(cache.get('k'), 'v');
      expect(cache.getFile('f'), 'v');
    });

    test('file entries expire and are deleted', () {
      cache.putFile('f', 'v', 5);
      final path = cache.filePathFor('f')!;
      expect(File(path).existsSync(), isTrue);
      nowMs += 5001;
      expect(cache.getFile('f'), '');
      expect(File(path).existsSync(), isFalse);
    });

    test('file keys cannot traverse out of the source directory', () {
      for (final key in ['../evil', '../../etc/passwd', '/abs/path', '..']) {
        final path = cache.filePathFor(key)!;
        expect(path.startsWith('${tempDir.path}/'), isTrue, reason: key);
        expect(path.contains('..'), isFalse, reason: key);
        cache.putFile(key, 'x');
        expect(cache.getFile(key), 'x');
      }
      // Nothing was written outside the hashed source directory.
      final written = tempDir
          .listSync(recursive: true)
          .whereType<File>()
          .toList();
      expect(written.length, 4);
      for (final file in written) {
        expect(file.path.startsWith('${tempDir.path}/'), isTrue);
      }
    });

    test('file cache is isolated per source', () {
      final other = LegadoJsCache(
        sourceKey: 'https://other.example/source',
        cacheDirectoryProvider: () => tempDir.path,
        nowMs: () => nowMs,
      );
      cache.putFile('shared-key', 'mine');
      expect(other.getFile('shared-key'), '');
      other.putFile('shared-key', 'theirs');
      expect(cache.getFile('shared-key'), 'mine');
      expect(other.getFile('shared-key'), 'theirs');
    });

    test('file cache falls back to disk envelope without a directory', () {
      final noDir = LegadoJsCache(
        sourceKey: 's',
        readValue: (key) => disk[key] ?? '',
        writeValue: (key, value) => disk[key] = value,
        nowMs: () => nowMs,
      );
      noDir.putFile('f', 'v', 5);
      expect(noDir.getFile('f'), 'v');
      nowMs += 5001;
      expect(noDir.getFile('f'), '');
    });

    test('journal rollback restores memory, disk and file writes', () {
      cache.putMemory('k', 'old');
      cache.put('k', 'old');
      cache.putFile('f', 'old');
      cache.beginJournal();
      cache.putMemory('k', 'new');
      cache.put('k', 'new');
      cache.putFile('f', 'new');
      cache.put('fresh', 'new');
      cache.rollbackJournal();
      expect(cache.getMemory('k'), 'old');
      expect(cache.get('k'), 'old');
      expect(cache.getFile('f'), 'old');
      expect(cache.get('fresh'), '');
    });
  });

  group('digest / timeFormat / htmlFormat', () {
    test('digestHex and digestBase64Str known answers', () {
      final abc = utf8.encode('abc');
      expect(
        LegadoDigest.digestHex('SHA-256', abc),
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
      );
      expect(
        LegadoDigest.digestHex('MD5', abc),
        '900150983cd24fb0d6963f7d28e17f72',
      );
      expect(
        LegadoDigest.digestBase64('SHA256', abc),
        'ungWv48Bz+pBQUDeXa4iI7ADYaOWF3qctBD/YfIAFa0=',
      );
      expect(() => LegadoDigest.digestHex('SHA3', abc), throwsArgumentError);
    });

    test('HMacBase64 known answer', () {
      expect(
        LegadoDigest.hmacBase64(
          'HmacSHA256',
          utf8.encode('hello legado'),
          utf8.encode('key'),
        ),
        'Jxeb02MouMHeYqmS0gJ6+0RV/Eww9E0821eUQC512YA=',
      );
    });

    test('timeFormat defaults to yyyy-MM-dd HH:mm local time', () {
      final moment = DateTime(2026, 1, 2, 3, 4, 5);
      expect(
        legadoTimeFormat(moment.millisecondsSinceEpoch),
        '2026-01-02 03:04',
      );
      expect(
        legadoTimeFormat(moment.millisecondsSinceEpoch, 'yyyy/MM/dd HH:mm:ss'),
        '2026/01/02 03:04:05',
      );
    });

    test('htmlFormat strips markup and keeps paragraph breaks', () {
      expect(
        legadoHtmlFormat(
          '<p>第一段 &amp; 内容</p><p>第二段<br>换行&nbsp;尾</p>'
          '<script>var x = 1;</script>',
        ),
        '第一段 & 内容\n第二段\n换行 尾',
      );
    });
  });

  group('createAsymmetricCrypto RSA', () {
    List<int> crypt(
      bool encrypt,
      String keyType,
      List<int> input, {
      String privateKey = _rsaPrivatePkcs8,
      String publicKey = _rsaPublicSpki,
    }) => LegadoRsa.crypt(
      encrypt: encrypt,
      keyType: keyType,
      privateKeyBase64: privateKey,
      publicKeyBase64: publicKey,
      input: input,
    );

    test('decrypts an OpenSSL PKCS#1 v1.5 ciphertext', () {
      final plain = crypt(false, 'PrivateKey', base64Decode(_rsaOpenSslCipher));
      expect(utf8.decode(plain), 'hello legado');
    });

    test('public encrypt / private decrypt round-trips, chunked', () {
      final message = List<int>.filled(300, 0x61); // > k-11: chunked
      final cipher = crypt(true, 'PublicKey', message);
      expect(cipher.length, 3 * 128);
      expect(crypt(false, 'PrivateKey', cipher), message);
    });

    test('private encrypt / public decrypt (reverse convention)', () {
      final cipher = crypt(true, 'PrivateKey', utf8.encode('signed-ish'));
      final plain = crypt(false, 'PublicKey', cipher);
      expect(utf8.decode(plain), 'signed-ish');
    });

    test('accepts PKCS#1 public keys and PEM wrappers', () {
      final cipher = crypt(
        true,
        'PublicKey',
        utf8.encode('pkcs1'),
        publicKey:
            '-----BEGIN RSA PUBLIC KEY-----\n$_rsaPublicPkcs1\n'
            '-----END RSA PUBLIC KEY-----',
      );
      expect(utf8.decode(crypt(false, 'PrivateKey', cipher)), 'pkcs1');
    });

    test('rejects truncated ciphertext and missing keys', () {
      expect(() => crypt(false, 'PrivateKey', [1, 2, 3]), throwsArgumentError);
      expect(
        () => crypt(true, 'PublicKey', [1], publicKey: ''),
        throwsArgumentError,
      );
    });
  });

  test('JS bindings: getString family, cache, easy items, RSA', () {
    final source = BookSource({
      'bookSourceName': 'batch2',
      'bookSourceUrl': 'https://example.com',
      'respondTime': 90000,
    });
    final disk = <String, String>{};
    final engine = LegadoEngine(
      source,
      readSourceValue: (key) => disk[key] ?? '',
      writeSourceValue: (key, value) => disk[key] = value,
    );
    final js = engine.js;
    expect(js.operationTimeoutMs, 90000);
    const html =
        '<div class="book"><a href="/b/1">斗破苍穹</a><span>天蚕土豆</span></div>'
        '<div class="book"><a href="/b/2">武动乾坤</a><span>天蚕土豆</span></div>';
    try {
      // Selector rule against the result binding (not just JSONPath).
      expect(
        js.eval(
          "java.getString('class.book.0@tag.a@text')",
          bindings: {'result': html},
        ),
        '斗破苍穹',
      );
      // JSONPath against an explicit JSON content argument.
      expect(
        js.eval(
          "java.getString('\$.data.name', JSON.stringify({data:{name:'x'}}))",
        ),
        'x',
      );
      // getStringList + getElements + element facade round-trip.
      expect(
        js.eval(
          "java.getStringList('class.book@tag.a@text')",
          bindings: {'result': html},
        ),
        ['斗破苍穹', '武动乾坤'],
      );
      expect(
        js.eval(
          "(function(){var els = java.getElements('class.book');"
          "return els.length + '|' + java.getString('tag.span@text', els[1])"
          " + '|' + (els[0].text().indexOf('斗破') >= 0);})()",
          bindings: {'result': html},
        ),
        '2|天蚕土豆|true',
      );
      // setContent changes the default content for later calls.
      expect(
        js.eval(
          "(function(){java.setContent('<p class=\"t\">标题</p>');"
          "return java.getString('class.t@text');})()",
          bindings: {'result': html},
        ),
        '标题',
      );
      // isUrl resolves against the source base.
      expect(
        js.eval(
          "java.getString('class.book.0@tag.a@href', result, true)",
          bindings: {'result': html},
        ),
        'https://example.com/b/1',
      );
      // cache with saveTime + file fallback (no directory wired).
      expect(
        js.eval(
          "(function(){cache.put('k','v',3600);cache.putMemory('m','mv');"
          "cache.putFile('f','fv',3600);"
          "return cache.get('k') + cache.getFromMemory('m') + cache.getFile('f');})()",
        ),
        'vmvfv',
      );
      // Easy items.
      expect(js.eval("java.t2s('繁體中文')"), '繁体中文');
      expect(js.eval("java.s2t('繁体中文')"), '繁體中文');
      expect(js.eval("java.htmlFormat('<p>a</p><p>b<br>c</p>')"), 'a\nb\nc');
      expect(
        js.eval("java.digestHex('abc','SHA-256')"),
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
      );
      expect(
        js.eval("java.HMacBase64('hello legado','HmacSHA256','key')"),
        'Jxeb02MouMHeYqmS0gJ6+0RV/Eww9E0821eUQC512YA=',
      );
      expect(
        js.eval("java.timeFormat(new Date(2026,0,2,3,4).getTime())"),
        '2026-01-02 03:04',
      );
      // replaceCookie replaces the jar entry for the URL.
      SourceHttp.cookieJar.clear();
      js.eval(
        "cookie.setCookie('https://example.com/','a=1');"
        "java.replaceCookie('https://example.com/','b=2');",
      );
      expect(
        SourceHttp.cookieJar.headerFor(Uri.parse('https://example.com/')),
        'b=2',
      );
      // createAsymmetricCrypto round-trip through JS.
      expect(
        js.eval(
          "(function(){var rsa = java.createAsymmetricCrypto('RSA',"
          "'$_rsaPrivatePkcs8','$_rsaPublicSpki');"
          "var c = rsa.encryptBase64('hello legado', KeyType.PublicKey);"
          "return rsa.decryptStr(c, 'PrivateKey');})()",
        ),
        'hello legado',
      );
      expect(
        js.eval(
          "(function(){var rsa = java.createAsymmetricCrypto('RSA',"
          "'$_rsaPrivatePkcs8', null);"
          "return rsa.decryptStr('$_rsaOpenSslCipher');})()",
        ),
        'hello legado',
      );
    } finally {
      engine.dispose();
      SourceHttp.cookieJar.clear();
    }
  }, skip: _quickJsSkip());
}
