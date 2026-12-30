// Batch66: 音频 WebView 嗅探兜底、快进快退同图标镜像、倍速完整显示。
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
  test('webview 契约与嗅探挑选', () {
    final a = parseAudioContent({'webview': 'https://x.com/play/1'});
    expect(a!.needsWebViewSniff, isTrue);
    expect(a.webviewUrl, 'https://x.com/play/1');
    final b = parseAudioContent({'url': 'https://x.com/play/1.html'});
    expect(b!.needsWebViewSniff, isTrue);
    final c = parseAudioContent('https://x.com/play/1.php?id=2');
    expect(c!.needsWebViewSniff, isTrue);
    final d = parseAudioContent({'url': 'https://x.com/a.mp3'});
    expect(d!.needsWebViewSniff, isFalse);
    expect(
      pickSniffedAudioUrl([
        'https://x.com/cover.jpg',
        'https://x.com/live.m3u8',
        'https://x.com/ep1.mp3?sign=1',
      ]),
      'https://x.com/ep1.mp3?sign=1',
    );
    expect(
      pickSniffedAudioUrl(['https://x.com/live.m3u8']),
      'https://x.com/live.m3u8',
    );
    expect(pickSniffedAudioUrl(['https://x.com/page.html']), isNull);
    expect(formatAudioSpeed(1.0), '1.0×');
    expect(formatAudioSpeed(1.25), '1.25×');
    expect(formatAudioSpeed(0.5), '0.5×');
  });

  testWidgets('嗅探后进原生播放器、镜像图标、倍速 1.0× 完整', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    addTearDown(db.close);
    const book = Book(
      id: 'audio66',
      title: '星尘电台',
      author: '主播甲',
      format: 'audio',
      fileName: 'audio66',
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
              id: 'audio66',
              title: '星尘电台',
              author: const Value('主播甲'),
              format: 'audio',
              fileName: 'audio66',
              addedAt: 0,
              sourcePath: const Value(''),
              sourceBytes: const Value(0),
            ),
          );
    });
    final controller = AudioPlayerController.testing();
    String? sniffedPage;
    controller.debugSniffer = (page, headers) async {
      sniffedPage = page;
      return 'https://cdn.x.com/ep1.mp3?sign=9';
    };
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: RepaintBoundary(
          key: const ValueKey('shot66'),
          child: AudioPlayerScreen(
            book: book,
            repository: repo,
            controller: controller,
            debugContent: parseAudioContent({
              'webview': 'https://x.com/play/ep1',
              'duration': 372,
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
    expect(sniffedPage, 'https://x.com/play/ep1');
    expect(
      controller.content?.url,
      'https://cdn.x.com/ep1.mp3?sign=9',
      reason:
          'state=${controller.state} error=${controller.error} content=${controller.content?.webviewUrl} loading=${controller.loading}',
    );
    expect(controller.content?.headers['Referer'], 'https://x.com/play/ep1');
    // 倍速完整显示 1.0×，无截断省略。
    expect(find.text('1.0×'), findsOneWidget);
    expect(find.textContaining('倍速'), findsNothing);
    // 快退/快进同一 replay 图标，快进镜像反向。
    final replays = find.byIcon(Icons.replay);
    expect(replays, findsNWidgets(2));
    expect(find.byIcon(Icons.forward), findsNothing);
    final transforms = find.ancestor(
      of: replays.last,
      matching: find.byType(Transform),
    );
    expect(transforms, findsWidgets);
    final matrix = tester.widget<Transform>(transforms.first).transform;
    expect(matrix.storage[0], -1);
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot66')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await File(
        '/home/hatch/workspace/your_files/screenshots/batch66-audio-webview-speed.png',
      ).writeAsBytes(bytes!.buffer.asUint8List());
    });
  });
  testWidgets('多功能片头片尾、自定义睡眠、播放图标常显', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    addTearDown(db.close);
    const book = Book(
      id: 'audio67',
      title: '星尘电台',
      author: '主播甲',
      format: 'audio',
      fileName: 'audio67',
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
              id: 'audio67',
              title: '星尘电台',
              author: const Value('主播甲'),
              format: 'audio',
              fileName: 'audio67',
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
          key: const ValueKey('shot67'),
          child: AudioPlayerScreen(
            book: book,
            repository: repo,
            controller: controller,
            debugContent: parseAudioContent({
              'url': 'https://x.com/ep1.mp3',
              'duration': 372,
            }),
            debugMetas: const [
              ChapterMeta(index: 0, title: '第1集', wordCount: 0, locator: 'ep1'),
              ChapterMeta(index: 1, title: '第2集', wordCount: 0, locator: 'ep2'),
            ],
          ),
        ),
      ),
    );
    await _pumpAudio(tester);
    // 播放图标常显，点击切换播放/暂停不消失。
    expect(find.byIcon(Icons.play_arrow), findsOneWidget);
    await tester.tap(find.byIcon(Icons.play_arrow));
    await _pumpAudio(tester);
    expect(find.byIcon(Icons.pause), findsOneWidget);
    await tester.tap(find.byIcon(Icons.pause));
    await _pumpAudio(tester);
    expect(find.byIcon(Icons.play_arrow), findsOneWidget);
    // 右上角多功能：加入书签/跳过片头/跳过片尾。
    await tester.tap(find.byIcon(Icons.more_vert));
    await _pumpAudio(tester);
    expect(find.text('加入书签'), findsOneWidget);
    expect(find.text('跳过片头'), findsOneWidget);
    expect(find.text('跳过片尾'), findsOneWidget);
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot67')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await File(
        '/home/hatch/workspace/your_files/screenshots/batch67-audio-more-skip.png',
      ).writeAsBytes(bytes!.buffer.asUint8List());
    });
    await tester.tap(find.text('跳过片头'));
    await _pumpAudio(tester);
    await tester.enterText(find.byType(TextField), '30');
    await tester.tap(find.text('确定'));
    await _pumpAudio(tester);
    expect(controller.skipIntroSec, 30);
    expect(await repo.getSetting('audio_skip_intro:audio67'), '30');
    // 睡眠定时自定义分钟。
    await tester.tap(find.byIcon(Icons.schedule_rounded));
    await _pumpAudio(tester);
    expect(find.text('自定义分钟'), findsOneWidget);
    await tester.tap(find.text('自定义分钟'));
    await _pumpAudio(tester);
    await tester.enterText(find.byType(TextField), '25');
    await tester.tap(find.text('确定'));
    await _pumpAudio(tester);
    expect(controller.sleepDeadline, isNotNull);
    final remain = controller.sleepDeadline!.difference(DateTime.now());
    expect(remain.inMinutes, inInclusiveRange(23, 25));
    controller.setSleep();
    await tester.pump(const Duration(milliseconds: 600));
  });
}

Future<void> _pumpAudio(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 60)),
    );
    await tester.pump(const Duration(milliseconds: 60));
  }
}
