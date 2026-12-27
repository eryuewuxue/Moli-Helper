import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;

/// Pure-Dart host helpers behind the Legado JS bindings added in batch 2:
/// JS CPU budgets, the `cache` object (memory / disk / file with
/// `saveTime` expiry), digest/HMAC formatting, `timeFormat`/`htmlFormat`,
/// and RSA `createAsymmetricCrypto`. Kept free of QuickJS/Flutter so the
/// behaviour is unit-testable on hosts without the native bridge.

/// Synchronous-JS CPU budgets for one guarded source operation.
///
/// The old flat 15 s budget was shared by every eval of an operation,
/// which heavy jsLib sources (46 KB jsLib + ~21 RSA signatures for one
/// search) could exhaust. Budgets now widen with the source's declared
/// `respondTime`, while hard caps keep a runaway script bounded:
/// one operation never exceeds [maxOperationMs] of JS CPU, one single
/// evaluation never exceeds [maxSingleEvalMs] (infinite-loop guard),
/// and jsLib loading gets its own separate budget that is not charged
/// against the operation.
class LegadoJsBudget {
  LegadoJsBudget._();

  /// Budget when the source declares no `respondTime`. Deliberately
  /// generous (user requirement: no timeouts unless something is
  /// actually wrong); the caps below only stop a permanently hung
  /// script, they are not a responsiveness budget.
  static const int defaultOperationMs = 300000;

  /// Floor: a small `respondTime` (fast source) never shrinks the
  /// budget below this, it only widens it.
  static const int minOperationMs = 60000;

  /// Hard cap for one operation's cumulative JS CPU.
  static const int maxOperationMs = 600000;

  /// Hard cap for one single evaluation, however much operation
  /// budget remains.
  static const int maxSingleEvalMs = 300000;

  /// jsLib (plus prelude) loading budget bounds. Loading is charged
  /// separately from the operation budget; the runtime is then kept
  /// alive by the engine, so a loaded jsLib is not re-evaluated per
  /// operation (that persistence is the compile cache available
  /// without a QuickJS bytecode API).
  static const int minJsLibMs = 30000;
  static const int maxJsLibMs = 120000;

  static int operationMs(int respondTimeMs) {
    if (respondTimeMs <= 0) return defaultOperationMs;
    // A declared respondTime is honoured when it asks for more
    // time; a small value never shrinks the budget below the floor
    // (respondTime is an expected latency in Legado, not a cap).
    return respondTimeMs.clamp(minOperationMs, maxOperationMs);
  }

  /// Loading budget scaled by jsLib size (~1 s per 8 KB on top of the
  /// floor), capped at [maxJsLibMs].
  static int jsLibMs(int jsLibBytes) {
    final scaled = minJsLibMs + (jsLibBytes ~/ 8192) * 1000;
    return scaled.clamp(minJsLibMs, maxJsLibMs);
  }

  static int singleEvalMs(int remainingMs) =>
      remainingMs.clamp(0, maxSingleEvalMs);
}

/// One cached value plus its expiry (null = never expires).
class _CacheEntry {
  _CacheEntry(this.value, this.expiresAtMs);
  final String value;
  final int? expiresAtMs;
  bool expiredAt(int nowMs) => expiresAtMs != null && expiresAtMs! <= nowMs;
}

/// Legado `cache` object: memory cache, disk cache (`put`/`get`) and
/// file cache (`putFile`/`getFile`), all honouring `saveTime`
/// (seconds; 0 or negative = keep forever, matching Legado).
///
/// Disk entries live as files next to the file-cache entries (in a
/// separate namespace) when an app cache directory is available —
/// Legado's disk cache is file-backed too, and large values must
/// not bloat the settings JSON. Without a directory they persist
/// through the per-source key/value callbacks under a prefixed key
/// with a JSON expiry envelope. File entries live under
/// `<cacheDirectory>/<sha256(sourceKey)>/<sha256(key)>.cache` — the
/// caller-supplied key is never used as a path segment, so `../`
/// traversal is impossible by construction; the resolved path is
/// additionally checked to stay inside the source directory.
///
/// Writes made during an evaluation that ends with a pending replay
/// request are journaled and rolled back, like `source.put` writes,
/// so a discarded pass cannot leak state into the replay.
class LegadoJsCache {
  LegadoJsCache({
    required this.sourceKey,
    this.readValue,
    this.writeValue,
    this.cacheDirectoryProvider,
    int Function()? nowMs,
  }) : _nowMs = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch);

  final String sourceKey;
  final String Function(String key)? readValue;
  final void Function(String key, String value)? writeValue;

  /// App-private directory for file cache entries, resolved lazily
  /// (path_provider is async; the provider returns null until the
  /// app directory is known, in which case file entries fall back
  /// to the disk-cache envelope so they still work).
  final String? Function()? cacheDirectoryProvider;
  final int Function() _nowMs;

  static const String _diskPrefix = '__moli_cache__:';
  static const String _fileFallbackPrefix = '__moli_cache_file__:';
  static const int maxValueBytes = 10 * 1024 * 1024;

  final Map<String, _CacheEntry> _memory = <String, _CacheEntry>{};

  /// Fallback disk store when no persistence callbacks are wired.
  final Map<String, String> _localDisk = <String, String>{};

  /// Journal of pre-write state for rollback: key is
  /// `memory|disk|file:<key>`, value restores that slot.
  final Map<String, void Function()> _journal = <String, void Function()>{};
  bool _journalActive = false;

  void beginJournal() {
    _journal.clear();
    _journalActive = true;
  }

  void commitJournal() {
    _journal.clear();
    _journalActive = false;
  }

  void rollbackJournal() {
    final restores = _journal.values.toList(growable: false);
    _journal.clear();
    _journalActive = false;
    for (final restore in restores.reversed) {
      try {
        restore();
      } catch (_) {}
    }
  }

  void _record(String slot, void Function() restore) {
    if (_journalActive) _journal.putIfAbsent(slot, () => restore);
  }

  int? _expiry(int saveTimeSeconds) =>
      saveTimeSeconds > 0 ? _nowMs() + saveTimeSeconds * 1000 : null;

  static String _encode(_CacheEntry entry) =>
      jsonEncode({'v': entry.value, 'exp': entry.expiresAtMs});

  static _CacheEntry? _decode(String raw) {
    if (raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map && decoded.containsKey('v')) {
        final exp = decoded['exp'];
        return _CacheEntry(
          '${decoded['v'] ?? ''}',
          exp is num ? exp.toInt() : null,
        );
      }
    } catch (_) {}
    // Not an envelope: treat as a legacy plain value, never expiring.
    return _CacheEntry(raw, null);
  }

  void _checkValue(String value) {
    if (utf8.encode(value).length > maxValueBytes) {
      throw ArgumentError('cache value exceeds $maxValueBytes bytes');
    }
  }

  // ---- memory -------------------------------------------------------
  String getMemory(String key) {
    final entry = _memory[key];
    if (entry == null) return '';
    if (entry.expiredAt(_nowMs())) {
      _memory.remove(key);
      return '';
    }
    return entry.value;
  }

  String putMemory(String key, String value, [int saveTimeSeconds = 0]) {
    _checkValue(value);
    final previous = _memory[key];
    _record('memory:$key', () {
      if (previous == null) {
        _memory.remove(key);
      } else {
        _memory[key] = previous;
      }
    });
    if (value.isEmpty) {
      _memory.remove(key);
    } else {
      _memory[key] = _CacheEntry(value, _expiry(saveTimeSeconds));
    }
    return value;
  }

  void removeMemory(String key) => putMemory(key, '');

  // ---- disk ---------------------------------------------------------
  String _readDiskRaw(String storageKey) =>
      readValue?.call(storageKey) ?? _localDisk[storageKey] ?? '';

  void _writeDiskRaw(String storageKey, String raw) {
    if (readValue == null && writeValue == null) {
      if (raw.isEmpty) {
        _localDisk.remove(storageKey);
      } else {
        _localDisk[storageKey] = raw;
      }
      return;
    }
    writeValue?.call(storageKey, raw);
  }

  String _getEnvelope(String storageKey, String journalSlot) {
    final raw = _readDiskRaw(storageKey);
    final entry = _decode(raw);
    if (entry == null) return '';
    if (entry.expiredAt(_nowMs())) {
      _record(journalSlot, () => _writeDiskRaw(storageKey, raw));
      _writeDiskRaw(storageKey, '');
      return '';
    }
    return entry.value;
  }

  String _putEnvelope(
    String storageKey,
    String journalSlot,
    String value,
    int saveTimeSeconds,
  ) {
    _checkValue(value);
    final previous = _readDiskRaw(storageKey);
    _record(journalSlot, () => _writeDiskRaw(storageKey, previous));
    _writeDiskRaw(
      storageKey,
      value.isEmpty
          ? ''
          : _encode(_CacheEntry(value, _expiry(saveTimeSeconds))),
    );
    return value;
  }

  String get(String key) {
    final path = filePathFor(key, namespace: 'disk');
    if (path == null) return _getEnvelope('$_diskPrefix$key', 'disk:$key');
    return _getFileAt(path, 'disk:$key');
  }

  String put(String key, String value, [int saveTimeSeconds = 0]) {
    final path = filePathFor(key, namespace: 'disk');
    if (path == null) {
      return _putEnvelope(
        '$_diskPrefix$key',
        'disk:$key',
        value,
        saveTimeSeconds,
      );
    }
    return _putFileAt(path, 'disk:$key', value, saveTimeSeconds);
  }

  void remove(String key) => put(key, '');

  // ---- file ---------------------------------------------------------
  /// Absolute path for [key]'s file entry, or null when no app cache
  /// directory is available yet. The key is hashed, never spliced
  /// into the path.
  String? filePathFor(String key, {String namespace = 'file'}) {
    final root = cacheDirectoryProvider?.call()?.trim() ?? '';
    if (root.isEmpty) return null;
    final sourceDir = _join(root, _sha256Hex(sourceKey));
    final path = _join(sourceDir, '${_sha256Hex('$namespace:$key')}.cache');
    // Defense in depth: the hashed segments cannot traverse, but
    // verify containment anyway before any IO.
    final normalizedRoot = _normalize(_join(root, _sha256Hex(sourceKey)));
    if (!_normalize(path).startsWith('$normalizedRoot/')) return null;
    return path;
  }

  static String _join(String a, String b) => a.endsWith('/') ? '$a$b' : '$a/$b';

  static String _normalize(String path) {
    final absolute = path.startsWith('/');
    final parts = <String>[];
    for (final part in path.split('/')) {
      if (part.isEmpty || part == '.') continue;
      if (part == '..') {
        if (parts.isNotEmpty) parts.removeLast();
      } else {
        parts.add(part);
      }
    }
    return '${absolute ? '/' : ''}${parts.join('/')}';
  }

  static String _sha256Hex(String text) =>
      crypto.sha256.convert(utf8.encode(text)).toString();

  String getFile(String key) {
    final path = filePathFor(key);
    if (path == null) {
      return _getEnvelope('$_fileFallbackPrefix$key', 'file:$key');
    }
    return _getFileAt(path, 'file:$key');
  }

  String _getFileAt(String path, String journalSlot) {
    final file = File(path);
    if (!file.existsSync()) return '';
    String raw;
    try {
      if (file.lengthSync() > maxValueBytes + 4096) return '';
      raw = file.readAsStringSync();
    } catch (_) {
      return '';
    }
    final entry = _decode(raw);
    if (entry == null) return '';
    if (entry.expiredAt(_nowMs())) {
      _record(journalSlot, () {
        try {
          file.parent.createSync(recursive: true);
          file.writeAsStringSync(raw);
        } catch (_) {}
      });
      try {
        file.deleteSync();
      } catch (_) {}
      return '';
    }
    return entry.value;
  }

  String putFile(String key, String value, [int saveTimeSeconds = 0]) {
    _checkValue(value);
    final path = filePathFor(key);
    if (path == null) {
      return _putEnvelope(
        '$_fileFallbackPrefix$key',
        'file:$key',
        value,
        saveTimeSeconds,
      );
    }
    return _putFileAt(path, 'file:$key', value, saveTimeSeconds);
  }

  String _putFileAt(
    String path,
    String journalSlot,
    String value,
    int saveTimeSeconds,
  ) {
    _checkValue(value);
    final file = File(path);
    String? previous;
    try {
      previous = file.existsSync() ? file.readAsStringSync() : null;
    } catch (_) {
      previous = null;
    }
    _record(journalSlot, () {
      try {
        if (previous == null) {
          if (file.existsSync()) file.deleteSync();
        } else {
          file.parent.createSync(recursive: true);
          file.writeAsStringSync(previous);
        }
      } catch (_) {}
    });
    if (value.isEmpty) {
      try {
        if (file.existsSync()) file.deleteSync();
      } catch (_) {}
      return value;
    }
    file.parent.createSync(recursive: true);
    // Write-then-rename so a crash mid-write cannot leave a torn
    // envelope behind.
    final tmp = File('$path.tmp');
    tmp.writeAsStringSync(
      _encode(_CacheEntry(value, _expiry(saveTimeSeconds))),
      flush: true,
    );
    tmp.renameSync(path);
    return value;
  }

  void deleteFile(String key) => putFile(key, '');
}

/// Digest helpers for `java.digestHex` / `java.digestBase64Str`.
class LegadoDigest {
  LegadoDigest._();

  static crypto.Hash _hash(String algorithm) {
    final name = algorithm
        .toUpperCase()
        .replaceAll('-', '')
        .replaceAll('_', '')
        .trim();
    return switch (name) {
      'MD5' => crypto.md5,
      'SHA1' => crypto.sha1,
      'SHA224' => crypto.sha224,
      'SHA256' => crypto.sha256,
      'SHA384' => crypto.sha384,
      'SHA512' => crypto.sha512,
      _ => throw ArgumentError('Unsupported digest algorithm: $algorithm'),
    };
  }

  static List<int> digestBytes(String algorithm, List<int> data) =>
      _hash(algorithm).convert(data).bytes;

  static String digestHex(String algorithm, List<int> data) => digestBytes(
    algorithm,
    data,
  ).map((b) => b.toRadixString(16).padLeft(2, '0')).join();

  static String digestBase64(String algorithm, List<int> data) =>
      base64Encode(digestBytes(algorithm, data));

  static List<int> hmacBytes(String algorithm, List<int> data, List<int> key) {
    final name = algorithm
        .toUpperCase()
        .replaceAll('HMAC', '')
        .replaceAll('-', '')
        .replaceAll('_', '')
        .trim();
    final hash = _hash(name.isEmpty ? 'SHA256' : name);
    return crypto.Hmac(hash, key).convert(data).bytes;
  }

  static String hmacBase64(String algorithm, List<int> data, List<int> key) =>
      base64Encode(hmacBytes(algorithm, data, key));
}

/// `java.timeFormat(time[, pattern])`: Legado formats epoch millis as
/// `yyyy-MM-dd HH:mm` local time. An optional Java-style pattern is
/// honoured for the common tokens.
String legadoTimeFormat(int epochMs, [String pattern = 'yyyy-MM-dd HH:mm']) {
  final t = DateTime.fromMillisecondsSinceEpoch(epochMs);
  String two(int v) => v.toString().padLeft(2, '0');
  final tokens = <String, String>{
    'yyyy': t.year.toString().padLeft(4, '0'),
    'yy': two(t.year % 100),
    'MM': two(t.month),
    'M': '${t.month}',
    'dd': two(t.day),
    'd': '${t.day}',
    'HH': two(t.hour),
    'H': '${t.hour}',
    'hh': two(t.hour % 12 == 0 ? 12 : t.hour % 12),
    'h': '${t.hour % 12 == 0 ? 12 : t.hour % 12}',
    'mm': two(t.minute),
    'm': '${t.minute}',
    'ss': two(t.second),
    's': '${t.second}',
    'SSS': t.millisecond.toString().padLeft(3, '0'),
  };
  final keys = tokens.keys.toList()
    ..sort((a, b) => b.length.compareTo(a.length));
  final out = StringBuffer();
  var i = 0;
  while (i < pattern.length) {
    if (pattern[i] == "'") {
      final end = pattern.indexOf("'", i + 1);
      if (end > i) {
        out.write(pattern.substring(i + 1, end));
        i = end + 1;
        continue;
      }
    }
    var matched = false;
    for (final key in keys) {
      if (pattern.startsWith(key, i)) {
        out.write(tokens[key]);
        i += key.length;
        matched = true;
        break;
      }
    }
    if (!matched) {
      out.write(pattern[i]);
      i++;
    }
  }
  return out.toString();
}

/// `java.htmlFormat(str)`: Legado's HtmlFormatter — block tags become
/// line breaks, remaining markup is stripped and entities decoded,
/// leaving readable plain text with paragraph breaks.
String legadoHtmlFormat(String html) {
  var text = html;
  text = text.replaceAll(
    RegExp(
      r'<(script|style)\b[^>]*>.*?</\1>',
      caseSensitive: false,
      dotAll: true,
    ),
    '',
  );
  text = text.replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n');
  text = text.replaceAll(
    RegExp(
      r'</(p|div|li|tr|h[1-6]|blockquote|section|article|header|footer)>',
      caseSensitive: false,
    ),
    '\n',
  );
  text = text.replaceAll(RegExp(r'<[^>]+>'), '');
  text = _decodeHtmlEntities(text);
  final lines = text
      .split('\n')
      .map((line) => line.replaceAll(RegExp(r'[ \t\u3000]+'), ' ').trim())
      .toList();
  final out = <String>[];
  for (final line in lines) {
    if (line.isEmpty && (out.isEmpty || out.last.isEmpty)) continue;
    out.add(line);
  }
  while (out.isNotEmpty && out.last.isEmpty) {
    out.removeLast();
  }
  return out.join('\n');
}

String _decodeHtmlEntities(String text) {
  const named = <String, String>{
    'nbsp': ' ',
    'amp': '&',
    'lt': '<',
    'gt': '>',
    'quot': '"',
    'apos': "'",
    'mdash': '—',
    'ndash': '–',
    'hellip': '…',
    'ldquo': '“',
    'rdquo': '”',
    'lsquo': '‘',
    'rsquo': '’',
  };
  return text.replaceAllMapped(RegExp(r'&(#x[0-9a-fA-F]+|#\d+|[a-zA-Z]+);'), (
    match,
  ) {
    final body = match.group(1)!;
    if (body.startsWith('#x') || body.startsWith('#X')) {
      final code = int.tryParse(body.substring(2), radix: 16);
      return code == null ? match.group(0)! : String.fromCharCode(code);
    }
    if (body.startsWith('#')) {
      final code = int.tryParse(body.substring(1));
      return code == null ? match.group(0)! : String.fromCharCode(code);
    }
    return named[body.toLowerCase()] ?? match.group(0)!;
  });
}

/// RSA for `java.createAsymmetricCrypto("RSA", privateKey, publicKey)`
/// (Hutool AsymmetricCrypto semantics): PKCS#1 v1.5 padding, chunked
/// at `k - 11` bytes on encrypt. Keys are base64 DER (PEM wrappers
/// tolerated): SPKI or PKCS#1 for the public key, PKCS#8 or PKCS#1
/// for the private key. Encrypt-with-private / decrypt-with-public
/// (the reverse convention some sources use) is supported too.
class LegadoRsa {
  LegadoRsa._();

  static final Random _random = Random.secure();

  /// [keyType] is `PublicKey` or `PrivateKey` (Hutool KeyType names).
  /// Returns raw output bytes.
  static Uint8List crypt({
    required bool encrypt,
    required String keyType,
    required String privateKeyBase64,
    required String publicKeyBase64,
    required List<int> input,
  }) {
    final usePrivate = keyType.toLowerCase().contains('private');
    final (n, exponent) = usePrivate
        ? _parsePrivateKey(_decodeKey(privateKeyBase64, 'private'))
        : _parsePublicKey(_decodeKey(publicKeyBase64, 'public'));
    final k = (n.bitLength + 7) ~/ 8;
    if (k < 64) throw ArgumentError('RSA key too small');
    if (encrypt) {
      final maxChunk = k - 11;
      final out = BytesBuilder();
      if (input.isEmpty) {
        out.add(_cryptBlock(n, exponent, k, _pad(input, k, usePrivate)));
        return out.toBytes();
      }
      for (var offset = 0; offset < input.length; offset += maxChunk) {
        final end = min(offset + maxChunk, input.length);
        out.add(
          _cryptBlock(
            n,
            exponent,
            k,
            _pad(input.sublist(offset, end), k, usePrivate),
          ),
        );
      }
      return out.toBytes();
    }
    if (input.isEmpty || input.length % k != 0) {
      throw ArgumentError(
        'RSA ciphertext length ${input.length} is not a '
        'multiple of the $k-byte key size',
      );
    }
    final out = BytesBuilder();
    for (var offset = 0; offset < input.length; offset += k) {
      final block = _cryptBlock(
        n,
        exponent,
        k,
        input.sublist(offset, offset + k),
      );
      out.add(_unpad(block));
    }
    return out.toBytes();
  }

  static Uint8List _pad(List<int> chunk, int k, bool privateKey) {
    final psLength = k - chunk.length - 3;
    if (psLength < 8) throw ArgumentError('RSA chunk too large');
    final block = Uint8List(k);
    block[0] = 0x00;
    if (privateKey) {
      // Type 1: 00 01 FF…FF 00 M
      block[1] = 0x01;
      block.fillRange(2, 2 + psLength, 0xff);
    } else {
      // Type 2: 00 02 random-non-zero… 00 M
      block[1] = 0x02;
      for (var i = 0; i < psLength; i++) {
        var byte = 0;
        while (byte == 0) {
          byte = _random.nextInt(256);
        }
        block[2 + i] = byte;
      }
    }
    block[2 + psLength] = 0x00;
    block.setRange(3 + psLength, k, chunk);
    return block;
  }

  static Uint8List _unpad(Uint8List block) {
    if (block.length < 11 ||
        block[0] != 0x00 ||
        (block[1] != 0x01 && block[1] != 0x02)) {
      throw ArgumentError('RSA decryption padding is invalid');
    }
    var separator = -1;
    for (var i = 2; i < block.length; i++) {
      if (block[i] == 0) {
        separator = i;
        break;
      }
    }
    if (separator < 10) {
      throw ArgumentError('RSA decryption padding has no separator');
    }
    if (block[1] == 0x01) {
      for (var i = 2; i < separator; i++) {
        if (block[i] != 0xff) {
          throw ArgumentError('RSA decryption padding is invalid');
        }
      }
    }
    return Uint8List.sublistView(block, separator + 1);
  }

  static Uint8List _cryptBlock(
    BigInt n,
    BigInt exponent,
    int k,
    List<int> block,
  ) {
    var value = BigInt.zero;
    for (final byte in block) {
      value = (value << 8) | BigInt.from(byte & 0xff);
    }
    if (value >= n) throw ArgumentError('RSA block out of range');
    final result = value.modPow(exponent, n);
    final out = Uint8List(k);
    var remaining = result;
    for (var i = k - 1; i >= 0; i--) {
      out[i] = (remaining & BigInt.from(0xff)).toInt();
      remaining >>= 8;
    }
    return out;
  }

  static Uint8List _decodeKey(String key, String which) {
    final cleaned = key
        .replaceAll(RegExp(r'-----BEGIN [^-]+-----'), '')
        .replaceAll(RegExp(r'-----END [^-]+-----'), '')
        .replaceAll(RegExp(r'\s+'), '');
    if (cleaned.isEmpty) {
      throw ArgumentError('RSA $which key is empty');
    }
    try {
      return base64Decode(cleaned);
    } on FormatException {
      throw ArgumentError('RSA $which key is not valid base64 DER');
    }
  }

  // ---- minimal DER reader -------------------------------------------
  static (int, Uint8List, int) _readTlv(Uint8List der, int offset) {
    if (offset + 2 > der.length) throw ArgumentError('Truncated DER');
    final tag = der[offset];
    var length = der[offset + 1];
    var headerLength = 2;
    if (length & 0x80 != 0) {
      final count = length & 0x7f;
      if (count == 0 || count > 4 || offset + 2 + count > der.length) {
        throw ArgumentError('Invalid DER length');
      }
      length = 0;
      for (var i = 0; i < count; i++) {
        length = (length << 8) | der[offset + 2 + i];
      }
      headerLength = 2 + count;
    }
    final start = offset + headerLength;
    if (start + length > der.length) throw ArgumentError('Truncated DER');
    return (
      tag,
      Uint8List.sublistView(der, start, start + length),
      start + length,
    );
  }

  static BigInt _intValue(Uint8List der, int offset) {
    final (tag, bytes, _) = _readTlv(der, offset);
    if (tag != 0x02) throw ArgumentError('Expected DER INTEGER');
    var value = BigInt.zero;
    for (final byte in bytes) {
      value = (value << 8) | BigInt.from(byte);
    }
    return value;
  }

  static int _nextOffset(Uint8List der, int offset) => _readTlv(der, offset).$3;

  /// SPKI `SEQUENCE { algorithm, BIT STRING { SEQUENCE { n, e } } }`
  /// or bare PKCS#1 `SEQUENCE { n, e }`.
  static (BigInt, BigInt) _parsePublicKey(Uint8List der) {
    final (tag, body, _) = _readTlv(der, 0);
    if (tag != 0x30) throw ArgumentError('RSA public key format error');
    final firstTag = body.isEmpty ? -1 : body[0];
    if (firstTag == 0x02) {
      final n = _intValue(body, 0);
      final e = _intValue(body, _nextOffset(body, 0));
      return (n, e);
    }
    // SPKI: skip algorithm SEQUENCE, then BIT STRING.
    var offset = _nextOffset(body, 0);
    final (bitTag, bitString, _) = _readTlv(body, offset);
    if (bitTag != 0x03 || bitString.isEmpty) {
      throw ArgumentError('RSA public key format error');
    }
    final inner = Uint8List.sublistView(bitString, 1);
    final (innerTag, innerBody, _) = _readTlv(inner, 0);
    if (innerTag != 0x30) throw ArgumentError('RSA public key format error');
    offset = 0;
    final n = _intValue(innerBody, offset);
    final e = _intValue(innerBody, _nextOffset(innerBody, offset));
    return (n, e);
  }

  /// PKCS#8 `SEQUENCE { version, algorithm, OCTET STRING { PKCS#1 } }`
  /// or bare PKCS#1 `SEQUENCE { version, n, e, d, … }`.
  static (BigInt, BigInt) _parsePrivateKey(Uint8List der) {
    final (tag, body, _) = _readTlv(der, 0);
    if (tag != 0x30) throw ArgumentError('RSA private key format error');
    var offset = _nextOffset(body, 0); // version
    if (offset < body.length && body[offset] == 0x30) {
      // PKCS#8 algorithm SEQUENCE, then OCTET STRING wrapping PKCS#1.
      offset = _nextOffset(body, offset);
      final (octetTag, octetString, _) = _readTlv(body, offset);
      if (octetTag != 0x04) {
        throw ArgumentError('RSA private key format error');
      }
      return _parsePrivateKey(octetString);
    }
    final n = _intValue(body, offset);
    offset = _nextOffset(body, offset);
    offset = _nextOffset(body, offset); // e
    final d = _intValue(body, offset);
    return (n, d);
  }
}
