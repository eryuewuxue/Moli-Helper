import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fast_gbk/fast_gbk.dart';

import 'source_cookie_jar.dart';
import 'source_network_guard.dart';

export 'source_cookie_jar.dart' show SourceCookieJar;
export 'source_network_guard.dart'
    show
        SourceConnector,
        SourceHostResolver,
        SourceNetworkBlocked,
        SourceNetworkGuard;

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
    this.headers = const <String, String>{},
  });

  /// The final URL after following redirects.
  final String url;
  final int statusCode;
  final String body;
  final Uint8List? bytes;
  final String? contentType;

  /// Final-hop response headers, lower-cased names, multi-values
  /// joined with `, ` (exposed to source JS as StrResponse.headers).
  final Map<String, String> headers;

  bool get isOk => statusCode >= 200 && statusCode < 300;
}

/// Minimal HTTP client for book sources (dart:io only — no extra package).
/// Carries source headers, a cookie jar and charset detection (UTF-8 by default,
/// GBK for legacy Chinese sites).
///
/// Every request is bounded by one overall [request] timeout and a response
/// byte cap. Redirects are followed manually so each hop is revalidated by
/// [networkGuard], cookies are stored for the hop that set them, downgrades and
/// cross-origin credential forwarding are blocked.
class SourceHttp {
  SourceHttp._();

  static const int defaultMaxResponseBytes = 8 * 1024 * 1024;
  static const int maxRedirects = 5;

  /// Reassignable for tests (for example a resolver that permits a loopback
  /// fixture server). Production uses system DNS and rejects non-public IPs.
  static SourceNetworkGuard networkGuard = SourceNetworkGuard();

  static final SourceCookieJar cookieJar = SourceCookieJar();

  static String _directProxy(Uri uri) => 'DIRECT';

  static Future<ConnectionTask<Socket>> _openConnection(
    Uri uri,
    String? proxyHost,
    int? proxyPort,
  ) => networkGuard.connect(uri);

  static final HttpClient _client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 15)
    ..idleTimeout = const Duration(seconds: 10)
    ..autoUncompress = true
    ..findProxy = _directProxy
    ..connectionFactory = _openConnection;

  static const Map<String, String> _defaultHeaders = <String, String>{
    'accept-language': 'zh-CN,zh;q=0.9,en;q=0.5',
  };

  static const Set<int> _redirectStatuses = <int>{301, 302, 303, 307, 308};

  static const Set<String> _managedRequestHeaders = <String>{
    'content-length',
    'transfer-encoding',
    'connection',
    'proxy-connection',
  };

  static const Set<String> _sensitiveHeaders = <String>{
    'authorization',
    'proxy-authorization',
    'cookie',
    'host',
  };

  static const Set<String> _entityHeaders = <String>{
    'content-type',
    'content-length',
    'transfer-encoding',
    'content-encoding',
  };

  static Map<String, String> _withoutHeaders(
    Map<String, String> headers,
    Set<String> names,
  ) {
    return <String, String>{
      for (final entry in headers.entries)
        if (!names.contains(entry.key.toLowerCase())) entry.key: entry.value,
    };
  }

  static String _origin(Uri uri) =>
      '${uri.scheme.toLowerCase()}://${uri.host.toLowerCase()}:${uri.port}';

  static Duration _remaining(Stopwatch watch, Duration total) {
    final left = total - watch.elapsed;
    if (left <= Duration.zero) {
      throw TimeoutException('book source request exceeded its total deadline');
    }
    return left;
  }

  static String _decode(List<int> bytes, String? contentType) {
    var charset = '';
    if (contentType != null) {
      final m = RegExp(
        "charset\\s*=\\s*[\"']?([\\w-]+)",
        caseSensitive: false,
      ).firstMatch(contentType);
      charset = (m?.group(1) ?? '').toLowerCase();
    }
    if (charset.contains('gbk') ||
        charset.contains('gb2312') ||
        charset.contains('gb18030')) {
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

  /// Reads a response body against one fixed deadline and a hard byte cap.
  /// Unlike `Stream.timeout`, the timer is not reset by each arriving chunk.
  static Future<Uint8List> _readBody(
    HttpClientResponse response,
    Duration limit,
    int maxBytes,
  ) {
    final completer = Completer<Uint8List>();
    final builder = BytesBuilder(copy: false);
    late final StreamSubscription<List<int>> subscription;
    Timer? timer;
    var settled = false;

    void fail(Object error, [StackTrace? stackTrace]) {
      if (settled) return;
      settled = true;
      timer?.cancel();
      unawaited(subscription.cancel());
      if (!completer.isCompleted) completer.completeError(error, stackTrace);
    }

    timer = Timer(limit, () {
      fail(
        TimeoutException('book source response exceeded its overall deadline'),
      );
    });
    subscription = response.listen(
      (chunk) {
        if (settled) return;
        if (builder.length + chunk.length > maxBytes) {
          fail(SourceHttpException('书源响应内容过大（上限 $maxBytes 字节）'));
          return;
        }
        builder.add(chunk);
      },
      onError: (Object error, StackTrace stackTrace) => fail(error, stackTrace),
      onDone: () {
        if (settled) return;
        settled = true;
        timer?.cancel();
        completer.complete(builder.takeBytes());
      },
      cancelOnError: true,
    );
    return completer.future;
  }

  /// Sends one request. [headers] come from the source's `header` JSON.
  ///
  /// [timeout] is the total budget for DNS, connect, TLS, redirects and reading
  /// the whole body. [maxBytes] bounds the decoded body of every response hop.
  static Future<SourceHttpResult> request(
    String url, {
    String method = 'GET',
    String? body,
    Map<String, String> headers = const <String, String>{},
    String? charset,
    Duration timeout = const Duration(seconds: 25),
    int maxBytes = defaultMaxResponseBytes,
    bool allowErrorStatus = false,
    bool useCookieJar = true,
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
    if (maxBytes <= 0) {
      throw ArgumentError.value(maxBytes, 'maxBytes', 'must be positive');
    }
    final watch = Stopwatch()..start();
    var currentUri = uri;
    var currentMethod = method.toUpperCase();
    String? currentBody = body;
    var carriedHeaders = Map<String, String>.from(headers);
    var redirects = 0;
    try {
      while (true) {
        final encodedBody = currentBody == null
            ? null
            : _encodeBody(currentBody, charset);
        final h = <String, String>{..._defaultHeaders};
        String? explicitCookie;
        carriedHeaders.forEach((key, value) {
          final lower = key.toLowerCase();
          if (_managedRequestHeaders.contains(lower)) return;
          if (lower == 'cookie') {
            explicitCookie = value;
            return;
          }
          h[key] = value;
        });
        final jarCookie = useCookieJar ? cookieJar.headerFor(currentUri) : '';
        final cookieParts = <String>[
          if (explicitCookie != null && explicitCookie!.trim().isNotEmpty)
            explicitCookie!.trim(),
          if (jarCookie.isNotEmpty) jarCookie,
        ];
        if (cookieParts.isNotEmpty) h['cookie'] = cookieParts.join('; ');

        final req = await _client
            .openUrl(currentMethod, currentUri)
            .timeout(_remaining(watch, timeout));
        req.followRedirects = false;
        req.maxRedirects = 0;
        h.forEach((key, value) => req.headers.set(key, value));
        if (encodedBody != null) {
          req.headers.contentLength = encodedBody.length;
          req.add(encodedBody);
        }
        HttpClientResponse res;
        try {
          res = await req.close().timeout(_remaining(watch, timeout));
        } on TimeoutException {
          // Do not leave a timed-out request holding a socket or continuing to
          // download in the background.
          req.abort();
          rethrow;
        }

        // Store cookies for the URI that actually produced this response, before
        // following any redirect (a redirect response may set cookies too).
        final setCookies = res.headers['set-cookie'];
        if (useCookieJar && setCookies != null && setCookies.isNotEmpty) {
          cookieJar.store(currentUri, setCookies);
        }
        final bytes = await _readBody(
          res,
          _remaining(watch, timeout),
          maxBytes,
        );
        final status = res.statusCode;
        final location = res.headers.value(HttpHeaders.locationHeader);

        if (_redirectStatuses.contains(status) && location != null) {
          if (redirects >= maxRedirects) {
            throw SourceHttpException('网页重定向次数过多');
          }
          Uri next;
          try {
            next = currentUri.resolve(location.trim());
          } catch (_) {
            throw SourceHttpException('网页重定向地址格式不正确');
          }
          if (next.scheme != 'http' && next.scheme != 'https') {
            throw SourceHttpException('出于安全考虑，不跟随到不支持的网址协议');
          }
          if (currentUri.scheme == 'https' && next.scheme == 'http') {
            throw SourceHttpException('出于安全考虑，不跟随 HTTPS 到 HTTP 的重定向');
          }
          if (_origin(currentUri) != _origin(next)) {
            // Never forward credentials to a different scheme/host/port.
            carriedHeaders = _withoutHeaders(carriedHeaders, _sensitiveHeaders);
          }
          final switchToGet =
              (status == 303 && currentMethod != 'HEAD') ||
              ((status == 301 || status == 302) && currentMethod == 'POST');
          if (switchToGet) {
            currentMethod = 'GET';
            currentBody = null;
            carriedHeaders = _withoutHeaders(carriedHeaders, _entityHeaders);
          }
          currentUri = next;
          redirects++;
          continue;
        }

        if ((status < 200 || status >= 300) && !allowErrorStatus) {
          throw SourceHttpException('书源接口返回 $status');
        }
        final contentType = res.headers.value(HttpHeaders.contentTypeHeader);
        final text = _decode(bytes, contentType);
        final responseHeaders = <String, String>{};
        res.headers.forEach((name, values) {
          responseHeaders[name.toLowerCase()] = values.join(', ');
        });
        return SourceHttpResult(
          url: currentUri.toString(),
          statusCode: status,
          body: text,
          bytes: bytes,
          contentType: contentType,
          headers: responseHeaders,
        );
      }
    } on SourceHttpException {
      rethrow;
    } on SourceNetworkBlocked catch (e) {
      throw SourceHttpException(e.message);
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
  }) => request(
    url,
    method: 'POST',
    body: body,
    headers: headers,
    charset: charset,
  );

  /// Downloads a remote book source document (URL, raw JSON or pasted text).
  static Future<String> fetchText(String url) async {
    final res = await request(
      url,
      headers: const <String, String>{'accept': '*/*'},
    );
    final text = res.body.trim();
    if (text.isEmpty) throw SourceHttpException('链接返回了空内容');
    return text;
  }
}
