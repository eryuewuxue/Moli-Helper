// batch235：分类/筛选抽屉标签一个一行、名字截断。
// 根因：分类没写 weight 时按标题长短自动 4/3/2 列且 flex
// 缺省 0.25，选项/分类同 row 写 weight:1 时被当容量 1
// 逐个换行；标签固定高 + 单行省略号，长名看不全。
// 修复：统一分行——没写 row/weight 默认两个一行、落单占满，
// 同 row 按 weight 分宽（weight>=1 相对比例），分数 weight
// 按容量换行；标签长名完整换行、自适应高度不省略。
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
import 'package:moli_reader/features/extensions/extension_panels.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('统一分行：默认两列落单、row 分宽、分数容量', () {
    List<ExtensionTagLayout> items(List<(String?, double?)> raw) => [
      for (final (row, weight) in raw) (row: row, weight: weight),
    ];
    // 没写 row/weight：两个一行，落单自成一行（渲染占满）。
    expect(
      extensionTagRowIndexes(
        items([
          (null, null),
          (null, null),
          (null, null),
          (null, null),
          (null, null),
        ]),
      ),
      [
        [0, 1],
        [2, 3],
        [4],
      ],
    );
    expect(extensionTagPlaceholderFlexes(items([(null, null)])), isEmpty);
    // 同 row weight:1 是相对比例：一行三等分，不再一个一行。
    expect(extensionTagRowIndexes(items([('r', 1), ('r', 1), ('r', 1)])), [
      [0, 1, 2],
    ]);
    // 同 row weight 2:1 分宽。
    expect(extensionTagRowIndexes(items([('r', 2), ('r', 1)])), [
      [0, 1],
    ]);
    // 分数 weight 按容量换行：同 row 0.25 四个一行。
    expect(
      extensionTagRowIndexes(items([for (var i = 0; i < 5; i++) ('r', 0.25)])),
      [
        [0, 1, 2, 3],
        [4],
      ],
    );
    // 只写分数 weight 没写 row 同样按容量：0.5 两个一行，
    // 落单占位保持半宽不撑满。
    expect(
      extensionTagRowIndexes(items([(null, 0.5), (null, 0.5), (null, 0.5)])),
      [
        [0, 1],
        [2],
      ],
    );
    expect(extensionTagPlaceholderFlexes(items([(null, 0.5)])), [50]);
    expect(extensionTagPlaceholderFlexes(items([(null, 0.25)])), [25, 25, 25]);
    // 只写 weight>=1 没写 row：声明整行宽，独占一行。
    expect(extensionTagRowIndexes(items([(null, 1), (null, 1)])), [
      [0],
      [1],
    ]);
  });

  testWidgets('筛选抽屉：分类与选项默认两个一行、长名换行不截断', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final store = ExtensionStore(LibraryRepository(db));
    late final InstalledExtension ext;
    await tester.runAsync(() async {
      ext = await store.importScript('''
var config = { id: "com.demo.filter235", name: "筛选两列", version: "1",
  type: "book" };
async function search(k, p) { return []; }
async function explore(c, f, p) { return []; }
async function getChapters(i) { return []; }
async function getContent(c, i) { return ""; }
''');
    });

    const longCat = '都市异能重生逆袭爽文长篇连载';
    final categories = <ExtensionFilterCategory>[
      (id: 'c0', label: '题材 · $longCat', weight: null, row: null),
      (id: 'c1', label: '题材 · 玄幻修仙问道长生不老传说', weight: null, row: null),
      (id: 'c2', label: '题材 · 科幻末世废土求生进化之路', weight: null, row: null),
      (id: 'c3', label: '题材 · 历史架空王朝争霸天下', weight: null, row: null),
      (id: 'c4', label: '题材 · 落单分类占满整行完整显示', weight: null, row: null),
    ];
    final fields = ExtensionPanelField.parseList([
      {
        'id': 'genre',
        'title': '题材筛选',
        'type': 'select',
        'options': [
          {'id': 'g0', 'title': '都市异能重生逆袭爽文长篇'},
          {'id': 'g1', 'title': '玄幻修仙问道长生不老传说'},
          {'id': 'g2', 'title': '落单选项占满整行完整显示不截断'},
        ],
      },
      {
        'id': 'sort',
        'title': '排序方式',
        'type': 'select',
        'options': [
          {'id': 's0', 'title': '综合排序', 'row': 'sort', 'weight': 1},
          {'id': 's1', 'title': '最新更新', 'row': 'sort', 'weight': 1},
          {'id': 's2', 'title': '最多收藏', 'row': 'sort', 'weight': 1},
        ],
      },
    ]);

    await tester.pumpWidget(
      RepaintBoundary(
        key: const ValueKey('shot235-filter'),
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: MoliTheme.light(),
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: ExtensionFilterSheet(
                store: store,
                extension: ext,
                categoryId: 'c0',
                fields: fields,
                values: const {},
                categories: categories,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);

    Rect cat(int i) =>
        tester.getRect(find.byKey(ValueKey('extension-filter-category-c$i')));
    // 默认两个一行：c0/c1 同行，c2 换行；落单 c4 占满整行。
    expect(cat(1).top, cat(0).top);
    expect(cat(1).left, greaterThan(cat(0).left));
    expect(cat(2).top, greaterThan(cat(0).top));
    expect(cat(4).width, greaterThan(cat(0).width * 1.8));
    // 长名换行撑高（> 单行 40），Text 无省略号/行数上限。
    expect(cat(0).height, greaterThan(40));
    final longText = tester.widget<Text>(find.text(longCat));
    expect(longText.overflow, isNull);
    expect(longText.maxLines, isNull);

    Rect opt(String key) =>
        tester.getRect(find.byKey(ValueKey('extension-filter-$key')));
    // 选项默认两个一行、落单占满、长名换行撑高。
    expect(opt('genre-g1').top, opt('genre-g0').top);
    expect(opt('genre-g2').top, greaterThan(opt('genre-g0').top));
    expect(opt('genre-g2').width, greaterThan(opt('genre-g0').width * 1.8));
    expect(opt('genre-g0').height, greaterThan(36));
    // 同 row weight:1 三个一行，不再一个一行。
    expect(opt('sort-s1').top, opt('sort-s0').top);
    expect(opt('sort-s2').top, opt('sort-s0').top);
    expect(opt('sort-s2').left, greaterThan(opt('sort-s1').left));

    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot235-filter')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      const outDir = '/home/hatch/workspace/your_files/screenshots';
      Directory(outDir).createSync(recursive: true);
      File('$outDir/batch235-filter-two-per-row.png')
          .writeAsBytesSync(bytes!.buffer.asUint8List());
    });
  });

  testWidgets('面板网格：分数权重容量换行、按钮/下拉长名换行', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final fields = ExtensionPanelField.parseList([
      {
        'id': 'cat',
        'title': '分类',
        'type': 'select',
        'options': [
          for (var i = 0; i < 5; i++)
            {'id': 'q$i', 'title': '分类$i', 'row': 'cat', 'weight': 0.25},
        ],
      },
      {
        'id': 'half',
        'title': '半宽',
        'type': 'select',
        'options': [
          {'id': 'h0', 'title': '甲', 'weight': '0.5'},
          {'id': 'h1', 'title': '乙', 'weight': 0.5},
          {'id': 'h2', 'title': '丙', 'weight': 0.5},
        ],
      },
      {
        'id': 'go',
        'title': '这是一个很长很长的按钮名字完整换行显示',
        'type': 'button',
        'row': 'act',
        'weight': 2,
      },
      {
        'id': 'back',
        'title': '返回',
        'type': 'button',
        'row': 'act',
        'weight': 1,
      },
      {
        'id': 'pick',
        'title': '选择频道',
        'type': 'dropdown',
        'options': [
          {'id': 'a', 'title': '这是一个很长很长的下拉当前值完整换行显示不截断'},
        ],
      },
    ]);
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: MoliTheme.light(),
        home: Scaffold(
          body: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: ExtensionPanelGrid(
              fields: fields,
              values: const {'pick': 'a'},
              keyPrefix: 'extension-filter',
              onValueChanged: (_, _) {},
              onButton: (_) {},
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);

    Rect opt(String key) =>
        tester.getRect(find.byKey(ValueKey('extension-filter-$key')));
    // 0.25 四个一行，第五个换行且保持四分之一列宽。
    for (var i = 1; i < 4; i++) {
      expect(opt('cat-q$i').top, opt('cat-q0').top);
    }
    expect(opt('cat-q4').top, greaterThan(opt('cat-q0').top));
    expect(opt('cat-q4').width, closeTo(opt('cat-q0').width, 2));
    // 只写 weight 0.5（含字符串写法）两个一行，落单保持半宽。
    expect(opt('half-h1').top, opt('half-h0').top);
    expect(opt('half-h2').top, greaterThan(opt('half-h0').top));
    expect(opt('half-h2').width, closeTo(opt('half-h0').width, 2));
    // 同 row 按钮 2:1 分宽，长名换行撑高不截断。
    expect(opt('button-back').top, opt('button-go').top);
    expect(opt('button-go').width / opt('button-back').width, closeTo(2, 0.1));
    expect(opt('button-go').height, greaterThan(56));
    // 下拉当前长值换行撑高。
    expect(opt('dropdown-pick').height, greaterThan(56));
  });
}
