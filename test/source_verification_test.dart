import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/features/browser/webview_cookies.dart';
import 'package:moli_reader/features/sources/legado_js_bridge.dart';
import 'package:moli_reader/features/sources/source_cookie_jar.dart';
import 'package:moli_reader/features/sources/source_verification.dart';

// 1x1 transparent PNG.
final Uint8List _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8Xw8AAwMCAO+ip1sAAAAASUVORK5CYII=',
);

void main() {
  group('verification replay bridge', () {
    test('prompt answer replays into the operation', () async {
      final ajaxCache = JsAjaxCache();
      final vCache = JsVerificationCache();
      var prompts = 0;
      var runs = 0;
      final result = await runWithAjaxReplay<String>(
        () async {
          runs++;
          return vCache.lookup(
            const JsVerificationRequest(imageUrl: 'https://e.com/c.png'),
          );
        },
        cache: ajaxCache,
        fetcher: (_) async => throw StateError('no ajax expected'),
        verificationCache: vCache,
        verificationHandler: (request) async {
          prompts++;
          expect(request.imageUrl, 'https://e.com/c.png');
          return ' 8k2p ';
        },
      );
      expect(result, '8k2p');
      expect(prompts, 1);
      expect(runs, 2);
    });

    test('cancel replays as a thrown error, prompt only once', () async {
      final vCache = JsVerificationCache();
      var prompts = 0;
      await expectLater(
        runWithAjaxReplay<String>(
          () async => vCache.lookup(
            const JsVerificationRequest(imageUrl: 'https://e.com/c.png'),
          ),
          cache: JsAjaxCache(),
          fetcher: (_) async => throw StateError('no ajax expected'),
          verificationCache: vCache,
          verificationHandler: (_) async {
            prompts++;
            return null;
          },
        ),
        throwsA(
          isA<JsAjaxFetchException>().having(
            (e) => e.message,
            'message',
            contains('取消'),
          ),
        ),
      );
      expect(prompts, 1);
    });

    test('no handler is an explicit error, not a hang', () async {
      final vCache = JsVerificationCache();
      await expectLater(
        runWithAjaxReplay<String>(
          () async => vCache.lookup(
            const JsVerificationRequest(imageUrl: 'https://e.com/c.png'),
          ),
          cache: JsAjaxCache(),
          fetcher: (_) async => throw StateError('no ajax expected'),
          verificationCache: vCache,
        ),
        throwsA(isA<StateError>()),
      );
    });
  });

  testWidgets('captcha sheet shows image, submit returns code', (tester) async {
    String? result;
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: FilledButton(
                onPressed: () async {
                  result = await showModalBottomSheet<String>(
                    context: context,
                    builder: (_) => SourceVerificationSheet(
                      imageUrl: 'https://e.com/c.png',
                      sourceName: '示例源',
                      imageBytesOverride: _png,
                    ),
                  );
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('source-verification-sheet')), findsOne);
    expect(find.byKey(const ValueKey('source-verification-image')), findsOne);
    await tester.enterText(
      find.byKey(const ValueKey('source-verification-input')),
      'a1b2',
    );
    await tester.tap(find.byKey(const ValueKey('source-verification-submit')));
    await tester.pumpAndSettle();
    expect(result, 'a1b2');
  });

  testWidgets('captcha sheet cancel returns null', (tester) async {
    String? result = 'unset';
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: FilledButton(
                onPressed: () async {
                  result = await showModalBottomSheet<String>(
                    context: context,
                    builder: (_) => SourceVerificationSheet(
                      imageUrl: 'https://e.com/c.png',
                      imageBytesOverride: _png,
                    ),
                  );
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('source-verification-cancel')));
    await tester.pumpAndSettle();
    expect(result, isNull);
  });

  test(
    'webview cookie channel value lands in jar incl. HttpOnly name',
    () async {
      WebViewCookies.overrideForTest = (url) async =>
          'session=abc; HttpOnlyToken=xyz';
      addTearDown(() => WebViewCookies.overrideForTest = null);
      final cookies = await WebViewCookies.getCookies('https://e.com/login');
      expect(cookies, contains('HttpOnlyToken=xyz'));
      final jar = SourceCookieJar();
      jar.storeFromJs(Uri.parse('https://e.com/login'), cookies!);
      expect(
        jar.headerFor(Uri.parse('https://e.com/')),
        contains('HttpOnlyToken=xyz'),
      );
    },
  );
}
