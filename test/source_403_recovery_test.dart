import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/features/sources/source_http.dart';

/// 403 恢复回归：站点（如愛下 Tengine WAF）对「浏览器 UA + 非浏览器
/// TLS」直接 403，响应体是通用拦截页（无 __cn_v，loginCheckJs 触发
/// 不了）；换 okhttp UA 即可通过。SourceHttp 本有 403 恢复（清 cookie
/// + 换 okhttp UA 重试一次），但它用小写键 h['user-agent'] 查 UA，
/// 而书源 JSON 里写的是规范大小写 'User-Agent'，键保留原大小写导致
/// 永远查不到、恢复从未触发。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('403 with canonical User-Agent casing retries with okhttp UA', () async {
    final previousOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final uas = <String>[];
    server.listen((req) async {
      final ua = req.headers.value('user-agent') ?? '';
      uas.add(ua);
      if (ua.contains('Mozilla/')) {
        req.response.statusCode = 403;
        req.response.write('<html><title>403 Forbidden</title></html>');
      } else {
        req.response.write('ok-body');
      }
      await req.response.close();
    });
    final originalGuard = SourceHttp.networkGuard;
    SourceHttp.networkGuard = SourceNetworkGuard(
      resolver: (h) async => <InternetAddress>[
        InternetAddress('93.184.216.34'),
      ],
      connector: (address, targetPort) async =>
          Socket.startConnect(InternetAddress.loopbackIPv4, targetPort),
    );
    addTearDown(() async {
      SourceHttp.networkGuard = originalGuard;
      HttpOverrides.global = previousOverrides;
      await server.close(force: true);
    });

    final result = await SourceHttp.request(
      'http://fixture.test:${server.port}/hot/?page=1',
      headers: const <String, String>{
        'User-Agent':
            'Mozilla/5.0 (Linux; Android 13; M2102J2SC) '
            'AppleWebKit/537.36 (KHTML, like Gecko) '
            'Chrome/120.0.0.0 Mobile Safari/537.36',
        'Accept-Language': 'zh-TW,zh;q=0.9,en;q=0.8',
      },
    );
    expect(result.statusCode, 200);
    expect(result.body, 'ok-body');
    expect(uas.length, 2, reason: 'first 403, then okhttp retry');
    expect(uas.first, contains('Mozilla/'));
    expect(uas.last, startsWith('okhttp/'));
  });
}
