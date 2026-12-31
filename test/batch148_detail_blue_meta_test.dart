// Batch148: 详情页蓝色标签只留最新章节（完整章节信息）与
// 共 N 章——扩展给了字数/评分也不进蓝色标签；扩展没给
// 最新章时用已加载目录的最后一章补。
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
  if (item.id === "full") {
    return { ...item, kind: "都市高武", wordCount: 4004000, score: 9.6,
      latest: "完本感言。", intro: "赤色流星划过天际后，人类文明陷入停滞。" };
  }
  return { ...item, wordCount: 1230000, score: 8.8,
    intro: "扩展没给最新章节，靠目录最后一章补。" };
}
async function getChapters(item) {
  return [
    { id: "c1", title: "第1章 开端" },
    { id: "c2", title: "第2章 推进" },
    { id: "c3", title: "第3章 收官 🎉" },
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
      if (find.textContaining('共 3 章').evaluate().isNotEmpty) break;
    }
  }

  testWidgets('batch148 蓝色标签只最新章节与共章数', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    late InstalledExtension ext;
    await tester.runAsync(() async {
      ext = await store.importScript(_script);
    });

    const fullItem = ExtensionItem(id: 'full', title: '我不是戏神', author: '三九音域');
    await tester.pumpWidget(
      wrap(ExtensionDetailPage(extension: ext, item: fullItem)),
    );
    await settleDetail(tester);
    // 蓝色标签只剩最新 + 共章数，字数/评分不出现。
    expect(find.text('最新：完本感言。'), findsOneWidget);
    expect(find.text('共 3 章'), findsOneWidget);
    expect(find.textContaining('万字'), findsNothing);
    expect(find.textContaining('9.6分'), findsNothing);
    // 灰色分类标签不受影响。
    expect(find.text('都市高武'), findsOneWidget);
    await _shoot(tester, 'batch148-detail-blue-meta.png');

    // 扩展没给 latest：用目录最后一章（完整标题含 emoji）补。
    const noLatestItem = ExtensionItem(
      id: 'nolatest',
      title: '没给最新章节的书',
      author: '佚名',
    );
    await tester.pumpWidget(
      wrap(
        ExtensionDetailPage(
          key: const ValueKey('nolatest'),
          extension: ext,
          item: noLatestItem,
        ),
      ),
    );
    await settleDetail(tester);
    expect(find.text('最新：第3章 收官 🎉'), findsOneWidget);
    expect(find.text('共 3 章'), findsOneWidget);
    expect(find.textContaining('万字'), findsNothing);
    expect(find.textContaining('8.8分'), findsNothing);
  });
}
