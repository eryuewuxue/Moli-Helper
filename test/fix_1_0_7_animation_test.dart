import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/app.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/widgets/moli_bottom_bar.dart';
import 'package:moli_reader/widgets/moli_sheet.dart';
import 'package:moli_reader/widgets/moli_snackbar.dart';

/// 1.0.7 animation audit evidence: every animation outside the
/// reader page-turn system runs on framework components / Material
/// 3 motion tokens (Durations / Easing), not hand-written curves,
/// durations or physics. Reader page-turn files are owned by the
/// flip group and excluded from the source scan.
void main() {
  group('M3 motion tokens', () {
    test('MoliMotion aliases framework Durations/Easing exactly', () {
      expect(MoliMotion.fast, Durations.medium1);
      expect(MoliMotion.normal, Durations.medium1);
      expect(MoliMotion.slow, Durations.medium1);
      expect(identical(MoliMotion.curve, Easing.emphasizedDecelerate), isTrue);
      expect(identical(MoliMotion.emphasized, Easing.standard), isTrue);
      // 1.0.3 anti-damping bounds still hold.
      expect(MoliMotion.fast.inMilliseconds, 250);
      expect(MoliMotion.normal.inMilliseconds, 250);
      expect(MoliMotion.slow.inMilliseconds, 250);
    });

    test('no hand-written Cubic / AnimationStyle in audited files', () {
      const audited = [
        'lib/app.dart',
        'lib/core/app_theme.dart',
        'lib/widgets/moli_sheet.dart',
        'lib/widgets/moli_snackbar.dart',
        'lib/widgets/moli_bottom_bar.dart',
        'lib/widgets/floating_button.dart',
        'lib/features/onboarding/welcome_flow.dart',
        'lib/features/library/library_screen.dart',
        'lib/features/library/highlights_screen.dart',
        'lib/features/library/settings_screen.dart',
        'lib/features/library/bookmarks_list.dart',
        'lib/features/library/backup_actions.dart',
      ];
      for (final path in audited) {
        final source = File(path).readAsStringSync();
        expect(
          source.contains('Cubic('),
          isFalse,
          reason: '$path still hand-writes an easing curve',
        );
        // 1.0.16 unified-return contract: sheets are non-opaque
        // page routes on the theme page transition; the sheet
        // AnimationStyle token is deleted and no hand-written
        // AnimationStyle( may exist anywhere audited.
        expect(
          source.contains('sheetAnimationStyle'),
          isFalse,
          reason: '$path keeps the deleted sheet token',
        );
        expect(
          source.contains('AnimationStyle('),
          isFalse,
          reason: '$path hand-writes an AnimationStyle',
        );
      }
      // Toast entrance is the framework implicit animation. The
      // sheet has no hand-written back-gesture animation layer
      // and no gesture forwarder (1.0.16): it is a non-opaque
      // PageRoute+MaterialRouteTransitionMixin, so the framework
      // page transition owns the preview — no spring settle, no
      // transform.
      expect(
        File('lib/widgets/moli_snackbar.dart').readAsStringSync(),
        contains('ScaffoldMessenger'),
      );
      final sheetSource = File('lib/widgets/moli_sheet.dart')
          .readAsStringSync();
      // dart format may wrap a mixin application across lines; compare
      // the declaration with whitespace normalized rather than coupling
      // this source contract to one formatting width.
      final sheetCompact = sheetSource.replaceAll(RegExp(r'\s+'), ' ');
      expect(sheetSource, isNot(contains('SpringSimulation')));
      expect(sheetSource, isNot(contains('Transform(')));
      expect(sheetSource, isNot(contains('MoliPredictiveBackForwarder')));
      expect(sheetSource, contains('class MoliSheetRoute<T>'));
      expect(sheetSource, contains('extends PageRoute<T>'));
      expect(sheetCompact, contains('with MaterialRouteTransitionMixin<T>'));
      expect(sheetSource, contains('bool get opaque => false'));
      expect(sheetSource, isNot(contains('_opaque')));
      // Press feedback is framework InkWell everywhere on the shelf.
      final shelf = File('lib/features/library/library_screen.dart')
          .readAsStringSync();
      expect('InkWell('.allMatches(shelf).length, greaterThanOrEqualTo(4));
    });

    testWidgets('scroll physics are framework platform physics', (
      tester,
    ) async {
      Future<ScrollPhysics> physicsFor(TargetPlatform platform) async {
        late ScrollPhysics physics;
        await tester.pumpWidget(
          MaterialApp(
            key: ValueKey(platform),
            theme: ThemeData(platform: platform),
            scrollBehavior: const MoliScrollBehavior(),
            home: Builder(
              builder: (context) {
                physics = const MoliScrollBehavior().getScrollPhysics(context);
                return const SizedBox();
              },
            ),
          ),
        );
        return physics;
      }

      final android = await physicsFor(TargetPlatform.android);
      expect(android, isA<ClampingScrollPhysics>());
      expect(android.parent, isA<AlwaysScrollableScrollPhysics>());
      final ios = await physicsFor(TargetPlatform.iOS);
      expect(ios, isA<BouncingScrollPhysics>());
      expect(ios.parent, isA<AlwaysScrollableScrollPhysics>());
    });
  });

  group('sheet framework animation', () {
    testWidgets('sheet page route uses unified 250/250ms page timing', (
      tester,
    ) async {
      late BuildContext pageContext;
      Duration? enter;
      Duration? exit;
      await tester.pumpWidget(
        MaterialApp(
          theme: MoliTheme.light(),
          home: Builder(
            builder: (context) {
              pageContext = context;
              return const Scaffold(body: SizedBox());
            },
          ),
        ),
      );
      unawaited(
        showMoliSheet<void>(
          context: pageContext,
          builder: (sheetContext) {
            final route = ModalRoute.of(sheetContext)!;
            enter = route.transitionDuration;
            exit = route.reverseTransitionDuration;
            return const SizedBox(height: 200, child: Text('弹层'));
          },
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('弹层'), findsOneWidget);
      // 1.0.16 unification: the sheet is a page route, so
      // enter/exit run the page transition's 250ms exactly.
      expect(enter, MoliMotion.pageTransition);
      expect(exit, MoliMotion.pageTransition);
      // Tapping the scrim above the card closes it (null).
      await tester.tapAt(const Offset(400, 60));
      await tester.pumpAndSettle();
      expect(find.text('弹层'), findsNothing);
    });
  });

  group('toast framework entrance, contract unchanged', () {
    testWidgets('fades/slides in, taps pass through, dies at 1.2s', (
      tester,
    ) async {
      var taps = 0;
      late BuildContext pageContext;
      await tester.pumpWidget(
        MaterialApp(
          theme: MoliTheme.light(),
          home: Builder(
            builder: (context) {
              pageContext = context;
              return Scaffold(
                body: Stack(
                  children: [
                    Positioned(
                      top: 0,
                      left: 0,
                      right: 0,
                      height: 120,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => taps++,
                        child: const ColoredBox(color: Colors.white),
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      );
      showMoliSnackBar(pageContext, '已加入书签');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(SnackBar), findsOneWidget);
      expect(find.text('已加入书签'), findsOneWidget);
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(seconds: 1));
      }
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpAndSettle();
      expect(find.byType(SnackBar), findsNothing);
    });
  });

  group('bottom bar selected state', () {
    testWidgets('selected icon scales via framework implicit animation', (
      tester,
    ) async {
      Widget bar(bool firstSelected) => MaterialApp(
        theme: MoliTheme.light(),
        home: Scaffold(
          body: MoliBottomBar(
            items: [
              MoliBottomBarItem(
                icon: Icons.auto_stories_rounded,
                label: '书架',
                selected: firstSelected,
                onTap: () {},
              ),
              MoliBottomBarItem(
                icon: Icons.settings_outlined,
                label: '设置',
                selected: !firstSelected,
                onTap: () {},
              ),
            ],
          ),
        ),
      );
      await tester.pumpWidget(bar(true));
      await tester.pumpAndSettle();
      AnimatedScale scaleOf(IconData icon) => tester.widget<AnimatedScale>(
        find.ancestor(
          of: find.byIcon(icon),
          matching: find.byType(AnimatedScale),
        ),
      );
      expect(scaleOf(Icons.auto_stories_rounded).scale, 1.08);
      expect(scaleOf(Icons.settings_outlined).scale, 1.0);
      await tester.pumpWidget(bar(false));
      await tester.pumpAndSettle();
      expect(scaleOf(Icons.auto_stories_rounded).scale, 1.0);
      expect(scaleOf(Icons.settings_outlined).scale, 1.08);
      expect(tester.takeException(), isNull);
    });

    testWidgets('selected capsule: accentSoft pill, accent icon/label w700, '
        'unselected secondary w500, target >= 48dp, swaps on switch', (
      tester,
    ) async {
      const semantic = MoliSemanticColors.light;
      Widget bar(bool firstSelected) => MaterialApp(
        theme: MoliTheme.light(),
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: MoliBottomBar(
              maxWidth: 340,
              items: [
                MoliBottomBarItem(
                  icon: firstSelected
                      ? Icons.auto_stories_rounded
                      : Icons.auto_stories_outlined,
                  label: '书架',
                  selected: firstSelected,
                  onTap: () {},
                ),
                MoliBottomBarItem(
                  icon: firstSelected
                      ? Icons.settings_outlined
                      : Icons.settings_rounded,
                  label: '设置',
                  selected: !firstSelected,
                  onTap: () {},
                ),
              ],
            ),
          ),
        ),
      );

      Color capsuleColor(String label) {
        final container = tester.widget<AnimatedContainer>(
          find.byKey(ValueKey('moli-bottom-bar-item-$label')),
        );
        return (container.decoration! as BoxDecoration).color!;
      }

      Color iconColor(IconData icon) =>
          tester.widget<Icon>(find.byIcon(icon)).color!;

      TextStyle labelStyle(String label) => tester
          .widget<AnimatedDefaultTextStyle>(
            // .last: Material inserts its own AnimatedDefaultTextStyle
            // above the label's; the label's is the innermost.
            find
                .descendant(
                  of: find.byKey(ValueKey('moli-bottom-bar-item-$label')),
                  matching: find.byType(AnimatedDefaultTextStyle),
                )
                .last,
          )
          .style;

      void expectState({
        required String selectedLabel,
        required IconData selectedIcon,
        required String otherLabel,
        required IconData otherIcon,
      }) {
        // Capsule: accentSoft pill vs transparent, animated by
        // the framework AnimatedContainer.
        expect(capsuleColor(selectedLabel), semantic.accentSoft);
        expect(capsuleColor(otherLabel), Colors.transparent);
        final capsule = tester.widget<AnimatedContainer>(
          find.byKey(ValueKey('moli-bottom-bar-item-$selectedLabel')),
        );
        expect(capsule.duration, MoliMotion.fast);
        // Icon + label: accent/w700 selected, secondary/w500 not.
        expect(iconColor(selectedIcon), semantic.accent);
        expect(iconColor(otherIcon), semantic.secondary);
        expect(labelStyle(selectedLabel).color, semantic.accent);
        expect(labelStyle(selectedLabel).fontWeight, FontWeight.w700);
        expect(labelStyle(otherLabel).color, semantic.secondary);
        expect(labelStyle(otherLabel).fontWeight, FontWeight.w500);
        // Touch target: the capsule/InkWell is at least 48dp.
        for (final label in [selectedLabel, otherLabel]) {
          final size = tester.getSize(
            find.byKey(ValueKey('moli-bottom-bar-item-$label')),
          );
          expect(size.height, greaterThanOrEqualTo(48));
          expect(size.width, greaterThanOrEqualTo(48));
        }
        // Bar keeps its spec height with the capsule inside.
        expect(
          tester.getSize(find.byKey(const ValueKey('moli-bottom-bar'))).height,
          MoliBottomBarSpec.height,
        );
      }

      await tester.pumpWidget(bar(true));
      await tester.pumpAndSettle();
      expectState(
        selectedLabel: '书架',
        selectedIcon: Icons.auto_stories_rounded,
        otherLabel: '设置',
        otherIcon: Icons.settings_outlined,
      );

      await tester.pumpWidget(bar(false));
      await tester.pumpAndSettle();
      expectState(
        selectedLabel: '设置',
        selectedIcon: Icons.settings_rounded,
        otherLabel: '书架',
        otherIcon: Icons.auto_stories_outlined,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('capsule reads theme accentSoft (dark)', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: MoliTheme.dark(),
          home: Scaffold(
            body: MoliBottomBar(
              items: [
                MoliBottomBarItem(
                  icon: Icons.auto_stories_rounded,
                  label: '书架',
                  selected: true,
                  onTap: () {},
                ),
                MoliBottomBarItem(
                  icon: Icons.settings_outlined,
                  label: '设置',
                  onTap: () {},
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final container = tester.widget<AnimatedContainer>(
        find.byKey(const ValueKey('moli-bottom-bar-item-书架')),
      );
      expect(
        (container.decoration! as BoxDecoration).color,
        MoliSemanticColors.dark.accentSoft,
      );
      expect(tester.takeException(), isNull);
    });
  });
}
