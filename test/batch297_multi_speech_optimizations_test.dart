// batch297：多人朗读四项优化——无标记对话轮换、短句
// 合并（高亮/跳句原句粒度）、在线预取下 3 句、同性别
// 手动角色自动分声。
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/reader/tts_engine.dart';
import 'package:moli_reader/features/reader/tts_rule.dart';

const _book = Book(
  id: 'b297',
  title: '茉莉与旧书页',
  author: 'test',
  format: 'txt',
  fileName: 'b297.txt',
  totalWords: 0,
  addedAt: 0,
  sourceBytes: 0,
);

class _FakeBridge extends SystemTtsBridge {
  final List<String> calls = [];
  SystemTtsStatus statusValue = const SystemTtsStatus(state: 'speaking');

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
    calls.add('play:${chunks.join('|')}:$index:$voice');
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
  }

  @override
  Future<void> jump(int index) async => calls.add('jump:$index');

  @override
  Future<void> stop() async => calls.add('stop');

  @override
  Future<SystemTtsStatus> status() async => statusValue;
}

const _rule = TtsRule(
  id: 'mock297',
  name: 'Mock',
  script: 'var config={id:"mock297",name:"Mock",type:"tts"};',
  voices: [
    TtsRuleVoice(id: 'narrator', name: '旁白', role: 'narrator'),
    TtsRuleVoice(id: 'male', name: '男声', role: 'male'),
    TtsRuleVoice(id: 'female', name: '女声', role: 'female'),
  ],
);

Future<void> _waitFor(bool Function() ready) async {
  for (var i = 0; i < 300 && !ready(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(ready(), isTrue);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory cacheDir;

  setUpAll(() async {
    cacheDir = await Directory.systemTemp.createTemp('tts297');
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

  test('无标记对话按对方轮换，长旁白重置后不硬猜', () {
    final segments = splitForMultiSpeech(
      '林晚笑道：“你来了。”她眉眼弯弯。\n'
      '“嗯。”\n'
      '“路上冷吗？”\n'
      '“不冷。”\n'
      '夜色渐渐沉了下来，院子里只剩下风吹过竹叶的细碎声响。\n'
      '“走吧。”',
    );
    final dialogue = segments.where((s) => s.role != 'narrator').toList();
    expect(dialogue.map((s) => s.role), [
      'female',
      'male',
      'female',
      'male',
      'unknown',
    ]);

    // 同一角色后文无代词也沿用已识别性别。
    final sameSpeaker = splitForMultiSpeech(
      '沈舟沉声道：“跟我来。”他转身就走。\n“去哪？”\n“别问。”沈舟道。',
    );
    expect(sameSpeaker.where((s) => s.role != 'narrator').map((s) => s.role), [
      'male',
      'female',
      'male',
    ]);
  });

  test('短句合并组：同角色合并、高亮偏移映射回原句', () {
    final units = buildTtsPlaybackUnits(
      chunks: const ['嗯。', '我知道了。', '走吧。', '她转身离开了院子。'],
      roles: const ['male', 'male', 'male', 'narrator'],
      speakers: const ['沈舟', '沈舟', '沈舟', ''],
      voices: const ['v1', 'v1', 'v1', 'v2'],
    );
    expect(units, hasLength(2));
    expect(units.first.text, '嗯。我知道了。走吧。');
    expect(units.first.start, 0);
    expect(units.first.endExclusive, 3);
    expect(units.first.chunkAtTextOffset(const ['嗯。', '我知道了。', '走吧。'], 3), 1);
    // breakAt 强制断开：跳到组中间从该原句起播。
    final broken = buildTtsPlaybackUnits(
      chunks: const ['嗯。', '我知道了。', '走吧。'],
      roles: const ['male', 'male', 'male'],
      speakers: const ['沈舟', '沈舟', '沈舟'],
      voices: const ['v1', 'v1', 'v1'],
      breakAt: 1,
    );
    expect(broken.map((u) => u.start), [0, 1]);
  });

  test('在线合并合成一次，跳到组中间原句粒度不变', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    final bridge = _FakeBridge();
    const chunks = ['嗯。', '我知道了。', '走吧。'];
    final controller = TtsReadingController.testing(
      bridge: bridge,
      repository: repo,
      book: _book,
      chunks: chunks,
    );
    controller.ttsRules = const [_rule];
    controller.multiSpeaker = true;
    controller.characterVoices = const TtsCharacterVoices(
      known: ['沈舟'],
      voices: {'沈舟': 'ttsrule:mock297:male'},
    );
    controller.debugResolveVoices(
      chunks,
      const ['male', 'male', 'male'],
      const ['沈舟', '沈舟', '沈舟'],
    );
    final synthesized = <String>[];
    TtsRuleSynthesizer.synthesizeOverride = (rule, voice, role, text) async {
      synthesized.add(text);
      return {
        'dataBase64': base64Encode([1]),
        'format': 'mp3',
      };
    };
    try {
      expect(controller.chunkCount, 3);
      expect(controller.playbackUnits, hasLength(1));
      await controller.jumpToChunk(0);
      await _waitFor(() => bridge.calls.any((c) => c == 'playFile:嗯。我知道了。走吧。'));
      expect(synthesized, ['嗯。我知道了。走吧。']);
      // 跳到组中间第二句：从该原句起播，不重读第一句。
      await controller.jumpToChunk(1);
      await _waitFor(() => bridge.calls.any((c) => c == 'playFile:我知道了。走吧。'));
      expect(controller.chunkIndex, 1);
      expect(controller.currentText, '我知道了。');
    } finally {
      TtsRuleSynthesizer.synthesizeOverride = null;
      controller.dispose();
      await db.close();
    }
  });

  test('在线预取下 3 句，失败不阻塞，缓存命中不重合成', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    final bridge = _FakeBridge();
    // 每句足够长且角色交替，不触发短句合并。
    const chunks = [
      '第一句是旁白的长长叙述内容啊。',
      '第二句是男声的长长对话内容啊。',
      '第三句是女声的长长对话内容啊。',
      '第四句是男声的长长对话内容啊。',
      '第五句是女声的长长对话内容啊。',
    ];
    final controller = TtsReadingController.testing(
      bridge: bridge,
      repository: repo,
      book: _book,
      chunks: chunks,
    );
    controller.ttsRules = const [_rule];
    controller.multiSpeaker = true;
    controller.multiVoices = const {
      'narrator': 'ttsrule:mock297:narrator',
      'male': 'ttsrule:mock297:male',
      'female': 'ttsrule:mock297:female',
    };
    controller.debugResolveVoices(
      chunks,
      const ['narrator', 'male', 'female', 'male', 'female'],
      const ['', '', '', '', ''],
    );
    final synthesized = <String>[];
    TtsRuleSynthesizer.synthesizeOverride = (rule, voice, role, text) async {
      synthesized.add(text);
      if (text == chunks[2]) throw StateError('预取失败模拟');
      return {
        'dataBase64': base64Encode([2]),
        'format': 'mp3',
      };
    };
    try {
      await controller.jumpToChunk(0);
      // 当前句播出 + 预取下 3 句（第 3 句失败被跳过，
      // 第 4 句仍预取；第 5 句不在预取范围）。
      await _waitFor(() => synthesized.contains(chunks[3]));
      expect(bridge.calls, contains('playFile:${chunks[0]}'));
      expect(synthesized, containsAll([chunks[0], chunks[1], chunks[3]]));
      expect(synthesized, isNot(contains(chunks[4])));
      expect(controller.state, 'speaking');

      // 再跳回第一句：当前句与已预取句命中缓存，
      // synthesizeOverride 不再被调用（失败句除外）。
      synthesized.clear();
      await controller.jumpToChunk(0);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(synthesized.where((t) => t != chunks[2]), isEmpty);
    } finally {
      TtsRuleSynthesizer.synthesizeOverride = null;
      controller.dispose();
      await db.close();
    }
  });

  test('同性别手动角色自动分不同声，用户改选优先并持久化', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    final bridge = _FakeBridge();
    const chunks = ['跟我来。', '好。', '走吧。'];
    final controller = TtsReadingController.testing(
      bridge: bridge,
      repository: repo,
      book: _book,
      chunks: chunks,
    );
    controller.multiSpeaker = true;
    controller.debugResolveVoices(
      chunks,
      const ['male', 'male', 'male'],
      const ['沈舟', '陆遥', '沈舟'],
    );
    try {
      await controller.addCharacter('沈舟');
      await controller.addCharacter('陆遥');
      final auto = controller.characterVoices.autoVoices;
      expect(auto.keys, containsAll(['沈舟', '陆遥']));
      expect(auto['沈舟'], isNot(auto['陆遥']));
      // 自动分配不占用男声档默认音色。
      expect(
        auto.values,
        isNot(contains('ttsrule:edge-tts:zh-CN-YunxiNeural')),
      );
      // 持久化往返保留自动分配。
      final saved = await loadTtsCharacterVoices(repo, _book.id);
      expect(saved.autoVoices, auto);
      // 用户改选优先于自动分配。
      await controller.setCharacterVoice(
        '沈舟',
        'ttsrule:edge-tts:zh-CN-YunxiaNeural',
      );
      expect(
        controller
            .debugResolveVoices(
              chunks,
              const ['male', 'male', 'male'],
              const ['沈舟', '陆遥', '沈舟'],
            )
            .first,
        'ttsrule:edge-tts:zh-CN-YunxiaNeural',
      );
      // 用户选跟随识别：清自动且不再自动分配。
      await controller.setCharacterVoice('陆遥', '');
      expect(controller.characterVoices.autoVoices, isNot(contains('陆遥')));
      expect(controller.characterVoices.autoOptOut, contains('陆遥'));
    } finally {
      controller.dispose();
      await db.close();
    }
  });
}
