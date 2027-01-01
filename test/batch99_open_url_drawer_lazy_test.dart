// batch99：扩展 openUrl 进内置浏览器 + 内容多抽屉懒构建。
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
import 'package:moli_reader/features/extensions/extension_open_url.dart';
import 'package:moli_reader/features/extensions/extension_panels.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/widgets/moli_sheet.dart';

void main() {
  test('openUrl 动作解析：字符串/带 cookies/对象/action 形态', () {
    expect(
      extensionOpenUrlRequestOf({'openUrl': 'https://a.com/user'})?.url,
      'https://a.com/user',
    );
    final withCookies = extensionOpenUrlRequestOf({
      'openUrl': 'https://a.com/user',
      'cookies': 'qttoken=x; deviceId=y',
    });
    expect(withCookies?.cookies, 'qttoken=x; deviceId=y');
    expect(
      extensionOpenUrlRequestOf({
        'openUrl': {'url': '/register', 'cookie': 'a=1'},
      })?.cookies,
      'a=1',
    );
    expect(
      extensionOpenUrlRequestOf({'action': 'openUrl', 'url': 'https://a.com'})
          ?.url,
      'https://a.com',
    );
    expect(extensionOpenUrlRequestOf({'message': 'https://a.com'}), isNull);
    expect(extensionOpenUrlRequestOf(null), isNull);
  });

  test('openUrl 地址解析：相对补全、裸域名、危险 scheme 拒绝', () {
    expect(
      resolveExtensionOpenUrl(
        '/user',
        baseUrl: 'https://v1.example.com',
      ).toString(),
      'https://v1.example.com/user',
    );
    expect(
      resolveExtensionOpenUrl(
        'user',
        baseUrl: 'https://v1.example.com/',
      ).toString(),
      'https://v1.example.com/user',
    );
    expect(
      resolveExtensionOpenUrl('//vip.example.com').toString(),
      'https://vip.example.com',
    );
    expect(resolveExtensionOpenUrl('javascript:alert(1)'), isNull);
    expect(resolveExtensionOpenUrl('data:text/html,hi'), isNull);
    expect(resolveExtensionOpenUrl('intent://x'), isNull);
    expect(resolveExtensionOpenUrl(''), isNull);
    expect(resolveExtensionOpenUrl('不是网址'), isNull);
  });

  test('接线：prelude/登录/筛选/详情/浏览器 Cookie 预置', () {
    String read(String path) => File(path).readAsStringSync();
    expect(
      read('lib/features/extensions/extension_prelude.dart'),
      contains("openUrl: function"),
    );
    final screens = read('lib/features/extensions/extension_screens.dart');
    expect(screens, contains("case 'ui.openUrl':"));
    expect(screens, contains('extensionOpenUrlRequestOf(result)'));
    // 分类抽屉与登录抽屉懒构建，不再全表 Column。
    expect(screens, contains('ListView.builder'));
    expect(
      read('lib/features/extensions/extension_panels.dart'),
      contains('SliverList.builder'),
    );
    expect(
      read('lib/features/browser/browser_screen.dart'),
      contains('initialCookies'),
    );
    expect(
      read('lib/features/library/book_detail_screen.dart'),
      contains('extensionOpenUrlRequestOf(result)'),
    );
  });

  testWidgets('筛选抽屉 781 分类只建可见行', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final store = ExtensionStore(LibraryRepository(db));
    // batch116：导入提取在后台 isolate，须 runAsync（fake-async
    // 区无法投递 isolate 消息）。
    late final InstalledExtension ext;
    await tester.runAsync(() async {
      ext = await store.importScript('''
var config = { id: "com.demo.big", name: "大分类", version: "1", type: "book",
  categories: [{ id: "all", title: "全部" }],
  filters: [{ id: "sort", title: "排序", type: "select",
    options: [{ id: "a", title: "综合" }] }] };
async function search(k, p) { return []; }
async function explore(c, f, p) { return []; }
async function getChapters(i) { return []; }
async function getContent(c, i) { return ""; }
''');
    });
    final categories = [
      for (var g = 0; g < 64; g++)
        for (var i = 0; i < 13; i++)
          (id: 'c$g-$i', label: '小说 · 分组$g · 分类$i', weight: 0.25, row: null),
    ];
    await tester.pumpWidget(
      RepaintBoundary(
        key: const ValueKey('shot99'),
        child: MaterialApp(
          theme: MoliTheme.light(),
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: ExtensionFilterSheet(
                store: store,
                extension: ext,
                categoryId: 'c0-0',
                fields: ExtensionPanelField.parseList(ext.config.filters),
                values: const {},
                categories: categories,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    final built = find
        .byWidgetPredicate(
          (w) =>
              w.key is ValueKey<String> &&
              (w.key! as ValueKey<String>).value.startsWith(
                'extension-filter-category-',
              ),
        )
        .evaluate()
        .length;
    // 832 个分类只建可见区几十个，不全表构建。
    expect(built, lessThan(120));
    expect(find.text('小说 · 分组0'), findsOneWidget);
    expect(find.text('分类0'), findsWidgets);
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot99')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      const outDir = '/home/hatch/workspace/your_files/screenshots';
      Directory(outDir).createSync(recursive: true);
      File('$outDir/batch99-filter-drawer-lazy.png')
          .writeAsBytesSync(bytes!.buffer.asUint8List());
    });
  });

  testWidgets('菜单抽屉多项只建可见行', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: Scaffold(
          body: MoliMenuSheet(
            title: '选择',
            items: [
              for (var i = 0; i < 200; i++)
                MoliMenuItem(label: '选项$i', onTap: () {}),
            ],
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('选项0'), findsOneWidget);
    expect(find.text('选项199'), findsNothing);
  });
}
