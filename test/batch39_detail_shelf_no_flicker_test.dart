// Batch39: 详情页点加入书架时底栏目录/继续阅读不闪动——
// busy 只拦点击不改配色，入架守卫不触发整页重建，
// 底栏位置/尺寸/颜色原位不变，只有书架键变已加入。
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
import 'package:moli_reader/features/library/book_detail_screen.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/import/import_service.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';
const _script = '''
var config = { name: "演示书城", version: "1.0.0", type: "book",
  categories: [{ id: "hot", title: "热门榜" }] };
async function search(key, page) { return explore("", {}, page); }
async function explore(c, f, page) { return []; }
async function getDetail(item) {
  return { ...item, kind: "都市", intro: "一本慢慢读的书。" };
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

/// 底栏快照：目录/阅读键矩形 + 两胶囊 Material 底色。
({Rect toc, Rect read, Color? tocColor, Color? readColor}) _bottomBar(
  WidgetTester tester,
  String tocKey,
  String readKey,
) {
  Color? colorOf(String key) {
    final material = tester.widget<Material>(
      find
          .ancestor(
            of: find.byKey(ValueKey(key)),
            matching: find.byType(Material),
          )
          .first,
    );
    return material.color;
  }

  return (
    toc: tester.getRect(find.byKey(ValueKey(tocKey))),
    read: tester.getRect(find.byKey(ValueKey(readKey))),
    tocColor: colorOf(tocKey),
    readColor: colorOf(readKey),
  );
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

  testWidgets('batch39 骨架 busy 切换底栏配色/尺寸不变', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    Widget page(bool busy) => MaterialApp(
      theme: MoliTheme.light(),
      home: MoliBookDetailScaffold(
        cover: const ColoredBox(color: Colors.blueGrey),
        title: '小镇书店',
        metaItems: const ['共 2 章'],
        busy: busy,
        onShelf: busy,
        shelfKey: const ValueKey('shelf'),
        onShelfTap: () {},
        tocKey: const ValueKey('toc'),
        onToc: () {},
        readKey: const ValueKey('read'),
        readLabel: '继续阅读',
        onRead: () {},
        moreKey: const ValueKey('more'),
        onMore: () {},
        children: const [],
      ),
    );

    await tester.pumpWidget(page(false));
    final before = _bottomBar(tester, 'toc', 'read');
    await tester.pumpWidget(page(true));
    await tester.pump();
    final during = _bottomBar(tester, 'toc', 'read');
    expect(during.toc, before.toc);
    expect(during.read, before.read);
    expect(during.tocColor, before.tocColor);
    expect(during.readColor, before.readColor);
  });

  testWidgets('batch39 点加入书架底栏不闪动', (tester) async {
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
    expect(
      find.byKey(const ValueKey('detail-shelf-badge-add')),
      findsOneWidget,
    );
    final before = _bottomBar(
      tester,
      'extension-detail-toc',
      'extension-detail-read',
    );

    // 点加入书架后立即一帧：底栏不得变灰/移位。
    await tester.tap(find.byKey(const ValueKey('extension-detail-add-shelf')));
    await tester.pump();
    final during = _bottomBar(
      tester,
      'extension-detail-toc',
      'extension-detail-read',
    );
    expect(during.toc, before.toc);
    expect(during.read, before.read);
    expect(during.tocColor, before.tocColor);
    expect(during.readColor, before.readColor);

    // 入架完成后：只有书架键变对勾，底栏仍原样。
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
    expect(
      find.byKey(const ValueKey('detail-shelf-badge-check')),
      findsOneWidget,
    );
    final after = _bottomBar(
      tester,
      'extension-detail-toc',
      'extension-detail-read',
    );
    expect(after.toc, before.toc);
    expect(after.read, before.read);
    expect(after.tocColor, before.tocColor);
    expect(after.readColor, before.readColor);

    await _shoot(tester, 'batch39-detail-shelf-added-no-flicker.png');
  });
}
