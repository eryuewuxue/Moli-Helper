// Batch71: 视频横竖屏两档（默认竖屏）、avi/flv/rmvb/wmv 等不支持格式明确识别、
// 自定义解密契约（同音频 dataBase64）。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/drift.dart' show Value;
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
  test('画面 contain 铺满保持比例', () {
    // 915x412 横屏放 16:9：高铺满、宽居中留对称黑边。
    final size = videoContainSize(const Size(915, 412), 1920, 1080);
    expect(size.height, 412);
    expect(size.width, closeTo(732.4, 0.1));
    // 未知尺寸先锁 16:9（batch122），不再占满区域随
    // 横竖屏翻转比例拉伸 Surface。
    final unknown = videoContainSize(const Size(412, 915), null, null);
    expect(unknown.width, 412);
    expect(unknown.height, closeTo(231.75, 0.1));
  });

  test('avi/flv/rmvb/wmv 等格式识别为不支持', () {
    for (final f in [
      'avi',
      'flv',
      'rmvb',
      'rm',
      'wmv',
      'asf',
      'mpeg',
      'mpg',
      'vob',
      'f4v',
      'divx',
      'ogv',
    ]) {
      final v = parseVideoContent('https://x.com/ep1.$f');
      expect(v?.format, f, reason: f);
      expect(videoIsUnsupported(v?.format), isTrue, reason: f);
    }
    for (final f in ['mp4', 'm4v', 'webm', 'mkv', 'mov', 'm3u8', 'ts', '3gp']) {
      expect(
        videoIsUnsupported(parseVideoContent('https://x.com/a.$f')?.format),
        isFalse,
        reason: f,
      );
    }
    // 嗅探只取原生格式，不取不支持格式。
    expect(
      pickSniffedVideoUrl(['https://x.com/a.avi', 'https://x.com/a.mp4']),
      'https://x.com/a.mp4',
    );
    expect(
      pickSniffedVideoUrl(['https://x.com/a.m3u8', 'https://x.com/a.rmvb']),
      'https://x.com/a.m3u8',
    );
    expect(pickSniffedVideoUrl(['https://x.com/a.avi']), isNull);
  });

  test('自定义解密契约同音频', () {
    final signed = parseVideoContent({
      'url': 'https://x.com/ep1.mp4?sign=abc',
      'headers': {'Referer': 'https://x.com/'},
      'width': 1280,
      'height': 720,
    });
    expect(signed?.format, 'mp4');
    expect(signed?.headers['Referer'], 'https://x.com/');
    expect(signed?.width, 1280);

    final bytes = parseVideoContent({'dataBase64': 'AAAA', 'format': 'mp4'});
    expect(bytes?.dataBase64, 'AAAA');
    expect(bytes?.format, 'mp4');
    expect(bytes?.needsWebViewSniff, isFalse);
    expect(videoIsUnsupported(bytes?.format), isFalse);

    final declared = parseVideoContent({
      'url': 'https://x.com/play?id=1',
      'format': 'mp4',
    });
    expect(declared?.format, 'mp4');
  });

  testWidgets('默认竖屏两档切换截图', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final orientationCalls = <Object?>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'SystemChrome.setPreferredOrientations') {
            orientationCalls.add(call.arguments);
          }
          return null;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null),
    );

    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    addTearDown(db.close);
    late Book book;
    await tester.runAsync(() async {
      await db
          .into(db.books)
          .insert(
            BooksCompanion.insert(
              id: 'video-demo71',
              title: '星尘剧场',
              author: const Value('导演甲'),
              format: 'extension',
              fileName: 'video-demo71',
              addedAt: 1,
            ),
          );
      book = (await repo.getBook('video-demo71'))!;
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: RepaintBoundary(
          key: const ValueKey('shot71'),
          child: VideoPlayerScreen(
            book: book,
            repository: repo,
            debugContent: parseVideoContent({
              'url': 'https://x.com/ep1.mp4',
              'duration': 372,
              'width': 1920,
              'height': 1080,
            }),
            debugMetas: const [
              ChapterMeta(
                index: 0,
                title: '第1集 星尘之旅',
                wordCount: 0,
                locator: 'ep1',
              ),
            ],
          ),
        ),
      ),
    );
    await _settle(tester);
    // 声明 1920x1080 也不自动探测：默认竖屏，按钮显「竖屏」。
    expect(find.text('竖屏'), findsOneWidget);
    expect(find.text('自动'), findsNothing);
    expect(orientationCalls.toString(), contains('portraitUp'));
    expect(orientationCalls.toString(), isNot(contains('landscapeLeft')));

    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot71')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      final png = data!.buffer.asUint8List();
      await Directory(_outDir).create(recursive: true);
      await File('$_outDir/batch71-video-auto-orientation.png')
          .writeAsBytes(png);
      expect(png.length, greaterThan(1000));
    });

    // 两档切换：竖屏 ⇄ 横屏。转屏期间控件淡出不可点，
    // 等淡回（batch122 修点按时机）再点回。
    await tester.tap(find.text('竖屏'));
    await tester.pump();
    expect(find.text('横屏'), findsOneWidget);
    expect(orientationCalls.toString(), contains('landscapeLeft'));
    await tester.pump(const Duration(milliseconds: 1000));
    await tester.tap(find.text('横屏'));
    await tester.pump();
    expect(find.text('竖屏'), findsOneWidget);
  });
}
