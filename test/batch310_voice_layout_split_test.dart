// batch310：TTS 配置面板音色两个一行等宽对齐；
// 朗读选声音页保持一个一行完整信息。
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

  testWidgets('batch310 朗读选声音一个一行完整信息', (tester) async {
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
      id: 'b310',
      title: '茉莉与旧书页',
      author: 'test',
      format: 'txt',
      fileName: 'b310.txt',
      totalWords: 0,
      addedAt: 0,
      sourceBytes: 0,
    );
    await tester.pumpWidget(
      RepaintBoundary(
        key: const ValueKey('shot310voices'),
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
    expect(controller.ttsRules, isNotEmpty);
    await tester.ensureVisible(find.text('系统默认音色'));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.text('系统默认音色'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    // 等内置规则音色加载进列表再量布局。
    for (var i = 0; i < 20; i++) {
      if (find.text('晓晓').evaluate().isNotEmpty) break;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }

    expect(find.text('选择声音'), findsOneWidget);
    Rect cell(String short) => tester.getRect(
      find.byKey(ValueKey('tts-voice-ttsrule:edge-tts:$short')),
    );
    final v1 = cell('zh-CN-XiaoxiaoNeural');
    final v2 = cell('zh-CN-XiaoyiNeural');
    final v3 = cell('zh-CN-YunxiNeural');
    // 一个一行：逐行向下、左对齐同宽整行。
    expect(v2.top, greaterThan(v1.bottom));
    expect(v3.top, greaterThan(v2.bottom));
    expect(v2.left, closeTo(v1.left, 1));
    expect(v3.left, closeTo(v1.left, 1));
    expect(v2.width, closeTo(v1.width, 1));
    expect(v3.width, closeTo(v1.width, 1));
    for (final text in ['晓晓', '女声 · 温暖自然', '晓伊', '女声 · 活泼明快']) {
      expect(find.text(text), findsOneWidget, reason: text);
      final widget = tester.widget<Text>(find.text(text));
      expect(widget.maxLines, isNull, reason: text);
      expect(widget.overflow, isNull, reason: text);
      expect(widget.softWrap, isTrue, reason: text);
    }
    await _shot(
      tester,
      'shot310voices',
      'batch310-voice-sheet-one-per-row.png',
    );
    await tester.tapAt(const Offset(206, 40));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.runAsync(() => controller.stop());
    await db.close();
  });

  testWidgets('batch310 配置面板两个一行等宽', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    rootBundle.clear();
    await tester.pumpWidget(
      RepaintBoundary(
        key: const ValueKey('shot310panel'),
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
          .byKey(const ValueKey('tts-rule-edge-tts'))
          .evaluate()
          .isNotEmpty) {
        break;
      }
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.tap(find.byKey(const ValueKey('tts-rule-edge-tts')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    Rect cell(String short) =>
        tester.getRect(find.byKey(ValueKey('tts-rule-voice-$short')));
    final title = tester.getRect(
      find.byKey(const ValueKey('tts-rule-config-title')),
    );
    final v1 = cell('zh-CN-XiaoxiaoNeural');
    final v2 = cell('zh-CN-XiaoyiNeural');
    final v3 = cell('zh-CN-YunxiNeural');
    final v4 = cell('zh-CN-YunyangNeural');
    // 左列与标题同左缘（batch309 靠左保留），两列等宽，
    // 同行顶对齐，下一行左列回到标题左缘。
    expect(v1.left, closeTo(title.left, 1));
    expect(v2.top, closeTo(v1.top, 1));
    expect(v2.width, closeTo(v1.width, 1));
    expect(v2.left, greaterThan(v1.right));
    expect(v3.top, greaterThanOrEqualTo(v1.bottom));
    expect(v3.left, closeTo(v1.left, 1));
    expect(v4.left, closeTo(v2.left, 1));
    expect(v4.width, closeTo(v1.width, 1));
    // 名字+介绍完整显示不省略。
    for (final text in ['晓晓', '女声 · 温暖自然', '晓伊', '女声 · 活泼明快']) {
      expect(find.text(text), findsOneWidget, reason: text);
      final widget = tester.widget<Text>(find.text(text));
      expect(widget.maxLines, isNull, reason: text);
      expect(widget.overflow, isNull, reason: text);
      expect(widget.softWrap, isTrue, reason: text);
    }
    await _shot(
      tester,
      'shot310panel',
      'batch310-config-panel-two-per-row.png',
    );
    await db.close();
  });
}
