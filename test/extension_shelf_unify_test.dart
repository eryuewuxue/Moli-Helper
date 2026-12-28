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

  test('加入再移除：仅标记变化，进度与正文保留', () async {
    final bookId = await store.ensurePreviewBook(ext, item, chapters);
    await repo.saveProgress(
      bookId: bookId,
      chapterIndex: 0,
      blockIndex: 0,
      charOffset: 0,
      percent: 0.5,
      finished: false,
    );
    await store.addToShelf(ext, item, chapters);
    expect(await store.isOnShelf(ext.config.id, item.id), isTrue);
    expect((await repo.listShelf()).single.book.id, bookId);
    await store.removeFromShelf(ext.config.id, item.id);
    expect(await store.isOnShelf(ext.config.id, item.id), isFalse);
    expect(await repo.listShelf(), isEmpty);
    expect((await repo.getProgress(bookId))?.percent, 0.5);
    expect(await store.fetchChapterText(bookId, 'c1'), '正文内容');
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
