// Batch56: 朗读页顶部——左返回胶囊 + 标题胶囊居中，只此两枚。
// 原返回按钮内部 Center 在 Stack 宽松约束下撑满整行，成一条
// 长空胶囊垫在标题胶囊下（双胶囊叠层、返回图标被盖住）。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/reader/tts_engine.dart';
import 'package:moli_reader/features/reader/tts_screen.dart';
import 'package:moli_reader/widgets/floating_button.dart';
import 'package:moli_reader/widgets/moli_floating_page.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

void main() {
  testWidgets('tts header: back capsule left, title capsule centred', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = LibraryRepository(db);
    const book = Book(
      id: 'b56',
      title: '重生都市仙帝',
      author: '十里剑神',
      format: 'txt',
      fileName: 'b56.txt',
      totalWords: 0,
      addedAt: 0,
      sourcePath: '/tmp/b56.txt',
      sourceBytes: 0,
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: RepaintBoundary(
          key: const ValueKey('shot56'),
          child: TtsScreen(
            repository: repo,
            book: book,
            chapterIndex: 0,
            chapterSource: TtsChapterSource(
              chapters: const [
                ChapterMeta(index: 0, title: '第23章 得意的姜凤', wordCount: 0),
              ],
              load: (_) async => const LoadedChapterContent(
                blocks: [ContentBlock.paragraph('张逸风笑了，笑容轻蔑。')],
                assets: {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    // 与其它二级页完全同几何：左圆形返回 48、间隔 10、标题
    // 胶囊 Expanded（412-28-48-10-10-48=268）、右占位 48。
    final back = tester.getRect(find.byType(MoliFloatingButton).first);
    expect(back.left, 14);
    expect(back.width, 48);
    expect(back.height, 48);
    expect(find.byIcon(Icons.arrow_back_rounded), findsOneWidget);
    // 右竖三点更多功能圆钮与返回同几何。
    final more = tester.getRect(find.byType(MoliFloatingButton).last);
    expect(more.width, 48);
    expect(more.height, 48);
    expect(more.right, 412 - 14);
    expect(find.byIcon(Icons.more_vert_rounded), findsOneWidget);

    final capsule = tester.getRect(find.byType(MoliFloatingCapsule));
    expect(capsule.left, back.right + 10);
    expect(capsule.width, 268);
    expect(capsule.height, 48);
    expect(capsule.center.dx, closeTo(206, 1));
    expect(capsule.top, back.top);
    expect(find.text('朗读'), findsOneWidget);

    Future<void> shot(String key, String name) async {
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(ValueKey(key)),
      );
      await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 2);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        await Directory(_outDir).create(recursive: true);
        await File('$_outDir/$name').writeAsBytes(bytes!.buffer.asUint8List());
      });
    }

    await shot('shot56', 'batch56-tts-header-capsule.png');

    // 对照：标准二级页 MoliFloatingScaffold 同宽高同边距。
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: const RepaintBoundary(
          key: ValueKey('shot56ref'),
          child: MoliFloatingScaffold(title: '朗读', body: SizedBox.expand()),
        ),
      ),
    );
    await tester.pump();
    final refBack = tester.getRect(find.byType(MoliFloatingButton));
    final refCapsule = tester.getRect(find.byType(MoliFloatingCapsule));
    expect(refBack, back);
    expect(refCapsule, capsule);
    await shot('shot56ref', 'batch56-secondary-header-ref.png');
  });
}
