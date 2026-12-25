import 'package:drift/drift.dart';
import 'package:drift_flutter/drift_flutter.dart';
import 'package:flutter/foundation.dart';

import 'db_file_backup.dart';
import 'tables.dart';

part 'database.g.dart';

/// Thrown when the on-device database was written by a *newer* app
/// version than this build understands (1.0.5, item 12). Opening stops
/// before any migration/write, so the data stays intact for the newer
/// build; the UI layer should catch this at startup and tell the user
/// to update the app instead of crashing or wiping the library.
class DatabaseDowngradeException implements Exception {
  const DatabaseDowngradeException({
    required this.databaseVersion,
    required this.supportedVersion,
  });

  /// Schema version found in the database file.
  final int databaseVersion;

  /// Highest schema version this build can open.
  final int supportedVersion;

  String get message =>
      '书架数据来自更新版本的茉莉（数据版本 $databaseVersion，'
      '当前应用支持到 $supportedVersion），为避免损坏数据已停止打开。'
      '请升级应用后再试，现有书籍与记录未做任何修改。';

  @override
  String toString() => message;
}

@DriftDatabase(
  tables: [
    Books,
    Chapters,
    BookAssets,
    ReadingProgresses,
    Bookmarks,
    Highlights,
    AppSettings,
  ],
)
final class AppDatabase extends _$AppDatabase {
  AppDatabase(super.e);

  /// Opens the persistent local database on Android, iOS, Windows and web.
  AppDatabase.defaults() : super(_openConnection());

  /// v6 (1.0.5): bookId indexes + unique constraints on bookmarks /
  /// highlights (with duplicate rows merged during migration). No table
  /// or column changes, so no code generation is involved; the indexes
  /// are plain SQL managed by [_ensureIndexes].
  @override
  int get schemaVersion => 6;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) async {
      await m.createAll();
      await _ensureIndexes(this);
    },
    onUpgrade: (m, from, to) async {
      if (from > to) {
        // Downgrade (older app over newer data): refuse before touching
        // anything. Drift routes downgrades through onUpgrade too.
        throw DatabaseDowngradeException(
          databaseVersion: from,
          supportedVersion: to,
        );
      }
      // Safety copy of the pre-migration file (best-effort, IO only).
      await backupDatabaseFileBeforeMigration(this, fromVersion: from);
      if (from < 2) {
        await _addColumnIfMissing(m, books, books.sourcePath);
        await _addColumnIfMissing(m, books, books.sourceBytes);
        await _addColumnIfMissing(m, chapters, chapters.locator);
      }
      if (from < 3) {
        // 1.0.3: long-press highlights. Purely additive; existing books,
        // progress and bookmarks are untouched.
        await _createTableIfMissing(m, highlights);
      }
      if (from < 4) {
        // 1.0.3: volume title pages. Existing chapters default to
        // 'chapter'; the reader also recognises legacy volume-titled
        // chapters at display time, so old books need no re-import.
        await _addColumnIfMissing(m, chapters, chapters.kind);
      }
      if (from >= 3 && from < 5) {
        // 1.0.4: cross-block highlights from drag-handle selection.
        // Nullable and purely additive; old rows read as same-block.
        // (from < 3 just created the table with the column included.)
        await _addColumnIfMissing(m, highlights, highlights.endBlockIndex);
      }
      if (from < 6) {
        // 1.0.5: indexes + unique constraints; duplicate bookmark /
        // highlight rows are merged first (see _ensureIndexes).
        await _ensureIndexes(this);
      }
    },
    beforeOpen: (details) async {
      await customStatement('PRAGMA foreign_keys = ON');
      // Self-heal: if an index is missing (interrupted migration,
      // hand-edited database), recreate it — deduplicating first when
      // a unique index has to be built. One sqlite_master lookup on
      // the normal path.
      await _ensureIndexes(this);
    },
  );
}

/// `ALTER TABLE … ADD COLUMN` guarded by `PRAGMA table_info`, so a
/// migration that was interrupted after the DDL but before the version
/// bump (or a database repaired by hand) can be re-run safely instead
/// of dying on "duplicate column name" (1.0.5, item 12).
Future<void> _addColumnIfMissing(
  Migrator m,
  TableInfo table,
  GeneratedColumn column,
) async {
  final rows = await m.database
      .customSelect('PRAGMA table_info(${table.actualTableName})')
      .get();
  final exists = rows.any((row) => row.data['name'] == column.name);
  if (!exists) await m.addColumn(table, column);
}

Future<void> _createTableIfMissing(Migrator m, TableInfo table) async {
  final rows = await m.database
      .customSelect(
        "SELECT name FROM sqlite_master WHERE type = 'table' AND name = ?",
        variables: [Variable.withString(table.actualTableName)],
      )
      .get();
  if (rows.isEmpty) await m.createTable(table);
}

/// Indexes that keep per-book queries off full table scans, plus the
/// unique constraints that make duplicate bookmarks/highlights
/// impossible at the storage layer (1.0.5, item 30). `chapters`
/// (book_id, idx), `reading_progress` (book_id PK) and `app_settings`
/// (key PK) are already covered by their keys; the unique indexes
/// below also serve as the book_id indexes for bookmarks/highlights.
///
/// The highlight key uses `coalesce(end_block_index, block_index)`
/// because NULLs are distinct in a SQLite unique index, while in this
/// schema NULL end_block_index *means* "same block".
Future<void> _ensureIndexes(AppDatabase db) async {
  final existing = <String>{
    for (final row
        in await db
            .customSelect("SELECT name FROM sqlite_master WHERE type = 'index'")
            .get())
      '${row.data['name']}',
  };

  if (!existing.contains('idx_book_assets_book_id')) {
    await db.customStatement(
      'CREATE INDEX IF NOT EXISTS idx_book_assets_book_id '
      'ON book_assets (book_id)',
    );
  }
  if (!existing.contains('uq_bookmarks_position')) {
    // Merge exact duplicates first, keeping the earliest row.
    await db.customStatement('''
      DELETE FROM bookmarks WHERE id NOT IN (
        SELECT MIN(id) FROM bookmarks
        GROUP BY book_id, chapter_index, block_index, char_offset
      )''');
    await db.customStatement(
      'CREATE UNIQUE INDEX IF NOT EXISTS uq_bookmarks_position '
      'ON bookmarks (book_id, chapter_index, block_index, char_offset)',
    );
  }
  if (!existing.contains('uq_highlights_range')) {
    // Preserve a note written on any duplicate before merging, then
    // keep the earliest row per range.
    await db.customStatement('''
      UPDATE highlights SET note = (
        SELECT h2.note FROM highlights h2
        WHERE h2.book_id = highlights.book_id
          AND h2.chapter_index = highlights.chapter_index
          AND h2.block_index = highlights.block_index
          AND h2.start_offset = highlights.start_offset
          AND coalesce(h2.end_block_index, h2.block_index) =
              coalesce(highlights.end_block_index, highlights.block_index)
          AND h2.end_offset = highlights.end_offset
          AND h2.note IS NOT NULL AND h2.note <> ''
        ORDER BY h2.id DESC LIMIT 1
      )
      WHERE note IS NULL OR note = '' ''');
    await db.customStatement('''
      DELETE FROM highlights WHERE id NOT IN (
        SELECT MIN(id) FROM highlights
        GROUP BY book_id, chapter_index, block_index, start_offset,
                 coalesce(end_block_index, block_index), end_offset
      )''');
    await db.customStatement(
      'CREATE UNIQUE INDEX IF NOT EXISTS uq_highlights_range '
      'ON highlights (book_id, chapter_index, block_index, start_offset, '
      'coalesce(end_block_index, block_index), end_offset)',
    );
  }
}

QueryExecutor _openConnection() {
  return driftDatabase(
    name: 'moli_reader',
    web: DriftWebOptions(
      sqlite3Wasm: Uri.parse('sqlite3.wasm'),
      driftWorker: Uri.parse('drift_worker.js'),
      onResult: (result) {
        debugPrint('Moli local database: ${result.chosenImplementation}');
      },
    ),
  );
}
