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
