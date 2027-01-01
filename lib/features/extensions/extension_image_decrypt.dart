import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'extension_crypto.dart';
import 'extension_models.dart';

/// 图片逐张解密（batch196）：扩展只声明 scheme/key/iv，
/// 软件在图片真正显示时取图后解密。解密放后台 isolate，
/// 大图不堵 UI 线程；已是明文图片的字节原样返回（扩展
/// 声明了但源站回明文时不误伤）。
Future<Uint8List> decryptExtensionImageBytes(
  Uint8List bytes,
  ExtensionImageDecrypt? decrypt,
) async {
  if (bytes.isEmpty || _looksLikeImage(bytes)) return bytes;
  // base64 文本封面/图片（响应是纯 base64 文本、非图片字节）：
  // 自动识别解码；解出仍是加密字节时再按声明解密。
  final b64 = tryDecodeBase64ImageText(bytes);
  if (b64 != null) {
    if (_looksLikeImage(b64) || decrypt == null) return b64;
    bytes = b64;
  } else if (decrypt == null) {
    return bytes;
  }
  return compute(_decryptInIsolate, (bytes, decrypt.toJson()));
}

/// 响应字节是纯 base64 文本时解码（可带 data:image 前缀/
/// 空白换行）；不是严格 base64 或解出太短返回 null，不误伤
/// HTML/JSON 错误页。
Uint8List? tryDecodeBase64ImageText(Uint8List bytes) {
  if (bytes.length < 16) return null;
  String text;
  try {
    text = ascii.decode(bytes).trim();
  } catch (_) {
    return null;
  }
  if (text.startsWith('data:')) {
    final comma = text.indexOf(',');
    if (comma < 0) return null;
    text = text.substring(comma + 1).trim();
  }
  final compact = text.replaceAll(RegExp(r'\s'), '');
  if (compact.length < 16 || compact.length % 4 != 0) return null;
  if (!RegExp(r'^[A-Za-z0-9+/]+={0,2}$').hasMatch(compact)) return null;
  try {
    final out = base64Decode(compact);
    return out.length < 12 ? null : out;
  } catch (_) {
    return null;
  }
}

Uint8List _decryptInIsolate((Uint8List, Map<String, dynamic>) args) {
  final (bytes, json) = args;
  final decl = ExtensionImageDecrypt.tryParse(json);
  if (decl == null) throw const FormatException('图片解密声明不合法');
  final key = _decodeKeyMaterial(decl.key, decl.keyEncoding);
  if (decl.scheme == 'xor') {
    if (key.isEmpty) throw const FormatException('图片 xor key 为空');
    final out = Uint8List.fromList(bytes);
    final limit = decl.prefixBytes == null
        ? bytes.length
        : (decl.prefixBytes! < bytes.length ? decl.prefixBytes! : bytes.length);
    for (var i = 0; i < limit; i++) {
      out[i] = bytes[i] ^ key[i % key.length];
    }
    return out;
  }
  final mode = decl.scheme.substring(4).toUpperCase(); // aes-cbc -> CBC
  final iv = decl.iv == null
      ? null
      : _decodeKeyMaterial(decl.iv!, decl.ivEncoding);
  return MoliCrypto.aesBytes(bytes, key, false, mode: mode, iv: iv);
}

/// key/iv 字节解码：显式 encoding 优先；未声明时长度恰为
/// 16/24/32 按 utf8 原样（one 等源站即 16 字符明文 key），
/// 否则依次试 hex、base64，兜底 utf8。
Uint8List _decodeKeyMaterial(String text, String? encoding) {
  final value = text.trim();
  switch (encoding) {
    case 'hex':
      return _hexBytes(value);
    case 'base64':
      return base64Decode(value);
    case 'utf8':
    case 'utf-8':
    case 'text':
      return Uint8List.fromList(utf8.encode(value));
  }
  final utf8Bytes = utf8.encode(value);
  if (utf8Bytes.length == 16 ||
      utf8Bytes.length == 24 ||
      utf8Bytes.length == 32) {
    return Uint8List.fromList(utf8Bytes);
  }
  if (RegExp(r'^[0-9a-fA-F]+$').hasMatch(value) && value.length.isEven) {
    try {
      return _hexBytes(value);
    } catch (_) {}
  }
  try {
    return base64Decode(value);
  } catch (_) {
    return Uint8List.fromList(utf8Bytes);
  }
}

Uint8List _hexBytes(String hex) {
  final clean = hex.replaceAll(RegExp(r'\s'), '');
  if (clean.length.isOdd) throw const FormatException('hex 长度为奇数');
  final out = Uint8List(clean.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    out[i] = int.parse(clean.substring(i * 2, i * 2 + 2), radix: 16);
  }
  return out;
}

bool _looksLikeImage(Uint8List b) {
  if (b.length < 12) return false;
  bool starts(List<int> m) {
    for (var i = 0; i < m.length; i++) {
      if (b[i] != m[i]) return false;
    }
    return true;
  }

  return starts(const [0xFF, 0xD8, 0xFF]) ||
      starts(const [0x89, 0x50, 0x4E, 0x47]) ||
      starts('GIF8'.codeUnits) ||
      (starts('RIFF'.codeUnits) &&
          String.fromCharCodes(b.sublist(8, 12)) == 'WEBP') ||
      starts('BM'.codeUnits);
}
