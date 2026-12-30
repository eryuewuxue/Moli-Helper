// batch103：光遇聚合切听书/漫画/短剧仍显示小说分类名且无列表。
// 根因：分类是全局声明、没标子源归属，软件切子源只换
// sourceId 不过滤分类也不换默认分类，explore 拿小说分类 id
// 配听书 ctx，扩展按 tab 不符返回空。修复：分类 sourceId/type
// 归属（分组继承）+ 旧扩展从分类 id 分段/路径前缀推断，
// 切子源过滤分类并默认选该子源首个分类。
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

void main() {
  test('分类归属：显式 sourceId/type 分组继承，旧 id 分段推断，共享全显', () {
    final config = ExtensionConfig.fromJson({
      'name': '光遇形状',
      'version': '1',
      'type': 'aggregate',
      'sources': [
        {'id': '小说', 'name': '小说', 'type': 'book'},
        {'id': '听书', 'name': '听书', 'type': 'audio'},
        {'id': '漫画', 'name': '漫画', 'type': 'comic'},
        {'id': '短剧', 'name': '短剧', 'type': 'video'},
      ],
      'categories': [
        {
          'id': 'g0',
          'title': '小说 排行榜',
          'children': [
            {'id': 'd|小说|巅峰榜|x', 'title': '巅峰榜', 'weight': 0.25},
          ],
        },
        {
          'id': 'g1',
          'title': '听书 排行榜',
          'sourceId': '听书',
          'type': 'audio',
          'children': [
            {'id': 'audio-hot', 'title': '热门', 'weight': 0.25},
          ],
        },
        {'id': 'shared', 'title': '共享热门'},
      ],
    });
    final leaves = [for (final g in config.categories) ...g.leaves];
    // 旧光遇分类没写 sourceId，靠 id 分段推断归小说。
    expect(config.categorySourceId(leaves[0].category, leaves[0].path), '小说');
    expect(
      config.categoryVisibleForSource(leaves[0].category, leaves[0].path, '听书'),
      isFalse,
    );
    // 分组显式声明被子分类继承。
    expect(leaves[1].category.sourceId, '听书');
    expect(leaves[1].category.type, 'audio');
    expect(
      config.categoryVisibleForSource(leaves[1].category, leaves[1].path, '听书'),
      isTrue,
    );
    expect(
      config.categoryVisibleForSource(leaves[1].category, leaves[1].path, '漫画'),
      isFalse,
    );
    // 无归属共享分类各子源都显；全部聚合全显。
    expect(
      config.categoryVisibleForSource(leaves[2].category, leaves[2].path, '短剧'),
      isTrue,
    );
    expect(
      config.categoryVisibleForSource(leaves[0].category, leaves[0].path, ''),
      isTrue,
    );
  });

  testWidgets('切听书：分类名换听书、列表出听书内容，不再小说分类空列表', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final store = ExtensionStore(LibraryRepository(db));
    late InstalledExtension ext;
    await tester.runAsync(() async {
      // 光遇旧形状：分类不写 sourceId，id 为 d|<tab>|<标题>|<qs>，
      // explore 发现 tab 与 ctx.sourceId 不符返回空（真机原样）。
      ext = await store.importScript('''
var config = { id: "com.demo.guangyu", name: "光遇聚合", version: "1",
  type: "aggregate",
  sources: [
    { id: "小说", name: "小说", type: "book" },
    { id: "听书", name: "听书", type: "audio" },
    { id: "漫画", name: "漫画", type: "comic" },
    { id: "短剧", name: "短剧", type: "video" }
  ],
  categories: [
    { id: "g0", title: "小说 排行榜", children: [
      { id: "d|小说|巅峰榜|x", title: "巅峰榜", weight: 0.25 } ] },
    { id: "g1", title: "听书 排行榜", children: [
      { id: "d|听书|巅峰榜|x", title: "巅峰榜", weight: 0.25 } ] },
    { id: "g2", title: "漫画 排行榜", children: [
      { id: "d|漫画|巅峰榜|x", title: "巅峰榜", weight: 0.25 } ] },
    { id: "g3", title: "短剧 排行榜", children: [
      { id: "d|短剧|巅峰榜|x", title: "巅峰榜", weight: 0.25 } ] }
  ],
  filters: [{ id: "频道", title: "频道", type: "select", row: "f1",
    weight: 0.4, default: "男频",
    options: [{ id: "男频", title: "男频" }, { id: "女频", title: "女频" }] }] };
async function search(k, p, ctx) { return []; }
async function explore(c, f, p, ctx) {
  var tab = String(c).split("|")[1];
  if (ctx && ctx.sourceId && ctx.sourceId !== tab) return [];
  return [{ id: tab + "1", title: tab + "巅峰榜作品", author: "甲" }];
}
async function getChapters(i) { return [{ id: "1", title: "第1章" }]; }
async function getContent(c, i) { return "正文"; }
''');
    });
    await tester.pumpWidget(
      Provider<ExtensionStore>.value(
        value: store,
        child: RepaintBoundary(
          key: const ValueKey('shot103'),
          child: MaterialApp(
            theme: MoliTheme.light(),
            home: ExtensionHomePage(extension: ext),
          ),
        ),
      ),
    );
    Future<void> settle() async {
      for (var i = 0; i < 14; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 80)),
        );
        await tester.pump(const Duration(milliseconds: 80));
      }
    }

    await settle();
    expect(find.textContaining('小说 排行榜'), findsWidgets);
    await tester.tap(find.byKey(const ValueKey('extension-source-听书')));
    await settle();
    // 分类胶囊换成听书分类，列表出听书内容，不再空列表。
    expect(find.textContaining('听书 排行榜'), findsWidgets);
    expect(find.textContaining('小说 排行榜'), findsNothing);
    expect(find.text('听书巅峰榜作品'), findsOneWidget);
    expect(find.text('该分类暂无内容'), findsNothing);

    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot103')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      const outDir = '/home/hatch/workspace/your_files/screenshots';
      Directory(outDir).createSync(recursive: true);
      File('$outDir/batch103-aggregate-category-source.png')
          .writeAsBytesSync(bytes!.buffer.asUint8List());
    });
  });
}
