// Batch68: 目录/倍速换位、字幕解析兼容、离线识别切行。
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
import 'package:moli_reader/features/reader/audio_asr.dart';
import 'package:moli_reader/features/reader/audio_player_screen.dart';
import 'package:moli_reader/widgets/floating_button.dart';

void main() {
  testWidgets('字幕普通文字居中、底部长胶囊功能行', (tester) async {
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
          key: const ValueKey('shot68'),
          child: AudioPlayerScreen(
            book: book,
            repository: repo,
            controller: controller,
            initialOffsetMs: 3000,
            debugContent: parseAudioContent({
              'url': 'https://x.com/ep1.mp3',
              'duration': 372,
              'subtitle': '[00:00.50]上一句字幕\n[00:02.00]星尘亮起的地方\n[00:08.00]下一句字幕',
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
    // 字幕普通文字：无胶囊、屏幕居中、在封面下方。
    expect(find.byKey(const ValueKey('audio-subtitle-capsule')), findsNothing);
    final subtitle = find.byKey(const ValueKey('audio-current-subtitle'));
    expect(subtitle, findsOneWidget);
    final subtitleRect = tester.getRect(subtitle);
    expect(subtitleRect.center.dx, closeTo(206, 1));
    expect(
      find.ancestor(of: subtitle, matching: find.byType(MoliFloatingCapsule)),
      findsNothing,
    );
    // 三行字幕：上一行/下一行灰色模糊、当前行黑色，均居中。
    final previous = find.byKey(const ValueKey('audio-previous-subtitle'));
    final next = find.byKey(const ValueKey('audio-next-subtitle'));
    expect(previous, findsOneWidget);
    expect(next, findsOneWidget);
    expect(tester.getRect(previous).center.dx, closeTo(206, 1));
    expect(tester.getRect(next).center.dx, closeTo(206, 1));
    expect(
      tester.getRect(previous).center.dy,
      lessThan(subtitleRect.center.dy),
    );
    expect(tester.getRect(next).center.dy, greaterThan(subtitleRect.center.dy));
    final currentStyle = tester.widget<Text>(subtitle).style!;
    expect(currentStyle.color, Colors.black);
    for (final finder in [previous, next]) {
      expect(tester.widget<Text>(finder).style!.color, isNot(Colors.black));
      expect(
        find.ancestor(of: finder, matching: find.byType(ImageFiltered)),
        findsOneWidget,
      );
    }
    // 底部整行一个长胶囊，内含五项同行。
    final functionCapsule = find.byKey(
      const ValueKey('audio-function-capsule'),
    );
    expect(functionCapsule, findsOneWidget);
    final functionRect = tester.getRect(functionCapsule);
    expect(functionRect.width, closeTo(380, 1));
    expect(functionRect.height, closeTo(56, 1));
    // 封面缩小：412 宽下左右各留 76，封面宽 260 并居中。
    final coverRect = tester.getRect(find.byKey(const ValueKey('audio-cover')));
    expect(coverRect.width, closeTo(260, 1));
    expect(coverRect.center.dx, closeTo(206, 1));
    expect(functionRect.center.dx, closeTo(206, 1));
    for (final label in ['字幕开', '1.0×', '定时', '目录', '书签']) {
      expect(find.text(label), findsOneWidget, reason: label);
    }
    final rowY = tester.getRect(find.text('字幕开')).center.dy;
    for (final label in ['1.0×', '定时', '目录', '书签']) {
      expect(
        tester.getRect(find.text(label)).center.dy,
        closeTo(rowY, 1),
        reason: label,
      );
    }
    // 目录与倍速换位：目录 / 定时 / 倍速 / 书签 / 字幕。
    final xs = [
      for (final label in ['目录', '定时', '1.0×', '书签', '字幕开'])
        tester.getRect(find.text(label)).center.dx,
    ];
    for (var i = 1; i < xs.length; i++) {
      expect(xs[i], greaterThan(xs[i - 1]), reason: 'order $i');
    }
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot68')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await File(
        '/home/hatch/workspace/your_files/screenshots/batch68-audio-capsule-order-asr.png',
      ).writeAsBytes(bytes!.buffer.asUint8List());
    });
    // 胶囊按钮可点：关字幕后字幕文字消失。
    await tester.tap(find.text('字幕开'));
    await tester.pump();
    expect(find.byKey(const ValueKey('audio-current-subtitle')), findsNothing);
    expect(find.text('字幕关'), findsOneWidget);
  });

  test('字幕解析兼容对象/地址/纯文本/毫秒', () {
    expect(parseSubtitleLines({'subtitles': '[00:01.00]你好'}).single.text, '你好');
    expect(parseSubtitleLines('https://x.com/a.srt'), isEmpty);
    expect(
      subtitleUrlOf({'url': 'https://x.com/a.srt'}),
      'https://x.com/a.srt',
    );
    expect(subtitleUrlOf('https://x.com/a.vtt'), 'https://x.com/a.vtt');
    expect(parseSubtitleLines('第一行\n第二行').length, 2);
    expect(
      parseSubtitleLines([
        {'timeMs': 2000, 'content': '毫秒行'},
      ]).single.time,
      const Duration(seconds: 2),
    );
    final audio = parseAudioContent({
      'url': 'https://x.com/a.mp3',
      'subtitle': 'https://x.com/a.srt',
    });
    expect(audio?.subtitleUrl, 'https://x.com/a.srt');
  });

  test('离线识别文本切行排时', () {
    final lines = AudioAsr.splitAsrText(
      '张逸风笑了。随后他继续向前走去，根本没有回头。',
      start: const Duration(seconds: 30),
      segmentDuration: const Duration(seconds: 30),
    );
    expect(lines.length, greaterThanOrEqualTo(2));
    expect(lines.first.time, const Duration(seconds: 30));
    expect(lines.last.time, greaterThan(lines.first.time));
  });
}
