import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/reader/audio_player_screen.dart';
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

Future<void> _shoot(WidgetTester tester, String name) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(const ValueKey('shot')),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    await Directory(_outDir).create(recursive: true);
    await File('$_outDir/$name').writeAsBytes(bytes!.buffer.asUint8List());
  });
}

void main() {
  testWidgets('听书底栏写功能名字：目录|定时|换源|日夜|倍速', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    addTearDown(db.close);
    late Book book;
    await tester.runAsync(() async {
      await db
          .into(db.books)
          .insert(
            BooksCompanion.insert(
              id: 'audio-demo',
              title: '星尘有声剧',
              author: const Value('主播甲'),
              format: 'extension',
              fileName: 'audio-demo',
              addedAt: 1,
            ),
          );
      book = (await repo.getBook('audio-demo'))!;
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: RepaintBoundary(
          key: const ValueKey('shot'),
          child: AudioPlayerScreen(
            book: book,
            repository: repo,
            controller: AudioPlayerController.testing(),
            debugContent: parseAudioContent({
              'url': 'https://x.com/ep1.mp3',
              'duration': 372,
            }),
            debugMetas: const [
              ChapterMeta(index: 0, title: '第1集', wordCount: 0, locator: 'ep1'),
            ],
          ),
        ),
      ),
    );
    await _settle(tester);
    final capsule = find.byKey(const ValueKey('audio-function-capsule'));
    expect(capsule, findsOneWidget);
    double dx(String label) => tester
        .getCenter(find.descendant(of: capsule, matching: find.text(label)))
        .dx;
    for (final label in ['目录', '定时', '换源', '夜间', '倍速']) {
      expect(
        find.descendant(of: capsule, matching: find.text(label)),
        findsOneWidget,
        reason: label,
      );
    }
    expect(dx('目录'), lessThan(dx('定时')));
    expect(dx('定时'), lessThan(dx('换源')));
    expect(dx('换源'), lessThan(dx('夜间')));
    expect(dx('夜间'), lessThan(dx('倍速')));
    await _shoot(tester, 'batch89-audio-bottom-bar.png');
  });

  testWidgets('视频播放更新最近阅读，书架排序靠前', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    addTearDown(db.close);
    late Book video;
    await tester.runAsync(() async {
      // 先入架且已打开过的旧书；视频后入架、从未打开。
      await db
          .into(db.books)
          .insert(
            BooksCompanion.insert(
              id: 'old-book',
              title: '旧书',
              author: const Value('作者甲'),
              format: 'txt',
              fileName: 'old.txt',
              addedAt: 1000,
              lastOpenedAt: const Value(2000),
            ),
          );
      await db
          .into(db.books)
          .insert(
            BooksCompanion.insert(
              id: 'video-demo',
              title: '星尘剧场',
              author: const Value('导演甲'),
              format: 'extension',
              fileName: 'video-demo',
              addedAt: 3000,
            ),
          );
      await repo.setSetting('ext_shelf:video-demo', '1');
      await repo.setSetting('ext_type:video-demo', 'video');
      video = (await repo.getBook('video-demo'))!;
      final before = await repo.listShelf();
      expect(before.first.book.id, 'old-book');
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: VideoPlayerScreen(
          book: video,
          repository: repo,
          debugContent: parseVideoContent({
            'url': 'https://x.com/ep1.mp4',
            'duration': 372,
          }),
          debugMetas: const [
            ChapterMeta(index: 0, title: '第1集', wordCount: 0, locator: 'ep1'),
          ],
        ),
      ),
    );
    await _settle(tester);
    await tester.runAsync(() async {
      final fresh = await repo.getBook('video-demo');
      expect(fresh?.lastOpenedAt, isNotNull);
      expect(fresh!.lastOpenedAt!, greaterThan(2000));
      final shelf = await repo.listShelf();
      expect(shelf.first.book.id, 'video-demo');
    });
  });
}
