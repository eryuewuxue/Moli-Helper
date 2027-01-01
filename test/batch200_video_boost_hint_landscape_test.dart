// batch200：视频横屏长按倍速标识往上移（距顶 120 -> 56，
// 顶栏正下方）；竖屏长按与横屏快进提示位置不变。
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

Future<void> _shot(WidgetTester tester, String name) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(const ValueKey('shot200')),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    await Directory(_outDir).create(recursive: true);
    await File('$_outDir/$name').writeAsBytes(data!.buffer.asUint8List());
  });
}

void main() {
  late AppDatabase db;
  late LibraryRepository repo;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db);
    // 原生视频通道 mock：seek/snapshot 立即回包，
    // 快进提示（await seek 后才 setState）才能出现。
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('com.moli.reader/video'),
          (call) async => null,
        );
  });
  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('com.moli.reader/video'),
          null,
        );
    await db.close();
  });

  Future<void> pumpVideo(WidgetTester tester, {required bool landscape}) async {
    tester.view.physicalSize = landscape
        ? const Size(915 * 2, 412 * 2)
        : const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    const book = Book(
      id: 'video200',
      title: '根本没有这种副本',
      author: '导演甲',
      format: 'extension',
      fileName: 'video200',
      totalWords: 0,
      addedAt: 0,
      sourcePath: '',
      sourceBytes: 0,
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: RepaintBoundary(
          key: const ValueKey('shot200'),
          child: VideoPlayerScreen(
            book: book,
            repository: repo,
            initialLandscape: landscape,
            debugContent: parseVideoContent({
              'url': 'https://cdn.x.com/ep75.mp4',
              'width': 1920,
              'height': 1080,
              'duration': 98,
            }),
            debugMetas: const [
              ChapterMeta(
                index: 0,
                title: '第75集',
                wordCount: 0,
                locator: 'e75',
              ),
              ChapterMeta(
                index: 1,
                title: '第76集',
                wordCount: 0,
                locator: 'e76',
              ),
            ],
          ),
        ),
      ),
    );
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  testWidgets('横屏长按倍速标识上移到顶栏下方，快进提示不变', (tester) async {
    await pumpVideo(tester, landscape: true);
    final gesture = await tester.startGesture(const Offset(200, 100));
    await tester.pump(const Duration(milliseconds: 600));
    final hint = find.text('2.0× 快进中');
    expect(hint, findsOneWidget);
    final rect = tester.getRect(hint);
    // 旧位置距顶 120；新位置距顶 56（测试无系统栏 insets）。
    expect(rect.top, closeTo(56, 1));
    expect(rect.center.dx, closeTo(915 / 2, 1));
    await _shot(tester, 'batch200-video-boost-landscape.png');
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 600));
    expect(hint, findsNothing);

    // 横屏快进提示仍在旧位置，不跟着上移（横滑快进 15 秒）。
    await tester.flingFrom(const Offset(150, 200), const Offset(300, 0), 1000);
    await tester.pump(const Duration(milliseconds: 100));
    final seek = find.text('+15秒');
    expect(seek, findsOneWidget);
    expect(tester.getRect(seek).top, closeTo(120, 1));
    await tester.pumpWidget(const SizedBox.shrink());
    // snapshot 通道超时定时器（3 秒）在 dispose 后到期清理。
    await tester.pump(const Duration(seconds: 4));
  });

  testWidgets('竖屏长按倍速标识位置不变', (tester) async {
    await pumpVideo(tester, landscape: false);
    final gesture = await tester.startGesture(const Offset(100, 300));
    await tester.pump(const Duration(milliseconds: 600));
    final hint = find.text('2.0× 快进中');
    expect(hint, findsOneWidget);
    expect(tester.getRect(hint).top, closeTo(120, 1));
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 600));
    expect(hint, findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    // snapshot 通道超时定时器（3 秒）在 dispose 后到期清理。
    await tester.pump(const Duration(seconds: 4));
  });
}
