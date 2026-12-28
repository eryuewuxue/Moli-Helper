// Batch13: TTS 浮窗按暂停来源区分——朗读页暂停离开后不弹迷你条，
// 迷你条自身暂停保留浮窗；朗读中离开照常显示。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/reader/tts_engine.dart';
import 'package:moli_reader/features/reader/tts_mini_player.dart';

const _book = Book(
  id: 'b1',
  title: '茉莉花开',
  author: '佚名',
  format: 'txt',
  fileName: 'moli.txt',
  totalWords: 1000,
  addedAt: 0,
  sourceBytes: 100,
);
const _outDir = '/home/hatch/workspace/your_files/screenshots';

void main() {
  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('com.moli.reader/tts'),
          (call) async => null,
        );
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('com.moli.reader/tts'),
          null,
        );
  });

  TtsReadingController seeded({
    String state = 'speaking',
    bool suppressed = false,
  }) {
    final c = TtsReadingController.testing(book: _book);
    c.debugSeedMiniPlayer(
      book: _book,
      chapterTitle: '第一章',
      state: state,
      hasNextChapter: true,
      miniPlayerSuppressed: suppressed,
    );
    return c;
  }

  Future<void> pumpMini(WidgetTester tester, TtsReadingController c) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: Scaffold(
          body: Stack(
            children: [
              const SizedBox.expand(),
              TtsMiniPlayer(controller: c, onOpen: () {}),
            ],
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  testWidgets('朗读页暂停后迷你条不出现', (tester) async {
    final c = seeded();
    await c.pause(fromTtsPage: true);
    expect(c.state, 'paused');
    expect(c.miniPlayerHidden, isTrue);
    await pumpMini(tester, c);
    expect(find.byKey(const ValueKey('tts-mini-player')), findsNothing);
  });

  testWidgets('迷你条自身暂停保留浮窗，恢复后仍显示', (tester) async {
    final c = seeded();
    await pumpMini(tester, c);
    expect(find.byKey(const ValueKey('tts-mini-player')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('tts-mini-player-toggle')));
    await tester.pump();
    expect(c.state, 'paused');
    expect(c.miniPlayerHidden, isFalse);
    expect(find.byKey(const ValueKey('tts-mini-player')), findsOneWidget);
    expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('tts-mini-player-toggle')));
    await tester.pump();
    expect(c.state, 'speaking');
    expect(find.byKey(const ValueKey('tts-mini-player')), findsOneWidget);
  });

  testWidgets('朗读页暂停后恢复播放，离开照常出浮窗', (tester) async {
    final c = seeded();
    await c.pause(fromTtsPage: true);
    await c.resume();
    expect(c.state, 'speaking');
    expect(c.miniPlayerHidden, isFalse);
    await pumpMini(tester, c);
    expect(find.byKey(const ValueKey('tts-mini-player')), findsOneWidget);
    // 再次在朗读页暂停又隐藏；普通暂停不隐藏。
    await c.pause();
    expect(c.miniPlayerHidden, isFalse);
  });

  testWidgets('对比截图：朗读页暂停无浮窗 / 浮窗暂停保留', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final hidden = seeded(state: 'paused', suppressed: true);
    final kept = seeded(state: 'paused');
    // 迷你条按 MediaQuery 尺寸定位，半屏面板需覆写尺寸，
    // 否则条定位到面板外被裁掉。
    Widget panel(String label, TtsReadingController c) => Expanded(
      child: MediaQuery(
        data: const MediaQueryData(size: Size(412, 457)),
        child: Stack(
          children: [
            const SizedBox.expand(),
            Positioned(
              left: 24,
              top: 24,
              child: Text(
                label,
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                  color: Colors.black87,
                ),
              ),
            ),
            TtsMiniPlayer(controller: c, onOpen: () {}),
          ],
        ),
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: RepaintBoundary(
          key: const ValueKey('shot'),
          child: Scaffold(
            body: Column(
              children: [
                panel('朗读页暂停后回到书架：无浮窗', hidden),
                const Divider(height: 1),
                panel('浮窗里点暂停：浮窗保留', kept),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    // 只有保留的那条。
    expect(find.byKey(const ValueKey('tts-mini-player')), findsOneWidget);
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await Directory(_outDir).create(recursive: true);
      await File('$_outDir/batch13-tts-mini-pause-source.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });
  });
}
