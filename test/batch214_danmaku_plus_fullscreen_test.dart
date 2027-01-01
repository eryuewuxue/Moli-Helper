// batch214：
// 2 竖屏弹幕避开顶部菜单（区域从菜单下方起重新规划），
//   四个区域胶囊等宽等高、两个一行；
// 3 横屏呼出菜单（padding 与 viewPadding 都变）弹幕区域
//   不下移、轨道不重排；
// 8 扩展+右上角改全屏钮，全屏隐藏顶部那一行，侧滑先退
//   全屏再退页；刷新钮删除，顶部下拉刷新网页/列表。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/browser/embedded_web_page.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/extensions/extension_screens.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/features/reader/danmaku_overlay.dart';
import 'package:moli_reader/features/reader/video_player_screen.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

Future<void> _settle(WidgetTester tester, [int rounds = 8]) async {
  for (var i = 0; i < rounds; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 60)),
    );
    await tester.pump(const Duration(milliseconds: 60));
  }
}

Future<void> _shot(WidgetTester tester, String name) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(const ValueKey('shot214')),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    final png = data!.buffer.asUint8List();
    await Directory(_outDir).create(recursive: true);
    await File('$_outDir/$name').writeAsBytes(png);
    expect(png.length, greaterThan(1000));
  });
}

List<DanmakuItem> _danmaku() => [
  for (var i = 0; i < 36; i++)
    DanmakuItem(
      time: Duration(milliseconds: 300 + i * 90),
      text: '弹幕第${i + 1}条飘过画面',
    ),
  const DanmakuItem(time: Duration(seconds: 2), text: '顶部固定', mode: 'top'),
  const DanmakuItem(time: Duration(seconds: 2), text: '底部固定', mode: 'bottom'),
];

Widget _videoApp({
  required LibraryRepository repo,
  required Size size,
  required EdgeInsets padding,
  required EdgeInsets viewPadding,
  required bool landscape,
}) {
  const book = Book(
    id: 'video214',
    title: '弹幕区域测试',
    author: '导演甲',
    format: 'extension',
    fileName: 'video214',
    totalWords: 0,
    addedAt: 0,
    sourcePath: '',
    sourceBytes: 0,
  );
  return RepaintBoundary(
    key: const ValueKey('shot214'),
    child: MaterialApp(
      theme: MoliTheme.light(),
      home: MediaQuery(
        data: MediaQueryData(
          size: size,
          padding: padding,
          viewPadding: viewPadding,
        ),
        child: VideoPlayerScreen(
          book: book,
          repository: repo,
          initialChapter: 0,
          initialLandscape: landscape,
          initialOffsetMs: 3000,
          debugMetas: const [
            ChapterMeta(index: 0, title: '第1集', wordCount: 0, locator: 'ep1'),
          ],
          debugContent: VideoContent(
            url: 'https://example.com/v.mp4',
            width: 1280,
            height: 720,
            duration: const Duration(minutes: 20),
            danmaku: _danmaku(),
          ),
        ),
      ),
    ),
  );
}

void main() {
  test('竖屏区域从顶部菜单下方起，比例按菜单下方可用高算', () {
    const size = Size(412, 915);
    const vp = EdgeInsets.fromLTRB(0, 36, 0, 20);
    // 菜单底 = 36+10+48=94，弹幕顶 102（再留 8 间隔）。
    final quarter = danmakuAreaRect(
      screenSize: size,
      viewPadding: vp,
      areaFraction: 0.25,
      topReserve: danmakuTopMenuReserve,
    );
    expect(quarter.top, 36 + danmakuTopMenuReserve);
    expect(quarter.top, greaterThan(36 + 10 + 48));
    // 菜单下方可用高 915-36-20-66=793。
    expect(quarter.height, closeTo(793 * 0.25, 0.001));
    final full = danmakuAreaRect(
      screenSize: size,
      viewPadding: vp,
      areaFraction: 1,
      topReserve: danmakuTopMenuReserve,
    );
    expect(full.height, 793);
    expect(full.bottom, 915 - 20);
    // 横屏预留 0 与 batch129 完全一致。
    expect(
      danmakuAreaRect(
        screenSize: const Size(915, 412),
        viewPadding: const EdgeInsets.fromLTRB(32, 24, 32, 20),
        areaFraction: 0.5,
      ),
      const Rect.fromLTWH(32, 24, 851, 184),
    );
  });

  test('稳定安全区只增不减：系统栏隐藏 viewPadding 变小不回缩', () {
    const shown = EdgeInsets.fromLTRB(32, 24, 32, 20);
    const hidden = EdgeInsets.fromLTRB(32, 0, 32, 20);
    expect(danmakuStableViewPadding(null, shown), shown);
    expect(danmakuStableViewPadding(shown, hidden), shown);
    expect(danmakuStableViewPadding(shown, shown), shown);
  });

  test('防叠分配不变：同轨不重叠、爆发延迟有上限、固定槽位不叠', () {
    final items = [
      for (var i = 0; i < 200; i++)
        DanmakuItem(
          time: Duration(milliseconds: i * 20),
          text: '爆发弹幕$i号长长长',
        ),
      for (var i = 0; i < 30; i++)
        DanmakuItem(
          time: const Duration(seconds: 1),
          text: '顶部$i',
          mode: 'top',
        ),
    ]..sort((a, b) => a.time.compareTo(b.time));
    double widthOf(DanmakuItem item) => item.text.length * 16.0;
    final placements = allocateDanmakuLanes(
      items: items,
      posMs: 10000,
      screenWidth: 851,
      maxLanes: 8,
      widthOf: widthOf,
    );
    final speed = 851 / danmakuScrollMs;
    final byLane = <int, List<DanmakuPlacement>>{};
    for (final p in placements.where((p) => p.item.mode == 'scroll')) {
      expect(
        p.startMs - p.item.time.inMilliseconds,
        lessThanOrEqualTo(danmakuMaxDelayMs),
      );
      byLane.putIfAbsent(p.lane, () => []).add(p);
    }
    for (final lane in byLane.values) {
      lane.sort((a, b) => a.startMs.compareTo(b.startMs));
      for (var i = 1; i < lane.length; i++) {
        final prev = lane[i - 1];
        // 前条尾部完全入场并留间隙后下一条才入场。
        final need =
            prev.startMs +
            ((widthOf(prev.item) + danmakuLaneGapPx) / speed).ceil();
        expect(lane[i].startMs, greaterThanOrEqualTo(need));
      }
    }
    final topSlots = placements
        .where((p) => p.item.mode == 'top')
        .map((p) => p.lane)
        .toList();
    expect(topSlots.toSet().length, topSlots.length);
    expect(topSlots.length, lessThanOrEqualTo(8));
  });

  test('视频按钮：首帧未出只转圈，首帧后才显暂停/播放', () {
    bool spin({
      bool loading = false,
      bool buffering = false,
      bool firstFrameSeen = true,
      bool playing = true,
      bool hasError = false,
      bool fallbackVisible = false,
    }) => videoButtonSpinning(
      loading: loading,
      buffering: buffering,
      firstFrameSeen: firstFrameSeen,
      playing: playing,
      hasError: hasError,
      fallbackVisible: fallbackVisible,
    );
    expect(spin(loading: true, firstFrameSeen: false), isTrue);
    // play 已下达、loading 已结束、首帧未出：不闪暂停钮。
    expect(spin(firstFrameSeen: false), isTrue);
    expect(spin(buffering: true), isTrue);
    // 首帧就绪真播放：显示暂停图标。
    expect(spin(), isFalse);
    // 用户已暂停（哪怕首帧未出）：显示播放图标。
    expect(spin(playing: false, firstFrameSeen: false), isFalse);
    expect(spin(hasError: true, loading: true), isFalse);
    expect(spin(fallbackVisible: true, loading: true), isFalse);
  });

  test('弹幕解析优化前后等价：XML/JSON/乱序/实体/缺字段', () {
    final xml = parseDanmaku(
      '<i>'
      '<d p="3.5,5,25,16711680,0,0,a,1">顶部&amp;红</d>'
      '<d p="1.25,4,25,255,0,0,a,2">底部&lt;蓝&gt;</d>'
      '<d p="2,1,25">无颜色</d>'
      '<d p="4">只有秒</d>'
      '<d p="">坏秒数</d>'
      '<d p="5,1,25,notnum,0,0,a,3">坏颜色</d>'
      '</i>',
    );
    expect(xml.map((e) => e.text), [
      '坏秒数',
      '底部<蓝>',
      '无颜色',
      '顶部&红',
      '只有秒',
      '坏颜色',
    ]);
    expect(xml[1].mode, 'bottom');
    expect(xml[1].color, 0xFF0000FF);
    expect(xml[1].time, const Duration(milliseconds: 1250));
    expect(xml[2].color, 0xFFFFFFFF);
    expect(xml[3].mode, 'top');
    expect(xml[3].color, 0xFFFF0000);
    expect(xml[4].mode, 'scroll');
    expect(xml[5].color, 0xFFFFFFFF);

    final json = parseDanmaku([
      {'time': 2, 'text': ' 乙 ', 'mode': 'TOP', 'color': '#00ff00'},
      {'timeMs': 1000, 'content': '甲', 'type': 4},
      {'time': '3.5', 'message': '丙', 'mode': 'bottom'},
      {'time': -1, 'text': '负时间钳零'},
      {'time': 9, 'text': '  '},
      '不是对象',
    ]);
    expect(json.map((e) => e.text), ['负时间钳零', '甲', '乙', '丙']);
    expect(json[1].mode, 'bottom');
    expect(json[2].mode, 'top');
    expect(json[2].color, 0xFF00FF00);
    expect(json[3].time, const Duration(milliseconds: 3500));
    expect(json[0].time, Duration.zero);

    // 上限 20000 不变。
    final capped = parseDanmaku([
      for (var i = 0; i < 20005; i++) {'time': i, 'text': '弹幕$i'},
    ]);
    expect(capped.length, 20000);
  });

  test('分配存宽度、缓存窗口内不重算（防叠结果不变）', () {
    final items = [
      for (var i = 0; i < 600; i++)
        DanmakuItem(
          time: Duration(milliseconds: i * 50),
          text: '缓存弹幕第$i条',
        ),
    ];
    double widthOf(DanmakuItem item) => item.text.length * 16.0;
    final cache = DanmakuPlacementCache();
    List<DanmakuPlacement> at(int posMs) => cache.placementsFor(
      items: items,
      posMs: posMs,
      screenWidth: 851,
      maxLanes: 7,
      fontSize: 16,
      opacity: 0.85,
      widthOf: widthOf,
    );
    final first = at(10000);
    expect(cache.computeCount, 1);
    for (final p in first.where((p) => p.item.mode == 'scroll')) {
      expect(p.width, widthOf(p.item));
    }
    // 窗口内（4s）逐帧查不重算，同一分配列表。
    for (var pos = 10016; pos < 10000 + danmakuLaneCacheHorizonMs; pos += 16) {
      expect(identical(at(pos), first), isTrue);
    }
    expect(cache.computeCount, 1);
    // 越过窗口重算一次；与逐帧分配在同刻的可见集合一致。
    final later = at(10000 + danmakuLaneCacheHorizonMs);
    expect(cache.computeCount, 2);
    final direct = allocateDanmakuLanes(
      items: items,
      posMs: 10000 + danmakuLaneCacheHorizonMs,
      screenWidth: 851,
      maxLanes: 7,
      widthOf: widthOf,
    );
    String keyOf(DanmakuPlacement p) => '${p.item.text}|${p.lane}|${p.startMs}';
    final directKeys = direct.map(keyOf).toSet();
    for (final p in later) {
      if (p.startMs <= 10000 + danmakuLaneCacheHorizonMs) {
        expect(directKeys, contains(keyOf(p)));
      }
    }
  });

  test('下拉刷新注入脚本契约：顶部判定/阈值/通道/幂等', () {
    expect(embeddedPullRefreshScript, contains('__moliPullRefresh'));
    expect(embeddedPullRefreshScript, contains('MoliPullRefresh'));
    expect(embeddedPullRefreshScript, contains('72'));
    expect(embeddedPullRefreshScript, contains('scrollTop'));
    expect(embeddedPullRefreshScript, contains('touchmove'));
  });

  testWidgets('竖屏弹幕在顶部菜单下方；区域胶囊等宽等高两个一行', (tester) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async => null,
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    addTearDown(db.close);
    await repo.setSetting('video_danmaku_area', '0.5');

    await tester.pumpWidget(
      _videoApp(
        repo: repo,
        size: const Size(412, 915),
        padding: const EdgeInsets.fromLTRB(0, 36, 0, 20),
        viewPadding: const EdgeInsets.fromLTRB(0, 36, 0, 20),
        landscape: false,
      ),
    );
    await _settle(tester);
    final area = tester.getRect(
      find.byKey(const ValueKey('video-danmaku-area')),
    );
    final back = tester.getRect(find.byTooltip('返回'));
    expect(area.top, greaterThanOrEqualTo(back.bottom + 8));
    expect(area.top, 36 + danmakuTopMenuReserve);
    // 半屏 = 菜单下方可用高 793 的一半。
    expect(area.height, closeTo(793 * 0.5, 0.5));
    await _shot(tester, 'batch214-video-portrait-danmaku.png');

    // 打开弹幕设置看区域胶囊。
    await tester.tap(find.byTooltip('更多功能'));
    await _settle(tester, 4);
    await tester.tap(find.text('弹幕设置'));
    await _settle(tester, 4);
    final rects = [
      for (final v in [0.25, 1 / 3, 0.5, 1.0])
        tester.getRect(find.byKey(ValueKey('danmaku-area-$v'))),
    ];
    for (final r in rects) {
      expect(r.width, closeTo(rects.first.width, 0.5));
      expect(r.height, closeTo(rects.first.height, 0.5));
    }
    // 两个一行：1、2 同行，3、4 同行且在下一行。
    expect(rects[0].top, rects[1].top);
    expect(rects[2].top, rects[3].top);
    expect(rects[2].top, greaterThan(rects[0].bottom));
    expect(rects[0].left, rects[2].left);
    expect(rects[1].left, rects[3].left);
    await _shot(tester, 'batch214-danmaku-area-capsules.png');
  });

  testWidgets('横屏呼出菜单 padding/viewPadding 都变弹幕不动', (tester) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async => null,
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    tester.view.physicalSize = const Size(915 * 2, 412 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    addTearDown(db.close);
    await repo.setSetting('video_danmaku_area', '0.5');
    const size = Size(915, 412);

    // 菜单呼出态（进页默认）：状态栏在，viewPadding.top=24。
    await tester.pumpWidget(
      _videoApp(
        repo: repo,
        size: size,
        padding: const EdgeInsets.fromLTRB(32, 24, 32, 20),
        viewPadding: const EdgeInsets.fromLTRB(32, 24, 32, 20),
        landscape: true,
      ),
    );
    await _settle(tester);
    final shown = tester.getRect(
      find.byKey(const ValueKey('video-danmaku-area')),
    );
    expect(shown, const Rect.fromLTWH(32, 24, 851, 184));
    await _shot(tester, 'batch214-video-landscape-danmaku-menu.png');

    // 菜单隐藏态：真机 Android 隐藏状态栏后 padding 与
    // viewPadding.top 一起变 0（batch129 只避了 padding）。
    await tester.pumpWidget(
      _videoApp(
        repo: repo,
        size: size,
        padding: const EdgeInsets.fromLTRB(32, 0, 32, 20),
        viewPadding: const EdgeInsets.fromLTRB(32, 0, 32, 20),
        landscape: true,
      ),
    );
    await _settle(tester);
    final hidden = tester.getRect(
      find.byKey(const ValueKey('video-danmaku-area')),
    );
    expect(hidden, shown, reason: '隐藏菜单弹幕不得上移');

    // 再呼出：仍是同一区域，轨道不重排。
    await tester.pumpWidget(
      _videoApp(
        repo: repo,
        size: size,
        padding: const EdgeInsets.fromLTRB(32, 24, 32, 20),
        viewPadding: const EdgeInsets.fromLTRB(32, 24, 32, 20),
        landscape: true,
      ),
    );
    await _settle(tester);
    expect(
      tester.getRect(find.byKey(const ValueKey('video-danmaku-area'))),
      shown,
      reason: '呼出菜单弹幕不得下移',
    );
  });

  testWidgets('扩展+全屏隐顶行、侧滑先退全屏再退页、下拉刷新', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    final store = ExtensionStore(repo);
    addTearDown(db.close);
    const script = '''
var config = { id: "t.plus214", name: "全屏测试", version: "1.0.0", type: "aggregate", plus: true };
var loads = 0;
async function search(k,p){return []}
async function explore(c,f,p){return []}
async function getDetail(item){return item}
async function getChapters(item){return [{id:item.id,title:"正文"}]}
async function getContent(ch,item){return {url:"https://example.com/v.mp4"}}
async function getPlusPage(ctx){ loads++; return {title:"全屏测试", items:[{id:"1",title:"条目第"+loads+"次",type:"video"}]} }
''';
    late InstalledExtension ext;
    await tester.runAsync(() async {
      ext = await store.importScript(script);
    });
    await tester.pumpWidget(
      RepaintBoundary(
        key: const ValueKey('shot214'),
        child: MaterialApp(
          theme: MoliTheme.light(),
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: FilledButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) =>
                          ExtensionPlusPage(store: store, extension: ext),
                    ),
                  ),
                  child: const Text('打开扩展+'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开扩展+'));
    for (var i = 0; i < 30; i++) {
      await _settle(tester, 2);
      if (find.textContaining('条目第').evaluate().isNotEmpty) break;
    }
    // 导入校验可能已调用过 getPlusPage，计数以实际为准，
    // 下拉刷新后应恰好 +1。
    int loadCount() {
      final text = tester.widget<Text>(find.textContaining('条目第')).data!;
      return int.parse(RegExp(r'第(\d+)次').firstMatch(text)!.group(1)!);
    }

    final before = loadCount();
    // 刷新按钮已删，右上角是全屏按钮。
    expect(find.byKey(const ValueKey('extension-plus-refresh')), findsNothing);
    expect(find.byIcon(Icons.refresh_rounded), findsNothing);
    final fullscreenBtn = find.byKey(
      const ValueKey('extension-plus-fullscreen'),
    );
    expect(fullscreenBtn, findsOneWidget);
    expect(find.byKey(const ValueKey('floating-header')), findsOneWidget);
    await _shot(tester, 'batch214-extension-plus.png');

    // 下拉刷新（声明式列表）：顶部往下拖触发重拉。
    await tester.drag(find.byType(ListView), const Offset(0, 320));
    for (var i = 0; i < 30; i++) {
      await _settle(tester, 2);
      if (find.text('条目第${before + 1}次').evaluate().isNotEmpty) break;
    }
    expect(find.text('条目第${before + 1}次'), findsOneWidget, reason: '下拉应刷新重拉');

    // 全屏：顶部那一行整行消失。
    await tester.tap(fullscreenBtn);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const ValueKey('floating-header')), findsNothing);
    expect(fullscreenBtn, findsNothing);
    expect(find.text('条目第${before + 1}次'), findsOneWidget);
    await _shot(tester, 'batch214-extension-plus-fullscreen.png');

    // 侧滑返回先退全屏，不退页。
    await tester.binding.handlePopRoute();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const ValueKey('floating-header')), findsOneWidget);
    expect(find.text('条目第${before + 1}次'), findsOneWidget);

    // 再侧滑才退页。
    await tester.binding.handlePopRoute();
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('打开扩展+'), findsOneWidget);
    expect(find.text('条目第${before + 1}次'), findsNothing);
  });
}
