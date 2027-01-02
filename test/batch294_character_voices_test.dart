// batch294：多人朗读按角色名定音色（按书存储、名字优先）。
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
  id: 'b294',
  title: '茉莉与旧书页',
  author: 'test',
  format: 'txt',
  fileName: 'b294.txt',
  totalWords: 0,
  addedAt: 0,
  sourceBytes: 0,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('说话人识别：某某说/道/笑道进角色表，他/她不算名字', () {
    final segments = splitForMultiSpeech(
      '林晚笑道：“你来了。”\n'
      '“等你很久了。”沈舟沉声道。\n'
      '“走吧。”他说。\n'
      '阿婆开口道：“慢些。”',
    );
    final dialogues = segments.where((s) => s.role != 'narrator').toList();
    expect(dialogues.map((s) => s.speaker), ['林晚', '沈舟', '', '阿婆']);
  });

  test('手动添加的名字在对话前后出现即命中', () {
    final segments = splitForMultiSpeech(
      '林晚站在门边。“进来吧。”',
      knownSpeakers: const ['林晚'],
    );
    expect(segments.last.speaker, '林晚');
  });

  test('名字映射优先于性别粗分，跟随档与系统默认生效', () {
    final controller = TtsReadingController.testing();
    controller.multiSpeaker = true;
    controller.voiceName = '';
    controller.multiVoices = const {
      'male': 'ttsrule:edge-tts:zh-CN-YunxiNeural',
      'female': 'ttsrule:edge-tts:zh-CN-XiaoxiaoNeural',
    };
    controller.characterVoices = const TtsCharacterVoices(
      known: ['林晚', '沈舟', '阿婆'],
      voices: {
        '林晚': 'ttsrule:edge-tts:zh-CN-XiaoyiNeural',
        '沈舟': 'role:female',
        '阿婆': 'system',
      },
    );
    final voices = controller.debugResolveVoices(
      ['旁白。', '你来了。', '等你很久了。', '慢些。', '走吧。'],
      ['narrator', 'female', 'male', 'unknown', 'male'],
      ['', '林晚', '沈舟', '阿婆', ''],
    );
    expect(voices, [
      '',
      'ttsrule:edge-tts:zh-CN-XiaoyiNeural',
      'ttsrule:edge-tts:zh-CN-XiaoxiaoNeural',
      '',
      'ttsrule:edge-tts:zh-CN-YunxiNeural',
    ]);
  });

  test('按书隔离存储，删书清理角色映射', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    await saveTtsCharacterVoices(
      repo,
      'book-a',
      const TtsCharacterVoices(
        known: ['林晚'],
        voices: {'林晚': 'ttsrule:edge-tts:zh-CN-XiaoyiNeural'},
      ),
    );
    await saveTtsCharacterVoices(
      repo,
      'book-b',
      const TtsCharacterVoices(known: ['沈舟']),
    );
    expect((await loadTtsCharacterVoices(repo, 'book-a')).names, ['林晚']);
    expect((await loadTtsCharacterVoices(repo, 'book-b')).names, ['沈舟']);
    await repo.deleteBook('book-a');
    expect((await loadTtsCharacterVoices(repo, 'book-a')).names, isEmpty);
    expect((await loadTtsCharacterVoices(repo, 'book-b')).names, ['沈舟']);
    await db.close();
  });

  testWidgets('截图：多人面板角色列表', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    await repo.setSetting('tts_multi_v1', '1');
    await saveTtsCharacterVoices(
      repo,
      _book.id,
      const TtsCharacterVoices(
        known: ['林晚', '沈舟', '阿婆'],
        voices: {
          '林晚': 'ttsrule:edge-tts:zh-CN-XiaoyiNeural',
          '沈舟': 'role:male',
        },
      ),
    );
    final controller = TtsReadingController.instance;
    controller.multiSpeaker = true;
    await tester.pumpWidget(
      RepaintBoundary(
        key: const ValueKey('shot'),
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
                blocks: [ContentBlock.paragraph('林晚笑道：“你来了。”沈舟沉声道：“等你很久了。”')],
                assets: {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.ensureVisible(find.byKey(const ValueKey('tts-multi-voices')));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.byKey(const ValueKey('tts-multi-voices')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('本书角色'), findsOneWidget);
    expect(find.byKey(const ValueKey('tts-character-林晚')), findsOneWidget);
    expect(find.byKey(const ValueKey('tts-character-沈舟')), findsOneWidget);
    expect(find.byKey(const ValueKey('tts-character-add')), findsOneWidget);
    await tester.runAsync(() async {
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(const ValueKey('shot')),
      );
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await Directory(_outDir).create(recursive: true);
      await File('$_outDir/batch294-character-voices.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });
    await db.close();
  });
}
