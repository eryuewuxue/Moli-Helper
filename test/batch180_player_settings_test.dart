// batch180：其它设置 · 播放器设置（默认竖屏、长按 2.0×、
// 抽屉滚轮选择、双击暂停/快退快进、自填秒数）。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/backup.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/reader/player_settings.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

void main() {
  late AppDatabase db;
  late LibraryRepository repo;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db);
    playerSettingsCache.value = const PlayerSettings();
  });
  tearDown(() => db.close());

  test('默认竖屏/2.0×/双击暂停/10秒，往返与容错', () async {
    final defaults = await loadPlayerSettings(repo);
    expect(defaults.defaultLandscape, isFalse);
    expect(defaults.longPressSpeed, 2.0);
    expect(defaults.doubleTapAction, DoubleTapAction.pause);
    expect(defaults.doubleTapSeekSeconds, 10);
    expect(defaults.imageCacheMaxMb, 50);
    expect(defaults.forwardPrecache, 1);
    expect(defaults.backwardPrecache, 1);

    const custom = PlayerSettings(
      defaultLandscape: true,
      longPressSpeed: 3.0,
      doubleTapAction: DoubleTapAction.seek,
      doubleTapSeekSeconds: 25,
      imageCacheMaxMb: 120,
      forwardPrecache: 0,
      backwardPrecache: 30,
    );
    await savePlayerSettings(repo, custom);
    final again = await loadPlayerSettings(repo);
    expect(again.defaultLandscape, isTrue);
    expect(again.longPressSpeed, 3.0);
    expect(again.doubleTapAction, DoubleTapAction.seek);
    expect(again.doubleTapSeekSeconds, 25);
    expect(again.imageCacheMaxMb, 120);
    expect(again.forwardPrecache, 0);
    expect(again.backwardPrecache, 30);
    expect(backupSettingsWhitelist, contains(playerSettingsKey));

    expect(PlayerSettings.decode('坏数据').longPressSpeed, 2.0);
    expect(
      PlayerSettings.decode('{"longPressSpeed":99,"seekSeconds":0}')
          .longPressSpeed,
      4.0,
    );
  });

  testWidgets('其它设置页 + 滚轮抽屉选横屏/长按速度/双击快进自填秒数', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: RepaintBoundary(
          key: const ValueKey('shot'),
          child: OtherSettingsPage(repository: repo),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('其它设置'), findsOneWidget);
    expect(find.text('播放器设置'), findsOneWidget);
    expect(find.text('竖屏'), findsOneWidget);
    expect(find.text('2.0×'), findsOneWidget);
    expect(find.text('暂停 / 播放'), findsOneWidget);
    expect(find.text('最大 50 MB'), findsOneWidget);
    expect(find.text('双击跳转秒数'), findsNothing);

    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      final dir = Directory(_outDir);
      await dir.create(recursive: true);
      await File('${dir.path}/batch180-other-player-settings.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });

    // 默认方向：滚轮抽屉滑到横屏确认。
    await tester.tap(find.byKey(const ValueKey('other-player-orientation')));
    await tester.pumpAndSettle();
    expect(find.text('默认方向'), findsWidgets);
    expect(find.byKey(const ValueKey('wheel-picker')), findsOneWidget);
    await tester.drag(
      find.byKey(const ValueKey('wheel-picker')),
      const Offset(0, -44),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('wheel-confirm')));
    await tester.pumpAndSettle();
    expect((await loadPlayerSettings(repo)).defaultLandscape, isTrue);
    expect(find.text('横屏'), findsOneWidget);

    // 长按速度：滚轮默认按钮回 2.0（先改到 3.0 再验默认）。
    await savePlayerSettings(
      repo,
      playerSettingsCache.value.copyWith(longPressSpeed: 3.0),
    );
    await tester.pumpWidget(
      RepaintBoundary(
        key: const ValueKey('shot'),
        child: MaterialApp(
          theme: MoliTheme.light(),
          home: OtherSettingsPage(
            key: const ValueKey('page2'),
            repository: repo,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('3.0×'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('other-player-long-press-speed')),
    );
    await tester.pumpAndSettle();
    expect(find.text('长按速度'), findsWidgets);
    // 滚轮截图（同用户截图的抽屉滚轮）。
    final sheetBoundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot')),
    );
    await tester.runAsync(() async {
      final image = await sheetBoundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await File('$_outDir/batch180-wheel-picker-sheet.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });
    await tester.tap(find.byKey(const ValueKey('wheel-default')));
    await tester.pumpAndSettle();
    expect((await loadPlayerSettings(repo)).longPressSpeed, 2.0);

    // 双击动作改快退/快进，出现自填秒数行并改 25 秒。
    await tester.tap(find.byKey(const ValueKey('other-player-double-tap')));
    await tester.pumpAndSettle();
    await tester.drag(
      find.byKey(const ValueKey('wheel-picker')),
      const Offset(0, -44),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('wheel-confirm')));
    await tester.pumpAndSettle();
    expect(
      (await loadPlayerSettings(repo)).doubleTapAction,
      DoubleTapAction.seek,
    );
    expect(find.text('双击跳转秒数'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('other-player-seek-seconds')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('seconds-input')), '25');
    await tester.tap(find.byKey(const ValueKey('seconds-confirm')));
    await tester.pumpAndSettle();
    expect((await loadPlayerSettings(repo)).doubleTapSeekSeconds, 25);
    expect(find.text('25 秒'), findsOneWidget);

    // 图片绘制缓存：滚轮每档 ±10，滑一档 50→60。
    await tester.tap(find.byKey(const ValueKey('other-image-cache')));
    await tester.pumpAndSettle();
    expect(find.text('图片绘制缓存'), findsWidgets);
    await tester.drag(
      find.byKey(const ValueKey('wheel-picker')),
      const Offset(0, -44),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('wheel-confirm')));
    await tester.pumpAndSettle();
    expect((await loadPlayerSettings(repo)).imageCacheMaxMb, 60);
    expect(find.text('最大 60 MB'), findsOneWidget);

    // 向前预缓存默认 1，滚轮滑到 0；向后滑到 2。
    expect(find.text('1'), findsNWidgets(2));
    expect(find.text('1 页'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('other-forward-precache')));
    await tester.pumpAndSettle();
    await tester.drag(
      find.byKey(const ValueKey('wheel-picker')),
      const Offset(0, 44),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('wheel-confirm')));
    await tester.pumpAndSettle();
    expect((await loadPlayerSettings(repo)).forwardPrecache, 0);
    await tester.tap(find.byKey(const ValueKey('other-backward-precache')));
    await tester.pumpAndSettle();
    await tester.drag(
      find.byKey(const ValueKey('wheel-picker')),
      const Offset(0, -44),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('wheel-confirm')));
    await tester.pumpAndSettle();
    expect((await loadPlayerSettings(repo)).backwardPrecache, 2);
  });
}
