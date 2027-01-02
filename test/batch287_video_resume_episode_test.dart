// batch287：视频重进继续播放错集复现与回归。
// batch281 只测了纯函数 videoResolveStartChapter，没测
// 真机链：进页解析、早期退出覆盖进度、入口传参绕过 locator、
// 重复 locator。以下按真机场景补齐。
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:drift/drift.dart' show Value;
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/reader/video_player_screen.dart';

ChapterMeta _meta(int i, String title, String locator) =>
    ChapterMeta(index: i, title: title, wordCount: 0, locator: locator);

const _book = Book(
  id: 'video287',
  title: '短剧',
  author: '',
  format: 'extension',
  fileName: 'video287',
  totalWords: 0,
  addedAt: 0,
  sourcePath: '',
  sourceBytes: 0,
);

Widget _page(LibraryRepository repo, List<ChapterMeta> metas) => MaterialApp(
  theme: MoliTheme.light(),
  home: VideoPlayerScreen(
    book: _book,
    repository: repo,
    debugContent: parseVideoContent({
      'url': 'https://cdn.x.com/ep.mp4',
      'width': 720,
      'height': 1280,
      'duration': 120,
    }),
    debugMetas: metas,
  ),
);

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> _seed(
  WidgetTester tester,
  AppDatabase db,
  LibraryRepository repo, {
  required int chapterIndex,
  required int charOffset,
  required String locator,
}) async {
  await tester.runAsync(() async {
    await db
        .into(db.books)
        .insert(
          BooksCompanion.insert(
            id: _book.id,
            title: _book.title,
            author: const Value(''),
            format: 'extension',
            fileName: _book.id,
            addedAt: 0,
            sourcePath: const Value(''),
            sourceBytes: const Value(0),
          ),
        );
    await repo.saveProgress(
      bookId: _book.id,
      chapterIndex: chapterIndex,
      blockIndex: 0,
      charOffset: charOffset,
      percent: 0.25,
      finished: false,
    );
    await repo.setSetting('video_progress_locator:${_book.id}', locator);
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('重复 locator 时取离进度下标最近的一集，不取第一个', () {
    // 部分源每集 id 相同（详情页 URL）靠 extra 区分，
    // indexWhere 取第一个会永远跳回第 1 集。
    final metas = [
      _meta(0, '第1集', 'same'),
      _meta(1, '第2集', 'same'),
      _meta(2, '第3集', 'same'),
      _meta(3, '第4集', 'same'),
    ];
    expect(
      videoResolveStartChapter(
        metas: metas,
        progressIndex: 2,
        progressLocator: 'same',
      ),
      2,
    );
  });

  testWidgets('继续播放进进度集，退出重进仍是同一集', (tester) async {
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
    final metas = [
      _meta(0, '第1集', 'ep1'),
      _meta(1, '第2集', 'ep2'),
      _meta(2, '第3集', 'ep3'),
    ];
    await _seed(
      tester,
      db,
      repo,
      chapterIndex: 1,
      charOffset: 30000,
      locator: 'ep2',
    );

    await tester.pumpWidget(_page(repo, metas));
    await _settle(tester);
    expect(find.text('第2集'), findsWidgets);
    final pageView = tester.widget<PageView>(
      find.byKey(const ValueKey('video-page-view')),
    );
    expect(pageView.controller!.page!.round(), 1);

    // 退出（dispose 存进度）再重进：仍第 2 集。
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    await _settle(tester);
    final progress = await tester.runAsync(() => repo.getProgress(_book.id));
    expect(progress?.chapterIndex, 1, reason: '退出不得覆盖进度集');
    expect(
      await tester.runAsync(
        () => repo.getSetting('video_progress_locator:${_book.id}'),
      ),
      'ep2',
    );

    await tester.pumpWidget(_page(repo, metas));
    await _settle(tester);
    expect(find.text('第2集'), findsWidgets);
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    await tester.pump(const Duration(seconds: 6));
  });

  testWidgets('目录前面插入片花后继续播放仍进原集', (tester) async {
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
    await _seed(
      tester,
      db,
      repo,
      chapterIndex: 1,
      charOffset: 30000,
      locator: 'ep2',
    );
    final shifted = [
      _meta(0, '片花', 'preview'),
      _meta(1, '第1集', 'ep1'),
      _meta(2, '第2集', 'ep2'),
      _meta(3, '第3集', 'ep3'),
    ];
    await tester.pumpWidget(_page(repo, shifted));
    await _settle(tester);
    expect(find.text('第2集'), findsWidgets);
    final pageView = tester.widget<PageView>(
      find.byKey(const ValueKey('video-page-view')),
    );
    expect(pageView.controller!.page!.round(), 2);
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    await tester.pump(const Duration(seconds: 6));
  });

  testWidgets('进页未解析完就退出，不得把进度覆盖回第 1 集', (tester) async {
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
    await _seed(
      tester,
      db,
      repo,
      chapterIndex: 2,
      charOffset: 45000,
      locator: 'ep3',
    );
    final metas = [
      _meta(0, '第1集', 'ep1'),
      _meta(1, '第2集', 'ep2'),
      _meta(2, '第3集', 'ep3'),
    ];
    // 只 pump 一帧就退出：_init 的查库还没回来，_chapter
    // 仍是初始 0，dispose 的 _saveProgress 不得落盘。
    await tester.pumpWidget(_page(repo, metas));
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    await _settle(tester);
    final progress = await tester.runAsync(() => repo.getProgress(_book.id));
    expect(progress?.chapterIndex, 2, reason: '未解析完退出不得覆盖进度');
    expect(progress?.charOffset, 45000);
    expect(
      await tester.runAsync(
        () => repo.getSetting('video_progress_locator:${_book.id}'),
      ),
      'ep3',
    );
  });

  testWidgets('目录未补全 locator 找不到时退出不覆盖原进度', (tester) async {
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
    // 进度在第 6 集，但当前目录只拉到前 2 集（懒加载未补全）。
    await _seed(
      tester,
      db,
      repo,
      chapterIndex: 5,
      charOffset: 45000,
      locator: 'ep6',
    );
    final partial = [_meta(0, '第1集', 'ep1'), _meta(1, '第2集', 'ep2')];
    await tester.pumpWidget(_page(repo, partial));
    await _settle(tester);
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    await _settle(tester);
    final progress = await tester.runAsync(() => repo.getProgress(_book.id));
    expect(progress?.chapterIndex, 5, reason: '目录补全后还能回第 6 集');
    expect(progress?.charOffset, 45000);
    expect(
      await tester.runAsync(
        () => repo.getSetting('video_progress_locator:${_book.id}'),
      ),
      'ep6',
    );
    await tester.pump(const Duration(seconds: 6));
  });

  test('浏览记录入口不把进度下标当明确选集传入（绕过 locator）', () {
    final src = File('lib/features/library/browse_history_screen.dart')
        .readAsStringSync();
    expect(src, isNot(contains('initialChapter: progress?.chapterIndex')));
  });
}
