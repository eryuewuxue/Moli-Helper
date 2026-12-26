import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/features/sources/legado_crypto.dart';

String _hex(String text) =>
    utf8.encode(text).map((b) => b.toRadixString(16).padLeft(2, '0')).join();

String _fromHex(String hex) {
  final bytes = <int>[
    for (var i = 0; i + 1 < hex.length; i += 2)
      int.parse(hex.substring(i, i + 2), radix: 16),
  ];
  return utf8.decode(bytes);
}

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
    const pkcs8 =
        'MIICdQIBADANBgkqhkiG9w0BAQEFAASCAl8wggJbAgEAAoGBAMXGjyS3p+3AVnlBJe5VQ6tC9inh8tVBve4r+yBjC5HQD6th2n3tSyuNVYaNRAFSEq+OENwnwwhjbYUnjLWb+qZscB43K1+4/WlKdvfgwQVXm0ZQ2+jMBf+165UBEEuuWT2WqXeKkkUqPQta5lrt4eFfbo53JcOO4D5fDSGQS5bZAgMBAAECgYAor4I/AXEQXeLsKtTMxMmY77uIPi0gZdfWqUGOFhIJOw4eKZEzGp++I+MWPPVieCnT55vcTmm2zg13uP0fVykmukWqZszG/ZNpPKYleOqnZOqQj7O3au8Ywz18F/pqD++PsUzxRVeXxSOOwmjQ0D2Pe/9yutz62pyiFGAzDsaI6QJBAMn8DeBT3AtcWuONdiHL3yC4NkGJDdyBbMOaWyvrcvUUZr13uS9mZO6pLTN6v9tkmPUdvYxcPTJ9wdGR7NcNPDsCQQD6qluGI2VAlz4s5UoDnelFKrwDPeiruE3I6wsrasK6h37DsAE6OrQgx2dm4yH7ntJHUlJCZ5ay1EBNfEexgQv7AkA1r2vUwxVKY7q4nqHWa8SbgrrRAmePw0qwVreC3erJHyoLk+XBpnqPQKIF+8tAueU5yTTXOLD/WZOJazrDEf5/AkBpwG+Ggu5Xtrcbd8ynA/sDHElf0MGVmNbwOgFnWs42pa1cX6fU6ilOXvIH3TFcF6A9SMS9kThpz9QlHJaek4P7AkAavQillA/wnrha9GsK5UFmzmwNfkjLLW4psAUsXOsqFXWMoxTd0xWuSbuVOzERpbFMBl1VoZQmD9BLSVOTNe+v';
    final signature = LegadoCrypto.rsaSha1SignBase64(
      pkcs8,
      'timestamp=123&usr=456',
    );
    expect(base64Decode(signature).length, 128);
    expect(
      LegadoCrypto.rsaSha1SignBase64(pkcs8, 'timestamp=123&usr=456'),
      'm56jF1bJ02jOmzNV5V3/FK9i+zIImACGfbXjpBQFuwaRkbgB/RsnZuHdQ5Nat1z2DCfBpPFs1Oj2wCUAasB/wCSu97LTiIF9Z1VvJ00VhkUO2FTDuUivTsS0Gd9D3t1+47JRrWFh9e8X3zI8KoJXJftMAPupnMzY+mSW6hMN/Ts=',
    );
    expect(
      LegadoCrypto.rsaSignBase64(
        pkcs8,
        'timestamp=123&usr=456',
        'SHA256WithRSA',
      ),
      'LAzsJAm3mJZUP0kpd40trR4c96Dwz2B3OLdeusiCPPyDX0+AgjBitiCl4v6zMYObEVOAdQE7gullNkEiH1Ps/yVpzVnMDeg1vT2ZSZTlneoNItxWnoE6Qew8iaWRJ/rw5TUN0axI1MglMqHg6j+jbSP3KsSUNTbXbmjsnv8tn6A=',
    );
  });
}
