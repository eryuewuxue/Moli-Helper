// batch302：删软件自带微软组、
// edge-tts 内置规则、介绍行进规则；
// batch303：TTS 规则列表只显名字居中、无音色副标题。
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
  id: 'b302',
  title: '茉莉与旧书页',
  author: 'test',
  format: 'txt',
  fileName: 'b302.txt',
  totalWords: 0,
  addedAt: 0,
  sourceBytes: 0,
);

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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('内置 Edge：资产与交付文件一致，介绍行齐全', () async {
    final asset = File('assets/tts/edge-tts.js').readAsStringSync();
    final delivered = File(
      '/home/hatch/workspace/your_files/extensions/edge-tts.js',
    ).readAsStringSync();
    expect(asset, delivered);
    final rule = await parseTtsRuleImport(asset);
    expect(rule.voices.length, 14);
    expect(rule.voices.map((v) => v.description), [
      '女声 · 温暖自然',
      '女声 · 活泼明快',
      '男声 · 阳光清爽',
      '男声 · 专业播报',
      '男声 · 浑厚有力',
      '男声 · 少年感',
      '女声 · 东北口音',
      '女声 · 陕西口音',
      '女声 · 台湾口音',
      '女声 · 台湾口音',
      '男声 · 台湾口音',
      '女声 · 粤语',
      '女声 · 粤语',
      '男声 · 粤语',
    ]);
    // Dart 内置元数据与脚本 voices 一致。
    expect(
      builtinEdgeTtsVoices.map((v) => v.toJson()).toList(),
      rule.voices.map((v) => v.toJson()).toList(),
    );
  });

  test('开箱种子、启停保留、删除不复活、恢复、旧导入升级', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    // 首次读即种子内置 Edge 并落盘。
    var rules = await loadTtsRules(repo);
    expect(rules.single.id, builtinEdgeTtsRuleId);
    expect(rules.single.builtin, isTrue);
    expect(rules.single.enabled, isTrue);
    expect(rules.single.voices.first.description, '女声 · 温暖自然');
    // 停用后重读保留停用，不被种子覆盖。
    await saveTtsRules(repo, [rules.single.copyWith(enabled: false)]);
    rules = await loadTtsRules(repo);
    expect(rules.single.enabled, isFalse);
    // 删除后不自动复活。
    rules = await deleteTtsRule(repo, rules, rules.single);
    expect(rules, isEmpty);
    expect(await loadTtsRules(repo), isEmpty);
    // 恢复内置：回来且启用。
    rules = await restoreBuiltinEdgeTtsRule(repo);
    expect(rules.single.id, builtinEdgeTtsRuleId);
    expect(rules.single.enabled, isTrue);
    // batch301 手动导入的同 id 旧规则升级为内置一份，
    // 保留停用状态，介绍行补齐。
    await saveTtsRules(repo, const [
      TtsRule(
        id: builtinEdgeTtsRuleId,
        name: '微软 Edge',
        script: 'old-script',
        voices: [TtsRuleVoice(id: 'zh-CN-XiaoxiaoNeural', name: '晓晓')],
        enabled: false,
      ),
    ]);
    rules = await loadTtsRules(repo);
    expect(rules.length, 1);
    expect(rules.single.builtin, isTrue);
    expect(rules.single.enabled, isFalse);
    expect(rules.single.script, contains('moli.wsRequest'));
    expect(rules.single.voices.length, 14);
    await db.close();
  });

  test('旧 edge: 音色迁移到内置规则音色', () {
    expect(
      normalizeTtsVoiceId('edge:zh-CN-YunxiNeural'),
      'ttsrule:edge-tts:zh-CN-YunxiNeural',
    );
    expect(normalizeTtsVoiceId('edge:zh-CN-UnknownNeural'), '');
    expect(normalizeTtsVoiceId(''), '');
  });

  testWidgets('batch308 截图：选声音音色一个一行+介绍完整，无自带微软组', (tester) async {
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
    await tester.pumpWidget(
      RepaintBoundary(
        key: const ValueKey('shot302'),
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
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
    expect(find.text('系统默认'), findsOneWidget);
    // 软件自带微软组已删，只剩内置规则组。
    expect(find.text('微软神经语音（在线）'), findsNothing);
    expect(find.text('微软 Edge（在线规则）'), findsOneWidget);
    for (final text in [
      '晓晓',
      '女声 · 温暖自然',
      '晓伊',
      '女声 · 活泼明快',
      '云希',
      '男声 · 阳光清爽',
      '云扬',
      '男声 · 专业播报',
    ]) {
      expect(find.text(text), findsOneWidget, reason: text);
    }
    // batch308 一个一行：晓晓/晓伊/云希逐行向下、左对齐
    // 同宽；名字与介绍不设省略，长了换行完整显示。
    Finder cell(String short) =>
        find.byKey(ValueKey('tts-voice-ttsrule:edge-tts:$short'));
    final xiaoxiao = tester.getRect(cell('zh-CN-XiaoxiaoNeural'));
    final xiaoyi = tester.getRect(cell('zh-CN-XiaoyiNeural'));
    final yunxi = tester.getRect(cell('zh-CN-YunxiNeural'));
    expect(xiaoyi.top, greaterThan(xiaoxiao.bottom));
    expect(yunxi.top, greaterThan(xiaoyi.bottom));
    expect(xiaoyi.left, xiaoxiao.left);
    expect(yunxi.left, xiaoxiao.left);
    expect(xiaoyi.width, xiaoxiao.width);
    expect(yunxi.width, xiaoxiao.width);
    for (final text in ['晓晓', '女声 · 温暖自然']) {
      final widget = tester.widget<Text>(find.text(text));
      expect(widget.maxLines, isNull, reason: text);
      expect(widget.overflow, isNull, reason: text);
      expect(widget.softWrap, isTrue, reason: text);
    }

    await _shot(tester, 'shot302', 'batch308-voice-sheet.png');
    await db.close();
  });

  testWidgets('截图：TTS 规则列表只显名字居中，无音色副标题', (tester) async {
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
        voices: [
          TtsRuleVoice(id: 'narrator', name: '旁白'),
          TtsRuleVoice(id: 'male', name: '男声'),
          TtsRuleVoice(id: 'female', name: '女声'),
        ],
      ),
    ]);
    await tester.pumpWidget(
      RepaintBoundary(
        key: const ValueKey('shot303'),
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: MoliTheme.light(),
          home: TtsRulesPage(repository: repo),
        ),
      ),
    );
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
    await tester.pump(const Duration(milliseconds: 300));

    // 内置 Edge 开箱在册，与 Fish 同列，可启停。
    expect(find.text('微软 Edge'), findsOneWidget);
    expect(find.text('Fish Audio'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('tts-rule-enabled-edge-tts')),
      findsOneWidget,
    );
    // 音色名副标题全删。
    expect(find.textContaining('旁白 · 男声'), findsNothing);
    expect(find.textContaining('晓晓'), findsNothing);
    // 名字高低居中：名字中心与行容器中心差 <1dp。
    for (final id in ['edge-tts', 'fish-audio-tts']) {
      final row = tester.getRect(find.byKey(ValueKey('tts-rule-$id')));
      final name = tester.getRect(
        find.descendant(
          of: find.byKey(ValueKey('tts-rule-$id')),
          matching: find.byType(Text),
        ),
      );
      expect((name.center.dy - row.center.dy).abs(), lessThan(1), reason: id);
    }

    await _shot(tester, 'shot303', 'batch303-tts-rules.png');
    await db.close();
  });
}
