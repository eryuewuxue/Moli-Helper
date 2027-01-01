// batch110：多分类筛选抽屉底部「重置/确定」被挡。
// 真机（光遇短剧分类）抽屉开到近满屏时，底部按钮下半截
// 被屏幕底边/手势条切掉。根因：筛选抽屉 SafeArea 默认
// top:true，把状态栏高度又算进卡片内部；滚动区高度按
// 屏高 85% 固定估算，没扣抽屉手柄、安全区与卡片边距，
// 内容总高超过卡片可用高，Column 溢出把按钮挤出卡片。
// 修复：SafeArea(top:false) + 按抽屉实际可用高
// （LayoutBuilder 约束）封顶滚动区，按钮永远完整可见。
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
import 'package:moli_reader/widgets/moli_sheet.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('多分类长列表：重置/确定完整落在安全区内', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    // 真机状态栏约 48dp、手势条约 24dp（物理像素 = dp * 2）。
    tester.view.padding = const FakeViewPadding(top: 96, bottom: 48);
    tester.view.viewPadding = const FakeViewPadding(top: 96, bottom: 48);
    addTearDown(tester.view.reset);

    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final store = ExtensionStore(LibraryRepository(db));
    // importScript 走 QuickJS worker isolate，须在 runAsync
    // 真时钟区跑，否则假时钟区挂起超时（batch109 同写法）。
    late final InstalledExtension ext;
    await tester.runAsync(() async {
      ext = await store.importScript('''
var config = { id: "com.demo.aggregate110", name: "光遇聚合", version: "1",
  type: "aggregate", sources: [{ id: "drama", name: "短剧", type: "video" }] };
async function search(k, p) { return []; }
async function explore(c, f, p) { return []; }
async function getChapters(i) { return []; }
async function getContent(c, i) { return ""; }
''');
    });

    // 光遇短剧形状：两组分组标题 + 每组大量 0.25 权重子分类。
    final categories = <ExtensionFilterCategory>[
      for (final group in ['短剧 排行榜', '短剧 情节'])
        for (var i = 0; i < 40; i++)
          (id: '$group-$i', label: '$group · 分类$i', weight: 0.25, row: null),
    ];

    late BuildContext pageContext;
    await tester.pumpWidget(
      RepaintBoundary(
        key: const ValueKey('shot110-filter'),
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: MoliTheme.light(),
          home: Scaffold(
            body: Builder(
              builder: (context) {
                pageContext = context;
                return const Center(child: Text('扩展页'));
              },
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    // ignore: unawaited_futures
    showMoliSheet<dynamic>(
      context: pageContext,
      builder: (_) => ExtensionFilterSheet(
        store: store,
        extension: ext,
        categoryId: categories.first.id,
        fields: const [],
        values: const {},
        categories: categories,
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    final apply = tester.getRect(
      find.byKey(const ValueKey('extension-filter-apply')),
    );
    final reset = tester.getRect(
      find.byKey(const ValueKey('extension-filter-reset')),
    );
    // 按钮整高可见：底边在手势条（915-24）之上、卡片边距内，
    // 且高度保持 50，不被卡片底边切掉下半截。
    expect(apply.height, closeTo(50, 0.5));
    expect(reset.height, closeTo(50, 0.5));
    expect(apply.bottom, lessThanOrEqualTo(915 - 24));
    expect(reset.bottom, lessThanOrEqualTo(915 - 24));
    expect(apply.top, greaterThan(0));

    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot110-filter')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      const outDir = '/home/hatch/workspace/your_files/screenshots';
      Directory(outDir).createSync(recursive: true);
      File('$outDir/batch110-filter-sheet-safe-area.png')
          .writeAsBytesSync(bytes!.buffer.asUint8List());
    });
  });
}
