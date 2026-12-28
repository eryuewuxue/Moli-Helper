import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';

const _script = '''
var config = { id: "com.test.refresh", name: "刷新测试", version: "1.0.0",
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
  tearDown(() async {
    LibraryRepository.extensionChapterFetcher = null;
    await db.close();
  });

  Future<(Book, Chapter)> seedCached(String text) async {
    final bookId = await store.ensurePreviewBook(ext, item, chapters);
    LibraryRepository.extensionChapterFetcher = (_, _) async => text;
    final book = (await repo.getBook(bookId))!;
    var chapter = (await repo.getChapter(bookId, 0))!;
    final loaded = await repo.loadChapterContent(book, chapter);
    expect(loaded.blocks.single.text, text);
    chapter = (await repo.getChapter(bookId, 0))!;
    expect(chapter.blocksJson, isNotEmpty, reason: '正文已缓存');
    expect(chapter.locator, 'c1', reason: '首次落库保留 locator');
    return (book, chapter);
  }

  test('刷新重新拉取：旧文变新文，locator 保留可再刷', () async {
    final (book, chapter) = await seedCached('旧正文乱码');
    LibraryRepository.extensionChapterFetcher = (_, _) async =>
        '新正文第一段\n新正文第二段';
    await repo.refreshExtensionChapterContent(book, chapter);
    final after = (await repo.getChapter(book.id, 0))!;
    expect(after.locator, 'c1');
    final loaded = await repo.loadChapterContent(book, after);
    expect(loaded.blocks.map((b) => b.text), ['新正文第一段', '新正文第二段']);
    // 再刷一次仍可拉取。
    LibraryRepository.extensionChapterFetcher = (_, _) async => '第三版正文';
    await repo.refreshExtensionChapterContent(book, after);
    final third = await repo.loadChapterContent(
      book,
      (await repo.getChapter(book.id, 0))!,
    );
    expect(third.blocks.single.text, '第三版正文');
  });

  test('刷新失败保留旧文并抛错', () async {
    final (book, chapter) = await seedCached('旧正文');
    LibraryRepository.extensionChapterFetcher = (_, _) async =>
        throw StateError('网络失败');
    await expectLater(
      repo.refreshExtensionChapterContent(book, chapter),
      throwsStateError,
    );
    final loaded = await repo.loadChapterContent(
      book,
      (await repo.getChapter(book.id, 0))!,
    );
    expect(loaded.blocks.single.text, '旧正文');
  });

  test('刷新返回空正文保留旧文并抛错', () async {
    final (book, chapter) = await seedCached('旧正文');
    LibraryRepository.extensionChapterFetcher = (_, _) async => '  \n ';
    await expectLater(
      repo.refreshExtensionChapterContent(book, chapter),
      throwsStateError,
    );
    final loaded = await repo.loadChapterContent(
      book,
      (await repo.getChapter(book.id, 0))!,
    );
    expect(loaded.blocks.single.text, '旧正文');
  });
}
