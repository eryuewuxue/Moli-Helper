// batch222：扩展+全屏上下模糊带、非全屏只有下面一条；
// 其它设置·扩展+设置板块「扩展+进入默认全屏」开关默认关，开启进页即
// 全屏且返回直接退页（不先退全屏）。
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
import 'package:moli_reader/features/extensions/extension_screens.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/features/reader/player_settings.dart';

const _script = '''
var config = { id: "t.plus222", name: "全屏测试", type: "aggregate", plus: true };
async function search(k,p){return []}
async function explore(c,f,p){return []}
async function getDetail(item){return item}
async function getChapters(item){return [{id:item.id,title:"正文"}]}
async function getContent(ch,item){return {url:"https://example.com/v.mp4"}}
async function getPlusPage(ctx){ return {title:"全屏测试", items:[
  {id:"1",title:"条目一",type:"video",intro:"介绍一"},
  {id:"2",title:"条目二",type:"video",intro:"介绍二"},
  {id:"3",title:"条目三",type:"video",intro:"介绍三"},
  {id:"4",title:"条目四",type:"video",intro:"介绍四"},
  {id:"5",title:"条目五",type:"video",intro:"介绍五"},
  {id:"6",title:"条目六",type:"video",intro:"介绍六"},
  {id:"7",title:"条目七",type:"video",intro:"介绍七"},
  {id:"8",title:"条目八",type:"video",intro:"介绍八"}
]} }
''';

Future<void> _shot(WidgetTester tester, String key, String name) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(ValueKey(key)),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    await Directory('/home/hatch/workspace/your_files/screenshots')
        .create(recursive: true);
    await File('/home/hatch/workspace/your_files/screenshots/$name')
        .writeAsBytes(data!.buffer.asUint8List());
  });
}

void main() {
  late AppDatabase db;
  late LibraryRepository repo;
  late ExtensionStore store;
  late InstalledExtension ext;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db);
    store = ExtensionStore(repo);
    playerSettingsCache.value = const PlayerSettings();
  });
  tearDown(() => db.close());

  test('默认关，往返保存', () async {
    expect(const PlayerSettings().plusDefaultFullscreen, isFalse);
    expect(PlayerSettings.decode(null).plusDefaultFullscreen, isFalse);
    await savePlayerSettings(
      repo,
      const PlayerSettings(plusDefaultFullscreen: true),
    );
    final again = await loadPlayerSettings(repo);
    expect(again.plusDefaultFullscreen, isTrue);
  });

  Future<void> pumpPlus(WidgetTester tester, {bool detail = false}) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    tester.view.padding = const FakeViewPadding(top: 94);
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      ext = await store.importScript(_script);
    });
    await tester.pumpWidget(
      RepaintBoundary(
        key: const ValueKey('shot222'),
        child: MaterialApp(
          theme: MoliTheme.light(),
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: FilledButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => ExtensionPlusPage(
                        store: store,
                        extension: ext,
                        detailItem: detail
                            ? const ExtensionItem(
                                id: '1',
                                title: '条目一',
                                type: 'video',
                              )
                            : null,
                      ),
                    ),
                  ),
                  child: const Text('进扩展+'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('进扩展+'));
    for (var i = 0; i < 30; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 60)),
      );
      await tester.pump(const Duration(milliseconds: 60));
      if (find.text('条目一').evaluate().isNotEmpty) break;
    }
    expect(find.text('条目一'), findsOneWidget);
  }

  testWidgets('非全屏只有下面模糊带，全屏上下都有', (tester) async {
    await pumpPlus(tester);
    expect(find.byKey(const ValueKey('floating-header')), findsOneWidget);
    expect(find.byKey(const ValueKey('floating-top-band')), findsNothing);
    expect(find.byKey(const ValueKey('floating-bottom-band')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('extension-plus-fullscreen')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const ValueKey('floating-header')), findsNothing);
    expect(find.byKey(const ValueKey('floating-top-band')), findsOneWidget);
    expect(find.byKey(const ValueKey('floating-bottom-band')), findsOneWidget);
    await _shot(tester, 'shot222', 'batch222-plus-fullscreen-blur.png');

    // 手动全屏返回先退全屏（原行为不变）。
    await tester.binding.handlePopRoute();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const ValueKey('floating-header')), findsOneWidget);
    expect(find.byKey(const ValueKey('floating-top-band')), findsNothing);
  });

  testWidgets('默认全屏开启：进页即全屏，返回直接退页', (tester) async {
    playerSettingsCache.value = const PlayerSettings(
      plusDefaultFullscreen: true,
    );
    await pumpPlus(tester);
    expect(find.byKey(const ValueKey('floating-header')), findsNothing);
    expect(find.byKey(const ValueKey('floating-top-band')), findsOneWidget);
    expect(find.byKey(const ValueKey('floating-bottom-band')), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 600));
    // 直接退回上一页，不停在退出全屏态。
    expect(find.text('进扩展+'), findsOneWidget);
    expect(find.text('条目一'), findsNothing);
  });

  testWidgets('默认全屏开启：详情页（含宝藏入口同页）也默认全屏，返回直接退页', (tester) async {
    playerSettingsCache.value = const PlayerSettings(
      plusDefaultFullscreen: true,
    );
    await pumpPlus(tester, detail: true);
    expect(find.byKey(const ValueKey('floating-header')), findsNothing);
    expect(find.byKey(const ValueKey('floating-top-band')), findsOneWidget);
    expect(find.byKey(const ValueKey('floating-bottom-band')), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('进扩展+'), findsOneWidget);
  });

  testWidgets('其它设置·扩展+设置板块开关默认关，可开并保存', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      RepaintBoundary(
        key: const ValueKey('shot222s'),
        child: MaterialApp(
          theme: MoliTheme.light(),
          home: OtherSettingsPage(repository: repo),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    final finder = find.byKey(const ValueKey('other-plus-default-fullscreen'));
    await tester.scrollUntilVisible(
      finder,
      200,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('扩展+设置'), findsOneWidget);
    expect(find.text('扩展+进入默认全屏'), findsOneWidget);
    expect(tester.widget<Switch>(finder).value, isFalse);
    await _shot(tester, 'shot222s', 'batch222-other-settings.png');

    await tester.tap(finder);
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.widget<Switch>(finder).value, isTrue);
    expect(playerSettingsCache.value.plusDefaultFullscreen, isTrue);
    final saved = await tester.runAsync(() => loadPlayerSettings(repo));
    expect(saved!.plusDefaultFullscreen, isTrue);
  });
}
