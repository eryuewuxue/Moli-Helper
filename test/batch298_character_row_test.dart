// batch298：本书角色行删副标题，名字行内高低居中。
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
import 'package:moli_reader/features/reader/tts_rule.dart';
import 'package:moli_reader/features/reader/tts_screen.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

const _book = Book(
  id: 'b298',
  title: '茉莉与旧书页',
  author: 'test',
  format: 'txt',
  fileName: 'b298.txt',
  totalWords: 0,
  addedAt: 0,
  sourceBytes: 0,
);

void main() {
  testWidgets('截图：角色行无副标题，名字高低居中', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    await repo.setSetting('tts_multi_v1', '1');
    final controller = TtsReadingController.instance;
    controller.multiSpeaker = true;
    controller.characterVoices = const TtsCharacterVoices(known: ['林晚', '沈舟']);
    await tester.pumpWidget(
      RepaintBoundary(
        key: const ValueKey('shot298'),
        child: MaterialApp(
          theme: MoliTheme.light(),
          home: TtsScreen(
            repository: repo,
            book: _book,
            chapterIndex: 0,
            chapterSource: TtsChapterSource(
              chapters: const [
                ChapterMeta(index: 0, title: '第一章', wordCount: 0),
              ],
              load: (_) async => const LoadedChapterContent(
                blocks: [ContentBlock.paragraph('林晚笑道：“你来了。”')],
                assets: {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    // 控制器加载设置会覆盖种子，打开面板前再置角色表。
    controller.characterVoices = const TtsCharacterVoices(known: ['林晚', '沈舟']);
    await tester.ensureVisible(find.byKey(const ValueKey('tts-multi-voices')));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.byKey(const ValueKey('tts-multi-voices')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('本书角色'), findsOneWidget);
    expect(find.byKey(const ValueKey('tts-character-林晚')), findsOneWidget);
    // 副标题全删：跟随识别/自动音色等都不显示。
    expect(find.textContaining('跟随识别'), findsNothing);
    expect(find.textContaining('男女粗分'), findsNothing);
    expect(find.textContaining('自动 ·'), findsNothing);
    // 名字中心与行中心高低对齐。
    final tileCenter = tester.getCenter(
      find.byKey(const ValueKey('tts-character-林晚')),
    );
    final nameCenter = tester.getCenter(find.text('林晚'));
    expect((tileCenter.dy - nameCenter.dy).abs(), lessThan(1));

    await tester.runAsync(() async {
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(const ValueKey('shot298')),
      );
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await Directory(_outDir).create(recursive: true);
      await File('$_outDir/batch298-character-row.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });
    await db.close();
  });
}
