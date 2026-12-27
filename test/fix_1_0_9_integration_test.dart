// 1.0.9 integration wiring: root-page cross-fade with state
// preservation, pick-batch failures merged into outcomes, and
// per-book import progress reaching the controller/UI.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/library/backup_actions.dart';
import 'package:moli_reader/features/library/book_file_picker.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/features/library/library_screen.dart';
import 'package:moli_reader/features/library/settings_screen.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:moli_reader/import/parsed_book.dart';
import 'package:moli_reader/widgets/moli_sheet.dart';
import 'package:provider/provider.dart';

String _txt(String title) =>
    '第一章 开始\n$title 的故事从这里开始，窗外的风很轻。\n'
    '第二章 继续\n他们沿着河边慢慢走，聊起许多旧事。\n';

void main() {
  late AppDatabase db;
  late LibraryRepository repo;
  late LibraryController controller;
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('moli_109_integration');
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

  group('pick batch failures', () {
    test('decodeBatch keeps error entries as failures', () {
      final batch = NativeBookPicker.decodeBatch([
        {
          'name': '好书.txt',
          'path': '/tmp/好书.txt',
          'uri': '',
          'persistable': false,
          'size': 10,
        },
        {
          'name': '大书.epub',
          'path': '',
          'uri': '',
          'persistable': false,
          'size': 0,
          'error': '「大书.epub」太大了，已跳过',
          'errorCode': 'too_large',
        },
      ]);
      expect(batch.files, hasLength(1));
      expect(batch.failures, hasLength(1));
      final outcome = batch.failures.single.toOutcome();
      expect(outcome.status, ImportStatus.failed);
      expect(outcome.failureKind, BookImportFailureKind.tooLarge);
      expect(outcome.message, contains('大书.epub'));
    });

    test('failures merge into importNativeFiles outcomes', () async {
      final file = File('${dir.path}/incoming.txt');
      await file.writeAsString(_txt('甲'));
      final outcomes = await controller.importNativeFiles(
        [
          PickedBookFile(
            name: '甲.txt',
            path: file.path,
            size: await file.length(),
          ),
        ],
        failures: const [
          PickBatchFailure(
            name: '乙.epub',
            message: '「乙.epub」太大了，已跳过',
            code: 'too_large',
          ),
        ],
      );
      expect(outcomes, hasLength(2));
      expect(outcomes.first.isSuccess, isTrue);
      expect(outcomes.last.status, ImportStatus.failed);
      expect(outcomes.last.message, contains('乙.epub'));
      expect(controller.importProgress, isNull);
    });

    test('failures-only batch is not a silent cancel', () async {
      final outcomes = await controller.importNativeFiles(
        const [],
        failures: const [
          PickBatchFailure(
            name: '空.txt',
            message: '「空.txt」是空的或无法读取，已跳过',
            code: 'empty',
          ),
        ],
      );
      expect(outcomes.single.status, ImportStatus.failed);
      expect(outcomes.single.failureKind, BookImportFailureKind.empty);
    });
  });

  group('import progress', () {
    test('controller sees i/n started+finished per book', () async {
      final seen = <String>[];
      void listener() {
        final p = controller.debugImportProgressRaw;
        if (p != null) seen.add('${p.index}/${p.total} ${p.phase.name}');
      }

      controller.addListener(listener);
      addTearDown(() => controller.removeListener(listener));
      final outcomes = await controller.importData([
        ImportFileData(name: '甲.txt', bytes: utf8.encode(_txt('甲'))),
        ImportFileData(name: '乙.txt', bytes: utf8.encode(_txt('乙'))),
      ]);
      expect(outcomes.where((o) => o.isSuccess), hasLength(2));
      expect(
        seen,
        containsAllInOrder([
          '1/2 started',
          '1/2 finished',
          '2/2 started',
          '2/2 finished',
        ]),
      );
      expect(controller.importProgress, isNull);
      expect(controller.importing, isFalse);
    });
  });

  group('root page cross-fade', () {
    Future<void> pumpShell(WidgetTester tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        ChangeNotifierProvider<LibraryController>.value(
          value: controller,
          child: MaterialApp(
            theme: MoliTheme.light(),
            home: const LibraryScreen(),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
    }

    testWidgets('fade blends both pages, state survives, rest offstage', (
      tester,
    ) async {
      await pumpShell(tester);
      await tester.runAsync(() => controller.importSample());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.enterText(find.byType(TextField), '茉莉');
      await tester.pump(const Duration(milliseconds: 300));

      // At rest the inactive root is offstage (IndexedStack parity).
      expect(find.byType(SettingsScreen), findsNothing);
      expect(find.byKey(const ValueKey('root-shelf')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('moli-bottom-bar-item-设置')));
      await tester.pump();
      // Mid-fade (100ms of the 450ms FadeForwards rootSwitch,
      // 1.0.10 unified timing): both pages are
      // onstage and partially transparent — a real cross-fade.
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byType(SettingsScreen), findsOneWidget);
      final opacities = tester
          .widgetList<AnimatedOpacity>(find.byType(AnimatedOpacity))
          .map((w) => w.opacity)
          .toList();
      expect(opacities, containsAll(<double>[0, 1]));
      expect(
        tester
            .widgetList<Opacity>(find.byType(Opacity))
            .any((w) => w.opacity > 0 && w.opacity < 1),
        isTrue,
        reason: 'mid-fade opacity should be between 0 and 1',
      );

      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(SettingsScreen), findsOneWidget);
      expect(find.byKey(const ValueKey('root-shelf')), findsNothing);

      // Back to the shelf: search text survived the round trip.
      await tester.tap(find.byKey(const ValueKey('moli-bottom-bar-item-书架')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byType(SettingsScreen), findsNothing);
      final field = tester.widget<TextField>(find.byType(TextField));
      expect(field.controller!.text, '茉莉');
      expect(tester.takeException(), isNull);
    }, skip: true);

    testWidgets('bottom bar uses semantic card + accent', (tester) async {
      await pumpShell(tester);
      final bar = tester.widget<DecoratedBox>(
        find
            .descendant(
              of: find.byKey(const ValueKey('moli-bottom-bar')),
              matching: find.byType(DecoratedBox),
            )
            .first,
      );
      final decoration = bar.decoration as BoxDecoration;
      expect(decoration.color, MoliSemanticColors.light.card);
      expect(decoration.boxShadow, MoliShadow.floating(Brightness.light));
      final shelfIcon = tester.widget<Icon>(
        find.byIcon(Icons.auto_stories_rounded),
      );
      expect(shelfIcon.color, MoliSemanticColors.light.accent);
    }, skip: true);
  });

  group('sheet heading alignment', () {
    testWidgets('backup sheet title and body share sheetInset', (tester) async {
      late BuildContext pageContext;
      await tester.pumpWidget(
        MaterialApp(
          theme: MoliTheme.light(),
          home: Builder(
            builder: (context) {
              pageContext = context;
              return const Scaffold(body: SizedBox.expand());
            },
          ),
        ),
      );
      unawaited(showBackupSheet(pageContext, repository: repo));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      final heading = tester.getRect(find.byType(SheetHeading));
      final title = tester.getRect(find.text('数据备份与恢复'));
      final body = tester.getRect(
        find.byKey(const ValueKey('backup-export-zip')),
      );
      // Inside the floating sheet card, heading title and body
      // share the sheetInset left edge (was 22+24 vs 22).
      expect(title.left - heading.left, MoliSpace.sheetInset);
      expect(body.left, title.left);
      // Menu-drawer shape: big title + actions only — no English
      // overline, no explanatory small print, plain import label.
      expect(find.text('BACKUP'), findsNothing);
      expect(find.textContaining('把书籍、进度、书签'), findsNothing);
      expect(find.text('导出完整备份（ZIP）'), findsOneWidget);
      expect(find.text('导入备份'), findsOneWidget);
      expect(find.text('导入备份（ZIP / 旧版 JSON）'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });
}
