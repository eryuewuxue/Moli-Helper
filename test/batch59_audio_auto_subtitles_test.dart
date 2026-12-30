// Batch59: 音频自动字幕默认开启可关闭、SRT/VTT 解析、当前行同步。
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

void main() {
  test('字幕解析 SRT/VTT/数组', () {
    final srt = parseSubtitleLines(
      '1\n00:00:01,000 --> 00:00:04,000\n第一句字幕\n\n'
      '2\n00:01:05,500 --> 00:01:08,000\n第二句',
    );
    expect(srt.length, 2);
    expect(srt[1].time, const Duration(milliseconds: 65500));
    final vtt = parseAudioContent({
      'url': 'https://x.com/a.mp3',
      'vtt': 'WEBVTT\n\n00:02.000 --> 00:05.000\n你好世界',
    });
    expect(vtt?.lyrics.single.text, '你好世界');
    expect(
      parseSubtitleLines([
        {'time': 3, 'text': '数组行'},
      ]).single.time,
      const Duration(seconds: 3),
    );
  });

  testWidgets('自动字幕默认开、当前行显示、可关闭持久化', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    addTearDown(db.close);
    const book = Book(
      id: 'audio1',
      title: '星尘电台',
      author: '主播甲',
      format: 'audio',
      fileName: 'audio1',
      totalWords: 0,
      addedAt: 0,
      sourcePath: '',
      sourceBytes: 0,
    );
    await tester.runAsync(() async {
      await db
          .into(db.books)
          .insert(
            BooksCompanion.insert(
              id: 'audio1',
              title: '星尘电台',
              author: const Value('主播甲'),
              format: 'audio',
              fileName: 'audio1',
              addedAt: 0,
              sourcePath: const Value(''),
              sourceBytes: const Value(0),
            ),
          );
    });
    final controller = AudioPlayerController.testing();
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: RepaintBoundary(
          key: const ValueKey('shot59'),
          child: AudioPlayerScreen(
            book: book,
            repository: repo,
            controller: controller,
            initialOffsetMs: 3000,
            debugContent: parseAudioContent({
              'url': 'https://x.com/ep1.mp3',
              'duration': 372,
              'subtitle': '[00:01.00]星尘亮起的地方\n[00:08.00]我们一起出发',
            }),
            debugMetas: const [
              ChapterMeta(
                index: 0,
                title: '第1集 星尘之旅',
                wordCount: 0,
                locator: 'ep1',
              ),
            ],
          ),
        ),
      ),
    );
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 60)),
      );
      await tester.pump(const Duration(milliseconds: 60));
    }
    expect(controller.autoSubtitles, isTrue);
    expect(find.text('字幕开'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('audio-current-subtitle')),
      findsOneWidget,
    );
    expect(find.text('星尘亮起的地方'), findsOneWidget);
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot59')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await File(
        '/home/hatch/workspace/your_files/screenshots/batch59-audio-auto-subtitles.png',
      ).writeAsBytes(bytes!.buffer.asUint8List());
    });
    await tester.tap(find.text('字幕开'));
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();
    expect(controller.autoSubtitles, isFalse);
    expect(find.text('字幕关'), findsOneWidget);
    expect(find.byKey(const ValueKey('audio-current-subtitle')), findsNothing);
    await tester.runAsync(() async {
      expect(await repo.getSetting('audio_auto_subtitles'), '0');
    });
  });
}
