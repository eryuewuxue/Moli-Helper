// batch188：播放器锁定竖屏下一集下方/横屏右侧；扩展+默认
// 开启（扩展右边设置左边）；根页切换新页立即不透明不露底色。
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
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/features/library/library_screen.dart';
import 'package:moli_reader/features/library/root_nav.dart';
import 'package:moli_reader/features/library/settings_screen.dart';
import 'package:moli_reader/features/reader/video_player_screen.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:provider/provider.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

Future<void> _shot(WidgetTester tester, String key, String name) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(ValueKey(key)),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    await Directory(_outDir).create(recursive: true);
    await File('$_outDir/$name').writeAsBytes(data!.buffer.asUint8List());
  });
}

void main() {
  late AppDatabase db;
  late LibraryRepository repo;
  late LibraryController controller;

  setUp(() {
    RootNav.setConfig(RootNavConfig.defaults);
    db = AppDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db);
    controller = LibraryController(
      repository: repo,
      importService: ImportService(repo),
    );
  });
  tearDown(() async {
    RootNav.setConfig(RootNavConfig.defaults);
    controller.dispose();
    await db.close();
  });

  test('扩展+默认开启，位置扩展右边设置左边，旧存量迁移', () {
    final d = RootNavConfig.defaults;
    expect(d.isVisible(RootTab.extensionsPlus), isTrue);
    expect(
      d.order.indexOf(RootTab.extensionsPlus),
      d.order.indexOf(RootTab.extensions) + 1,
    );
    expect(
      d.order.indexOf(RootTab.extensionsPlus),
      lessThan(d.order.indexOf(RootTab.settings)),
    );
    // 旧版存量（无扩展+）插到扩展右边并开启。
    final old = RootNavConfig.decode(
      '{"order":["mine","extensions","stats","settings"],"hidden":[]}',
    );
    expect(old.isVisible(RootTab.extensionsPlus), isTrue);
    expect(
      old.order.indexOf(RootTab.extensionsPlus),
      old.order.indexOf(RootTab.extensions) + 1,
    );
    // 旧版默认隐藏迁移为开启；v2 用户主动关原样保留。
    final legacyHidden = RootNavConfig.decode(
      '{"order":["mine","extensions","extensionsPlus","stats","settings"],'
      '"hidden":["extensionsPlus"]}',
    );
    expect(legacyHidden.isVisible(RootTab.extensionsPlus), isTrue);
    final userHidden = RootNavConfig.decode(
      d.setHidden(RootTab.extensionsPlus, true).encode(),
    );
    expect(userHidden.isVisible(RootTab.extensionsPlus), isFalse);
  });

  testWidgets('根页切换新页立即不透明，底栏扩展+在扩展与设置之间', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ChangeNotifierProvider<LibraryController>.value(
        value: controller,
        child: MaterialApp(
          theme: MoliTheme.light(),
          builder: (context, navigator) =>
              RepaintBoundary(key: const ValueKey('shot188'), child: navigator),
          home: const LibraryScreen(),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    double x(String label) => tester
        .getCenter(find.byKey(ValueKey('moli-bottom-bar-item-$label')))
        .dx;
    expect(x('扩展'), lessThan(x('扩展+')));
    expect(x('扩展+'), lessThan(x('设置')));
    await _shot(tester, 'shot188', 'batch188-extension-plus-default-on.png');

    await tester.tap(find.byKey(const ValueKey('moli-bottom-bar-item-设置')));
    await tester.pump();
    // 新页不淡入：第一帧就是不透明，不露底色闪屏。
    final opacities = tester
        .widgetList<AnimatedOpacity>(
          find.ancestor(
            of: find.byType(SettingsScreen),
            matching: find.byType(AnimatedOpacity),
          ),
        )
        .toList();
    expect(
      opacities.any(
        (o) => o.opacity == 1 && o.duration == MoliMotion.rootSwitchIn,
      ),
      isTrue,
    );
    expect(MoliMotion.rootSwitchIn, Duration.zero);
    await tester.pump(const Duration(milliseconds: 800));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  Future<void> pumpVideo(WidgetTester tester, {required bool landscape}) async {
    tester.view.physicalSize = landscape
        ? const Size(915 * 2, 412 * 2)
        : const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    const book = Book(
      id: 'video188',
      title: '根本没有这种副本',
      author: '导演甲',
      format: 'extension',
      fileName: 'video188',
      totalWords: 0,
      addedAt: 0,
      sourcePath: '',
      sourceBytes: 0,
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: RepaintBoundary(
          key: const ValueKey('shot188v'),
          child: VideoPlayerScreen(
            book: book,
            repository: repo,
            initialLandscape: landscape,
            debugContent: parseVideoContent({
              'url': 'https://cdn.x.com/ep75.mp4',
              'width': 1920,
              'height': 1080,
              'duration': 98,
            }),
            debugMetas: const [
              ChapterMeta(
                index: 0,
                title: '第75集',
                wordCount: 0,
                locator: 'e75',
              ),
              ChapterMeta(
                index: 1,
                title: '第76集',
                wordCount: 0,
                locator: 'e76',
              ),
            ],
          ),
        ),
      ),
    );
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  testWidgets('竖屏锁定在下一集正下方，不与上一集重叠', (tester) async {
    await pumpVideo(tester, landscape: false);
    final lock = tester.getRect(find.byKey(const ValueKey('video-lock')));
    final next = tester.getRect(find.byTooltip('下一集'));
    final prev = tester.getRect(find.byTooltip('上一集'));
    expect(lock.center.dx, closeTo(next.center.dx, 1));
    expect(lock.top, greaterThan(next.bottom));
    expect(lock.overlaps(prev), isFalse);
    await _shot(tester, 'shot188v', 'batch188-video-lock-portrait.png');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('横屏锁定改到右侧居中', (tester) async {
    await pumpVideo(tester, landscape: true);
    final lock = tester.getRect(find.byKey(const ValueKey('video-lock')));
    expect(lock.center.dx, greaterThan(915 - 80));
    expect(lock.center.dy, closeTo(412 / 2, 1));
    await _shot(tester, 'shot188v', 'batch188-video-lock-landscape.png');
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
