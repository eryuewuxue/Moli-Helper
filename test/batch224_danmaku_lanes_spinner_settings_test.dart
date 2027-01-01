// batch224：
// 1 弹幕三行显示只有两行（浮点 2.999… floor 少一行），
//   五行一并核；
// 2 视频已加载还延迟转圈一两秒（锁存时序过严），
//   一轮干净信号即收圈不闪暂停，音频同理；
// 3 「扩展+设置」板块在其它设置页面里（不在设置主页），
//   开关在板块下面。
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
import 'package:moli_reader/features/library/settings_screen.dart';
import 'package:moli_reader/features/reader/danmaku_overlay.dart';
import 'package:moli_reader/features/reader/player_settings.dart';

void main() {
  test('三行/五行实际轨道数齐（全字号）', () {
    for (var font = 12.0; font <= 28.0; font += 0.5) {
      for (final (fraction, lanes) in [(0.25, 3), (1 / 3, 5)]) {
        final rect = danmakuAreaRect(
          screenSize: const Size(412, 915),
          viewPadding: const EdgeInsets.fromLTRB(0, 36, 0, 20),
          areaFraction: fraction,
          topReserve: danmakuTopMenuReserve,
          fontSize: font,
        );
        expect(
          danmakuMaxLanes(rect.height, font),
          lanes,
          reason: 'font=$font fraction=$fraction height=${rect.height}',
        );
      }
    }
    // 默认字号 16 三行档正是浮点坑：(79.2-12)/22.4=2.999…
    expect(danmakuMaxLanes(3 * 16 * 1.4 + 12, 16), 3);
    expect(danmakuMaxLanes(5 * 16 * 1.4 + 12, 16), 5);
    // 分配真能用到第三/第五行轨道。
    final items = [
      for (var i = 0; i < 8; i++)
        DanmakuItem(
          time: Duration(milliseconds: i * 100),
          text: '弹幕$i',
          mode: 'scroll',
          color: 0xFFFFFFFF,
        ),
    ];
    for (final lanes in [3, 5]) {
      final placed = allocateDanmakuLanes(
        items: items,
        posMs: 1000,
        screenWidth: 412,
        maxLanes: lanes,
        widthOf: (_) => 200,
      );
      expect(placed.map((p) => p.lane).toSet(), {
        for (var i = 0; i < lanes; i++) i,
      });
    }
  });

  test('收圈一轮干净信号即锁存，不再多等两轮（源码）', () {
    final video = File('lib/features/reader/video_player_screen.dart')
        .readAsStringSync();
    // 首帧判定在锁存之前，同一轮就能收圈。
    expect(
      video.indexOf('final firstFrame =', video.indexOf('_startPoller')),
      lessThan(video.indexOf('batch224 收紧时序')),
    );
    expect(video, isNot(contains('_cleanPolls >= 2')));
    expect(video, contains('_lastPolledPositionMs = -1;'));
    final audio = File('lib/features/reader/audio_player_screen.dart')
        .readAsStringSync();
    expect(audio, contains('_cleanPolls >= 1'));
    expect(audio, isNot(contains('_cleanPolls >= 2')));
  });

  testWidgets('其它设置页扩展+设置板块，开关在下面可开保存；设置主页无', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = LibraryRepository(db);
    playerSettingsCache.value = const PlayerSettings();
    await tester.pumpWidget(
      RepaintBoundary(
        key: const ValueKey('shot224'),
        child: MaterialApp(
          theme: MoliTheme.light(),
          home: OtherSettingsPage(repository: repo),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('播放器设置'), findsOneWidget);
    final finder = find.byKey(const ValueKey('other-plus-default-fullscreen'));
    await tester.scrollUntilVisible(
      finder,
      200,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('扩展+设置'), findsOneWidget);
    expect(find.text('扩展+进入默认全屏'), findsOneWidget);
    // 板块标题在开关上面。
    expect(
      tester.getTopLeft(find.text('扩展+设置')).dy,
      lessThan(tester.getTopLeft(finder).dy),
    );
    expect(tester.widget<Switch>(finder).value, isFalse);
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot224')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      await Directory('/home/hatch/workspace/your_files/screenshots')
          .create(recursive: true);
      await File(
        '/home/hatch/workspace/your_files/screenshots/batch224-other-settings-plus.png',
      ).writeAsBytes(data!.buffer.asUint8List());
    });
    await tester.tap(finder);
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.widget<Switch>(finder).value, isTrue);
    final saved = await tester.runAsync(() => loadPlayerSettings(repo));
    expect(saved!.plusDefaultFullscreen, isTrue);

    // 设置主页没有这个板块。
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: SettingsScreen(repository: repo),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('扩展+设置'), findsNothing);
    expect(find.text('扩展+进入默认全屏'), findsNothing);
    expect(find.text('其它设置'), findsOneWidget);
  });
}
