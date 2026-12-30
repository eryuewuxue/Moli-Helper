// Batch69: 封面旧快照重读、点封面不消失、无字幕开关、焦点复用。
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
  test('原生焦点复用同一 request，恢复播放不被旧监听暂停', () {
    final kt = File(
      'android/app/src/main/kotlin/com/moli/reader/moli_reader/AudioPlaybackService.kt',
    ).readAsStringSync();
    expect(kt, contains('val reuse = focusRequest ?:'));
    expect(kt, contains('am.requestAudioFocus(reuse)'));
  });

  testWidgets('旧快照无封面也重读库显示书籍封面，点封面不消失，无字幕开关', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    addTearDown(db.close);
    late Book stale;
    await tester.runAsync(() async {
      await db
          .into(db.books)
          .insert(
            BooksCompanion.insert(
              id: 'audio69',
              title: '星尘电台',
              author: const Value('主播甲'),
              format: 'extension',
              fileName: 'audio69',
              addedAt: 0,
              sourcePath: const Value(''),
              sourceBytes: const Value(0),
            ),
          );
      stale = (await repo.getBook('audio69'))!;
      final rec = ui.PictureRecorder();
      Canvas(rec).drawRect(
        const Rect.fromLTWH(0, 0, 300, 400),
        Paint()..color = const Color(0xFF7A2E8F),
      );
      final img = await rec.endRecording().toImage(300, 400);
      final data = await img.toByteData(format: ui.ImageByteFormat.png);
      await repo.setBookCover(
        'audio69',
        bytes: data!.buffer.asUint8List(),
        mimeType: 'image/png',
      );
    });
    expect(stale.coverAssetId, isNull);
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: RepaintBoundary(
          key: const ValueKey('shot69'),
          child: AudioPlayerScreen(
            book: stale,
            repository: repo,
            controller: AudioPlayerController.testing(),
            debugContent: parseAudioContent({
              'url': 'https://x.com/ep1.mp3',
              'duration': 372,
              'lyric': '[00:00.00]第一行\n[00:05.00]第二行',
            }),
            debugMetas: const [
              ChapterMeta(index: 0, title: '第1集', wordCount: 0, locator: 'ep1'),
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
    expect(find.byType(Image), findsOneWidget);
    expect(find.text('MOLI LIBRARY'), findsNothing);
    expect(find.text('字幕开'), findsNothing);
    expect(find.text('字幕关'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('audio-cover')));
    await tester.pump();
    expect(find.byKey(const ValueKey('audio-cover')), findsOneWidget);
    expect(find.byType(Image), findsOneWidget);
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot69')),
    );
    await tester.runAsync(() async {
      final shot = await boundary.toImage(pixelRatio: 2);
      final bytes = await shot.toByteData(format: ui.ImageByteFormat.png);
      File('/home/hatch/workspace/your_files/screenshots/batch69-audio-fix.png')
          .writeAsBytesSync(bytes!.buffer.asUint8List());
    });
  });
}
