// batch275：clearCache 桥接动作 + moli.clearCache——切音色
// 后清会话内存旧音频地址、进度保留、跨扩展拒绝、无上下文报错。
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';

const _script = '''
var config = { id: "com.test.b275", name: "音色源", type: "audio",
  categories: [{ id: "hot", title: "热门" }] };
var voice = "a";
async function search(key, page) { return [{ id: "b1", title: "听书" }]; }
async function explore(c, f, page) { return search("", page); }
async function getDetail(item) { return item; }
async function getChapters(item) {
  return [{ id: "c1", title: "第一集" }, { id: "c2", title: "第二集" }];
}
async function getContent(chapter, item) {
  return { url: "https://cdn.example.com/" + voice + "-" + chapter.id + ".mp3" };
}
moli.event.on("button.tap", async function (ctx) {
  if (ctx.buttonId === "voice-b") {
    voice = "b";
    var r = await moli.clearCache(ctx.item.id);
    return { toast: "已切音色", data: r };
  }
  if (ctx.buttonId === "voice-noctx") {
    return await moli.clearCache();
  }
  return null;
});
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
  tearDown(() => db.close());

  test('切音色 moli.clearCache 清旧地址、进度保留', () async {
    final ext = await store.importScript(_script);
    final item = (await store.search(ext, 'x', 1)).first;
    final chapters = await store.getChapters(ext, item);
    final bookId = await store.addToShelf(ext, item, chapters);
    await repo.saveProgress(
      bookId: bookId,
      chapterIndex: 1,
      blockIndex: 0,
      charOffset: 12345,
      percent: 0.5,
      finished: false,
    );
    final first = await store.fetchChapterAudio(bookId, 'c1');
    expect(first.url, contains('/a-c1.mp3'));
    // 再取命中会话内存旧地址（不重取）。
    expect((await store.fetchChapterAudio(bookId, 'c1')).url, first.url);

    // 切音色按钮：JS 内 moli.clearCache(itemId)。
    final result = await store.emitEvent(ext, 'button.tap', {
      'buttonId': 'voice-b',
      'item': ExtensionStore.jsItemJson(item),
    });
    expect((result as Map)['data'], {'ok': true, 'bookId': bookId});

    // 清后重取走新音色地址，不命中旧缓存。
    final second = await store.fetchChapterAudio(bookId, 'c1');
    expect(second.url, contains('/b-c1.mp3'));
    // 进度保留。
    final progress = await repo.getProgress(bookId);
    expect(progress?.chapterIndex, 1);
    expect(progress?.charOffset, 12345);
  });

  test('跨扩展 bookId 被拒、无 bookId 无上下文报错', () async {
    final ext = await store.importScript(_script);
    expect(
      () => store.clearCacheForExtension(
        extensionId: ext.config.id,
        bookId: 'ext:com.other:b1',
      ),
      throwsA(anything),
    );
    expect(
      () => store.clearCacheForExtension(extensionId: ext.config.id),
      throwsA(anything),
    );
    // JS 侧未带参数：emitEvent 吞错记日志回 null（既有口径），
    // 扩展侧 await moli.clearCache() 收到 reject。
    expect(
      await store.emitEvent(ext, 'button.tap', {'buttonId': 'voice-noctx'}),
      isNull,
    );
    // 上下文书可用：未带 bookId 用 contextBookId。
    final r = await store.clearCacheForExtension(
      extensionId: ext.config.id,
      contextBookId: ExtensionStore.shelfBookId(ext.config.id, 'b1'),
    );
    expect(r['ok'], true);
  });
}
