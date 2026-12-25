// A组数据安全修复回归：
// P0 换封面误删正文图 / 坏书重导入丢进度划线 / 词典 ACTION_DEFINE
//    queries / EPUB zip-bomb 预算先验（verify:false）
// P1 备份映射合并（两本备份书撞同一本地本）/ 备份主题+菜单设置白名单
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/data/backup.dart';
import 'package:moli_reader/data/chapter_codec.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/import/epub_parser.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:moli_reader/import/parsed_book.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late LibraryRepository repo;
  late ImportService service;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db);
    service = ImportService(repo);
  });
  tearDown(() async => db.close());

  /// Seeds a book whose cover is assets[0]; [blocks] reference assets
  /// by index (the repository remaps them to database ids).
  Future<int> seedCoverBook(
    String id, {
    required List<ContentBlock> blocks,
    int assetCount = 1,
  }) async {
    await repo.insertParsedBook(
      ParsedBook(
        id: id,
        title: '封面书',
        author: '作者甲',
        format: 'epub',
        fileName: '封面书.epub',
        chapters: [ParsedChapter(title: '第一章', blocks: blocks)],
        assets: [
          for (var i = 0; i < assetCount; i++)
            ParsedAsset(
              bytes: Uint8List.fromList([i + 1, i + 2, i + 3]),
              mimeType: 'image/png',
            ),
        ],
        coverAssetIndex: 0,
      ),
    );
    return (await repo.getBook(id))!.coverAssetId!;
  }

  Future<void> replaceCover(String id) => repo.setBookCover(
    id,
    bytes: Uint8List.fromList([9, 9, 9]),
    mimeType: 'image/jpeg',
  );

  group('P0 换封面不删正文图', () {
    test('plain chapter image block (a key) keeps old cover asset', () async {
      final oldId = await seedCoverBook('a1', blocks: [ContentBlock.image(0)]);
      await replaceCover('a1');
      expect(
        (await repo.getAssetBytesForIds([oldId]))[oldId],
        isNotNull,
        reason: '正文插图仍引用旧封面资产，删了就断图',
      );
    });

    test('background asset (ba key) keeps old cover asset', () async {
      final oldId = await seedCoverBook(
        'a2',
        blocks: [ContentBlock.paragraph('正文', backgroundAssetId: 0)],
      );
      await replaceCover('a2');
      expect((await repo.getAssetBytesForIds([oldId]))[oldId], isNotNull);
    });

    test('compressed chapter reference keeps old cover asset', () async {
      final oldId = await seedCoverBook(
        'a3',
        blocks: [
          ContentBlock.paragraph('茉莉在窗边读书，雨声很轻。' * 400),
          ContentBlock.image(0),
        ],
      );
      final stored = (await db.select(db.chapters).getSingle()).blocksJson;
      expect(
        isCompressedStoredChapter(stored),
        isTrue,
        reason: '前置条件：章节须为压缩存储（LIKE 看不见引用）',
      );
      await replaceCover('a3');
      expect((await repo.getAssetBytesForIds([oldId]))[oldId], isNotNull);
    });

    test('undecodable compressed chapter conservatively keeps asset', () async {
      final oldId = await seedCoverBook(
        'a4',
        blocks: [ContentBlock.paragraph('正文')],
      );
      await (db.update(db.chapters)..where((t) => t.bookId.equals('a4'))).write(
        ChaptersCompanion(
          blocksJson: Value('$compressedChapterPrefix!!!broken!!!'),
        ),
      );
      await replaceCover('a4');
      expect(
        (await repo.getAssetBytesForIds([oldId]))[oldId],
        isNotNull,
        reason: '解不开就保守不删',
      );
    });

    test('cover-only asset is still reclaimed (digit boundary)', () async {
      // Cover is asset id 1; the chapter references only asset id 12.
      // A boundary-less `"a":1` search would false-match `"a":12`
      // and keep the cover-only row forever.
      final oldId = await seedCoverBook(
        'a5',
        blocks: [ContentBlock.image(11)],
        assetCount: 12,
      );
      expect(oldId, 1, reason: '前置条件：新库首个资产 id 为 1');
      await replaceCover('a5');
      expect((await repo.getAssetBytesForIds([oldId]))[oldId], isNull);
      expect((await repo.getAssetBytesForIds([12]))[12], isNotNull);
    });
  });

  group('P0 坏书重导入保留进度/书签/划线', () {
    test('broken TXT re-import backfills records from pending', () async {
      const text = '第一章 初见\n窗外的雨下了一整夜。\n第二章 再会\n春天来了。';
      final bytes = Uint8List.fromList(utf8.encode(text));
      final first = await service.importFileData(
        ImportFileData(name: '雨季.txt', bytes: bytes),
      );
      expect(first.status, ImportStatus.imported, reason: first.message);
      final bookId = first.bookId!;
      await repo.saveProgress(
        bookId: bookId,
        chapterIndex: 1,
        blockIndex: 0,
        charOffset: 3,
        percent: 0.5,
        finished: false,
      );
      await repo.addBookmark(
        bookId: bookId,
        chapterIndex: 1,
        blockIndex: 0,
        charOffset: 0,
        chapterTitle: '第二章 再会',
        excerpt: '春天来了',
      );
      await repo.addHighlight(
        bookId: bookId,
        chapterIndex: 0,
        blockIndex: 0,
        startOffset: 0,
        endOffset: 2,
        excerpt: '窗外',
        colorArgb: 0xFFFFE082,
        note: '笔记',
      );
      // Damage: chapter rows gone -> broken eager copy.
      await db.customStatement('DELETE FROM chapters WHERE book_id = ?', [
        bookId,
      ]);

      final healed = await service.importFileData(
        ImportFileData(name: '雨季.txt', bytes: bytes),
      );
      expect(healed.status, ImportStatus.imported, reason: healed.message);
      expect(await repo.getChapterMetas(bookId), hasLength(2));
      expect((await repo.getProgress(bookId))?.percent, 0.5);
      expect(await repo.listBookmarks(bookId), hasLength(1));
      final highlights = await repo.listHighlights(bookId);
      expect(highlights, hasLength(1));
      expect(highlights.single.note, '笔记');
      expect(
        await repo.getSetting(pendingBackupSettingKey),
        isNull,
        reason: '回填后 pending 应清空，不复活已删记录',
      );
    });

    test('preserve with no local records does not wipe pending', () async {
      // A backup left pending records for a book not yet shelved;
      // then a record-less broken copy of it is preserved ahead of
      // re-import. The pending highlight must survive.
      final backup = {
        'format': backupFormat,
        'version': backupVersion,
        'books': [
          {
            'id': 'pending-1',
            'title': '待回填',
            'author': '作者甲',
            'format': 'txt',
            'fileName': '待回填.txt',
            'totalWords': 100,
            'addedAt': 1000,
          },
        ],
        'progress': const [],
        'bookmarks': const [],
        'highlights': [
          {
            'bookId': 'pending-1',
            'chapterIndex': 0,
            'blockIndex': 0,
            'startOffset': 0,
            'endOffset': 2,
            'excerpt': '待回',
            'colorArgb': 0xFFFFE082,
            'note': null,
            'createdAt': 1000,
          },
        ],
        'settings': const <String, dynamic>{},
      };
      await applyBackupJson(
        db,
        jsonEncode(backup),
        mode: BackupImportMode.merge,
      );
      expect(await repo.getSetting(pendingBackupSettingKey), isNotNull);

      await repo.insertParsedBook(
        ParsedBook(
          id: 'pending-1',
          title: '待回填',
          author: '作者甲',
          format: 'txt',
          fileName: '待回填.txt',
          chapters: [
            ParsedChapter(title: '第一章', blocks: [ContentBlock.paragraph('正文')]),
          ],
        ),
      );
      expect(await repo.preserveBookRecordsAsPending('pending-1'), 0);
      await repo.deleteBook('pending-1');
      await repo.insertParsedBook(
        ParsedBook(
          id: 'pending-1',
          title: '待回填',
          author: '作者甲',
          format: 'txt',
          fileName: '待回填.txt',
          chapters: [
            ParsedChapter(title: '第一章', blocks: [ContentBlock.paragraph('正文')]),
          ],
        ),
      );
      expect(await repo.applyPendingBackupRecords(), 1);
      expect(await repo.listHighlights('pending-1'), hasLength(1));
    });
  });

  group('P0 zip-bomb 预算先验 / 词典 queries', () {
    test('budget rejects before CRC verification inflates entries', () {
      // Oversized entry with a deliberately wrong CRC: if the
      // decoder verified (inflated) first, this would surface as a
      // generic unzip failure; budget-first must reject it as
      // tooLarge from the central directory alone.
      final archive = Archive()
        ..add(
          ArchiveFile.bytes(
            'bomb.bin',
            Uint8List(EpubArchiveBudget.eager.maxEntryBytes + 1),
          ),
        );
      final bytes = ZipEncoder().encodeBytes(archive);
      void patchCrc(int b2, int b3, int crcOffset) {
        for (var i = 0; i + 4 <= bytes.length; i++) {
          if (bytes[i] == 0x50 &&
              bytes[i + 1] == 0x4B &&
              bytes[i + 2] == b2 &&
              bytes[i + 3] == b3) {
            bytes.setRange(i + crcOffset, i + crcOffset + 4, [
              0xEF,
              0xBE,
              0xAD,
              0xDE,
            ]);
            return;
          }
        }
        fail('zip header not found');
      }

      patchCrc(0x03, 0x04, 14); // local file header PK\x03\x04 CRC
      patchCrc(0x01, 0x02, 16); // central directory PK\x01\x02 CRC
      expect(
        () => EpubParser.parse(
          bytes: bytes,
          fileName: 'bomb.epub',
          fileHash: 'x',
        ),
        throwsA(
          isA<BookImportException>().having(
            (e) => e.kind,
            'kind',
            BookImportFailureKind.tooLarge,
          ),
        ),
      );
    });

    test('manifest declares ACTION_DEFINE in <queries>', () {
      final manifest = File('android/app/src/main/AndroidManifest.xml')
          .readAsStringSync();
      final queries = manifest.substring(
        manifest.indexOf('<queries>'),
        manifest.indexOf('</queries>'),
      );
      expect(queries, contains('android.intent.action.DEFINE'));
      expect(queries, contains('android.intent.action.PROCESS_TEXT'));
    });
  });

  group('P1 备份映射不合并 / 设置白名单', () {
    test('fuzzy backup book cannot merge into exact-matched local', () async {
      await repo.insertParsedBook(
        ParsedBook(
          id: 'local-1',
          title: '茉莉集',
          author: '作者甲',
          format: 'txt',
          fileName: '茉莉集.txt',
          chapters: [
            ParsedChapter(title: '第一章', blocks: [ContentBlock.paragraph('正文')]),
          ],
        ),
      );
      Map<String, dynamic> bookRow(String id) => {
        'id': id,
        'title': '茉莉集',
        'author': '作者甲',
        'format': 'txt',
        'fileName': '茉莉集.txt',
        'totalWords': 100,
        'addedAt': 1000,
      };
      Map<String, dynamic> highlightRow(String bookId, String excerpt) => {
        'bookId': bookId,
        'chapterIndex': 0,
        'blockIndex': 0,
        'startOffset': 0,
        'endOffset': 2,
        'excerpt': excerpt,
        'colorArgb': 0xFFFFE082,
        'note': null,
        'createdAt': 1000,
      };
      // Fuzzy book listed first: exact-id claim must still win and
      // the fuzzy book must stay pending, not merge its highlight.
      final backup = {
        'format': backupFormat,
        'version': backupVersion,
        'books': [bookRow('other'), bookRow('local-1')],
        'progress': const [],
        'bookmarks': const [],
        'highlights': [
          highlightRow('other', '模糊'),
          highlightRow('local-1', '精确'),
        ],
        'settings': const <String, dynamic>{},
      };
      final result = await applyBackupJson(
        db,
        jsonEncode(backup),
        mode: BackupImportMode.merge,
      );
      expect(result.matchedBooks, 1);
      expect(result.pendingBooks, 1);
      final highlights = await repo.listHighlights('local-1');
      expect(highlights, hasLength(1));
      expect(highlights.single.excerpt, '精确');
    });

    test('appearance + reader menu prefs round-trip in backup', () async {
      await repo.setSetting('appearance_mode', 'dark');
      await repo.setSetting(
        'reader_menu_prefs_v1',
        '{"keepScreenOn":true,"volumeKeyTurn":false}',
      );
      await repo.setSetting('not_whitelisted_key', 'secret');
      final exported = await repo.exportBackup();
      expect(exported, contains('appearance_mode'));
      expect(exported, contains('reader_menu_prefs_v1'));
      expect(exported, isNot(contains('not_whitelisted_key')));

      await repo.setSetting('appearance_mode', 'light');
      await repo.setSetting('reader_menu_prefs_v1', '{}');
      await repo.importBackup(exported, mode: BackupImportMode.merge);
      expect(await repo.getSetting('appearance_mode'), 'dark');
      expect(
        await repo.getSetting('reader_menu_prefs_v1'),
        '{"keepScreenOn":true,"volumeKeyTurn":false}',
      );
    });
  });
}
