// batch126：getDetail/getChapters 间歇
// SyntaxError: stack overflow at <eval>:1:1 回归。
// 根因：QuickJS stack_limit 以创建 runtime 时捕获的
// stack_top 为基准；扩展移入后台 isolate 后 Dart isolate
// 会在 OS 线程池间迁移，创建与调用不在同一线程时栈地址
// 区间错位，一进 evaluate 解析就假报 stack overflow
// （区间反向错位时深递归先撞原生栈，云端实测 segfault）。
// 修复：ffi 三个 JS 入口顶层进入时 JS_UpdateStackTop
// 重设基准（嵌套不重设）；worker 栈限 1MB→768KB 适配
// 后台线程原生栈，深递归优雅报错不崩进程。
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
import 'package:moli_reader/features/extensions/extension_runtime.dart';
import 'package:moli_reader/features/extensions/extension_screens.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:provider/provider.dart';

const _script = '''
var config = { id: "com.demo.stack", name: "小米小说",
  version: "1", type: "book",
  categories: [{ id: "hot", title: "热门" }] };
function walk(n) { if (n <= 0) return 0; return walk(n - 1) + 1; }
async function search(k, p) { return explore("", {}, p); }
async function explore(c, f, p) {
  return [{ id: "b1", title: "医道特种兵", author: "西瓜败火" }];
}
async function getDetail(item) {
  walk(800);
  return { ...item, intro: "叶千然为了复仇重归都市，详情补全成功。" };
}
async function getChapters(item) {
  walk(800);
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

  test('深递归优雅 stack overflow 不崩、之后调用恢复', () async {
    final runtime = ExtensionRuntime(
      InstalledExtension(
        config: const ExtensionConfig(
          id: 'com.demo.deep',
          name: 'deep',
          version: '1',
          type: 'book',
        ),
        script: '''
var config = {id:"com.demo.deep",name:"deep",version:"1",type:"book"};
function f(n){ if(n<=0) return 0; return f(n-1)+1; }
async function getDetail(i){ return f(100000); }
async function getChapters(i){ return [{id:"c1",title:"第一章"}]; }
''',
      ),
      loadStorage: () async => {},
      saveStorage: (_) async {},
    );
    addTearDown(runtime.dispose);
    await expectLater(
      runtime.call('getDetail', [
        {'id': 'b1'},
      ]),
      throwsA(
        predicate(
          (e) => '$e'.contains('stack overflow'),
          '应优雅报 stack overflow 而不是崩进程/挂死',
        ),
      ),
    );
    final chapters = await runtime.call('getChapters', [
      {'id': 'b1'},
    ]);
    expect((chapters as List).length, 1, reason: 'overflow 后下一次调用应恢复');
  });

  test('详情与目录并发深递归调用不假报 stack overflow', () async {
    final store = ExtensionStore(repo);
    final ext = await store.importScript(_script);
    const item = ExtensionItem(id: 'b1', title: '医道特种兵', author: '西瓜败火');
    for (var round = 0; round < 3; round++) {
      final results = await Future.wait([
        store.getDetail(ext, item),
        store.getChapters(ext, item),
      ]);
      expect((results[0] as ExtensionItem).intro, contains('详情补全成功'));
      expect((results[1] as List).length, 2);
    }
  });

  testWidgets('详情页补全与目录成功无 stack overflow', (tester) async {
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
    var done = false;
    for (var i = 0; i < 40 && !done; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 150)),
      );
      await tester.pump(const Duration(milliseconds: 80));
      done = find.textContaining('详情补全成功').evaluate().isNotEmpty;
    }
    expect(done, isTrue, reason: '详情补全应成功');
    expect(find.textContaining('stack overflow'), findsNothing);
    expect(find.textContaining('详情补全失败'), findsNothing);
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
      File('$outDir/batch126-detail-stack-overflow.png')
          .writeAsBytesSync(bytes!.buffer.asUint8List());
    });
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
  });
}
