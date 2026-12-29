// Batch24: 详情页圆形书架键新图标——展开书本+小徽标，
// 未加入蓝色加号 / 已加入白色对勾；移除仍二次确认。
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
  return { ...item, kind: "都市", tags: ["重生", "慢热"],
    intro: "一本慢慢读的书，不赶进度，只赶在冬天之前把故事讲完。" };
}
async function getChapters(item) {
  return [{ id: "c1", title: "第一章" }, { id: "c2", title: "第二章" }];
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

  testWidgets('batch24 书架键两状态图标 + 移除二次确认', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    late InstalledExtension ext;
    await tester.runAsync(() async {
      ext = await store.importScript(_script);
    });
    const item = ExtensionItem(id: 'b1', title: '小镇书店', author: '佚名');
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
          home: ExtensionDetailPage(extension: ext, item: item),
        ),
      ),
    );
    for (var i = 0; i < 40; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 200)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      if (find.byKey(const ValueKey('detail-intro')).evaluate().isNotEmpty) {
        break;
      }
    }

    // 未加入：描边书本 + 蓝色加号徽标。
    expect(find.byIcon(Icons.auto_stories_outlined), findsOneWidget);
    expect(
      find.byKey(const ValueKey('detail-shelf-badge-add')),
      findsOneWidget,
    );
    await _shoot(tester, 'batch24-detail-shelf-not-on.png');

    // 点按加入书架。
    await tester.tap(find.byKey(const ValueKey('extension-detail-add-shelf')));
    for (var i = 0; i < 40; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 200)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      if (find
          .byKey(const ValueKey('detail-shelf-badge-check'))
          .evaluate()
          .isNotEmpty) {
        break;
      }
    }
    // 已加入：实心书本 + 白色对勾徽标。
    expect(find.byIcon(Icons.auto_stories_rounded), findsOneWidget);
    expect(
      find.byKey(const ValueKey('detail-shelf-badge-check')),
      findsOneWidget,
    );
    // 等「已加入书架」提示条消失，避免挡住书架键再截图。
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();
    await _shoot(tester, 'batch24-detail-shelf-on.png');

    // 再点移除：二次确认保留，取消后仍在书架。
    await tester.tap(find.byKey(const ValueKey('extension-detail-add-shelf')));
    await tester.pumpAndSettle();
    expect(find.text('移除书架？'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('detail-shelf-badge-check')),
      findsOneWidget,
    );
  });
}
