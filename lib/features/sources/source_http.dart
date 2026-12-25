import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fast_gbk/fast_gbk.dart';

/// Raised for any transport-level failure (DNS, timeout, TLS, HTTP status).
class SourceHttpException implements Exception {
  SourceHttpException(this.message);
  final String message;
  @override
  String toString() => message;
}

class SourceHttpResult {
  const SourceHttpResult({
    required this.url,
    required this.statusCode,
    required this.body,
    this.bytes,
    this.contentType,
  });

  final String url;
  final int statusCode;
  final String body;
  final Uint8List? bytes;
  final String? contentType;

  bool get isOk => statusCode >= 200 && statusCode < 300;
}

/// Minimal HTTP client for book sources (dart:io only — no extra package).
/// Carries source headers, a simple in-memory cookie jar and charset
/// detection (UTF-8 by default, GBK for legacy Chinese sites).
class SourceHttp {
  SourceHttp._();

  static final HttpClient _client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 15)
    ..idleTimeout = const Duration(seconds: 10)
    ..autoUncompress = true;

  static final Map<String, String> _cookies = <String, String>{};

  static const Map<String, String> _defaultHeaders = <String, String>{
    'accept-language': 'zh-CN,zh;q=0.9,en;q=0.5',
  };

  static String _cookieFor(Uri uri) {
    final parts = <String>[];
    final host = uri.host;
    for (final entry in _cookies.entries) {
      if (host.endsWith(entry.key) || entry.key.endsWith(host)) {
        parts.add(entry.value);
      }
    }
    return parts.join('; ');
  }

  static void _storeCookies(Uri uri, HttpHeaders headers) {
    final setCookie = headers['set-cookie'];
    if (setCookie == null || setCookie.isEmpty) return;
    for (final raw in setCookie) {
      final first = raw.split(';').first.trim();
      final eq = first.indexOf('=');
      if (eq <= 0) continue;
      final name = first.substring(0, eq).trim();
      final value = first.substring(eq + 1).trim();
      final existing = _cookies[uri.host];
      final map = <String, String>{};
      if (existing != null && existing.isNotEmpty) {
        for (final pair in existing.split('; ')) {
          final i = pair.indexOf('=');
          if (i > 0) map[pair.substring(0, i)] = pair.substring(i + 1);
        }
      }
      map[name] = value;
      _cookies[uri.host] = map.entries.map((e) => '${e.key}=${e.value}').join('; ');
    }
  }

  static String _decode(List<int> bytes, String? contentType) {
    var charset = '';
    if (contentType != null) {
      final m = RegExp("charset\\s*=\\s*[\"']?([\\w-]+)", caseSensitive: false)
          .firstMatch(contentType);
      charset = (m?.group(1) ?? '').toLowerCase();
    }
    if (charset.contains('gbk') || charset.contains('gb2312') || charset.contains('gb18030')) {
      try {
        return gbk.decode(bytes);
      } catch (_) {}
    }
    try {
      return utf8.decode(bytes);
    } catch (_) {
      try {
        return gbk.decode(bytes);
      } catch (_) {
        return utf8.decode(bytes, allowMalformed: true);
      }
    }
  }

  /// Sends one request. [headers] come from the source's `header` JSON.
  static Future<SourceHttpResult> request(
    String url, {
    String method = 'GET',
    String? body,
    Map<String, String> headers = const <String, String>{},
    String? charset,
    Duration timeout = const Duration(seconds: 25),
  }) async {
    Uri uri;
    try {
      uri = Uri.parse(url);
    } catch (_) {
      throw SourceHttpException('网址格式不正确：$url');
    }
    if (uri.scheme != 'http' && uri.scheme != 'https') {
      throw SourceHttpException('不支持的网址：$url');
    }
    try {
      final req = await _client.openUrl(method.toUpperCase(), uri).timeout(timeout);
      req.followRedirects = true;
      req.maxRedirects = 5;
      final h = <String, String>{..._defaultHeaders};
      h.addAll(headers);
      final cookie = _cookieFor(uri);
      if (cookie.isNotEmpty) h['cookie'] = cookie;
      h.forEach((k, v) => req.headers.set(k, v));
      if (body != null) {
        final bytes = _encodeBody(body, charset);
        req.headers.contentLength = bytes.length;
        req.add(bytes);
      }
      final res = await req.close().timeout(timeout);
      _storeCookies(uri, res.headers);
      final builder = BytesBuilder(copy: false);
      await for (final chunk in res.timeout(timeout)) {
        builder.add(chunk);
      }
      final bytes = builder.takeBytes();
      final contentType = res.headers.value(HttpHeaders.contentTypeHeader);
      final text = _decode(bytes, contentType);
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw SourceHttpException('书源接口返回 ${res.statusCode}');
      }
      return SourceHttpResult(
        url: uri.toString(),
        statusCode: res.statusCode,
        body: text,
        bytes: bytes,
        contentType: contentType,
      );
    } on SourceHttpException {
      rethrow;
    } on TimeoutException {
      throw SourceHttpException('网络请求超时，请检查网络后重试');
    } on HandshakeException {
      throw SourceHttpException('无法建立安全连接，请检查网络后重试');
    } on SocketException {
      throw SourceHttpException('网络不可用或站点无法访问，请检查网络后重试');
    } on HttpException catch (e) {
      throw SourceHttpException('网络请求失败：${e.message}');
    } catch (e) {
      throw SourceHttpException('网络请求失败，请稍后重试');
    }
  }

  static List<int> _encodeBody(String body, String? charset) {
    final cs = (charset ?? '').toLowerCase();
    if (cs.contains('gbk') || cs.contains('gb2312')) {
      try {
        return gbk.encode(body);
      } catch (_) {}
    }
    return utf8.encode(body);
  }

  static Future<SourceHttpResult> get(
    String url, {
    Map<String, String> headers = const <String, String>{},
  }) => request(url, headers: headers);

  static Future<SourceHttpResult> post(
    String url,
    String body, {
    Map<String, String> headers = const <String, String>{},
    String? charset,
  }) => request(url, method: 'POST', body: body, headers: headers, charset: charset);

  /// Downloads a remote book source document (URL, raw JSON or pasted text).
  static Future<String> fetchText(String url) async {
    final res = await request(url, headers: const <String, String>{'accept': '*/*'});
    final text = res.body.trim();
    if (text.isEmpty) throw SourceHttpException('链接返回了空内容');
    return text;
  }
}