// batch300：TTS 每章先以旁白音色读章节名，再读正文；
// 正文首行同名去重，跳句/高亮/进度同一 chunk 口径。
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/reader/tts_engine.dart';
import 'package:moli_reader/features/reader/tts_rule.dart';

const _book = Book(
  id: 'b300',
  title: '茉莉与旧书页',
  author: 'test',
  format: 'txt',
  fileName: 'b300.txt',
  totalWords: 0,
  addedAt: 0,
  sourceBytes: 0,
);

class _FakeBridge extends SystemTtsBridge {
  final List<String> calls = [];
  List<String> lastChunks = const [];
  List<String> lastVoices = const [];
  int lastIndex = -1;

  @override
  Future<void> prepare() async => calls.add('prepare');

  @override
  Future<void> play({
    required String title,
    required String bookTitle,
    required List<String> chunks,
    required int index,
    required double speed,
    required String voice,
    List<String> voices = const [],
    Uint8List? coverBytes,
  }) async {
    lastChunks = chunks;
    lastVoices = voices;
    lastIndex = index;
    calls.add('play:${chunks.join('|')}:$index');
  }

  @override
  Future<void> playFile({
    required String filePath,
    required String text,
    required String title,
    required String bookTitle,
    required double speed,
    Uint8List? coverBytes,
  }) async {
    lastChunks = [text];
    lastIndex = 0;
    calls.add('playFile:$text');
  }

  @override
  Future<void> jump(int index) async => calls.add('jump:$index');

  @override
  Future<void> stop() async => calls.add('stop');

  @override
  Future<SystemTtsStatus> status() async =>
      const SystemTtsStatus(state: 'speaking', chunkIndex: 0);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory cacheDir;
  setUpAll(() async {
    cacheDir = await Directory.systemTemp.createTemp('tts300');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (call) async => cacheDir.path,
        );
  });
  tearDownAll(() async {
    TtsRuleSynthesizer.synthesizeOverride = null;
    await cacheDir.delete(recursive: true);
  });

  test('章节名置首为旁白句，正文照常', () {
    final result = prependChapterTitleForSpeech(
      chapterTitle: '第一章 风起',
      chunks: const ['他推开门。', '你来了。'],
      roles: const ['narrator', 'female'],
      speakers: const ['', '林晚'],
    );
    expect(result.chunks, ['第一章 风起', '他推开门。', '你来了。']);
    expect(result.roles, ['narrator', 'narrator', 'female']);
    expect(result.speakers, ['', '', '林晚']);
    expect(result.hasChapterTitle, isTrue);
  });

  test('正文首行同名只读一遍，标点空格差异也去重', () {
    final exact = prependChapterTitleForSpeech(
      chapterTitle: '第一章 风起',
      chunks: const ['第一章：风起', '他推开门。'],
      roles: const ['narrator', 'narrator'],
      speakers: const ['', ''],
    );
    expect(exact.chunks, ['第一章 风起', '他推开门。']);

    // 首行带副标题的标题行：读该行本身，不叠目录标题。
    final heading = prependChapterTitleForSpeech(
      chapterTitle: '第一章',
      chunks: const ['第一章 风起云涌', '他推开门。'],
      roles: const ['narrator', 'narrator'],
      speakers: const ['', ''],
    );
    expect(heading.chunks, ['第一章 风起云涌', '他推开门。']);
    expect(heading.roles.first, 'narrator');
  });

  test('长句以标题加分隔符开头时剥重复前缀', () {
    final result = prependChapterTitleForSpeech(
      chapterTitle: '第一章 风起',
      chunks: const ['第一章 风起：他推开门，院子里站着一个人，风把灯笼吹得直晃，他站在门口看了很久很久。'],
      roles: const ['narrator'],
      speakers: const [''],
    );
    expect(result.chunks.first, '第一章 风起');
    expect(result.chunks[1], startsWith('他推开门'));
    expect(result.chunks.where((c) => c.contains('第一章')), hasLength(1));
  });

  test('空正文只读章节名，空章节名不加句', () {
    final titleOnly = prependChapterTitleForSpeech(
      chapterTitle: '卷一',
      chunks: const [],
      roles: const [],
      speakers: const [],
    );
    expect(titleOnly.chunks, ['卷一']);
    expect(titleOnly.roles, ['narrator']);

    final noTitle = prependChapterTitleForSpeech(
      chapterTitle: '  ',
      chunks: const ['正文。'],
      roles: const ['narrator'],
      speakers: const [''],
    );
    expect(noTitle.chunks, ['正文。']);
    expect(noTitle.hasChapterTitle, isFalse);
  });

  test('整章朗读：章节名旁白单独成组，跳句与下一章口径一致', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    await repo.setSetting('tts_multi_v1', '1');
    await repo.setSetting(
      'tts_multi_voices_v1',
      jsonEncode({
        'narrator': 'ttsrule:edge-tts:zh-CN-YunyangNeural',
        'male': 'ttsrule:edge-tts:zh-CN-YunxiNeural',
        'female': 'ttsrule:edge-tts:zh-CN-XiaoxiaoNeural',
      }),
    );
    final bridge = _FakeBridge();
    final synthesized = <(String, String)>[];
    TtsRuleSynthesizer.synthesizeOverride = (rule, voice, role, text) async {
      synthesized.add((voice, text));
      return {
        'dataBase64': base64Encode([1, 2, 3]),
        'format': 'mp3',
      };
    };
    addTearDown(() => TtsRuleSynthesizer.synthesizeOverride = null);
    final controller = TtsReadingController.testing(bridge: bridge);
    try {
      await controller.start(
        repository: repo,
        book: _book,
        chapterIndex: 0,
        chapterSource: TtsChapterSource(
          chapters: const [
            ChapterMeta(index: 0, title: '第一章 风起', wordCount: 0),
            ChapterMeta(index: 1, title: '第二章 夜话', wordCount: 0),
          ],
          load: (meta) async => LoadedChapterContent(
            blocks: [
              if (meta.index == 0) ...[
                // 正文首行与章节名同名：只读一遍。
                const ContentBlock.paragraph('第一章 风起'),
                const ContentBlock.paragraph('林晚笑道：“你来了。”'),
              ] else
                const ContentBlock.paragraph('夜深了。她说。“睡吧。”'),
            ],
            assets: const {},
          ),
        ),
      );
      // 章节名是第 1 句，计入进度总数；高亮文本即章节名。
      expect(controller.chunks.first, '第一章 风起');
      expect(controller.chunks.where((c) => c == '第一章 风起'), hasLength(1));
      expect(controller.chunkRoles.first, 'narrator');
      expect(
        controller.chunkVoices.first,
        'ttsrule:edge-tts:zh-CN-YunyangNeural',
      );
      expect(controller.chunkIndex, 0);
      expect(controller.currentText, '第一章 风起');
      // 章节名单独成组，不与正文短句合并；下发首组即章节名。
      expect(controller.playbackUnits.first.endExclusive, 1);
      expect(bridge.lastChunks.first, '第一章 风起');
      // batch302：旁白走内置 Edge 规则合成，不再下发原生音色表。
      expect(synthesized.first, ('zh-CN-YunyangNeural', '第一章 风起'));
      expect(bridge.lastIndex, 0);

      // 跳到正文首句：原生组下标与 chunk 下标一致推进。
      await controller.jumpToChunk(1);
      expect(controller.chunkIndex, 1);
      expect(controller.currentText, isNot('第一章 风起'));
      expect(bridge.calls.last, startsWith('playFile:'));

      // 下一章同样先读章节名。
      await controller.nextChapter();
      expect(controller.chapterTitle, '第二章 夜话');
      expect(controller.chunks.first, '第二章 夜话');
      expect(controller.chunkRoles.first, 'narrator');
      expect(controller.chunkIndex, 0);
      expect(bridge.lastChunks.first, '第二章 夜话');
    } finally {
      controller.dispose();
      await db.close();
    }
  });
}
