// Batch97: 聚合扩展不拆导入——多子源切换/全部聚合扇出合并、
// 混合四类自控搜索、条目 type 与正文内容自动识别容器。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/extensions/extension_screens.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:provider/provider.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

const _script = '''
var config = {
  id: "com.test.aggregate", name: "聚合测试源", version: "1.0.0",
  type: "aggregate",
  sources: [
    { id: "novel", name: "小说站", type: "book" },
    { id: "comic", name: "漫画站", type: "comic" },
    { id: "media", name: "音视频站" }
  ],
  categories: [{ id: "hot", title: "热门" }]
};
async function search(key, page, ctx) {
  if (ctx.sourceId === "novel") {
    return [{ id: "n1", title: "同名作品", author: "甲" }];
  }
  if (ctx.sourceId === "comic") {
    return [{ id: "c1", title: "同名作品", author: "甲" }];
  }
  if (ctx.sourceId === "media") {
    return [
      { id: "a1", title: "听书版", type: "audio" },
      { id: "v1", title: "影视版", type: "video" },
      { id: "x1", title: "未定型版" }
    ];
  }
  return [];
}
async function explore(categoryId, filters, page, ctx) {
  return search("热门", page, ctx);
}
async function getDetail(item) { return item; }
async function getChapters(item) {
  return [{ id: "1", title: "第1章" }];
}
async function getContent(chapter, item) {
  if (item.id === "x1") return { url: "https://cdn.example.com/movie.mp4" };
  if (item.type === "comic") return { images: ["https://x.example.com/1.jpg"] };
  if (item.type === "audio") return { url: "https://cdn.example.com/a.mp3" };
  if (item.type === "video") return { url: "https://cdn.example.com/v.mp4" };
  return "正文内容";
}
''';

void main() {
  test('config.sources 解析与校验；aggregate 别名归一', () {
    final config = ExtensionConfig.fromJson({
      'name': '聚合',
      'version': '1',
      'type': 'mixed',
      'sources': [
        {'id': 'a', 'name': '甲站', 'type': 'novel'},
        {'id': 'b', 'name': '乙站'},
      ],
    });
    expect(config.type, 'aggregate');
    expect(config.isAggregate, isTrue);
    expect(config.sources.length, 2);
    expect(config.sources.first.type, 'book');
    expect(
      () => ExtensionConfig.fromJson({
        'name': '聚合',
        'version': '1',
        'type': 'aggregate',
        'sources': [
          {'id': 'a', 'name': '甲'},
          {'id': 'a', 'name': '乙'},
        ],
      }),
      throwsFormatException,
    );
  });

  test('正文内容自动识别容器', () {
    expect(classifyExtensionContent('一段正文'), 'book');
    expect(classifyExtensionContent({'text': '正文'}), 'book');
    expect(
      classifyExtensionContent({
        'images': ['https://x/1.jpg'],
      }),
      'comic',
    );
    expect(classifyExtensionContent({'url': 'https://x/a.mp3'}), 'audio');
    expect(classifyExtensionContent({'url': 'https://x/v.mp4'}), 'video');
    expect(
      classifyExtensionContent({
        'url': 'https://x/live.m3u8',
        'lyric': '[00:01]词',
      }),
      'audio',
    );
    expect(classifyExtensionContent({'webview': '<html>播放页</html>'}), 'video');
    expect(classifyExtensionContent({'url': 'https://x/noext'}), isNull);
  });

  test('导入聚合扩展：全部聚合扇出合并打标，单子源切换持久化', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = LibraryRepository(db);
    final store = ExtensionStore(repo);
    final ext = await store.importScript(_script);
    expect(ext.config.isAggregate, isTrue);
    expect(ext.config.sources.length, 3);

    // 全部聚合：三子源并发，同名小说/漫画类型不同不去重，
    // 音视频/未定型条目都在，条目带子源标记与前缀 id。
    final all = await store.search(ext, '同名', 1, sourceId: '');
    expect(all.length, 5);
    final novel = all.firstWhere((i) => i.sourceId == 'novel');
    expect(novel.id, 'novel::n1');
    expect(novel.type, 'book');
    expect(novel.sourceName, '小说站');
    expect(all.firstWhere((i) => i.sourceId == 'comic').type, 'comic');
    expect(all.firstWhere((i) => i.title == '听书版').type, 'audio');
    expect(all.firstWhere((i) => i.title == '影视版').type, 'video');
    expect(all.firstWhere((i) => i.title == '未定型版').type, isNull);

    // 选中单子源后默认搜索只走该子源，且持久化。
    await store.setSelectedSource(ext, 'media');
    expect(await store.selectedSource(ext), 'media');
    final only = await store.search(ext, 'x', 1);
    expect(only.length, 3);
    expect(only.every((i) => i.sourceId == 'media'), isTrue);

    // 传回 JS 的 id 还原原始 id，sourceId 保留。
    final chapters = await store.getChapters(ext, only.first);
    expect(chapters.single.title, '第1章');

    // 条目 type 落库定型；未定型条目打开时按正文探测为 video。
    final audioItem = only.firstWhere((i) => i.type == 'audio');
    final audioBookId = await store.addToShelf(ext, audioItem, chapters);
    expect(await store.bookType(audioBookId), 'audio');
    final unknown = only.firstWhere((i) => i.title == '未定型版');
    final unknownBookId = await store.addToShelf(ext, unknown, chapters);
    expect(await store.bookType(unknownBookId), 'aggregate');
    expect(await store.resolveBookType(unknownBookId), 'video');
    // 探测后定型缓存，二次解析不再探测。
    expect(await store.bookType(unknownBookId), 'video');
  });

  test('Legado 聚合 JSON 导入明确报错指引聚合 JS', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final store = ExtensionStore(LibraryRepository(db));
    await expectLater(
      store.importScript(
        '[{"bookSourceName":"甲","bookSourceUrl":"https://a.example.com"},'
        '{"bookSourceName":"乙","bookSourceUrl":"https://b.example.com"}]',
      ),
      throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'message',
          contains('config.sources'),
        ),
      ),
    );
  });

  testWidgets('扩展首页子源切换行截图', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = LibraryRepository(db);
    final store = ExtensionStore(repo);
    late InstalledExtension ext;
    await tester.runAsync(() async {
      ext = await store.importScript(_script);
    });
    await tester.pumpWidget(
      Provider<ExtensionStore>.value(
        value: store,
        child: RepaintBoundary(
          key: const ValueKey('shot97'),
          child: MaterialApp(
            theme: MoliTheme.light(),
            home: ExtensionHomePage(extension: ext),
          ),
        ),
      ),
    );
    for (var i = 0; i < 12; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 80)),
      );
      await tester.pump(const Duration(milliseconds: 80));
    }
    expect(find.byKey(const ValueKey('extension-source-all')), findsOneWidget);
    expect(find.text('全部聚合'), findsOneWidget);
    expect(find.text('小说站'), findsOneWidget);
    expect(find.text('音视频站'), findsOneWidget);

    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot97')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      Directory(_outDir).createSync(recursive: true);
      File('$_outDir/batch97-aggregate-source-switch.png')
          .writeAsBytesSync(bytes!.buffer.asUint8List());
    });
  });
}
