// batch299：角色未选音色即系统默认；单音色选择列表
// 系统默认排最上面，其余音色随后。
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
  id: 'b299',
  title: '茉莉与旧书页',
  author: 'test',
  format: 'txt',
  fileName: 'b299.txt',
  totalWords: 0,
  addedAt: 0,
  sourceBytes: 0,
);

void main() {
  test('手动角色未选音色即系统默认，不跟随男女档', () {
    final controller = TtsReadingController.testing(book: _book);
    controller.multiSpeaker = true;
    controller.characterVoices = const TtsCharacterVoices(known: ['林晚']);
    final voices = controller.debugResolveVoices(
      const ['你来了。', '嗯。'],
      const ['female', 'male'],
      const ['林晚', ''],
    );
    expect(voices.first, '');
    // 非手动角色仍走男女档。
    expect(voices.last, 'ttsrule:edge-tts:zh-CN-YunxiNeural');
    controller.dispose();
  });

  testWidgets('截图：单音色选择系统默认在最上面', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    final controller = TtsReadingController.instance;
    controller.multiSpeaker = false;
    controller.voiceName = '';
    controller.characterVoices = const TtsCharacterVoices();
    await tester.pumpWidget(
      RepaintBoundary(
        key: const ValueKey('shot299'),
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
                blocks: [ContentBlock.paragraph('他说。“你好。”')],
                assets: {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
    await tester.pump(const Duration(milliseconds: 300));
    await tester.ensureVisible(find.text('系统默认音色'));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.text('系统默认音色'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('选择声音'), findsOneWidget);
    final system = find.byKey(const ValueKey('tts-voice-system-default'));
    final firstEdge = find.byKey(
      const ValueKey('tts-voice-ttsrule:edge-tts:zh-CN-XiaoxiaoNeural'),
    );
    expect(system, findsOneWidget);
    expect(firstEdge, findsOneWidget);
    expect(
      tester.getTopLeft(system).dy,
      lessThan(tester.getTopLeft(firstEdge).dy),
    );

    await tester.runAsync(() async {
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(const ValueKey('shot299')),
      );
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await Directory(_outDir).create(recursive: true);
      await File('$_outDir/batch299-voice-list.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });
    await db.close();
  });
}
