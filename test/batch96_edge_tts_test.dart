// Batch96: 内置微软 Edge 神经语音——音色目录、选择持久化、
// 试听不推进章节、失败回退提示、声音选择抽屉截图。
import 'dart:io';
import 'dart:typed_data';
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

const _book = Book(
  id: 'b96',
  title: '茉莉与旧书页',
  author: 'test',
  format: 'txt',
  fileName: 'b96.txt',
  totalWords: 0,
  addedAt: 0,
  sourceBytes: 0,
);

class _FakeBridge extends SystemTtsBridge {
  final plays = <({List<String> chunks, String voice, int index})>[];
  final voicesSet = <String>[];
  SystemTtsStatus nextStatus = const SystemTtsStatus(state: 'speaking');

  @override
  Future<void> prepare() async {}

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
    plays.add((chunks: chunks, voice: voice, index: index));
  }

  @override
  Future<void> setVoice(String voice) async => voicesSet.add(voice);

  @override
  Future<void> stop() async {}

  @override
  Future<SystemTtsStatus> status() async => nextStatus;
}

class _FakeRepository implements LibraryRepository {
  final settings = <String, String>{};

  @override
  Future<String?> getSetting(String key) async => settings[key];

  @override
  Future<void> setSetting(String key, String value) async {
    settings[key] = value;
  }

  @override
  Future<List<ChapterMeta>> getChapterMetas(
    String bookId, {
    bool forceRefresh = false,
  }) async => const [
    ChapterMeta(index: 0, title: '第一章', wordCount: 0),
    ChapterMeta(index: 1, title: '第二章', wordCount: 0),
  ];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('微软音色目录：主流男女声齐全，id 唯一且可归一化', () {
    final names = kEdgeTtsVoices.map((v) => v.name).toList();
    expect(names, containsAll(['晓晓', '云希', '云扬', '晓伊', '云健']));
    expect(
      kEdgeTtsVoices.map((v) => v.id).toSet().length,
      kEdgeTtsVoices.length,
    );
    expect(
      kEdgeTtsVoices.where((v) => v.description.startsWith('女声')),
      isNotEmpty,
    );
    expect(
      kEdgeTtsVoices.where((v) => v.description.startsWith('男声')),
      isNotEmpty,
    );
    for (final voice in kEdgeTtsVoices) {
      expect(voice.shortName, startsWith('zh-CN-'));
      expect(voice.shortName, endsWith('Neural'));
      expect(edgeTtsVoiceById(voice.id)?.name, voice.name);
      expect(normalizeTtsVoiceId(voice.id), voice.id);
    }
    expect(normalizeTtsVoiceId(null), '');
    expect(normalizeTtsVoiceId(''), '');
    // 旧版本存下的系统音色名回到系统默认，不传给原生乱选。
    expect(normalizeTtsVoiceId('zh-CN-xiaoxiao'), '');
    expect(normalizeTtsVoiceId('edge:zh-CN-UnknownNeural'), '');
  });

  test('原生协议常量：GEC v2 + bing 端点 + 回退提示文案', () {
    final client = File(
      'android/app/src/main/kotlin/com/moli/reader/moli_reader/'
      'EdgeTtsClient.kt',
    ).readAsStringSync();
    expect(client, contains('speech.platform.bing.com'));
    expect(client, contains('Sec-MS-GEC-Version=2-'));
    expect(client, contains('audio-24khz-48kbitrate-mono-mp3'));
    expect(client, contains('Path:turn.end'));
    final service = File(
      'android/app/src/main/kotlin/com/moli/reader/moli_reader/'
      'TtsPlaybackService.kt',
    ).readAsStringSync();
    expect(service, contains('已切换系统默认声音'));
    expect(service, contains('"notice" to notice'));
    expect(service, contains('prefetchNext()'));
  });

  test('start 恢复已选微软音色并下发原生', () async {
    final bridge = _FakeBridge();
    final repo = _FakeRepository()
      ..settings['tts_voice_v1'] = 'edge:zh-CN-YunxiNeural';
    final controller = TtsReadingController.testing(
      bridge: bridge,
      repository: repo,
      book: _book,
    );
    addTearDown(controller.dispose);
    await controller.start(
      repository: repo,
      book: _book,
      chapterIndex: 0,
      chapterSource: TtsChapterSource(
        chapters: const [ChapterMeta(index: 0, title: '第一章', wordCount: 0)],
        load: (_) async => const LoadedChapterContent(
          blocks: [ContentBlock.paragraph('张逸风笑了。')],
          assets: {},
        ),
      ),
    );
    expect(controller.voiceName, 'edge:zh-CN-YunxiNeural');
    expect(bridge.plays.single.voice, 'edge:zh-CN-YunxiNeural');
    expect(controller.state, 'speaking');
  });

  test('setVoice 持久化；未知声音归一化为系统默认', () async {
    final bridge = _FakeBridge();
    final repo = _FakeRepository();
    final controller = TtsReadingController.testing(
      bridge: bridge,
      repository: repo,
      book: _book,
    );
    addTearDown(controller.dispose);
    await controller.setVoice('edge:zh-CN-XiaoxiaoNeural');
    expect(repo.settings['tts_voice_v1'], 'edge:zh-CN-XiaoxiaoNeural');
    expect(bridge.voicesSet.last, 'edge:zh-CN-XiaoxiaoNeural');
    await controller.setVoice('whatever');
    expect(controller.voiceName, '');
    expect(repo.settings['tts_voice_v1'], '');
  });

  test('试听不推进章节/不动进度，结束后恢复重读本书当前段', () async {
    final bridge = _FakeBridge();
    final repo = _FakeRepository();
    final controller = TtsReadingController.testing(
      bridge: bridge,
      repository: repo,
      book: _book,
      chapters: const [
        ChapterMeta(index: 0, title: '第一章', wordCount: 0),
        ChapterMeta(index: 1, title: '第二章', wordCount: 0),
      ],
      chunks: const ['第一段。', '第二段。', '第三段。'],
      initialState: 'paused',
      chunkIndex: 1,
    );
    addTearDown(controller.dispose);
    controller.voiceName = 'edge:zh-CN-YunyangNeural';

    await controller.previewVoice('edge:zh-CN-XiaoxiaoNeural');
    expect(bridge.plays.last.voice, 'edge:zh-CN-XiaoxiaoNeural');
    expect(bridge.plays.last.chunks.single, contains('晓晓'));
    expect(controller.previewingVoiceId, 'edge:zh-CN-XiaoxiaoNeural');
    // 试听中的状态轮询不能把本书进度改成试听句的 0。
    expect(controller.chunkIndex, 1);

    bridge.nextStatus = const SystemTtsStatus(
      state: 'completed',
      chunkIndex: 0,
    );
    await controller.debugRefreshStatus();
    expect(controller.previewingVoiceId, isNull);
    expect(controller.state, 'paused');
    expect(controller.chapterPosition, 0);
    expect(controller.chunkIndex, 1);

    // 恢复：重新下发本书段落（已选声音云扬），从当前段继续。
    bridge.nextStatus = const SystemTtsStatus(state: 'speaking', chunkIndex: 1);
    await controller.resume();
    expect(bridge.plays.last.chunks, ['第一段。', '第二段。', '第三段。']);
    expect(bridge.plays.last.voice, 'edge:zh-CN-YunyangNeural');
    expect(bridge.plays.last.index, 1);
    expect(controller.state, 'speaking');
  });

  test('微软语音失败回退提示经状态轮询到达 Dart', () async {
    final bridge = _FakeBridge()
      ..nextStatus = const SystemTtsStatus(
        state: 'speaking',
        chunkIndex: 0,
        notice: '微软语音不可用，已切换系统默认声音（连接微软语音超时）',
      );
    final controller = TtsReadingController.testing(
      bridge: bridge,
      book: _book,
      chunks: const ['第一段。'],
      initialState: 'speaking',
    );
    addTearDown(controller.dispose);
    await controller.debugRefreshStatus();
    expect(controller.state, 'speaking');
    expect(controller.notice, contains('已切换系统默认声音'));
    controller.clearNotice();
    expect(controller.notice, '');
  });

  testWidgets('声音选择抽屉：系统默认+微软音色+试听钮，截图', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = LibraryRepository(db);
    await repo.setSetting('tts_voice_v1', 'edge:zh-CN-YunxiNeural');
    addTearDown(() => TtsReadingController.instance.stop());

    await tester.pumpWidget(
      // 边界包住整个 MaterialApp，抽屉所在的 overlay 路由才进得了截图。
      RepaintBoundary(
        key: const ValueKey('shot96'),
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: MoliTheme.light(),
          home: TtsScreen(
            repository: repo,
            book: _book,
            chapterIndex: 0,
            chapterSource: TtsChapterSource(
              chapters: const [
                ChapterMeta(index: 0, title: '第一章 初入江湖', wordCount: 0),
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

    // 已选云希显示在声音按钮上。
    expect(find.text('微软 · 云希'), findsOneWidget);
    await tester.tap(find.text('微软 · 云希'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    expect(find.text('选择声音'), findsOneWidget);
    expect(find.text('系统默认'), findsOneWidget);
    expect(find.text('微软神经语音（在线）'), findsOneWidget);
    for (final name in ['晓晓', '晓伊', '云希', '云扬', '云健', '云夏']) {
      expect(find.text(name), findsOneWidget, reason: name);
    }
    expect(
      find.byKey(const ValueKey('tts-voice-preview-edge:zh-CN-XiaoxiaoNeural')),
      findsOneWidget,
    );

    Future<void> shot(String name) async {
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(const ValueKey('shot96')),
      );
      await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 2);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        await Directory(_outDir).create(recursive: true);
        await File('$_outDir/$name').writeAsBytes(bytes!.buffer.asUint8List());
      });
    }

    await shot('batch96-tts-voice-sheet.png');

    // 试听在测试环境无原生通道：失败必须明确提示，不静默。
    // 通道 MissingPlugin 回复走真实异步，假时间 pump 等不到，
    // 须 runAsync 放行真实事件循环后再 pump 刷帧。
    await tester.tap(
      find.byKey(const ValueKey('tts-voice-preview-edge:zh-CN-XiaoxiaoNeural')),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();
    expect(find.byKey(const ValueKey('tts-voice-notice')), findsOneWidget);
    // 同一 notice 在抽屉与背后朗读页横幅各显示一份，只查抽屉这份文案。
    expect(
      tester.widget<Text>(find.byKey(const ValueKey('tts-voice-notice'))).data,
      contains('试听失败'),
    );
  });
}
