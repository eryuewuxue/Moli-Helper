// batch239：xor 只解前 N 字节 + base64 文本封面自动解码。
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/features/extensions/extension_image_decrypt.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';

void main() {
  final plain = Uint8List.fromList([
    0xFF,
    0xD8,
    0xFF,
    0xE0,
    ...List.generate(200, (i) => i % 251),
  ]);
  const key = '2019ysapp7527';
  Uint8List xorPrefix(int n) {
    final kb = utf8.encode(key);
    final out = Uint8List.fromList(plain);
    for (var i = 0; i < n && i < out.length; i++) {
      out[i] ^= kb[i % kb.length];
    }
    return out;
  }

  test('prefixBytes 解析与往返，length 别名', () {
    final d = ExtensionImageDecrypt.tryParse({
      'scheme': 'xor',
      'key': key,
      'prefixBytes': 100,
    })!;
    expect(d.prefixBytes, 100);
    expect(ExtensionImageDecrypt.tryParse(d.toJson())?.prefixBytes, 100);
    expect(
      ExtensionImageDecrypt.tryParse({
        'scheme': 'xor',
        'key': key,
        'length': '100',
      })?.prefixBytes,
      100,
    );
  });

  test('只解前100字节，其余明文不动', () async {
    const d = ExtensionImageDecrypt(scheme: 'xor', key: key, prefixBytes: 100);
    expect(await decryptExtensionImageBytes(xorPrefix(100), d), plain);
  });

  test('base64文本封面自动解码，无声明也认', () async {
    final text = Uint8List.fromList(utf8.encode(base64Encode(plain)));
    expect(await decryptExtensionImageBytes(text, null), plain);
    final withNewlines = Uint8List.fromList(
      utf8.encode(
        '${base64Encode(plain).substring(0, 40)}\n'
        '${base64Encode(plain).substring(40)}',
      ),
    );
    expect(await decryptExtensionImageBytes(withNewlines, null), plain);
  });

  test('base64文本里是前缀加密图，解码后再解密', () async {
    const d = ExtensionImageDecrypt(scheme: 'xor', key: key, prefixBytes: 100);
    final text = Uint8List.fromList(utf8.encode(base64Encode(xorPrefix(100))));
    expect(await decryptExtensionImageBytes(text, d), plain);
  });

  test('非base64文本不误伤', () async {
    final html = Uint8List.fromList(
      utf8.encode('<html><body>not found</body></html>'),
    );
    expect(await decryptExtensionImageBytes(html, null), html);
  });
}
