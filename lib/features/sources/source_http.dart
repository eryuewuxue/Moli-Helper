import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fast_gbk/fast_gbk.dart';

import 'manual_proxy_config.dart';
import 'socks5.dart';
import 'source_cookie_jar.dart';
import 'source_network_guard.dart';

export 'source_cookie_jar.dart' show SourceCookieJar;
export 'source_network_guard.dart'
    show
        SourceConnector,
        SourceHostResolver,
        SourceNetworkBlocked,
        SourceNetworkGuard,
        SourceProxySpec,
        parseSourceProxy;

/// Raised for any transport-level failure (DNS, timeout, TLS, HTTP status).
class SourceHttpException implements Exception {
  SourceHttpException(this.message, {this.retryable = true});
  final String message;

  /// Whether the Legado `retry` option may re-issue the request.
  /// Deterministic failures (blocked destination, malformed URL,
  /// oversized body, redirect loop) never become retryable.
  final bool retryable;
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
    this.headerValues = const <String, List<String>>{},
    this.reasonPhrase = '',
    this.elapsedMilliseconds = 0,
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

  /// Final-hop response headers with every value preserved. Unlike [headers],
  /// this can represent repeated `set-cookie` / `link` fields faithfully.
  final Map<String, List<String>> headerValues;

  /// HTTP reason phrase from the final status line (may be empty for HTTP/2).
  final String reasonPhrase;

  /// Wall time for this complete request, including redirect hops and body read.
  final int elapsedMilliseconds;

  /// Alias for [bytes], the raw final-hop entity bytes before decoding.
  Uint8List? get rawBytes => bytes;

  /// Lower-case hexadecimal representation of [bytes], independent of [body].
  String get hexBody {
    final data = bytes;
    if (data == null) return '';
    final out = StringBuffer();
    for (final byte in data) {
      out.write(byte.toRadixString(16).padLeft(2, '0'));
    }
    return out.toString();
  }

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

  /// System HTTP proxy discovered from Android (see SourceSystemProxy).
  /// WebView honours the system proxy automatically; book sources must be
  /// told explicitly, otherwise a proxy-only site works in the built-in
  /// browser while every source request goes direct and fails.
  static ({String host, int port})? proxyOverride;

  /// Android's `http.nonProxyHosts` patterns, separated by `|`.
  static String proxyNonProxyHosts = '';

  /// Registered by SourceSystemProxy: re-reads the Android system proxy
  /// (throttled there) before each request, so toggling a proxy app or
  /// switching nodes after Moli started takes effect without a restart.
  /// Kept as a callback to avoid a source_http <-> source_proxy cycle.
  static Future<void> Function()? proxyRefresher;

  /// App 内手动代理（批次5）。优先级：书源自带 proxy（单请求）＞
  /// 手动设置 ＞ 系统代理 ＞ 直连。默认跟随系统 = 原有行为。
  static ManualProxyConfig manualProxy = const ManualProxyConfig();

  /// Installs the manual proxy config and swaps the pooled client so
  /// idle keep-alive connections cannot keep the old routing.
  static void setManualProxy(ManualProxyConfig config) {
    if (config == manualProxy) return;
    manualProxy = config;
    final old = _client;
    _client = _newClient();
    old.close();
  }

  /// Human-readable effective routing for Settings diagnostics.
  static String get proxyDescription {
    final manual = manualProxy;
    if (manual.isManual) return manual.description;
    if (manual.isDirect) return manual.description;
    final proxy = proxyOverride;
    if (proxy == null) return '直连（无系统 HTTP 代理）';
    final host = proxy.host.contains(':') ? '[${proxy.host}]' : proxy.host;
    return '系统代理 $host:${proxy.port}';
  }

  /// Installs a new system proxy. When it actually changes, the pooled
  /// [HttpClient] is replaced: idle keep-alive connections were opened
  /// under the old routing and would otherwise keep bypassing (or keep
  /// using) a proxy for up to [HttpClient.idleTimeout] after a toggle.
  static void setProxy(
    ({String host, int port})? proxy, {
    String nonProxyHosts = '',
  }) {
    final changed =
        proxy != proxyOverride || nonProxyHosts != proxyNonProxyHosts;
    proxyOverride = proxy;
    proxyNonProxyHosts = nonProxyHosts;
    if (changed) {
      final old = _client;
      _client = _newClient();
      old.close();
    }
  }

  /// Recent request routing lines for Settings diagnostics (newest last,
  /// capped). Each line names the host, how it was routed (system proxy /
  /// TUN Fake-IP / direct IP) and the outcome, so "没走代理" is checkable.
  static final List<String> recentRoutes = <String>[];

  static void _recordRoute(String line) {
    recentRoutes.add(line);
    if (recentRoutes.length > 8) {
      recentRoutes.removeRange(0, recentRoutes.length - 8);
    }
  }

  static String _routeLabel(Uri uri, [SourceProxySpec? sourceProxy]) {
    if (sourceProxy != null) return '书源代理 ${sourceProxy.authority}';
    if (manualProxy.isManual && !manualProxy.bypasses(uri)) {
      return proxyDescription;
    }
    if (_findProxy(uri) != 'DIRECT') return proxyDescription;
    final guard = networkGuard;
    final chosen = guard.lastChosen;
    if (guard.lastHost == uri.host && chosen != null) {
      if (SourceNetworkGuard.isFakeIpAddress(chosen)) {
        return 'VPN/TUN Fake-IP ${chosen.address}';
      }
      return '直连 ${chosen.address}';
    }
    return '直连';
  }

  static String _findProxy(Uri uri) {
    final manual = manualProxy;
    if (manual.isDirect) return 'DIRECT';
    if (manual.isManual) {
      if (manual.bypasses(uri)) return 'DIRECT';
      // SOCKS5 is tunnelled in _openConnection; HttpClient must not
      // also try to speak HTTP-proxy protocol to it.
      if (manual.type == ManualProxyType.socks5) return 'DIRECT';
      return 'PROXY ${manual.authority}';
    }
    final proxy = proxyOverride;
    if (proxy == null) return 'DIRECT';
    final host = uri.host.toLowerCase();
    for (final raw in proxyNonProxyHosts.split('|')) {
      final pattern = raw.trim().toLowerCase();
      if (pattern.isEmpty) continue;
      if (pattern == host) return 'DIRECT';
      if (pattern.startsWith('*.') && host.endsWith(pattern.substring(1))) {
        return 'DIRECT';
      }
    }
    final proxyHost = proxy.host.contains(':') ? '[${proxy.host}]' : proxy.host;
    return 'PROXY $proxyHost:${proxy.port}';
  }

  static Future<ConnectionTask<Socket>> _openConnection(
    Uri uri,
    String? proxyHost,
    int? proxyPort,
  ) {
    final manual = manualProxy;
    if (manual.isManual &&
        manual.type == ManualProxyType.socks5 &&
        !manual.bypasses(uri)) {
      networkGuard.validateProxyTarget(uri);
      return _socks5Task(uri, manual);
    }
    if (proxyHost != null && proxyPort != null) {
      networkGuard.validateProxyTarget(uri);
      // System and manual HTTP proxies are user-configured, hence
      // trusted endpoints (loopback/LAN allowed, e.g. Clash on
      // 127.0.0.1:7890); the destination is validated above.
      return networkGuard.connectProxy(proxyHost, proxyPort);
    }
    return networkGuard.connect(uri);
  }

  /// SOCKS5 tunnel + (for https) TLS upgrade on the tunnelled
  /// socket, mirroring SourceNetworkGuard.connect's contract:
  /// connectionFactory returns a socket ready for HTTP bytes.
  static Future<ConnectionTask<Socket>> _socks5Task(
    Uri uri,
    ManualProxyConfig manual,
  ) async {
    var cancelled = false;
    final completer = Completer<Socket>();
    unawaited(() async {
      Socket? tunnel;
      try {
        tunnel = await socks5Connect(
          proxyHost: manual.host,
          proxyPort: manual.port,
          targetHost: uri.host,
          targetPort: uri.port,
          username: manual.username,
          password: manual.password,
        );
        if (cancelled) {
          tunnel.destroy();
          return;
        }
        final Socket ready = uri.scheme == 'https'
            ? await SecureSocket.secure(tunnel, host: uri.host)
            : tunnel;
        if (cancelled) {
          ready.destroy();
          return;
        }
        if (!completer.isCompleted) completer.complete(ready);
      } catch (error, stackTrace) {
        tunnel?.destroy();
        if (!completer.isCompleted) {
          completer.completeError(error, stackTrace);
        }
      }
    }());
    return ConnectionTask.fromSocket<Socket>(completer.future, () {
      cancelled = true;
    });
  }

  static HttpClient _newClient() => HttpClient()
    ..connectionTimeout = const Duration(seconds: 60)
    ..idleTimeout = const Duration(seconds: 180)
    ..autoUncompress = true
    ..findProxy = _findProxy
    ..connectionFactory = _openConnection;

  /// One-off client for a source-specified proxy (Legado `proxy`
  /// option). It replaces system-proxy routing for this request only
  /// and is closed by [request] afterwards; the destination is still
  /// validated and the proxy endpoint itself is re-validated as a
  /// public address at connect time (untrusted input, anti-SSRF).
  static HttpClient _newSourceProxyClient(SourceProxySpec proxy) {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 60)
      ..idleTimeout = const Duration(seconds: 180)
      ..autoUncompress = true;
    client.findProxy = (_) => 'PROXY ${proxy.authority}';
    client.connectionFactory = (uri, proxyHost, proxyPort) {
      networkGuard.validateProxyTarget(uri);
      return networkGuard.connectSourceProxy(proxy);
    };
    return client;
  }

  static HttpClient _client = _newClient();

  static const Map<String, String> _defaultHeaders = <String, String>{
    'accept-language': 'zh-CN,zh;q=0.9,en;q=0.5',
  };

  static const Set<int> _redirectStatuses = <int>{301, 302, 303, 307, 308};

  static const Set<String> _managedRequestHeaders = <String>{
    'content-length',
    'transfer-encoding',
    'connection',
    'proxy-connection',
    // Never forwarded: source-specified proxies take no credentials
    // (see parseSourceProxy), and the system proxy must not receive a
    // credential a book source invented for some other endpoint.
    'proxy-authorization',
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

  static const Set<String> _browserOnlyHeaders = <String>{
    'user-agent',
    'sec-fetch-mode',
    'sec-fetch-dest',
    'sec-fetch-site',
    'sec-fetch-user',
    'sec-ch-ua',
    'sec-ch-ua-mobile',
    'sec-ch-ua-platform',
    'upgrade-insecure-requests',
  };

  static bool _isBrowserUa(String? value) {
    if (value == null) return false;
    final ua = value.toLowerCase();
    return ua.contains('mozilla/') &&
        (ua.contains('chrome/') ||
            ua.contains('safari/') ||
            ua.contains('firefox/') ||
            ua.contains('edg/'));
  }

  static Duration _remaining(Stopwatch watch, Duration total) {
    final left = total - watch.elapsed;
    if (left <= Duration.zero) {
      throw TimeoutException('book source request exceeded its total deadline');
    }
    return left;
  }

  static final RegExp _charsetParameter = RegExp(
    "charset\\s*=\\s*[\"']?\\s*([a-zA-Z0-9._:-]+)",
    caseSensitive: false,
  );

  static final RegExp _xmlDeclaredCharset = RegExp(
    "<\\?xml\\b[^>]*?encoding\\s*=\\s*[\"']\\s*([a-zA-Z0-9._:-]+)",
    caseSensitive: false,
    dotAll: true,
  );

  static final RegExp _metaDeclaredCharset = RegExp(
    "<meta\\b[^>]*?charset\\s*=\\s*[\"']?\\s*([a-zA-Z0-9._:-]+)",
    caseSensitive: false,
    dotAll: true,
  );

  /// Maps common IANA and legacy labels to the codecs implemented by
  /// `dart:convert` plus `fast_gbk`. Big5/Shift_JIS etc. deliberately stay
  /// unresolved instead of being passed to the wrong decoder.
  static String _canonicalCharset(String? label) {
    var value = (label ?? '').trim().toLowerCase();
    if (value.length >= 2 &&
        ((value.startsWith('"') && value.endsWith('"')) ||
            (value.startsWith("'") && value.endsWith("'")))) {
      value = value.substring(1, value.length - 1).trim();
    }
    switch (value) {
      case 'utf8':
      case 'utf-8':
      case 'utf_8':
        return 'utf-8';
      case 'gbk':
      case 'x-gbk':
      case 'gb2312':
      case 'gb_2312-80':
      case 'gb18030':
      case 'gbk18030':
      case 'cp936':
      case 'ms936':
      case 'windows-936':
        // fast_gbk covers the GBK repertoire; GB18030-only four-byte
        // sequences are not representable and will take the fallback path.
        return 'gbk';
      case 'latin1':
      case 'latin-1':
      case 'iso-8859-1':
      case 'iso8859-1':
      case 'iso_8859-1':
        return 'latin1';
      case 'ascii':
      case 'us-ascii':
      case 'ansi_x3.4-1968':
        return 'ascii';
      case 'utf-16':
      case 'utf16':
        return 'utf-16';
      case 'utf-16le':
      case 'utf16le':
        return 'utf-16le';
      case 'utf-16be':
      case 'utf16be':
        return 'utf-16be';
      default:
        return '';
    }
  }

  static String? _bomCharset(List<int> bytes) {
    if (bytes.length >= 3 &&
        bytes[0] == 0xef &&
        bytes[1] == 0xbb &&
        bytes[2] == 0xbf) {
      return 'utf-8';
    }
    if (bytes.length >= 2 && bytes[0] == 0xff && bytes[1] == 0xfe) {
      return 'utf-16le';
    }
    if (bytes.length >= 2 && bytes[0] == 0xfe && bytes[1] == 0xff) {
      return 'utf-16be';
    }
    return null;
  }

  /// Finds a charset in an XML prolog or HTML meta tag near the start of the
  /// document. Only ASCII-compatible leading bytes are needed for attribute
  /// names; character-set names themselves are ASCII, hence latin1 is a safe
  /// byte-preserving view even for a GBK or UTF-16 (BOM) document.
  static String _sniffHeaderCharset(List<int> bytes) {
    final end = bytes.length < 8192 ? bytes.length : 8192;
    final head = latin1.decode(bytes.sublist(0, end));
    final xml = _xmlDeclaredCharset.firstMatch(head);
    final meta = _metaDeclaredCharset.firstMatch(head);
    if (xml != null && meta != null) {
      return xml.start <= meta.start ? xml.group(1) ?? '' : meta.group(1) ?? '';
    }
    return xml?.group(1) ?? meta?.group(1) ?? '';
  }

  static String _decodeUtf16(
    List<int> bytes, {
    required bool littleEndian,
    required bool hasBom,
  }) {
    var offset = hasBom ? 2 : 0;
    final units = <int>[];
    while (offset + 1 < bytes.length) {
      final a = bytes[offset];
      final b = bytes[offset + 1];
      units.add(littleEndian ? a | (b << 8) : (a << 8) | b);
      offset += 2;
    }
    return String.fromCharCodes(units);
  }

  static String? _tryDecode(List<int> bytes, String charset) {
    try {
      switch (charset) {
        case 'utf-8':
          var start = 0;
          if (bytes.length >= 3 &&
              bytes[0] == 0xef &&
              bytes[1] == 0xbb &&
              bytes[2] == 0xbf) {
            start = 3;
          }
          return utf8.decode(bytes.sublist(start));
        case 'gbk':
          return gbk.decode(bytes);
        case 'latin1':
          return latin1.decode(bytes);
        case 'ascii':
          try {
            return ascii.decode(bytes);
          } on FormatException {
            return null;
          }
        case 'utf-16le':
          final bom = bytes.length >= 2 && bytes[0] == 0xff && bytes[1] == 0xfe;
          return _decodeUtf16(bytes, littleEndian: true, hasBom: bom);
        case 'utf-16be':
          final bom = bytes.length >= 2 && bytes[0] == 0xfe && bytes[1] == 0xff;
          return _decodeUtf16(bytes, littleEndian: false, hasBom: bom);
        case 'utf-16':
          if (bytes.length >= 2 && bytes[0] == 0xff && bytes[1] == 0xfe) {
            return _decodeUtf16(bytes, littleEndian: true, hasBom: true);
          }
          if (bytes.length >= 2 && bytes[0] == 0xfe && bytes[1] == 0xff) {
            return _decodeUtf16(bytes, littleEndian: false, hasBom: true);
          }
          return _decodeUtf16(bytes, littleEndian: false, hasBom: false);
      }
    } catch (_) {
      return null;
    }
    return null;
  }

  /// Decodes a response body. Order: byte-order mark, `Content-Type` charset,
  /// XML prolog / HTML meta charset, then strict UTF-8 → GBK → lossy UTF-8.
  static String _decode(List<int> bytes, String? contentType) {
    final headerLabel = contentType == null
        ? ''
        : _charsetParameter.firstMatch(contentType)?.group(1) ?? '';
    var canonical = _bomCharset(bytes);
    if (canonical == null && headerLabel.isNotEmpty) {
      canonical = _canonicalCharset(headerLabel);
    }
    if (canonical == null || canonical.isEmpty) {
      final sniffed = _sniffHeaderCharset(bytes);
      if (sniffed.isNotEmpty) canonical = _canonicalCharset(sniffed);
    }
    if (canonical != null && canonical.isNotEmpty) {
      final decoded = _tryDecode(bytes, canonical);
      if (decoded != null) return decoded;
    }
    final utf = _tryDecode(bytes, 'utf-8');
    if (utf != null) return utf;
    final gb = _tryDecode(bytes, 'gbk');
    if (gb != null) return gb;
    return utf8.decode(bytes, allowMalformed: true);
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
          fail(
            SourceHttpException('书源响应内容过大（上限 $maxBytes 字节）', retryable: false),
          );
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
  ///
  /// [charset] controls the byte encoding of a textual request body (and is
  /// used by [encodeUrlQuery]/[encodeForm] for URL/form parameters). It never
  /// forces the response decoder: response encoding comes from the server
  /// headers and the BOM/meta sniff in [_decode]. A non-null [responseType]
  /// (the Legado URL-option `type`) exposes the raw bytes as lowercase hex in
  /// [SourceHttpResult.body], matching `AnalyzeUrl.getStrResponseAwait`.
  ///
  /// A non-null [proxy] (Legado URL option `proxy`, already validated by
  /// [parseSourceProxy]) routes this request through that HTTP proxy
  /// instead of the system proxy/direct routing.
  static Future<SourceHttpResult> request(
    String url, {
    String method = 'GET',
    String? body,
    Map<String, String> headers = const <String, String>{},
    String? charset,
    String? responseType,
    Duration timeout = const Duration(seconds: 300),
    int maxBytes = defaultMaxResponseBytes,
    bool allowErrorStatus = false,
    bool useCookieJar = true,
    SourceProxySpec? proxy,
    bool omitUserAgent = false,
  }) async {
    Uri uri;
    try {
      uri = Uri.parse(url);
    } catch (_) {
      throw SourceHttpException('网址格式不正确：$url', retryable: false);
    }
    if (uri.scheme != 'http' && uri.scheme != 'https') {
      throw SourceHttpException('不支持的网址：$url', retryable: false);
    }
    if (maxBytes <= 0) {
      throw ArgumentError.value(maxBytes, 'maxBytes', 'must be positive');
    }
    // Pick up proxy toggles/node switches since startup (throttled in
    // SourceSystemProxy; a failure there keeps the previous routing).
    if (proxy == null && manualProxy.mode == ManualProxyMode.system) {
      try {
        await proxyRefresher?.call();
      } catch (_) {}
    }
    final watch = Stopwatch()..start();
    var currentUri = uri;
    var currentMethod = method.toUpperCase();
    String? currentBody = body;
    var carriedHeaders = Map<String, String>.from(headers);
    var redirects = 0;
    // Origins that already had one 403 recovery attempt during this request;
    // one attempt per origin so a genuinely forbidden page never loops.
    final forbiddenRecoveryOrigins = <String>{};
    final client = proxy == null ? _client : _newSourceProxyClient(proxy);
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
        if (encodedBody != null &&
            !h.keys.any((key) => key.toLowerCase() == 'content-type')) {
          // OkHttp's postForm default. Structured JSON/XML bodies set their
          // own content type in the URL option parser.
          h['Content-Type'] = 'application/x-www-form-urlencoded';
        }
        final jarCookie = useCookieJar ? cookieJar.headerFor(currentUri) : '';
        final cookieParts = <String>[
          if (explicitCookie != null && explicitCookie!.trim().isNotEmpty)
            explicitCookie!.trim(),
          if (jarCookie.isNotEmpty) jarCookie,
        ];
        if (cookieParts.isNotEmpty) h['cookie'] = cookieParts.join('; ');

        final req = await client
            .openUrl(currentMethod, currentUri)
            .timeout(_remaining(watch, timeout));
        req.followRedirects = false;
        req.maxRedirects = 0;
        h.forEach((key, value) => req.headers.set(key, value));
        if (omitUserAgent) {
          // Legado Max `#requestWithoutUA` import links: send no
          // User-Agent at all. HttpClient pre-seeds its Dart UA on
          // every request, so removing the header after the fact
          // (rather than merely not setting one) is what actually
          // keeps it off the wire, on every redirect hop.
          req.headers.removeAll(HttpHeaders.userAgentHeader);
        }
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
            throw SourceHttpException('网页重定向次数过多', retryable: false);
          }
          Uri next;
          try {
            next = currentUri.resolve(location.trim());
          } catch (_) {
            throw SourceHttpException('网页重定向地址格式不正确', retryable: false);
          }
          if (next.scheme != 'http' && next.scheme != 'https') {
            throw SourceHttpException('出于安全考虑，不跟随到不支持的网址协议', retryable: false);
          }
          // HTTPS -> HTTP downgrade redirects are followed, matching
          // Legado/OkHttp (followSslRedirects defaults on): real sources
          // (e.g. 得间小说's TOC on dj.palmestore.com) redirect their
          // https API to a plain-http endpoint, and blocking the hop
          // empties the chapter list. Safety is preserved by the
          // cross-origin stripping below — a scheme change is an origin
          // change, so Authorization/explicit Cookie never cross the
          // downgrade, and Secure jar cookies are not sent over http —
          // plus the network guard re-checking every hop's target.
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

        // Challenge sites (e.g. 愛下's `__cn_v` WAF) answer 403 for either a
        // stale cookie or a browser User-Agent coming from a non-browser TLS
        // stack (the site's Tengine WAF blocks Chrome UA + Dart TLS, while the
        // built-in WebView passes because its TLS/JS stack is real Chromium).
        // Drop that host's cookies and retry once with a lightweight HTTP
        // client UA so the site serves its JS challenge again and
        // loginCheckJs can solve it — no manual cookie clearing required.
        if (status == 403 &&
            forbiddenRecoveryOrigins.add(_origin(currentUri))) {
          final hadCookie = useCookieJar && jarCookie.isNotEmpty;
          // Header keys keep the source's original casing ('User-Agent'
          // from the source JSON), so look the UA up case-insensitively;
          // a plain h['user-agent'] miss silently disabled this recovery
          // for every source that spells the header canonically.
          String? uaValue;
          for (final entry in h.entries) {
            if (entry.key.toLowerCase() == 'user-agent') {
              uaValue = entry.value;
              break;
            }
          }
          final browserUa = _isBrowserUa(uaValue);
          if (hadCookie || browserUa) {
            if (hadCookie) cookieJar.removeFor(currentUri);
            if (browserUa) {
              carriedHeaders = <String, String>{
                for (final entry in carriedHeaders.entries)
                  if (!_browserOnlyHeaders.contains(entry.key.toLowerCase()))
                    entry.key: entry.value,
                'User-Agent': 'okhttp/4.12.0',
              };
            }
            continue;
          }
        }

        if ((status < 200 || status >= 300) && !allowErrorStatus) {
          throw SourceHttpException(
            '书源接口返回 $status',
            retryable: status == 502 || status == 503 || status == 504,
          );
        }
        final contentType = res.headers.value(HttpHeaders.contentTypeHeader);
        final hex = responseType != null;
        final text = hex
            ? SourceHttp.hexEncode(bytes)
            : _decode(bytes, contentType);
        final responseHeaders = <String, String>{};
        final responseHeaderValues = <String, List<String>>{};
        res.headers.forEach((name, values) {
          final lower = name.toLowerCase();
          responseHeaders[name.toLowerCase()] = values.join(', ');
          responseHeaderValues[lower] = List<String>.unmodifiable(values);
        });
        _recordRoute(
          '${currentUri.host} · ${_routeLabel(currentUri, proxy)} · HTTP $status',
        );
        return SourceHttpResult(
          url: currentUri.toString(),
          statusCode: status,
          body: text,
          bytes: bytes,
          contentType: contentType,
          headers: responseHeaders,
          headerValues: responseHeaderValues,
          reasonPhrase: res.reasonPhrase,
          elapsedMilliseconds: watch.elapsedMilliseconds,
        );
      }
    } on SourceHttpException catch (e) {
      _recordRoute('${uri.host} · ${_routeLabel(uri, proxy)} · ${e.message}');
      rethrow;
    } on Socks5Exception catch (e) {
      _recordRoute('${uri.host} · ${_routeLabel(uri, proxy)} · ${e.message}');
      throw SourceHttpException(e.message);
    } on SourceNetworkBlocked catch (e) {
      _recordRoute('${uri.host} · ${_routeLabel(uri, proxy)} · ${e.message}');
      throw SourceHttpException(e.message, retryable: false);
    } on TimeoutException {
      _recordRoute('${uri.host} · ${_routeLabel(uri, proxy)} · 超时');
      throw SourceHttpException('网络请求超时，请检查网络后重试');
    } on HandshakeException {
      _recordRoute('${uri.host} · ${_routeLabel(uri, proxy)} · TLS 握手失败');
      throw SourceHttpException('无法建立安全连接，请检查网络后重试');
    } on SocketException {
      _recordRoute('${uri.host} · ${_routeLabel(uri, proxy)} · 连接失败');
      throw SourceHttpException('网络不可用或站点无法访问，请检查网络后重试');
    } on HttpException catch (e) {
      _recordRoute('${uri.host} · ${_routeLabel(uri, proxy)} · ${e.message}');
      throw SourceHttpException('网络请求失败：${e.message}');
    } catch (e) {
      _recordRoute('${uri.host} · ${_routeLabel(uri, proxy)} · 失败');
      throw SourceHttpException('网络请求失败，请稍后重试');
    } finally {
      if (proxy != null) client.close();
    }
  }

  /// Lower-case hexadecimal used by Legado's `type` URL option.
  static String hexEncode(List<int> bytes) {
    final out = StringBuffer();
    for (final byte in bytes) {
      out.write(byte.toRadixString(16).padLeft(2, '0'));
    }
    return out.toString();
  }

  static List<int>? _encodedBytes(String value, String? charset) {
    final canonical = _canonicalCharset(charset);
    try {
      switch (canonical) {
        case 'gbk':
          return gbk.encode(value);
        case 'latin1':
          return latin1.encode(value);
        case 'ascii':
          return ascii.encode(value);
        case 'utf-16le':
          return _utf16Units(value, littleEndian: true);
        case 'utf-16be':
        case 'utf-16':
          return _utf16Units(value, littleEndian: false);
        case 'utf-8':
        default:
          return null;
      }
    } catch (_) {
      return null;
    }
  }

  static List<int> _utf16Units(String value, {required bool littleEndian}) {
    final out = <int>[];
    for (final unit in value.codeUnits) {
      if (littleEndian) {
        out
          ..add(unit & 0xff)
          ..add((unit >> 8) & 0xff);
      } else {
        out
          ..add((unit >> 8) & 0xff)
          ..add(unit & 0xff);
      }
    }
    return out;
  }

  static List<int> _encodeBody(String body, String? charset) =>
      _encodedBytes(body, charset) ?? utf8.encode(body);

  static bool _isUnreservedCodeUnit(int c) {
    return (c >= 0x41 && c <= 0x5a) ||
        (c >= 0x61 && c <= 0x7a) ||
        (c >= 0x30 && c <= 0x39) ||
        c == 0x2d || // -
        c == 0x2e || // .
        c == 0x5f || // _
        c == 0x2a; // * (java.net.URLEncoder leaves '*' unescaped)
  }

  /// Percent-encodes one string with the legacy request charset. Unreserved
  /// bytes are `A-Z a-z 0-9 - . _ *`; spaces become `+` for forms and `%20`
  /// for URL queries. Unlike [Uri.encodeQueryComponent], non-UTF-8 bytes are
  /// possible, which is required for GBK/GB2312 CGI parameters.
  static String _percentEncode(
    String value,
    String? charset, {
    required bool isQuery,
  }) {
    final raw = _encodedBytes(value, charset) ?? utf8.encode(value);
    final out = StringBuffer();
    for (final byte in raw) {
      if (_isUnreservedCodeUnit(byte)) {
        out.writeCharCode(byte);
      } else if (byte == 0x20 && !isQuery) {
        out.write('+');
      } else {
        out
          ..write('%')
          ..write(byte.toRadixString(16).padLeft(2, '0').toUpperCase());
      }
    }
    return out.toString();
  }

  static bool _looksEncoded(String value) {
    for (var i = 0; i < value.length; i++) {
      final c = value.codeUnitAt(i);
      if (c == 0x25) {
        if (i + 2 >= value.length) return false;
        final hex = value.substring(i + 1, i + 3);
        if (!RegExp(r'^[0-9a-fA-F]{2}$').hasMatch(hex)) return false;
        i += 2;
        continue;
      }
      if (c > 0x7e || c <= 0x20) return false;
      if ('#<>"{}|\\^`'.contains(value[i])) return false;
      if (c == 0x5b || c == 0x5d) return false; // [ ]
    }
    return true;
  }

  static bool _looksEncodedQuery(String query) {
    if (!_looksEncoded(query)) return false;
    // '?' and ':' are legal raw query characters; the general test already
    // permits ASCII printable characters except those canonicalization escapes.
    return true;
  }

  static bool _looksEncodedFormField(String value) {
    if (value.isEmpty) return true;
    // '+' is an encoded space in a form field; '&' and '=' have already been
    // split away by [_encodeParams].
    for (var i = 0; i < value.length; i++) {
      final c = value.codeUnitAt(i);
      if (c == 0x25) {
        if (i + 2 >= value.length) return false;
        if (!RegExp(r'^[0-9a-fA-F]{2}$')
            .hasMatch(value.substring(i + 1, i + 3))) {
          return false;
        }
        i += 2;
        continue;
      }
      if (c > 0x7e || c <= 0x20) return false;
      if ('&=%#<>"{}|\\^`'.contains(value[i])) return false;
    }
    return true;
  }

  static String _encodeParams(
    String params,
    String? charset, {
    required bool isQuery,
  }) {
    if (params.isEmpty) return '';
    final cs = (charset ?? '').trim().toLowerCase();
    final isEscape = cs == 'escape';
    final label = cs.isEmpty ? null : cs;
    final canonical = isEscape
        ? ''
        : label == null
        ? 'utf-8'
        : _canonicalCharset(label);
    final selected = canonical.isEmpty ? 'utf-8' : canonical;
    final checkEncoded = cs.isEmpty;
    // AnalyzeUrl only takes the whole-query fast path when its charset is
    // non-null. "escape" deliberately maps to a null charset and encodes each
    // field separately (leaving key/value separators intact).
    if (isQuery && !isEscape && _looksEncodedQuery(params)) return params;
    final out = <String>[];
    for (final pair in params.split('&')) {
      final eq = pair.indexOf('=');
      final key = eq < 0 ? pair : pair.substring(0, eq);
      final value = eq < 0 ? null : pair.substring(eq + 1);
      String encodeField(String field) {
        if (checkEncoded && _looksEncodedFormField(field)) return field;
        if (isEscape) return _escapeEncode(field);
        return _percentEncode(field, selected, isQuery: isQuery);
      }

      final encodedKey = encodeField(key);
      out.add(value == null ? encodedKey : '$encodedKey=${encodeField(value)}');
    }
    return out.join('&');
  }

  static String _escapeEncode(String value) {
    final out = StringBuffer();
    const safe = "@*_+-./";
    // EncoderUtils.escape is JavaScript escape(): work on UTF-16 code units,
    // so astral characters become a surrogate pair of %uXXXX escapes.
    for (final unit in value.codeUnits) {
      if (unit < 0x80 &&
          ((unit >= 0x30 && unit <= 0x39) ||
              (unit >= 0x41 && unit <= 0x5a) ||
              (unit >= 0x61 && unit <= 0x7a) ||
              safe.contains(String.fromCharCode(unit)))) {
        out.writeCharCode(unit);
      } else if (unit < 0x100) {
        out.write('%${unit.toRadixString(16).padLeft(2, '0').toUpperCase()}');
      } else {
        out.write('%u${unit.toRadixString(16).padLeft(4, '0').toUpperCase()}');
      }
    }
    return out.toString();
  }

  /// Legado `AnalyzeUrl` charset-aware GET/HEAD query encoding: a URL that is
  /// already percent-encoded is left untouched; otherwise raw non-ASCII or
  /// reserved characters in the query are percent-encoded in [charset].
  static String encodeUrlQuery(String url, String? charset) {
    final hash = url.indexOf('#');
    final body = hash < 0 ? url : url.substring(0, hash);
    final fragment = hash < 0 ? '' : url.substring(hash);
    final mark = body.indexOf('?');
    if (mark < 0) return url;
    final query = body.substring(mark + 1);
    if (query.isEmpty) return url;
    final encoded = _encodeParams(query, charset, isQuery: true);
    return '${body.substring(0, mark)}?$encoded$fragment';
  }

  /// Encodes a form body (`a=1&b=空格`) using [charset]. Callers should only
  /// use this for unstructured request bodies; JSON and XML are sent as-is.
  static String encodeForm(String body, String? charset) =>
      _encodeParams(body, charset, isQuery: false);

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

  /// Legado Max import-link suffix: `https://…/sources.json
  /// #requestWithoutUA` asks for the document without any
  /// User-Agent header (some hosts serve different content, or
  /// block, based on it).
  static const String requestWithoutUaSuffix = '#requestWithoutUA';

  /// Downloads a remote book source document (URL, raw JSON or pasted text).
  static Future<String> fetchText(String url) async {
    var target = url.trim();
    var omitUserAgent = false;
    if (target.endsWith(requestWithoutUaSuffix)) {
      omitUserAgent = true;
      target = target
          .substring(0, target.length - requestWithoutUaSuffix.length)
          .trim();
    }
    final res = await request(
      target,
      headers: const <String, String>{'accept': '*/*'},
      omitUserAgent: omitUserAgent,
    );
    final text = res.body.trim();
    if (text.isEmpty) throw SourceHttpException('链接返回了空内容');
    return text;
  }
}
