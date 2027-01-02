// Batch258: 视频首次进入掉帧——详情预热首章、已定型
// 跳过 await、海报 640、原生视图预创建。
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_http.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';

const _script = '''
var config = {
  id: "com.test.b258", name: "首进视频源", version: "1.0.0",
  type: "video",
  categories: [{ id: "hot", title: "热门" }]
};
var calls = 0;
async function search(key, page) {
  return [{ id: "v1", title: "测试剧", author: "甲" }];
}
async function explore(categoryId, filters, page) { return search("", page); }
async function getDetail(item) { return item; }
async function getChapters(item) {
  return [{ id: "1", title: "第1集" }, { id: "2", title: "第2集" }];
}
async function getContent(chapter, item) {
  calls++;
  return { url: "https://cdn.example.com/" + chapter.id + ".mp4?n=" + calls,
           headers: { Referer: "https://example.com/" } };
}
''';

void main() {
  test('详情预热首章进会话缓存，点播命中不重取并预热连接', () async {
    ExtensionStore.debugClearVideoMemCache();
    ExtensionStore.debugResetNativeVideoPrewarm();
    final warmed = <String>[];
    ExtensionHttp.debugWarmup = (url, headers) => warmed.add(url);
    addTearDown(ExtensionHttp.resetForTest);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = LibraryRepository(db);
    final store = ExtensionStore(repo);
    final ext = await store.importScript(_script);
    final items = await store.search(ext, '测试', 1);
    final chapters = await store.getChapters(ext, items.first);

    // 未入架详情预热：不建预览记录也取到首章地址。
    expect(await store.prewarmDetailVideo(ext, items.first, chapters), isTrue);
    final bookId = ExtensionStore.shelfBookId(ext.config.id, items.first.id);
    expect(await repo.getBook(bookId), isNull);
    // 已定型种子：打开容器跳过 await 探测。
    expect(ExtensionStore.cachedBookType(bookId), 'video');
    expect(warmed, ['https://cdn.example.com/1.mp4?n=1']);

    // 入架点播直接命中预热结果，只取过一次。
    await store.addToShelf(ext, items.first, chapters);
    final hit = await store.fetchChapterVideo(bookId, chapters.first.id);
    expect(hit.url, contains('n=1'));
    // 重复预热命中缓存不重取。
    expect(await store.prewarmDetailVideo(ext, items.first, chapters), isTrue);
    final again = await store.fetchChapterVideo(bookId, chapters.first.id);
    expect(again.url, contains('n=1'));
  });

  test('海报640/定型直建/原生预创建源码断言', () {
    final video = File('lib/features/reader/video_player_screen.dart')
        .readAsStringSync();
    expect(video, contains('cacheWidth: 640'));
    expect(video, isNot(contains('cacheWidth: 1280')));

    final comic = File('lib/features/reader/comic_reader_screen.dart')
        .readAsStringSync();
    expect(comic, contains('cachedType ??'));
    expect(comic, contains('prewarmNativeVideoView'));

    final detail = File('lib/features/extensions/extension_screens.dart')
        .readAsStringSync();
    expect(detail, contains('_maybePrewarmChapter'));
    expect(detail, contains('prewarmDetailChapter'));

    final view = File(
      'android/app/src/main/kotlin/com/moli/reader/moli_reader/'
      'VideoPlayerView.kt',
    ).readAsStringSync();
    expect(view, contains('sparePlayer'));
    expect(view, contains('fun prewarm(context: Context)'));

    final main = File(
      'android/app/src/main/kotlin/com/moli/reader/moli_reader/'
      'MainActivity.kt',
    ).readAsStringSync();
    expect(main, contains('com.moli.reader/video_prewarm'));
  });
}
