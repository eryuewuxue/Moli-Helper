import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/features/extensions/extension_runtime.dart';
import 'package:moli_reader/features/extensions/system_proxy.dart';

void main() {
  const system = SystemProxyInfo(
    host: '127.0.0.1',
    port: 7890,
    nonProxyHosts: '*.internal.example|plain.example.com|.suffix.example',
    source: '系统网络代理',
    type: 'http',
  );
  final url = Uri.parse('https://www.example.com/book/1');

  tearDown(SystemProxy.resetForTest);

  group('proxyRouteFor 纯函数', () {
    test('有系统代理时走 PROXY，说明含 host:port 与来源', () {
      final route = proxyRouteFor(url, system, environment: const {});
      expect(route.directive, 'PROXY 127.0.0.1:7890');
      expect(route.viaProxy, isTrue);
      expect(route.description, contains('127.0.0.1:7890'));
      expect(route.description, contains('系统网络代理'));
    });

    test('nonProxyHosts 精确/通配/后缀排除', () {
      for (final host in [
        'api.internal.example',
        'plain.example.com',
        'a.suffix.example',
        'suffix.example',
      ]) {
        final route = proxyRouteFor(
          Uri.parse('https://$host/'),
          system,
          environment: const {},
        );
        expect(route.directive, 'DIRECT', reason: host);
        expect(route.description, contains('nonProxyHosts'), reason: host);
      }
      // 通配不误伤父域与形近域名
      expect(
        proxyRouteFor(
          Uri.parse('https://internal.example/'),
          system,
          environment: const {},
        ).directive,
        'PROXY 127.0.0.1:7890',
      );
      expect(
        proxyRouteFor(
          Uri.parse('https://notplain.example.com/'),
          system,
          environment: const {},
        ).directive,
        'PROXY 127.0.0.1:7890',
      );
    });

    test('回环地址永远直连（本地服务器/调试）', () {
      for (final u in [
        'http://127.0.0.1:8080/x',
        'http://localhost:3000/',
        'http://[::1]:9000/',
      ]) {
        final route = proxyRouteFor(
          Uri.parse(u),
          system,
          environment: const {},
        );
        expect(route.directive, 'DIRECT', reason: u);
      }
    });

    test('无系统代理时回退环境变量，no_proxy 排除，socks 不冒充', () {
      final env = {
        'https_proxy': 'http://127.0.0.1:1080',
        'no_proxy': 'skip.example.com',
      };
      final route = proxyRouteFor(url, null, environment: env);
      expect(route.directive, 'PROXY 127.0.0.1:1080');
      expect(route.description, contains('环境变量'));
      expect(
        proxyRouteFor(
          Uri.parse('https://skip.example.com/'),
          null,
          environment: env,
        ).directive,
        'DIRECT',
      );
      expect(
        proxyRouteFor(
          url,
          null,
          environment: const {'https_proxy': 'socks5://127.0.0.1:1080'},
        ).directive,
        'DIRECT',
      );
    });

    test('系统代理优先于环境变量；PAC/无代理说明直连', () {
      final route = proxyRouteFor(
        url,
        system,
        environment: const {'https_proxy': 'http://10.0.0.1:9999'},
      );
      expect(route.directive, 'PROXY 127.0.0.1:7890');

      const pac = SystemProxyInfo(source: '系统网络代理', type: 'pac');
      final pacRoute = proxyRouteFor(url, pac, environment: const {});
      expect(pacRoute.directive, 'DIRECT');
      expect(pacRoute.description, contains('PAC'));

      final noneRoute = proxyRouteFor(
        url,
        const SystemProxyInfo(),
        environment: const {},
      );
      expect(noneRoute.directive, 'DIRECT');
      expect(noneRoute.description, contains('直连'));
    });

    test('hostMatchesNonProxy 的 * 全排除', () {
      expect(hostMatchesNonProxy('anything.example', '*'), isTrue);
      expect(hostMatchesNonProxy('a.example', ''), isFalse);
    });
  });

  group('SystemProxy 缓存与 findProxy 回调', () {
    test('debugSetInfo 后 routeFor/findProxy/status 一致', () {
      SystemProxy.debugSetInfo(system);
      expect(SystemProxy.findProxy(url), 'PROXY 127.0.0.1:7890');
      expect(SystemProxy.routeFor(url).description, contains('系统网络代理'));
      expect(SystemProxy.status, contains('127.0.0.1:7890'));
      expect(
        SystemProxy.findProxy(Uri.parse('http://127.0.0.1:1234/')),
        'DIRECT',
      );
    });

    test('fromChannel 解析通道结果', () {
      final info = SystemProxyInfo.fromChannel({
        'host': ' 127.0.0.1 ',
        'port': 7890,
        'nonProxyHosts': '*.example',
        'source': '系统网络代理',
        'type': 'http',
      });
      expect(info.hasProxy, isTrue);
      expect(info.host, '127.0.0.1');
      expect(SystemProxyInfo.fromChannel(null).hasProxy, isFalse);
      expect(
        SystemProxyInfo.fromChannel({'host': null, 'port': 0, 'type': 'none'})
            .hasProxy,
        isFalse,
      );
    });
  });

  group('cookie jar host 维度', () {
    test('cookieHostKey 从完整 URL / 裸 host 取 host', () {
      expect(
        ExtensionRuntime.cookieHostKey('https://WWW.Example.com/a/b?x=1'),
        'www.example.com',
      );
      expect(
        ExtensionRuntime.cookieHostKey('www.example.com:8443'),
        'www.example.com',
      );
      expect(
        ExtensionRuntime.cookieHostKey('www.example.com'),
        'www.example.com',
      );
    });

    test('cookieForHost 兼容旧完整 URL key', () {
      final jar = {'https://www.example.com/login': '__cn_v=old'};
      expect(
        ExtensionRuntime.cookieForHost(jar, 'www.example.com'),
        '__cn_v=old',
      );
      expect(ExtensionRuntime.cookieForHost(jar, 'other.example.com'), isNull);
      final mixed = {
        'https://www.example.com/login': '__cn_v=old',
        'www.example.com': '__cn_v=new',
      };
      expect(
        ExtensionRuntime.cookieForHost(mixed, 'www.example.com'),
        '__cn_v=new',
      );
    });

    test('mergeCookies 按名覆盖不整串冲掉', () {
      expect(
        ExtensionRuntime.mergeCookies('__cn_v=abc; a=1', 'a=2; b=3'),
        '__cn_v=abc; a=2; b=3',
      );
      expect(ExtensionRuntime.mergeCookies(null, 'x=1'), 'x=1');
      expect(ExtensionRuntime.mergeCookies('x=1', ''), 'x=1');
    });
  });
}
