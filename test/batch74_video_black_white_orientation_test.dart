// Batch74: 视频黑底白字白图标不用胶囊、进页前定横竖。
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
import 'package:moli_reader/widgets/floating_button.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 60)),
    );
    await tester.pump(const Duration(milliseconds: 60));
  }
}

Future<void> _shot(WidgetTester tester, String key, String name) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(ValueKey(key)),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    final png = data!.buffer.asUint8List();
    await Directory(_outDir).create(recursive: true);
    await File('$_outDir/$name').writeAsBytes(png);
    expect(png.length, greaterThan(1000));
  });
}

void main() {
  testWidgets('黑底白字白图标无胶囊，进页前定横屏', (tester) async {
    final calls = <MethodCall>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        calls.add(call);
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    tester.view.physicalSize = const Size(915 * 2, 412 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    addTearDown(db.close);
    const book = Book(
      id: 'video74',
      title: '斗破：炎帝助我登临帝境',
      author: '导演甲',
      format: 'extension',
      fileName: 'video74',
      totalWords: 0,
      addedAt: 0,
      sourcePath: '',
      sourceBytes: 0,
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: RepaintBoundary(
          key: const ValueKey('shot74'),
          child: VideoPlayerScreen(
            book: book,
            repository: repo,
            initialLandscape: true,
            debugContent: parseVideoContent({
              'url': 'https://cdn.x.com/ep1.mp4',
              'width': 1920,
              'height': 1080,
              'duration': 372,
            }),
            debugMetas: const [
              ChapterMeta(index: 0, title: '第1集', wordCount: 0, locator: 'ep1'),
            ],
          ),
        ),
      ),
    );
    await _settle(tester);
    // 首帧前已请求横屏（进页不先竖后横）。
    final orientationCalls = calls.where(
      (c) => c.method == 'SystemChrome.setPreferredOrientations',
    );
    expect(orientationCalls, isNotEmpty);
    expect('${orientationCalls.first.arguments}', contains('landscape'));
    // 无胶囊组件，标题白字、图标白。
    expect(find.byType(MoliFloatingCapsule), findsNothing);
    expect(find.byType(MoliFloatingButton), findsNothing);
    final title = tester.widget<Text>(find.text('斗破：炎帝助我登临帝境'));
    expect(title.style?.color, Colors.white);
    final back = tester.widget<Icon>(find.byIcon(Icons.arrow_back));
    expect(back.color, Colors.white);
    expect(find.byKey(const ValueKey('video-function-row')), findsOneWidget);
    await _shot(tester, 'shot74', 'batch74-video-black-white-landscape.png');
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
