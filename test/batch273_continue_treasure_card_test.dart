// batch273：宝藏页继续阅读大卡片文案改「继续寻宝」
// （顶部 · 继续寻宝 ·、按钮 ▶ 继续寻宝、语义同步）；
// 详情页/长按菜单等其它位置不改，已读% 不改。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/app.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:provider/provider.dart';

void main() {
  testWidgets('继续寻宝卡片文案与截图', (tester) async {
    late final Directory dir;
    late final AppDatabase db;
    late final LibraryController controller;
    await tester.runAsync(() async {
      dir = await Directory.systemTemp.createTemp('moli_b273');
      addTearDown(() => dir.delete(recursive: true));
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (call) async => dir.path,
          );
      db = AppDatabase(NativeDatabase.memory());
      final repo = LibraryRepository(db);
      controller = LibraryController(
        repository: repo,
        importService: ImportService(repo),
      );
      addTearDown(() async {
        controller.dispose();
        await db.close();
      });
      await db
          .into(db.books)
          .insert(
            BooksCompanion.insert(
              id: 'b273',
              title: '茉莉与旧书页',
              author: const Value('沈知白'),
              format: 'txt',
              fileName: 'b273.txt',
              totalWords: const Value(123456),
              addedAt: 1000,
              lastOpenedAt: const Value(2000),
            ),
          );
      for (var i = 0; i < 3; i++) {
        await db
            .into(db.chapters)
            .insert(
              ChaptersCompanion.insert(
                bookId: 'b273',
                idx: i,
                title: '第${i + 1}章',
                blocksJson: '[]',
                wordCount: const Value(100),
              ),
            );
      }
      await repo.saveProgress(
        bookId: 'b273',
        chapterIndex: 1,
        blockIndex: 0,
        charOffset: 0,
        percent: 0.01,
        finished: false,
      );
    });
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final boundary = GlobalKey();
    await tester.pumpWidget(
      ChangeNotifierProvider<LibraryController>.value(
        value: controller,
        child: RepaintBoundary(key: boundary, child: const MoliApp()),
      ),
    );
    await tester.pump();
    await tester.pumpAndSettle(const Duration(milliseconds: 80));
    expect(find.text('· 继续寻宝 ·'), findsOneWidget);
    expect(find.text('继续寻宝'), findsOneWidget);
    expect(find.text('继续阅读  ·  CONTINUE'), findsNothing);
    expect(find.textContaining('已读 1%'), findsWidgets);
    final handle = tester.ensureSemantics();
    final semantics = tester.getSemantics(find.text('· 继续寻宝 ·'));
    expect(semantics.label, contains('继续寻宝'));
    handle.dispose();
    await tester.runAsync(() async {
      final render =
          boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await render.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await File(
        '/home/hatch/workspace/your_files/screenshots/'
        'batch273-continue-treasure-card.png',
      ).writeAsBytes(bytes!.buffer.asUint8List());
    });
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 2));
  });
}
