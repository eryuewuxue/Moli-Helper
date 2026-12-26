import 'dart:async';
import 'dart:io';

/// Resolves a hostname to the addresses used for one outbound connection.
/// Tests can inject a deterministic resolver instead of relying on the network.
typedef SourceHostResolver = Future<List<InternetAddress>> Function(
  String host,
);

/// Opens the TCP connection to an already validated address. Tests can inject a
/// connector that forwards that address to a loopback fixture; production uses
/// [Socket.startConnect] directly.
typedef SourceConnector = Future<ConnectionTask<Socket>> Function(
  InternetAddress address,
  int port,
);

/// Raised before a socket is opened to a loopback, private or reserved target.
class SourceNetworkBlocked implements Exception {
  SourceNetworkBlocked(this.message);

  final String message;

  @override
  String toString() => message;
}

/// A source-specified HTTP proxy (Legado URL option `proxy`).
///
/// Unlike the Android system proxy — which the user configured and is
/// therefore trusted even on loopback — a proxy named by an imported
/// book source is untrusted input. Pointing it at a LAN/router/localhost
/// endpoint would make the app speak proxy protocol to internal
/// services (SSRF / port probing), so [parseSourceProxy] only accepts
/// public endpoints and [SourceNetworkGuard.connectSourceProxy]
/// re-validates the resolved addresses at connect time.
class SourceProxySpec {
  const SourceProxySpec({required this.host, required this.port});

  final String host;
  final int port;

  String get authority => host.contains(':') ? '[$host]:$port' : '$host:$port';

  @override
  String toString() => 'http://$authority';

  @override
  bool operator ==(Object other) =>
      other is SourceProxySpec && other.host == host && other.port == port;

  @override
  int get hashCode => Object.hash(host, port);
}

const Set<String> _blockedHostSuffixes = <String>{
  '.local',
  '.internal',
  '.lan',
  '.home',
  '.corp',
  '.intranet',
};

/// True for hostnames that name this device or the local network by
/// convention (`localhost`, `*.local`, single-label intranet names…)
/// regardless of what DNS would answer.
bool isLocalNetworkHostname(String host) {
  final h = host.trim().toLowerCase().replaceAll(RegExp(r'\.$'), '');
  if (h.isEmpty) return true;
  if (h == 'localhost' || h.endsWith('.localhost')) return true;
  if (!h.contains('.') && InternetAddress.tryParse(h) == null) return true;
  return _blockedHostSuffixes.any(h.endsWith);
}

/// Parses a Legado `proxy` option: `http://host:port` or bare
/// `host:port`. Throws [FormatException] with a user-facing message
/// for anything else — SOCKS proxies (Dart's HttpClient cannot speak
/// SOCKS), embedded credentials, paths, missing/invalid ports, and
/// loopback/private/reserved or local-network endpoints.
SourceProxySpec parseSourceProxy(String raw) {
  final text = raw.trim();
  if (text.isEmpty) {
    throw const FormatException('书源代理地址为空');
  }
  var rest = text;
  final schemeEnd = text.indexOf('://');
  if (schemeEnd >= 0) {
    final scheme = text.substring(0, schemeEnd).trim().toLowerCase();
    if (scheme != 'http') {
      throw FormatException('书源代理暂只支持 HTTP 代理，不支持 $scheme 代理');
    }
    rest = text.substring(schemeEnd + 3);
  }
  if (rest.contains('/') ||
      rest.contains('?') ||
      rest.contains('#') ||
      rest.contains(' ') ||
      rest.contains('\t')) {
    throw const FormatException('书源代理地址格式不正确，应为 http://主机:端口');
  }
  if (rest.contains('@')) {
    throw const FormatException('书源代理暂不支持带账号密码的代理地址');
  }
  String host;
  String portText;
  if (rest.startsWith('[')) {
    final close = rest.indexOf(']');
    if (close < 0 || close + 1 >= rest.length || rest[close + 1] != ':') {
      throw const FormatException('书源代理地址格式不正确，应为 http://主机:端口');
    }
    host = rest.substring(1, close);
    portText = rest.substring(close + 2);
  } else {
    final colon = rest.lastIndexOf(':');
    if (colon <= 0) {
      throw const FormatException('书源代理缺少端口，应为 http://主机:端口');
    }
    host = rest.substring(0, colon);
    portText = rest.substring(colon + 1);
  }
  host = host.trim().toLowerCase().replaceAll(RegExp(r'\.$'), '');
  final port = int.tryParse(portText.trim());
  if (host.isEmpty || port == null || port <= 0 || port > 65535) {
    throw const FormatException('书源代理地址格式不正确，应为 http://主机:端口');
  }
  final literal = InternetAddress.tryParse(host);
  if (literal != null) {
    if (!SourceNetworkGuard.isPublicAddress(literal)) {
      throw const FormatException('出于安全考虑，书源指定的代理不能是本机、内网或保留地址');
    }
  } else if (isLocalNetworkHostname(host)) {
    throw const FormatException('出于安全考虑，书源指定的代理不能是本机或内网地址');
  }
  return SourceProxySpec(host: host, port: port);
}

/// Destination policy for book-source HTTP requests.
///
/// The same check is installed as [HttpClient.connectionFactory], so literal
/// IPs, DNS answers, redirect targets and every retry are all checked at the
/// point a socket is actually created. Name resolution and connection happen
/// in the same operation: the socket is opened to the validated address, not
/// to a second DNS lookup of the hostname (DNS-rebinding resistant).
///
/// Some Android proxy/VPN apps (for example Clash/Mihomo with Fake-IP enabled)
/// answer DNS queries from a userspace IPv4 pool in 198.18.0.0/15 and route
/// that address through the tunnel. Such an answer is accepted only when it
/// came from resolving a hostname. IP-literal URLs still use the strict
/// [isPublicAddress] policy, so `http://198.18.0.1/` and all loopback/private
/// literals remain blocked.
class SourceNetworkGuard {
  SourceNetworkGuard({SourceHostResolver? resolver, SourceConnector? connector})
    : _resolver = resolver ?? _systemResolver,
      _connector = connector ?? Socket.startConnect;

  static Future<List<InternetAddress>> _systemResolver(String host) =>
      InternetAddress.lookup(host, type: InternetAddressType.any);

  SourceHostResolver _resolver;
  final SourceConnector _connector;

  /// Diagnostics for the most recent [connect] resolution, surfaced in
  /// Settings → 书源 → 代理状态 so a user can verify how a request was
  /// routed (TUN Fake-IP vs direct IPv4/IPv6) instead of guessing.
  String lastHost = '';
  List<InternetAddress> lastAnswers = const <InternetAddress>[];
  InternetAddress? lastChosen;

  /// Whether [address] is in the proxy Fake-IP pool (diagnostics label).
  static bool isFakeIpAddress(InternetAddress address) =>
      _isFakeIpAddress(address);

  /// Replace the resolver (used by tests that need a loopback test server).
  set resolver(SourceHostResolver value) => _resolver = value;

  static const Duration _resolveTimeout = Duration(seconds: 15);

  /// Validates the destination of a proxied request. With an HTTP proxy the
  /// socket is opened to the proxy (see [connectProxy]), so literal private
  /// destination URLs must still be rejected instead of being forwarded.
  void validateProxyTarget(Uri uri) {
    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'http' && scheme != 'https') {
      throw SourceNetworkBlocked('不支持的网址协议');
    }
    final host = uri.host;
    if (host.isEmpty) {
      throw SourceNetworkBlocked('网址缺少服务器地址');
    }
    final literal = InternetAddress.tryParse(host);
    if (literal != null && !isPublicAddress(literal)) {
      throw SourceNetworkBlocked('出于安全考虑，不能访问本机、内网或保留地址');
    }
  }

  /// Opens a socket to the system-configured HTTP proxy. The proxy endpoint
  /// is trusted because it comes from Android's system proxy settings, not
  /// from a book-source URL; the destination itself is still checked by
  /// [validateProxyTarget] before this is called.
  ///
  /// Dart's HttpClient sends absolute-form requests for http:// and performs
  /// CONNECT + TLS upgrade for https:// on the returned socket.
  Future<ConnectionTask<Socket>> connectProxy(
    String proxyHost,
    int proxyPort,
  ) async {
    if (proxyHost.trim().isEmpty || proxyPort <= 0 || proxyPort > 65535) {
      throw SourceNetworkBlocked('系统代理地址不正确');
    }
    final literal = InternetAddress.tryParse(proxyHost.trim());
    InternetAddress address;
    if (literal != null) {
      address = literal;
    } else {
      try {
        final answers = await _resolver(proxyHost.trim())
            .timeout(_resolveTimeout);
        if (answers.isEmpty) {
          throw SourceNetworkBlocked('无法解析系统代理地址');
        }
        address = answers.first;
      } on TimeoutException {
        throw SourceNetworkBlocked('解析系统代理地址超时');
      } catch (_) {
        throw SourceNetworkBlocked('无法解析系统代理地址');
      }
    }
    return _connector(address, proxyPort);
  }

  /// Opens a socket to a *source-specified* proxy. The endpoint came
  /// from an untrusted book source, so — unlike [connectProxy] — every
  /// resolved address must be public (a TUN Fake-IP answer for a
  /// hostname is accepted, as in [connect], because the tunnel then
  /// recovers the real public host). A mixed answer containing any
  /// private address is rejected outright (DNS-rebinding defence).
  Future<ConnectionTask<Socket>> connectSourceProxy(
    SourceProxySpec proxy,
  ) async {
    final literal = InternetAddress.tryParse(proxy.host);
    if (literal != null) {
      if (!isPublicAddress(literal)) {
        throw SourceNetworkBlocked('出于安全考虑，书源指定的代理不能是本机、内网或保留地址');
      }
      return _connector(literal, proxy.port);
    }
    if (isLocalNetworkHostname(proxy.host)) {
      throw SourceNetworkBlocked('出于安全考虑，书源指定的代理不能是本机或内网地址');
    }
    final List<InternetAddress> answers;
    try {
      answers = await _resolver(proxy.host).timeout(_resolveTimeout);
    } on TimeoutException {
      throw SourceNetworkBlocked('解析书源代理地址超时，请检查网络后重试');
    } catch (_) {
      throw SourceNetworkBlocked('无法解析书源代理地址，请检查网络后重试');
    }
    final target = _publicTarget(answers, hostname: true);
    if (target == null) {
      throw SourceNetworkBlocked('出于安全考虑，书源指定的代理不能是本机、内网或保留地址');
    }
    return _connector(target, proxy.port);
  }

  /// Picks a connectable public address from [answers], or null when
  /// any answer is private/reserved (mixed answers are treated as a
  /// rebinding attempt) or none is usable. Fake-IP answers only count
  /// for hostnames, never for IP literals.
  InternetAddress? _publicTarget(
    List<InternetAddress> answers, {
    required bool hostname,
  }) {
    InternetAddress? fakeIp;
    InternetAddress? publicV4;
    InternetAddress? publicV6;
    for (final address in answers) {
      if (hostname && _isFakeIpAddress(address)) {
        fakeIp ??= address;
      } else if (isPublicAddress(address)) {
        if (address.rawAddress.length == 4) {
          publicV4 ??= address;
        } else {
          publicV6 ??= address;
        }
      } else {
        return null;
      }
    }
    return fakeIp ?? publicV4 ?? publicV6;
  }

  /// Synchronous WebView navigation check: http(s) only, no
  /// local-network hostname, no non-public IP literal. Hostname DNS
  /// answers are checked separately by [validateWebViewTarget]
  /// before the initial load; the WebView resolves redirects itself,
  /// so this is the per-navigation floor, not a pinning guarantee.
  static bool isAllowedWebViewUrl(Uri uri) {
    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'http' && scheme != 'https') return false;
    final host = uri.host.trim().toLowerCase();
    if (host.isEmpty) return false;
    final literal = InternetAddress.tryParse(host);
    if (literal != null) return isPublicAddress(literal);
    return !isLocalNetworkHostname(host);
  }

  /// Pre-load validation for a WebView target: [isAllowedWebViewUrl]
  /// plus a DNS check that every answer is public (Fake-IP allowed
  /// for hostnames). Throws [SourceNetworkBlocked] otherwise.
  Future<void> validateWebViewTarget(Uri uri) async {
    if (!isAllowedWebViewUrl(uri)) {
      throw SourceNetworkBlocked('出于安全考虑，不能在内置浏览器中打开该地址');
    }
    final host = uri.host.trim().toLowerCase();
    if (InternetAddress.tryParse(host) != null) return;
    final List<InternetAddress> answers;
    try {
      answers = await _resolver(host).timeout(_resolveTimeout);
    } on TimeoutException {
      throw SourceNetworkBlocked('解析书源服务器地址超时，请检查网络后重试');
    } catch (_) {
      throw SourceNetworkBlocked('无法解析书源服务器地址，请检查网络后重试');
    }
    if (answers.isEmpty || _publicTarget(answers, hostname: true) == null) {
      throw SourceNetworkBlocked('出于安全考虑，不能访问本机、内网或保留地址');
    }
  }

  /// Opens a connection to a validated, pinned address and upgrades HTTPS on
  /// that same socket. TLS uses the original hostname for SNI/certificate
  /// validation; no additional DNS lookup is performed by [SecureSocket.secure].
  Future<ConnectionTask<Socket>> connect(Uri uri) async {
    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'http' && scheme != 'https') {
      throw SourceNetworkBlocked('不支持的网址协议');
    }
    final host = uri.host;
    if (host.isEmpty) {
      throw SourceNetworkBlocked('网址缺少服务器地址');
    }
    final port = uri.port;
    if (port <= 0 || port > 65535) {
      throw SourceNetworkBlocked('网址端口不正确');
    }

    final literal = InternetAddress.tryParse(host);
    List<InternetAddress> addresses;
    if (literal != null) {
      addresses = <InternetAddress>[literal];
    } else {
      try {
        addresses = await _resolver(host).timeout(_resolveTimeout);
      } on TimeoutException {
        throw SourceNetworkBlocked('解析书源服务器地址超时，请检查网络后重试');
      } catch (_) {
        throw SourceNetworkBlocked('无法解析书源服务器地址，请检查网络后重试');
      }
    }
    if (addresses.isEmpty) {
      throw SourceNetworkBlocked('无法解析书源服务器地址，请检查网络后重试');
    }

    // Address preference, most important first:
    // 1. A Fake-IP answer. Its presence proves the DNS answer came from a
    //    proxy/VPN (Clash/Mihomo TUN fake-ip mode): connecting to the
    //    Fake-IP is what lets the tunnel recover the domain and apply its
    //    rules. Preferring a simultaneously returned real address (the old
    //    behaviour) silently bypassed the tunnel — Clash then saw only a
    //    bare IP (or, for a real AAAA answer, traffic left over IPv6
    //    outside a v4-only TUN), so proxy-only / region-gated sites failed
    //    with 403 or timeouts while the built-in browser worked.
    // 2. A public IPv4 answer.
    // 3. A public IPv6 answer (last: many TUN setups and carriers have no
    //    working IPv6 route, and there is no per-address fallback yet).
    // The `literal == null` test is essential: an IP-literal URL never
    // qualifies for the Fake-IP exception.
    InternetAddress? fakeIpTarget;
    InternetAddress? publicV4;
    InternetAddress? publicV6;
    for (final address in addresses) {
      if (literal == null &&
          fakeIpTarget == null &&
          _isFakeIpAddress(address)) {
        fakeIpTarget = address;
      } else if (isPublicAddress(address)) {
        if (address.rawAddress.length == 4) {
          publicV4 ??= address;
        } else {
          publicV6 ??= address;
        }
      }
    }
    final target = fakeIpTarget ?? publicV4 ?? publicV6;
    lastHost = host;
    lastAnswers = List<InternetAddress>.unmodifiable(addresses);
    lastChosen = target;
    if (target == null) {
      throw SourceNetworkBlocked('出于安全考虑，不能访问本机、内网或保留地址');
    }

    final task = await _connector(target, port);
    if (scheme == 'http') return task;

    var cancelled = false;
    final secureCompleter = Completer<Socket>();
    unawaited(
      task.socket.then<void>(
        (socket) async {
          if (cancelled) {
            socket.destroy();
            return;
          }
          try {
            final secure = await SecureSocket.secure(socket, host: host);
            if (cancelled) {
              secure.destroy();
              return;
            }
            if (!secureCompleter.isCompleted) secureCompleter.complete(secure);
          } catch (error, stackTrace) {
            socket.destroy();
            if (!secureCompleter.isCompleted) {
              secureCompleter.completeError(error, stackTrace);
            }
          }
        },
        onError: (Object error, StackTrace stackTrace) {
          if (!secureCompleter.isCompleted) {
            secureCompleter.completeError(error, stackTrace);
          }
        },
      ),
    );
    return ConnectionTask.fromSocket<Socket>(secureCompleter.future, () {
      cancelled = true;
      task.cancel();
    });
  }

  /// Whether [address] is a normal, globally routable unicast destination.
  /// Everything loopback, private, link-local, multicast, documentation,
  /// benchmarking (including the 198.18.0.0/15 range used by proxy Fake-IP
  /// implementations) or otherwise reserved is rejected (fail closed).
  ///
  /// This is the strict literal/direct classification. DNS answers for a
  /// non-literal hostname may additionally use a Fake-IP address as described
  /// on [SourceNetworkGuard]; accepting that answer never changes this result.
  static bool isPublicAddress(InternetAddress address) {
    final bytes = address.rawAddress;
    if (bytes.length == 4) return !_isForbiddenV4(bytes);
    if (bytes.length == 16) return !_isForbiddenV6(bytes);
    return false;
  }

  /// The Fake-IP pool used by common proxy/VPN apps. This helper is only
  /// consulted for DNS answers of a hostname, never for an IP-literal URL or
  /// for IPv6 forms embedding the same IPv4 range.
  static bool _isFakeIpAddress(InternetAddress address) {
    final bytes = address.rawAddress;
    if (bytes.length != 4) return false;
    final value =
        (bytes[0] << 24) | (bytes[1] << 16) | (bytes[2] << 8) | bytes[3];
    return _inV4Cidr(value, 0xc6120000, 15);
  }

  static bool _inV4Cidr(int value, int network, int bits) {
    if (bits == 0) return true;
    final shift = 32 - bits;
    return (value >> shift) == (network >> shift);
  }

  static const List<List<int>> _forbiddenV4 = <List<int>>[
    <int>[0x00000000, 8], // "this network", including 0.0.0.0
    <int>[0x0a000000, 8], // 10.0.0.0/8 private
    <int>[0x64400000, 10], // 100.64.0.0/10 carrier-grade NAT
    <int>[0x7f000000, 8], // 127.0.0.0/8 loopback
    <int>[0xa9fe0000, 16], // 169.254.0.0/16 link-local
    <int>[0xac100000, 12], // 172.16.0.0/12 private
    <int>[0xc0000000, 24], // 192.0.0.0/24 IETF protocol assignments
    <int>[0xc0000200, 24], // 192.0.2.0/24 documentation
    <int>[0xc0586300, 24], // 192.88.99.0/24 deprecated 6to4 relay
    <int>[0xc0a80000, 16], // 192.168.0.0/16 private
    <int>[0xc6120000, 15], // 198.18.0.0/15 benchmarking
    <int>[0xc6336400, 24], // 198.51.100.0/24 documentation
    <int>[0xcb007100, 24], // 203.0.113.0/24 documentation
    <int>[0xe0000000, 4], // 224.0.0.0/4 multicast
    <int>[0xf0000000, 4], // 240.0.0.0/4 reserved, including broadcast
  ];

  static bool _isForbiddenV4(List<int> b) {
    if (b.length != 4) return true;
    final value = (b[0] << 24) | (b[1] << 16) | (b[2] << 8) | b[3];
    for (final cidr in _forbiddenV4) {
      if (_inV4Cidr(value, cidr[0], cidr[1])) return true;
    }
    return false;
  }

  static int _u16(List<int> b, int i) => (b[i] << 8) | b[i + 1];

  static bool _allZero(List<int> b, int start, int end) {
    for (var i = start; i < end; i++) {
      if (b[i] != 0) return false;
    }
    return true;
  }

  static bool _isForbiddenV6(List<int> b) {
    final first = _u16(b, 0);
    final second = _u16(b, 2);

    // ::/96: unspecified, loopback and deprecated IPv4-compatible addresses.
    if (_allZero(b, 0, 12)) {
      if (_allZero(b, 12, 16)) return true; // ::
      if (_u16(b, 12) == 0 && _u16(b, 14) == 1) return true; // ::1
      return _isForbiddenV4(b.sublist(12, 16)); // ::a.b.c.d
    }
    // ::ffff:0:0/96 IPv4-mapped IPv6.
    if (_allZero(b, 0, 10) && b[10] == 0xff && b[11] == 0xff) {
      return _isForbiddenV4(b.sublist(12, 16));
    }
    // ::ffff:0:0:0/96 IPv4-translatable addresses (RFC 6052) are not globally
    // routable IPv6 unicast addresses and must not reach a local translator.
    if (_allZero(b, 0, 8) &&
        b[8] == 0xff &&
        b[9] == 0xff &&
        b[10] == 0 &&
        b[11] == 0) {
      return true;
    }
    // 64:ff9b::/96 well-known NAT64 prefix: judge the embedded IPv4.
    if (first == 0x0064 && second == 0xff9b && _allZero(b, 4, 12)) {
      return _isForbiddenV4(b.sublist(12, 16));
    }
    // 64:ff9b:1::/48 local-use NAT64 is not a public unicast destination.
    if (first == 0x0064 && second == 0xff9b && _u16(b, 4) == 1) return true;

    if ((first & 0xfe00) == 0xfc00) return true; // fc00::/7 unique local
    if ((first & 0xffc0) == 0xfe80) return true; // fe80::/10 link-local
    if ((first & 0xffc0) == 0xfec0) return true; // fec0::/10 site-local
    if ((first & 0xff00) == 0xff00) return true; // ff00::/8 multicast
    if (first == 0x0100 && _allZero(b, 2, 8)) return true; // 100::/64 discard
    if (first == 0x2001 && second == 0x0db8) return true; // documentation
    if (first == 0x2001 && second == 0x0002 && _u16(b, 4) == 0) return true;
    if (first == 0x2001 && second == 0x0000) {
      // Teredo: the last 32 bits are the client IPv4 XOR 0xffffffff.
      final client = <int>[for (var i = 12; i < 16; i++) b[i] ^ 0xff];
      if (_isForbiddenV4(client)) return true;
    }
    if (first == 0x2002) {
      // 6to4 embeds the IPv4 address in bits 16..47.
      if (_isForbiddenV4(b.sublist(2, 6))) return true;
    }
    if (first == 0x3fff && (second & 0xf000) == 0) return true; // 3fff::/20
    return false;
  }
}
