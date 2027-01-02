// batch296：本书角色面板留白（只留用户添加）+ TTS 单通道
// 防多声重叠（快速切句/切音色只有一个发声，旧合成不下发）。
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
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
  id: 'b296',
  title: '茉莉与旧书页',
  author: 'test',
  format: 'txt',
  fileName: 'b296.txt',
  totalWords: 0,
  addedAt: 0,
  sourceBytes: 0,
);

/// 记录发声通道的假桥：play/playFile 记为当前发声，
/// stop/pause 清空；断言任意时刻至多一个发声。
class _FakeBridge extends SystemTtsBridge {
  final List<String> calls = [];
  final Set<String> sounding = {};
  var maxSounding = 0;

  void _sound(String label) {
    // 原生单通道语义：新播替换旧播（Kotlin stopSystemTts/
    // cancelEdgeWork）；这里记录 Dart 下发顺序供断言。
    sounding
      ..clear()
      ..add(label);
    if (sounding.length > maxSounding) maxSounding = sounding.length;
  }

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
    calls.add('play:${chunks[index]}:$voice');
    _sound('play:${chunks[index]}');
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
    calls.add('playFile:$text');
    _sound('playFile:$text');
  }

  @override
  Future<void> pause() async {
    calls.add('pause');
    sounding.clear();
  }

  @override
  Future<void> resume() async => calls.add('resume');

  @override
  Future<void> stop() async {
    calls.add('stop');
    sounding.clear();
  }

  @override
  Future<SystemTtsStatus> status() async =>
      const SystemTtsStatus(state: 'speaking');
}

const _rule = TtsRule(
  id: 'mock296',
  name: 'Mock',
  script: 'var config={id:"mock296",name:"Mock",type:"tts"};',
  voices: [
    TtsRuleVoice(id: 'narrator', name: '旁白'),
    TtsRuleVoice(id: 'male', name: '男声'),
  ],
);

Future<void> _waitFor(bool Function() ready) async {
  for (var i = 0; i < 200 && !ready(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(ready(), isTrue);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory cacheDir;

  setUpAll(() async {
    cacheDir = await Directory.systemTemp.createTemp('tts296');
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

  test('旧数据自动角色实例迁移清掉，只留已定音色与手动添加', () async {
    // 旧格式：known 混自动识别名，无 manual 字段。
    final legacy = TtsCharacterVoices.fromJson({
      'known': ['林晚', '沈舟', '阿婆', '路人甲'],
      'voices': {'林晚': 'edge:zh-CN-XiaoyiNeural'},
    });
    expect(legacy.names, ['林晚']);

    // 新格式：手动添加（未定音色）保留。
    const manual = TtsCharacterVoices(known: ['沈舟']);
    final roundTrip = TtsCharacterVoices.fromJson(
      jsonDecode(jsonEncode(manual.toJson())),
    );
    expect(roundTrip.names, ['沈舟']);

    // 识别仍提取 speaker 供名字命中，但不自动进列表。
    final segments = splitForMultiSpeech('林晚笑道：“你来了。”\n“走吧。”沈舟道。');
    expect(segments.map((s) => s.speaker), containsAll(['林晚', '沈舟']));
    expect(const TtsCharacterVoices().names, isEmpty);
  });

  test('快速切句：旧合成回来不下发，同时只有一个发声', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    final bridge = _FakeBridge();
    final controller = TtsReadingController.testing(
      bridge: bridge,
      repository: repo,
      book: _book,
      chunks: const ['第一句是长长的叙述内容啊继续说下去吧。', '第二句是长长的叙述内容啊继续说下去吧。', '第三句是长长的叙述内容啊继续说下去吧。'],
    );
    controller.ttsRules = const [_rule];
    controller.multiSpeaker = true;
    controller.characterVoices = const TtsCharacterVoices(
      known: ['林晚'],
      voices: {'林晚': 'ttsrule:mock296:narrator'},
    );
    controller.debugResolveVoices(
      const ['第一句是长长的叙述内容啊继续说下去吧。', '第二句是长长的叙述内容啊继续说下去吧。', '第三句是长长的叙述内容啊继续说下去吧。'],
      const ['female', 'female', 'female'],
      const ['林晚', '林晚', '林晚'],
    );

    final gates = <String, Completer<void>>{};
    TtsRuleSynthesizer.synthesizeOverride = (rule, voice, role, text) async {
      final gate = Completer<void>();
      gates[text] = gate;
      await gate.future;
      return {
        'dataBase64': base64Encode([1, 2, 3]),
        'format': 'mp3',
      };
    };
    try {
      // 快速连切两句：第二句合成未回就切第三句。
      final jump1 = controller.jumpToChunk(1);
      await _waitFor(() => gates.containsKey('第二句是长长的叙述内容啊继续说下去吧。'));
      final jump2 = controller.jumpToChunk(2);
      await _waitFor(() => gates.containsKey('第三句是长长的叙述内容啊继续说下去吧。'));
      // 旧句先合成完，也不许下发。
      gates['第二句是长长的叙述内容啊继续说下去吧。']!.complete();
      await jump1;
      expect(bridge.calls.where((c) => c.startsWith('playFile')), isEmpty);
      gates['第三句是长长的叙述内容啊继续说下去吧。']!.complete();
      await jump2;
      expect(bridge.calls.where((c) => c.startsWith('playFile')), [
        'playFile:第三句是长长的叙述内容啊继续说下去吧。',
      ]);
      expect(bridge.maxSounding, lessThanOrEqualTo(1));
      expect(bridge.sounding, {'playFile:第三句是长长的叙述内容啊继续说下去吧。'});
    } finally {
      TtsRuleSynthesizer.synthesizeOverride = null;
      controller.dispose();
      await db.close();
    }
  });

  test('快速切试听音色：先停旧播，只有最新试听发声', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    final bridge = _FakeBridge();
    final controller = TtsReadingController.testing(
      bridge: bridge,
      repository: repo,
      book: _book,
      chunks: const ['正文。'],
    );
    controller.ttsRules = const [_rule];
    final gates = <String, Completer<void>>{};
    TtsRuleSynthesizer.synthesizeOverride = (rule, voice, role, text) async {
      final gate = Completer<void>();
      gates[voice] = gate;
      await gate.future;
      return {
        'dataBase64': base64Encode([4, 5, 6]),
        'format': 'mp3',
      };
    };
    try {
      final first = controller.previewVoice('ttsrule:mock296:narrator');
      await _waitFor(() => gates.containsKey('narrator'));
      final second = controller.previewVoice('ttsrule:mock296:male');
      await _waitFor(() => gates.containsKey('male'));
      gates['narrator']!.complete();
      await first;
      expect(bridge.calls.where((c) => c.startsWith('playFile')), isEmpty);
      gates['male']!.complete();
      await second;
      // 每次试听先 stop 旧播；只有最新一次下发播放。
      expect(bridge.calls.where((c) => c == 'stop').length, 2);
      expect(bridge.calls.where((c) => c.startsWith('playFile')).length, 1);
      expect(bridge.maxSounding, lessThanOrEqualTo(1));
    } finally {
      TtsRuleSynthesizer.synthesizeOverride = null;
      controller.dispose();
      await db.close();
    }
  });

  test('合成准备中暂停：旧句不响，恢复只播当前句一次', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    final bridge = _FakeBridge();
    final controller = TtsReadingController.testing(
      bridge: bridge,
      repository: repo,
      book: _book,
      chunks: const ['第九句。', '第十句。'],
    );
    controller.ttsRules = const [_rule];
    controller.multiSpeaker = true;
    controller.characterVoices = const TtsCharacterVoices(
      known: ['林晚'],
      voices: {'林晚': 'ttsrule:mock296:narrator'},
    );
    controller.debugResolveVoices(
      const ['第九句。', '第十句。'],
      const ['female', 'female'],
      const ['林晚', '林晚'],
    );
    var calls = 0;
    Completer<void>? gate;
    TtsRuleSynthesizer.synthesizeOverride = (rule, voice, role, text) async {
      calls++;
      if (calls == 1) {
        gate = Completer<void>();
        await gate!.future;
      }
      return {
        'dataBase64': base64Encode([7, 8, 9]),
        'format': 'mp3',
      };
    };
    try {
      final jump = controller.jumpToChunk(1);
      await _waitFor(() => gate != null);
      expect(controller.state, 'preparing');
      await controller.pause();
      expect(controller.state, 'paused');
      gate!.complete();
      await jump;
      expect(bridge.calls.where((c) => c.startsWith('playFile')), isEmpty);
      expect(bridge.sounding, isEmpty);

      await controller.resume();
      expect(bridge.calls.where((c) => c.startsWith('playFile')), [
        'playFile:第十句。',
      ]);
      expect(bridge.maxSounding, lessThanOrEqualTo(1));
    } finally {
      TtsRuleSynthesizer.synthesizeOverride = null;
      controller.dispose();
      await db.close();
    }
  });

  testWidgets('截图：本书角色面板留白', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    await repo.setSetting('tts_multi_v1', '1');
    final controller = TtsReadingController.instance;
    controller.multiSpeaker = true;
    controller.characterVoices = const TtsCharacterVoices();
    await tester.pumpWidget(
      RepaintBoundary(
        key: const ValueKey('shot296'),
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
    expect(find.byKey(const ValueKey('tts-character-add')), findsOneWidget);
    // 说明文字与自动角色实例全无，留白。
    expect(find.textContaining('识别到的说话人'), findsNothing);
    expect(find.textContaining('暂无角色'), findsNothing);
    expect(find.byKey(const ValueKey('tts-character-林晚')), findsNothing);
    expect(find.byKey(const ValueKey('tts-character-沈舟')), findsNothing);
    await tester.runAsync(() async {
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(const ValueKey('shot296')),
      );
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await Directory(_outDir).create(recursive: true);
      await File('$_outDir/batch296-character-blank.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });
    await db.close();
  });
}
