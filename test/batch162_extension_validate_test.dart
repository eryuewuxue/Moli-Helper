// batch162：扩展管理批量校验——底部工具栏「校验」全链跑
// 搜索→发现→详情→目录→正文，正常绿标、失效红标并写明原因，
// 结果落盘重进仍显示，脚本更新后旧结果作废。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_screens.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:provider/provider.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

String _good(String marker) =>
    '''
var config = { id: "t.good", name: "甲正常扩展", version: "1.0.0",
  type: "book", categories: [{ id: "hot", title: "热门" }] };
async function search(key, page) {
  return [{ id: "1", title: key + "之书$marker", author: "作者甲" }];
}
async function explore(categoryId, filters, page) {
  return [{ id: "1", title: "热门之书$marker", author: "作者甲" }];
}
async function getDetail(item) { return { ...item, intro: "简介" }; }
async function getChapters(item) {
  return [{ id: "c1", title: "第一章" }, { id: "c2", title: "第二章" }];
}
async function getContent(chapter, item) { return "正文内容$marker，茉莉花开。"; }
''';

const _broken = '''
var config = { id: "t.broken", name: "乙失效扩展", version: "1.0.0",
  type: "book", categories: [{ id: "hot", title: "热门" }] };
async function search(key, page) { throw new Error("搜索接口 HTTP 403"); }
async function explore(categoryId, filters, page) { return []; }
async function getDetail(item) { return item; }
async function getChapters(item) { return [{ id: "c1", title: "第一章" }]; }
async function getContent(chapter, item) { return "正文"; }
''';

const _empty = '''
var config = { id: "t.empty", name: "丙空结果扩展", version: "1.0.0",
  type: "book" };
async function search(key, page) { return []; }
async function explore(categoryId, filters, page) { return []; }
async function getDetail(item) { return item; }
async function getChapters(item) { return []; }
async function getContent(chapter, item) { return ""; }
''';

void main() {
  late AppDatabase db;
  late LibraryRepository repo;
  late LibraryController controller;
  late ExtensionStore store;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db);
    controller = LibraryController(
      repository: repo,
      importService: ImportService(repo),
    );
    store = ExtensionStore(repo);
  });
  tearDown(() async {
    controller.dispose();
    await db.close();
  });

  testWidgets('批量校验红绿标记+落盘重进+截图', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);

    await tester.runAsync(() async {
      await store.importScript(_empty);
      await store.importScript(_broken);
      await store.importScript(_good('一'));
    });

    Widget app(Key key) => ChangeNotifierProvider<LibraryController>.value(
      value: controller,
      child: MaterialApp(
        key: key,
        theme: MoliTheme.light(),
        builder: (context, navigator) =>
            RepaintBoundary(key: const ValueKey('shot162'), child: navigator),
        home: ExtensionManagePage(store: store),
      ),
    );

    Future<void> waitFor(Finder finder) async {
      for (var i = 0; i < 60; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump(const Duration(milliseconds: 100));
        if (finder.evaluate().isNotEmpty) return;
      }
      fail('等待超时：$finder');
    }

    await tester.pumpWidget(app(const ValueKey('app162a')));
    await waitFor(find.text('甲正常扩展'));
    // 校验前无红绿标记，工具栏有「校验」。
    expect(find.text('正常'), findsNothing);
    expect(find.text('失效'), findsNothing);
    final validateButton = find.byKey(
      const ValueKey('extension-multi-validate'),
    );
    expect(validateButton, findsOneWidget);
    expect(
      find.descendant(of: validateButton, matching: find.text('校验')),
      findsOneWidget,
    );

    // 没选任何扩展点校验 = 验全部。
    await tester.tap(validateButton);
    await tester.pump();
    await waitFor(find.text('校验完成：正常 1 个 · 失效 2 个'));
    await tester.pump(const Duration(milliseconds: 300));

    expect(
      find.byKey(const ValueKey('extension-validation-t.good')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('extension-validation-t.broken')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('extension-validation-t.empty')),
      findsOneWidget,
    );
    expect(find.text('正常'), findsOneWidget);
    expect(find.text('失效'), findsNWidgets(2));
    // 失效原因写在行内：报错原文与空结果都算失效。
    expect(find.textContaining('搜索失败'), findsOneWidget);
    expect(find.textContaining('HTTP 403'), findsOneWidget);
    expect(find.textContaining('搜索无结果'), findsOneWidget);
    expect(find.textContaining('目录 2 章'), findsOneWidget);

    // 等完成提示条退场再截图，露出底部工具栏「校验」。
    await tester.pump(const Duration(seconds: 6));
    await tester.pump(const Duration(milliseconds: 400));
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot162')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await Directory(_outDir).create(recursive: true);
      await File('$_outDir/batch162-extension-validate.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });

    // 重进管理页：落盘结果仍显示，不用重新校验。
    await tester.pumpWidget(app(const ValueKey('app162b')));
    await waitFor(find.text('正常'));
    expect(find.text('失效'), findsNWidgets(2));

    // 脚本更新后旧结果作废，不冒充新脚本状态。
    await tester.runAsync(() async {
      await store.updateScript('t.good', _good('二'));
      final results = await store.validationResults(await store.list());
      expect(results.containsKey('t.good'), isFalse);
      expect(results['t.broken']?.ok, isFalse);
    });
    expect(tester.takeException(), isNull);
  });
}
