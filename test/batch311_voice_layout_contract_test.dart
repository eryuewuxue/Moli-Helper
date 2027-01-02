// batch311：config.voiceLayout 排版声明契约。
// {columns:1|2} 两处同列；{panel:{columns},selection:{columns}}
// 分开写；未声明默认配置面板 2、选声音页 1。
// Fish 与 Edge 内置规则写声明 panel 2 / selection 1。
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

Future<void> _shot(WidgetTester tester, String key, String name) async {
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

const _voices = [
  TtsRuleVoice(id: 'a', name: '音色甲', description: '女声 · 介绍甲'),
  TtsRuleVoice(id: 'b', name: '音色乙', description: '男声 · 介绍乙'),
  TtsRuleVoice(id: 'c', name: '音色丙', description: '女声 · 介绍丙'),
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('voiceLayout 解析：简写/分开/未声明/非法值', () {
    final both = TtsVoiceLayout.parse({'columns': 1});
    expect(both.panel, 1);
    expect(both.selection, 1);
    final split = TtsVoiceLayout.parse({
      'panel': {'columns': 2},
      'selection': {'columns': 1},
    });
    expect(split.panel, 2);
    expect(split.selection, 1);
    final numeric = TtsVoiceLayout.parse({'panel': 1, 'selection': 2});
    expect(numeric.panel, 1);
    expect(numeric.selection, 2);
    final none = TtsVoiceLayout.parse(null);
    expect(none.panel, 2);
    expect(none.selection, 1);
    final bad = TtsVoiceLayout.parse({'columns': 3});
    expect(bad.panel, 2);
    expect(bad.selection, 1);
    // 持久化往返。
    final rule = TtsRule(
      id: 'x',
      name: 'X',
      script: 's',
      voices: _voices,
      voiceLayout: split,
    );
    final back = TtsRule.fromJson(rule.toJson())!;
    expect(back.voiceLayout.panel, 2);
    expect(back.voiceLayout.selection, 1);
  });

  test('Fish 与 Edge 规则写声明 panel2/selection1', () async {
    final fish = await parseTtsRuleImport(
      File('/home/hatch/workspace/your_files/extensions/fish-audio-tts.js')
          .readAsStringSync(),
    );
    expect(fish.voiceLayout.panel, 2);
    expect(fish.voiceLayout.selection, 1);
    final edge = await parseTtsRuleImport(
      File('assets/tts/edge-tts.js').readAsStringSync(),
    );
    expect(edge.voiceLayout.panel, 2);
    expect(edge.voiceLayout.selection, 1);
    // 内置种子元数据同声明。
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    final rules = await loadTtsRules(repo);
    expect(rules.single.voiceLayout.panel, 2);
    expect(rules.single.voiceLayout.selection, 1);
    await db.close();
  });

  testWidgets('声明 panel1：配置面板一个一行', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    await saveTtsRules(repo, const [
      TtsRule(
        id: 'custom-tts',
        name: '自定义规则',
        script: 'x',
        voices: _voices,
        voiceLayout: TtsVoiceLayout(panelColumns: 1, selectionColumns: 2),
      ),
    ]);
    await tester.pumpWidget(
      RepaintBoundary(
        key: const ValueKey('shot311panel'),
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: MoliTheme.light(),
          home: TtsRulesPage(repository: repo),
        ),
      ),
    );
    await tester.pump();
    for (var i = 0; i < 30; i++) {
      if (find
          .byKey(const ValueKey('tts-rule-custom-tts'))
          .evaluate()
          .isNotEmpty) {
        break;
      }
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.tap(find.byKey(const ValueKey('tts-rule-custom-tts')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    final a = tester.getRect(find.byKey(const ValueKey('tts-rule-voice-a')));
    final b = tester.getRect(find.byKey(const ValueKey('tts-rule-voice-b')));
    expect(b.top, greaterThanOrEqualTo(a.bottom));
    expect(b.left, closeTo(a.left, 1));
    expect(a.width, greaterThan(300));
    await _shot(tester, 'shot311panel', 'batch311-panel-columns1.png');
    await db.close();
  });

  testWidgets('声明 selection2：选声音页两个一行', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    final controller = TtsReadingController.instance;
    controller.multiSpeaker = false;
    controller.voiceName = '';
    controller.characterVoices = const TtsCharacterVoices();
    addTearDown(() => controller.stop());
    const book = Book(
      id: 'b311',
      title: '茉莉与旧书页',
      author: 'test',
      format: 'txt',
      fileName: 'b311.txt',
      totalWords: 0,
      addedAt: 0,
      sourceBytes: 0,
    );
    await tester.pumpWidget(
      RepaintBoundary(
        key: const ValueKey('shot311voices'),
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: MoliTheme.light(),
          home: TtsScreen(
            repository: repo,
            book: book,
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
    for (var i = 0; i < 30 && controller.ttsRules.isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
    controller.ttsRules = const [
      TtsRule(
        id: 'custom-tts',
        name: '自定义规则',
        script: 'x',
        voices: _voices,
        voiceLayout: TtsVoiceLayout(panelColumns: 1, selectionColumns: 2),
      ),
    ];
    await tester.ensureVisible(find.text('系统默认音色'));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.text('系统默认音色'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    final a = tester.getRect(
      find.byKey(const ValueKey('tts-voice-ttsrule:custom-tts:a')),
    );
    final b = tester.getRect(
      find.byKey(const ValueKey('tts-voice-ttsrule:custom-tts:b')),
    );
    final c = tester.getRect(
      find.byKey(const ValueKey('tts-voice-ttsrule:custom-tts:c')),
    );
    expect(b.top, closeTo(a.top, 1));
    expect(b.width, closeTo(a.width, 1));
    expect(b.left, greaterThan(a.right));
    expect(c.top, greaterThanOrEqualTo(a.bottom));
    expect(c.left, closeTo(a.left, 1));
    await _shot(tester, 'shot311voices', 'batch311-selection-columns2.png');
    await db.close();
  });
}
