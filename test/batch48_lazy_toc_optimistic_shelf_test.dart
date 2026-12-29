// Batch48: 目录懒加载（分批首批即可读/入架，后台补齐）、
// 详情与目录独立加载（一方失败不挡另一方）、加入书架
// 乐观更新（点击立即对勾，落库失败回滚）。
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

String _script({required String detail, required String chapters}) =>
    '''
var config = { name: "懒加载书城", version: "1.0.0", type: "book",
  categories: [{ id: "hot", title: "热门榜" }] };
async function search(key, page) { return explore("", {}, page); }
async function explore(c, f, page) { return []; }
async function getDetail(item) { $detail }
async function getChapters(item, opts) { $chapters }
async function getContent(chapter, item) { return "正文内容。"; }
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

  Future<void> pumpDetail(WidgetTester tester, String script) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    late InstalledExtension ext;
    await tester.runAsync(() async {
      ext = await store.importScript(script);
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
  }

  Future<bool> waitFor(
    WidgetTester tester,
    bool Function() done, {
    int rounds = 40,
  }) async {
    for (var i = 0; i < rounds; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 150)),
      );
      await tester.pump(const Duration(milliseconds: 80));
      if (done()) return true;
    }
    return done();
  }

  testWidgets('目录分批首批即可见可入架，乐观对勾后台补齐', (tester) async {
    await pumpDetail(
      tester,
      _script(
        detail: 'return { ...item, intro: "一本慢慢读的书。" };',
        chapters: '''
          if (!opts || !opts.cursor) {
            return { chapters: [
              { id: "c1", title: "第一章" }, { id: "c2", title: "第二章" }
            ], complete: false, cursor: 1 };
          }
          await new Promise(r => setTimeout(r, 1200));
          return { chapters: [
            { id: "c3", title: "第三章" }, { id: "c4", title: "第四章" }
          ], complete: true };
        ''',
      ),
    );
    // 首批到手、续拉未完：已加载 2 章 + 目录加载中光圈。
    expect(
      await waitFor(tester, () => find.text('已加载 2 章').evaluate().isNotEmpty),
      isTrue,
    );
    expect(find.text('目录加载中…'), findsOneWidget);
    await _shoot(tester, 'batch48-detail-lazy-toc.png');

    // 不等全部章节：点加入书架立即对勾（乐观更新）。
    expect(
      find.byKey(const ValueKey('detail-shelf-badge-add')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('extension-detail-add-shelf')));
    await tester.pump();
    expect(
      find.byKey(const ValueKey('detail-shelf-badge-check')),
      findsOneWidget,
    );
    // 后台补齐到共 4 章。
    expect(
      await waitFor(tester, () => find.text('共 4 章').evaluate().isNotEmpty),
      isTrue,
    );
    expect(
      find.byKey(const ValueKey('detail-shelf-badge-check')),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
  });

  testWidgets('详情失败不挡目录，目录失败不挡详情且入架回滚', (tester) async {
    // 详情抛错、目录正常：目录照常加载。
    await pumpDetail(
      tester,
      _script(
        detail: 'throw new Error("详情接口挂了");',
        chapters:
            'return [{ id: "c1", title: "第一章" }, { id: "c2", title: "第二章" }];',
      ),
    );
    expect(
      await waitFor(tester, () => find.text('共 2 章').evaluate().isNotEmpty),
      isTrue,
    );
    expect(find.textContaining('详情补全失败'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );

    // 目录抛错、详情正常：简介照常显示；点入架先对勾后回滚。
    await pumpDetail(
      tester,
      _script(
        detail: 'return { ...item, intro: "一本慢慢读的书。" };',
        chapters: 'throw new Error("目录接口挂了");',
      ),
    );
    expect(
      await waitFor(
        tester,
        () => find.textContaining('目录接口挂了').evaluate().isNotEmpty,
      ),
      isTrue,
    );
    expect(find.byKey(const ValueKey('detail-intro')), findsOneWidget);
    await _shoot(tester, 'batch48-detail-toc-failed.png');
    await tester.tap(find.byKey(const ValueKey('extension-detail-add-shelf')));
    await tester.pump();
    expect(
      find.byKey(const ValueKey('detail-shelf-badge-check')),
      findsOneWidget,
      reason: '乐观更新点击立即对勾',
    );
    // 落库失败（目录拉不到）回滚为加号。
    expect(
      await waitFor(
        tester,
        () => find
            .byKey(const ValueKey('detail-shelf-badge-add'))
            .evaluate()
            .isNotEmpty,
      ),
      isTrue,
    );
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
  });
}
