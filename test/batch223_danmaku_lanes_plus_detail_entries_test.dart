// batch223：
// 1 弹幕四分之一档改显示三条、三分之一档改显示五条
//   （固定条数规划），半屏/全屏形式不变仍按比例；
// 2 搜索页进入详情也要扩展+自己的，没有才默认；全部
//   入口（全部搜索/单扩展搜索/发现/详情内推荐/换源/
//   宝藏详情换源/容器更多功能）统一走同一路由。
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
import 'package:moli_reader/features/reader/danmaku_overlay.dart';
import 'package:moli_reader/features/reader/video_player_screen.dart'
    show videoButtonSpinning;
import 'package:provider/provider.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

String _script(String id, {required bool plus, required bool plusPage}) =>
    '''
var config = { id: "$id", name: "扩展$id", version: "1.0.0", type: "video"${plus ? ', plus: true' : ''} };
async function search(k, p) { return [{id: "item1", title: "搜索到的剧", type: "video"}]; }
async function explore(c, f, p) { return []; }
async function getDetail(item) { return item; }
async function getChapters(item) { return [{id: "c1", title: "第一集"}]; }
async function getContent(ch, item) { return {url: "https://example.com/v.mp4"}; }
${plusPage ? '''
async function getPlusPage(ctx) {
  if (ctx.action === "detail") {
    return { title: ctx.item.title,
      fields: [{id: "play", title: "扩展+自己的详情页", type: "button"}],
      items: [{id: "c1", title: "第一集", type: "video"}] };
  }
  return { title: "首页", items: [] };
}
''' : ''}
''';

const _item = ExtensionItem(id: 'item1', title: '搜索到的剧', type: 'video');

void main() {
  test('弹幕前两档固定三条/五条，半屏全屏仍按比例', () {
    const vp = EdgeInsets.fromLTRB(0, 36, 0, 20);
    Rect rect(double f, {double font = 16, Size size = const Size(412, 915)}) =>
        danmakuAreaRect(
          screenSize: size,
          viewPadding: vp,
          areaFraction: f,
          topReserve: danmakuTopMenuReserve,
          fontSize: font,
        );
    // 三条/五条：条数×行高(font*1.4)+上下边距 12。
    expect(rect(0.25).height, closeTo(3 * 16 * 1.4 + 12, 0.001));
    expect(rect(1 / 3).height, closeTo(5 * 16 * 1.4 + 12, 0.001));
    // 字号变大区域随行高变，正好容下该条数。
    expect(rect(0.25, font: 28).height, closeTo(3 * 28 * 1.4 + 12, 0.001));
    expect(rect(1 / 3, font: 12).height, closeTo(5 * 12 * 1.4 + 12, 0.001));
    // 横屏同样固定条数，不按屏高比例。
    const landVp = EdgeInsets.fromLTRB(32, 24, 32, 20);
    final land = danmakuAreaRect(
      screenSize: const Size(915, 412),
      viewPadding: landVp,
      areaFraction: 0.25,
    );
    expect(land.height, closeTo(3 * 16 * 1.4 + 12, 0.001));
    // 半屏/全屏形式不变：菜单下方可用高 793 的比例。
    expect(rect(0.5).height, closeTo(793 * 0.5, 0.001));
    expect(rect(1).height, 793);
    // 胶囊文案改三条/五条，存量值不变。
    final video = File('lib/features/reader/video_player_screen.dart')
        .readAsStringSync();
    expect(video, contains("('三行显示', 0.25)"));
    expect(video, contains("('五行显示', 1 / 3)"));
    expect(video, contains("('半屏显示', 0.5)"));
    expect(video, contains("('满屏显示', 1.0)"));
  });

  test('全部详情入口统一走扩展+自有页路由（源码清单）', () {
    final screens = File('lib/features/extensions/extension_screens.dart')
        .readAsStringSync();
    // 发现、单扩展搜索、详情内推荐、详情换源四处走统一入口。
    expect('openExtensionItemDetail('.allMatches(screens).length, 5);
    final shelfSearch = File('lib/features/library/shelf_search_screen.dart')
        .readAsStringSync();
    expect(shelfSearch, contains('openExtensionItemDetail('));
    expect(shelfSearch, isNot(contains('ExtensionDetailPage(')));
    final bookDetail = File('lib/features/library/book_detail_screen.dart')
        .readAsStringSync();
    expect(bookDetail, contains('ExtensionPlusPage('));
    final opener = File('lib/features/library/book_detail_opener.dart')
        .readAsStringSync();
    // 容器更多功能入口不再按入架状态分流。
    expect(opener, isNot(contains("onShelf && book.format == 'extension'")));
    // 剩下的直达默认详情都是已判无自有页的兜底：
    // 统一入口内、扩展+页无自有页、opener 解析为空。
    expect('ExtensionDetailPage('.allMatches(screens).length, 3);
  });

  test('播放器加载只转圈，稳定播放后才变暂停（视频/音频锁存）', () {
    bool spin({
      bool loading = false,
      bool buffering = false,
      bool firstFrame = true,
      bool playing = true,
      bool stable = false,
      bool userPaused = false,
    }) => videoButtonSpinning(
      loading: loading,
      buffering: buffering,
      firstFrameSeen: firstFrame,
      playing: playing,
      hasError: false,
      fallbackVisible: false,
      stablePlaying: stable,
      userPaused: userPaused,
    );
    // 首帧已出但未稳定：只转圈，不闪暂停。
    expect(spin(), isTrue);
    // 稳定播放后：暂停图标。
    expect(spin(stable: true), isFalse);
    // 稳定后中途缓冲：转圈；缓冲结束回暂停。
    expect(spin(stable: true, buffering: true), isTrue);
    // 用户主动暂停：播放图标，不被锁存挡成转圈。
    expect(spin(playing: false, userPaused: true), isFalse);
    final audio = File('lib/features/reader/audio_player_screen.dart')
        .readAsStringSync();
    expect(audio, contains('bool get buttonSpinning'));
    expect(audio, contains('_cleanPolls >= 1'));
  });

  test('扩展+加载圈同位置接力不往下跳（源码）', () {
    final screens = File('lib/features/extensions/extension_screens.dart')
        .readAsStringSync();
    expect(screens, contains('spinnerOffsetY: -contentTop / 2'));
    expect(
      screens,
      contains('if (_loading) const Center(child: MoliSpinner())'),
    );
    final embedded = File('lib/features/browser/embedded_web_page.dart')
        .readAsStringSync();
    expect(embedded, contains('Offset(0, widget.spinnerOffsetY)'));
  });

  group('统一入口实走', () {
    late AppDatabase db;
    late LibraryRepository repo;
    late ExtensionStore store;
    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      repo = LibraryRepository(db);
      store = ExtensionStore(repo);
    });
    tearDown(() => db.close());

    Future<void> pumpUntil(WidgetTester tester, Finder finder) async {
      for (var i = 0; i < 40; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump(const Duration(milliseconds: 100));
        if (finder.evaluate().isNotEmpty) return;
      }
    }

    Widget app(InstalledExtension ext) => Provider<ExtensionStore>.value(
      value: store,
      child: MaterialApp(
        theme: MoliTheme.light(),
        builder: (context, navigator) =>
            RepaintBoundary(key: const ValueKey('shot223'), child: navigator),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: FilledButton(
                key: const ValueKey('open'),
                onPressed: () => openExtensionItemDetail(
                  context,
                  store: store,
                  extension: ext,
                  item: _item,
                ),
                child: const Text('打开详情'),
              ),
            ),
          ),
        ),
      ),
    );

    testWidgets('扩展+有自有页：进自己的详情页（截图）', (tester) async {
      tester.view.physicalSize = const Size(412 * 2, 915 * 2);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      final ext = await tester.runAsync(
        () => store.importScript(
          _script('t223.plus', plus: true, plusPage: true),
        ),
      );
      await tester.pumpWidget(app(ext!));
      await tester.tap(find.byKey(const ValueKey('open')));
      await pumpUntil(tester, find.text('扩展+自己的详情页'));
      expect(find.byType(ExtensionPlusPage), findsOneWidget);
      expect(find.byType(ExtensionDetailPage), findsNothing);
      await tester.pump(const Duration(milliseconds: 300));
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(const ValueKey('shot223')),
      );
      await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 2);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        await Directory(_outDir).create(recursive: true);
        await File('$_outDir/batch223-plus-detail-entry.png')
            .writeAsBytes(bytes!.buffer.asUint8List());
      });
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('扩展+没设计页面：走默认详情', (tester) async {
      final ext = await tester.runAsync(
        () =>
            store.importScript(_script('t223.no', plus: true, plusPage: false)),
      );
      await tester.pumpWidget(app(ext!));
      await tester.tap(find.byKey(const ValueKey('open')));
      await pumpUntil(tester, find.byType(ExtensionDetailPage));
      expect(find.byType(ExtensionDetailPage), findsOneWidget);
      expect(find.byType(ExtensionPlusPage), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('普通扩展有 getPlusPage 不算扩展+：走默认详情', (tester) async {
      final ext = await tester.runAsync(
        () => store.importScript(
          _script('t223.normal', plus: false, plusPage: true),
        ),
      );
      await tester.pumpWidget(app(ext!));
      await tester.tap(find.byKey(const ValueKey('open')));
      await pumpUntil(tester, find.byType(ExtensionDetailPage));
      expect(find.byType(ExtensionDetailPage), findsOneWidget);
      expect(find.byType(ExtensionPlusPage), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 5));
    });
  });
}
