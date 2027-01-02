// batch293：TTS 规则导入框架 + Fish 规则 + 原生多人朗读。
import 'dart:convert';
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
  id: 'b293',
  title: '茉莉与旧书页',
  author: 'test',
  format: 'txt',
  fileName: 'b293.txt',
  totalWords: 0,
  addedAt: 0,
  sourceBytes: 0,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('多人切分：旁白/男/女/未定', () {
    final segments = splitForMultiSpeech(
      '清晨，他推开门。“你来了。”他笑着说。\n'
      '她抬起头。“等你很久了。”\n'
      '“走吧。”\n'
      '风停了。',
    );
    expect(segments.map((s) => s.role).toList(), [
      'narrator',
      'male',
      'narrator',
      'narrator',
      'female',
      'male',
      'narrator',
    ]);
    expect(segments[1].text, '你来了。');
    expect(segments[4].text, '等你很久了。');
  });

  test('多人切分关性别启发式：对话归 unknown', () {
    final segments = splitForMultiSpeech('她说。“你好。”', genderHeuristic: false);
    expect(segments.last.role, 'unknown');
  });

  test('Fish 规则沙盒提取 config：字段与音色齐全', () async {
    final script = File(
      '/home/hatch/workspace/your_files/extensions/fish-audio-tts.js',
    ).readAsStringSync();
    final rule = await parseTtsRuleImport(script);
    expect(rule.id, 'fish-audio-tts');
    expect(rule.name, 'Fish Audio');
    expect(rule.fields.map((f) => f.id), ['apiKey', 'model']);
    expect(rule.fields.first.secret, isTrue);
    expect(rule.voices.map((v) => v.name), ['旁白', '男声', '女声', '御姐']);
    expect(script.contains('api.fish.audio/v1/tts'), isTrue);
    expect(script.contains('Bearer '), isTrue);
  });

  test('合成 mock 落缓存，第二次命中不重复合成', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    final dir = await Directory.systemTemp.createTemp('tts293');
    var calls = 0;
    TtsRuleSynthesizer.synthesizeOverride = (rule, voice, role, text) async {
      calls++;
      return {
        'dataBase64': base64Encode([1, 2, 3, 4]),
        'format': 'mp3',
      };
    };
    try {
      const rule = TtsRule(
        id: 'mock',
        name: 'Mock',
        script: 'var config={id:"mock",name:"Mock",type:"tts"};',
        values: {'apiKey': 'secret-value'},
      );
      final synth = TtsRuleSynthesizer(repo, cacheDirOverride: dir);
      final a = await synth.synthesize(
        rule: rule,
        voiceId: 'narrator',
        role: 'narrator',
        text: '你好。',
      );
      final b = await synth.synthesize(
        rule: rule,
        voiceId: 'narrator',
        role: 'narrator',
        text: '你好。',
      );
      expect(a.path, b.path);
      expect(calls, 1);
      expect(a.path.contains('secret'), isFalse);
    } finally {
      TtsRuleSynthesizer.synthesizeOverride = null;
      await dir.delete(recursive: true);
      await db.close();
    }
  });

  test('规则存储往返，导出脚本不含配置密钥', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    const rule = TtsRule(
      id: 'r1',
      name: 'R',
      script: 'var config={id:"r1",name:"R",type:"tts"};',
      fields: [TtsRuleField(id: 'apiKey', label: 'API Key', type: 'password')],
      values: {'apiKey': 'sk-local-only'},
    );
    await saveTtsRules(repo, [rule]);
    final loaded = await loadTtsRules(repo);
    // batch302：内置 Edge 种子在册，自定义规则随后。
    expect(loaded.first.id, builtinEdgeTtsRuleId);
    final custom = loaded.singleWhere((r) => r.id == 'r1');
    expect(custom.values['apiKey'], 'sk-local-only');
    expect(custom.script.contains('sk-local-only'), isFalse);
    expect(normalizeTtsVoiceId('ttsrule:r1:narrator'), 'ttsrule:r1:narrator');
    await db.close();
  });

  testWidgets('截图：TTS 规则页 + 朗读音色选择', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    await saveTtsRules(repo, const [
      TtsRule(
        id: 'fish-audio-tts',
        name: 'Fish Audio',
        script: 'x',
        fields: [
          TtsRuleField(id: 'apiKey', label: 'API Key', type: 'password'),
        ],
        voices: [
          TtsRuleVoice(id: 'narrator', name: '旁白', role: 'narrator'),
          TtsRuleVoice(id: 'male', name: '男声', role: 'male'),
          TtsRuleVoice(id: 'female', name: '女声', role: 'female'),
        ],
      ),
    ]);

    Future<void> shot(String name) async {
      await tester.pump(const Duration(milliseconds: 100));
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(const ValueKey('shot')),
      );
      await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 2);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        await Directory(_outDir).create(recursive: true);
        await File('$_outDir/$name.png')
            .writeAsBytes(bytes!.buffer.asUint8List());
      });
    }

    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: RepaintBoundary(
          key: const ValueKey('shot'),
          child: TtsRulesPage(repository: repo),
        ),
      ),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('微软 Edge'), findsOneWidget);
    expect(find.text('Fish Audio'), findsOneWidget);
    await shot('batch293-tts-rules');

    final controller = TtsReadingController.instance;
    controller.ttsRules =
        await tester.runAsync(() => loadTtsRules(repo)) ?? const [];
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
                blocks: [ContentBlock.paragraph('他说。“你好。”')],
                assets: {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.text('系统默认音色'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.drag(find.text('微软 Edge（在线规则）'), const Offset(0, -900));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Fish Audio（在线规则）'), findsOneWidget);
    await shot('batch293-tts-voices');
    await db.close();
  });
}
