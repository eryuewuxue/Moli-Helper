// Batch82: 横屏画面 contain 居中铺满、网址行不压画面（进更多功能）、
// 倍速到 3.0、方向两档默认竖屏。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/reader/video_player_screen.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 60)),
    );
    await tester.pump(const Duration(milliseconds: 60));
  }
}

void main() {
  testWidgets('横屏 contain 居中、网址不压画面、倍速3.0、默认竖屏', (tester) async {
    tester.view.physicalSize = const Size(915 * 2, 412 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async => null,
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    addTearDown(db.close);
    const book = Book(
      id: 'video82',
      title: '熊二已经似了十年了',
      author: '导演甲',
      format: 'extension',
      fileName: 'video82',
      totalWords: 0,
      addedAt: 0,
      sourcePath: '',
      sourceBytes: 0,
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: RepaintBoundary(
          key: const ValueKey('shot82'),
          child: VideoPlayerScreen(
            book: book,
            repository: repo,
            initialLandscape: true,
            debugContent: parseVideoContent({
              'url': 'https://cdn.x.com/upgcxcode/ep1.mp4',
              'width': 1920,
              'height': 1080,
              'duration': 67,
            }),
            debugMetas: const [
              ChapterMeta(index: 0, title: '第1集', wordCount: 0, locator: 'ep1'),
            ],
          ),
        ),
      ),
    );
    await _settle(tester);
    // 画面 contain：高铺满 412，宽 732 居中，左右黑边对称。
    final surface = tester.getRect(find.byKey(const ValueKey('video-surface')));
    expect(surface.height, closeTo(412, 1));
    expect(surface.width, closeTo(732.4, 1));
    expect(surface.left, closeTo(915 - surface.right, 1));
    // 网址行不在画面上。
    expect(find.textContaining('cdn.x.com'), findsNothing);
    // 方向两档：当前横屏，无「自动」。
    expect(find.text('横屏'), findsOneWidget);
    expect(find.text('自动'), findsNothing);

    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot82')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      final png = data!.buffer.asUint8List();
      await Directory(_outDir).create(recursive: true);
      await File('$_outDir/batch82-video-fill-landscape.png').writeAsBytes(png);
      expect(png.length, greaterThan(1000));
    });

    // 点屏幕呼出/退出菜单：手势层在平台视图之上，控件不吞。
    await tester.tap(find.byIcon(Icons.play_arrow));
    await _settle(tester);
    double controlsOpacity() => tester
        .widget<AnimatedOpacity>(find.byKey(const ValueKey('video-controls')))
        .opacity;
    expect(controlsOpacity(), 1);
    await tester.tapAt(const Offset(60, 206));
    await tester.pump(const Duration(milliseconds: 600));
    expect(controlsOpacity(), 0);
    await tester.tapAt(const Offset(60, 206));
    await tester.pump(const Duration(milliseconds: 600));
    expect(controlsOpacity(), 1);

    // 更多功能里能看到网址。
    await tester.tap(find.byIcon(Icons.more_vert));
    await _settle(tester);
    expect(find.textContaining('cdn.x.com'), findsOneWidget);
    await tester.tapAt(const Offset(10, 10));
    await _settle(tester);

    // 倍速菜单到 3.0。
    await tester.tap(find.text('1.0×'));
    await _settle(tester);
    expect(find.text('2.5×'), findsOneWidget);
    expect(find.text('3.0×'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
