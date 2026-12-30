// Batch77: 音频迷你悬浮窗与 TTS 朗读完全一致（圆形封面、无文字、
// 可拖贴边、播放页暂停退出不弹/迷你窗暂停保留）+ 岛封面链
// （书籍封面字节 → artworkBytes → 通道 coverBytes）。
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
import 'package:moli_reader/features/reader/audio_player_screen.dart';
import 'package:moli_reader/features/reader/cover_artwork.dart';
import 'package:moli_reader/features/reader/tts_mini_player.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

Future<Uint8List> _solidPng() async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawRect(
    const Rect.fromLTWH(0, 0, 300, 400),
    Paint()..color = const Color(0xFF7A2E8F),
  );
  canvas.drawCircle(
    const Offset(150, 170),
    70,
    Paint()..color = const Color(0xFFF2C14E),
  );
  final image = await recorder.endRecording().toImage(300, 400);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  return data!.buffer.asUint8List();
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  testWidgets('音频迷你窗同TTS形态逻辑 + 圆形书籍封面 + 截图', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    addTearDown(db.close);

    late Book book;
    late Uint8List coverPng;
    await tester.runAsync(() async {
      coverPng = await _solidPng();
      await db
          .into(db.books)
          .insert(
            BooksCompanion.insert(
              id: 'audio-mini',
              title: '星尘电台',
              author: const Value('主播甲'),
              format: 'audio',
              fileName: 'audio-mini',
              addedAt: 0,
              sourcePath: const Value(''),
              sourceBytes: const Value(0),
            ),
          );
      await repo.setBookCover(
        'audio-mini',
        bytes: coverPng,
        mimeType: 'image/png',
      );
      book = (await repo.getBook('audio-mini'))!;
    });

    // 岛封面链：落库封面字节可取，artworkBytes 小图原样。
    await tester.runAsync(() async {
      final bytes = await loadBookCoverBytes(repo, book);
      expect(bytes, isNotNull);
      expect(bytes!.length, coverPng.length);
      expect(await artworkBytes(bytes), bytes);
      expect(await loadBookCoverBytes(repo, book), isNotNull);
    });

    final c = AudioPlayerController.testing()
      ..book = book
      ..repository = repo
      ..metas = const [
        ChapterMeta(index: 0, title: '第1集', wordCount: 0, locator: 'ep1'),
        ChapterMeta(index: 1, title: '第2集', wordCount: 0, locator: 'ep2'),
      ]
      ..chapter = 0
      ..state = 'playing';

    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: RepaintBoundary(
          key: const ValueKey('shot77'),
          child: Scaffold(
            body: Stack(
              children: [
                const Center(child: Text('书架')),
                TtsMiniPlayer(repository: repo),
                AudioMiniPlayer(controller: c),
              ],
            ),
          ),
        ),
      ),
    );
    await _settle(tester);

    // 同 TTS：190x58、无文字、圆形封面（ClipOval 内书籍封面图）。
    final bar = find.byKey(const ValueKey('audio-mini-player'));
    expect(bar, findsOneWidget);
    // 生成封面内含书名文字，只断言迷你窗无独立标题行。
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('audio-mini-player')),
        matching: find.text('第1集'),
      ),
      findsNothing,
    );
    expect(find.byIcon(Icons.pause_rounded), findsOneWidget);
    expect(find.byIcon(Icons.skip_next_rounded), findsOneWidget);
    expect(find.byIcon(Icons.close_rounded), findsOneWidget);
    final clip = find.descendant(of: bar, matching: find.byType(ClipOval));
    expect(clip, findsOneWidget);
    expect(tester.getSize(clip), const Size(44, 44));
    final image = find.descendant(of: clip, matching: find.byType(Image));
    expect(image, findsWidgets);

    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot77')),
    );
    await tester.runAsync(() async {
      final img = await boundary.toImage(pixelRatio: 2);
      final bytes = await img.toByteData(format: ui.ImageByteFormat.png);
      final dir = Directory(_outDir);
      await dir.create(recursive: true);
      await File('${dir.path}/batch77-audio-mini-tts-parity.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });

    // 迷你窗自身点暂停：浮窗保留，图标变播放。
    await tester.tap(find.byKey(const ValueKey('audio-mini-player-toggle')));
    await _settle(tester);
    expect(c.state, 'paused');
    expect(bar, findsOneWidget);
    expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);

    // 迷你窗点播放恢复。
    await tester.tap(find.byKey(const ValueKey('audio-mini-player-toggle')));
    await _settle(tester);
    expect(c.state, 'playing');
    expect(bar, findsOneWidget);

    // 播放页点暂停后退出：不弹悬浮窗（同 TTS）。
    await tester.runAsync(() => c.pause(fromPlayerPage: true));
    await tester.pump();
    expect(c.miniPlayerHidden, isTrue);
    expect(bar, findsNothing);

    // 恢复播放后重新出现；关闭 = 停止，浮窗消失。
    await tester.runAsync(() => c.resume());
    await tester.pump();
    expect(bar, findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('audio-mini-player-close')));
    await _settle(tester);
    expect(c.state, 'idle');
    expect(bar, findsNothing);
  });

  testWidgets('音频底部四项图标 + 黑夜白天切换 + 截图', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    addTearDown(() => MoliAppearance.mode.value = MoliAppearanceMode.system);
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    addTearDown(db.close);
    late Book book;
    await tester.runAsync(() async {
      await db
          .into(db.books)
          .insert(
            BooksCompanion.insert(
              id: 'audio-daynight',
              title: '星尘电台',
              author: const Value('主播甲'),
              format: 'audio',
              fileName: 'audio-daynight',
              addedAt: 0,
              sourcePath: const Value(''),
              sourceBytes: const Value(0),
            ),
          );
      book = (await repo.getBook('audio-daynight'))!;
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: RepaintBoundary(
          key: const ValueKey('shot77b'),
          child: AudioPlayerScreen(
            book: book,
            repository: repo,
            controller: AudioPlayerController.testing(),
            debugContent: parseAudioContent({
              'url': 'https://x.com/ep1.mp3',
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
    await _settle(tester);
    // 四项：目录/日夜/定时图标 + 倍速文字。
    expect(find.byIcon(Icons.format_list_bulleted_rounded), findsOneWidget);
    expect(find.byIcon(Icons.dark_mode_outlined), findsOneWidget);
    expect(find.byIcon(Icons.schedule_rounded), findsOneWidget);
    expect(find.text('1.0×'), findsOneWidget);
    expect(find.text('目录'), findsNothing);
    expect(find.text('定时'), findsNothing);

    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot77b')),
    );
    await tester.runAsync(() async {
      final img = await boundary.toImage(pixelRatio: 2);
      final bytes = await img.toByteData(format: ui.ImageByteFormat.png);
      await File('$_outDir/batch77-audio-bottom-icons.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });

    // 点日夜图标：切黑夜并持久化（同阅读器逻辑）。
    await tester.tap(find.byIcon(Icons.dark_mode_outlined));
    await _settle(tester);
    expect(MoliAppearance.mode.value, MoliAppearanceMode.dark);
    await tester.runAsync(() async {
      expect(await repo.getSetting(MoliAppearance.settingKey), 'dark');
    });
  });

  test('岛封面原生链源码断言：metadata artwork + 通知大图', () {
    final audio = File(
      'android/app/src/main/kotlin/com/moli/reader/moli_reader/'
      'AudioPlaybackService.kt',
    ).readAsStringSync();
    final tts = File(
      'android/app/src/main/kotlin/com/moli/reader/moli_reader/'
      'TtsPlaybackService.kt',
    ).readAsStringSync();
    final main = File(
      'android/app/src/main/kotlin/com/moli/reader/moli_reader/'
      'MainActivity.kt',
    ).readAsStringSync();
    for (final src in [audio, tts]) {
      expect(src, contains('METADATA_KEY_ART'));
      expect(src, contains('METADATA_KEY_ALBUM_ART'));
      expect(src, contains('METADATA_KEY_DISPLAY_ICON'));
      expect(src, contains('setLargeIcon'));
      expect(src, contains('CoverArtwork.decode'));
    }
    expect(main, contains('AudioPlaybackService.EXTRA_COVER'));
    expect(main, contains('TtsPlaybackService.EXTRA_COVER'));
    final dartAudio = File('lib/features/reader/audio_player_screen.dart')
        .readAsStringSync();
    final dartTts = File('lib/features/reader/tts_engine.dart')
        .readAsStringSync();
    expect(dartAudio, contains("'coverBytes': await artworkBytes(cover)"));
    expect(dartTts, contains('coverBytes: cover'));
  });
}
