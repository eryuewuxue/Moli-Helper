@Tags(['real-samples'])
library;

import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/import/import_service.dart';

/// Opt-in verification against books on the developer machine.
///
/// The regular test suite never reads private sample paths. Run with:
///   set MOLI_REAL_SAMPLES=path1;path2  (Windows)
///   flutter test test/real_samples_test.dart
void main() {
  final configured = Platform.environment['MOLI_REAL_SAMPLES'] ?? '';
  final paths = configured
      .split(Platform.isWindows ? ';' : ':')
      .where((p) => p.trim().isNotEmpty)
      .toList();

  test(
    'imports every configured real TXT/EPUB into SQLite without loss',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      final repo = LibraryRepository(db);
      final service = ImportService(repo);
      final scratch = Directory.systemTemp.createTempSync('moli_real_import_');
      try {
        for (final path in paths) {
          final file = File(path);
          expect(file.existsSync(), isTrue, reason: 'sample missing: $path');
          final displayName = file.path.split(Platform.pathSeparator).last;
          final sw = Stopwatch()..start();
          final copy = file.copySync(
            '${scratch.path}${Platform.pathSeparator}incoming_$displayName',
          );
          final booksDir = Directory(
            '${scratch.path}${Platform.pathSeparator}books',
          );
          final outcome = await service.importNativeFile(
            file: copy,
            displayName: displayName,
            booksDirectory: booksDir,
          );
          expect(
            outcome.status,
            ImportStatus.imported,
            reason: '$displayName: ${outcome.message}',
          );
          final book = (await repo.getBook(outcome.bookId!))!;
          final metas = await repo.getChapterMetas(book.id);
          expect(metas, isNotEmpty);
          final first = await repo.getChapter(book.id, 0);
          expect(first, isNotNull);
          final firstContent = await repo.loadChapterContent(book, first!);
          expect(firstContent.blocks, isNotEmpty);
          expect(
            first.blocksJson.isNotEmpty || book.sourcePath != null,
            isTrue,
            reason: 'chapter content must be eager or reachable lazily',
          );
          final last = await repo.getChapter(book.id, metas.length - 1);
          expect(last, isNotNull);
          final lastContent = await repo.loadChapterContent(book, last!);
          expect(lastContent.blocks, isNotEmpty);
          final assets = await repo.getBookAssets(book.id);
          final assetMb =
              assets.values.fold<int>(0, (s, b) => s + b.length) / 1048576;
          // Structural telemetry only — never print book contents.
          // ignore: avoid_print
          print(
            'REAL_SAMPLE_IMPORTED $displayName | '
            'format=${book.format} | chapters=${metas.length} | '
            'chars=${book.totalWords} | assets=${assets.length} | '
            'assetMB=${assetMb.toStringAsFixed(1)} | '
            'lazy=${book.sourcePath != null} | '
            'firstChapterBlocks=${firstContent.blocks.length} | '
            'elapsedMs=${sw.elapsedMilliseconds}',
          );
          if (book.sourcePath != null) {
            expect(File(book.sourcePath!).existsSync(), isTrue);
          }
        }
        final shelf = await repo.listShelf();
        expect(shelf, hasLength(paths.length));
      } finally {
        await db.close();
        try {
          scratch.deleteSync(recursive: true);
        } catch (_) {}
      }
    },
    timeout: const Timeout(Duration(minutes: 8)),
    skip: paths.isEmpty
        ? 'set MOLI_REAL_SAMPLES to run real-book checks'
        : false,
  );
}
