// batch101：发现分类权重一行一个真机问题回归。
// 根因：带筛选的扩展点分类走 ExtensionFilterSheet，旧版分类
// 记录只传 id+整条长路径标签、不传 weight，Wrap 里长标签
// 一行只能放一个；无筛选走分类抽屉则已多列。batch99 给筛选
// 抽屉补 weight 分行，本批再修组末落单行撑满整行，并用真实
// 导入解析链路（config → leaves → 筛选抽屉）锁定四个一行。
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
  test('权重解析：weight 数字/字符串、flexBasisPercent 都认', () {
    final group = ExtensionCategory.fromJson({
      'id': 'g',
      'title': '分组',
      'children': [
        {'id': 'a', 'title': '甲', 'weight': 0.25},
        {'id': 'b', 'title': '乙', 'weight': '0.25'},
        {'id': 'c', 'title': '丙', 'flexBasisPercent': 0.25},
        {'id': 'd', 'title': '丁'},
      ],
    });
    expect(
      [for (final l in group.leaves) l.category.weight],
      [0.25, 0.25, 0.25, null],
    );
  });

  testWidgets('带筛选扩展发现分类 weight 0.25 四个一行、落单不撑满', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final store = ExtensionStore(LibraryRepository(db));
    // 光遇形状：分组 children 全 weight 0.25 + 全局 filters，
    // 点分类必走筛选抽屉（真机一行一个的那条路径）。
    final children = [
      for (var i = 0; i < 13; i++) '{ id: "c$i", title: "分类$i", weight: 0.25 }',
    ].join(',');
    // importScript 走 QuickJS worker isolate，须在 runAsync
    // 真时钟区跑，否则假时钟区挂起超时（batch109 同写法）。
    late final InstalledExtension ext;
    await tester.runAsync(() async {
      ext = await store.importScript('''
var config = { id: "com.demo.weight", name: "权重分类", version: "1",
  type: "book",
  categories: [{ id: "g0", title: "小说 排行榜", children: [$children] }],
  filters: [{ id: "频道", title: "频道", type: "select", row: "f1",
    weight: 0.4, default: "男频",
    options: [{ id: "男频", title: "男频" }, { id: "女频", title: "女频" }] }] };
async function search(k, p) { return []; }
async function explore(c, f, p) { return []; }
async function getChapters(i) { return []; }
async function getContent(c, i) { return ""; }
''');
    });
    final leaves = [for (final g in ext.config.categories) ...g.leaves];
    expect(leaves.length, 13);
    expect(leaves.every((l) => l.category.weight == 0.25), isTrue);
    await tester.pumpWidget(
      RepaintBoundary(
        key: const ValueKey('shot101'),
        child: MaterialApp(
          theme: MoliTheme.light(),
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: ExtensionFilterSheet(
                store: store,
                extension: ext,
                categoryId: leaves.first.category.id,
                fields: ExtensionPanelField.parseList(ext.config.filters),
                values: const {},
                // 与 _openCategoryPanel 完全相同的传参形状。
                categories: [
                  for (final leaf in leaves)
                    (
                      id: leaf.category.id,
                      label: leaf.path,
                      weight: leaf.category.weight,
                      row: leaf.category.row,
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    Rect chipRect(int i) =>
        tester.getRect(find.byKey(ValueKey('extension-filter-category-c$i')));
    // 前四个同一行、第五个换行——不再一行一个。
    final y0 = chipRect(0).top;
    for (var i = 1; i < 4; i++) {
      expect(chipRect(i).top, y0, reason: '分类$i 应与分类0 同行');
      expect(chipRect(i).left, greaterThan(chipRect(i - 1).left));
    }
    expect(chipRect(4).top, greaterThan(y0));
    // 组末落单的第 13 个保持四分之一列宽，不撑满整行。
    expect(chipRect(12).width, closeTo(chipRect(0).width, 2));
    expect(chipRect(12).width, lessThan(412 * 0.4));
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot101')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      const outDir = '/home/hatch/workspace/your_files/screenshots';
      Directory(outDir).createSync(recursive: true);
      File('$outDir/batch101-discover-weight-rows.png')
          .writeAsBytesSync(bytes!.buffer.asUint8List());
    });
  });
}
