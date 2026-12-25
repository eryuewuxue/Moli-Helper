import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/data/backup.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/import/parsed_book.dart';

/// 1.0.5 subtask A: backup pending lifecycle, restore validation,
/// unique matching + metadata, checksum, schema v6 migration,
/// repository batching / streaming search / delete vacuum / book lock.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late LibraryRepository repo;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db);
  });
  tearDown(() async => db.close());

  Future<void> addBook(
    String id, {
    String title = '茉莉集',
    String author = '作者甲',
    String fileName = '茉莉集.txt',
    int chapters = 3,
    String chapterText = '茉莉在窗边读书，雨声很轻。',
  }) {
    return repo.insertParsedBook(
      ParsedBook(
        id: id,
        title: title,
        author: author,
        format: 'txt',
        fileName: fileName,
        chapters: [
          for (var i = 0; i < chapters; i++)
            ParsedChapter(
              title: '第${i + 1}章',
              blocks: [ContentBlock.paragraph(chapterText)],
            ),
        ],
      ),
    );
  }

  Map<String, dynamic> backupJson({
    required List<Map<String, dynamic>> books,
    List<Map<String, dynamic>> progress = const [],
    List<Map<String, dynamic>> bookmarks = const [],
    List<Map<String, dynamic>> highlights = const [],
    Map<String, dynamic> settings = const {},
  }) => {
    'format': backupFormat,
    'version': backupVersion,
    'books': books,
    'progress': progress,
    'bookmarks': bookmarks,
    'highlights': highlights,
    'settings': settings,
  };

  Map<String, dynamic> bookRow(
    String id, {
    String title = '茉莉集',
    String author = '作者甲',
    String fileName = '茉莉集.txt',
    int addedAt = 1000,
    int? lastOpenedAt,
  }) => {
    'id': id,
    'title': title,
    'author': author,
    'format': 'txt',
    'fileName': fileName,
    'totalWords': 100,
    'addedAt': addedAt,
    'lastOpenedAt': lastOpenedAt,
  };

  Map<String, dynamic> highlightRow(
    String bookId, {
    int chapterIndex = 0,
    int startOffset = 0,
    int endOffset = 2,
    String? note,
  }) => {
    'bookId': bookId,
    'chapterIndex': chapterIndex,
    'blockIndex': 0,
    'startOffset': startOffset,
    'endBlockIndex': null,
    'endOffset': endOffset,
    'excerpt': '茉莉',
    'colorArgb': 0xFFFFE082,
    'note': note,
    'createdAt': 2000,
  };

  Future<String?> pendingRaw() => repo.getSetting(pendingBackupSettingKey);

  group('item 1+2: pending lifecycle', () {
    test(
      'pending cleared after apply; deleted highlight not resurrected',
      () async {
        // Backup for a book that is not imported yet.
        final backup = jsonEncode(
          backupJson(
            books: [bookRow('remote-1')],
            highlights: [highlightRow('remote-1', note: '待恢复')],
          ),
        );
        var result = await repo.importBackup(
          backup,
          mode: BackupImportMode.merge,
        );
        expect(result.pendingBooks, 1);
        expect(await pendingRaw(), isNotNull);
        expect(await repo.listAllHighlights(), isEmpty);

        // Book arrives (different id, unique title+author match).
        await addBook('local-1');
        expect(await repo.applyPendingBackupRecords(), 1);
        expect(await repo.listAllHighlights(), hasLength(1));
        // The blob must be gone, not just emptied.
        expect(await pendingRaw(), isNull);

        // User deletes the restored highlight; later imports must not
        // bring it back.
        final id = (await repo.listAllHighlights()).single.id;
        await repo.deleteHighlight(id);
        expect(await repo.applyPendingBackupRecords(), 0);
        expect(await repo.listAllHighlights(), isEmpty);
      },
    );

    test('merge keeps other pending books, replaces same book', () async {
      final backupA = jsonEncode(
        backupJson(
          books: [bookRow('x', title: '书X', fileName: 'x.txt')],
          highlights: [highlightRow('x', note: '旧')],
        ),
      );
      await repo.importBackup(backupA, mode: BackupImportMode.merge);

      // A second backup about a different missing book must not drop X.
      final backupB = jsonEncode(
        backupJson(
          books: [bookRow('y', title: '书Y', fileName: 'y.txt')],
          highlights: [highlightRow('y')],
        ),
      );
      var result = await repo.importBackup(
        backupB,
        mode: BackupImportMode.merge,
      );
      expect(result.pendingBooks, 2);

      // A newer backup for X replaces X's pending rows (no duplicate
      // old+new), Y is still kept.
      final backupC = jsonEncode(
        backupJson(
          books: [bookRow('x', title: '书X', fileName: 'x.txt')],
          highlights: [highlightRow('x', startOffset: 3, endOffset: 5)],
        ),
      );
      result = await repo.importBackup(backupC, mode: BackupImportMode.merge);
      expect(result.pendingBooks, 2);

      await addBook('local-x', title: '书X', fileName: 'x.txt');
      await repo.applyPendingBackupRecords();
      final highlights = await repo.listAllHighlights();
      expect(highlights, hasLength(1));
      expect(highlights.single.startOffset, 3);
      // Y still pending.
      expect(await pendingRaw(), isNotNull);
      final pending = jsonDecode((await pendingRaw())!) as Map;
      expect((pending['books'] as List).single['id'], 'y');
    });

    test('overwrite discards old pending; matched restore clears it', () async {
      final backupA = jsonEncode(
        backupJson(
          books: [bookRow('x', title: '书X', fileName: 'x.txt')],
          highlights: [highlightRow('x')],
        ),
      );
      await repo.importBackup(backupA, mode: BackupImportMode.merge);
      expect(await pendingRaw(), isNotNull);

      // Overwrite with an unrelated (empty) backup: pending discarded.
      final empty = jsonEncode(backupJson(books: const []));
      final result = await repo.importBackup(
        empty,
        mode: BackupImportMode.overwrite,
      );
      expect(result.pendingBooks, 0);
      expect(await pendingRaw(), isNull);

      // Even in merge mode, a restore that matches everything leaves
      // no pending blob behind.
      await addBook('local-1');
      await repo.importBackup(backupA, mode: BackupImportMode.merge);
      expect(await pendingRaw(), isNotNull); // X still missing.
      final matched = jsonEncode(
        backupJson(
          books: [bookRow('local-1')],
          highlights: [highlightRow('local-1')],
        ),
      );
      await repo.importBackup(matched, mode: BackupImportMode.merge);
      // X is unmentioned, so merge keeps it pending.
      expect(await pendingRaw(), isNotNull);
      final overwriteMatched = await repo.importBackup(
        matched,
        mode: BackupImportMode.overwrite,
      );
      expect(overwriteMatched.pendingBooks, 0);
      expect(await pendingRaw(), isNull);
    });

    test('overwrite replaces reader settings, merge keeps them', () async {
      await repo.setSetting('reader_settings', '{"fontSize":22}');
      await repo.setSetting('onboarding_completed_v1', '1');
      final noSettings = jsonEncode(backupJson(books: const []));
      await repo.importBackup(noSettings, mode: BackupImportMode.merge);
      expect(await repo.getSetting('reader_settings'), '{"fontSize":22}');
      await repo.importBackup(noSettings, mode: BackupImportMode.overwrite);
      expect(await repo.getSetting('reader_settings'), isNull);
      // Onboarding is never undone.
      expect(await repo.getSetting('onboarding_completed_v1'), '1');
    });
  });

  group('item 10+40: validation and checksum', () {
    test(
      'export carries checksum; tampering rejected; old backup ok',
      () async {
        await addBook('local-1');
        await repo.addHighlight(
          bookId: 'local-1',
          chapterIndex: 0,
          blockIndex: 0,
          startOffset: 0,
          endOffset: 2,
          excerpt: '茉莉',
          colorArgb: 0xFFFFE082,
        );
        final exported = await repo.exportBackup();
        final decoded = jsonDecode(exported) as Map<String, dynamic>;
        expect(decoded['checksum'], isA<String>());
        expect((decoded['checksum'] as String).length, 64);

        // Round-trip with checksum verifies.
        await db.delete(db.highlights).go();
        var result = await repo.importBackup(
          exported,
          mode: BackupImportMode.merge,
        );
        expect(result.highlightCount, 1);

        // Tampered payload with stale checksum is rejected, no writes.
        final tampered = Map<String, dynamic>.of(decoded);
        (tampered['highlights'] as List).first['note'] = '篡改';
        await db.delete(db.highlights).go();
        await expectLater(
          repo.importBackup(jsonEncode(tampered), mode: BackupImportMode.merge),
          throwsFormatException,
        );
        expect(await repo.listAllHighlights(), isEmpty);

        // Pre-1.0.5 backup without checksum still restores.
        final legacy = Map<String, dynamic>.of(decoded)..remove('checksum');
        result = await repo.importBackup(
          jsonEncode(legacy),
          mode: BackupImportMode.merge,
        );
        expect(result.highlightCount, 1);
      },
    );

    test('size and row-count limits reject before any write', () async {
      await addBook('local-1');
      final backup = jsonEncode(
        backupJson(
          books: [bookRow('local-1')],
          highlights: [highlightRow('local-1')],
        ),
      );
      await expectLater(
        applyBackupJson(
          db,
          backup,
          mode: BackupImportMode.merge,
          maxJsonChars: 16,
        ),
        throwsFormatException,
      );
      expect(await repo.listAllHighlights(), isEmpty);

      final tooManyBooks = jsonEncode(
        backupJson(
          books: [
            for (var i = 0; i <= backupMaxBooks; i++)
              bookRow('b$i', title: '书$i', fileName: 'b$i.txt'),
          ],
        ),
      );
      await expectLater(
        repo.importBackup(tooManyBooks, mode: BackupImportMode.merge),
        throwsFormatException,
      );
    });

    test('bad indexes skipped, valid rows applied, counts reported', () async {
      await addBook('local-1');
      final backup = jsonEncode(
        backupJson(
          books: [bookRow('local-1')],
          highlights: [
            highlightRow('local-1'), // valid
            highlightRow('local-1', chapterIndex: -1),
            highlightRow('local-1', startOffset: 5, endOffset: 5),
            highlightRow('local-1', startOffset: 0, endOffset: 999999999),
            highlightRow('ghost-book'), // not listed in backup
          ],
          bookmarks: [
            {
              'bookId': 'local-1',
              'chapterIndex': 0,
              'blockIndex': 0,
              'charOffset': -3,
              'chapterTitle': '第一章',
              'excerpt': '茉莉',
              'createdAt': 2000,
            },
          ],
          progress: [
            {
              'bookId': 'local-1',
              'chapterIndex': 1.5, // non-integral index
              'blockIndex': 0,
              'charOffset': 0,
              'percent': 0.5,
              'finished': false,
              'updatedAt': 2000,
            },
          ],
        ),
      );
      final result = await repo.importBackup(
        backup,
        mode: BackupImportMode.merge,
      );
      expect(result.highlightCount, 1);
      expect(result.bookmarkCount, 0);
      expect(result.progressCount, 0);
      expect(result.skippedRows, 6);
      expect(result.summary, contains('已跳过'));
    });

    test('settings whitelist: unknown keys and bad values ignored', () async {
      await repo.setSetting('onboarding_completed_v1', '1');
      final backup = jsonEncode(
        backupJson(
          books: const [],
          settings: {
            'reader_settings': '{"fontSize":20}',
            'onboarding_completed_v1': '0', // must not un-complete
            'pending_backup_records_v1': '{"evil":true}',
            'book_fonts:local-1': '[]',
            'totally_unknown': 'x',
          },
        ),
      );
      final result = await repo.importBackup(
        backup,
        mode: BackupImportMode.merge,
      );
      expect(await repo.getSetting('reader_settings'), '{"fontSize":20}');
      expect(await repo.getSetting('onboarding_completed_v1'), '1');
      expect(await repo.getSetting('totally_unknown'), isNull);
      expect(await repo.getSetting('book_fonts:local-1'), isNull);
      expect(await pendingRaw(), isNull);
      expect(result.skippedRows, 3);

      // Non-string setting value is skipped, not stringified.
      final badValue = jsonEncode(
        backupJson(books: const [], settings: {'reader_settings': 42}),
      );
      await repo.importBackup(badValue, mode: BackupImportMode.merge);
      expect(await repo.getSetting('reader_settings'), '{"fontSize":20}');
    });
  });

  group('item 29: unique matching + shelf metadata', () {
    test(
      'ambiguous title+author stays pending; file name disambiguates',
      () async {
        await addBook('local-a', fileName: 'a.txt');
        await addBook('local-b', fileName: 'b.txt');
        // Same title+author as both locals, file name matches neither.
        final ambiguous = jsonEncode(
          backupJson(
            books: [bookRow('remote', fileName: 'c.txt')],
            highlights: [highlightRow('remote')],
          ),
        );
        var result = await repo.importBackup(
          ambiguous,
          mode: BackupImportMode.merge,
        );
        expect(result.matchedBooks, 0);
        expect(result.pendingBooks, 1);
        expect(await repo.listAllHighlights(), isEmpty);

        // File name uniquely identifies local-b.
        final byFile = jsonEncode(
          backupJson(
            books: [bookRow('remote', fileName: 'b.txt')],
            highlights: [highlightRow('remote')],
          ),
        );
        result = await repo.importBackup(byFile, mode: BackupImportMode.merge);
        expect(result.matchedBooks, 1);
        final highlights = await repo.listAllHighlights();
        expect(highlights.single.bookId, 'local-b');
        expect(await pendingRaw(), isNull);
      },
    );

    test('two backup books claiming one local book: neither matches', () async {
      await addBook('local-1');
      final backup = jsonEncode(
        backupJson(
          books: [bookRow('remote-1'), bookRow('remote-2')],
          highlights: [highlightRow('remote-1'), highlightRow('remote-2')],
        ),
      );
      final result = await repo.importBackup(
        backup,
        mode: BackupImportMode.merge,
      );
      expect(result.matchedBooks, 0);
      expect(result.pendingBooks, 2);
      expect(await repo.listAllHighlights(), isEmpty);
    });

    test('addedAt earliest wins, lastOpenedAt latest wins', () async {
      await addBook('local-1');
      final before = (await repo.getBook('local-1'))!;
      final backup = jsonEncode(
        backupJson(
          books: [
            bookRow(
              'local-1',
              addedAt: before.addedAt - 100000,
              lastOpenedAt: before.addedAt + 500000,
            ),
          ],
        ),
      );
      await repo.importBackup(backup, mode: BackupImportMode.merge);
      final after = (await repo.getBook('local-1'))!;
      expect(after.addedAt, before.addedAt - 100000);
      expect(after.lastOpenedAt, before.addedAt + 500000);

      // A backup with later addedAt / earlier lastOpenedAt changes
      // nothing.
      final backup2 = jsonEncode(
        backupJson(
          books: [
            bookRow(
              'local-1',
              addedAt: before.addedAt + 999999,
              lastOpenedAt: 1000,
            ),
          ],
        ),
      );
      await repo.importBackup(backup2, mode: BackupImportMode.merge);
      final after2 = (await repo.getBook('local-1'))!;
      expect(after2.addedAt, after.addedAt);
      expect(after2.lastOpenedAt, after.lastOpenedAt);
    });
  });

  group('item 12+30: schema v6 migration', () {
    const v5Schema = '''
      CREATE TABLE books (id TEXT NOT NULL PRIMARY KEY, title TEXT NOT NULL,
        author TEXT NOT NULL DEFAULT '佚名', format TEXT NOT NULL,
        file_name TEXT NOT NULL, cover_asset_id INTEGER,
        total_words INTEGER NOT NULL DEFAULT 0, added_at INTEGER NOT NULL,
        last_opened_at INTEGER, source_path TEXT,
        source_bytes INTEGER NOT NULL DEFAULT 0);
      CREATE TABLE chapters (id INTEGER PRIMARY KEY AUTOINCREMENT,
        book_id TEXT NOT NULL REFERENCES books(id) ON DELETE CASCADE,
        idx INTEGER NOT NULL, title TEXT NOT NULL, blocks_json TEXT NOT NULL,
        word_count INTEGER NOT NULL DEFAULT 0, locator TEXT,
        kind TEXT NOT NULL DEFAULT 'chapter', UNIQUE(book_id, idx));
      CREATE TABLE book_assets (id INTEGER PRIMARY KEY AUTOINCREMENT,
        book_id TEXT NOT NULL REFERENCES books(id) ON DELETE CASCADE,
        mime_type TEXT NOT NULL, bytes BLOB NOT NULL);
      CREATE TABLE reading_progress (book_id TEXT NOT NULL PRIMARY KEY
        REFERENCES books(id) ON DELETE CASCADE,
        chapter_index INTEGER NOT NULL DEFAULT 0,
        block_index INTEGER NOT NULL DEFAULT 0,
        char_offset INTEGER NOT NULL DEFAULT 0,
        percent REAL NOT NULL DEFAULT 0,
        finished INTEGER NOT NULL DEFAULT 0,
        updated_at INTEGER NOT NULL);
      CREATE TABLE bookmarks (id INTEGER PRIMARY KEY AUTOINCREMENT,
        book_id TEXT NOT NULL REFERENCES books(id) ON DELETE CASCADE,
        chapter_index INTEGER NOT NULL, block_index INTEGER NOT NULL,
        char_offset INTEGER NOT NULL, chapter_title TEXT NOT NULL,
        excerpt TEXT NOT NULL, created_at INTEGER NOT NULL);
      CREATE TABLE highlights (id INTEGER PRIMARY KEY AUTOINCREMENT,
        book_id TEXT NOT NULL REFERENCES books(id) ON DELETE CASCADE,
        chapter_index INTEGER NOT NULL, block_index INTEGER NOT NULL,
        start_offset INTEGER NOT NULL, end_block_index INTEGER,
        end_offset INTEGER NOT NULL, excerpt TEXT NOT NULL,
        color_argb INTEGER NOT NULL, note TEXT,
        created_at INTEGER NOT NULL);
      CREATE TABLE app_settings (key TEXT NOT NULL PRIMARY KEY,
        value TEXT NOT NULL);
    ''';

    test('v5->v6 dedupes, preserves notes, creates indexes', () async {
      final oldDb = AppDatabase(
        NativeDatabase.memory(
          setup: (raw) {
            raw.execute('''
              $v5Schema
              INSERT INTO books (id, title, format, file_name, added_at)
                VALUES ('b1', '旧书', 'txt', '旧书.txt', 1);
              INSERT INTO bookmarks (book_id, chapter_index, block_index,
                char_offset, chapter_title, excerpt, created_at)
                VALUES ('b1', 0, 0, 0, '第一章', '旧', 1),
                       ('b1', 0, 0, 0, '第一章', '旧', 2),
                       ('b1', 1, 0, 0, '第二章', '书', 3);
              INSERT INTO highlights (book_id, chapter_index, block_index,
                start_offset, end_block_index, end_offset, excerpt,
                color_argb, note, created_at)
                VALUES ('b1', 0, 0, 0, NULL, 2, '旧书', 123, NULL, 1),
                       ('b1', 0, 0, 0, NULL, 2, '旧书', 456, '保留这条笔记', 2),
                       ('b1', 0, 0, 0, 0, 2, '旧书', 789, NULL, 3);
              PRAGMA user_version = 5;
            ''');
          },
        ),
      );
      addTearDown(oldDb.close);
      final oldRepo = LibraryRepository(oldDb);
      expect((await oldRepo.getBook('b1'))!.title, '旧书');
      // Duplicate bookmarks merged; distinct one kept.
      expect(await oldRepo.listBookmarks('b1'), hasLength(2));
      // All three highlight rows are the same range (NULL end block ==
      // explicit same block): merged to one, note preserved.
      final highlights = await oldRepo.listAllHighlights();
      expect(highlights, hasLength(1));
      expect(highlights.single.note, '保留这条笔记');

      final indexes = await oldDb
          .customSelect("SELECT name FROM sqlite_master WHERE type = 'index'")
          .get();
      final names = {for (final r in indexes) '${r.data['name']}'};
      expect(
        names,
        containsAll([
          'idx_book_assets_book_id',
          'uq_bookmarks_position',
          'uq_highlights_range',
        ]),
      );

      // Unique constraints bite at the storage layer now.
      final dupId = await oldRepo.addBookmark(
        bookId: 'b1',
        chapterIndex: 0,
        blockIndex: 0,
        charOffset: 0,
        chapterTitle: '第一章',
        excerpt: '旧',
      );
      expect(await oldRepo.listBookmarks('b1'), hasLength(2));
      expect(dupId, (await oldRepo.listBookmarks('b1')).last.id);
    });

    test('partially migrated v4 (kind already added) re-runs safely', () async {
      final oldDb = AppDatabase(
        NativeDatabase.memory(
          setup: (raw) {
            raw.execute('''
              $v5Schema
              INSERT INTO books (id, title, format, file_name, added_at)
                VALUES ('b1', '旧书', 'txt', '旧书.txt', 1);
              PRAGMA user_version = 4;
            ''');
          },
        ),
      );
      addTearDown(oldDb.close);
      final oldRepo = LibraryRepository(oldDb);
      // chapters.kind and highlights.end_block_index already exist in
      // this fixture although user_version says 4: pragma-guarded
      // addColumn must not throw "duplicate column".
      expect((await oldRepo.getBook('b1'))!.title, '旧书');
      await oldRepo.addHighlight(
        bookId: 'b1',
        chapterIndex: 0,
        blockIndex: 0,
        startOffset: 0,
        endOffset: 1,
        excerpt: '旧',
        colorArgb: 0xFFFFE082,
      );
      expect(await oldRepo.listAllHighlights(), hasLength(1));
    });

    test('downgrade refused with clear exception, data untouched', () async {
      final futureDb = AppDatabase(
        NativeDatabase.memory(
          setup: (raw) {
            raw.execute('PRAGMA user_version = 99;');
          },
        ),
      );
      addTearDown(futureDb.close);
      final futureRepo = LibraryRepository(futureDb);
      await expectLater(
        futureRepo.getBook('anything'),
        throwsA(
          isA<DatabaseDowngradeException>().having(
            (e) => e.message,
            'message',
            contains('升级应用'),
          ),
        ),
      );
    });

    test('pre-migration file copy is made before upgrading', () async {
      final dir = await Directory.systemTemp.createTemp('moli_migration_');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/library.db');

      // Create a current-schema file with one book, then rewind its
      // user_version to 5 (dropping v6 indexes) to simulate a 1.0.4
      // database on disk.
      final first = AppDatabase(NativeDatabase(file));
      await LibraryRepository(first).insertParsedBook(
        ParsedBook(
          id: 'b1',
          title: '旧书',
          author: '甲',
          format: 'txt',
          fileName: '旧书.txt',
          chapters: [
            ParsedChapter(
              title: '第一章',
              blocks: [const ContentBlock.paragraph('旧书正文')],
            ),
          ],
        ),
      );
      await first.close();

      final second = AppDatabase(
        NativeDatabase(
          file,
          setup: (raw) {
            raw.execute('''
              DROP INDEX IF EXISTS uq_bookmarks_position;
              DROP INDEX IF EXISTS uq_highlights_range;
              DROP INDEX IF EXISTS idx_book_assets_book_id;
              PRAGMA user_version = 5;
            ''');
          },
        ),
      );
      addTearDown(second.close);
      final secondRepo = LibraryRepository(second);
      expect((await secondRepo.getBook('b1'))!.title, '旧书');
      final backupFile = File('${file.path}.pre-migration-v5.bak');
      expect(await backupFile.exists(), isTrue);
      expect(await backupFile.length(), greaterThan(0));
    });
  });

  group('item 30: repository', () {
    test('duplicate bookmark/highlight return existing row', () async {
      await addBook('local-1');
      final first = await repo.addBookmark(
        bookId: 'local-1',
        chapterIndex: 0,
        blockIndex: 0,
        charOffset: 0,
        chapterTitle: '第一章',
        excerpt: '茉莉',
      );
      final second = await repo.addBookmark(
        bookId: 'local-1',
        chapterIndex: 0,
        blockIndex: 0,
        charOffset: 0,
        chapterTitle: '第一章',
        excerpt: '茉莉',
      );
      expect(second, first);
      expect(await repo.listBookmarks('local-1'), hasLength(1));
    });

    test('10k-chapter import: batch insert, indexes, asset remap', () async {
      final stopwatch = Stopwatch()..start();
      await repo.insertParsedBook(
        ParsedBook(
          id: 'big',
          title: '万章书',
          author: '甲',
          format: 'epub',
          fileName: 'big.epub',
          coverAssetIndex: 0,
          assets: [
            ParsedAsset(
              bytes: Uint8List.fromList([1, 2, 3]),
              mimeType: 'image/jpeg',
            ),
          ],
          chapters: [
            for (var i = 0; i < 10000; i++)
              ParsedChapter(
                title: '第${i + 1}章',
                blocks: [ContentBlock.paragraph('第${i + 1}章正文，茉莉。')],
              ),
          ],
        ),
      );
      stopwatch.stop();
      final metas = await repo.getChapterMetas('big');
      expect(metas, hasLength(10000));
      expect(metas.first.index, 0);
      expect(metas.last.index, 9999);
      expect(metas.last.title, '第10000章');
      final book = (await repo.getBook('big'))!;
      expect(book.coverAssetId, isNotNull);
      expect(
        (await repo.getAssetBytesForIds([
          book.coverAssetId!,
        ]))[book.coverAssetId!],
        [1, 2, 3],
      );
      // Generous ceiling: the old O(n^2) indexOf + per-row inserts
      // were the regression this guards; batch insert is far below.
      expect(stopwatch.elapsed, lessThan(const Duration(seconds: 20)));
    });

    test(
      'streaming search: order, limit, cancel across many chapters',
      () async {
        await repo.insertParsedBook(
          ParsedBook(
            id: 'searchable',
            title: '搜索书',
            author: '甲',
            format: 'txt',
            fileName: 's.txt',
            chapters: [
              for (var i = 0; i < 500; i++)
                ParsedChapter(
                  title: '第${i + 1}章',
                  blocks: [
                    ContentBlock.paragraph(
                      i % 100 == 0 ? '这里有茉莉花开。' : '平平无奇的正文内容。',
                    ),
                  ],
                ),
            ],
          ),
        );
        final book = (await repo.getBook('searchable'))!;
        final hits = await repo.searchInBook(book, '茉莉');
        expect(hits.map((h) => h.chapterIndex), [0, 100, 200, 300, 400]);

        final limited = await repo.searchInBook(book, '茉莉', limit: 2);
        expect(limited.map((h) => h.chapterIndex), [0, 100]);

        var checks = 0;
        final cancelled = await repo.searchInBook(
          book,
          '茉莉',
          shouldCancel: () => ++checks > 1,
        );
        expect(cancelled.length, lessThan(5));
      },
    );

    test('deleteBook vacuums when freelist is large', () async {
      // ~16 MiB asset so the freelist clears the vacuum threshold.
      await repo.insertParsedBook(
        ParsedBook(
          id: 'fat',
          title: '大书',
          author: '甲',
          format: 'epub',
          fileName: 'fat.epub',
          assets: [
            ParsedAsset(
              bytes: Uint8List(16 * 1024 * 1024),
              mimeType: 'image/jpeg',
            ),
          ],
          chapters: [
            ParsedChapter(
              title: '第一章',
              blocks: [const ContentBlock.paragraph('正文')],
            ),
          ],
        ),
      );
      Future<int> pageCount() async {
        final row = await db.customSelect('PRAGMA page_count').getSingle();
        return (row.data.values.first as num).toInt();
      }

      final before = await pageCount();
      await repo.deleteBook('fat');
      final after = await pageCount();
      expect(await repo.getBook('fat'), isNull);
      expect(after, lessThan(before ~/ 2));
    });

    test('withBookLock serialises same book, not other books', () async {
      final order = <String>[];
      Future<void> task(String name, int ms) =>
          repo.withBookLock('b1', () async {
            order.add('$name-start');
            await Future<void>.delayed(Duration(milliseconds: ms));
            order.add('$name-end');
          });
      final other = repo.withBookLock('b2', () async {
        order.add('other');
      });
      await Future.wait([task('a', 30), task('b', 0), other]);
      expect(order.indexOf('a-end'), lessThan(order.indexOf('b-start')));
      expect(order, contains('other'));

      // deleteBook inside the lock with assumeLocked does not deadlock.
      await addBook('local-1');
      await repo
          .withBookLock(
            'local-1',
            () => repo.deleteBook('local-1', assumeLocked: true),
          )
          .timeout(const Duration(seconds: 5));
      expect(await repo.getBook('local-1'), isNull);
    });
  });

  group('item 3: broken-book self-heal', () {
    test(
      'missing lazy source: row removed, records preserved, reimport restores',
      () async {
        await addBook('healthy-1', title: '好书', fileName: '好书.txt');
        // Broken lazy EPUB: row + chapter, source file never landed.
        await db
            .into(db.books)
            .insert(
              BooksCompanion.insert(
                id: 'broken-1',
                title: '坏书',
                author: const Value('作者乙'),
                format: 'epub',
                fileName: '坏书.epub',
                addedAt: 1000,
                sourcePath: const Value('/nonexistent/moli/broken-1.epub'),
              ),
            );
        await db
            .into(db.chapters)
            .insert(
              ChaptersCompanion.insert(
                bookId: 'broken-1',
                idx: 0,
                title: '第一章',
                blocksJson: '',
                locator: const Value('OEBPS/ch1.xhtml'),
              ),
            );
        await repo.saveProgress(
          bookId: 'broken-1',
          chapterIndex: 0,
          blockIndex: 0,
          charOffset: 5,
          percent: 0.5,
          finished: false,
        );
        await repo.addHighlight(
          bookId: 'broken-1',
          chapterIndex: 0,
          blockIndex: 0,
          startOffset: 0,
          endOffset: 2,
          excerpt: '坏书',
          colorArgb: 0xFFFFE082,
        );

        final report = await repo.reconcileBrokenBooks();
        expect(report.brokenBooksRemoved, 1);
        expect(report.preservedRecords, 2);
        expect(await repo.getBook('broken-1'), isNull);
        expect(await repo.getBook('healthy-1'), isNotNull);
        expect(await pendingRaw(), isNotNull);

        // Re-import the same book: no duplicate refusal, records return.
        await addBook('broken-1', title: '坏书', fileName: '坏书.epub');
        expect(await repo.applyPendingBackupRecords(), 1);
        expect((await repo.getProgress('broken-1'))?.percent, 0.5);
        expect(await repo.listHighlights('broken-1'), hasLength(1));
        expect(await pendingRaw(), isNull);
      },
    );

    test('zero-chapter row is broken; orphan files pruned by grace', () async {
      await db
          .into(db.books)
          .insert(
            BooksCompanion.insert(
              id: 'empty-1',
              title: '空书',
              format: 'txt',
              fileName: '空书.txt',
              addedAt: 1000,
            ),
          );
      final dir = await Directory.systemTemp.createTemp('moli_orphan_');
      addTearDown(() => dir.delete(recursive: true));
      final oldOrphan = File('${dir.path}/old.epub');
      await oldOrphan.writeAsBytes([1, 2, 3]);
      await oldOrphan.setLastModified(
        DateTime.now().subtract(const Duration(days: 2)),
      );
      final freshOrphan = File('${dir.path}/fresh.epub');
      await freshOrphan.writeAsBytes([4, 5]);

      final report = await repo.reconcileBrokenBooks(sourceDirectory: dir);
      expect(report.brokenBooksRemoved, 1);
      expect(report.orphanFilesRemoved, 1);
      expect(await oldOrphan.exists(), isFalse);
      expect(await freshOrphan.exists(), isTrue);
    });
  });
}
