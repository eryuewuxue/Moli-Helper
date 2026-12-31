// batch155：设置里加扩展管理（同扩展页的管理页面）；管理页
// 右上角改为更多功能（竖三点）：导出为网络链接 / 导出为 JS 文件。
// 已选导出所选、未选导出全部；多选打包合集可再导入拆开。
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
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/features/library/settings_screen.dart';
import 'package:moli_reader/import/import_service.dart';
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

InstalledExtension _ext(String id, String name) => InstalledExtension(
  config: ExtensionConfig.fromJson({
    'id': id,
    'name': name,
    'version': '1.0.0',
    'type': 'book',
  }),
  script: _script(id, name),
);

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

  test('单个原样导出；多选合集可拆回且导入保序', () async {
    final single = buildExtensionExport([_ext('t.one', '甲扩展')]);
    expect(single.fileName, 't.one.js');
    expect(single.script, _script('t.one', '甲扩展'));
    expect(decodeExtensionBundle(single.script), isNull);

    final bundle = buildExtensionExport([
      _ext('t.one', '甲扩展'),
      _ext('t.two', '乙扩展'),
    ]);
    expect(bundle.fileName, 'moli-extensions-2.js');
    expect(decodeExtensionBundle(bundle.script), [
      _script('t.one', '甲扩展'),
      _script('t.two', '乙扩展'),
    ]);

    final first = await store.importScript(bundle.script);
    expect(first.config.id, 't.one');
    expect((await store.list()).map((e) => e.config.id), ['t.one', 't.two']);
  });

  test('上传 multipart 到托管端点返回链接', () async {
    HttpOverrides.global = null;
    String? received;
    String? userAgent;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      userAgent = request.headers.value(HttpHeaders.userAgentHeader);
      received = await utf8.decoder.bind(request).join();
      request.response
        ..statusCode = 200
        ..write('{"data":"AbCd.js"}');
      await request.response.close();
    });
    final payload = buildExtensionExport([_ext('t.one', '甲扩展')]);
    final link = await uploadExtensionExport(
      payload,
      client: HttpClient(),
      endpoint: Uri.parse('http://127.0.0.1:${server.port}/'),
    );
    expect(link, 'https://sy.vv9v.cn/download/AbCd.js');
    expect(userAgent, contains('Moli-Helper'));
    expect(received, contains('name="file"'));
    expect(received, contains('filename="t.one.js"'));
    expect(received, contains('甲扩展'));
  });

  testWidgets('设置扩展管理进同一页面，右上更多两导出截图', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      await store.importScript(_script('t.one', '甲扩展'));
      await store.importScript(_script('t.two', '乙扩展'));
    });
    await tester.pumpWidget(
      ChangeNotifierProvider<LibraryController>.value(
        value: controller,
        child: MaterialApp(
          theme: MoliTheme.light(),
          builder: (context, navigator) =>
              RepaintBoundary(key: const ValueKey('shot155'), child: navigator),
          home: SettingsScreen(repository: repo),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));

    final entry = find.byKey(const ValueKey('settings-extension-manage'));
    await tester.ensureVisible(entry);
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('扩展管理'), findsOneWidget);
    await tester.tap(entry);
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      if (find
          .byKey(const ValueKey('extension-manage-more'))
          .evaluate()
          .isNotEmpty) {
        break;
      }
    }
    // 同一扩展管理页面：多选底部栏照常，右上角竖三点更多功能。
    // （底层设置页入口同名，故 findsWidgets。）
    expect(find.text('扩展管理'), findsWidgets);
    expect(
      find.byKey(const ValueKey('extension-selection-bar')),
      findsOneWidget,
    );
    expect(find.byTooltip('更多功能'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('extension-manage-more')),
        matching: find.byIcon(Icons.more_vert_rounded),
      ),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const ValueKey('extension-manage-more')));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 200));
      if (find
          .byKey(const ValueKey('extension-export-link'))
          .evaluate()
          .isNotEmpty) {
        break;
      }
    }
    expect(find.text('更多功能'), findsOneWidget);
    expect(find.byKey(const ValueKey('extension-export-link')), findsOneWidget);
    expect(find.text('导出为网络链接'), findsOneWidget);
    expect(find.byKey(const ValueKey('extension-export-js')), findsOneWidget);
    expect(find.text('导出为 JS 文件'), findsOneWidget);

    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot155')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await Directory(_outDir).create(recursive: true);
      await File('$_outDir/batch155-extension-manage-more.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });
  });
}
