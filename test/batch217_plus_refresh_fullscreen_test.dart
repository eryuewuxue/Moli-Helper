// batch217：扩展+下拉刷新指示圈真转、刷新完成才收起、
// 同 HTML 强制重载；全屏 edge-to-edge 内容铺到状态栏下。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/browser/embedded_web_page.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/extensions/extension_screens.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';

void main() {
  test('分类所选标签每级显所选值、全级齐', () {
    final fields = ExtensionPanelField.parseList([
      {
        'id': 'type',
        'title': '类型',
        'type': 'select',
        'options': [
          {'id': 'short', 'title': '短剧'},
          {'id': 'comic', 'title': '漫剧'},
        ],
      },
      {
        'id': 'sort',
        'title': '排序',
        'type': 'select',
        'options': [
          {'id': 'hot', 'title': '最热'},
        ],
      },
      {
        'id': 'genre',
        'title': '题材',
        'type': 'dropdown',
        'options': [
          {'id': '', 'title': '全部题材'},
          {'id': 'rebirth', 'title': '重生'},
        ],
      },
    ]);
    expect(
      extensionCategoryPathLabel(
        path: '类型 · 热门',
        fields: fields,
        values: {'type': 'short', 'sort': 'hot'},
      ),
      '短剧·热门·最热·全部题材',
    );
  });

  test('下拉刷新脚本：触发后旋转动画、不定时自隐、完成回调收起', () {
    expect(embeddedPullRefreshScript, contains('moliPullSpin'));
    expect(embeddedPullRefreshScript, contains('moli-pull-spinning'));
    expect(embeddedPullRefreshScript, contains('__moliPullRefreshDone'));
    expect(embeddedPullRefreshScript, isNot(contains('setTimeout(hide')));
  });

  testWidgets('扩展+全屏内容顶到屏幕顶（状态栏下）', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    tester.view.padding = const FakeViewPadding(top: 94);
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    final store = ExtensionStore(repo);
    addTearDown(db.close);
    const script = '''
var config = { id: "t.plus217", name: "全屏测试", type: "aggregate", plus: true };
async function search(k,p){return []}
async function explore(c,f,p){return []}
async function getDetail(item){return item}
async function getChapters(item){return [{id:item.id,title:"正文"}]}
async function getContent(ch,item){return {url:"https://example.com/v.mp4"}}
async function getPlusPage(ctx){ return {title:"全屏测试", items:[{id:"1",title:"条目一",type:"video"}]} }
''';
    late InstalledExtension ext;
    await tester.runAsync(() async {
      ext = await store.importScript(script);
    });
    await tester.pumpWidget(
      RepaintBoundary(
        key: const ValueKey('shot217'),
        child: MaterialApp(
          theme: MoliTheme.light(),
          home: ExtensionPlusPage(store: store, extension: ext),
        ),
      ),
    );
    for (var i = 0; i < 30; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 60)),
      );
      await tester.pump(const Duration(milliseconds: 60));
      if (find.text('条目一').evaluate().isNotEmpty) break;
    }
    expect(find.text('条目一'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('extension-plus-fullscreen')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const ValueKey('floating-header')), findsNothing);
    final list = tester.widget<ListView>(find.byType(ListView));
    expect((list.padding! as EdgeInsets).top, 0, reason: '全屏不留状态栏白边');
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot217')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      await Directory('/home/hatch/workspace/your_files/screenshots')
          .create(recursive: true);
      await File(
        '/home/hatch/workspace/your_files/screenshots/batch217-plus-fullscreen-edge.png',
      ).writeAsBytes(data!.buffer.asUint8List());
    });
    // 侧滑先退全屏不变。
    await tester.binding.handlePopRoute();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const ValueKey('floating-header')), findsOneWidget);
  });
}
