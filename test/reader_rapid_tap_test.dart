import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/app.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/features/reader/reader_screen.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:moli_reader/widgets/book_cover.dart';
import 'package:moli_reader/widgets/edge_blur_band.dart';
import 'package:provider/provider.dart';

void main() {
  late AppDatabase db;
  late LibraryRepository repo;
  late LibraryController controller;

  setUp(() {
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

  testWidgets(
    'rapid taps: burst turns fast without dropping, spaced taps turn',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      // One long chapter with far more than five pages.
      final text = StringBuffer('第一章 连点测试\n\n');
      for (var i = 0; i < 90; i++) {
        text.writeln(
          '这是第${i + 1}段。茉莉在窗边慢慢翻着旧书，'
          '纸页间有淡淡的香气，窗外的雨声一阵一阵，像谁在远处轻轻敲着门。'
          '她把这一页读完，又忍不住再读一遍，心里想着明天要去的地方。',
        );
        text.writeln();
      }
      await tester.runAsync(() async {
        final outcome = await controller.importData([
          ImportFileData(
            name: '连点测试.txt',
            bytes: Uint8List.fromList(utf8.encode(text.toString())),
          ),
        ]);
        expect(outcome.single.status, ImportStatus.imported);
      });

      await tester.pumpWidget(
        ChangeNotifierProvider<LibraryController>.value(
          value: controller,
          child: const MoliApp(),
        ),
      );
      await tester.pump();
      await tester.pumpAndSettle(const Duration(milliseconds: 80));

      // Shelf: always-on top/bottom edge blur, no Hero flight.
      expect(find.byType(EdgeBlurBand), findsNWidgets(2));
      expect(
        find.byWidgetPredicate(
          (w) =>
              w is Hero &&
              w.tag is String &&
              (w.tag as String).startsWith('book-cover'),
        ),
        findsNothing,
      );

      await tester.tap(find.byType(BookCover).first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      expect(find.byType(ReaderScreen), findsOneWidget);
      // Reader: blur bands are on even though the menu chrome is hidden.
      expect(find.byType(EdgeBlurBand), findsNWidgets(2));
      expect(
        find.byWidgetPredicate(
          (w) =>
              w is Hero &&
              w.tag is String &&
              (w.tag as String).startsWith('book-cover'),
        ),
        findsNothing,
      );
      expect(tester.takeException(), isNull);

      double page() =>
          tester.widget<PageView>(find.byType(PageView)).controller!.page!;
      expect(page(), 0);

      // Five rapid forward taps 30 ms apart (1.0.19): burst
      // turns run at 90ms and no tap is dropped.
      for (var i = 0; i < 5; i++) {
        await tester.tapAt(const Offset(360, 420));
        await tester.pump(const Duration(milliseconds: 30));
      }
      await tester.pumpAndSettle(const Duration(milliseconds: 40));
      expect(page(), 5, reason: 'burst: every tap turns');
      // No bounce-back / late turns after settling.
      await tester.pump(const Duration(milliseconds: 600));
      expect(page(), 5);
      // Spaced taps (past one animation) each turn exactly one page.
      for (var i = 0; i < 3; i++) {
        await tester.tapAt(const Offset(360, 420));
        await tester.pumpAndSettle(const Duration(milliseconds: 40));
      }
      expect(page(), 8, reason: 'spaced taps turn one page each');
      final bookId = controller.allItems.single.book.id;
      final progress = await repo.getProgress(bookId);
      expect(progress, isNotNull);
      expect(
        progress!.blockIndex > 0 || progress.charOffset > 0,
        isTrue,
        reason: 'settled page anchor should be persisted',
      );

      // Three rapid backward taps: all three turn.
      for (var i = 0; i < 3; i++) {
        await tester.tapAt(const Offset(30, 420));
        await tester.pump(const Duration(milliseconds: 30));
      }
      await tester.pumpAndSettle(const Duration(milliseconds: 40));
      expect(page(), 5, reason: 'backward burst: every tap turns');
      await tester.tapAt(const Offset(30, 420));
      await tester.pumpAndSettle(const Duration(milliseconds: 40));
      expect(page(), 4);

      // Mixed directions in quick succession: +1 +1 -1 +1 from page 4,
      // every tap turns (1.0.19), landing on page 6.
      for (final x in [360.0, 360.0, 30.0, 360.0]) {
        await tester.tapAt(Offset(x, 420));
        await tester.pump(const Duration(milliseconds: 20));
      }
      await tester.pumpAndSettle(const Duration(milliseconds: 40));
      expect(page(), 6);
      expect(tester.takeException(), isNull);
    },
  );
}
