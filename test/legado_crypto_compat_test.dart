import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/features/sources/legado_crypto.dart';
import 'package:moli_reader/features/sources/legado_js.dart';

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

String _hex(String text) =>
    utf8.encode(text).map((b) => b.toRadixString(16).padLeft(2, '0')).join();

String _fromHex(String hex) {
  final bytes = <int>[
    for (var i = 0; i + 1 < hex.length; i += 2)
      int.parse(hex.substring(i, i + 2), radix: 16),
  ];
  return utf8.decode(bytes);
}

const _rsaPkcs8 =
    'MIICdQIBADANBgkqhkiG9w0BAQEFAASCAl8wggJbAgEAAoGBAMXGjyS3p+3AVnlBJe5VQ6tC9inh8tVBve4r+yBjC5HQD6th2n3tSyuNVYaNRAFSEq+OENwnwwhjbYUnjLWb+qZscB43K1+4/WlKdvfgwQVXm0ZQ2+jMBf+165UBEEuuWT2WqXeKkkUqPQta5lrt4eFfbo53JcOO4D5fDSGQS5bZAgMBAAECgYAor4I/AXEQXeLsKtTMxMmY77uIPi0gZdfWqUGOFhIJOw4eKZEzGp++I+MWPPVieCnT55vcTmm2zg13uP0fVykmukWqZszG/ZNpPKYleOqnZOqQj7O3au8Ywz18F/pqD++PsUzxRVeXxSOOwmjQ0D2Pe/9yutz62pyiFGAzDsaI6QJBAMn8DeBT3AtcWuONdiHL3yC4NkGJDdyBbMOaWyvrcvUUZr13uS9mZO6pLTN6v9tkmPUdvYxcPTJ9wdGR7NcNPDsCQQD6qluGI2VAlz4s5UoDnelFKrwDPeiruE3I6wsrasK6h37DsAE6OrQgx2dm4yH7ntJHUlJCZ5ay1EBNfEexgQv7AkA1r2vUwxVKY7q4nqHWa8SbgrrRAmePw0qwVreC3erJHyoLk+XBpnqPQKIF+8tAueU5yTTXOLD/WZOJazrDEf5/AkBpwG+Ggu5Xtrcbd8ynA/sDHElf0MGVmNbwOgFnWs42pa1cX6fU6ilOXvIH3TFcF6A9SMS9kThpz9QlHJaek4P7AkAavQillA/wnrha9GsK5UFmzmwNfkjLLW4psAUsXOsqFXWMoxTd0xWuSbuVOzERpbFMBl1VoZQmD9BLSVOTNe+v';

void main() {
  test('AES FIPS-197 known-answer vector', () {
    // Legado passes the key as a UTF-8 string; code points 0..15 give the
    // exact 16-byte FIPS-197 key 000102...0f.
    final key = String.fromCharCodes(List<int>.generate(16, (i) => i));
    expect(
      LegadoCrypto.symmetric(
        'AES/ECB/NoPadding',
        key,
        true,
        'hex',
        '00112233445566778899aabbccddeeff',
      ),
      '69c4e0d86a7b0430d8cdb78070b4c55a',
    );
  });

  test('DES/ECB/PKCS5Padding matches JCE/OpenSSL', () {
    const plain = 'Hello123';
    // OpenSSL vector with key "LAP^%O$8" (8 ASCII bytes).
    const key = r'LAP^%O$8';
    const expected = '4e904948b755a1b56f7912405ecc893c';
    final actual = LegadoCrypto.symmetric(
      'DES/ECB/PKCS5Padding',
      key,
      true,
      'hex',
      _hex(plain),
    );
    expect(actual, expected);
    expect(
      _fromHex(
        LegadoCrypto.symmetric(
          'DES/ECB/PKCS5Padding',
          key,
          false,
          'hex',
          expected,
        ),
      ),
      plain,
    );
  });

  test('AES/ECB/PKCS5Padding matches JCE/OpenSSL', () {
    const plain = 'Hello Moli';
    const key = '0123456789abcdef';
    const expected = '021e566190cbc3cb1a3bee5e9cd80ecd';
    final actual = LegadoCrypto.symmetric(
      'AES/ECB/PKCS5Padding',
      key,
      true,
      'hex',
      _hex(plain),
    );
    expect(actual, expected);
    expect(
      _fromHex(
        LegadoCrypto.symmetric(
          'AES/ECB/PKCS5Padding',
          key,
          false,
          'hex',
          expected,
        ),
      ),
      plain,
    );
    final b64 = LegadoCrypto.symmetric(
      'AES/ECB/PKCS5Padding',
      key,
      true,
      'base64',
      _hex(plain),
    );
    expect(
      b64,
      base64Encode(<int>[
        for (var i = 0; i + 1 < expected.length; i += 2)
          int.parse(expected.substring(i, i + 2), radix: 16),
      ]),
    );
    final b64Hex = base64Decode(b64)
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
    expect(
      _fromHex(
        LegadoCrypto.symmetric(
          'AES/ECB/PKCS5Padding',
          key,
          false,
          'hex',
          b64Hex,
        ),
      ),
      plain,
    );
  });

  test('HmacSHA256 matches OpenSSL', () {
    expect(
      LegadoCrypto.hmacHex('HmacSHA256', _hex('abc'), _hex('key')),
      '9c196e32dc0175f86f4b1cb89289d6619de6bee699e4c378e68309ed97a1a6ab',
    );
  });

  test('RSA SHA1WithRSA signs PKCS#8 private key deterministically', () {
    // Verified with the real 得间小说 source private key in the fixture.
    final signature = LegadoCrypto.rsaSha1SignBase64(
      _rsaPkcs8,
      'timestamp=123&usr=456',
    );
    expect(base64Decode(signature).length, 128);
    expect(
      LegadoCrypto.rsaSha1SignBase64(_rsaPkcs8, 'timestamp=123&usr=456'),
      'm56jF1bJ02jOmzNV5V3/FK9i+zIImACGfbXjpBQFuwaRkbgB/RsnZuHdQ5Nat1z2DCfBpPFs1Oj2wCUAasB/wCSu97LTiIF9Z1VvJ00VhkUO2FTDuUivTsS0Gd9D3t1+47JRrWFh9e8X3zI8KoJXJftMAPupnMzY+mSW6hMN/Ts=',
    );
    expect(
      LegadoCrypto.rsaSignBase64(
        _rsaPkcs8,
        'timestamp=123&usr=456',
        'SHA256WithRSA',
      ),
      'LAzsJAm3mJZUP0kpd40trR4c96Dwz2B3OLdeusiCPPyDX0+AgjBitiCl4v6zMYObEVOAdQE7gullNkEiH1Ps/yVpzVnMDeg1vT2ZSZTlneoNItxWnoE6Qew8iaWRJ/rw5TUN0axI1MglMqHg6j+jbSP3KsSUNTbXbmjsnv8tn6A=',
    );
    // Other JCA algorithm names must reach the signer, not collapse to
    // the SHA1 default. Vectors from `openssl dgst -<alg> -sign`.
    expect(
      LegadoCrypto.rsaSignBase64(
        _rsaPkcs8,
        'timestamp=123&usr=456',
        'SHA512WithRSA',
      ),
      'iujKSfyphMw6AHeyeWGYWPsWWT041ePHasyulUXfeCDXk5J/8weB+NeFLUfWtC5MPumX4KNvgGim3S5qUlIIAXeiJPzZ4v5XOtYYlYADg8upnptVU+UmcG3G9MCx4pB87eLDQP5NmhzIryLhMk/R0/xXc2VVERYbpb/O/88lejg=',
    );
    expect(
      LegadoCrypto.rsaSignBase64(
        _rsaPkcs8,
        'timestamp=123&usr=456',
        'MD5WithRSA',
      ),
      'qiim6SfynsJRazsFpTQjwb1rhCI9uBbvnSbAuA828O59j0mwtEFwVsEisi8Udy0T0JXD1Md98wv1s827jADgOz2uKbB2vb3dS9MW7KXnL17OSvv1h9doEzulU7uCktk2xsHLJ2P7XdCWoiMf7Ts9GVuXzQLULD0/4Mv4qiw9POA=',
    );
  });

  // OpenSSL vectors: key "0123456789abcdef", IV "fedcba9876543210".
  group('symmetric IV / stream modes (OpenSSL vectors)', () {
    const key = '0123456789abcdef';
    final ivHex = _hex('fedcba9876543210');
    const plain = 'Hello Moli Reader!!'; // 19 bytes: partial 2nd block

    test('AES/CBC/PKCS5Padding honours the IV', () {
      const expected =
          'e9829aa6eb799b60816903bc497d6e3629810c6ab7ec9071221c62f85c6fe789';
      expect(
        LegadoCrypto.symmetric(
          'AES/CBC/PKCS5Padding',
          key,
          true,
          'hex',
          _hex(plain),
          ivHex: ivHex,
        ),
        expected,
      );
      expect(
        _fromHex(
          LegadoCrypto.symmetric(
            'AES/CBC/PKCS5Padding',
            key,
            false,
            'hex',
            expected,
            ivHex: ivHex,
          ),
        ),
        plain,
      );
      // Regression guard: without the IV (zero default) this ciphertext
      // must not come back as the plaintext.
      expect(
        LegadoCrypto.symmetric(
          'AES/CBC/PKCS5Padding',
          key,
          true,
          'hex',
          _hex(plain),
        ),
        isNot(expected),
      );
    });

    test('AES/CBC/NoPadding honours the IV, rejects partial blocks', () {
      const block = '0123456789abcdef';
      const expected = '6575cf6b37479d9215337ff9767fe786';
      expect(
        LegadoCrypto.symmetric(
          'AES/CBC/NoPadding',
          key,
          true,
          'hex',
          _hex(block),
          ivHex: ivHex,
        ),
        expected,
      );
      expect(
        _fromHex(
          LegadoCrypto.symmetric(
            'AES/CBC/NoPadding',
            key,
            false,
            'hex',
            expected,
            ivHex: ivHex,
          ),
        ),
        block,
      );
      expect(
        () => LegadoCrypto.symmetric(
          'AES/CBC/NoPadding',
          key,
          true,
          'hex',
          _hex(plain),
          ivHex: ivHex,
        ),
        throwsArgumentError,
      );
    });

    test('AES CFB/OFB/CTR NoPadding with IV, partial final block', () {
      const vectors = <String, String>{
        'AES/CFB/NoPadding': '432eba1d99503266d451e384af7d0e58db706b',
        'AES/CFB8/NoPadding': '4389a4fe7784f8e63aed7841533985890d36cd',
        'AES/OFB/NoPadding': '432eba1d99503266d451e384af7d0e583aa501',
        'AES/CTR/NoPadding': '432eba1d99503266d451e384af7d0e583044cd',
      };
      for (final entry in vectors.entries) {
        expect(
          LegadoCrypto.symmetric(
            entry.key,
            key,
            true,
            'hex',
            _hex(plain),
            ivHex: ivHex,
          ),
          entry.value,
          reason: entry.key,
        );
        expect(
          _fromHex(
            LegadoCrypto.symmetric(
              entry.key,
              key,
              false,
              'hex',
              entry.value,
              ivHex: ivHex,
            ),
          ),
          plain,
          reason: entry.key,
        );
      }
    });

    test('DES CBC/CFB/OFB honour the IV', () {
      const desKey = r'LAP^%O$8';
      final desIvHex = _hex('12345678');
      const desPlain = 'Hello123World456';
      const vectors = <String, String>{
        'DES/CBC/PKCS5Padding':
            '19e6c8b77c7d14ce8d4d5fb3f9f4d0a091b5753fbb940768',
        'DES/CFB/NoPadding': 'd34dc3d74287fa49823ee8a9dac0da7f',
        'DES/CFB8/NoPadding': 'd3070aaf94e641fb9e71bcf724061457',
        'DES/OFB/NoPadding': 'd34dc3d74287fa494aa27e7bb30f015b',
      };
      for (final entry in vectors.entries) {
        expect(
          LegadoCrypto.symmetric(
            entry.key,
            desKey,
            true,
            'hex',
            _hex(desPlain),
            ivHex: desIvHex,
          ),
          entry.value,
          reason: entry.key,
        );
        expect(
          _fromHex(
            LegadoCrypto.symmetric(
              entry.key,
              desKey,
              false,
              'hex',
              entry.value,
              ivHex: desIvHex,
            ),
          ),
          desPlain,
          reason: entry.key,
        );
      }
    });

    test('wrong-length IV and unknown mode/padding throw', () {
      expect(
        () => LegadoCrypto.symmetric(
          'AES/CBC/PKCS5Padding',
          key,
          true,
          'hex',
          _hex(plain),
          ivHex: _hex('short'),
        ),
        throwsArgumentError,
      );
      expect(
        () => LegadoCrypto.symmetric(
          'AES/GCM/NoPadding',
          key,
          true,
          'hex',
          _hex(plain),
          ivHex: ivHex,
        ),
        throwsArgumentError,
      );
      expect(
        () => LegadoCrypto.symmetric(
          'AES/CBC/ISO10126Padding',
          key,
          true,
          'hex',
          _hex(plain),
          ivHex: ivHex,
        ),
        throwsArgumentError,
      );
    });
  });

  test('JS createSymmetricCrypto setIv and signRSA algorithm reach host', () {
    final js = LegadoJs(
      jsLib: '',
      sourceKey: 'crypto-compat',
      readVariable: () => '',
      writeVariable: (_) {},
    );
    try {
      // setIv(string), constructor third-arg IV, and chained setIv(byte[])
      // must all produce the OpenSSL AES/CBC vector above.
      expect(
        js.eval(
          "(function(){"
          "var c=java.createSymmetricCrypto('AES/CBC/PKCS5Padding',"
          "'0123456789abcdef');"
          "c.setIv('fedcba9876543210');"
          "var enc=c.encryptHex('Hello Moli Reader!!');"
          "var dec=java.createSymmetricCrypto('AES/CBC/PKCS5Padding',"
          "'0123456789abcdef','fedcba9876543210').decryptHex(enc);"
          "var chained=java.createSymmetricCrypto('AES/CBC/PKCS5Padding',"
          "'0123456789abcdef')"
          ".setIv(java.strToBytes('fedcba9876543210'))"
          ".encryptHex('Hello Moli Reader!!');"
          "return enc+'|'+dec+'|'+chained;"
          '})()',
        ),
        'e9829aa6eb799b60816903bc497d6e3629810c6ab7ec9071221c62f85c6fe789'
        '|Hello Moli Reader!!'
        '|e9829aa6eb799b60816903bc497d6e3629810c6ab7ec9071221c62f85c6fe789',
      );
      // Default algorithm is SHA1WithRSA; an explicit one must differ
      // and match the host/OpenSSL vector.
      expect(
        js.eval(
          "java.signRSA(pkcs8, 'timestamp=123&usr=456')",
          bindings: {'pkcs8': _rsaPkcs8},
        ),
        'm56jF1bJ02jOmzNV5V3/FK9i+zIImACGfbXjpBQFuwaRkbgB/RsnZuHdQ5Nat1z2DCfBpPFs1Oj2wCUAasB/wCSu97LTiIF9Z1VvJ00VhkUO2FTDuUivTsS0Gd9D3t1+47JRrWFh9e8X3zI8KoJXJftMAPupnMzY+mSW6hMN/Ts=',
      );
      expect(
        js.eval(
          "java.signRSA(pkcs8, 'timestamp=123&usr=456', 'SHA256WithRSA')",
          bindings: {'pkcs8': _rsaPkcs8},
        ),
        'LAzsJAm3mJZUP0kpd40trR4c96Dwz2B3OLdeusiCPPyDX0+AgjBitiCl4v6zMYObEVOAdQE7gullNkEiH1Ps/yVpzVnMDeg1vT2ZSZTlneoNItxWnoE6Qew8iaWRJ/rw5TUN0axI1MglMqHg6j+jbSP3KsSUNTbXbmjsnv8tn6A=',
      );
    } finally {
      js.dispose();
    }
  }, skip: _quickJsSkip());
}
