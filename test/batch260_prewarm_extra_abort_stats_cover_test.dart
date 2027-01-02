// Batch260: 预热章节 extra 恢复、原生预热失败重试、
// aggregate 片花不定型、Abort/FormData/Blob 注入、
// 统计时长封面 URL 回退。
import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/extensions/extension_runtime.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';

const _aggScript = '''
var config = { id: "com.test.b260", name: "聚合源", version: "1.0.0",
  type: "aggregate", categories: [{ id: "hot", title: "热门" }] };
async function search(k, p) {
  return [{ id: "v1", title: "测试剧", cover: "https://img.example.com/c.jpg" }];
}
async function explore(c, f, p) { return search("", p); }
async function getDetail(item) { return item; }
async function getChapters(item) {
  return [
    { id: "p1", title: "片花", extra: { vid: "preview-vid" } },
    { id: "1", title: "第1集", extra: { vid: "real-vid" } }
  ];
}
async function getContent(chapter, item) {
  if (!chapter.extra || !chapter.extra.vid) throw new Error("缺 extra.vid");
  return { url: "https://cdn.example.com/" + chapter.extra.vid + ".mp4" };
}
''';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('预热无 extra 章节从元数据恢复，片花不定型、正片定型', () async {
    ExtensionStore.debugClearVideoMemCache();
    ExtensionStore.debugResetNativeVideoPrewarm();
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = LibraryRepository(db);
    final store = ExtensionStore(repo);
    final ext = await store.importScript(_aggScript);
    final item = (await store.search(ext, '测试', 1)).first;
    final chapters = await store.getChapters(ext, item);
    await store.addToShelf(ext, item, chapters);
    final bookId = ExtensionStore.shelfBookId(ext.config.id, item.id);

    // 宝藏详情路径：metas 拼的章节无 extra，靠元数据恢复。
    final bare = [
      for (final c in chapters)
        ExtensionChapter(id: c.id, title: c.title, isVolume: c.isVolume),
    ];
    // 进度落在片花章：预热取片花地址成功但不写定型。
    await repo.saveProgress(
      bookId: bookId,
      chapterIndex: 0,
      blockIndex: 0,
      charOffset: 0,
      percent: 0,
      finished: false,
    );
    expect(await store.prewarmDetailVideo(ext, item, bare), isTrue);
    expect(
      await repo.getSetting(ExtensionStore.typeKey(bookId)),
      isNot('video'),
    );
    expect(ExtensionStore.cachedBookType(bookId), isNot('video'));

    // 进度落在正片章：预热成功且写定型。
    ExtensionStore.debugClearVideoMemCache();
    await repo.saveProgress(
      bookId: bookId,
      chapterIndex: 1,
      blockIndex: 0,
      charOffset: 0,
      percent: 0,
      finished: false,
    );
    expect(await store.prewarmDetailVideo(ext, item, bare), isTrue);
    expect(await repo.getSetting(ExtensionStore.typeKey(bookId)), 'video');
    final hit = await store.fetchChapterVideo(bookId, '1');
    expect(hit.url, contains('real-vid'));
  });

  test('原生预热失败不锁死，下次重试成功才置位', () async {
    ExtensionStore.debugResetNativeVideoPrewarm();
    var calls = 0;
    const channel = MethodChannel('com.moli.reader/video_prewarm');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls++;
          if (calls == 1) throw PlatformException(code: 'not-ready');
          return null;
        });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
      ExtensionStore.debugResetNativeVideoPrewarm();
    });
    await ExtensionStore.prewarmNativeVideoView();
    expect(ExtensionStore.debugNativeVideoPrewarmed, isFalse);
    await ExtensionStore.prewarmNativeVideoView();
    expect(ExtensionStore.debugNativeVideoPrewarmed, isTrue);
    await ExtensionStore.prewarmNativeVideoView();
    expect(calls, 2);
  });

  test('Abort/FormData/Blob 注入扩展 JS 并接 fetch', () async {
    final backing = <String, dynamic>{};
    final runtime = ExtensionRuntime(
      const InstalledExtension(
        config: ExtensionConfig(
          id: 'com.test.b260js',
          name: '测试',
          version: '1.0.0',
          type: 'book',
        ),
        script: r'''
var config = {id:"com.test.b260js",name:"测试",version:"1.0.0",type:"book"};
function search(k,p){return [];}
function getChapters(i){return [];}
function getContent(c,i){return "";}
async function probe() {
  var out = {};
  var ctl = new AbortController();
  var seen = "";
  ctl.signal.addEventListener("abort", function () { seen = "fired"; });
  ctl.abort();
  out.aborted = ctl.signal.aborted;
  out.reasonName = ctl.signal.reason.name;
  out.seen = seen;
  try { ctl.signal.throwIfAborted(); out.threw = ""; }
  catch (e) { out.threw = e.name; }
  out.timeoutAborted = AbortSignal.timeout(60000).aborted;
  out.anyAborted = AbortSignal.any([ctl.signal]).aborted;
  try {
    await fetch("https://example.com/", { signal: ctl.signal });
    out.fetchAbort = "";
  } catch (e) { out.fetchAbort = e.name; }

  var blob = new Blob(["hello ", new Uint8Array([119, 111, 114, 108, 100])],
    { type: "text/plain" });
  out.blobSize = blob.size;
  out.blobText = await blob.text();
  out.sliceText = await blob.slice(0, 5).text();
  var file = new File(["abc"], "a.txt", { type: "text/plain" });
  out.fileName = file.name;

  var fd = new FormData();
  fd.append("title", "测试");
  fd.append("file", file);
  fd.set("title", "改名");
  out.fdTitle = fd.get("title");
  out.fdFileName = fd.get("file").name;
  out.fdHas = fd.has("file");
  var res = new Response(blob);
  out.resBlobText = await (await res.blob()).text();
  return out;
}
''',
      ),
      loadStorage: () async => backing,
      saveStorage: (map) async {
        backing
          ..clear()
          ..addAll(map);
      },
    );
    final out = await runtime.call('probe', []) as Map;
    expect(out['aborted'], isTrue);
    expect(out['reasonName'], 'AbortError');
    expect(out['seen'], 'fired');
    expect(out['threw'], 'AbortError');
    expect(out['timeoutAborted'], isFalse);
    expect(out['anyAborted'], isTrue);
    expect(out['fetchAbort'], 'AbortError');
    expect(out['blobSize'], 11);
    expect(out['blobText'], 'hello world');
    expect(out['sliceText'], 'hello');
    expect(out['fileName'], 'a.txt');
    expect(out['fdTitle'], '改名');
    expect(out['fdFileName'], 'a.txt');
    expect(out['fdHas'], isTrue);
    expect(out['resBlobText'], 'hello world');
    runtime.dispose();
  });

  test('统计时长封面带扩展 cover URL', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = LibraryRepository(db);
    final store = ExtensionStore(repo);
    final ext = await store.importScript(_aggScript);
    final item = (await store.search(ext, '测试', 1)).first;
    final chapters = await store.getChapters(ext, item);
    // 不入宝藏只预览：封面不落库，统计靠 coverUrl 现取。
    final bookId = await store.ensurePreviewBook(ext, item, chapters);
    await repo.setSetting('stats_book_seconds_$bookId', '120');
    final snapshot = await repo.readingStats();
    expect(snapshot.books[bookId]?.coverAssetId, isNull);
    expect(snapshot.books[bookId]?.coverUrl, 'https://img.example.com/c.jpg');
    expect(jsonEncode(snapshot.byBook), contains(bookId));
  });
}
