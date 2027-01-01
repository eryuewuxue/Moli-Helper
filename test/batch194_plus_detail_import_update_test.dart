// batch194：导入显示扩展/扩展+；扩展+详情是扩展自己的网页
// （只有最终容器是软件的，moli://open 直达容器）；
// 检测更新 403 兜底解析；段评 html 原格式（扩展文件断言）。
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/browse_history.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/extensions/extension_screens.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/features/library/about_screen.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:provider/provider.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

void main() {
  test('moli://open 桥解析条目与章下标', () {
    final data = Uri.encodeComponent(
      jsonEncode({'id': '9', 'title': '测试视频', 'type': 'video'}),
    );
    final open = plusBridgeOpen(Uri.parse('moli://open?data=$data&chapter=2'));
    expect(open, isNotNull);
    expect(open!.item.id, '9');
    expect(open.chapter, 2);
    expect(plusBridgeOpen(Uri.parse('moli://item?data=$data')), isNull);
  });

  test('检测更新 403 兜底：Location 解析 tag', () {
    expect(
      releaseTagFromLocation(
        'https://github.com/eryuewuxue/Moli-Helper/releases/tag/v0.0.89',
      ),
      'v0.0.89',
    );
    expect(releaseTagFromLocation(null), isNull);
    expect(releaseTagFromLocation('https://example.com/'), isNull);
    final about = File('lib/features/library/about_screen.dart')
        .readAsStringSync();
    expect(about, contains('SystemProxy.findProxy'));
    expect(about, contains('_latestTagViaRedirect'));
  });

  test('导入显示扩展还是扩展+（确认框与结果行）', () {
    final screens = File('lib/features/extensions/extension_screens.dart')
        .readAsStringSync();
    expect(screens, contains("'导入扩展+？' : '导入扩展？'"));
    expect(screens, contains("类别：\${config.plus ? '扩展+' : '扩展'}"));
    expect(screens, contains("导入成功（\${"));
  });

  test('段评原格式与 one 详情网页（扩展文件）', () {
    final guangyu = File(
      '/home/hatch/workspace/your_files/extensions/guangyu-aggregate.js',
    ).readAsStringSync();
    expect(guangyu, contains('html: html'));
    expect(guangyu, contains('paragraphComments: paragraphComments'));
    final one = File(
      '/home/hatch/workspace/your_files/extensions/one-app-plus.js',
    ).readAsStringSync();
    expect(one, contains('plusDetailPage'));
    expect(one, contains('moli://open?data='));
    expect(one, contains('action === "detail"'));
  });

  testWidgets('扩展+条目进详情网页，不走软件详情', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    addTearDown(db.close);
    final store = ExtensionStore(repo);
    final controller = LibraryController(
      repository: repo,
      importService: ImportService(repo),
    );
    addTearDown(controller.dispose);
    const script = '''
var config = { id: "t.plusdetail", name: "增强站", version: "1.0.0", type: "aggregate", plus: true };
async function search(k,p){return []}
async function explore(c,f,p){return []}
async function getDetail(item){return item}
async function getChapters(item){return [{id:item.id,title:"正文"}]}
async function getContent(ch,item){return {url:"https://example.com/v.mp4"}}
async function getPlusPage(ctx){
  if (ctx.action === "detail") {
    return { title: ctx.item.title,
      fields: [{id:"start",title:"开始播放",type:"button"}],
      items: [{id:"d1",title:"详情原内容",type:"video",intro:"扩展自己的详情网页"}] };
  }
  return { title: "增强站", items: [{id:"1",title:"增强条目",type:"video"}] };
}
''';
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
          builder: (context, child) =>
              RepaintBoundary(key: const ValueKey('shot'), child: child),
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
    expect(find.text('增强条目'), findsOneWidget);
    await tester.tap(find.text('增强条目'));
    for (var i = 0; i < 30; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      if (find.text('详情原内容').evaluate().isNotEmpty) break;
    }
    // 详情网页内容出现，软件详情的加入书架不出现。
    expect(find.text('详情原内容'), findsOneWidget);
    expect(find.text('开始播放'), findsOneWidget);
    expect(find.text('加入书架'), findsNothing);
    final history = await tester.runAsync(
      () => BrowseHistoryStore(repo).list(),
    );
    expect(history!.map((e) => e.title), contains('增强条目'));
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      final dir = Directory(_outDir);
      await dir.create(recursive: true);
      await File('${dir.path}/batch194-plus-detail-webpage.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
  });
}
