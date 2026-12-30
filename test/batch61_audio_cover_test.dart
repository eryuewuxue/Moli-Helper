// Batch61: 音频播放页封面用书籍封面，没有封面用默认生成图。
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
  for (var i = 0; i < 8; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 60)),
    );
    await tester.pump(const Duration(milliseconds: 60));
  }
}

Widget _screen(Book book, LibraryRepository repo) => MaterialApp(
  theme: MoliTheme.light(),
  home: RepaintBoundary(
    key: const ValueKey('shot61'),
    child: AudioPlayerScreen(
      book: book,
      repository: repo,
      controller: AudioPlayerController.testing(),
      debugContent: parseAudioContent({
        'url': 'https://x.com/ep1.mp3',
        'duration': 372,
      }),
      debugMetas: const [
        ChapterMeta(index: 0, title: '第1集 星尘之旅', wordCount: 0, locator: 'ep1'),
      ],
    ),
  ),
);

void main() {
  testWidgets('有书籍封面显示封面图，无封面显示默认生成图', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    addTearDown(db.close);

    late Uint8List coverPng;
    late Book withCover;
    late Book withoutCover;
    await tester.runAsync(() async {
      coverPng = await _solidPng();
      for (final (id, title) in [
        ('audio-cover', '星尘电台'),
        ('audio-plain', '海边电台'),
      ]) {
        await db
            .into(db.books)
            .insert(
              BooksCompanion.insert(
                id: id,
                title: title,
                author: const Value('主播甲'),
                format: 'audio',
                fileName: id,
                addedAt: 0,
                sourcePath: const Value(''),
                sourceBytes: const Value(0),
              ),
            );
      }
      await repo.setBookCover(
        'audio-cover',
        bytes: coverPng,
        mimeType: 'image/png',
      );
      withCover = (await repo.getBook('audio-cover'))!;
      withoutCover = (await repo.getBook('audio-plain'))!;
    });
    expect(withCover.coverAssetId, isNotNull);
    expect(withoutCover.coverAssetId, isNull);

    // 有封面：播放页大图是书籍封面字节，不是生成图。
    await tester.pumpWidget(_screen(withCover, repo));
    await _settle(tester);
    final image = tester.widget<Image>(find.byType(Image));
    final provider = image.image;
    final memory = provider is ResizeImage
        ? provider.imageProvider as MemoryImage
        : provider as MemoryImage;
    expect(memory.bytes, coverPng);
    expect(find.text('MOLI LIBRARY'), findsNothing);

    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot61')),
    );
    await tester.runAsync(() async {
      final shot = await boundary.toImage(pixelRatio: 2);
      final bytes = await shot.toByteData(format: ui.ImageByteFormat.png);
      final dir = Directory(_outDir);
      if (!dir.existsSync()) dir.createSync(recursive: true);
      File('$_outDir/batch61-audio-book-cover.png')
          .writeAsBytesSync(bytes!.buffer.asUint8List());
    });

    // 无封面：默认生成图兜底。
    await tester.pumpWidget(_screen(withoutCover, repo));
    await _settle(tester);
    expect(find.byType(Image), findsNothing);
    expect(find.text('MOLI LIBRARY'), findsOneWidget);
  });
}
