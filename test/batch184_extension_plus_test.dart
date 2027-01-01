// batch184：扩展+板块（增强版）——导航可显示默认开启、可排序，
// 设计与扩展页一样，扩展+管理放在扩展管理下面，绿色增强图标。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/browse_history.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/extensions/extension_screens.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/features/library/root_nav.dart';
import 'package:moli_reader/features/library/settings_screen.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:provider/provider.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

String _script(String id, String name, {bool plus = false}) =>
    '''
var config = { id: "$id", name: "$name", version: "1.0.0", type: "book"${plus ? ', plus: true' : ''} };
async function search(key, page) { return []; }
async function explore(categoryId, filters, page) { return []; }
async function getDetail(item) { return item; }
async function getChapters(item) { return []; }
async function getContent(chapter, item) { return ""; }
''';

void main() {
  late AppDatabase db;
  late LibraryRepository repo;
  late ExtensionStore store;
  late LibraryController controller;

  setUp(() {
    RootNav.setConfig(RootNavConfig.defaults);
    db = AppDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db);
    store = ExtensionStore(repo);
    controller = LibraryController(
      repository: repo,
      importService: ImportService(repo),
    );
  });
  tearDown(() async {
    RootNav.setConfig(RootNavConfig.defaults);
    controller.dispose();
    await db.close();
  });

  test('导航默认开启扩展+（batch188 改），旧存量迁移开启，可排序', () {
    expect(RootNavConfig.defaults.isVisible(RootTab.extensionsPlus), isTrue);
    final old = RootNavConfig.decode(
      '{"order":["mine","extensions","stats","settings"],"hidden":[]}',
    );
    expect(old.isVisible(RootTab.extensionsPlus), isTrue);
    expect(old.order, contains(RootTab.extensionsPlus));
    final shown = old.setHidden(RootTab.extensionsPlus, false);
    expect(shown.visibleTabs, contains(RootTab.extensionsPlus));
    final moved = shown.reorder(shown.order.indexOf(RootTab.extensionsPlus), 0);
    expect(moved.order.first, RootTab.extensionsPlus);
    expect(RootTab.extensionsPlus.label, '扩展+');
  });

  test('config.plus 与手动移入都进扩展+，移出恢复', () async {
    final cfg = ExtensionConfig.fromJson({
      'id': 't.plus',
      'name': '增强扩展',
      'version': '1.0.0',
      'type': 'book',
      'plus': true,
    });
    expect(cfg.plus, isTrue);
    await store.importScript(_script('t.plus', '增强扩展', plus: true));
    await store.importScript(_script('t.normal', '普通扩展'));
    var ids = await store.plusIds();
    final list = await store.list();
    expect(
      ExtensionStore.isPlus(
        list.firstWhere((e) => e.config.id == 't.plus'),
        ids,
      ),
      isTrue,
    );
    expect(
      ExtensionStore.isPlus(
        list.firstWhere((e) => e.config.id == 't.normal'),
        ids,
      ),
      isFalse,
    );
    await store.setPlus('t.normal', true);
    ids = await store.plusIds();
    expect(ids, contains('t.normal'));
    await store.setPlus('t.normal', false);
    expect(await store.plusIds(), isNot(contains('t.normal')));
  });

  testWidgets('扩展+页同扩展页设计、只显增强；设置扩展+管理在扩展管理下', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      await store.importScript(_script('t.plus', '增强扩展', plus: true));
      await store.importScript(_script('t.normal', '普通扩展'));
    });
    Widget app(Widget home) => MultiProvider(
      providers: [
        ChangeNotifierProvider<LibraryController>.value(value: controller),
        Provider<ExtensionStore>.value(value: store),
      ],
      child: MaterialApp(
        theme: MoliTheme.light(),
        builder: (context, navigator) =>
            RepaintBoundary(key: const ValueKey('shot'), child: navigator),
        home: home,
      ),
    );
    await tester.pumpWidget(app(const ExtensionDiscoverPage(plusOnly: true)));
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      if (find.text('增强扩展').evaluate().isNotEmpty) break;
    }
    expect(find.text('扩展+'), findsOneWidget);
    expect(find.text('增强扩展'), findsOneWidget);
    expect(find.text('普通扩展'), findsNothing);
    expect(find.byIcon(Icons.bolt_rounded), findsWidgets);
    await tester.pump(const Duration(milliseconds: 200));
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await Directory(_outDir).create(recursive: true);
      await File('$_outDir/batch184-extension-plus.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });

    await tester.pumpWidget(app(SettingsScreen(repository: repo)));
    await tester.pump(const Duration(milliseconds: 300));
    final manage = find.byKey(const ValueKey('settings-extension-manage'));
    await tester.ensureVisible(manage);
    await tester.pump(const Duration(milliseconds: 200));
    final plusManage = find.byKey(
      const ValueKey('settings-extension-plus-manage'),
    );
    expect(plusManage, findsOneWidget);
    expect(
      tester.getTopLeft(plusManage).dy,
      greaterThan(tester.getTopLeft(manage).dy),
    );
    await tester.ensureVisible(plusManage);
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(plusManage);
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      if (find.text('增强扩展').evaluate().isNotEmpty) break;
    }
    expect(find.text('扩展+管理'), findsWidgets);
    expect(find.text('增强扩展'), findsOneWidget);
    expect(find.text('普通扩展'), findsNothing);
  });

  testWidgets('扩展+自定义页面声明式条目进详情并记浏览记录', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    const script = """
var config = { id: "t.pluspage", name: "自定义增强", version: "1.0.0", type: "aggregate", plus: true };
async function search(k,p){return []}
async function explore(c,f,p){return []}
async function getDetail(item){return item}
async function getChapters(item){return [{id:item.id,title:"正文"}]}
async function getContent(ch,item){return {url:"https://example.com/v.mp4"}}
async function getPlusPage(ctx){return {title:"自定义增强",fields:[{id:"home",title:"首页",type:"button"}],items:[{id:"1",title:"增强条目",type:"video"}]}}
""";
    late InstalledExtension ext;
    await tester.runAsync(() async {
      ext = await store.importScript(script);
    });
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<LibraryController>.value(value: controller),
          Provider<ExtensionStore>.value(value: store),
        ],
        child: MaterialApp(
          theme: MoliTheme.light(),
          home: ExtensionPlusPage(store: store, extension: ext),
        ),
      ),
    );
    for (var i = 0; i < 30; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      if (find.text('增强条目').evaluate().isNotEmpty) break;
    }
    expect(find.text('首页'), findsOneWidget);
    expect(find.text('增强条目'), findsOneWidget);
    await tester.tap(find.text('增强条目'));
    await tester.pump(const Duration(milliseconds: 400));
    final history = await tester.runAsync(
      () => BrowseHistoryStore(repo).list(),
    );
    expect(history!.map((e) => e.title), contains('增强条目'));
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
  });

  test('一个APP扩展+文件可导入且为增强聚合', () async {
    final script = await File(
      '/home/hatch/workspace/your_files/extensions/one-app-plus.js',
    ).readAsString();
    final ext = await store.importScript(script);
    expect(ext.config.name, '一个APP');
    expect(ext.config.plus, isTrue);
    expect(ext.config.isAggregate, isTrue);
    expect(ExtensionStore.hasPlusPage(ext), isTrue);
  });
}
