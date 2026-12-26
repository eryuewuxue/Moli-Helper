import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:moli_reader/features/sources/source_cookie_jar.dart';
import 'package:moli_reader/features/sources/source_http.dart';
import 'package:moli_reader/features/sources/source_network_guard.dart';

/// Assertion callback shared by the Flutter test wrapper and the standalone
/// Dart harness used during development.
typedef SecurityCheck = void Function(bool condition, String message);

class SourceSecurityCase {
  const SourceSecurityCase(this.name, this.body);

  final String name;
  final Future<void> Function(SecurityCheck check) body;
}

const String _fixturePublicIp = '93.184.216.34';
const String _fixtureHost = 'fixture.test';
const String _otherHost = 'other.test';

SourceNetworkGuard _fixtureGuard() {
  return SourceNetworkGuard(
    resolver: (host) async => <InternetAddress>[
      InternetAddress(_fixturePublicIp),
    ],
    connector: (address, port) async {
      if (address.address != _fixturePublicIp) {
        throw StateError('connector received an unexpected target: $address');
      }
      // The guard validated the public fixture address. Forward the connection
      // attempt to the local test server without weakening that validation.
      return Socket.startConnect(InternetAddress.loopbackIPv4, port);
    },
  );
}

Future<void> _withFixtureServer(
  Future<void> Function(HttpRequest request) handler,
  Future<void> Function(int port) body, {
  SourceNetworkGuard? guard,
}) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final originalGuard = SourceHttp.networkGuard;
  SourceHttp.cookieJar.clear();
  SourceHttp.networkGuard = guard ?? _fixtureGuard();
  final subscription = server.listen((request) async {
    try {
      await handler(request);
    } catch (_) {
      try {
        request.response.statusCode = HttpStatus.internalServerError;
        await request.response.close();
      } catch (_) {
        // The client may already have closed the socket (timeout/cap tests).
      }
    }
  });
  try {
    await body(server.port);
  } finally {
    SourceHttp.cookieJar.clear();
    SourceHttp.networkGuard = originalGuard;
    await subscription.cancel();
    await server.close(force: true);
  }
}

Future<void> _writeText(HttpRequest request, String text) async {
  request.response.write(text);
  await request.response.close();
}

Future<bool> _throwsBlocked(Future<Object?> Function() action) async {
  try {
    await action();
    return false;
  } on SourceNetworkBlocked {
    return true;
  }
}

String _hostOnly(HttpRequest request) =>
    (request.headers.host ?? '').split(':').first;

final List<SourceSecurityCase> sourceSecurityCases = <SourceSecurityCase>[
  SourceSecurityCase(
    'network guard classifies private, loopback and transition ranges',
    (check) async {
      for (final value in <String>[
        '1.1.1.1',
        '8.8.8.8',
        '93.184.216.34',
        '172.32.0.1',
        '2606:4700:4700::1111',
        '2001:4860:4860::8888',
        '::ffff:8.8.8.8',
        '64:ff9b::808:808',
      ]) {
        check(
          SourceNetworkGuard.isPublicAddress(InternetAddress(value)),
          '$value should be reachable',
        );
      }
      for (final value in <String>[
        '0.0.0.0',
        '0.1.2.3',
        '10.0.0.1',
        '100.64.0.1',
        '100.127.255.254',
        '127.0.0.1',
        '127.1.2.3',
        '169.254.169.254',
        '172.16.0.1',
        '172.31.255.255',
        '192.0.0.1',
        '192.0.2.1',
        '192.88.99.1',
        '192.168.1.1',
        '198.18.0.1',
        '198.19.255.255',
        '198.51.100.1',
        '203.0.113.1',
        '224.0.0.1',
        '240.0.0.1',
        '255.255.255.255',
        '::',
        '::1',
        '::7f00:1',
        '::ffff:127.0.0.1',
        '::ffff:192.168.1.1',
        '::ffff:0:7f00:1',
        '::ffff:0:808:808',
        '64:ff9b::7f00:1',
        '64:ff9b::a00:1',
        '64:ff9b:1::1',
        '100::1',
        '2001:db8::1',
        '2001::1',
        '2001:2::1',
        '2002:7f00:1::',
        'fc00::1',
        'fd12:3456::1',
        'fe80::1',
        'fec0::1',
        'ff02::1',
        '3fff::1',
      ]) {
        final address = InternetAddress(value);
        check(
          !SourceNetworkGuard.isPublicAddress(address),
          '$value should be rejected (${address.rawAddress})',
        );
      }
    },
  ),

  SourceSecurityCase(
    'network guard rejects bad DNS answers and pins the validated address',
    (check) async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      try {
        final resolvedHosts = <String>[];
        final targets = <String>[];
        final guard = SourceNetworkGuard(
          resolver: (host) async {
            resolvedHosts.add(host);
            if (host == 'mixed.test') {
              return <InternetAddress>[
                InternetAddress('10.0.0.5'),
                InternetAddress(_fixturePublicIp),
              ];
            }
            if (host == 'private.test')
              return <InternetAddress>[InternetAddress('127.0.0.1')];
            if (host == 'loopback-v6.test')
              return <InternetAddress>[InternetAddress('::1')];
            if (host == 'empty.test') return <InternetAddress>[];
            throw const SocketException('fixture DNS failure');
          },
          connector: (address, port) async {
            targets.add('${address.address}:$port');
            return Socket.startConnect(
              InternetAddress.loopbackIPv4,
              server.port,
            );
          },
        );

        final task = await guard.connect(
          Uri.parse('http://mixed.test:18080/path'),
        );
        final socket = await task.socket;
        socket.destroy();
        check(
          resolvedHosts.length == 1 && resolvedHosts.single == 'mixed.test',
          'the hostname is resolved once',
        );
        check(
          targets.length == 1 && targets.single == '$_fixturePublicIp:18080',
          'the validated public address is pinned: $targets',
        );

        check(
          await _throwsBlocked(
            () => guard.connect(Uri.parse('http://private.test:18080/')),
          ),
          'a private-only DNS answer is blocked',
        );
        check(
          await _throwsBlocked(
            () => guard.connect(Uri.parse('http://loopback-v6.test:18080/')),
          ),
          'a loopback IPv6 DNS answer is blocked',
        );
        check(
          await _throwsBlocked(
            () => guard.connect(Uri.parse('http://empty.test:18080/')),
          ),
          'an empty DNS answer is blocked',
        );
        check(
          await _throwsBlocked(
            () => guard.connect(Uri.parse('http://nxdomain.test:18080/')),
          ),
          'a DNS failure is blocked',
        );
        check(targets.length == 1, 'no rejected answer reaches the connector');
        check(
          resolvedHosts.where((h) => h == 'mixed.test').length == 1,
          'no second resolution after validation',
        );

        var literalResolverCalled = false;
        final literalGuard = SourceNetworkGuard(
          resolver: (host) async {
            literalResolverCalled = true;
            return <InternetAddress>[InternetAddress(_fixturePublicIp)];
          },
          connector: (address, port) async {
            throw StateError(
              'literal private addresses must not reach the connector',
            );
          },
        );
        check(
          await _throwsBlocked(
            () => literalGuard.connect(Uri.parse('http://127.0.0.1:18080/')),
          ),
          'IPv4 literal loopback is blocked',
        );
        check(
          await _throwsBlocked(
            () => literalGuard.connect(
              Uri.parse('http://[::ffff:127.0.0.1]:18080/'),
            ),
          ),
          'IPv4-mapped literal loopback is blocked',
        );
        check(
          await _throwsBlocked(
            () => literalGuard.connect(Uri.parse('http://[::1]:18080/')),
          ),
          'IPv6 literal loopback is blocked',
        );
        check(
          !literalResolverCalled,
          'IP literals bypass DNS but never the address policy',
        );
      } finally {
        await server.close();
      }
    },
  ),

  SourceSecurityCase(
    'source HTTP refuses loopback literals and loopback DNS before connecting',
    (check) async {
      var hits = 0;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final originalGuard = SourceHttp.networkGuard;
      try {
        server.listen((request) async {
          hits++;
          await _writeText(request, 'local secret');
        });
        SourceHttp.networkGuard = SourceNetworkGuard();
        SourceHttpException? literalError;
        try {
          await SourceHttp.request(
            'http://127.0.0.1:${server.port}/',
            timeout: const Duration(seconds: 2),
          );
        } on SourceHttpException catch (e) {
          literalError = e;
        }
        check(
          literalError != null && literalError.message.contains('不能访问'),
          'literal loopback error: ${literalError?.message}',
        );
        check(hits == 0, 'loopback reached no server through the literal URL');

        SourceHttpException? dnsError;
        SourceHttp.networkGuard = SourceNetworkGuard(
          resolver: (host) async => <InternetAddress>[
            InternetAddress('127.0.0.1'),
          ],
        );
        try {
          await SourceHttp.request(
            'http://loopback-answer.test:${server.port}/',
            timeout: const Duration(seconds: 2),
          );
        } on SourceHttpException catch (e) {
          dnsError = e;
        }
        check(
          dnsError != null && dnsError.message.contains('不能访问'),
          'loopback DNS error: ${dnsError?.message}',
        );
        check(hits == 0, 'a hostname resolving to loopback never connected');
      } finally {
        SourceHttp.networkGuard = originalGuard;
        await server.close(force: true);
      }
    },
  ),

  SourceSecurityCase(
    'cookie jar enforces domain boundaries, paths, Secure and expiry',
    (check) async {
      final jar = SourceCookieJar();
      jar.store(Uri.parse('https://example.com/'), <String>[
        'sid=secret; Path=/; Secure; HttpOnly',
        'theme=dark; Domain=.example.com; Path=/',
      ]);
      final root = jar.headerFor(Uri.parse('https://example.com/a'));
      check(
        root.contains('sid=secret') && root.contains('theme=dark'),
        'both cookies match the origin host',
      );
      final sub = jar.headerFor(Uri.parse('https://sub.example.com/a'));
      check(
        sub.contains('theme=dark'),
        'a Domain cookie reaches an actual subdomain',
      );
      check(
        !sub.contains('sid=secret'),
        'a host-only cookie does not reach subdomains',
      );
      check(
        jar.headerFor(Uri.parse('https://evil-example.com/')).isEmpty,
        'a label-boundary suffix must not match Domain cookies',
      );
      check(
        jar.headerFor(Uri.parse('https://notexample.com/')).isEmpty,
        'a plain-name suffix must not match Domain cookies',
      );
      final insecure = jar.headerFor(Uri.parse('http://example.com/'));
      check(
        !insecure.contains('sid=secret'),
        'Secure cookies are never sent over HTTP',
      );
      check(
        insecure.contains('theme=dark'),
        'non-Secure cookies still work on HTTP',
      );

      final forged = SourceCookieJar();
      forged.store(Uri.parse('https://evil.test/'), <String>[
        'forged=1; Domain=example.com; Path=/',
        'parent=1; Domain=com; Path=/',
        'same=1; Domain=evil.test; Path=/',
      ]);
      check(
        !forged.headerFor(Uri.parse('https://example.com/')).contains('forged'),
        'a foreign Domain response is rejected',
      );
      check(
        !forged.headerFor(Uri.parse('https://evil.test/')).contains('parent'),
        'a TLD-only Domain is rejected',
      );
      final evilOwn = forged.headerFor(Uri.parse('https://evil.test/'));
      check(
        evilOwn.contains('same=1'),
        'a matching domain keeps its valid cookie: $evilOwn',
      );
      check(
        !evilOwn.contains('forged=1') && !evilOwn.contains('parent=1'),
        'forged Domain cookies are not stored for any host: $evilOwn',
      );

      final paths = SourceCookieJar();
      paths.store(Uri.parse('https://example.com/'), <String>[
        'admin=1; Path=/admin',
        'root=1; Path=/',
        'auto=1',
      ]);
      final admin = paths.headerFor(
        Uri.parse('https://example.com/admin/list'),
      );
      check(
        admin.contains('admin=1') && admin.contains('root=1'),
        'Path=/admin matches /admin/list',
      );
      final sibling = paths.headerFor(
        Uri.parse('https://example.com/administrator'),
      );
      check(
        !sibling.contains('admin=1') && sibling.contains('root=1'),
        'Path=/admin does not match /administrator',
      );
      check(
        paths
            .headerFor(Uri.parse('https://example.com/other'))
            .contains('auto=1'),
        'a cookie with no Path uses the default path /',
      );

      final defaults = SourceCookieJar();
      defaults.store(Uri.parse('https://example.com/app/page'), <String>[
        'auto=1',
      ]);
      check(
        defaults
            .headerFor(Uri.parse('https://example.com/app/other'))
            .contains('auto=1'),
        'default Path is the request directory',
      );
      check(
        !defaults
            .headerFor(Uri.parse('https://example.com/application'))
            .contains('auto=1'),
        'default Path still requires a path boundary',
      );
      check(
        !defaults
            .headerFor(Uri.parse('https://example.com/'))
            .contains('auto=1'),
        'default Path is not the whole origin',
      );

      final secureCreation = SourceCookieJar();
      secureCreation.store(Uri.parse('http://example.com/'), <String>[
        's=1; Secure',
      ]);
      check(
        secureCreation.headerFor(Uri.parse('https://example.com/')).isEmpty,
        'an insecure response cannot create a Secure cookie',
      );

      final lifetime = SourceCookieJar();
      lifetime.store(Uri.parse('https://example.com/'), <String>[
        'gone=1; Path=/',
        'keep=1; Path=/',
        'expired=1; Path=/; Expires=Thu, 01 Jan 1970 00:00:00 GMT',
      ]);
      lifetime.store(Uri.parse('https://example.com/'), <String>[
        'gone=x; Path=/; Max-Age=0',
      ]);
      final remaining = lifetime.headerFor(Uri.parse('https://example.com/'));
      check(
        !remaining.contains('gone='),
        'Max-Age=0 removes the matching cookie',
      );
      check(
        remaining.contains('keep=1'),
        'an unrelated cookie survives deletion of another',
      );
      check(
        !remaining.contains('expired='),
        'an Expires date in the past is rejected',
      );
    },
  ),

  SourceSecurityCase(
    'HTTP redirect resolves relative Location, sends hop cookies and reports final URL',
    (check) async {
      final requests = <Map<String, String?>>[];
      Future<void> handler(HttpRequest request) async {
        requests.add(<String, String?>{
          'path': request.uri.path,
          'query': request.uri.query,
          'cookie': request.headers.value('cookie'),
        });
        if (request.uri.path == '/start') {
          request.response.statusCode = HttpStatus.found;
          request.response.headers.add(
            HttpHeaders.setCookieHeader,
            'hop=1; Path=/',
          );
          request.response.headers.set(
            HttpHeaders.locationHeader,
            '/final/path?x=1',
          );
          await _writeText(request, 'redirect body');
          return;
        }
        if (request.uri.path == '/final/path') {
          await _writeText(request, 'ok');
          return;
        }
        await _writeText(request, 'unexpected');
      }

      await _withFixtureServer(handler, (port) async {
        final result = await SourceHttp.request(
          'http://$_fixtureHost:$port/start',
        );
        check(
          result.statusCode == 200 && result.body == 'ok',
          'the final response is returned',
        );
        check(
          result.url == 'http://$_fixtureHost:$port/final/path?x=1',
          'result.url is the post-redirect URL: ${result.url}',
        );
        check(requests.length == 2, 'exactly one redirect was followed');
        check(
          requests[0]['cookie'] == null,
          'the redirect request had no prior cookie',
        );
        check(
          requests[1]['path'] == '/final/path' && requests[1]['query'] == 'x=1',
          'Location was resolved against the request URI',
        );
        check(
          (requests[1]['cookie'] ?? '').contains('hop=1'),
          'a Set-Cookie on the redirect response is sent on the next hop: ${requests[1]['cookie']}',
        );
      });
    },
  ),

  SourceSecurityCase(
    'redirect target Set-Cookie belongs to the target host, not the original host',
    (check) async {
      final cookies = <String, String?>{};
      Future<void> handler(HttpRequest request) async {
        final path = request.uri.path;
        final host = _hostOnly(request);
        cookies['$host$path'] = request.headers.value('cookie');
        if (path == '/to-other') {
          request.response.statusCode = HttpStatus.found;
          request.response.headers.set(
            HttpHeaders.locationHeader,
            'http://$_otherHost:${request.connectionInfo!.localPort}/landing',
          );
          await _writeText(request, 'go');
          return;
        }
        if (host == _otherHost && path == '/landing') {
          request.response.headers.add(
            HttpHeaders.setCookieHeader,
            'target=1; Path=/',
          );
          await _writeText(request, 'landed');
          return;
        }
        if (path == '/echo') {
          await _writeText(request, request.headers.value('cookie') ?? 'none');
          return;
        }
        await _writeText(request, 'missing route $host$path');
      }

      await _withFixtureServer(handler, (port) async {
        final first = await SourceHttp.request(
          'http://$_fixtureHost:$port/to-other',
        );
        check(
          first.body == 'landed' &&
              first.url == 'http://$_otherHost:$port/landing',
          'the cross-host redirect completed: ${first.url}',
        );
        final otherEcho = await SourceHttp.request(
          'http://$_otherHost:$port/echo',
        );
        check(
          otherEcho.body.contains('target=1'),
          'the cookie is available to the host that set it',
        );
        final originalEcho = await SourceHttp.request(
          'http://$_fixtureHost:$port/echo',
        );
        check(
          originalEcho.body == 'none',
          'the cookie is not attributed to the redirect origin: ${originalEcho.body}',
        );
        check(
          cookies['$_otherHost/landing'] == null,
          'the initial request to the target host had no pre-existing cookie',
        );
        check(
          cookies['$_otherHost/echo'] != null &&
              cookies['$_otherHost/echo']!.contains('target=1'),
          'the record confirms the cookie reached only the setting host',
        );
      });
    },
  ),

  SourceSecurityCase(
    'cross-origin redirect drops Authorization and explicit Cookie while same-origin keeps them',
    (check) async {
      final requests = <Map<String, String?>>[];
      Future<void> handler(HttpRequest request) async {
        final path = request.uri.path;
        requests.add(<String, String?>{
          'host': _hostOnly(request),
          'path': path,
          'authorization': request.headers.value('authorization'),
          'cookie': request.headers.value('cookie'),
          'xkeep': request.headers.value('x-keep'),
        });
        if (path == '/bounce' || path == '/same') {
          request.response.statusCode = HttpStatus.found;
          request.response.headers.set(
            HttpHeaders.locationHeader,
            path == '/bounce'
                ? 'http://$_otherHost:${request.connectionInfo!.localPort}/landing'
                : '/same-landing',
          );
          await _writeText(request, 'go');
          return;
        }
        await _writeText(request, 'done');
      }

      await _withFixtureServer(handler, (port) async {
        const headers = <String, String>{
          'Authorization': 'Bearer topsecret',
          'Cookie': 'manual=1',
          'X-Keep': 'yes',
        };
        await SourceHttp.request(
          'http://$_fixtureHost:$port/bounce',
          headers: headers,
        );
        check(
          requests.length == 2,
          'both the initial and redirected requests were recorded',
        );
        final initial = requests[0];
        final landing = requests[1];
        check(
          landing['host'] == _otherHost && landing['path'] == '/landing',
          'the redirect was followed across origins',
        );
        check(
          initial['authorization'] == 'Bearer topsecret' &&
              initial['cookie'] == 'manual=1',
          'same-origin initial request keeps explicit credentials',
        );
        check(
          landing['authorization'] == null,
          'Authorization is stripped on a cross-origin redirect',
        );
        check(
          landing['cookie'] == null,
          'an explicit Cookie is stripped on a cross-origin redirect',
        );
        check(
          landing['xkeep'] == 'yes',
          'non-sensitive custom headers are retained',
        );

        requests.clear();
        await SourceHttp.request(
          'http://$_fixtureHost:$port/same',
          headers: headers,
        );
        check(
          requests.length == 2 && requests[1]['path'] == '/same-landing',
          'same-origin redirect was followed',
        );
        check(
          requests[1]['authorization'] == 'Bearer topsecret' &&
              requests[1]['cookie'] == 'manual=1',
          'same-origin redirect keeps explicit credentials',
        );
      });
    },
  ),

  SourceSecurityCase(
    'redirect methods and bodies follow 302/303/307 semantics',
    (check) async {
      final records = <Map<String, String?>>[];
      Future<void> handler(HttpRequest request) async {
        final body = await utf8.decoder.bind(request).join();
        final path = request.uri.path;
        records.add(<String, String?>{
          'path': path,
          'method': request.method,
          'body': body,
          'contentType': request.headers.value('content-type'),
        });
        final redirects = <String, List<String>>{
          '/post302': <String>['302', '/target302'],
          '/post303': <String>['303', '/target303'],
          '/post307': <String>['307', '/target307'],
          '/put302': <String>['302', '/targetput'],
        };
        final redirect = redirects[path];
        if (redirect != null) {
          request.response.statusCode = int.parse(redirect[0]);
          request.response.headers.set(HttpHeaders.locationHeader, redirect[1]);
          await _writeText(request, 'moved');
          return;
        }
        await _writeText(request, 'arrived');
      }

      await _withFixtureServer(handler, (port) async {
        const contentType = <String, String>{'Content-Type': 'text/plain'};
        final first = await SourceHttp.request(
          'http://$_fixtureHost:$port/post302',
          method: 'POST',
          body: 'alpha',
          headers: contentType,
        );
        check(first.body == 'arrived', 'POST 302 reached its target');
        check(
          records[0]['method'] == 'POST' && records[0]['body'] == 'alpha',
          'the initial POST body was sent',
        );
        check(
          records[1]['method'] == 'GET' &&
              records[1]['body'] == '' &&
              records[1]['contentType'] == null,
          'POST 302 becomes a body-less GET: ${records[1]}',
        );

        records.clear();
        await SourceHttp.request(
          'http://$_fixtureHost:$port/post303',
          method: 'POST',
          body: 'delta',
          headers: contentType,
        );
        check(
          records[1]['method'] == 'GET' && records[1]['body'] == '',
          'post 303 becomes GET without a body',
        );

        records.clear();
        await SourceHttp.request(
          'http://$_fixtureHost:$port/post307',
          method: 'POST',
          body: 'beta',
          headers: contentType,
        );
        check(
          records[1]['method'] == 'POST' && records[1]['body'] == 'beta',
          '307 preserves method and body',
        );
        check(
          records[1]['contentType'] == 'text/plain',
          '307 preserves the Content-Type header',
        );

        records.clear();
        await SourceHttp.request(
          'http://$_fixtureHost:$port/put302',
          method: 'PUT',
          body: 'gamma',
          headers: contentType,
        );
        check(
          records[1]['method'] == 'PUT' && records[1]['body'] == 'gamma',
          'PUT 302 preserves method and body',
        );
      });
    },
  ),

  SourceSecurityCase('HTTP byte cap is inclusive and cumulative', (
    check,
  ) async {
    Future<void> handler(HttpRequest request) async {
      final size = request.uri.path == '/ten' ? 10 : 11;
      // More than one chunk exercises the cumulative builder length.
      final response = request.response;
      response.bufferOutput = false;
      response.add(List<int>.filled(4, 0x78));
      await response.flush();
      response.add(List<int>.filled(size - 4, 0x78));
      await response.close();
    }

    await _withFixtureServer(handler, (port) async {
      final ok = await SourceHttp.request(
        'http://$_fixtureHost:$port/ten',
        maxBytes: 10,
      );
      check(
        ok.bytes!.length == 10 && ok.body.length == 10,
        'a response exactly at the cap is allowed',
      );
      SourceHttpException? error;
      try {
        await SourceHttp.request(
          'http://$_fixtureHost:$port/eleven',
          maxBytes: 10,
        );
      } on SourceHttpException catch (e) {
        error = e;
      }
      check(
        error != null && error.message.contains('过大'),
        'one byte over the cap is rejected: ${error?.message}',
      );
      check(
        error != null && error.message.contains('10'),
        'the cap error reports the configured limit',
      );
    });
  }),

  SourceSecurityCase(
    'request deadline is fixed for a slow-dripping body, not reset per chunk',
    (check) async {
      Future<void> handler(HttpRequest request) async {
        final response = request.response;
        response.bufferOutput = false;
        response.write('x');
        await response.flush();
        for (var i = 0; i < 30; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 80));
          response.write('x');
          await response.flush();
        }
        await response.close();
      }

      await _withFixtureServer(handler, (port) async {
        final watch = Stopwatch()..start();
        SourceHttpException? error;
        try {
          await SourceHttp.request(
            'http://$_fixtureHost:$port/drip',
            timeout: const Duration(milliseconds: 350),
          );
        } on SourceHttpException catch (e) {
          error = e;
        }
        watch.stop();
        check(
          error != null && error.message.contains('超时'),
          'a dripping body times out: ${error?.message}',
        );
        check(
          watch.elapsedMilliseconds < 1500,
          'the fixed 350ms deadline fires before the 2.4s transfer (${watch.elapsedMilliseconds}ms)',
        );
        check(
          watch.elapsedMilliseconds >= 250,
          'the deadline was actually waited for (${watch.elapsedMilliseconds}ms)',
        );
      });
    },
  ),

  SourceSecurityCase(
    'request deadline also covers waiting for response headers',
    (check) async {
      Future<void> handler(HttpRequest request) async {
        await Future<void>.delayed(const Duration(milliseconds: 900));
        await _writeText(request, 'too late');
      }

      await _withFixtureServer(handler, (port) async {
        final watch = Stopwatch()..start();
        SourceHttpException? error;
        try {
          await SourceHttp.request(
            'http://$_fixtureHost:$port/slow-headers',
            timeout: const Duration(milliseconds: 150),
          );
        } on SourceHttpException catch (e) {
          error = e;
        }
        watch.stop();
        check(
          error != null && error.message.contains('超时'),
          'waiting for headers is bounded: ${error?.message}',
        );
        check(
          watch.elapsedMilliseconds < 750,
          'the header wait timed out before the 900ms server response (${watch.elapsedMilliseconds}ms)',
        );
      });
    },
  ),

  SourceSecurityCase('redirect loop limit and non-HTTP Location rejection', (
    check,
  ) async {
    var loopHits = 0;
    var ftpHits = 0;
    Future<void> handler(HttpRequest request) async {
      if (request.uri.path == '/loop') {
        loopHits++;
        request.response.statusCode = HttpStatus.found;
        request.response.headers.set(HttpHeaders.locationHeader, '/loop');
        await _writeText(request, 'loop');
        return;
      }
      if (request.uri.path == '/toftp') {
        ftpHits++;
        request.response.statusCode = HttpStatus.found;
        request.response.headers.set(
          HttpHeaders.locationHeader,
          'ftp://example.invalid/file',
        );
        await _writeText(request, 'to ftp');
        return;
      }
      await _writeText(request, 'unexpected');
    }

    await _withFixtureServer(handler, (port) async {
      SourceHttpException? loopError;
      try {
        await SourceHttp.request('http://$_fixtureHost:$port/loop');
      } on SourceHttpException catch (e) {
        loopError = e;
      }
      check(
        loopError != null && loopError.message.contains('重定向次数过多'),
        'a redirect loop is bounded: ${loopError?.message}',
      );
      check(
        loopHits == SourceHttp.maxRedirects + 1,
        'initial request plus at most five redirects were sent ($loopHits)',
      );

      SourceHttpException? schemeError;
      try {
        await SourceHttp.request('http://$_fixtureHost:$port/toftp');
      } on SourceHttpException catch (e) {
        schemeError = e;
      }
      check(
        schemeError != null && schemeError.message.contains('不支持的网址协议'),
        'non-HTTP Location is rejected: ${schemeError?.message}',
      );
      check(ftpHits == 1, 'no request was attempted to the FTP Location');
    });
  }),

  SourceSecurityCase(
    'network guard accepts hostname DNS answers in the proxy Fake-IP pool without opening literals',
    (check) async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      try {
        final resolvedHosts = <String>[];
        final targets = <String>[];
        final guard = SourceNetworkGuard(
          resolver: (host) async {
            resolvedHosts.add(host);
            switch (host) {
              case 'fake-first.test':
                return <InternetAddress>[InternetAddress('198.18.0.1')];
              case 'fake-last.test':
                return <InternetAddress>[InternetAddress('198.19.255.255')];
              case 'mapped-fake.test':
                return <InternetAddress>[InternetAddress('::ffff:198.18.0.1')];
              default:
                throw StateError('unexpected host: $host');
            }
          },
          connector: (address, port) async {
            targets.add('${address.address}:$port');
            return Socket.startConnect(
              InternetAddress.loopbackIPv4,
              server.port,
            );
          },
        );

        for (final host in <String>['fake-first.test', 'fake-last.test']) {
          final task = await guard.connect(
            Uri.parse('http://$host:18080/path'),
          );
          final socket = await task.socket;
          socket.destroy();
        }
        check(
          resolvedHosts.length == 2 && resolvedHosts.toSet().length == 2,
          'both Fake-IP hostnames were resolved exactly once',
        );
        check(
          targets.length == 2,
          'the connector was called once for each allowed Fake-IP hostname: $targets',
        );
        check(
          targets[0] == '198.18.0.1:18080',
          'the first Fake-IP answer is pinned without re-resolution: ${targets[0]}',
        );
        check(
          targets[1] == '198.19.255.255:18080',
          'the last address in 198.18.0.0/15 is usable as a DNS Fake-IP: ${targets[1]}',
        );
        check(
          !SourceNetworkGuard.isPublicAddress(InternetAddress('198.18.0.1')),
          'the strict public classifier still excludes Fake-IP',
        );
        check(
          !SourceNetworkGuard.isPublicAddress(
            InternetAddress('198.19.255.255'),
          ),
          'the strict public classifier excludes the whole 198.18.0.0/15 pool',
        );

        check(
          await _throwsBlocked(
            () => guard.connect(Uri.parse('http://198.18.0.1:18080/')),
          ),
          'an IPv4 literal in the Fake-IP pool stays blocked',
        );
        check(
          await _throwsBlocked(
            () => guard.connect(Uri.parse('http://198.19.255.255:18080/')),
          ),
          'the end of the literal Fake-IP pool stays blocked',
        );
        check(
          await _throwsBlocked(
            () => guard.connect(Uri.parse('http://[::ffff:198.18.0.1]:18080/')),
          ),
          'an IPv4-mapped IPv6 literal embedding Fake-IP stays blocked',
        );
        check(resolvedHosts.length == 2, 'a literal URL never invokes DNS');
        check(
          targets.length == 2,
          'blocked literals never reach the connector',
        );

        check(
          await _throwsBlocked(
            () => guard.connect(Uri.parse('http://mapped-fake.test:18080/')),
          ),
          'the DNS exception is limited to plain IPv4 198.18.0.0/15 answers',
        );
        check(
          targets.length == 2,
          'an IPv4-mapped IPv6 DNS answer does not reach the connector',
        );
      } finally {
        await server.close();
      }
    },
  ),

  SourceSecurityCase(
    'Fake-IP DNS compatibility does not relax private-address blocking and Fake-IP wins mixed replies so TUN domain rules apply',
    (check) async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      try {
        final resolvedHosts = <String>[];
        final targets = <String>[];
        final guard = SourceNetworkGuard(
          resolver: (host) async {
            resolvedHosts.add(host);
            switch (host) {
              case 'fake-then-public.test':
                return <InternetAddress>[
                  InternetAddress('198.18.0.7'),
                  InternetAddress(_fixturePublicIp),
                ];
              case 'public-then-fake.test':
                return <InternetAddress>[
                  InternetAddress(_fixturePublicIp),
                  InternetAddress('198.18.0.7'),
                ];
              case 'fake-then-private.test':
                return <InternetAddress>[
                  InternetAddress('198.18.0.7'),
                  InternetAddress('10.0.0.5'),
                ];
              case 'dns-loopback.test':
                return <InternetAddress>[InternetAddress('127.0.0.1')];
              case 'dns-private.test':
                return <InternetAddress>[InternetAddress('10.0.0.5')];
              case 'dns-192-private.test':
                return <InternetAddress>[InternetAddress('192.168.1.20')];
              case 'dns-ula.test':
                return <InternetAddress>[InternetAddress('fd12:3456::1')];
              default:
                throw StateError('unexpected host: $host');
            }
          },
          connector: (address, port) async {
            targets.add('${address.address}:$port');
            return Socket.startConnect(
              InternetAddress.loopbackIPv4,
              server.port,
            );
          },
        );

        Future<void> connectAndClose(String host) async {
          final task = await guard.connect(Uri.parse('http://$host:18080/'));
          final socket = await task.socket;
          socket.destroy();
        }

        await connectAndClose('fake-then-public.test');
        await connectAndClose('public-then-fake.test');
        check(
          targets.length == 2,
          'public/Fake-IP mixed answers connected exactly once each: $targets',
        );
        // Fake-IP presence proves DNS came from the proxy/TUN: pinning
        // the real address instead would bypass the tunnel's domain
        // mapping and rule matching (Clash always-on, sites 403).
        check(
          targets[0] == '198.18.0.7:18080',
          'the Fake-IP wins even when a public answer follows: ${targets[0]}',
        );
        check(
          targets[1] == '198.18.0.7:18080',
          'the Fake-IP wins even when the public answer is first: ${targets[1]}',
        );

        await connectAndClose('fake-then-private.test');
        check(
          targets.length == 3 && targets.last == '198.18.0.7:18080',
          'a mixed private/Fake-IP answer uses only the pinned Fake-IP, never the private address: ${targets.last}',
        );

        for (final host in <String>[
          'dns-loopback.test',
          'dns-private.test',
          'dns-192-private.test',
          'dns-ula.test',
        ]) {
          final before = targets.length;
          final resolvedBefore = resolvedHosts.length;
          check(
            await _throwsBlocked(
              () => guard.connect(Uri.parse('http://$host:18080/')),
            ),
            'a domain DNS answer in a private/loopback range is still blocked: $host',
          );
          check(
            resolvedHosts.length == resolvedBefore + 1,
            'the blocked hostname was resolved once: $host',
          );
          check(
            targets.length == before,
            'a blocked DNS answer never reaches the connector: $host',
          );
        }
        check(
          targets.length == 3,
          'private DNS answers do not open a connector for any tested host',
        );
      } finally {
        await server.close();
      }
    },
  ),

  SourceSecurityCase(
    'SourceHttp loads hostnames resolved to Fake-IP while literal Fake-IP and private DNS answers stay blocked',
    (check) async {
      var hits = 0;
      final targets = <String>[];
      final guard = SourceNetworkGuard(
        resolver: (host) async {
          switch (host) {
            case 'fake-ip.test':
              return <InternetAddress>[InternetAddress('198.18.0.42')];
            case 'private-answer.test':
              return <InternetAddress>[InternetAddress('10.0.0.5')];
            case 'loopback-answer.test':
              return <InternetAddress>[InternetAddress('127.0.0.1')];
            default:
              throw StateError('unexpected host: $host');
          }
        },
        connector: (address, port) async {
          targets.add('${address.address}:$port');
          return Socket.startConnect(InternetAddress.loopbackIPv4, port);
        },
      );

      await _withFixtureServer(
        (request) async {
          hits++;
          await _writeText(request, 'fake-ip loaded');
        },
        (port) async {
          final result = await SourceHttp.request(
            'http://fake-ip.test:$port/book',
          );
          check(
            result.statusCode == 200 && result.body == 'fake-ip loaded',
            'an HTTP book-source request to a hostname resolving to Fake-IP succeeds',
          );
          check(
            targets.length == 1 && targets.single == '198.18.0.42:$port',
            'SourceHttp pins the resolved Fake-IP in the connector: $targets',
          );
          check(
            hits == 1,
            'the fixture received exactly the allowed Fake-IP request',
          );

          for (final url in <String>[
            'http://198.18.0.42:$port/literal',
            'http://private-answer.test:$port/private',
            'http://loopback-answer.test:$port/loopback',
          ]) {
            SourceHttpException? error;
            try {
              await SourceHttp.request(
                url,
                timeout: const Duration(seconds: 2),
              );
            } on SourceHttpException catch (e) {
              error = e;
            }
            check(
              error != null && error.message.contains('不能访问'),
              'SourceHttp refuses $url: ${error?.message}',
            );
          }
          check(
            hits == 1,
            'literal Fake-IP and private/loopback DNS answers never reached the HTTP server',
          );
          check(
            targets.length == 1,
            'blocked SourceHttp targets never reached the connector: $targets',
          );
        },
        guard: guard,
      );
    },
  ),
];
