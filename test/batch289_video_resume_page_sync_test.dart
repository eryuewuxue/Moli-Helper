// batch289：视频继续播放错集复现（真机路径）。
// 根因链：继续播放入口 initialChapter=null，PageController
// 初始页 0；_init 查目录/进度（本地库快于 250ms 入场转场）
// 后 _loadChapter 对仍是空目录 1 页的 PageView jumpToPage
// (进度集)，越界跳页触发框架 ballistic 弹簧回拉第 0 页；
// 转场期首进不 setState（batch242 门控），batch287 帧后
// 补跳仍在 1 页上执行同样被拉回；取址回来 _onVideoSize
// 未守卫 setState 提前扩页时弹簧带负速度重新定靶，落到
// 进度集上一集，onPageChanged 当用户切集改写 _chapter 并
// 落盘。batch287 测试用 home 无转场 + debugContent
// （firstLoad=false 走 setState 分支）绕开了这条路径。
import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/reader/video_player_screen.dart';
import 'package:moli_reader/widgets/moli_page_route.dart';

const _bookId = 'ext:demo:video289';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('带转场继续播放（无尺寸）：落进度集，不停第1页', (tester) async {
    await _runCase(tester, withSize: false);
  });

  testWidgets('带转场继续播放（带尺寸）：落进度集，不落上一集', (tester) async {
    await _runCase(tester, withSize: true);
  });
}

Future<void> _runCase(WidgetTester tester, {required bool withSize}) async {
  tester.view.physicalSize = const Size(412 * 2, 915 * 2);
  tester.view.devicePixelRatio = 2;
  addTearDown(tester.view.reset);
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    SystemChannels.platform,
    (call) async => null,
  );
  // 原生视频通道 mock：snapshot 立即回包，避免 poller
  // 3 秒超时 timer 假失败；play/pause 等直接成功。
  const videoChannel = MethodChannel('com.moli.reader/video');
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(videoChannel, (
    call,
  ) async {
    if (call.method == 'snapshot') {
      return <String, dynamic>{
        'positionMs': 30000,
        'durationMs': 120000,
        'playing': true,
        'completed': false,
        'prepared': true,
        'firstFrame': true,
        'buffering': false,
        'bufferedPercent': 100,
        'videoWidth': 720,
        'videoHeight': 1280,
        'currentUrl': 'https://cdn.x.com/ep3.mp4',
        'speed': 1.0,
      };
    }
    return null;
  });
  const platformViews = MethodChannel('flutter/platform_views');
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    platformViews,
    (call) async => switch (call.method) {
      'create' => 7,
      'resize' => <String, double>{'width': 412, 'height': 915},
      _ => null,
    },
  );
  addTearDown(() {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      null,
    );
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      platformViews,
      null,
    );
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      videoChannel,
      null,
    );
  });

  final db = AppDatabase(NativeDatabase.memory());
  final repo = LibraryRepository(db);
  addTearDown(db.close);
  late Book book;
  await tester.runAsync(() async {
    await db
        .into(db.books)
        .insert(
          BooksCompanion.insert(
            id: _bookId,
            title: '短剧',
            author: const Value(''),
            format: 'extension',
            fileName: _bookId,
            addedAt: 0,
            sourcePath: const Value(''),
            sourceBytes: const Value(0),
          ),
        );
    // 章节缓存 payload：不带 width/height 时扩页等转场
    // 落定、弹簧拉回第 0 页（分支 B）；带尺寸时旧代码
    // _onVideoSize 转场期 setState 提前扩页、弹簧带负
    // 速度落上一集（分支 A）。两分支都须落进度集。
    for (var i = 0; i < 4; i++) {
      final video = VideoContent(
        url: 'https://cdn.x.com/ep${i + 1}.mp4',
        format: 'mp4',
        width: withSize ? 720 : null,
        height: withSize ? 1280 : null,
        duration: const Duration(seconds: 120),
      );
      await db
          .into(db.chapters)
          .insert(
            ChaptersCompanion.insert(
              bookId: _bookId,
              idx: i,
              title: '第${i + 1}集',
              blocksJson: 'video:${jsonEncode(video.toCacheJson())}',
              locator: Value('ep${i + 1}'),
            ),
          );
    }
    await repo.saveProgress(
      bookId: _bookId,
      chapterIndex: 2,
      blockIndex: 0,
      charOffset: 30000,
      percent: 0.25,
      finished: false,
    );
    await repo.setSetting('video_progress_locator:$_bookId', 'ep3');
    // 目录内存缓存预热，模拟真机详情页已拉过目录。
    await repo.getChapterMetas(_bookId);
    book = (await repo.getBook(_bookId))!;
  });

  await tester.pumpWidget(
    MaterialApp(
      theme: MoliTheme.light(),
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: ElevatedButton(
              onPressed: () => Navigator.of(context).push(
                MoliPageRoute<void>(
                  builder: (_) => VideoPlayerScreen(
                    book: book,
                    repository: repo,
                    initialLandscape: false,
                  ),
                ),
              ),
              child: const Text('继续播放'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('继续播放'));
  // 16ms 步进穿过 250ms 转场，runAsync 让查库/取址
  // 在转场期内完成（真机时序）。
  for (var i = 0; i < 60; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump(const Duration(milliseconds: 16));
  }

  final pageView = tester.widget<PageView>(
    find.byKey(const ValueKey('video-page-view')),
  );
  expect(
    pageView.controller!.page!.round(),
    2,
    reason: '页码须落进度集第3集，落1=弹簧拉回上一集，落0=停第1页',
  );
  expect(find.text('第3集'), findsWidgets);

  // 退出后进度仍第 3 集，不被错集覆盖。
  Navigator.of(tester.element(find.byKey(const ValueKey('video-page-view'))))
      .pop();
  for (var i = 0; i < 40; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump(const Duration(milliseconds: 16));
  }
  final progress = await tester.runAsync(() => repo.getProgress(_bookId));
  expect(progress?.chapterIndex, 2, reason: '退出不得把进度改写成错集');
  expect(
    await tester.runAsync(
      () => repo.getSetting('video_progress_locator:$_bookId'),
    ),
    'ep3',
  );
  await tester.pump(const Duration(seconds: 6));
}
