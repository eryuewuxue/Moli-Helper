// batch165：导出多个扩展为一个网络链接，导入显示只导入
// 一个。根因：合集其实逐个都装好了，但 importScript 只回
// 第一个、导入页一条来源只显一行「成功 1/1」+ 一个名字。
// 修复：importScriptAll/importFromUrlAll 返回全部，导入页
// 展开逐条显示；合集识别容忍下载带 BOM。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_export.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/extensions/extension_screens.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:provider/provider.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

String _script(String id, String name) =>
    '''
var config = { id: "$id", name: "$name", version: "1",
  type: "book", categories: [{ id: "hot", title: "热门" }] };
async function search(k, p) { return explore("", {}, p); }
async function explore(c, f, p) {
  return [{ id: "b1", title: "测试书", author: "作者" }];
}
async function getDetail(item) { return { ...item, intro: "简介" }; }
async function getChapters(item) { return [{ id: "c1", title: "第一章" }]; }
async function getContent(c, i) { return "正文。"; }
''';

InstalledExtension _ext(String id, String name) => InstalledExtension(
  config: ExtensionConfig(
    id: id,
    name: name,
    version: '1',
    type: 'book',
    categories: const [],
  ),
  script: _script(id, name),
  enabled: true,
  installedAt: 0,
);

void main() {
  late AppDatabase db;
  late LibraryRepository repo;
  late ExtensionStore store;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db);
    store = ExtensionStore(repo);
  });
  tearDown(() => db.close());

  test('合集导入返回全部三个，带 BOM 也认', () async {
    final bundle = buildExtensionExport([
      _ext('t.one', '甲扩展'),
      _ext('t.two', '乙扩展'),
      _ext('t.three', '丙扩展'),
    ]);
    expect(bundle.count, 3);
    final installed = await store.importScriptAll('\uFEFF${bundle.script}');
    expect(installed.map((e) => e.config.name), ['甲扩展', '乙扩展', '丙扩展']);
    expect((await store.list()).map((e) => e.config.id), [
      't.one',
      't.two',
      't.three',
    ]);
  });

  testWidgets('导入页粘贴合集逐条显示成功 3/3（截图）', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final controller = LibraryController(
      repository: repo,
      importService: ImportService(repo),
    );
    addTearDown(controller.dispose);
    final bundle = buildExtensionExport([
      _ext('t.one', '甲扩展'),
      _ext('t.two', '乙扩展'),
      _ext('t.three', '丙扩展'),
    ]);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<ExtensionStore>.value(value: store),
          ChangeNotifierProvider<LibraryController>.value(value: controller),
        ],
        child: MaterialApp(
          theme: MoliTheme.light(),
          builder: (context, navigator) =>
              RepaintBoundary(key: const ValueKey('shot165'), child: navigator),
          home: const ExtensionImportPage(),
        ),
      ),
    );
    await tester.pump();
    for (var i = 0; i < 6; i++) {
      await tester.dragFrom(const Offset(206, 760), const Offset(0, -500));
      await tester.pump(const Duration(milliseconds: 120));
    }
    await tester.enterText(
      find.byKey(const ValueKey('extension-import-paste')),
      bundle.script,
    );
    await tester.pump();
    for (var i = 0; i < 6; i++) {
      await tester.dragFrom(const Offset(206, 760), const Offset(0, -500));
      await tester.pump(const Duration(milliseconds: 120));
    }
    await tester.tap(
      find.byKey(const ValueKey('extension-import-confirm-paste')),
    );
    // batch228：导入先出勾选框（默认全选），确认后才导入。
    for (var i = 0; i < 40; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump(const Duration(milliseconds: 80));
      if (find
          .byKey(const ValueKey('extension-import-select-confirm'))
          .evaluate()
          .isNotEmpty)
        break;
    }
    await tester.tap(
      find.byKey(const ValueKey('extension-import-select-confirm')),
    );
    var done = false;
    for (var i = 0; i < 40 && !done; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 150)),
      );
      await tester.pump(const Duration(milliseconds: 80));
      done = find.textContaining('成功 3 / 3').evaluate().isNotEmpty;
    }
    expect(done, isTrue, reason: '合集三个都装好必须显示成功 3 / 3');
    expect(find.textContaining('导入成功（扩展）「甲扩展」'), findsOneWidget);
    expect(find.textContaining('导入成功（扩展）「乙扩展」'), findsOneWidget);
    expect(find.textContaining('导入成功（扩展）「丙扩展」'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.dragFrom(const Offset(206, 760), const Offset(0, -260));
    await tester.pump(const Duration(milliseconds: 350));
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot165')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await Directory(_outDir).create(recursive: true);
      await File('$_outDir/batch165-bundle-import-display.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
  });
}
