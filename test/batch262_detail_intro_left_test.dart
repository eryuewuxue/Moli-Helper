// Batch262: 详情页删最新章节标签只留共 N 章；简介靠左、
// 首段首行缩进两字（不再居中）。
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
  return { ...item, kind: "都市", latest: "第3章 收官",
    intro: "赤色流星划过天际后，人类文明陷入停滞。少年在旧书页里醒来，" +
      "口袋里只有三毛钱和一张写满字的纸，他决定先把日子过好。\\n" +
      "第二段保持原文，不额外缩进，继续讲镇上的第一家书店。" };
}
async function getChapters(item) {
  return [
    { id: "c1", title: "第1章 开端" },
    { id: "c2", title: "第2章 推进" },
    { id: "c3", title: "第3章 收官" },
  ];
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

  testWidgets('batch262 详情只共章数 + 简介靠左首行缩进', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    late InstalledExtension ext;
    await tester.runAsync(() async {
      ext = await store.importScript(_script);
    });
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<ExtensionStore>.value(value: store),
          ChangeNotifierProvider<LibraryController>.value(value: controller),
        ],
        child: MaterialApp(
          theme: MoliTheme.light(),
          builder: (context, navigator) =>
              RepaintBoundary(key: const ValueKey('shot'), child: navigator),
          home: ExtensionDetailPage(
            extension: ext,
            item: const ExtensionItem(id: 'b1', title: '我不是戏神', author: '三九音域'),
          ),
        ),
      ),
    );
    for (var i = 0; i < 40; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 200)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      if (find.text('共 3 章').evaluate().isNotEmpty) break;
    }

    // 最新章节标签已删，只留共 N 章。
    expect(find.textContaining('最新：'), findsNothing);
    expect(find.text('共 3 章'), findsOneWidget);

    // 简介靠左、占满行宽，首段首行两个全角空格缩进。
    final introFinder = find.byKey(const ValueKey('detail-intro'));
    expect(introFinder, findsOneWidget);
    final intro = tester.widget<Text>(introFinder);
    expect(intro.textAlign, TextAlign.left);
    expect(intro.data, startsWith('　　赤色流星'));
    expect(intro.data, contains('\n第二段保持原文'));
    // 行宽占满（页边距 16 + 内边距 8 两侧），短行也靠左不居中。
    expect(tester.getSize(introFinder).width, closeTo(412 - 32 - 16, 1));
    expect(tester.getTopLeft(introFinder).dx, closeTo(24, 1));

    await _shoot(tester, 'batch262-detail-intro-left.png');
  });
}
