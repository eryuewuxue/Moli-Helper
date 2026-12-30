// Batch54: 漫画章间双向无缝衔接——翻页往回翻到上一章
// 末页、往前翻到下一章首图，哨兵页显示预载边界图不
// 转圈、落稳换章位置不跳；条漫滚到底接下一章、章首
// 下拉接上一章。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/reader/comic_reader_screen.dart';
import 'package:moli_reader/import/parsed_book.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

Future<Uint8List> _panelPng() async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  const size = Size(800, 1200);
  canvas.drawRect(
    Offset.zero & size,
    Paint()
      ..shader = ui.Gradient.linear(
        Offset.zero,
        Offset(size.width, size.height),
        [const Color(0xFF8FB8E8), const Color(0xFF33587F)],
      ),
  );
  canvas.drawCircle(
    const Offset(400, 520),
    190,
    Paint()..color = const Color(0xFFF5EFE0),
  );
  final image = await recorder.endRecording().toImage(800, 1200);
  final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
  return bytes!.buffer.asUint8List();
}

Future<void> _shot(WidgetTester tester, String name) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(const ValueKey('shot')),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    final dir = Directory(_outDir);
    await dir.create(recursive: true);
    await File('${dir.path}/$name').writeAsBytes(bytes!.buffer.asUint8List());
  });
}

Future<void> _setup(
  WidgetTester tester, {
  required String mode,
  required String id,
}) async {
  final db = AppDatabase(NativeDatabase.memory());
  final repo = LibraryRepository(db);
  addTearDown(db.close);
  late Book book;
  late Uint8List png;
  await tester.runAsync(() async {
    await repo.setSetting(ComicReaderScreen.modeSettingKey, mode);
    await repo.insertParsedBook(
      ParsedBook(
        id: id,
        title: '星尘旅人',
        author: '画师甲',
        format: 'extension',
        fileName: 'comic',
        chapters: [
          ParsedChapter(title: '第1话', blocks: const [], locator: 'c1'),
          ParsedChapter(title: '第2话', blocks: const [], locator: 'c2'),
          ParsedChapter(title: '第3话', blocks: const [], locator: 'c3'),
        ],
      ),
    );
    book = (await repo.getBook(id))!;
    png = await _panelPng();
  });
  await tester.pumpWidget(
    MaterialApp(
      theme: MoliTheme.light(),
      builder: (context, child) =>
          RepaintBoundary(key: const ValueKey('shot'), child: child),
      home: ComicReaderScreen(
        book: book,
        repository: repo,
        // 从中间章打开：双向都有邻章。
        initialChapter: 1,
        debugImages: const [
          ComicImage(url: 'https://example.com/p1.jpg'),
          ComicImage(url: 'https://example.com/p2.jpg'),
        ],
        debugImageBytes: png,
      ),
    ),
  );
  for (var i = 0; i < 15; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 120)),
    );
    await tester.pump(const Duration(milliseconds: 120));
    if (find.byType(Image).evaluate().isNotEmpty) break;
  }
  expect(find.byType(Image), findsWidgets);
  // 等邻章预取（落章 2 秒后）完成，哨兵页应显示边界图。
  await tester.pump(const Duration(seconds: 3));
  for (var i = 0; i < 6; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 80)),
    );
    await tester.pump(const Duration(milliseconds: 80));
  }
}

void main() {
  testWidgets('翻页双向衔接：回上一章末页/进下一章首图不转圈不跳', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await _setup(tester, mode: 'page', id: 'ext:seamless:page');
    expect(find.byKey(const ValueKey('comic-page-view')), findsOneWidget);
    // 中间章第 1 页，哨兵预载就绪不显示转圈衔接。
    expect(
      find.textContaining('第2话 · 1/2 页', skipOffstage: false),
      findsOneWidget,
    );
    expect(find.text('正在衔接…'), findsNothing);

    // 往回滑：落到上一章末页哨兵→换章到第1话末页。
    await tester.dragFrom(const Offset(80, 457), const Offset(320, 0));
    await _settle(tester);
    expect(
      find.textContaining('第1话 · 2/2 页', skipOffstage: false),
      findsOneWidget,
    );
    expect(find.text('正在衔接…'), findsNothing);
    await tester.tapAt(const Offset(206, 457));
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }
    await _shot(tester, 'batch54-comic-prev-chapter.png');
    // 关菜单（菜单开着锁底层）。
    await tester.tapAt(const Offset(206, 457));
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }

    // 往前滑回第2话首图，再滑到末页、再滑进第3话首图。
    await tester.dragFrom(const Offset(332, 457), const Offset(-320, 0));
    await _settle(tester);
    expect(
      find.textContaining('第2话 · 1/2 页', skipOffstage: false),
      findsOneWidget,
    );
    await tester.dragFrom(const Offset(332, 457), const Offset(-320, 0));
    await _settle(tester);
    expect(
      find.textContaining('第2话 · 2/2 页', skipOffstage: false),
      findsOneWidget,
    );
    await tester.dragFrom(const Offset(332, 457), const Offset(-320, 0));
    await _settle(tester);
    expect(
      find.textContaining('第3话 · 1/2 页', skipOffstage: false),
      findsOneWidget,
    );
    expect(find.text('正在衔接…'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('条漫拼接连续滚进上下章', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await _setup(tester, mode: 'scroll', id: 'ext:seamless:scroll');
    expect(find.byKey(const ValueKey('comic-scroll-view')), findsOneWidget);
    expect(find.textContaining('第2话', skipOffstage: false), findsWidgets);

    // 连续下滑滚进上一章（拼接列表，不整章切换）。
    for (var i = 0; i < 8; i++) {
      await tester.dragFrom(const Offset(206, 250), const Offset(0, 650));
      await tester.pump(const Duration(milliseconds: 350));
      if (find
          .textContaining('第1话 ·', skipOffstage: false)
          .evaluate()
          .isNotEmpty) {
        break;
      }
    }
    await _settle(tester);
    expect(find.textContaining('第1话 ·', skipOffstage: false), findsWidgets);

    // 连续上滑滚回第2话。
    for (var i = 0; i < 6; i++) {
      await tester.dragFrom(const Offset(206, 700), const Offset(0, -700));
      await tester.pump(const Duration(milliseconds: 350));
      if (find
          .textContaining('第2话 · 1/2 页', skipOffstage: false)
          .evaluate()
          .isNotEmpty) {
        break;
      }
    }
    await _settle(tester);
    expect(find.textContaining('第2话', skipOffstage: false), findsWidgets);
    expect(tester.takeException(), isNull);
  });
}
