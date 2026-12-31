// batch163：左右滑动条滑块改短；导出直链（默认知秋网盘，
// 可删可添加、导出可选）；扩展页删悬浮搜索/+，标题行搜索
// 图标展开输入框过滤列表、最右边 × 关闭。
import 'dart:convert';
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
import 'package:moli_reader/features/library/settings_screen.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:moli_reader/widgets/moli_group_row.dart';
import 'package:provider/provider.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

String _script(String id, String name) =>
    '''
var config = { id: "$id", name: "$name", version: "1.0.0", type: "book" };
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

  Future<void> shot(WidgetTester tester, String name) async {
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot163')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await Directory(_outDir).create(recursive: true);
      await File('$_outDir/$name').writeAsBytes(bytes!.buffer.asUint8List());
    });
  }

  test('知秋上传：file 字段，JSON data 拼下载直链；失败带真实返回', () async {
    HttpOverrides.global = null;
    String? received;
    var fail = false;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      received = await utf8.decoder.bind(request).join();
      if (fail) {
        request.response
          ..statusCode = 522
          ..write('origin timeout');
      } else {
        request.response
          ..statusCode = 200
          ..write('{"code":0,"data":"abc123.js"}');
      }
      await request.response.close();
    });
    final payload = buildExtensionExport([
      InstalledExtension(
        config: ExtensionConfig.fromJson({
          'id': 't.one',
          'name': '甲扩展',
          'version': '1.0.0',
          'type': 'book',
        }),
        script: _script('t.one', '甲扩展'),
      ),
    ]);
    final link = await uploadExtensionExport(
      payload,
      client: HttpClient(),
      endpoint: Uri.parse('http://127.0.0.1:${server.port}/upload'),
    );
    expect(link, 'https://sy.vv9v.cn/download/abc123.js');
    expect(received, contains('name="file"'));
    expect(received, isNot(contains('name="secret"')));

    fail = true;
    await expectLater(
      uploadExtensionExport(
        payload,
        client: HttpClient(),
        endpoint: Uri.parse('http://127.0.0.1:${server.port}/upload'),
      ),
      throwsA(
        predicate(
          (e) => '$e'.contains('HTTP 522') && '$e'.contains('origin timeout'),
        ),
      ),
    );
  });

  test('导出直链默认知秋，删光不补回，添加后落盘', () async {
    final defaults = await store.exportTargets();
    expect(defaults.single.name, '知秋网盘');
    expect(defaults.single.uploadUrl, 'https://sy.vv9v.cn/upload');
    expect(defaults.single.downloadPrefix, 'https://sy.vv9v.cn/download/');

    await store.saveExportTargets(const []);
    expect(await store.exportTargets(), isEmpty);

    await store.saveExportTargets(const [
      ExportTarget(
        id: 'mine',
        name: '我的直链',
        uploadUrl: 'https://example.com/up',
        fileField: 'f',
        linkMode: 'plainUrl',
      ),
    ]);
    final loaded = await ExtensionStore(repo).exportTargets();
    expect(loaded.single.name, '我的直链');
    expect(loaded.single.fileField, 'f');
    expect(loaded.single.linkMode, 'plainUrl');
  });

  testWidgets('扩展页无悬浮搜索/+，标题行搜索输入过滤，× 关闭截图', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      await store.importScript(_script('t.shuqi', '书旗小说'));
      await store.importScript(_script('t.fanqie', '番茄小说'));
      await store.importScript(_script('t.qimao', '七猫小说'));
    });
    await tester.pumpWidget(
      ChangeNotifierProvider<LibraryController>.value(
        value: controller,
        child: MaterialApp(
          theme: MoliTheme.light(),
          builder: (context, navigator) =>
              RepaintBoundary(key: const ValueKey('shot163'), child: navigator),
          home: const ExtensionDiscoverPage(),
        ),
      ),
    );
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      if (find.text('书旗小说').evaluate().isNotEmpty) break;
    }
    expect(find.byKey(const ValueKey('extension-plus')), findsNothing);
    expect(find.byKey(const ValueKey('extension-search')), findsNothing);
    // 搜索图标在扩展工具左边。
    final searchX = tester
        .getCenter(find.byKey(const ValueKey('extension-inline-search-open')))
        .dx;
    final toolsX = tester
        .getCenter(find.byKey(const ValueKey('extension-tools')))
        .dx;
    expect(searchX, lessThan(toolsX));

    await tester.tap(
      find.byKey(const ValueKey('extension-inline-search-open')),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      find.byKey(const ValueKey('extension-inline-search')),
      findsOneWidget,
    );
    // × 在最右边（输入框右边）。
    final inputRight = tester
        .getTopRight(find.byKey(const ValueKey('extension-inline-search')))
        .dx;
    final closeX = tester
        .getCenter(find.byKey(const ValueKey('extension-inline-search-close')))
        .dx;
    expect(closeX, greaterThan(inputRight));

    await tester.enterText(
      find.descendant(
        of: find.byKey(const ValueKey('extension-inline-search')),
        matching: find.byType(TextField),
      ),
      '书旗',
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('书旗小说'), findsOneWidget);
    expect(find.text('番茄小说'), findsNothing);
    expect(find.text('七猫小说'), findsNothing);
    await shot(tester, 'batch163-extension-inline-search.png');

    await tester.tap(
      find.byKey(const ValueKey('extension-inline-search-close')),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const ValueKey('extension-inline-search')), findsNothing);
    expect(find.text('番茄小说'), findsOneWidget);
  });

  testWidgets('设置导出直链页默认知秋可删可添加截图', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ChangeNotifierProvider<LibraryController>.value(
        value: controller,
        child: MaterialApp(
          theme: MoliTheme.light(),
          builder: (context, navigator) =>
              RepaintBoundary(key: const ValueKey('shot163'), child: navigator),
          home: SettingsScreen(repository: repo),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    final entry = find.byKey(const ValueKey('settings-export-targets'));
    await tester.ensureVisible(entry);
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('直链规则'), findsOneWidget);
    await tester.tap(entry);
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      if (find.text('知秋网盘').evaluate().isNotEmpty) break;
    }
    expect(find.text('知秋网盘'), findsOneWidget);
    expect(find.text('https://sy.vv9v.cn/upload'), findsOneWidget);
    await shot(tester, 'batch163-export-targets.png');
  });

  testWidgets('滑动条滑块短：不超过 64', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: Scaffold(
          body: MoliHorizontalScroll(
            barKey: const ValueKey('bar163'),
            child: Row(
              children: [
                for (var i = 0; i < 8; i++)
                  Container(width: 80, height: 40, color: Colors.blue),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    final thumb = find.byKey(const ValueKey('moli-horizontal-scrollbar-thumb'));
    expect(thumb, findsOneWidget);
    expect(tester.getSize(thumb).width, lessThanOrEqualTo(64));
  });
}
