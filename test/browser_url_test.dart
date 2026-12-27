import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/features/browser/browser_url.dart';

void main() {
  group('MoliBrowserUrl.resolveInput', () {
    test('空输入回必应首页', () {
      expect(MoliBrowserUrl.resolveInput('').toString(), MoliBrowserUrl.home);
      expect(
        MoliBrowserUrl.resolveInput('   ').toString(),
        MoliBrowserUrl.home,
      );
    });

    test('完整 http/https 网址原样打开', () {
      expect(
        MoliBrowserUrl.resolveInput('https://example.com/a?b=1#c').toString(),
        'https://example.com/a?b=1#c',
      );
      expect(
        MoliBrowserUrl.resolveInput('http://example.com/').toString(),
        'http://example.com/',
      );
    });

    test('缺 scheme 的域名补 https', () {
      expect(
        MoliBrowserUrl.resolveInput('www.bing.com').toString(),
        'https://www.bing.com',
      );
      expect(
        MoliBrowserUrl.resolveInput('example.com/path?q=1').toString(),
        'https://example.com/path?q=1',
      );
      expect(
        MoliBrowserUrl.resolveInput('//example.com/x').toString(),
        'https://example.com/x',
      );
    });

    test('host:port 不被误认成 scheme', () {
      expect(
        MoliBrowserUrl.resolveInput('example.com:8080/a').toString(),
        'https://example.com:8080/a',
      );
      expect(
        MoliBrowserUrl.resolveInput('localhost:3000').toString(),
        'http://localhost:3000',
      );
    });

    test('本机地址补 http，公网 IP 补 https', () {
      expect(
        MoliBrowserUrl.resolveInput('127.0.0.1:7890').toString(),
        'http://127.0.0.1:7890',
      );
      expect(
        MoliBrowserUrl.resolveInput('8.8.8.8').toString(),
        'https://8.8.8.8',
      );
    });

    test('搜索词走必应搜索并编码', () {
      expect(
        MoliBrowserUrl.resolveInput('茉莉阅读').toString(),
        'https://www.bing.com/search?q=%E8%8C%89%E8%8E%89%E9%98%85%E8%AF%BB',
      );
      expect(
        MoliBrowserUrl.resolveInput('hello world').toString(),
        'https://www.bing.com/search?q=hello+world',
      );
      // 单标签词、残缺 IP 都不是网址。
      expect(MoliBrowserUrl.resolveInput('flutter').host, 'www.bing.com');
      expect(MoliBrowserUrl.resolveInput('1.2.3').host, 'www.bing.com');
      expect(MoliBrowserUrl.resolveInput('999.1.1.1').host, 'www.bing.com');
    });

    test('非 http/https scheme 不直接加载，按搜索词处理', () {
      for (final input in [
        'javascript:alert(1)',
        'data:text/html,hi',
        'file:///etc/passwd',
        'intent://scan#Intent;scheme=zxing;end',
      ]) {
        final uri = MoliBrowserUrl.resolveInput(input);
        expect(uri.host, 'www.bing.com', reason: input);
        expect(uri.queryParameters['q'], input, reason: input);
      }
      expect(
        MoliBrowserUrl.resolveInput('about:blank').toString(),
        'about:blank',
      );
    });
  });

  group('MoliBrowserUrl.bingSearch / isLoadable', () {
    test('必应搜索拼装', () {
      expect(
        MoliBrowserUrl.bingSearch('a&b=c').toString(),
        'https://www.bing.com/search?q=a%26b%3Dc',
      );
    });

    test('只有 http/https/about 可加载', () {
      expect(MoliBrowserUrl.isLoadable(Uri.parse('https://a.com')), isTrue);
      expect(MoliBrowserUrl.isLoadable(Uri.parse('http://a.com')), isTrue);
      expect(MoliBrowserUrl.isLoadable(Uri.parse('about:blank')), isTrue);
      expect(MoliBrowserUrl.isLoadable(Uri.parse('intent://scan')), isFalse);
      expect(
        MoliBrowserUrl.isLoadable(Uri.parse('javascript:alert(1)')),
        isFalse,
      );
    });
  });
}
