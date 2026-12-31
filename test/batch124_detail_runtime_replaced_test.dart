// batch124：详情补全失败「扩展运行时已被新实例替换」回归。
// 根因：ExtensionStore 在多处被新建（阅读器/按钮抽屉/详情
// 入口等），每份 store 各自缓存 runtime；batch117 单 worker
// isolate 后 session 按扩展 id 路由，第二份 store 为同一扩展
// 加载新 runtime 时把第一份在途的 getDetail 拆掉报错。
// 修复：同 repository 的全部 store 共享一份 runtime 注册表。
import 'dart:async' show Zone, unawaited;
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

const _script = '''
var config = { id: "com.demo.shared", name: "共享运行时书城",
  version: "1", type: "book",
  categories: [{ id: "hot", title: "热门" }] };
async function search(k, p) { return explore("", {}, p); }
async function explore(c, f, p) {
  return [{ id: "b1", title: "医道特种兵", author: "西瓜败火" }];
}
async function getDetail(item) {
  await new Promise(function (r) { setTimeout(r, 900); });
  return { ...item, intro: "叶千然为了复仇重归都市，补全简介。" };
}
async function getChapters(item) {
  return [{ id: "c1", title: "第一章" }, { id: "c2", title: "第二章" }];
}
async function getContent(c, i) { return "正文。"; }
''';

void main() {
  late AppDatabase db;
  late LibraryRepository repo;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db);
  });
  tearDown(() => db.close());

  test('两份 store 同扩展共享 runtime，慢详情不被并发调用拆掉', () async {
    final storeA = ExtensionStore(repo);
    final ext = await storeA.importScript(_script);
    const item = ExtensionItem(id: 'b1', title: '医道特种兵', author: '西瓜败火');
    // 详情补全在途（900ms）时，另一份 store（阅读器/按钮
    // 抽屉的典型新建路径）并发调用同一扩展。
    final detailFuture = storeA.getDetail(ext, item);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    final storeB = ExtensionStore(repo);
    expect(
      identical(storeA.runtimeFor(ext), storeB.runtimeFor(ext)),
      isTrue,
      reason: '同 repository 的 store 必须共享同一 runtime 实例',
    );
    final chapters = await storeB.getChapters(ext, item);
    expect(chapters.length, 2);
    final detail = await detailFuture;
    expect(detail.intro, contains('补全简介'));
  });

  testWidgets('详情页补全期间并发新建 store 调用，不报已被新实例替换', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final store = ExtensionStore(repo);
    final controller = LibraryController(
      repository: repo,
      importService: ImportService(repo),
    );
    addTearDown(controller.dispose);
    late InstalledExtension ext;
    await tester.runAsync(() async {
      ext = await store.importScript(_script);
    });
    const item = ExtensionItem(id: 'b1', title: '医道特种兵', author: '西瓜败火');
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
    // 详情补全在途时模拟别处新建 store 并发取按钮/目录。
    // 不在单个 runAsync 里 await 到底：详情加载的 fake 区
    // 微任务需 pump 推进，死等会互相卡住（batch48 同款）。
    Object? otherError;
    var otherDone = false;
    unawaited(
      Zone.root.run(() async {
        await Future<void>.delayed(const Duration(milliseconds: 350));
        try {
          final other = ExtensionStore(repo);
          await other.buttonsFor(ext, 'detail.more');
          await other.getChapters(ext, item);
        } catch (e) {
          otherError = e;
        }
        otherDone = true;
      }),
    );
    var done = false;
    for (var i = 0; i < 60 && !(done && otherDone); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 150)),
      );
      await tester.pump(const Duration(milliseconds: 80));
      done = find.textContaining('补全简介').evaluate().isNotEmpty;
    }
    expect(otherDone, isTrue, reason: '并发 store 调用应完成');
    expect(otherError, isNull, reason: '并发调用不应报错：$otherError');
    expect(done, isTrue, reason: '详情补全应完成并显示简介');
    expect(find.textContaining('详情补全失败'), findsNothing);
    expect(find.textContaining('已被新实例替换'), findsNothing);
    expect(find.text('共 2 章'), findsOneWidget);
    expect(tester.takeException(), isNull);
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      const outDir = '/home/hatch/workspace/your_files/screenshots';
      Directory(outDir).createSync(recursive: true);
      File('$outDir/batch124-detail-runtime-shared.png')
          .writeAsBytesSync(bytes!.buffer.asUint8List());
    });
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
  });
}
