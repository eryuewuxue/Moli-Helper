// Batch91: 详情换源圆钮 / 扩展首页转场延后 / 视频上下滑保画面 /
// 横屏点按即时呼出菜单。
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
import 'package:moli_reader/features/library/book_detail_screen.dart';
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
  test('扩展首页延后加载 + 视频保画面/预建邻集/手动点按源码断言', () {
    final ext = File('lib/features/extensions/extension_screens.dart')
        .readAsStringSync();
    // 首页 _load 等转场（与详情同一根因修复）。
    final homeInit = ext.substring(
      ext.indexOf('class _ExtensionHomePageState'),
    );
    expect(homeInit, contains('await waitForRouteTransition(context)'));
    expect(homeInit, contains('unawaited(_load(reset: true))'));

    final video = File('lib/features/reader/video_player_screen.dart')
        .readAsStringSync();
    expect(video, contains('keepSurface'));
    expect(video, contains('if (!keepSurface) _content = null'));
    expect(video, contains('key: _surfaceViewKey'));
    expect(video, contains('allowImplicitScrolling: true'));
    expect(video, contains('_handleTapUp'));
    expect(video, isNot(contains('onDoubleTapDown')));
    expect(video, contains('cacheWidth: 720'));
    expect(video, contains("('三行显示', 0.25)"));
    expect(video, contains("('五行显示', 1 / 3)"));
    expect(video, contains("('半屏显示', 0.5)"));
    expect(video, contains("('满屏显示', 1.0)"));
    expect(video, contains('video_danmaku_area'));
    // 双击暂停/播放，不再快进退。
    expect(video, contains('双击暂停/播放，不再快进退'));
    // 切屏回来不从头：后台停轮询防 0 覆盖、回来按记录重播。
    expect(video, contains('if (_backgrounded) return;'));
    expect(video, contains('_resumePosition = _position'));
    expect(video, contains("'autoplay': wasPlaying"));
    final audio = File('lib/features/reader/audio_player_screen.dart')
        .readAsStringSync();
    expect(audio, contains('_serviceLost'));
    expect(audio, contains('didChangeAppLifecycleState'));
    final comic = File('lib/features/reader/comic_reader_screen.dart')
        .readAsStringSync();
    expect(comic, contains('didChangeAppLifecycleState'));
    expect(comic, contains('_saveTimer?.cancel();\n      _saveProgress();'));
    final reader = File('lib/features/reader/reader_screen.dart')
        .readAsStringSync();
    expect(reader, contains('didChangeAppLifecycleState'));
    expect(reader, contains('_flushProgress();'));
  });

  testWidgets('详情换源圆钮在书架键正上方同尺寸可点', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    var tapped = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: RepaintBoundary(
          key: const ValueKey('shot91'),
          child: MoliBookDetailScaffold(
            cover: const ColoredBox(color: Colors.blueGrey),
            title: '红果短剧',
            author: '佚名',
            metaItems: const ['共 145 章'],
            sourceLine: '来源：红果短剧漫剧',
            busy: false,
            onShelf: false,
            shelfKey: const ValueKey('shelf91'),
            onShelfTap: () {},
            changeSourceKey: const ValueKey('change91'),
            onChangeSource: () => tapped++,
            tocKey: const ValueKey('toc91'),
            onToc: () {},
            readKey: const ValueKey('read91'),
            readLabel: '开始播放',
            onRead: () {},
            moreKey: const ValueKey('more91'),
            onMore: () {},
            children: const [],
          ),
        ),
      ),
    );
    await tester.pump();
    final change = tester.getRect(find.byKey(const ValueKey('change91')));
    final shelf = tester.getRect(find.byKey(const ValueKey('shelf91')));
    expect(change.width, 54);
    expect(change.height, 54);
    expect(change.left, shelf.left);
    expect(change.bottom, lessThan(shelf.top));
    expect(shelf.top - change.bottom, closeTo(10, 1));
    expect(find.byIcon(Icons.swap_horiz_rounded), findsOneWidget);

    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot91')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      final png = data!.buffer.asUint8List();
      await Directory(_outDir).create(recursive: true);
      await File('$_outDir/batch91-detail-change-source.png').writeAsBytes(png);
      expect(png.length, greaterThan(1000));
    });

    await tester.tap(find.byKey(const ValueKey('change91')));
    expect(tapped, 1);
  });

  testWidgets('横屏点按松手即切换菜单（不等双击超时）；上下滑切集保画面', (tester) async {
    tester.view.physicalSize = const Size(915 * 2, 412 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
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
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    addTearDown(db.close);
    const book = Book(
      id: 'video91',
      title: '红果短剧',
      author: '',
      format: 'extension',
      fileName: 'video91',
      totalWords: 0,
      addedAt: 0,
      sourcePath: '',
      sourceBytes: 0,
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: VideoPlayerScreen(
          book: book,
          repository: repo,
          initialLandscape: true,
          debugContent: parseVideoContent({
            'url': 'https://cdn.x.com/ep1.mp4',
            'width': 1280,
            'height': 720,
            'duration': 120,
          }),
          debugMetas: const [
            ChapterMeta(index: 0, title: '第1集', wordCount: 0, locator: 'ep1'),
            ChapterMeta(index: 1, title: '第2集', wordCount: 0, locator: 'ep2'),
          ],
        ),
      ),
    );
    await _settle(tester);
    double opacity() => tester
        .widget<AnimatedOpacity>(find.byKey(const ValueKey('video-controls')))
        .opacity;
    expect(opacity(), 1);
    // 先播放（暂停时菜单常显，点按不隐藏）。
    await tester.tap(find.byIcon(Icons.play_arrow));
    await _settle(tester);
    expect(opacity(), 1);
    // 点空处：只泵一帧（16ms）菜单目标已切换——旧 onTap 要等
    // 双击超时约 300ms 才回调。
    await tester.tapAt(const Offset(60, 206));
    await tester.pump(const Duration(milliseconds: 16));
    expect(opacity(), 0);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 400)),
    );
    await tester.tapAt(const Offset(60, 206));
    await tester.pump(const Duration(milliseconds: 16));
    expect(opacity(), 1);
    await tester.pump(const Duration(milliseconds: 400));

    // 双击判定用真实时钟，假泵不推进：真实等过双击窗口。
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 400)),
    );
    // 双击暂停（不再快进）：连点两下空处，播放图标变播放键，
    // 无快进提示。
    await tester.tapAt(const Offset(60, 206));
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tapAt(const Offset(60, 206));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byIcon(Icons.play_arrow), findsOneWidget);
    expect(find.textContaining('10秒'), findsNothing);
    // 恢复播放再测切集。
    await tester.tap(find.byIcon(Icons.play_arrow));
    await _settle(tester);

    // 弹幕区域四档可选。
    await tester.tap(find.byIcon(Icons.more_vert));
    await _settle(tester);
    await tester.tap(find.text('弹幕设置'));
    await _settle(tester);
    for (final label in ['三行显示', '五行显示', '半屏显示', '满屏显示']) {
      expect(find.text(label), findsOneWidget);
    }
    await tester.tap(find.text('半屏显示'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tapAt(const Offset(457, 40));
    await _settle(tester);

    // 上滑切第2集：画面不清空、无全屏加载光圈文字。
    await tester.dragFrom(const Offset(457, 300), const Offset(0, -400));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.textContaining('第2集'), findsWidgets);
    expect(find.byKey(const ValueKey('video-surface')), findsOneWidget);
    expect(find.text('加载中…'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('竖屏点按松手即切换菜单', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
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
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    addTearDown(db.close);
    const book = Book(
      id: 'video91p',
      title: '红果短剧',
      author: '',
      format: 'extension',
      fileName: 'video91p',
      totalWords: 0,
      addedAt: 0,
      sourcePath: '',
      sourceBytes: 0,
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: VideoPlayerScreen(
          book: book,
          repository: repo,
          debugContent: parseVideoContent({
            'url': 'https://cdn.x.com/ep1.mp4',
            'width': 720,
            'height': 1280,
            'duration': 120,
          }),
          debugMetas: const [
            ChapterMeta(index: 0, title: '第1集', wordCount: 0, locator: 'ep1'),
          ],
        ),
      ),
    );
    await _settle(tester);
    double opacity() => tester
        .widget<AnimatedOpacity>(find.byKey(const ValueKey('video-controls')))
        .opacity;
    await tester.tap(find.byIcon(Icons.play_arrow));
    await _settle(tester);
    expect(opacity(), 1);
    await tester.tapAt(const Offset(206, 300));
    await tester.pump(const Duration(milliseconds: 16));
    expect(opacity(), 0);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tapAt(const Offset(206, 300));
    await tester.pump(const Duration(milliseconds: 16));
    expect(opacity(), 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
