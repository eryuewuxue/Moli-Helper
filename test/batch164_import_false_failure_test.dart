// batch164：扩展导入后显示失败、再导入仍失败、退出重进
// 才正常。根因链：①覆盖更新落库后清旧章节缓存/释放旧
// 运行时抛错被当成导入失败（扩展其实已装好）；②list()
// 查库迟到旧结果覆盖导入刚更新的缓存（刚导入的扩展消失/
// 退回旧脚本）；③并发导入各自拿旧列表落库互相覆盖；
// ④扩展页列表签名不含脚本，同名同版本重导页面顶旧对象。
// 修复：落库即成功（清理失败只记日志）、缓存代次守卫、
// 导入串行队列、签名含脚本指纹、同脚本重导保留运行时。
import 'dart:async';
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

const _outDir = '/home/hatch/workspace/your_files/screenshots';

String _script(String id, String version) =>
    '''
var config = { id: "$id", name: "导入假失败书城", version: "$version",
  type: "book", categories: [{ id: "hot", title: "热门" }] };
async function search(k, p) { return explore("", {}, p); }
async function explore(c, f, p) {
  return [{ id: "b1", title: "测试书", author: "作者" }];
}
async function getDetail(item) { return { ...item, intro: "v$version 简介" }; }
async function getChapters(item) { return [{ id: "c1", title: "第一章" }]; }
async function getContent(c, i) { return "v$version 正文。"; }
''';

class _FlakyRepo extends LibraryRepository {
  _FlakyRepo(super.db);

  bool failClear = false;
  Completer<void>? listReadGate;
  bool listReadCaptured = false;

  @override
  Future<int> clearExtensionChapterCacheForExtension(String extensionId) {
    if (failClear) {
      throw StateError('database is locked');
    }
    return super.clearExtensionChapterCacheForExtension(extensionId);
  }

  @override
  Future<String?> getSetting(String key) async {
    final gate = listReadGate;
    if (key == 'extensions_v1' && gate != null) {
      listReadGate = null;
      final captured = await super.getSetting(key);
      listReadCaptured = true;
      await gate.future;
      return captured;
    }
    return super.getSetting(key);
  }
}

void main() {
  late AppDatabase db;
  late _FlakyRepo repo;
  late ExtensionStore store;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repo = _FlakyRepo(db);
    store = ExtensionStore(repo);
  });
  tearDown(() => db.close());

  test('落库后清缓存失败不假报导入失败，首次打开跑新脚本', () async {
    final logs = <String>[];
    store.onLog = (entry) => logs.add(entry.message);
    await store.importScript(_script('com.demo.falsefail', '1'));
    final extOld = (await store.list()).single;
    const item = ExtensionItem(id: 'b1', title: '测试书', author: '作者');
    await store.getDetail(extOld, item);

    // 覆盖更新时清旧章节缓存抛错（DB 忙等）：扩展已落库，
    // 导入必须报成功而不是失败。
    repo.failClear = true;
    final installed = await store.importScript(
      _script('com.demo.falsefail', '2'),
    );
    expect(installed.config.version, '2');
    expect((await store.list()).single.config.version, '2');
    expect(logs.any((m) => m.contains('清旧章节缓存失败')), isTrue);

    // 再导入一次同样成功，首次详情直接跑新脚本不失败。
    await store.importScript(_script('com.demo.falsefail', '2'));
    final detail = await store.getDetail(extOld, item);
    expect(detail.intro, contains('v2'));
  });

  test('list 查库迟到旧结果不覆盖刚导入的扩展', () async {
    await store.importScript(_script('com.demo.old', '1'));

    // 新 store（缓存未热）：list() 查库被闸门拖住，期间导入新扩展。
    final repo2 = _FlakyRepo(db);
    final store2 = ExtensionStore(repo2);
    final gate = Completer<void>();
    repo2.listReadGate = gate;
    final pendingList = store2.list();
    while (!repo2.listReadCaptured) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    await store2.importScript(_script('com.demo.new', '1'));
    gate.complete();

    final listed = await pendingList;
    expect(
      listed.map((e) => e.config.id),
      containsAll(['com.demo.new', 'com.demo.old']),
      reason: '迟到旧查询不得把刚导入的扩展覆盖没',
    );
    expect(
      (await store2.list()).map((e) => e.config.id),
      contains('com.demo.new'),
    );
  });

  test('并发导入两个扩展互不覆盖', () async {
    await Future.wait([
      store.importScript(_script('com.demo.concurrent-a', '1')),
      ExtensionStore(repo).importScript(_script('com.demo.concurrent-b', '1')),
    ]);
    expect(
      (await store.list()).map((e) => e.config.id),
      containsAll(['com.demo.concurrent-a', 'com.demo.concurrent-b']),
    );
  });

  testWidgets('导入页覆盖更新显示导入成功（截图）', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final controller = LibraryController(
      repository: repo,
      importService: ImportService(repo),
    );
    addTearDown(controller.dispose);
    await tester.runAsync(() async {
      await store.importScript(_script('com.demo.falsefail', '1'));
      repo.failClear = true;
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
              RepaintBoundary(key: const ValueKey('shot164'), child: navigator),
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
      _script('com.demo.falsefail', '2'),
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
      done = find.textContaining('导入成功').evaluate().isNotEmpty;
    }
    expect(done, isTrue, reason: '已落库的导入必须显示成功');
    expect(find.textContaining('导入失败'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.dragFrom(const Offset(206, 760), const Offset(0, -260));
    await tester.pump(const Duration(milliseconds: 350));
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot164')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await Directory(_outDir).create(recursive: true);
      await File('$_outDir/batch164-import-success.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
  });
}
