// batch283：clearCache 改法一——清缓存时正打开这本书
// 的音频播放器先存进度再 stop 失效，再进完整加载新
// 音色地址；另一本书在播不误停。视频保留会话同理
// 释放（源码口径断言，原生通道真机/CI 验）。
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/features/reader/audio_player_screen.dart';

const _channel = MethodChannel('com.moli.reader/audio');

const _script = '''
var config = { id: "com.test.b283", name: "音色源", type: "audio",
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
    return await moli.clearCache(ctx.item.id);
  }
  return null;
});
''';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('同书 clearCache 停播放器存进度，清后完整加载新地址', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    final store = ExtensionStore(repo);
    addTearDown(db.close);

    var stopCalls = 0;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_channel, (call) async {
      if (call.method == 'stop') stopCalls++;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(_channel, null));

    final ext = await store.importScript(_script);
    final item = (await store.search(ext, 'x', 1)).first;
    final chapters = await store.getChapters(ext, item);
    final bookId = await store.addToShelf(ext, item, chapters);
    final first = await store.fetchChapterAudio(bookId, 'c1');
    expect(first.url, contains('/a-c1.mp3'));

    // 播放器正打开这本书，播到第 2 集 04:33。
    final controller = AudioPlayerController.testing();
    addTearDown(controller.dispose);
    controller.book = Book(
      id: bookId,
      title: '听书',
      author: '',
      format: 'extension',
      fileName: 'b1',
      totalWords: 0,
      addedAt: 0,
      sourcePath: '',
      sourceBytes: 0,
    );
    controller.repository = repo;
    controller.metas = const [
      ChapterMeta(index: 0, title: '第一集', wordCount: 0, locator: 'c1'),
      ChapterMeta(index: 1, title: '第二集', wordCount: 0, locator: 'c2'),
    ];
    controller.chapter = 1;
    controller.position = const Duration(milliseconds: 273000);
    controller.duration = const Duration(milliseconds: 508000);
    controller.state = 'playing';
    controller.content = first;

    // 切音色：JS 内 moli.clearCache(itemId)。
    final result = await store.emitEvent(ext, 'button.tap', {
      'buttonId': 'voice-b',
      'item': ExtensionStore.jsItemJson(item),
    });
    expect(result, {'ok': true, 'bookId': bookId});

    // 播放器实例失效：原生 stop、idle、book/content 置空。
    expect(stopCalls, 1);
    expect(controller.state, 'idle');
    expect(controller.book, isNull);
    expect(controller.content, isNull);
    // 进度不丢：stop 前 saveProgress 已落盘。
    final progress = await repo.getProgress(bookId);
    expect(progress?.chapterIndex, 1);
    expect(progress?.charOffset, 273000);

    // 再取完整加载新音色地址，不命中旧会话缓存。
    final second = await store.fetchChapterAudio(bookId, 'c2');
    expect(second.url, contains('/b-c2.mp3'));
  });

  test('另一本书在播 clearCache 不误停', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    final store = ExtensionStore(repo);
    addTearDown(db.close);

    var stopCalls = 0;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_channel, (call) async {
      if (call.method == 'stop') stopCalls++;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(_channel, null));

    final ext = await store.importScript(_script);
    final item = (await store.search(ext, 'x', 1)).first;
    final chapters = await store.getChapters(ext, item);
    final bookId = await store.addToShelf(ext, item, chapters);

    final controller = AudioPlayerController.testing();
    addTearDown(controller.dispose);
    controller.book = const Book(
      id: 'ext:com.other:zzz',
      title: '另一本',
      author: '',
      format: 'extension',
      fileName: 'zzz',
      totalWords: 0,
      addedAt: 0,
      sourcePath: '',
      sourceBytes: 0,
    );
    controller.repository = repo;
    controller.state = 'playing';

    await store.clearCacheForExtension(
      extensionId: ext.config.id,
      bookId: bookId,
    );
    expect(stopCalls, 0);
    expect(controller.state, 'playing');
    expect(controller.book?.id, 'ext:com.other:zzz');
  });

  test('源码口径：视频保留会话释放、规则两处同步', () {
    final video = File('lib/features/reader/video_player_screen.dart')
        .readAsStringSync();
    expect(video, contains('_prepareInvalidateVideo'));
    expect(video, contains('releaseRetained'));
    expect(video, contains('_completeInvalidateVideo'));

    final rules = File('docs/茉莉规则.md').readAsStringSync();
    final rulesCopy = File('../your_files/茉莉规则.md').readAsStringSync();
    expect(rules, contains('当前播放器正是这本书'));
    expect(rulesCopy, contains('当前播放器正是这本书'));
    expect(rules, rulesCopy);
  });
}
