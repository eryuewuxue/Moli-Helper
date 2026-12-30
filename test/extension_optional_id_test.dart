// config.id 可选：未写自动生成（稳定、冲突后缀、编辑沿用原 id）；
// + 菜单无新建向导项，终端编辑为源码编辑页。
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
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/features/extensions/extension_screens.dart';
import 'package:moli_reader/features/extensions/extension_terminal_page.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

String _script(String name, {String? id, String? homepage}) =>
    '''
var config = {
  ${id == null ? '' : 'id: "$id",'}
  name: "$name", version: "1.0.0", type: "book",
  ${homepage == null ? '' : 'homepage: "$homepage",'}
  categories: [{ id: "hot", title: "热门" }]
};
async function search(key, page) { return []; }
async function explore(c, f, p) { return []; }
async function getDetail(item) { return item; }
async function getChapters(item) { return []; }
async function getContent(chapter, item) { return "正文"; }
''';

void main() {
  test('未写 id 自动生成且稳定，写了原样保留', () {
    final a = ExtensionConfig.fromJson({
      'name': '七猫小说',
      'version': '1.0.0',
      'type': 'book',
      'homepage': 'https://www.qimao.com/',
    });
    final b = ExtensionConfig.fromJson({
      'name': '七猫小说',
      'version': '2.0.0',
      'type': 'book',
      'homepage': 'https://www.qimao.com/',
    });
    expect(a.idGenerated, isTrue);
    expect(a.id, b.id, reason: '重复导入同 id 视为更新');
    expect(a.id, startsWith('ext.www-qimao-com.'));
    // 持久化写回生成 id，重启不漂移
    expect(a.toJson()['id'], a.id);
    expect(ExtensionConfig.fromJson(a.toJson()).id, a.id);

    final explicit = ExtensionConfig.fromJson({
      'id': 'com.qimao.books',
      'name': '七猫小说',
      'version': '1.0.0',
      'type': 'book',
    });
    expect(explicit.id, 'com.qimao.books');
    expect(explicit.idGenerated, isFalse);

    // 纯中文名无域名：哈希区分，不同名不同 id
    final c1 = ExtensionConfig.fromJson({
      'name': '甲书城',
      'version': '1',
      'type': 'book',
    });
    final c2 = ExtensionConfig.fromJson({
      'name': '乙书城',
      'version': '1',
      'type': 'book',
    });
    expect(c1.id, isNot(c2.id));
  });

  test('导入冲突加后缀，编辑改名沿用原 id', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final store = ExtensionStore(LibraryRepository(db));

    // 先装一个显式 id 恰好等于自动生成 id 的另一扩展
    final genId = generateExtensionId(name: '丙书城');
    await store.importScript(_script('别人家', id: genId));
    final installed = await store.importScript(_script('丙书城'));
    expect(installed.config.id, '$genId-2');
    expect((await store.list()).length, 2);

    // 同一扩展重复导入 = 更新，不新增
    await store.importScript(_script('丙书城'));
    expect((await store.list()).length, 2);

    // 编辑改名（脚本仍未写 id）沿用原 id
    final updated = await store.updateScript(
      installed.config.id,
      _script('丙书城改名'),
    );
    expect(updated.config.id, installed.config.id);
    expect(updated.config.name, '丙书城改名');
  });

  testWidgets('+ 菜单无新建项，终端编辑为源码页（截图）', (tester) async {
    tester.view.physicalSize = const Size(824, 1830);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final store = ExtensionStore(LibraryRepository(db));
    late InstalledExtension ext;
    await tester.runAsync(() async {
      ext = await store.importScript(_script('无id书城'));
    });
    expect(ext.config.idGenerated, isTrue);
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: RepaintBoundary(
          child: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: FilledButton(
                  onPressed: () =>
                      showMoliImportDrawer(context, onImportBook: () async {}),
                  child: const Text('+'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('+'));
    await tester.pumpAndSettle();
    expect(find.text('导入本地文件'), findsOneWidget);
    expect(find.text('导入 JS 扩展'), findsOneWidget);
    expect(find.text('新建 JS 扩展'), findsNothing);
    Future<void> shot(String name) async {
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byType(RepaintBoundary).first,
      );
      await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 2);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        Directory(_outDir).createSync(recursive: true);
        File('$_outDir/$name').writeAsBytesSync(bytes!.buffer.asUint8List());
      });
    }

    await shot('batch18-import-drawer-no-create.png');
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: RepaintBoundary(
          child: ExtensionSourceEditPage(extension: ext, store: store),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('编辑源码'), findsWidgets);
    expect(
      find.byKey(const ValueKey('extension-terminal-source')),
      findsOneWidget,
    );
    await shot('batch18-source-edit.png');
  });
}
