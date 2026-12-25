import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/data/storage_migration.dart';
import 'package:moli_reader/features/library/settings_screen.dart';
import 'package:moli_reader/features/reader/reader_screen.dart';
import 'package:moli_reader/import/parsed_book.dart';

void main() {
  late AppDatabase db;
  late LibraryRepository repo;
  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db);
  });
  tearDown(() async => db.close());

  testWidgets('settings surfaces legacy copy with rebind entry', (
    tester,
  ) async {
    String? rebound;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SettingsScreen(
            repository: repo,
            legacyCopies: const [
              (bookId: 'b1', title: '旧书', path: '/x.epub', bytes: 2097152),
            ],
            onRebind: (id) async {
              rebound = id;
              return null;
            },
          ),
        ),
      ),
    );
    expect(find.textContaining('释放旧版副本空间：旧书'), findsOneWidget);
    expect(find.textContaining('2.0 MB'), findsOneWidget);
    await tester.ensureVisible(find.textContaining('释放旧版副本空间'));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('释放旧版副本空间'));
    await tester.pump();
    expect(rebound, 'b1');
    await tester.pump(const Duration(milliseconds: 1300));
  });

  testWidgets('reader error page offers re-select file', (tester) async {
    await tester.runAsync(
      () => repo.insertParsedBook(
        ParsedBook(
          id: 'broken',
          title: '坏书',
          author: '作者',
          format: 'txt',
          fileName: 'b.txt',
          chapters: const [],
        ),
      ),
    );
    final book = await tester.runAsync(() => repo.getBook('broken'));
    var called = false;
    await tester.pumpWidget(
      MaterialApp(
        home: ReaderScreen(
          book: book!,
          repository: repo,
          onReselectSource: () async {
            called = true;
            return '所选文件不一致';
          },
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('重新选择文件'), findsOneWidget);
    await tester.tap(find.text('重新选择文件'));
    await tester.pump();
    expect(called, isTrue);
    await tester.pump(const Duration(milliseconds: 1300));
  });

  test('compression rescan only sees uncompressed candidates', () async {
    final longText = '茉莉读书。' * 400;
    await repo.insertParsedBook(
      ParsedBook(
        id: 'c1',
        title: '长书',
        author: '作者',
        format: 'txt',
        fileName: 'c.txt',
        chapters: [
          ParsedChapter(
            title: '第一章',
            blocks: [ContentBlock.paragraph(longText)],
          ),
        ],
      ),
    );
    // insertParsedBook already stores compressed; force a legacy row.
    final migration = StorageMigration(repo);
    final report = await migration.compressExistingChapters();
    expect(report.chaptersScanned, 0);
    expect(report.chaptersCompressed, 0);
  });
}
