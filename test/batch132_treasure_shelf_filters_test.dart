// batch132：我的书架→我的宝藏；上行全部/未完成/已完成（删在读，
// 未完成含未打开与进行中）；下行不同形状的内容分段
// 全部/小说/漫画/音频/视频，按内容本身分（本地格式/扩展条目
// 已定型类型），不按扩展分。两套筛选交叉生效。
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
  late AppDatabase db;
  late LibraryRepository repo;
  late LibraryController controller;

  setUp(() async {
    final dir = await Directory.systemTemp.createTemp('moli_batch132');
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

  Future<void> seed(
    String id,
    String title,
    String format, {
    double? percent,
  }) async {
    await db
        .into(db.books)
        .insert(
          BooksCompanion.insert(
            id: id,
            title: title,
            author: const Value('作者'),
            format: format,
            fileName: '$id.$format',
            addedAt: 1000,
          ),
        );
    if (percent != null) {
      await repo.saveProgress(
        bookId: id,
        chapterIndex: 0,
        blockIndex: 0,
        charOffset: 0,
        percent: percent,
        finished: percent >= 1,
      );
    }
  }

  testWidgets('我的宝藏两行筛选交叉生效并截图', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await seed('n1', '未完小说', 'txt', percent: 0.4);
    await seed('n2', '完结小说', 'epub', percent: 1);
    await seed('c1', '连载漫画', 'comic');
    await seed('a1', '听完音频', 'audio', percent: 1);
    await seed('v1', '在看视频', 'video', percent: 0.2);
    // 聚合扩展里的短剧：按条目定型 video，不按扩展分。
    await seed('ext:agg:g1', '聚合短剧', 'extension', percent: 1);
    await repo.setSetting('ext_type:ext:agg:g1', 'video');
    await controller.reload();
    await tester.pump(const Duration(milliseconds: 50));

    await tester.pumpWidget(
      ChangeNotifierProvider<LibraryController>.value(
        value: controller,
        child: const RepaintBoundary(
          key: ValueKey('shot132'),
          child: MoliApp(),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();

    expect(find.text('我的宝藏'), findsOneWidget);
    expect(find.text('我的书架'), findsNothing);
    expect(find.text('全部 6'), findsNWidgets(2));
    expect(find.text('未完成 3'), findsOneWidget);
    expect(find.text('已完成 3'), findsOneWidget);
    expect(find.text('在读 1'), findsNothing);
    expect(find.text('小说 2'), findsOneWidget);
    expect(find.text('漫画 1'), findsOneWidget);
    expect(find.text('音频 1'), findsOneWidget);
    expect(find.text('视频 2'), findsOneWidget);

    List<String> visibleTitles() =>
        controller.visibleItems.map((e) => e.book.title).toList();

    // 未完成：进行中小说 + 未打开漫画 + 进行中视频。
    await tester.tap(find.text('未完成 3'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(visibleTitles(), containsAll(['未完小说', '连载漫画', '在看视频']));
    expect(visibleTitles(), hasLength(3));

    // 交叉内容分类：未完成 × 视频只剩本地视频。
    await tester.ensureVisible(
      find.byKey(const ValueKey('shelf-content-video')),
    );
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.byKey(const ValueKey('shelf-content-video')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(visibleTitles(), ['在看视频']);

    // 已完成 × 视频：聚合短剧（按内容定型）。
    await tester.tap(find.text('已完成 3'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(visibleTitles(), ['聚合短剧']);

    // 回到全部 × 全部，截图留证。
    await tester.ensureVisible(find.byKey(const ValueKey('shelf-content-all')));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.byKey(const ValueKey('shelf-content-all')));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(find.text('全部 6').first);
    await tester.pump(const Duration(milliseconds: 400));
    expect(controller.visibleItems, hasLength(6));
    expect(tester.takeException(), isNull);

    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot132')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      const outDir = '/home/hatch/workspace/your_files/screenshots';
      Directory(outDir).createSync(recursive: true);
      File('$outDir/batch132-treasure-shelf-filters.png')
          .writeAsBytesSync(bytes!.buffer.asUint8List());
    });
  });
}
