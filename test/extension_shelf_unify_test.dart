import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';

const _script = '''
var config = { id: "com.test.unify", name: "统一测试", version: "1.0.0",
  type: "book", permissions: ["network", "storage"] };
async function search(key, page) { return [{ id: "1", title: "测试书" }]; }
async function getChapters(item) { return [{ id: "c1", title: "第1章" }]; }
async function getContent(chapter, item) { return "正文内容"; }
''';

void main() {
  late AppDatabase db;
  late LibraryRepository repo;
  late ExtensionStore store;
  late InstalledExtension ext;
  const item = ExtensionItem(id: '1', title: '测试书', author: '作者甲');
  const chapters = [ExtensionChapter(id: 'c1', title: '第1章')];

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db);
    store = ExtensionStore(repo);
    ext = await store.importScript(_script);
  });
  tearDown(() async => db.close());

  test('预览阅读不入架：建记录可读正文，书架列表为空', () async {
    final bookId = await store.ensurePreviewBook(ext, item, chapters);
    expect(await store.isOnShelf(ext.config.id, item.id), isFalse);
    expect(await repo.listShelf(), isEmpty);
    expect(await repo.getBook(bookId), isNotNull);
    expect(await store.fetchChapterText(bookId, 'c1'), '正文内容');
  });

  test('加入再移除：删缓存全清，再进从头开始', () async {
    final bookId = await store.ensurePreviewBook(ext, item, chapters);
    await repo.saveProgress(
      bookId: bookId,
      chapterIndex: 0,
      blockIndex: 0,
      charOffset: 0,
      percent: 0.5,
      finished: false,
    );
    await repo.addBookmark(
      bookId: bookId,
      chapterIndex: 0,
      blockIndex: 0,
      charOffset: 0,
      chapterTitle: '第1章',
      excerpt: '正文',
    );
    await repo.addHighlight(
      bookId: bookId,
      chapterIndex: 0,
      blockIndex: 0,
      startOffset: 0,
      endOffset: 2,
      excerpt: '正文',
      colorArgb: 0xFFFFFF00,
    );
    await repo.setSetting('chapter_original:$bookId:0', '原文快照');
    await store.addToShelf(ext, item, chapters);
    expect(await store.isOnShelf(ext.config.id, item.id), isTrue);
    expect((await repo.listShelf()).single.book.id, bookId);
    // 正文先缓存进章节行，移除后应一并消失。
    expect(await store.fetchChapterText(bookId, 'c1'), '正文内容');

    await store.removeFromShelf(ext.config.id, item.id);

    expect(await store.isOnShelf(ext.config.id, item.id), isFalse);
    expect(await repo.listShelf(), isEmpty);
    expect(await repo.getBook(bookId), isNull, reason: '书籍/预览记录已删');
    expect(await repo.getProgress(bookId), isNull, reason: '进度已删');
    expect(await repo.listBookmarks(bookId), isEmpty, reason: '书签已删');
    expect(await repo.listHighlights(bookId), isEmpty, reason: '划线已删');
    expect(
      await repo.getSetting(ExtensionStore.bookMetaKey(bookId)),
      isNull,
      reason: '扩展元数据已删',
    );
    expect(
      await repo.getSetting('chapter_original:$bookId:0'),
      isNull,
      reason: '编辑原文快照已删',
    );
    final chapterRows = await (db.select(
      db.chapters,
    )..where((t) => t.bookId.equals(bookId))).get();
    expect(chapterRows, isEmpty, reason: '目录与正文缓存已删');

    // 再进：全新未入架预览，无进度，从头开始；重新进一样。
    final reBookId = await store.ensurePreviewBook(ext, item, chapters);
    expect(reBookId, bookId);
    expect(await store.isOnShelf(ext.config.id, item.id), isFalse);
    expect(await repo.listShelf(), isEmpty);
    expect(await repo.getProgress(bookId), isNull);
    expect(await repo.listBookmarks(bookId), isEmpty);
  });

  test('元数据被旧版删除后正文仍可重建打开', () async {
    final bookId = await store.addToShelf(ext, item, chapters);
    await repo.deleteSetting(ExtensionStore.bookMetaKey(bookId));
    expect(await store.fetchChapterText(bookId, 'c1'), '正文内容');
  });

  test('已入架预览刷新不掉架', () async {
    await store.addToShelf(ext, item, chapters);
    await store.ensurePreviewBook(ext, item, chapters);
    expect(await store.isOnShelf(ext.config.id, item.id), isTrue);
    expect(await repo.listShelf(), hasLength(1));
  });
}
