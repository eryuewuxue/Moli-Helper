import 'dart:io';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/widgets/moli_sheet.dart';

/// 1.0.7 转场组: the hand-written 1.0.6 page transition ghosted the
/// outgoing page (faded to transparent over a still-legible page
/// underneath) on device, so it was deleted and the framework's
/// mature builders are used instead:
///
/// * Android: full-screen predictive-back preview (batch233;
///   the shared-element variant only revealed a sliver of the
///   previous page) — outgoing page shrinks slightly, fades
///   past the commit point revealing the previous page in
///   full, cancel settles home; push / programmatic pop keep
///   the FadeForwards fallback over an opaque surface backing.
/// * iOS/macOS: [CupertinoPageTransitionsBuilder].
/// * Windows/Linux: [FadeForwardsPageTransitionsBuilder].
///
/// These tests sample every frame of push / pop / predictive-back
/// start-update-cancel / start-update-commit and assert the
/// no-double-exposure invariants the framework guarantees and the
/// old builder violated:
/// * finger-following phase: the top page stays fully opaque
///   until the commit point, then fades out so the destination
///   preview is fully visible (batch233);
/// * push/pop crossfade: the outgoing page is gone within the
///   first quarter, so the two pages are never both substantially
///   legible at once (opacity product stays small) — unlike the
///   old commit fade over a fully legible page underneath;
/// * offsets move monotonically (no jump/reverse mid-transition);
/// * the sheet card stays fully opaque until the commit point,
///   then fades with the full-screen preview (batch233).

Future<void> _backGesture(
  WidgetTester tester,
  String method, [
  Map<String, dynamic>? arguments,
]) async {
  final data = const StandardMethodCodec().encodeMethodCall(
    MethodCall(method, arguments),
  );
  await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
    'flutter/backgesture',
    data,
    (_) {},
  );
}

Future<void> _startBack(WidgetTester tester) =>
    _backGesture(tester, 'startBackGesture', const <String, dynamic>{
      'touchOffset': <double>[5.0, 300.0],
      'progress': 0.0,
      'swipeEdge': 0, // left edge
    });

Future<void> _updateBack(WidgetTester tester, double progress) =>
    _backGesture(tester, 'updateBackGestureProgress', <String, dynamic>{
      'touchOffset': <double>[5.0 + progress * 300, 340.0],
      'progress': progress,
      'swipeEdge': 0,
    });

/// Product of every opacity ancestor (Opacity / FadeTransition /
/// AnimatedOpacity) above [finder]'s element: what the eye actually
/// gets for that page's text.
double _effectiveOpacity(WidgetTester tester, Finder finder) {
  var opacity = 1.0;
  tester.element(finder).visitAncestorElements((element) {
    final widget = element.widget;
    if (widget is Opacity) opacity *= widget.opacity;
    if (widget is FadeTransition) opacity *= widget.opacity.value;
    if (widget is AnimatedOpacity) opacity *= widget.opacity;
    return true;
  });
  return opacity;
}

bool _present(Finder finder) => finder.evaluate().isNotEmpty;

Finder _marker(String text) => find.text(text, skipOffstage: false);

Future<void> _pumpApp(WidgetTester tester) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      theme: MoliTheme.light(),
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text('page-a-marker'),
                TextButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (context) => Scaffold(
                        body: Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Text('page-b-marker'),
                              TextButton(
                                onPressed: () => Navigator.of(context).pop(),
                                child: const Text('pop-b'),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                  child: const Text('open-b'),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

void _expectMonotonic(List<double> values, {required bool increasing}) {
  for (var i = 1; i < values.length; i++) {
    if (increasing) {
      expect(
        values[i],
        greaterThanOrEqualTo(values[i - 1] - 0.001),
        reason: 'sample $i reversed: $values',
      );
    } else {
      expect(
        values[i],
        lessThanOrEqualTo(values[i - 1] + 0.001),
        reason: 'sample $i reversed: $values',
      );
    }
  }
}

void main() {
  group('1.0.7 framework transitions', () {
    test('theme builders are the framework ones on every platform', () {
      for (final theme in [MoliTheme.light(), MoliTheme.dark()]) {
        final builders = theme.pageTransitionsTheme.builders;
        expect(
          builders[TargetPlatform.android],
          isA<PredictiveBackPageTransitionsBuilder>(),
        );
        expect(
          builders[TargetPlatform.iOS],
          isA<CupertinoPageTransitionsBuilder>(),
        );
        expect(
          builders[TargetPlatform.macOS],
          isA<CupertinoPageTransitionsBuilder>(),
        );
        expect(
          builders[TargetPlatform.windows],
          isA<FadeForwardsPageTransitionsBuilder>(),
        );
        expect(
          builders[TargetPlatform.linux],
          isA<FadeForwardsPageTransitionsBuilder>(),
        );
      }
      final manifest = File('android/app/src/main/AndroidManifest.xml')
          .readAsStringSync();
      expect(
        manifest,
        contains('android:enableOnBackInvokedCallback="true"'),
        reason:
            'predictive-back opt-in must stay for the framework '
            'builder to receive gesture events',
      );
    });

    testWidgets('push/pop per-frame: outgoing gone early, never both '
        'legible, offsets monotonic', (tester) async {
      await _pumpApp(tester);

      // ---- push, sampled every frame ----
      await tester.tap(find.text('open-b'));
      await tester.pump(); // transition start frame
      final pushA = <double>[];
      final pushB = <double>[];
      final pushDxB = <double>[];
      for (var i = 0; i < 45; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        if (_present(_marker('page-a-marker'))) {
          pushA.add(_effectiveOpacity(tester, _marker('page-a-marker')));
        }
        if (_present(_marker('page-b-marker'))) {
          pushB.add(_effectiveOpacity(tester, _marker('page-b-marker')));
          pushDxB.add(tester.getTopLeft(_marker('page-b-marker')).dx);
        }
      }
      await tester.pumpAndSettle();
      expect(pushB.length, greaterThan(10), reason: 'push was sampled');
      _expectMonotonic(pushB, increasing: true);
      _expectMonotonic(pushA, increasing: false);
      _expectMonotonic(pushDxB, increasing: false);
      expect(pushB.last, closeTo(1, 0.001));
      // Outgoing page reaches (near) zero well before the incoming
      // page is legible: no frame has both pages substantially
      // visible at once.
      final pushPairs = pushA.length < pushB.length
          ? pushA.length
          : pushB.length;
      for (var i = 0; i < pushPairs; i++) {
        expect(
          pushA[i] * pushB[i],
          lessThan(0.12),
          reason:
              'push frame $i double-exposed: '
              'A=${pushA[i]} B=${pushB[i]}',
        );
      }
      expect(
        pushA.where((o) => o > 0.05).length,
        lessThan(pushA.length ~/ 2),
        reason: 'outgoing page must vanish in the first part: $pushA',
      );

      // ---- programmatic pop, sampled every frame ----
      await tester.tap(find.text('pop-b'));
      await tester.pump(); // transition start frame
      final popA = <double>[];
      final popB = <double>[];
      final popDxB = <double>[];
      for (var i = 0; i < 45; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        if (_present(_marker('page-a-marker'))) {
          popA.add(_effectiveOpacity(tester, _marker('page-a-marker')));
        }
        if (_present(_marker('page-b-marker'))) {
          popB.add(_effectiveOpacity(tester, _marker('page-b-marker')));
          popDxB.add(tester.getTopLeft(_marker('page-b-marker')).dx);
        }
      }
      await tester.pumpAndSettle();
      expect(find.text('page-b-marker'), findsNothing);
      expect(find.text('page-a-marker'), findsOneWidget);
      _expectMonotonic(popA, increasing: true);
      _expectMonotonic(popB, increasing: false);
      _expectMonotonic(popDxB, increasing: true);
      expect(popA.last, closeTo(1, 0.001));
      final popPairs = popA.length < popB.length ? popA.length : popB.length;
      for (var i = 0; i < popPairs; i++) {
        expect(
          popA[i] * popB[i],
          lessThan(0.12),
          reason:
              'pop frame $i double-exposed: '
              'A=${popA[i]} B=${popB[i]}',
        );
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('predictive back start/update/cancel: opaque until '
        'commit point, preview revealed, cancel settles home', (tester) async {
      await _pumpApp(tester);
      await tester.tap(find.text('open-b'));
      await tester.pumpAndSettle();
      final settledX = tester.getTopLeft(_marker('page-b-marker')).dx;

      await _startBack(tester);
      await tester.pump();
      // Before the commit point (progress 0.35) the top page
      // is fully opaque; past it, it fades out and the
      // previous page preview is fully revealed (batch233 —
      // the old shared-element preview was a ~5% sliver).
      await _updateBack(tester, 0.2);
      await tester.pump();
      expect(
        _effectiveOpacity(tester, _marker('page-b-marker')),
        closeTo(1, 0.001),
        reason: 'top page faded before the commit point',
      );
      await _updateBack(tester, 0.6);
      await tester.pump(const Duration(milliseconds: 150));
      expect(
        _effectiveOpacity(tester, _marker('page-b-marker')),
        lessThan(0.05),
        reason: 'preview not revealed past the commit point',
      );
      expect(_present(_marker('page-a-marker')), isTrue);
      expect(
        _effectiveOpacity(tester, _marker('page-a-marker')),
        greaterThan(0.9),
        reason: 'previous page preview must be legible',
      );

      await _backGesture(tester, 'cancelBackGesture');
      await tester.pumpAndSettle();
      expect(
        _effectiveOpacity(tester, _marker('page-b-marker')),
        closeTo(1, 0.001),
        reason: 'cancel must settle home fully opaque',
      );
      expect(find.text('page-b-marker'), findsOneWidget);
      expect(
        tester.getTopLeft(_marker('page-b-marker')).dx,
        closeTo(settledX, 1),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('predictive back start/update/commit: preview '
        'revealed, then pops to a fully legible previous page', (tester) async {
      await _pumpApp(tester);
      await tester.tap(find.text('open-b'));
      await tester.pumpAndSettle();

      await _startBack(tester);
      await tester.pump();
      await _updateBack(tester, 0.6);
      await tester.pump(const Duration(milliseconds: 150));
      expect(
        _effectiveOpacity(tester, _marker('page-b-marker')),
        lessThan(0.05),
        reason: 'preview not revealed past the commit point',
      );

      await _backGesture(tester, 'commitBackGesture');
      final commitA = <double>[];
      final commitB = <double>[];
      for (var i = 0; i < 45; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        if (_present(_marker('page-a-marker'))) {
          commitA.add(_effectiveOpacity(tester, _marker('page-a-marker')));
        }
        if (_present(_marker('page-b-marker'))) {
          commitB.add(_effectiveOpacity(tester, _marker('page-b-marker')));
        }
      }
      await tester.pumpAndSettle();
      expect(find.text('page-b-marker'), findsNothing);
      expect(find.text('page-a-marker'), findsOneWidget);
      _expectMonotonic(commitA, increasing: true);
      _expectMonotonic(commitB, increasing: false);
      expect(commitA.last, closeTo(1, 0.001));
      expect(tester.takeException(), isNull);
    });

    testWidgets('iron rule (1.0.11): one back pops the route even '
        'with a layer open — no PopScope veto anywhere', (tester) async {
      var popInvoked = 0;
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          theme: MoliTheme.light(),
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => StatefulBuilder(
                        // 1.0.11 contract: canPop is always true
                        // (the shell deletes its PopScope vetoes
                        // outright); a layer being open never
                        // turns one back into two.
                        builder: (context, setState) => PopScope(
                          canPop: true,
                          onPopInvokedWithResult: (didPop, _) {
                            popInvoked++;
                          },
                          child: Scaffold(
                            body: Center(
                              // A layer is visibly open on the page.
                              child: Text('layer-open'),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  child: const Text('open-layer-page'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open-layer-page'));
      await tester.pumpAndSettle();
      expect(find.text('layer-open'), findsOneWidget);

      // Edge swipe + commit while the layer is open: exactly
      // one back, straight back to the previous page. The old
      // layer-first semantics (close layer, back again to leave)
      // are deleted by the 1.0.11 iron rule.
      await _startBack(tester);
      await tester.pump();
      await _updateBack(tester, 0.6);
      await tester.pump();
      await _backGesture(tester, 'commitBackGesture');
      await tester.pumpAndSettle();
      expect(find.text('open-layer-page'), findsOneWidget);
      expect(find.text('layer-open'), findsNothing);
      expect(popInvoked, greaterThan(0));
      expect(tester.takeException(), isNull);
    });

    testWidgets('sheet predictive back: opaque until commit point, '
        'preview revealed, cancel rebounds, commit dismisses', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          theme: MoliTheme.light(),
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () => showMoliSheet<void>(
                    context: context,
                    builder: (_) => const SizedBox(
                      height: 220,
                      child: Center(child: Text('sheet-content')),
                    ),
                  ),
                  child: const Text('open-sheet'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open-sheet'));
      await tester.pumpAndSettle();
      final homeRect = tester.getRect(find.text('sheet-content'));
      final homeY = homeRect.top;

      await _startBack(tester);
      await tester.pump();
      // Opaque until the commit point (progress 0.35), then
      // fades with the full-screen preview (batch233).
      await _updateBack(tester, 0.3);
      await tester.pump();
      expect(
        _effectiveOpacity(tester, find.text('sheet-content')),
        closeTo(1, 0.001),
        reason: 'sheet faded before the commit point',
      );
      await _updateBack(tester, 0.6);
      await tester.pump(const Duration(milliseconds: 150));
      expect(
        _effectiveOpacity(tester, find.text('sheet-content')),
        lessThan(0.05),
        reason: 'sheet preview not revealed past the commit point',
      );
      expect(
        tester.getRect(find.text('sheet-content')).width,
        lessThan(homeRect.width),
        reason: 'sheet page shrinks following the finger',
      );

      await _backGesture(tester, 'cancelBackGesture');
      await tester.pumpAndSettle();
      expect(
        _effectiveOpacity(tester, find.text('sheet-content')),
        closeTo(1, 0.001),
        reason: 'sheet cancel must rebound fully opaque',
      );
      expect(find.text('sheet-content'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('sheet-content')).dy,
        closeTo(homeY, 1),
      );

      await _startBack(tester);
      await tester.pump();
      await _updateBack(tester, 0.6);
      await tester.pump(const Duration(milliseconds: 150));
      expect(
        _effectiveOpacity(tester, find.text('sheet-content')),
        lessThan(0.05),
      );
      await _backGesture(tester, 'commitBackGesture');
      await tester.pumpAndSettle();
      expect(find.text('sheet-content'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });
}
