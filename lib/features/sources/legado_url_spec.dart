import 'dart:convert';

import 'package:fast_gbk/fast_gbk.dart';

/// A parsed Legado `url,{json options}` request specification.
///
/// [body] is ready to send (a `type: form` body has its field values encoded).
/// [optionsJson] keeps the original option object so a chapter locator can be
/// stored and replayed without losing POST details.
class SourceUrlSpec {
  SourceUrlSpec({
    required this.url,
    this.method = 'GET',
    this.body,
    this.headers = const <String, String>{},
    this.charset,
    this.optionsJson,
    this.timeoutMs,
    this.responseType,
  });

  final String url;
  final String method;
  final String? body;
  final Map<String, String> headers;
  final String? charset;
  final String? optionsJson;
  final int? timeoutMs;
  final String? responseType;

  String encode() => optionsJson == null ? url : '$url,$optionsJson';
}

/// Splits a Legado URL request and resolves its address against [baseUrl].
///
/// JSON options are found at the last valid `,{...}` suffix. That keeps commas
/// inside an ordinary URL query intact. Unknown options are ignored on the
/// wire, but remain round-tripped by [SourceUrlSpec.encode].
SourceUrlSpec parseLegadoUrlSpec(String raw, {required String baseUrl}) {
  final text = raw.trim();
  if (text.isEmpty) return SourceUrlSpec(url: '');
  var urlPart = text;
  String? optionsJson;
  var options = <String, dynamic>{};
  var idx = text.lastIndexOf(',{');
  while (idx >= 0) {
    final candidate = text.substring(idx + 1);
    try {
      final decoded = jsonDecode(candidate);
      if (decoded is Map) {
        options = Map<String, dynamic>.from(decoded);
        optionsJson = candidate;
        urlPart = text.substring(0, idx).trim();
        break;
      }
    } catch (_) {}
    idx = text.lastIndexOf(',{', idx - 1);
  }

  final methodText = (options['method'] ?? 'GET').toString().trim();
  final method = (methodText.isEmpty ? 'GET' : methodText).toUpperCase();
  final headers = <String, String>{};
  final rawHeaders = options['headers'];
  if (rawHeaders is Map) {
    for (final entry in rawHeaders.entries) {
      headers[entry.key.toString()] = entry.value.toString();
    }
  }

  final type = options['type']?.toString().trim();
  final responseType = type == null || type.isEmpty ? null : type;
  final hasContentType = headers.keys.any(
    (key) => key.trim().toLowerCase() == 'content-type',
  );
  if (type != null && type.isNotEmpty && !hasContentType) {
    final lowerType = type.toLowerCase();
    if (lowerType == 'json') {
      headers['Content-Type'] = 'application/json; charset=UTF-8';
    } else if (lowerType == 'form') {
      headers['Content-Type'] = 'application/x-www-form-urlencoded';
    } else if (lowerType == 'text/plain') {
      headers['Content-Type'] = 'text/plain';
    } else if (type.contains('/')) {
      headers['Content-Type'] = type;
    }
  }

  final charsetText = options['charset']?.toString().trim();
  final charset = charsetText == null || charsetText.isEmpty
      ? null
      : charsetText;
  final timeoutValue = options['timeout'];
  final parsedTimeout = timeoutValue is num
      ? timeoutValue.toInt()
      : int.tryParse((timeoutValue ?? '').toString().trim());
  final timeoutMs = parsedTimeout != null && parsedTimeout > 0
      ? parsedTimeout
      : null;
  var body = options['body']?.toString();
  if (body != null && type?.toLowerCase() == 'form') {
    body = encodeLegadoFormBody(body, charset: charset);
  }
  return SourceUrlSpec(
    url: resolveLegadoUrl(urlPart, baseUrl),
    method: method,
    body: body,
    headers: headers,
    charset: charset,
    optionsJson: optionsJson,
    timeoutMs: timeoutMs,
    responseType: responseType,
  );
}

/// Resolves [raw] against the source/page [baseUrl].
///
/// Unlike `Uri.resolve`, this also handles the source URLs users commonly
/// paste without a trailing slash: `https://site.test` + `search` should stay
/// under that origin, not replace its last path segment.
String resolveLegadoUrl(String raw, String baseUrl) {
  final value = raw.trim();
  if (value.isEmpty) return value;
  final lower = value.toLowerCase();
  if (lower.startsWith('http://') || lower.startsWith('https://')) {
    return value;
  }
  // `data:` payload URLs (`data:;base64,<payload>,{json options}` in
  // chapter locators) are absolute local payloads, never relative paths.
  if (lower.startsWith('data:')) return value;
  final base = baseUrl.trim();
  if (value.startsWith('//')) {
    final scheme = Uri.tryParse(base)?.scheme ?? 'https';
    return '$scheme:$value';
  }
  try {
    // A bare origin is a directory (`https://site.test` + `search` means
    // `/search`). For a real page URL, keep RFC 3986 semantics: `/detail/7`
    // + `../toc/7` resolves to `/toc/7`, not `/detail/toc/7`.
    final parsedBase = Uri.tryParse(base);
    final normalizedBase =
        base.endsWith('/') || (parsedBase != null && parsedBase.path.isEmpty)
        ? (base.endsWith('/') ? base : '$base/')
        : base;
    return Uri.parse(normalizedBase).resolve(value).toString();
  } catch (_) {
    return value;
  }
}

/// Encodes an `application/x-www-form-urlencoded` body without double-encoding
/// fields whose values are already percent-encoded.
///
/// Legado's `charset` applies to the form wire bytes. GBK sources therefore
/// need percent escapes of GBK bytes rather than UTF-8 ones.
String encodeLegadoFormBody(String body, {String? charset}) {
  if (body.isEmpty) return body;
  final parts = body.split('&');
  final out = <String>[];
  for (final part in parts) {
    if (part.isEmpty) continue;
    final equals = part.indexOf('=');
    final rawKey = equals < 0 ? part : part.substring(0, equals);
    final rawValue = equals < 0 ? null : part.substring(equals + 1);
    final key = _looksEncoded(rawKey)
        ? rawKey
        : _encodeFormComponent(rawKey, charset);
    if (rawValue == null) {
      out.add(key);
    } else {
      final value = _looksEncoded(rawValue)
          ? rawValue
          : _encodeFormComponent(rawValue, charset);
      out.add('$key=$value');
    }
  }
  return out.join('&');
}

bool _looksEncoded(String value) => RegExp(r'%[0-9a-fA-F]{2}').hasMatch(value);

String _encodeFormComponent(String value, String? charset) {
  final normalized = (charset ?? '').trim().toLowerCase();
  List<int> bytes;
  if (normalized.contains('gbk') ||
      normalized.contains('gb2312') ||
      normalized.contains('gb18030')) {
    try {
      bytes = gbk.encode(value);
    } catch (_) {
      bytes = utf8.encode(value);
    }
  } else if (normalized == 'latin1' ||
      normalized == 'iso-8859-1' ||
      normalized == 'iso8859-1') {
    bytes = latin1.encode(value);
  } else {
    bytes = utf8.encode(value);
  }
  final out = StringBuffer();
  for (final byte in bytes) {
    if ((byte >= 0x30 && byte <= 0x39) ||
        (byte >= 0x41 && byte <= 0x5a) ||
        (byte >= 0x61 && byte <= 0x7a) ||
        byte == 0x2d || // -
        byte == 0x2e || // .
        byte == 0x5f || // _
        byte == 0x2a) {
      out.writeCharCode(byte);
    } else if (byte == 0x20) {
      out.write('+');
    } else {
      out.write('%');
      out.write(byte.toRadixString(16).padLeft(2, '0').toUpperCase());
    }
  }
  return out.toString();
}
