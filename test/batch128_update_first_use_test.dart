// batch128：更新扩展后初次点击详情/目录/正文失败回归。
// 根因：ExtensionStore 多处新建，扩展列表缓存与 listRevision
// 按 store 实例隔离；导入更新走另一份 store 时，长驻 store
// 与已打开页面仍拿旧 InstalledExtension（旧脚本）。旧运行时
// 已被导入 dispose 拆掉 worker session，首次调用要么报
// 「扩展运行时未加载/已被新实例替换」，要么跑旧脚本；第二次
// 才被新实例顶上恢复。修复：列表缓存/广播按 repository
// 共享，runtimeFor 以共享缓存中的最新脚本为准；worker
// session 缺失（JS 未执行）时 call 自动重载重试一次。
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
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:provider/provider.dart';

String _script(String version) =>
    '''
var config = { id: "com.demo.updatefirst", name: "更新首用书城",
  version: "$version", type: "book",
  categories: [{ id: "hot", title: "热门" }] };
async function search(k, p) { return explore("", {}, p); }
async function explore(c, f, p) {
  return [{ id: "b1", title: "测试书", author: "作者" }];
}
async function getDetail(item) {
  return { ...item, intro: "v$version 详情简介" };
}
async function getChapters(item) {
  return [{ id: "c1", title: "v$version 第一章" }];
}
async function getContent(c, i) { return "v$version 正文。"; }
''';

void main() {
  late AppDatabase db;
  late LibraryRepository repo;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db);
  });
  tearDown(() => db.close());

  test('覆盖更新后旧 store/旧对象首次详情目录正文直接跑新脚本', () async {
    final storeMain = ExtensionStore(repo);
    await storeMain.importScript(_script('1'));
    final extOld = (await storeMain.list()).single;
    const item = ExtensionItem(id: 'b1', title: '测试书', author: '作者');
    // 更新前先真实使用一次，运行时已加载（真机典型状态）。
    final before = await storeMain.getDetail(extOld, item);
    expect(before.intro, contains('v1'));

    // 从另一份 store 覆盖更新（导入页/我的页典型路径）。
    final storeImport = ExtensionStore(repo);
    await storeImport.importScript(_script('2'));

    // 长驻 store 的列表必须立即看到新版，不等重启。
    final listed = (await storeMain.list()).single;
    expect(listed.config.version, '2', reason: '列表缓存应跨 store 共享');

    // 已打开页面手里还是旧对象：首次点击详情/目录/正文
    // 不应失败，也不应跑旧脚本。
    final detail = await storeMain.getDetail(extOld, item);
    expect(detail.intro, contains('v2'), reason: '首次详情应跑新脚本');
    final chapters = await storeMain.getChapters(extOld, item);
    expect(chapters.single.title, contains('v2'), reason: '首次目录应跑新脚本');
    final content = await storeMain.getContent(extOld, chapters.single, item);
    expect(content, contains('v2'), reason: '首次正文应跑新脚本');
  });

  testWidgets('更新后用旧对象打开详情页首次补全成功', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final store = ExtensionStore(repo);
    final controller = LibraryController(
      repository: repo,
      importService: ImportService(repo),
    );
    addTearDown(controller.dispose);
    late InstalledExtension extOld;
    await tester.runAsync(() async {
      await store.importScript(_script('1'));
      extOld = (await store.list()).single;
      const item = ExtensionItem(id: 'b1', title: '测试书', author: '作者');
      await store.getDetail(extOld, item);
      await ExtensionStore(repo).importScript(_script('2'));
    });
    const item = ExtensionItem(id: 'b1', title: '测试书', author: '作者');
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
          home: ExtensionDetailPage(extension: extOld, item: item),
        ),
      ),
    );
    var done = false;
    for (var i = 0; i < 40 && !done; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 150)),
      );
      await tester.pump(const Duration(milliseconds: 80));
      done = find.textContaining('v2 详情简介').evaluate().isNotEmpty;
    }
    expect(done, isTrue, reason: '首次打开详情应补全新版简介');
    expect(find.textContaining('详情补全失败'), findsNothing);
    expect(find.textContaining('未加载'), findsNothing);
    expect(tester.takeException(), isNull);
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      const outDir = '/home/hatch/workspace/your_files/screenshots';
      Directory(outDir).createSync(recursive: true);
      File('$outDir/batch128-update-first-use.png')
          .writeAsBytesSync(bytes!.buffer.asUint8List());
    });
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
  });
}
