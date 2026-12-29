// Batch22: 详情页居中排版——长书名/长简介居中换行、分类标签
// 居中胶囊；无分类/标签时不显示不占位（与有标签对比截图）。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/extensions/extension_screens.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/import/import_service.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';
const _script = '''
var config = { name: "演示书城", version: "1.0.0", type: "book",
  categories: [{ id: "hot", title: "热门榜" }] };
async function search(key, page) { return explore("", {}, page); }
async function explore(c, f, page) { return []; }
async function getDetail(item) {
  if (item.id === "long") {
    return { ...item, kind: "都市", tags: ["重生", "年代文", "家长里短", "慢热"],
      wordCount: 2345678, score: 8.7, latest: "第1106章 归乡",
      intro: "一九八三年，少年在旧书页里醒来，口袋里只有三毛钱和一张写满字的纸。" +
        "他决定先把日子过好，再把错过的人一个个找回来。故事从一间漏雨的土屋讲起，" +
        "讲到镇上的第一家书店，讲到那些年没说出口的话。这是一本慢慢读的书，" +
        "不赶进度，只赶在冬天之前，把炉子生起来，把故事讲完。" };
  }
  return { ...item, intro: "没有分类和标签的一本书，简介照常居中显示。" };
}
async function getChapters(item) {
  var out = [];
  for (var i = 1; i <= 12; i++) out.push({ id: "c" + i, title: "第" + i + "章" });
  return out;
}
async function getContent(chapter, item) { return "正文。"; }
''';

Future<void> _shoot(WidgetTester tester, String name) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(const ValueKey('shot')),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    await Directory(_outDir).create(recursive: true);
    await File('$_outDir/$name').writeAsBytes(bytes!.buffer.asUint8List());
  });
}

void main() {
  late AppDatabase db;
  late LibraryRepository repo;
  late ExtensionStore store;
  late LibraryController controller;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db);
    store = ExtensionStore(repo);
    controller = LibraryController(
      repository: repo,
      importService: ImportService(repo),
    );
  });
  tearDown(() async {
    controller.dispose();
    await db.close();
  });

  Widget wrap(Widget child) => MultiProvider(
    providers: [
      Provider<ExtensionStore>.value(value: store),
      ChangeNotifierProvider<LibraryController>.value(value: controller),
    ],
    child: MaterialApp(
      theme: MoliTheme.light(),
      builder: (context, navigator) =>
          RepaintBoundary(key: const ValueKey('shot'), child: navigator),
      home: child,
    ),
  );

  Future<void> settleDetail(WidgetTester tester) async {
    for (var i = 0; i < 40; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 200)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      if (find.byKey(const ValueKey('detail-intro')).evaluate().isNotEmpty) {
        break;
      }
    }
  }

  testWidgets('batch22 长书名长简介居中 + 有/无标签对比', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    late InstalledExtension ext;
    await tester.runAsync(() async {
      ext = await store.importScript(_script);
    });

    // 长书名 + 长简介 + 分类标签。
    const longItem = ExtensionItem(
      id: 'long',
      title: '和珅穿越一九八三之我在小镇开书店的那些年',
      author: '一个名字也比较长的作者',
    );
    await tester.pumpWidget(
      wrap(ExtensionDetailPage(extension: ext, item: longItem)),
    );
    await settleDetail(tester);
    expect(
      tester.getSize(find.byKey(const ValueKey('detail-cover'))),
      const Size(124, 170),
    );
    for (final k in [
      'detail-cover',
      'detail-title',
      'detail-author',
      'detail-tags',
      'detail-source',
      'detail-intro',
    ]) {
      expect(
        tester.getCenter(find.byKey(ValueKey(k))).dx,
        closeTo(206, 1),
        reason: k,
      );
    }
    expect(find.text('年代文'), findsOneWidget);
    expect(find.text('来源：演示书城'), findsOneWidget);
    await _shoot(tester, 'batch22-detail-long-tags.png');

    // 无分类/标签：不显示不占位，简介紧随来源。
    const plainItem = ExtensionItem(id: 'plain', title: '无标签的书', author: '佚名');
    await tester.pumpWidget(
      wrap(
        ExtensionDetailPage(
          key: const ValueKey('plain'),
          extension: ext,
          item: plainItem,
        ),
      ),
    );
    await settleDetail(tester);
    expect(find.byKey(const ValueKey('detail-tags')), findsNothing);
    expect(find.byKey(const ValueKey('detail-intro')), findsOneWidget);
    await _shoot(tester, 'batch22-detail-no-tags.png');
  });
}
