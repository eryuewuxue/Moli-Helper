// batch185: 容器返回宝藏偶尔闪。
// 根因链: 返回 reload 先刷列表, 继续阅读章名/内容类型/封面
// 再逐个 notify 二次三次重绘; 模糊带恢复淡入又与重绘同帧;
// 预测返回时退场末帧未画完刷新就落地。
// 修复: 返回路径 reload(coalesce:true) 一次通知画完;
// 模糊带延后 160ms 恢复; waitForRouteReturn 多等一帧。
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
    final dir = await Directory.systemTemp.createTemp('moli_batch185');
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

  testWidgets('返回合并刷新只通知一次并截图宝藏页', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await db
        .into(db.books)
        .insert(
          BooksCompanion.insert(
            id: 'b1',
            title: '返回不闪的书',
            author: const Value('作者'),
            format: 'txt',
            fileName: 'b1.txt',
            addedAt: 100,
            lastOpenedAt: const Value(900),
          ),
        );
    await db
        .into(db.readingProgresses)
        .insert(
          ReadingProgressesCompanion.insert(
            bookId: 'b1',
            chapterIndex: const Value(0),
            percent: const Value(0.5),
            updatedAt: 900,
          ),
        );
    await controller.reload();
    expect(controller.allItems, hasLength(1));

    var notifies = 0;
    controller.addListener(() => notifies++);
    await controller.reload(coalesce: true);
    // 列表+继续阅读+类型+封面合并为一次通知, 不连闪。
    expect(notifies, 1);

    await tester.pumpWidget(
      ChangeNotifierProvider<LibraryController>.value(
        value: controller,
        child: const RepaintBoundary(
          key: ValueKey('shot185'),
          child: MoliApp(),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();
    expect(tester.takeException(), isNull);
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot185')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      final out = File(
        '../your_files/screenshots/batch185-return-no-flash.png',
      );
      await out.parent.create(recursive: true);
      await out.writeAsBytes(bytes!.buffer.asUint8List());
    });
  });

  test('返回路径源码契约: 合并刷新+模糊延后+多等一帧', () {
    final screen = File('lib/features/library/library_screen.dart')
        .readAsStringSync();
    expect(screen, contains('reload(coalesce: true)'));
    expect(screen, contains('milliseconds: 160'));
    final route = File('lib/widgets/moli_page_route.dart').readAsStringSync();
    expect('endOfFrame'.allMatches(route).length, greaterThanOrEqualTo(2));
    final opener = File('lib/features/library/book_detail_opener.dart')
        .readAsStringSync();
    // batch216：扩展+自有详情返回同样合并刷新，共三处。
    expect('reload(coalesce: true)'.allMatches(opener).length, 3);
  });
}
