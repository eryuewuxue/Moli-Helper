// batch247：扩展登录跳转官网登录后，WebView Cookie 回读
// 同步进该扩展 jar（fetch/getCookie 带新登录态）。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/extensions/extension_runtime.dart';

void main() {
  ExtensionRuntime runtimeFor(Map<String, dynamic> backing) {
    return ExtensionRuntime(
      InstalledExtension(
        config: const ExtensionConfig(
          id: 'com.test.login',
          name: '登录测试',
          version: '1.0.0',
          type: 'book',
        ),
        script: 'var config={id:"com.test.login"};',
      ),
      loadStorage: () async => backing,
      saveStorage: (map) async {
        final copy = Map<String, dynamic>.of(map);
        backing
          ..clear()
          ..addAll(copy);
      },
    );
  }

  test('官网 Cookie 合并落盘：新值覆盖、预置保留、等号值完整', () async {
    final backing = <String, dynamic>{
      '__cookies': {'example.com': 'preset=1; session=old'},
    };
    final runtime = runtimeFor(backing);
    await runtime.syncBrowserCookies(
      Uri.parse('https://example.com/login'),
      'session=abc==; uid=42',
    );
    final header = await runtime.cookieHeaderForUrl('https://example.com/api');
    expect(header, contains('preset=1'));
    expect(header, contains('session=abc=='));
    expect(header, contains('uid=42'));
    expect(header, isNot(contains('session=old')));
    // 落盘 backing 同步更新，重启后仍在。
    expect(
      (backing['__cookies'] as Map)['example.com'],
      contains('session=abc=='),
    );
    // 登录跳转的中间域各自入 jar，不串 host。
    await runtime.syncBrowserCookies(
      Uri.parse('https://passport.example.net/auth'),
      'sso=xyz',
    );
    expect(
      await runtime.cookieHeaderForUrl('https://passport.example.net/'),
      'sso=xyz',
    );
    expect(
      await runtime.cookieHeaderForUrl('https://example.com/'),
      isNot(contains('sso=')),
    );
    // 空头串不冲掉已有登录态。
    await runtime.syncBrowserCookies(Uri.parse('https://example.com/'), '  ');
    expect(
      await runtime.cookieHeaderForUrl('https://example.com/'),
      contains('session=abc=='),
    );
  });

  test('接线：浏览器回读、原生原始头串、各入口 cookieSink、规则', () {
    String read(String path) => File(path).readAsStringSync();
    final browser = read('lib/features/browser/browser_screen.dart');
    expect(browser, contains('onCookiesChanged'));
    expect(browser, contains('_syncCookies'));
    expect(browser, contains('readWebViewCookieHeader'));
    final reader = read('lib/features/browser/webview_cookies.dart');
    expect(reader, contains('com.moli.reader/webview_cookies'));
    final native = read(
      'android/app/src/main/kotlin/com/moli/reader/moli_reader/MainActivity.kt',
    );
    expect(native, contains('CookieManager.getInstance()'));
    expect(native, contains('manager.getCookie(url)'));
    for (final path in [
      'lib/features/extensions/extension_login_sheet.dart',
      'lib/features/extensions/extension_panels.dart',
      'lib/features/extensions/extension_buttons.dart',
      'lib/features/extensions/extension_screens.dart',
      'lib/features/library/book_detail_screen.dart',
    ]) {
      expect(read(path), contains('cookieSink'), reason: path);
    }
    // moli.ui.openUrl 由运行时注入本扩展回调。
    expect(
      read('lib/features/extensions/extension_runtime.dart'),
      contains("'__cookieSink': syncBrowserCookies"),
    );
    final rules = read('docs/茉莉规则.md');
    expect(rules, contains('页面 Cookie 回读同步本扩展 jar'));
    expect(
      File('${Platform.environment['HOME']}/workspace/your_files/茉莉规则.md')
          .readAsStringSync(),
      rules,
    );
  });
}
