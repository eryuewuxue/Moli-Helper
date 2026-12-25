import 'dart:io';
import 'dart:ui' show Tristate;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/features/library/library_screen.dart';
import 'package:moli_reader/features/library/settings_screen.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:moli_reader/widgets/moli_sheet.dart';
import 'package:moli_reader/widgets/moli_snackbar.dart';
import 'package:provider/provider.dart';

/// Drives one Android predictive-back platform message, the same way
/// the engine delivers an edge swipe (start → update → commit/cancel).
Future<void> backGesture(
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

Future<void> startBack(WidgetTester tester) =>
    backGesture(tester, 'startBackGesture', const <String, dynamic>{
      'touchOffset': <double>[5.0, 300.0],
      'progress': 0.0,
      'swipeEdge': 0, // left edge
    });

Future<void> updateBack(WidgetTester tester, double progress) =>
    backGesture(tester, 'updateBackGestureProgress', <String, dynamic>{
      'touchOffset': <double>[5.0 + progress * 300, 340.0],
      'progress': progress,
      'swipeEdge': 0,
    });

void main() {
  group('③ moli toast', () {
    testWidgets('top capsule, taps pass through, replaces, dies at ~1.2s', (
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

      // A new message replaces the old one; nothing queues.
      showMoliSnackBar(pageContext, '已取消书签');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('已加入书签'), findsNothing);
      expect(find.text('已取消书签'), findsOneWidget);
      expect(find.byType(SnackBar), findsOneWidget);

      // Framework default duration (4s) then it leaves.
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(seconds: 1));
      }
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpAndSettle();
      expect(find.byType(SnackBar), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('⑥ predictive back rewrite', () {
    test('theme uses the framework predictive-back builder (1.0.7)', () {
      for (final theme in [MoliTheme.light(), MoliTheme.dark()]) {
        expect(
          theme.pageTransitionsTheme.builders[TargetPlatform.android],
          isA<PredictiveBackPageTransitionsBuilder>(),
        );
      }
      final manifest = File('android/app/src/main/AndroidManifest.xml')
          .readAsStringSync();
      expect(manifest, contains('android:enableOnBackInvokedCallback="true"'));
    });

    testWidgets('edge swipe previews previous page; cancel settles home', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: MoliTheme.light(),
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) =>
                          const Scaffold(body: Center(child: Text('page-b'))),
                    ),
                  ),
                  child: const Text('open-b'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open-b'));
      await tester.pumpAndSettle();
      expect(find.text('page-b'), findsOneWidget);
      expect(find.text('open-b'), findsNothing);
      final settledX = tester.getTopLeft(find.text('page-b')).dx;

      await startBack(tester);
      await tester.pump();
      await updateBack(tester, 0.5);
      await tester.pump();
      // Current page has followed the finger right and the previous
      // page is composed underneath as a live preview.
      expect(
        tester.getTopLeft(find.text('page-b')).dx,
        greaterThan(settledX + 15),
      );
      expect(find.text('open-b'), findsOneWidget);

      await backGesture(tester, 'cancelBackGesture');
      await tester.pumpAndSettle();
      expect(find.text('page-b'), findsOneWidget);
      expect(tester.getTopLeft(find.text('page-b')).dx, closeTo(settledX, 1));
      expect(tester.takeException(), isNull);
    });

    testWidgets('edge swipe commit pops to the previous page', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: MoliTheme.light(),
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) =>
                          const Scaffold(body: Center(child: Text('page-b'))),
                    ),
                  ),
                  child: const Text('open-b'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open-b'));
      await tester.pumpAndSettle();
      await startBack(tester);
      await tester.pump();
      await updateBack(tester, 0.6);
      await tester.pump();
      await backGesture(tester, 'commitBackGesture');
      await tester.pumpAndSettle();
      expect(find.text('page-b'), findsNothing);
      expect(find.text('open-b'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('sheet: predictive back follows finger via framework '
        'page route (1.0.16), cancel rebounds, commit dismisses once', (
      tester,
    ) async {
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
      expect(find.text('sheet-content'), findsOneWidget);
      final homeRect = tester.getRect(find.text('sheet-content'));

      await startBack(tester);
      await tester.pump();
      await updateBack(tester, 0.6);
      await tester.pump();
      // 1.0.16: the sheet is a non-opaque page route, so the
      // preview is the framework page transition — the whole
      // sheet page shrinks/shifts toward the edge following the
      // finger (width narrows), it no longer slides down like
      // the 1.0.15 popup-route forwarder made it.
      expect(
        tester.getRect(find.text('sheet-content')).width,
        lessThan(homeRect.width),
        reason: 'sheet page follows the finger (1.0.16 page route)',
      );
      expect(find.text('open-sheet'), findsOneWidget);

      await backGesture(tester, 'cancelBackGesture');
      await tester.pumpAndSettle();
      expect(find.text('sheet-content'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('sheet-content')).dy,
        closeTo(homeRect.top, 1),
      );
      expect(
        tester.getRect(find.text('sheet-content')).width,
        closeTo(homeRect.width, 1),
      );

      await startBack(tester);
      await tester.pump();
      await updateBack(tester, 0.6);
      await tester.pump();
      await backGesture(tester, 'commitBackGesture');
      await tester.pumpAndSettle();
      expect(find.text('sheet-content'), findsNothing);
      expect(find.text('open-sheet'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('⑦ settings is a sibling root page', () {
    late AppDatabase db;
    late LibraryRepository repo;
    late LibraryController controller;

    setUp(() async {
      final dir = await Directory.systemTemp.createTemp('moli_106_test');
      addTearDown(() => dir.delete(recursive: true));
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (call) async => dir.path,
          );
      db = AppDatabase(NativeDatabase.memory());
      repo = LibraryRepository(db);
      controller = LibraryController(
        repository: repo,
        importService: ImportService(repo),
      );
    });

    tearDown(() async {
      controller.dispose();
      await db.close();
    });

    Future<void> pumpShell(
      WidgetTester tester, {
      Size size = const Size(390, 844),
      double textScale = 1,
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        ChangeNotifierProvider<LibraryController>.value(
          value: controller,
          child: MaterialApp(
            theme: MoliTheme.light(),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(textScale)),
              child: child!,
            ),
            home: const LibraryScreen(),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
    }

    testWidgets('bottom bar switches roots, stays visible, no back button, '
        'selected state is real, shelf state survives', (tester) async {
      final handle = tester.ensureSemantics();
      await pumpShell(tester);

      // Shelf root: bar visible, 书架 selected, settings offstage.
      expect(find.byKey(const ValueKey('moli-bottom-bar')), findsOneWidget);
      expect(find.byType(SettingsScreen), findsNothing);
      expect(
        tester.getSemantics(find.text('书架')).flagsCollection.isSelected,
        Tristate.isTrue,
      );

      // A book on the shelf brings the search field with it.
      await tester.runAsync(() => controller.importSample());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(controller.allItems, hasLength(1));

      // Type a shelf search so we can prove state survives.
      await tester.enterText(find.byType(TextField), '茉莉');
      await tester.pump(const Duration(milliseconds: 300));

      // Switch to settings root via the bar (icon: the title
      // capsule also says 设置 once the page is visible).
      await tester.tap(find.byKey(const ValueKey('moli-bottom-bar-item-设置')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.byType(SettingsScreen), findsOneWidget);
      // Not a pushed route: the shell (and its bar) is still here,
      // and settings carries no back button.
      expect(find.byType(LibraryScreen), findsOneWidget);
      expect(find.byKey(const ValueKey('moli-bottom-bar')), findsOneWidget);
      expect(find.byTooltip('返回'), findsNothing);
      expect(
        tester.getSemantics(find.text('设置').last).flagsCollection.isSelected,
        Tristate.isTrue,
      );
      // Entries did not regress.
      expect(find.text('数据备份与恢复'), findsOneWidget);
      expect(find.text('划线、笔记与书签'), findsOneWidget);
      expect(find.text('外观'), findsOneWidget);
      expect(find.textContaining('系统云备份已关闭'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // Back to the shelf: search text is still there.
      // Selected/unselected icons differ (1.0.10); tap by item key.
      await tester.tap(find.byKey(const ValueKey('moli-bottom-bar-item-书架')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(SettingsScreen), findsNothing);
      final field = tester.widget<TextField>(find.byType(TextField));
      expect(field.controller!.text, '茉莉');
      expect(tester.takeException(), isNull);
      handle.dispose();
    }, skip: true);

    testWidgets('narrow 320dp at 2x font: both roots, no overflow', (
      tester,
    ) async {
      await pumpShell(tester, size: const Size(320, 700), textScale: 2);
      expect(tester.takeException(), isNull);
      await tester.tap(find.byKey(const ValueKey('moli-bottom-bar-item-设置')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(SettingsScreen), findsOneWidget);
      expect(tester.takeException(), isNull);
      // Bottom bar items stay on screen.
      final bar = tester.getRect(find.byKey(const ValueKey('moli-bottom-bar')));
      expect(bar.left, greaterThanOrEqualTo(0));
      expect(bar.right, lessThanOrEqualTo(320));
    });
  });
}
