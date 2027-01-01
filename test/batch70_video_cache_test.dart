// Batch70: 音频底部删书签、视频容器、章节缓存命中。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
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
import 'package:moli_reader/features/extensions/extension_store.dart';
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

void main() {
  test('video 契约多格式/画质/嗅探挑选', () {
    final v = parseVideoContent({
      'video': 'https://x.com/ep1.m3u8',
      'headers': {'Referer': 'https://x.com/'},
      'subtitle': '[00:01.00]第一行\n[00:04.00]第二行',
      'qualities': [
        {'label': '720p', 'url': 'https://x.com/ep1-720.mp4'},
      ],
    });
    expect(v?.format, 'm3u8');
    expect(v?.lyrics.length, 2);
    expect(v?.qualities.single.label, '720p');
    expect(parseVideoContent('https://x.com/a.webm')?.format, 'webm');
    expect(
      parseVideoContent({'webview': 'https://x.com/play/1'})?.needsWebViewSniff,
      isTrue,
    );
    expect(
      pickSniffedVideoUrl(['https://x.com/a.m3u8', 'https://x.com/a.mp4']),
      'https://x.com/a.mp4',
    );
  });

  test('音频/视频章节缓存命中不取扩展', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    addTearDown(db.close);
    await db
        .into(db.books)
        .insert(
          BooksCompanion.insert(
            id: 'ext:demo:book1',
            title: '缓存剧',
            author: const Value('作者'),
            format: 'extension',
            fileName: 'demo',
            addedAt: 1,
          ),
        );
    final audio = AudioContent(url: 'https://x.com/ep1.mp3', format: 'mp3');
    await db
        .into(db.chapters)
        .insert(
          ChaptersCompanion.insert(
            bookId: 'ext:demo:book1',
            idx: 0,
            title: '第1集',
            blocksJson: 'audio:${jsonEncode(audio.toCacheJson())}',
            locator: const Value('ep1'),
          ),
        );
    final store = ExtensionStore(repo);
    final hit = await store.fetchChapterAudio('ext:demo:book1', 'ep1');
    expect(hit.url, 'https://x.com/ep1.mp3');

    final video = VideoContent(url: 'https://x.com/ep2.mp4', format: 'mp4');
    await db
        .into(db.chapters)
        .insert(
          ChaptersCompanion.insert(
            bookId: 'ext:demo:book1',
            idx: 1,
            title: '第2集',
            blocksJson: 'video:${jsonEncode(video.toCacheJson())}',
            locator: const Value('ep2'),
          ),
        );
    final vhit = await store.fetchChapterVideo('ext:demo:book1', 'ep2');
    expect(vhit.url, 'https://x.com/ep2.mp4');
  });

  testWidgets('视频页截图与音频底部无书签', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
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
              id: 'video-demo',
              title: '星尘剧场',
              author: const Value('导演甲'),
              format: 'extension',
              fileName: 'video-demo',
              addedAt: 1,
            ),
          );
      book = (await repo.getBook('video-demo'))!;
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: RepaintBoundary(
          key: const ValueKey('shot70'),
          child: VideoPlayerScreen(
            book: book,
            repository: repo,
            debugContent: parseVideoContent({
              'url': 'https://x.com/ep1.mp4',
              'duration': 372,
              'subtitle': '[00:00.00]上一行字幕\n[00:01.00]正在读的字幕\n[00:04.00]下一行字幕',
              'qualities': [
                {'label': '720p', 'url': 'https://x.com/ep1-720.mp4'},
              ],
            }),
            debugMetas: const [
              ChapterMeta(
                index: 0,
                title: '第1集 星尘之旅',
                wordCount: 0,
                locator: 'ep1',
              ),
              ChapterMeta(index: 1, title: '第2集', wordCount: 0, locator: 'ep2'),
            ],
          ),
        ),
      ),
    );
    await _settle(tester);
    expect(find.byKey(const ValueKey('video-function-row')), findsOneWidget);
    expect(find.text('选集'), findsOneWidget);
    expect(find.text('720p'), findsOneWidget); // batch235 菜单显具体档位
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot70')),
    );
    late Uint8List png;
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      png = data!.buffer.asUint8List();
      await Directory(_outDir).create(recursive: true);
      await File('$_outDir/batch70-video-player.png').writeAsBytes(png);
    });
    expect(png.length, greaterThan(1000));

    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: AudioPlayerScreen(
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
    );
    await _settle(tester);
    final capsule = find.byKey(const ValueKey('audio-function-capsule'));
    expect(capsule, findsOneWidget);
    expect(
      find.descendant(of: capsule, matching: find.text('书签')),
      findsNothing,
    );
    // batch77 起底部除倍速外纯图标：目录为图标无文字。
    expect(
      find.descendant(
        of: capsule,
        matching: find.byIcon(Icons.format_list_bulleted_rounded),
      ),
      findsOneWidget,
    );
  });
}
