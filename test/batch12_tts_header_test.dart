// Batch12: TTS 朗读页删顶部停止按钮（已有暂停，顶部停止冗余）。
// 迷你条关闭=停止播放保留，不在本页。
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

const _outDir = '/home/hatch/workspace/your_files/screenshots';

void main() {
  testWidgets('tts header has no stop button', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = LibraryRepository(db);
    const book = Book(
      id: 'b1',
      title: '茉莉与旧书页',
      author: '沈知白',
      format: 'txt',
      fileName: 'b1.txt',
      totalWords: 0,
      addedAt: 0,
      sourcePath: '/tmp/b1.txt',
      sourceBytes: 0,
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: RepaintBoundary(
          key: const ValueKey('shot'),
          child: TtsScreen(
            repository: repo,
            book: book,
            chapterIndex: 0,
            chapterSource: TtsChapterSource(
              chapters: const [
                ChapterMeta(index: 0, title: '第一章', wordCount: 0),
              ],
              load: (_) async => const LoadedChapterContent(
                blocks: [ContentBlock.paragraph('旧书页里夹着一朵干茉莉。')],
                assets: {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('朗读'), findsOneWidget);
    expect(find.text('停止'), findsNothing);
    expect(find.byIcon(Icons.stop_circle_outlined), findsNothing);
    expect(find.byTooltip('停止'), findsNothing);
    // 返回按钮保留。
    expect(find.byTooltip('返回'), findsOneWidget);

    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await Directory(_outDir).create(recursive: true);
      await File('$_outDir/batch12-tts-no-stop.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });
  });
}
