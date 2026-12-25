import 'dart:io';
import 'dart:isolate';

import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path/path.dart' as p;

import '../import/epub_source_channel.dart';
import '../import/diagnostic_log.dart';
import 'chapter_codec.dart';
import 'database.dart';
import 'library_repository.dart';

/// Storage governance migration (1.0.6): books imported before this
/// version may hold uncompressed chapter JSON in SQLite and, for
/// large EPUBs, a full copy of the original file inside app storage.
///
/// * [compressExistingChapters] rewrites plain chapter rows into the
///   compressed stored form in bounded chunks (compression runs in a
///   background isolate, updates are batched), then VACUUMs when the
///   freelist is worthwhile so the space actually returns to the OS.
///   Safe to re-run: already-compressed and lazy (empty) rows are
///   skipped, and each chunk is its own transaction, so an interrupted
///   migration simply resumes on the next launch.
/// * [cleanupLegacyCopies] removes app-private original copies that
///   are no longer needed: unreferenced TXT/EPUB files in the books
///   directory (TXT books never needed a retained original), while
///   EPUB copies still referenced by a shelf row are kept and
///   reported — they are the book's only copy until the user
///   re-selects the file from its external location, at which point
///   the reference replaces the copy and it can be deleted.
///
/// Neither runs automatically from here; the app shell should call
/// them once after first frame (never blocking startup frames) and
/// surface [LegacyCopyReport.keptEpubCopies] to the user.
class ChapterCompressionReport {
  const ChapterCompressionReport({
    required this.chaptersScanned,
    required this.chaptersCompressed,
    required this.bytesBefore,
    required this.bytesAfter,
    required this.vacuumed,
  });

  final int chaptersScanned;
  final int chaptersCompressed;

  /// Stored bytes (UTF-8) of the rewritten rows, before/after.
  final int bytesBefore;
  final int bytesAfter;
  final bool vacuumed;

  int get bytesSaved => bytesBefore - bytesAfter;
}

class LegacyCopyReport {
  const LegacyCopyReport({
    required this.deletedFiles,
    required this.bytesFreed,
    required this.keptEpubCopies,
  });

  final int deletedFiles;
  final int bytesFreed;

  /// Shelf EPUBs still backed by an app-private copy (no external
  /// reference yet). Kept deliberately; re-selecting the file from
  /// its real location replaces the copy with a reference.
  final List<({String bookId, String title, String path, int bytes})>
  keptEpubCopies;
}

class StorageMigration {
  StorageMigration(this.repository, {EpubSourceAccess? sourceAccess})
    : sourceAccess = sourceAccess ?? repository.sourceAccess;

  final LibraryRepository repository;
  final EpubSourceAccess sourceAccess;

  AppDatabase get _db => repository.db;

  static Future<List<(int, String, String)>> _compressChunk(
    List<(int, String)> candidates,
  ) {
    return Isolate.run(() {
      return [
        for (final (id, stored) in candidates)
          (id, stored, compressStoredChapterJson(stored)),
      ];
    });
  }

  /// Compresses plain chapter rows in chunks of [chunkRows]. Each
  /// chunk is compressed in a background isolate and written back in
  /// one transaction; [onProgress] (scanned, compressed) is called
  /// between chunks so the UI can show progress without jank.
  Future<ChapterCompressionReport> compressExistingChapters({
    int chunkRows = 200,
    void Function(int scanned, int compressed)? onProgress,
  }) async {
    var scanned = 0;
    var compressed = 0;
    var bytesBefore = 0;
    var bytesAfter = 0;
    var afterId = 0;
    while (true) {
      final page =
          await (_db.selectOnly(_db.chapters)
                ..addColumns([_db.chapters.id, _db.chapters.blocksJson])
                // SQL-side filter (1.0.6 acceptance): only plain rows
                // long enough to compress cross into Dart, so repeat
                // launches no longer haul every chapter's text.
                ..where(
                  _db.chapters.id.isBiggerThanValue(afterId) &
                      _db.chapters.blocksJson.length.isBiggerOrEqualValue(
                        chapterCompressionMinJsonChars,
                      ) &
                      _db.chapters.blocksJson
                          .like('$compressedChapterPrefix%')
                          .not(),
                )
                ..orderBy([OrderingTerm.asc(_db.chapters.id)])
                ..limit(chunkRows))
              .get();
      if (page.isEmpty) break;
      final candidates = <(int, String)>[];
      for (final row in page) {
        final id = row.read(_db.chapters.id)!;
        afterId = id;
        scanned++;
        final stored = row.read(_db.chapters.blocksJson) ?? '';
        if (stored.isEmpty || isCompressedStoredChapter(stored)) continue;
        if (stored.length < chapterCompressionMinJsonChars) continue;
        candidates.add((id, stored));
      }
      if (candidates.isNotEmpty) {
        // Compression off the UI isolate; only sendable rows cross.
        // (Static helper: an instance-method closure would capture
        // `this` and try to send the database FFI handle.)
        final rewritten = await _compressChunk(candidates);
        final changed = [
          for (final (id, before, after) in rewritten)
            if (after != before) (id, before, after),
        ];
        if (changed.isNotEmpty) {
          final applied = <(int, String, String)>[];
          await _db.transaction(() async {
            for (final (id, before, after) in changed) {
              // Compare-and-swap against the exact plaintext we sent to
              // the isolate. Compression can take time; the reader may
              // have saved an edit meanwhile. Never replace that newer
              // content with a stale compression result.
              final rows = await (_db.update(
                _db.chapters,
              )..where((t) => t.id.equals(id) & t.blocksJson.equals(before)))
                  .write(ChaptersCompanion(blocksJson: Value(after)));
              if (rows == 1) applied.add((id, before, after));
            }
          });
          for (final (_, before, after) in applied) {
            compressed++;
            bytesBefore += storedChapterBytes(before);
            bytesAfter += storedChapterBytes(after);
          }
        }
      }
      onProgress?.call(scanned, compressed);
      // Yield between chunks: migration must never starve frames.
      await Future<void>.delayed(Duration.zero);
    }
    var vacuumed = false;
    if (compressed > 0) {
      vacuumed = await _vacuumIfWorthwhile();
    }
    return ChapterCompressionReport(
      chaptersScanned: scanned,
      chaptersCompressed: compressed,
      bytesBefore: bytesBefore,
      bytesAfter: bytesAfter,
      vacuumed: vacuumed,
    );
  }

  Future<bool> _vacuumIfWorthwhile() async {
    try {
      Future<int> pragma(String name) async {
        final row = await _db.customSelect('PRAGMA $name').getSingle();
        return (row.data.values.first as num?)?.toInt() ?? 0;
      }

      final freelist = await pragma('freelist_count');
      final pageCount = await pragma('page_count');
      final pageSize = await pragma('page_size');
      // After a bulk compression the freelist is the reclaimed space;
      // a lower bar than the delete path is right here because this
      // runs once, off the critical path.
      if (freelist * pageSize > 1024 * 1024 &&
          pageCount > 0 &&
          freelist * 10 > pageCount) {
        await _db.customStatement('VACUUM');
        return true;
      }
    } catch (error) {
      // Space reclamation must never fail the migration.
      logMoliDegradation(
        'storage migration VACUUM failed',
        error,
        name: 'moli.data',
      );
    }
    return false;
  }

  /// Deletes app-private original copies that no shelf row needs:
  ///
  /// * unreferenced `.txt` files — TXT text lives in SQLite, a
  ///   retained original is pure waste (deleted regardless of age
  ///   once [orphanGrace] has passed, protecting in-flight imports);
  /// * unreferenced `.epub` files past the grace period (crash
  ///   leftovers, same rule as reconcile);
  /// * referenced EPUB copies are kept and reported in
  ///   [LegacyCopyReport.keptEpubCopies] — deleting one would lose
  ///   the book until the user re-selects it externally.
  /// Shelf EPUBs still backed by an app-private copy, with sizes.
  /// Read-only; surfaced in Settings as the release list and
  /// refreshed after imports so a fresh fallback copy (or a copy
  /// just released by re-import) is reflected immediately.
  Future<List<({String bookId, String title, String path, int bytes})>>
  keptEpubCopies() async {
    final shelf = await repository.listShelf();
    final kept = <({String bookId, String title, String path, int bytes})>[];
    for (final item in shelf) {
      final source = item.book.sourcePath;
      if (source == null || source.isEmpty) continue;
      if (sourceAccess.isExternalReference(source)) continue;
      if (item.book.format != 'epub') continue;
      var bytes = item.book.sourceBytes;
      try {
        bytes = await File(source).length();
      } catch (error) {
        // Missing copy: reconcile/rebind territory, not cleanup.
        logMoliDegradation(
          'kept-copy size probe failed (book: ${item.book.id})',
          error,
          name: 'moli.data',
          level: 500,
        );
      }
      kept.add((
        bookId: item.book.id,
        title: item.book.title,
        path: source,
        bytes: bytes,
      ));
    }
    return kept;
  }

  Future<LegacyCopyReport> cleanupLegacyCopies({
    required Directory booksDirectory,
    Duration orphanGrace = const Duration(hours: 1),
  }) async {
    final shelf = await repository.listShelf();
    final referencedPaths = <String>{};
    String normalizedPath(String path) {
      final normalized = p.normalize(File(path).absolute.path);
      // Windows file names compare case-insensitively, and Directory.list()
      // may return a different separator mix than the stored sourcePath.
      return Platform.isWindows ? normalized.toLowerCase() : normalized;
    }

    for (final item in shelf) {
      final source = item.book.sourcePath;
      if (source == null || source.isEmpty) continue;
      if (sourceAccess.isExternalReference(source)) continue;
      referencedPaths.add(normalizedPath(source));
    }
    final kept = await keptEpubCopies();
    var deleted = 0;
    var freed = 0;
    if (await booksDirectory.exists()) {
      final cutoff = DateTime.now().subtract(orphanGrace);
      await for (final entity in booksDirectory.list()) {
        if (entity is! File) continue;
        if (referencedPaths.contains(normalizedPath(entity.path))) continue;
        final lower = entity.path.toLowerCase();
        if (!lower.endsWith('.txt') && !lower.endsWith('.epub')) continue;
        try {
          final stat = await entity.stat();
          if (stat.modified.isAfter(cutoff)) continue;
          freed += stat.size;
          await entity.delete();
          deleted++;
        } catch (error) {
          // Locked/vanished file: next pass gets it.
          logMoliDegradation(
            'legacy copy cleanup skipped one file',
            error,
            name: 'moli.data',
            level: 500,
          );
        }
      }
    }
    return LegacyCopyReport(
      deletedFiles: deleted,
      bytesFreed: freed,
      keptEpubCopies: kept,
    );
  }

  /// Total stored chapter-text bytes for one book. Test seam
  /// (1.0.15 blocker fix) for storage before/after evidence;
  /// reads lengths only, never the text.
  @visibleForTesting
  Future<int> storedChapterBytesForBook(String bookId) async {
    final row = await _db
        .customSelect(
          'SELECT COALESCE(SUM(LENGTH(CAST(blocks_json AS BLOB))), 0) AS n '
          'FROM chapters WHERE book_id = ?',
          variables: [Variable.withString(bookId)],
        )
        .getSingle();
    return (row.data['n'] as num?)?.toInt() ?? 0;
  }
}
