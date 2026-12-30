// Batch90: 视频更多功能「切换来源」+ 换源列表三行设计
// （名字 / 作者·扩展名 / 最新一章，长名左右滑无省略号）。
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
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/features/reader/video_player_screen.dart';
import 'package:provider/provider.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

String _videoScript(String id, String name) =>
    '''
var config = { id: "$id", name: "$name", version: "1.0.0", type: "video",
  categories: [{ id: "hot", title: "热门" }] };
async function search(key, page) {
  return [{ id: "v1",
    title: "斗破苍穹之无上之境特别篇完整版高清修复重制版",
    author: "天蚕土豆与土豆工作室联合出品团队",
    latest: "第145集 决战云岚宗之巅萧炎大战纳兰嫣然完整版" }];
}
async function explore(categoryId, filters, page) { return search("", page); }
async function getDetail(item) { return item; }
async function getChapters(item) {
  return [1, 2].map(i => ({ id: "e" + i, title: "第" + i + "集" }));
}
async function getContent(chapter, item) {
  return { url: "https://cdn.example.com/ep.mp4" };
}
''';

void main() {
  testWidgets('视频更多功能有切换来源；换源列表三行长名横滑无省略号', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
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
    final store = ExtensionStore(repo);
    addTearDown(db.close);

    late Book book;
    await tester.runAsync(() async {
      final extA = await store.importScript(
        _videoScript('com.v90.a', '红果短剧漫剧高清视频扩展'),
      );
      await store.importScript(_videoScript('com.v90.b', '番茄短剧视频扩展'));
      final item = (await store.search(extA, '斗破', 1)).single;
      final chapters = await store.getChapters(extA, item);
      final id = await store.addToShelf(extA, item, chapters);
      book = (await repo.getBook(id))!;
    });

    await tester.pumpWidget(
      Provider<ExtensionStore>.value(
        value: store,
        child: RepaintBoundary(
          key: const ValueKey('shot90'),
          child: MaterialApp(
            theme: MoliTheme.light(),
            home: VideoPlayerScreen(
              book: book,
              repository: repo,
              debugContent: parseVideoContent({
                'url': 'https://cdn.example.com/ep1.mp4',
                'width': 720,
                'height': 1280,
                'duration': 120,
              }),
              debugMetas: const [
                ChapterMeta(
                  index: 0,
                  title: '第1集',
                  wordCount: 0,
                  locator: 'e1',
                ),
                ChapterMeta(
                  index: 1,
                  title: '第2集',
                  wordCount: 0,
                  locator: 'e2',
                ),
              ],
            ),
          ),
        ),
      ),
    );
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 60)),
      );
      await tester.pump(const Duration(milliseconds: 60));
    }

    // 右上角更多功能 → 切换来源（先点播放呼出控件，同 batch82）。
    await tester.tap(find.byIcon(Icons.play_arrow));
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 60)),
      );
      await tester.pump(const Duration(milliseconds: 60));
    }
    await tester.tap(find.byIcon(Icons.more_vert));
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 60)),
      );
      await tester.pump(const Duration(milliseconds: 60));
    }
    expect(
      find.byKey(const ValueKey('video-more-change-source')),
      findsOneWidget,
    );
    expect(find.text('切换来源'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('video-more-change-source')));
    // 抽屉搜索走 QuickJS 真跑，runAsync 等结果流式回来。
    for (var i = 0; i < 30; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      if (find.text('番茄短剧视频扩展').evaluate().isNotEmpty) break;
    }
    await tester.pump(const Duration(milliseconds: 400));

    // 列表行：名字 / 作者·扩展名 / 最新一章，当前来源标记。
    expect(find.text('斗破苍穹之无上之境特别篇完整版高清修复重制版'), findsWidgets);
    expect(find.text('天蚕土豆与土豆工作室联合出品团队 · 番茄短剧视频扩展'), findsOneWidget);
    expect(find.text('最新 第145集 决战云岚宗之巅萧炎大战纳兰嫣然完整版'), findsWidgets);
    expect(find.text('当前来源'), findsOneWidget);
    // 长名横滑：单行不软换行、无省略号截断。
    final titleText = tester.widget<Text>(
      find.descendant(
        of: find.byKey(const ValueKey('change-source-ext:com.v90.b:v1')),
        matching: find.text('斗破苍穹之无上之境特别篇完整版高清修复重制版'),
      ),
    );
    expect(titleText.softWrap, isFalse);
    expect(titleText.overflow, isNot(TextOverflow.ellipsis));
    expect(
      find.descendant(
        of: find.byType(SingleChildScrollView),
        matching: find.text('斗破苍穹之无上之境特别篇完整版高清修复重制版'),
      ),
      findsWidgets,
    );
    expect(tester.takeException(), isNull);

    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot90')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      final png = data!.buffer.asUint8List();
      await Directory(_outDir).create(recursive: true);
      await File('$_outDir/batch90-video-change-source.png').writeAsBytes(png);
      expect(png.length, greaterThan(1000));
    });
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test('换源抽屉源码：三行字段 + 横滑无省略号', () {
    final src = File('lib/features/reader/change_source.dart')
        .readAsStringSync();
    expect(src, contains('candidate.item.title'));
    expect(src, contains('candidate.extension.config.name'));
    expect(src, contains("'最新 \$latest'"));
    expect(src, contains('scrollDirection: Axis.horizontal'));
    expect(src, isNot(contains('TextOverflow.ellipsis')));
    final video = File('lib/features/reader/video_player_screen.dart')
        .readAsStringSync();
    expect(video, contains("type: 'video'"));
    expect(video, contains('video-more-change-source'));
  });
}
