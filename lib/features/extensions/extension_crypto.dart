import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// Crypto primitives for extensions (moli.crypto).
/// Pure Dart so no extra native/plugin dependency is needed.
class MoliCrypto {
  MoliCrypto._();

  static final Uint8List _aesSBox = Uint8List.fromList([
    0x63,
    0x7c,
    0x77,
    0x7b,
    0xf2,
    0x6b,
    0x6f,
    0xc5,
    0x30,
    0x01,
    0x67,
    0x2b,
    0xfe,
    0xd7,
    0xab,
    0x76,
    0xca,
    0x82,
    0xc9,
    0x7d,
    0xfa,
    0x59,
    0x47,
    0xf0,
    0xad,
    0xd4,
    0xa2,
    0xaf,
    0x9c,
    0xa4,
    0x72,
    0xc0,
    0xb7,
    0xfd,
    0x93,
    0x26,
    0x36,
    0x3f,
    0xf7,
    0xcc,
    0x34,
    0xa5,
    0xe5,
    0xf1,
    0x71,
    0xd8,
    0x31,
    0x15,
    0x04,
    0xc7,
    0x23,
    0xc3,
    0x18,
    0x96,
    0x05,
    0x9a,
    0x07,
    0x12,
    0x80,
    0xe2,
    0xeb,
    0x27,
    0xb2,
    0x75,
    0x09,
    0x83,
    0x2c,
    0x1a,
    0x1b,
    0x6e,
    0x5a,
    0xa0,
    0x52,
    0x3b,
    0xd6,
    0xb3,
    0x29,
    0xe3,
    0x2f,
    0x84,
    0x53,
    0xd1,
    0x00,
    0xed,
    0x20,
    0xfc,
    0xb1,
    0x5b,
    0x6a,
    0xcb,
    0xbe,
    0x39,
    0x4a,
    0x4c,
    0x58,
    0xcf,
    0xd0,
    0xef,
    0xaa,
    0xfb,
    0x43,
    0x4d,
    0x33,
    0x85,
    0x45,
    0xf9,
    0x02,
    0x7f,
    0x50,
    0x3c,
    0x9f,
    0xa8,
    0x51,
    0xa3,
    0x40,
    0x8f,
    0x92,
    0x9d,
    0x38,
    0xf5,
    0xbc,
    0xb6,
    0xda,
    0x21,
    0x10,
    0xff,
    0xf3,
    0xd2,
    0xcd,
    0x0c,
    0x13,
    0xec,
    0x5f,
    0x97,
    0x44,
    0x17,
    0xc4,
    0xa7,
    0x7e,
    0x3d,
    0x64,
    0x5d,
    0x19,
    0x73,
    0x60,
    0x81,
    0x4f,
    0xdc,
    0x22,
    0x2a,
    0x90,
    0x88,
    0x46,
    0xee,
    0xb8,
    0x14,
    0xde,
    0x5e,
    0x0b,
    0xdb,
    0xe0,
    0x32,
    0x3a,
    0x0a,
    0x49,
    0x06,
    0x24,
    0x5c,
    0xc2,
    0xd3,
    0xac,
    0x62,
    0x91,
    0x95,
    0xe4,
    0x79,
    0xe7,
    0xc8,
    0x37,
    0x6d,
    0x8d,
    0xd5,
    0x4e,
    0xa9,
    0x6c,
    0x56,
    0xf4,
    0xea,
    0x65,
    0x7a,
    0xae,
    0x08,
    0xba,
    0x78,
    0x25,
    0x2e,
    0x1c,
    0xa6,
    0xb4,
    0xc6,
    0xe8,
    0xdd,
    0x74,
    0x1f,
    0x4b,
    0xbd,
    0x8b,
    0x8a,
    0x70,
    0x3e,
    0xb5,
    0x66,
    0x48,
    0x03,
    0xf6,
    0x0e,
    0x61,
    0x35,
    0x57,
    0xb9,
    0x86,
    0xc1,
    0x1d,
    0x9e,
    0xe1,
    0xf8,
    0x98,
    0x11,
    0x69,
    0xd9,
    0x8e,
    0x94,
    0x9b,
    0x1e,
    0x87,
    0xe9,
    0xce,
    0x55,
    0x28,
    0xdf,
    0x8c,
    0xa1,
    0x89,
    0x0d,
    0xbf,
    0xe6,
    0x42,
    0x68,
    0x41,
    0x99,
    0x2d,
    0x0f,
    0xb0,
    0x54,
    0xbb,
    0x16,
  ]);

  static final Uint8List _aesInvSBox = () {
    final out = Uint8List(256);
    for (var i = 0; i < 256; i++) {
      out[_aesSBox[i]] = i;
    }
    return out;
  }();

  static const List<int> _rcon = [
    0x00,
    0x01,
    0x02,
    0x04,
    0x08,
    0x10,
    0x20,
    0x40,
    0x80,
    0x1b,
    0x36,
  ];

  static const List<int> _desIp = [
    58,
    50,
    42,
    34,
    26,
    18,
    10,
    2,
    60,
    52,
    44,
    36,
    28,
    20,
    12,
    4,
    62,
    54,
    46,
    38,
    30,
    22,
    14,
    6,
    64,
    56,
    48,
    40,
    32,
    24,
    16,
    8,
    57,
    49,
    41,
    33,
    25,
    17,
    9,
    1,
    59,
    51,
    43,
    35,
    27,
    19,
    11,
    3,
    61,
    53,
    45,
    37,
    29,
    21,
    13,
    5,
    63,
    55,
    47,
    39,
    31,
    23,
    15,
    7,
  ];

  static const List<int> _desFp = [
    40,
    8,
    48,
    16,
    56,
    24,
    64,
    32,
    39,
    7,
    47,
    15,
    55,
    23,
    63,
    31,
    38,
    6,
    46,
    14,
    54,
    22,
    62,
    30,
    37,
    5,
    45,
    13,
    53,
    21,
    61,
    29,
    36,
    4,
    44,
    12,
    52,
    20,
    60,
    28,
    35,
    3,
    43,
    11,
    51,
    19,
    59,
    27,
    34,
    2,
    42,
    10,
    50,
    18,
    58,
    26,
    33,
    1,
    41,
    9,
    49,
    17,
    57,
    25,
  ];

  static const List<int> _desE = [
    32,
    1,
    2,
    3,
    4,
    5,
    4,
    5,
    6,
    7,
    8,
    9,
    8,
    9,
    10,
    11,
    12,
    13,
    12,
    13,
    14,
    15,
    16,
    17,
    16,
    17,
    18,
    19,
    20,
    21,
    20,
    21,
    22,
    23,
    24,
    25,
    24,
    25,
    26,
    27,
    28,
    29,
    28,
    29,
    30,
    31,
    32,
    1,
  ];

  static const List<int> _desP = [
    16,
    7,
    20,
    21,
    29,
    12,
    28,
    17,
    1,
    15,
    23,
    26,
    5,
    18,
    31,
    10,
    2,
    8,
    24,
    14,
    32,
    27,
    3,
    9,
    19,
    13,
    30,
    6,
    22,
    11,
    4,
    25,
  ];

  static const List<int> _desPc1 = [
    57,
    49,
    41,
    33,
    25,
    17,
    9,
    1,
    58,
    50,
    42,
    34,
    26,
    18,
    10,
    2,
    59,
    51,
    43,
    35,
    27,
    19,
    11,
    3,
    60,
    52,
    44,
    36,
    63,
    55,
    47,
    39,
    31,
    23,
    15,
    7,
    62,
    54,
    46,
    38,
    30,
    22,
    14,
    6,
    61,
    53,
    45,
    37,
    29,
    21,
    13,
    5,
    28,
    20,
    12,
    4,
  ];

  static const List<int> _desPc2 = [
    14,
    17,
    11,
    24,
    1,
    5,
    3,
    28,
    15,
    6,
    21,
    10,
    23,
    19,
    12,
    4,
    26,
    8,
    16,
    7,
    27,
    20,
    13,
    2,
    41,
    52,
    31,
    37,
    47,
    55,
    30,
    40,
    51,
    45,
    33,
    48,
    44,
    49,
    39,
    56,
    34,
    53,
    46,
    42,
    50,
    36,
    29,
    32,
  ];

  static const List<int> _desShifts = [
    1,
    1,
    2,
    2,
    2,
    2,
    2,
    2,
    1,
    2,
    2,
    2,
    2,
    2,
    2,
    1,
  ];

  static const List<List<List<int>>> _desSBoxes = [
    [
      [14, 4, 13, 1, 2, 15, 11, 8, 3, 10, 6, 12, 5, 9, 0, 7],
      [0, 15, 7, 4, 14, 2, 13, 1, 10, 6, 12, 11, 9, 5, 3, 8],
      [4, 1, 14, 8, 13, 6, 2, 11, 15, 12, 9, 7, 3, 10, 5, 0],
      [15, 12, 8, 2, 4, 9, 1, 7, 5, 11, 3, 14, 10, 0, 6, 13],
    ],
    [
      [15, 1, 8, 14, 6, 11, 3, 4, 9, 7, 2, 13, 12, 0, 5, 10],
      [3, 13, 4, 7, 15, 2, 8, 14, 12, 0, 1, 10, 6, 9, 11, 5],
      [0, 14, 7, 11, 10, 4, 13, 1, 5, 8, 12, 6, 9, 3, 2, 15],
      [13, 8, 10, 1, 3, 15, 4, 2, 11, 6, 7, 12, 0, 5, 14, 9],
    ],
    [
      [10, 0, 9, 14, 6, 3, 15, 5, 1, 13, 12, 7, 11, 4, 2, 8],
      [13, 7, 0, 9, 3, 4, 6, 10, 2, 8, 5, 14, 12, 11, 15, 1],
      [13, 6, 4, 9, 8, 15, 3, 0, 11, 1, 2, 12, 5, 10, 14, 7],
      [1, 10, 13, 0, 6, 9, 8, 7, 4, 15, 14, 3, 11, 5, 2, 12],
    ],
    [
      [7, 13, 14, 3, 0, 6, 9, 10, 1, 2, 8, 5, 11, 12, 4, 15],
      [13, 8, 11, 5, 6, 15, 0, 3, 4, 7, 2, 12, 1, 10, 14, 9],
      [10, 6, 9, 0, 12, 11, 7, 13, 15, 1, 3, 14, 5, 2, 8, 4],
      [3, 15, 0, 6, 10, 1, 13, 8, 9, 4, 5, 11, 12, 7, 2, 14],
    ],
    [
      [2, 12, 4, 1, 7, 10, 11, 6, 8, 5, 3, 15, 13, 0, 14, 9],
      [14, 11, 2, 12, 4, 7, 13, 1, 5, 0, 15, 10, 3, 9, 8, 6],
      [4, 2, 1, 11, 10, 13, 7, 8, 15, 9, 12, 5, 6, 3, 0, 14],
      [11, 8, 12, 7, 1, 14, 2, 13, 6, 15, 0, 9, 10, 4, 5, 3],
    ],
    [
      [12, 1, 10, 15, 9, 2, 6, 8, 0, 13, 3, 4, 14, 7, 5, 11],
      [10, 15, 4, 2, 7, 12, 9, 5, 6, 1, 13, 14, 0, 11, 3, 8],
      [9, 14, 15, 5, 2, 8, 12, 3, 7, 0, 4, 10, 1, 13, 11, 6],
      [4, 3, 2, 12, 9, 5, 15, 10, 11, 14, 1, 7, 6, 0, 8, 13],
    ],
    [
      [4, 11, 2, 14, 15, 0, 8, 13, 3, 12, 9, 7, 5, 10, 6, 1],
      [13, 0, 11, 7, 4, 9, 1, 10, 14, 3, 5, 12, 2, 15, 8, 6],
      [1, 4, 11, 13, 12, 3, 7, 14, 10, 15, 6, 8, 0, 5, 9, 2],
      [6, 11, 13, 8, 1, 4, 10, 7, 9, 5, 0, 15, 14, 2, 3, 12],
    ],
    [
      [13, 2, 8, 4, 6, 15, 11, 1, 10, 9, 3, 14, 5, 0, 12, 7],
      [1, 15, 13, 8, 10, 3, 7, 4, 12, 5, 6, 11, 0, 14, 9, 2],
      [7, 11, 4, 1, 9, 12, 14, 2, 0, 6, 10, 13, 15, 3, 5, 8],
      [2, 1, 14, 7, 4, 10, 8, 13, 15, 12, 9, 0, 3, 5, 6, 11],
    ],
  ];

  /// HMAC hex for algorithms used by Legado sources (`HmacSHA1`,
  /// `HmacSHA256`, `HmacMD5`, `HmacSHA512`, with or without prefix).
  static String hmacHex(String algorithm, String dataHex, String keyHex) {
    final key = _hexBytes(keyHex);
    final data = _hexBytes(dataHex);
    final name = algorithm
        .toUpperCase()
        .replaceAll('HMAC', '')
        .replaceAll('-', '');
    final mac = switch (name) {
      'MD5' => Hmac(md5, key),
      'SHA1' => Hmac(sha1, key),
      'SHA224' => Hmac(sha224, key),
      'SHA256' => Hmac(sha256, key),
      'SHA384' => Hmac(sha384, key),
      'SHA512' => Hmac(sha512, key),
      _ => throw ArgumentError('Unsupported HMAC algorithm: $algorithm'),
    };
    return _hex(mac.convert(data).bytes);
  }

  /// Raw byte cipher for Legado's `java.createSymmetricCrypto`.
  /// [inputHex] and the returned hex are raw bytes; [outputFormat] may be
  /// `hex` or `base64`. Supports AES/DES with ECB/CBC/CFB/OFB/CTR and
  /// PKCS5Padding (PKCS7 alias) or NoPadding; CFB/OFB accept an explicit
  /// segment size (`CFB8`, `CFB128`, ...) and default to the full block,
  /// matching JCE. [ivHex] is the raw IV from `setIv`/the constructor's
  /// third argument; when omitted it defaults to all zeroes (the previous
  /// behaviour, kept for sources that never set one). A supplied IV must
  /// be exactly one block, as JCE's `IvParameterSpec` requires; it is
  /// ignored for ECB. Unknown modes/paddings throw instead of silently
  /// falling back to ECB.
  static String symmetric(
    String transformation,
    String key,
    bool encrypt,
    String outputFormat,
    String inputHex, {
    String ivHex = '',
  }) {
    final parts = transformation
        .toUpperCase()
        .split('/')
        .map((s) => s.trim())
        .toList();
    final algorithm = parts.isEmpty ? 'AES' : parts[0];
    final mode = parts.length > 1 && parts[1].isNotEmpty ? parts[1] : 'ECB';
    final padding = parts.length > 2 && parts[2].isNotEmpty
        ? parts[2]
        : 'PKCS5PADDING';
    final blockSize = algorithm == 'DES' ? 8 : 16;
    if (padding != 'PKCS5PADDING' &&
        padding != 'PKCS7PADDING' &&
        padding != 'NOPADDING') {
      throw ArgumentError('Unsupported padding: $padding');
    }
    // CFB/OFB may carry a segment size in bits (CFB8, OFB64, ...).
    final segmentMatch = RegExp(r'^(CFB|OFB)(\d*)$').firstMatch(mode);
    final isStreamMode = segmentMatch != null || mode == 'CTR';
    if (mode != 'ECB' && mode != 'CBC' && !isStreamMode) {
      throw ArgumentError('Unsupported cipher mode: $mode');
    }
    var segmentBytes = blockSize;
    if (segmentMatch != null && segmentMatch.group(2)!.isNotEmpty) {
      final bits = int.parse(segmentMatch.group(2)!);
      if (bits % 8 != 0 || bits < 8 || bits > blockSize * 8) {
        throw ArgumentError('Unsupported $mode segment size');
      }
      segmentBytes = bits ~/ 8;
    }

    final rawKey = utf8.encode(key);
    Uint8List keyBytes;
    if (algorithm == 'DES') {
      keyBytes = Uint8List.fromList(
        [...rawKey.take(8), ...List<int>.filled(8, 0)].take(8).toList(),
      );
    } else if (algorithm == 'AES') {
      if (rawKey.length == 16 || rawKey.length == 24 || rawKey.length == 32) {
        keyBytes = Uint8List.fromList(rawKey);
      } else {
        // Legado's Java Cipher uses UTF-8 key bytes; for arbitrary-length
        // passphrases derive a 128-bit key with SHA-256.
        keyBytes = Uint8List.fromList(
          sha256.convert(rawKey).bytes.sublist(0, 16),
        );
      }
    } else {
      throw ArgumentError('Unsupported cipher: $algorithm');
    }

    final data = _hexBytes(inputHex);
    var iv = Uint8List(blockSize);
    if (ivHex.trim().isNotEmpty) {
      iv = _hexBytes(ivHex);
      if (iv.length != blockSize) {
        throw ArgumentError(
          'IV must be $blockSize bytes for $algorithm, got ${iv.length}',
        );
      }
    }
    final Uint8List result;
    if (isStreamMode) {
      result = _streamMode(
        data,
        (block) => algorithm == 'DES'
            ? _desCbc(block, keyBytes, 'ECB', true, 'NOPADDING', iv)
            : _aesCbc(block, keyBytes, 'ECB', true, 'NOPADDING', iv),
        mode == 'CTR' ? 'CTR' : segmentMatch!.group(1)!,
        segmentBytes,
        iv,
        encrypt,
        padding,
      );
    } else {
      // Block modes need whole blocks: NoPadding always, PKCS on decrypt.
      if (data.length % blockSize != 0 &&
          (padding == 'NOPADDING' || !encrypt)) {
        throw ArgumentError(
          'Invalid $algorithm/$mode input length ${data.length}',
        );
      }
      if (!encrypt && padding != 'NOPADDING' && data.isEmpty) {
        throw ArgumentError('Invalid $algorithm/$mode ciphertext length 0');
      }
      result = switch (algorithm) {
        'DES' => _desCbc(data, keyBytes, mode, encrypt, padding, iv),
        _ => _aesCbc(data, keyBytes, mode, encrypt, padding, iv),
      };
    }
    return outputFormat.toLowerCase() == 'base64'
        ? base64Encode(result)
        : _hex(result);
  }

  /// Raw AES bytes (batch196 图片解密）：key/iv 已是原始字节，
  /// mode ECB/CBC/CFB/OFB/CTR，PKCS5Padding。供软件逐张
  /// 解密图片，不经 hex/base64 大字符串中转。
  static Uint8List aesBytes(
    Uint8List data,
    Uint8List key,
    bool encrypt, {
    String mode = 'CBC',
    Uint8List? iv,
  }) {
    if (key.length != 16 && key.length != 24 && key.length != 32) {
      throw ArgumentError('AES key must be 16/24/32 bytes, got ${key.length}');
    }
    final m = mode.toUpperCase();
    final ivBytes = iv ?? Uint8List(16);
    if (m != 'ECB' && ivBytes.length != 16) {
      throw ArgumentError('AES IV must be 16 bytes, got ${ivBytes.length}');
    }
    final segmentMatch = RegExp(r'^(CFB|OFB)(\d*)$').firstMatch(m);
    if (segmentMatch != null || m == 'CTR') {
      var segmentBytes = 16;
      if (segmentMatch != null && segmentMatch.group(2)!.isNotEmpty) {
        segmentBytes = int.parse(segmentMatch.group(2)!) ~/ 8;
      }
      return _streamMode(
        data,
        (block) => _aesCbc(block, key, 'ECB', true, 'NOPADDING', ivBytes),
        m == 'CTR' ? 'CTR' : segmentMatch!.group(1)!,
        segmentBytes,
        ivBytes,
        encrypt,
        'PKCS5PADDING',
      );
    }
    if (m != 'ECB' && m != 'CBC') {
      throw ArgumentError('Unsupported AES mode: $mode');
    }
    return _aesCbc(data, key, m, encrypt, 'PKCS5PADDING', ivBytes);
  }

  /// CFB/OFB/CTR over a single-block encryptor. These are stream-like:
  /// a partial final segment is allowed and NoPadding is the norm, but
  /// PKCS padding is honoured when the transformation asks for it (JCE
  /// allows e.g. `AES/CFB/PKCS5Padding`).
  static Uint8List _streamMode(
    Uint8List input,
    Uint8List Function(Uint8List block) encryptBlock,
    String mode,
    int segmentBytes,
    Uint8List iv,
    bool encrypt,
    String padding,
  ) {
    final blockSize = iv.length;
    var data = input;
    if (encrypt && padding != 'NOPADDING') {
      final pad = blockSize - data.length % blockSize;
      data = Uint8List.fromList([...data, ...List<int>.filled(pad, pad)]);
    }
    final out = Uint8List(data.length);
    // Feedback register (CFB/OFB) or counter block (CTR), starts at IV.
    var register = Uint8List.fromList(iv);
    for (var offset = 0; offset < data.length; offset += segmentBytes) {
      final segLen = segmentBytes.clamp(0, data.length - offset);
      final keystream = encryptBlock(Uint8List.fromList(register));
      for (var i = 0; i < segLen; i++) {
        out[offset + i] = data[offset + i] ^ keystream[i];
      }
      if (mode == 'CTR') {
        // Big-endian increment of the whole counter block (JCE/OpenSSL).
        for (var i = blockSize - 1; i >= 0; i--) {
          register[i] = (register[i] + 1) & 0xff;
          if (register[i] != 0) break;
        }
      } else if (offset + segLen < data.length) {
        // Shift the register left by one segment and feed back: CFB uses
        // the ciphertext segment, OFB the keystream segment.
        final feedback = mode == 'CFB'
            ? (encrypt
                  ? out.sublist(offset, offset + segLen)
                  : data.sublist(offset, offset + segLen))
            : keystream.sublist(0, segLen);
        register = Uint8List.fromList([
          ...register.sublist(segLen),
          ...feedback,
        ]);
      }
    }
    if (!encrypt && padding != 'NOPADDING') {
      if (out.isEmpty) {
        throw ArgumentError('Invalid $mode ciphertext length 0');
      }
      final pad = out.last;
      if (pad < 1 || pad > blockSize || pad > out.length) {
        throw ArgumentError('Invalid $mode padding');
      }
      for (var i = out.length - pad; i < out.length; i++) {
        if (out[i] != pad) {
          throw ArgumentError('Invalid $mode padding');
        }
      }
      return Uint8List.sublistView(out, 0, out.length - pad);
    }
    return out;
  }

  /// `Signature.getInstance("SHA1WithRSA")` with a PKCS#8 private key,
  /// returning the base64-encoded signature (Legado/得间 sign()).
  static String rsaSha1SignBase64(String pkcs8Base64, String message) =>
      rsaSignBase64(pkcs8Base64, message, 'SHA1WithRSA');

  /// Generic `Signature.getInstance(...)` / `sign()` for PKCS#8 RSA keys.
  /// Supports the DigestInfo prefixes used by JCA `*WithRSA` algorithms.
  static String rsaSignBase64(
    String pkcs8Base64,
    String message,
    String algorithm,
  ) {
    final der = base64Decode(pkcs8Base64.trim());
    final (n, d) = _parsePkcs8RsaPrivateKey(der);
    final name = algorithm.toUpperCase().replaceAll('-', '');
    final bytes = utf8.encode(message);
    final (prefix, digest) = switch (name) {
      'MD5WITHRSA' || 'MD5' => (
        const <int>[
          0x30,
          0x20,
          0x30,
          0x0c,
          0x06,
          0x08,
          0x2a,
          0x86,
          0x48,
          0x86,
          0xf7,
          0x0d,
          0x02,
          0x05,
          0x05,
          0x00,
          0x04,
          0x10,
        ],
        md5.convert(bytes).bytes,
      ),
      'SHA1WITHRSA' || 'SHA1' => (
        const <int>[
          0x30,
          0x21,
          0x30,
          0x09,
          0x06,
          0x05,
          0x2b,
          0x0e,
          0x03,
          0x02,
          0x1a,
          0x05,
          0x00,
          0x04,
          0x14,
        ],
        sha1.convert(bytes).bytes,
      ),
      'SHA224WITHRSA' || 'SHA224' => (
        const <int>[
          0x30,
          0x2d,
          0x30,
          0x0d,
          0x06,
          0x09,
          0x60,
          0x86,
          0x48,
          0x01,
          0x65,
          0x03,
          0x04,
          0x02,
          0x04,
          0x05,
          0x00,
          0x04,
          0x1c,
        ],
        sha224.convert(bytes).bytes,
      ),
      'SHA256WITHRSA' || 'SHA256' => (
        const <int>[
          0x30,
          0x31,
          0x30,
          0x0d,
          0x06,
          0x09,
          0x60,
          0x86,
          0x48,
          0x01,
          0x65,
          0x03,
          0x04,
          0x02,
          0x01,
          0x05,
          0x00,
          0x04,
          0x20,
        ],
        sha256.convert(bytes).bytes,
      ),
      'SHA384WITHRSA' || 'SHA384' => (
        const <int>[
          0x30,
          0x41,
          0x30,
          0x0d,
          0x06,
          0x09,
          0x60,
          0x86,
          0x48,
          0x01,
          0x65,
          0x03,
          0x04,
          0x02,
          0x02,
          0x05,
          0x00,
          0x04,
          0x30,
        ],
        sha384.convert(bytes).bytes,
      ),
      'SHA512WITHRSA' || 'SHA512' => (
        const <int>[
          0x30,
          0x51,
          0x30,
          0x0d,
          0x06,
          0x09,
          0x60,
          0x86,
          0x48,
          0x01,
          0x65,
          0x03,
          0x04,
          0x02,
          0x03,
          0x05,
          0x00,
          0x04,
          0x40,
        ],
        sha512.convert(bytes).bytes,
      ),
      _ => throw ArgumentError('Unsupported RSA signature: $algorithm'),
    };
    final t = <int>[...prefix, ...digest];
    final k = (n.bitLength + 7) ~/ 8;
    if (t.length + 11 > k) {
      throw ArgumentError('RSA key too small for SHA1WithRSA');
    }
    final em = <int>[
      0x00,
      0x01,
      ...List<int>.filled(k - t.length - 3, 0xff),
      0x00,
      ...t,
    ];
    var m = BigInt.zero;
    for (final b in em) {
      m = (m << 8) | BigInt.from(b);
    }
    if (m >= n) {
      throw ArgumentError('RSA block out of range');
    }
    final sig = m.modPow(d, n).toRadixString(16).padLeft(k * 2, '0');
    return base64Encode(_hexBytes(sig));
  }

  static Uint8List _hexBytes(String hex) {
    final clean = hex.trim().replaceAll(' ', '');
    if (clean.length.isOdd) {
      throw ArgumentError('Invalid hex length');
    }
    final out = Uint8List(clean.length ~/ 2);
    for (var i = 0; i < out.length; i++) {
      out[i] = int.parse(clean.substring(i * 2, i * 2 + 2), radix: 16);
    }
    return out;
  }

  static String _hex(List<int> bytes) {
    final out = StringBuffer();
    for (final b in bytes) {
      out.write(b.toRadixString(16).padLeft(2, '0'));
    }
    return out.toString();
  }

  static int _xtime(int x) {
    final shifted = (x << 1) & 0xff;
    return (x & 0x80) != 0 ? shifted ^ 0x1b : shifted;
  }

  static List<List<int>> _aesExpandKey(Uint8List key) {
    final nk = key.length ~/ 4;
    final nr = nk + 6;
    final w = List<List<int>>.generate(4 * (nr + 1), (_) => <int>[0, 0, 0, 0]);
    for (var i = 0; i < nk; i++) {
      for (var j = 0; j < 4; j++) {
        w[i][j] = key[i * 4 + j];
      }
    }
    for (var i = nk; i < 4 * (nr + 1); i++) {
      var temp = <int>[...w[i - 1]];
      if (i % nk == 0) {
        // RotWord + SubWord + Rcon.
        temp.add(temp.removeAt(0));
        for (var j = 0; j < 4; j++) {
          temp[j] = _aesSBox[temp[j]];
        }
        temp[0] ^= _rcon[i ~/ nk];
      } else if (nk > 6 && i % nk == 4) {
        for (var j = 0; j < 4; j++) {
          temp[j] = _aesSBox[temp[j]];
        }
      }
      for (var j = 0; j < 4; j++) {
        w[i][j] = w[i - nk][j] ^ temp[j];
      }
    }
    return w;
  }

  static void _aesAddRoundKey(Uint8List state, List<List<int>> w, int round) {
    for (var c = 0; c < 4; c++) {
      for (var r = 0; r < 4; r++) {
        state[r + 4 * c] ^= w[4 * round + c][r];
      }
    }
  }

  static Uint8List _aesCbc(
    Uint8List input,
    Uint8List key,
    String mode,
    bool encrypt,
    String padding,
    Uint8List iv,
  ) {
    final w = _aesExpandKey(key);
    final nr = w.length ~/ 4 - 1;
    final blockSize = 16;
    var data = input;
    if (encrypt && padding.startsWith('PKCS')) {
      final pad = blockSize - data.length % blockSize;
      data = Uint8List.fromList([...data, ...List<int>.filled(pad, pad)]);
    } else if (!encrypt && padding.startsWith('PKCS')) {
      if (data.isEmpty || data.length % blockSize != 0) {
        throw ArgumentError('Invalid AES ciphertext length');
      }
    }
    final out = Uint8List(data.length);
    Uint8List prev = Uint8List.fromList(iv);
    for (var offset = 0; offset < data.length; offset += blockSize) {
      final block = Uint8List.fromList(
        data.sublist(offset, offset + blockSize),
      );
      if (mode == 'CBC') {
        if (encrypt) {
          for (var i = 0; i < blockSize; i++) {
            block[i] ^= prev[i];
          }
        }
      }
      final state = Uint8List(16);
      // Column-major -> row-major mapping.
      for (var c = 0; c < 4; c++) {
        for (var r = 0; r < 4; r++) {
          state[r + 4 * c] = block[c * 4 + r];
        }
      }
      if (encrypt) {
        _aesAddRoundKey(state, w, 0);
        for (var round = 1; round <= nr; round++) {
          for (var i = 0; i < 16; i++) {
            state[i] = _aesSBox[state[i]];
          }
          // ShiftRows (row r shifted left by r).
          final s = Uint8List.fromList(state);
          for (var r = 1; r < 4; r++) {
            for (var c = 0; c < 4; c++) {
              state[r + 4 * c] = s[r + 4 * ((c + r) % 4)];
            }
          }
          if (round != nr) {
            for (var c = 0; c < 4; c++) {
              final a = List<int>.generate(4, (r) => state[r + 4 * c]);
              state[0 + 4 * c] =
                  _xtime(a[0]) ^ (_xtime(a[1]) ^ a[1]) ^ a[2] ^ a[3];
              state[1 + 4 * c] =
                  a[0] ^ _xtime(a[1]) ^ (_xtime(a[2]) ^ a[2]) ^ a[3];
              state[2 + 4 * c] =
                  a[0] ^ a[1] ^ _xtime(a[2]) ^ (_xtime(a[3]) ^ a[3]);
              state[3 + 4 * c] =
                  (_xtime(a[0]) ^ a[0]) ^ a[1] ^ a[2] ^ _xtime(a[3]);
            }
          }
          _aesAddRoundKey(state, w, round);
        }
      } else {
        _aesAddRoundKey(state, w, nr);
        for (var round = nr - 1; round >= 0; round--) {
          final s = Uint8List.fromList(state);
          for (var r = 1; r < 4; r++) {
            for (var c = 0; c < 4; c++) {
              state[r + 4 * c] = s[r + 4 * ((c - r + 4) % 4)];
            }
          }
          for (var i = 0; i < 16; i++) {
            state[i] = _aesInvSBox[state[i]];
          }
          _aesAddRoundKey(state, w, round);
          if (round != 0) {
            for (var c = 0; c < 4; c++) {
              final a = List<int>.generate(4, (r) => state[r + 4 * c]);
              state[0 + 4 * c] =
                  _mul(a[0], 14) ^
                  _mul(a[1], 11) ^
                  _mul(a[2], 13) ^
                  _mul(a[3], 9);
              state[1 + 4 * c] =
                  _mul(a[0], 9) ^
                  _mul(a[1], 14) ^
                  _mul(a[2], 11) ^
                  _mul(a[3], 13);
              state[2 + 4 * c] =
                  _mul(a[0], 13) ^
                  _mul(a[1], 9) ^
                  _mul(a[2], 14) ^
                  _mul(a[3], 11);
              state[3 + 4 * c] =
                  _mul(a[0], 11) ^
                  _mul(a[1], 13) ^
                  _mul(a[2], 9) ^
                  _mul(a[3], 14);
            }
          }
        }
      }
      final resultBlock = Uint8List(16);
      for (var c = 0; c < 4; c++) {
        for (var r = 0; r < 4; r++) {
          resultBlock[c * 4 + r] = state[r + 4 * c];
        }
      }
      if (mode == 'CBC') {
        if (encrypt) {
          prev = Uint8List.fromList(resultBlock);
        } else {
          for (var i = 0; i < blockSize; i++) {
            resultBlock[i] ^= prev[i];
          }
          prev = Uint8List.fromList(block);
        }
      }
      out.setRange(offset, offset + blockSize, resultBlock);
    }
    if (!encrypt && padding.startsWith('PKCS')) {
      final pad = out.last;
      if (pad < 1 || pad > blockSize) {
        throw ArgumentError('Invalid AES padding');
      }
      for (var i = out.length - pad; i < out.length; i++) {
        if (out[i] != pad) {
          throw ArgumentError('Invalid AES padding');
        }
      }
      return Uint8List.sublistView(out, 0, out.length - pad);
    }
    return out;
  }

  static int _mul(int a, int b) {
    var result = 0;
    var x = a;
    var y = b;
    while (y != 0) {
      if (y & 1 != 0) {
        result ^= x;
      }
      x = _xtime(x);
      y >>= 1;
    }
    return result & 0xff;
  }

  static Uint8List _permute(int value, int bits, List<int> table) {
    var out = 0;
    for (final pos in table) {
      out <<= 1;
      out |= (value >> (bits - pos)) & 1;
    }
    return Uint8List.fromList(
      List<int>.generate(
        table.length,
        (i) => (out >> (table.length - 1 - i)) & 1,
      ),
    );
  }

  static int _bitsToInt(List<int> bits) {
    var out = 0;
    for (final b in bits) {
      out = (out << 1) | b;
    }
    return out;
  }

  static int _bytesToInt(List<int> bytes) {
    var out = 0;
    for (final b in bytes) {
      out = (out << 8) | (b & 0xff);
    }
    return out;
  }

  static List<int> _desSubKeys(Uint8List key) {
    final key64 = _bitsToInt([
      for (final b in key)
        for (var i = 7; i >= 0; i--) (b >> i) & 1,
    ]);
    final permuted = _permute(key64, 64, _desPc1);
    List<int> c = permuted.sublist(0, 28);
    List<int> d = permuted.sublist(28);
    final subKeys = <int>[];
    for (final shift in _desShifts) {
      c = [...c.sublist(shift), ...c.sublist(0, shift)];
      d = [...d.sublist(shift), ...d.sublist(0, shift)];
      subKeys.add(_bitsToInt(_permute(_bitsToInt([...c, ...d]), 56, _desPc2)));
    }
    return subKeys;
  }

  static Uint8List _desCbc(
    Uint8List input,
    Uint8List key,
    String mode,
    bool encrypt,
    String padding,
    Uint8List iv,
  ) {
    final subKeys = _desSubKeys(key);
    final blockSize = 8;
    var data = input;
    if (encrypt && padding.startsWith('PKCS')) {
      final pad = blockSize - data.length % blockSize;
      data = Uint8List.fromList([...data, ...List<int>.filled(pad, pad)]);
    }
    final out = Uint8List(data.length);
    Uint8List prev = Uint8List.fromList(iv);
    for (var offset = 0; offset < data.length; offset += blockSize) {
      final block = Uint8List.fromList(
        data.sublist(offset, offset + blockSize),
      );
      if (mode == 'CBC' && encrypt) {
        for (var i = 0; i < blockSize; i++) {
          block[i] ^= prev[i];
        }
      }
      final bits = _permute(_bytesToInt(block), 64, _desIp);
      List<int> l = bits.sublist(0, 32);
      List<int> r = bits.sublist(32);
      final rounds = encrypt ? subKeys : subKeys.reversed.toList();
      for (final subKey in rounds) {
        final expanded = _permute(_bitsToInt(r), 32, _desE);
        final xored = _bitsToInt(expanded) ^ subKey;
        final sOut = <int>[];
        for (var box = 0; box < 8; box++) {
          final chunk = xored >> (42 - 6 * box) & 0x3f;
          final row = ((chunk >> 5) & 1) << 1 | (chunk & 1);
          final col = (chunk >> 1) & 0xf;
          final v = _desSBoxes[box][row][col];
          for (var i = 3; i >= 0; i--) {
            sOut.add((v >> i) & 1);
          }
        }
        final f = _permute(_bitsToInt(sOut), 32, _desP);
        final nextR = <int>[for (var i = 0; i < 32; i++) l[i] ^ f[i]];
        l = r;
        r = nextR;
      }
      // After 16 Feistel rounds, preoutput is R16 || L16, then FP.
      final combined = _bitsToInt(
        _permute(_bitsToInt([...r, ...l]), 64, _desFp),
      );
      final resultBlock = Uint8List(8);
      for (var i = 0; i < 8; i++) {
        resultBlock[i] = (combined >> (56 - 8 * i)) & 0xff;
      }
      if (mode == 'CBC') {
        if (encrypt) {
          prev = Uint8List.fromList(resultBlock);
        } else {
          for (var i = 0; i < blockSize; i++) {
            resultBlock[i] ^= prev[i];
          }
          prev = Uint8List.fromList(block);
        }
      }
      out.setRange(offset, offset + blockSize, resultBlock);
    }
    if (!encrypt && padding.startsWith('PKCS')) {
      final pad = out.last;
      if (pad < 1 || pad > blockSize) {
        throw ArgumentError('Invalid DES padding');
      }
      for (var i = out.length - pad; i < out.length; i++) {
        if (out[i] != pad) {
          throw ArgumentError('Invalid DES padding');
        }
      }
      return Uint8List.sublistView(out, 0, out.length - pad);
    }
    return out;
  }

  static (BigInt, BigInt) _parsePkcs8RsaPrivateKey(Uint8List der) {
    List<int> data = der;
    var pos = 0;
    int readTag() => data[pos++];
    int readLen() {
      var len = data[pos++];
      if (len & 0x80 != 0) {
        final count = len & 0x7f;
        len = 0;
        for (var i = 0; i < count; i++) {
          len = (len << 8) | data[pos++];
        }
      }
      return len;
    }

    List<int> readTlv(int expectedTag) {
      final tag = readTag();
      if (tag != expectedTag) {
        throw ArgumentError('Invalid RSA PKCS#8 DER tag: $tag');
      }
      final len = readLen();
      final value = data.sublist(pos, pos + len);
      pos += len;
      return value;
    }

    BigInt readInteger(List<int> bytes) {
      var n = BigInt.zero;
      for (final b in bytes) {
        n = (n << 8) | BigInt.from(b);
      }
      return n;
    }

    // Enter the PrivateKeyInfo SEQUENCE, then parse its child TLVs.
    data = readTlv(0x30);
    pos = 0;
    readTlv(0x02); // version
    readTlv(0x30); // AlgorithmIdentifier
    data = readTlv(0x04); // privateKey OCTET STRING (PKCS#1 RSAPrivateKey)
    pos = 0;
    data = readTlv(0x30); // RSAPrivateKey SEQUENCE
    pos = 0;
    readTlv(0x02); // version
    final n = readInteger(readTlv(0x02));
    readTlv(0x02); // publicExponent
    final d = readInteger(readTlv(0x02));
    return (n, d);
  }
}
