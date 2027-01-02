// batch268：四容器详情预热进会话内存、去重、取消丢弃、
// 失败静默、聚合定型不误判、预热不落章节缓存。
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_http.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';

String _script(String id, String type, String content) =>
    '''
var config = { id: "$id", name: "预热源$id", version: "1.0.0",
  type: "$type", categories: [{ id: "hot", title: "热门" }] };
var calls = 0;
async function search(key, page) { return [{ id: "b1", title: "测试书" }]; }
async function explore(c, f, page) { return search("", page); }
async function getDetail(item) { return item; }
async function getChapters(item) {
  return [{ id: "c1", title: "第一章" }, { id: "c2", title: "第二章" }];
}
async function getContent(chapter, item) { calls++; $content }
''';

void main() {
  late AppDatabase db;
  late LibraryRepository repo;
  late ExtensionStore store;

  setUp(() {
    ExtensionStore.debugClearVideoMemCache();
    db = AppDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db);
    store = ExtensionStore(repo);
  });
  tearDown(() async {
    ExtensionHttp.resetForTest();
    await db.close();
  });

  Future<({InstalledExtension ext, ExtensionItem item, List<ExtensionChapter> chapters})>
  setup(String script) async {
    final ext = await store.importScript(script);
    final items = await store.search(ext, 'x', 1);
    final chapters = await store.getChapters(ext, items.first);
    return (ext: ext, item: items.first, chapters: chapters);
  }

  test('小说预热命中不重取、不落盘、去重在途', () async {
    final s = await setup(
      _script(
        'com.test.b268book',
        'book',
        'return "正文第" + calls + "次。";',
      ),
    );
    final bookId = ExtensionStore.shelfBookId(s.ext.config.id, 'b1');
    // 并发两次预热只取一次。
    final results = await Future.wait([
      store.prewarmDetailChapter(s.ext, s.item, s.chapters),
      store.prewarmDetailChapter(s.ext, s.item, s.chapters),
    ]);
    expect(results, [true, true]);
    expect(await repo.getBook(bookId), isNull); // 不建记录不落缓存
    await store.addToShelf(s.ext, s.item, s.chapters);
    final blocks = await store.fetchChapterBlocks(bookId, 'c1');
    expect(blocks.map((b) => b.text).join(), contains('第1次'));
  });

  test('音频预热命中并 warmup 连接', () async {
    final warmed = <String>[];
    ExtensionHttp.debugWarmup = (url, headers) => warmed.add(url);
    final s = await setup(
      _script(
        'com.test.b268audio',
        'audio',
        'return { url: "https://cdn.example.com/a" + calls + ".mp3" };',
      ),
    );
    expect(
      await store.prewarmDetailChapter(s.ext, s.item, s.chapters),
      isTrue,
    );
    expect(warmed, ['https://cdn.example.com/a1.mp3']);
    final bookId = ExtensionStore.shelfBookId(s.ext.config.id, 'b1');
    await store.addToShelf(s.ext, s.item, s.chapters);
    final audio = await store.fetchChapterAudio(bookId, 'c1');
    expect(audio.url, contains('a1.mp3'));
  });

  test('漫画预热图片列表与首图字节会话命中', () async {
    const png =
        'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8Xw8AAwMCAO+ip1sAAAAASUVORK5CYII=';
    final s = await setup(
      _script(
        'com.test.b268comic',
        'comic',
        'return { images: ["$png", "https://img.example.com/2.jpg"] };',
      ),
    );
    expect(
      await store.prewarmDetailChapter(s.ext, s.item, s.chapters),
      isTrue,
    );
    final bookId = ExtensionStore.shelfBookId(s.ext.config.id, 'b1');
    await store.addToShelf(s.ext, s.item, s.chapters);
    final images = await store.fetchChapterImages(bookId, 'c1');
    expect(images.length, 2);
    final bytes = await store.fetchComicImageByBook(
      bookId,
      images.first,
      chapter: 0,
      page: 0,
    );
    expect(bytes, isNotEmpty);
  });

  test('聚合预热按内容定型；片花章不写定型', () async {
    final s = await setup(
      _script(
        'com.test.b268agg',
        'aggregate',
        'return { url: "https://cdn.example.com/v" + calls + ".mp4" };',
      ),
    );
    expect(
      await store.prewarmDetailChapter(s.ext, s.item, s.chapters),
      isTrue,
    );
    final bookId = ExtensionStore.shelfBookId(s.ext.config.id, 'b1');
    expect(ExtensionStore.cachedBookType(bookId), 'video');

    ExtensionStore.debugClearVideoMemCache();
    final s2 = await setup(
      _script(
        'com.test.b268agg2',
        'aggregate',
        'return { url: "https://cdn.example.com/p" + calls + ".mp4" };',
      ),
    );
    final previewChapters = [
      const ExtensionChapter(id: 'c1', title: '官方预告片花'),
    ];
    expect(
      await store.prewarmDetailChapter(s2.ext, s2.item, previewChapters),
      isTrue,
    );
    final bookId2 = ExtensionStore.shelfBookId(s2.ext.config.id, 'b1');
    expect(ExtensionStore.cachedBookType(bookId2), isNull);
  });

  test('取消后丢弃结果；失败静默', () async {
    final s = await setup(
      _script(
        'com.test.b268cancel',
        'book',
        'await new Promise(r => setTimeout(r, 300));'
            'return "正文第" + calls + "次。";',
      ),
    );
    final token = ExtensionPrewarmToken();
    final future = store.prewarmDetailChapter(
      s.ext,
      s.item,
      s.chapters,
      token: token,
    );
    await Future<void>.delayed(const Duration(milliseconds: 80));
    token.cancel();
    expect(await future, isFalse);
    final bookId = ExtensionStore.shelfBookId(s.ext.config.id, 'b1');
    await store.addToShelf(s.ext, s.item, s.chapters);
    // 预热结果已丢弃，打开时重新取（第2次）。
    final text = await store.fetchChapterText(bookId, 'c1');
    expect(text, contains('第2次'));

    final bad = await setup(
      _script('com.test.b268bad', 'book', 'throw new Error("源站挂了");'),
    );
    expect(
      await store.prewarmDetailChapter(bad.ext, bad.item, bad.chapters),
      isFalse,
    );
  });
}
