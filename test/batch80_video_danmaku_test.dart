// Batch80: 视频弹幕契约/解析/滚动层/开关透明度字号。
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

Future<void> _shot(WidgetTester tester, String name) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(const ValueKey('shot80')),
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
  test('弹幕解析：数组/JSON/B站XML/颜色模式/缓存往返', () {
    final items = parseDanmaku([
      {'time': 3, 'text': '第三条'},
      {'timeMs': 1000, 'content': '第一条', 'color': '#FF0000'},
      {'time': 2, 'text': '顶部', 'mode': 'top', 'color': 16776960},
      {'time': 4, 'text': '底部', 'mode': '4'},
      {'time': 5, 'text': ''},
    ]);
    expect(items.length, 4);
    expect(items.first.text, '第一条');
    expect(items.first.color, 0xFFFF0000);
    expect(items[1].mode, 'top');
    expect(items[1].color, 0xFFFFFF00);
    expect(items.last.mode, 'bottom');

    final fromJson = parseDanmaku('{"danmaku":[{"time":1,"text":"甲"}]}');
    expect(fromJson.single.text, '甲');

    final fromXml = parseDanmaku(
      '<i><d p="1.5,1,25,16777215,0,0,0,0">滚动弹幕</d>'
      '<d p="2,5,25,255,0,0,0,0">顶部&amp;蓝</d></i>',
    );
    expect(fromXml.length, 2);
    expect(fromXml.first.time.inMilliseconds, 1500);
    expect(fromXml.last.mode, 'top');
    expect(fromXml.last.text, '顶部&蓝');
    expect(fromXml.last.color, 0xFF0000FF);

    final content = parseVideoContent({
      'url': 'https://example.com/v.mp4',
      'danmaku': [
        {'time': 1, 'text': '契约弹幕'},
      ],
      'danmakuUrl': 'https://example.com/danmaku.xml',
    })!;
    expect(content.danmaku.single.text, '契约弹幕');
    expect(content.danmakuUrl, contains('danmaku.xml'));
    final restored = VideoContent.fromCacheJson(content.toCacheJson())!;
    expect(restored.danmaku.single.text, '契约弹幕');
    expect(restored.danmakuUrl, content.danmakuUrl);
  });

  testWidgets('弹幕层滚动显示 + 设置抽屉开关透明度字号截图', (tester) async {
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
    tester.view.physicalSize = const Size(915 * 2, 412 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    addTearDown(db.close);
    const book = Book(
      id: 'video80',
      title: '弹幕测试视频',
      author: '导演甲',
      format: 'extension',
      fileName: 'video80',
      totalWords: 0,
      addedAt: 0,
      sourcePath: '',
      sourceBytes: 0,
    );
    await tester.pumpWidget(
      RepaintBoundary(
        key: const ValueKey('shot80'),
        child: MaterialApp(
          theme: MoliTheme.light(),
          home: VideoPlayerScreen(
            book: book,
            repository: repo,
            initialChapter: 0,
            initialOffsetMs: 3000,
            debugMetas: const [
              ChapterMeta(index: 0, title: '第1集', wordCount: 0, locator: 'ep1'),
            ],
            debugContent: const VideoContent(
              url: 'https://example.com/v.mp4',
              width: 1280,
              height: 720,
              duration: Duration(minutes: 20),
              danmaku: [
                DanmakuItem(time: Duration(milliseconds: 500), text: '前方高能'),
                DanmakuItem(time: Duration(seconds: 1), text: '这集封神了'),
                DanmakuItem(
                  time: Duration(milliseconds: 1500),
                  text: '哈哈哈哈哈',
                  color: 0xFFFFD700,
                ),
                DanmakuItem(
                  time: Duration(seconds: 2),
                  text: '顶部弹幕',
                  mode: 'top',
                ),
                DanmakuItem(
                  time: Duration(seconds: 2),
                  text: '底部弹幕',
                  mode: 'bottom',
                ),
                DanmakuItem(time: Duration(milliseconds: 2500), text: '名场面来了'),
              ],
            ),
          ),
        ),
      ),
    );
    await _settle(tester);
    // 底部无弹幕键，弹幕设置在右上角更多功能里。
    expect(find.text('弹幕'), findsNothing);
    await _shot(tester, 'batch80-video-danmaku.png');

    await tester.tap(find.byTooltip('更多功能'));
    await _settle(tester);
    // 更多里无选集，只剩底部一个。
    expect(find.text('选集'), findsOneWidget);
    await tester.tap(find.text('弹幕设置'));
    await _settle(tester);
    expect(find.text('弹幕设置'), findsOneWidget);
    expect(find.text('透明度'), findsOneWidget);
    expect(find.text('字号'), findsOneWidget);
    expect(find.text('6 条'), findsOneWidget);
    await _shot(tester, 'batch80-danmaku-settings.png');

    // 关弹幕后设置持久化。
    await tester.tap(find.byKey(const ValueKey('danmaku-switch')));
    await _settle(tester);
    expect(await repo.getSetting('video_danmaku_on'), '0');
  });
}
