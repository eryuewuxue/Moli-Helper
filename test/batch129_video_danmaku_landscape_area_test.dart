// Batch129: 横屏弹幕呼出菜单不下移、区域比例为整屏可用
// 高度的真实比例。旧实现 top=padding.top+64 且比例乘扣掉
// 顶/底控件后的剩余高度：菜单呼出状态栏出现使 padding.top
// 变化整片弹幕下移，横屏「半屏」实际约 28% 屏高。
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
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/reader/danmaku_overlay.dart';
import 'package:moli_reader/features/reader/video_player_screen.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 60)),
    );
    await tester.pump(const Duration(milliseconds: 60));
  }
}

void main() {
  test('区域比例按整屏可用高度算，左右避刘海', () {
    const size = Size(915, 412); // 横屏
    const viewPadding = EdgeInsets.fromLTRB(32, 24, 32, 20);
    // 可用高度 412-24-20=368。前两档 batch223 改固定
    // 条数：三条高 3*16*1.4+12，五条高 5*16*1.4+12。
    expect(
      danmakuAreaRect(
        screenSize: size,
        viewPadding: viewPadding,
        areaFraction: 0.25,
      ),
      const Rect.fromLTWH(32, 24, 851, 3 * 16 * 1.4 + 12),
    );
    expect(
      danmakuAreaRect(
        screenSize: size,
        viewPadding: viewPadding,
        areaFraction: 1 / 3,
      ).height,
      closeTo(5 * 16 * 1.4 + 12, 0.001),
    );
    expect(
      danmakuAreaRect(
        screenSize: size,
        viewPadding: viewPadding,
        areaFraction: 0.5,
      ).height,
      184,
    );
    final full = danmakuAreaRect(
      screenSize: size,
      viewPadding: viewPadding,
      areaFraction: 1,
    );
    expect(full.height, 368);
    expect(full.bottom, 412 - 20); // 全屏到手势条上方为止
    // 比例越界钳制，不溢出屏幕。
    expect(
      danmakuAreaRect(
        screenSize: size,
        viewPadding: viewPadding,
        areaFraction: 2,
      ),
      full,
    );
  });

  testWidgets('横屏菜单/系统栏显隐（padding 变化）弹幕区域不动', (tester) async {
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
    const book = Book(
      id: 'video129',
      title: '横屏弹幕测试',
      author: '导演甲',
      format: 'extension',
      fileName: 'video129',
      totalWords: 0,
      addedAt: 0,
      sourcePath: '',
      sourceBytes: 0,
    );
    const viewPadding = EdgeInsets.fromLTRB(32, 24, 32, 20);
    Widget app(EdgeInsets padding) => RepaintBoundary(
      key: const ValueKey('shot129'),
      child: MaterialApp(
        theme: MoliTheme.light(),
        home: MediaQuery(
          data: MediaQueryData(
            size: const Size(915, 412),
            padding: padding,
            viewPadding: viewPadding,
          ),
          child: VideoPlayerScreen(
            book: book,
            repository: repo,
            initialChapter: 0,
            initialLandscape: true,
            initialOffsetMs: 3000,
            debugMetas: const [
              ChapterMeta(index: 0, title: '第1集', wordCount: 0, locator: 'ep1'),
            ],
            debugContent: VideoContent(
              url: 'https://example.com/v.mp4',
              width: 1280,
              height: 720,
              duration: const Duration(minutes: 20),
              danmaku: [
                for (var i = 0; i < 24; i++)
                  DanmakuItem(
                    time: Duration(milliseconds: 400 + i * 110),
                    text: '横屏弹幕第${i + 1}条',
                  ),
                const DanmakuItem(
                  time: Duration(seconds: 2),
                  text: '顶部固定弹幕',
                  mode: 'top',
                ),
                const DanmakuItem(
                  time: Duration(seconds: 2),
                  text: '底部固定弹幕',
                  mode: 'bottom',
                ),
              ],
            ),
          ),
        ),
      ),
    );

    // 菜单隐藏态：状态栏隐藏，padding.top=0。
    await tester.pumpWidget(app(const EdgeInsets.only(bottom: 20)));
    await _settle(tester);
    final hidden = tester.getRect(
      find.byKey(const ValueKey('video-danmaku-area')),
    );
    // 半屏 = 可用高度 368 的一半，从物理安全区顶部起。
    expect(hidden, const Rect.fromLTWH(32, 24, 851, 184));

    // 呼出菜单态：状态栏出现，padding.top 变为 36。
    await tester.pumpWidget(app(const EdgeInsets.fromLTRB(32, 36, 32, 20)));
    await _settle(tester);
    final shown = tester.getRect(
      find.byKey(const ValueKey('video-danmaku-area')),
    );
    expect(shown, hidden, reason: '呼出菜单弹幕不得下移');

    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot129')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      final png = data!.buffer.asUint8List();
      await Directory(_outDir).create(recursive: true);
      await File('$_outDir/batch129-video-danmaku-landscape-area.png')
          .writeAsBytes(png);
      expect(png.length, greaterThan(1000));
    });
  });
}
