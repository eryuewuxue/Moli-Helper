import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/paragraph_comments.dart';

void main() {
  test('编辑保存重新挂气泡：标签与点击链接保留', () {
    final blocks = extensionBlocksWithParagraphComments('第一段原文', [
      const ParagraphCommentRef(index: 0, count: 12),
    ]);
    final edited = reattachParagraphCommentBubble(
      blocks.single,
      const ContentBlock.paragraph('第一段改过'),
    );
    expect(stripParagraphCommentBubble(edited.text), '第一段改过');
    expect(edited.text, contains('💬12'));
    final span = edited.spans.single;
    expect(span.style.linkKind, paragraphCommentLinkKind);
    expect(edited.text.substring(span.start, span.end), '💬12');
    expect(paragraphCommentRefFromHref(span.style.linkHref!)!.count, 12);
    // 无气泡段落原样返回。
    const plain = ContentBlock.paragraph('无气泡');
    expect(reattachParagraphCommentBubble(plain, plain).text, '无气泡');
  });

  group('扩展书编辑与刷新恢复', () {
    late AppDatabase db;
    late LibraryRepository repo;

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      repo = LibraryRepository(db);
      await db
          .into(db.books)
          .insert(
            BooksCompanion.insert(
              id: 'ext-book',
              title: '神通者',
              format: 'extension',
              fileName: 'ext',
              addedAt: 1,
            ),
          );
      await db
          .into(db.chapters)
          .insert(
            ChaptersCompanion.insert(
              bookId: 'ext-book',
              idx: 3,
              title: '第4章',
              blocksJson: '[]',
              wordCount: const Value(0),
              locator: const Value('c4'),
            ),
          );
    });
    tearDown(() async {
      LibraryRepository.extensionChapterFetcher = null;
      LibraryRepository.extensionChapterBlocksFetcher = null;
      await db.close();
    });

    test('编辑保留 locator，刷新仍可拉取', () async {
      await repo.replaceChapterContent('ext-book', 3, [
        const ContentBlock.paragraph('编辑后正文'),
      ], preserveLocator: true);
      var chapter = (await repo.getChapter('ext-book', 3))!;
      expect(chapter.locator, 'c4');
      String? fetchedId;
      LibraryRepository.extensionChapterFetcher = (_, id) async {
        fetchedId = id;
        return '恢复的原文';
      };
      final book = (await repo.getBook('ext-book'))!;
      await repo.refreshExtensionChapterContent(book, chapter);
      expect(fetchedId, 'c4');
      chapter = (await repo.getChapter('ext-book', 3))!;
      final loaded = await repo.loadChapterContent(book, chapter);
      expect(loaded.blocks.single.text, '恢复的原文');
    });

    test('旧版已清 locator：刷新从 ext_book 元数据恢复', () async {
      // 模拟旧版编辑清掉 locator。
      await repo.replaceChapterContent('ext-book', 3, [
        const ContentBlock.paragraph('编辑后正文'),
      ]);
      var chapter = (await repo.getChapter('ext-book', 3))!;
      expect(chapter.locator, isNull);
      await repo.setSetting(
        'ext_book:ext-book',
        jsonEncode({
          'chapters': [
            {'id': 'c1', 'title': '第1章'},
            {'id': 'c2', 'title': '第2章'},
            {'id': 'c3', 'title': '第3章'},
            {'id': 'c4', 'title': '第4章'},
          ],
        }),
      );
      String? fetchedId;
      LibraryRepository.extensionChapterFetcher = (_, id) async {
        fetchedId = id;
        return '带气泡的原文';
      };
      final book = (await repo.getBook('ext-book'))!;
      await repo.refreshExtensionChapterContent(book, chapter);
      expect(fetchedId, 'c4');
      chapter = (await repo.getChapter('ext-book', 3))!;
      expect(chapter.locator, 'c4', reason: '恢复后写回 locator');
    });
  });
}
