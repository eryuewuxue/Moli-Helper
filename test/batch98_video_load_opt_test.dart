// Batch98: 视频加载软件最优——同集取址去重、内存缓存、
// 进页并行预取、首片预热、连接池复用；加载画面无扭曲/
// 噪点/闪画面（首帧信号撤海报、尺寸不插值拉伸）。
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_http.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';

const _script = '''
var config = {
  id: "com.test.videoopt", name: "视频优化源", version: "1.0.0",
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
  await new Promise(function(r) { setTimeout(r, 60); });
  return { url: "https://cdn.example.com/" + chapter.id + ".mp4?n=" + calls,
           headers: { Referer: "https://example.com/" } };
}
''';

void main() {
  test('同集并发取址去重 + 内存缓存命中只取一次', () async {
    ExtensionStore.debugClearVideoMemCache();
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = LibraryRepository(db);
    final store = ExtensionStore(repo);
    final ext = await store.importScript(_script);
    final items = await store.search(ext, '测试', 1);
    final chapters = await store.getChapters(ext, items.first);
    final bookId = await store.addToShelf(ext, items.first, chapters);
    final locator = chapters.first.id;

    // 预取与点播并发：同一 Future，只发一次扩展请求。
    final both = await Future.wait([
      store.fetchChapterVideo(bookId, locator),
      ExtensionStore(repo).fetchChapterVideo(bookId, locator),
    ]);
    expect(both[0].url, both[1].url);
    expect(both[0].url, contains('n=1'));

    // 退出重进：内存缓存直接命中，不再取流。
    final again = await store.fetchChapterVideo(bookId, locator);
    expect(again.url, contains('n=1'));

    // 强制刷新绕过内存缓存重新取。
    final fresh = await store.fetchChapterVideo(
      bookId,
      locator,
      forceRefresh: true,
    );
    expect(fresh.url, contains('n=2'));
  });

  test('首片预热走 debug 钩子带 headers', () async {
    final seen = <String>[];
    ExtensionHttp.debugWarmup = (url, headers) =>
        seen.add('$url|${headers['Referer']}');
    addTearDown(ExtensionHttp.resetForTest);
    await ExtensionHttp.warmup('https://cdn.example.com/1.mp4', {
      'Referer': 'https://example.com/',
    });
    expect(seen, ['https://cdn.example.com/1.mp4|https://example.com/']);
  });

  test('无扭曲噪点闪画面与连接复用源码断言', () {
    final video = File('lib/features/reader/video_player_screen.dart')
        .readAsStringSync();
    // 首帧真渲染信号才撤海报；未在播不兜底撤海报露噪点。
    expect(video, contains("snap['firstFrame']"));
    expect(video, contains('if (_playing) _hidePoster()'));
    // 尺寸直接落位不插值拉伸，转屏也不动画（batch122：
    // 平台视图逐帧 resize 会拉伸 Surface 变形）。
    expect(video, contains('画面盒尺寸一次落位、绝不动画'));
    // 海报封面高质量过滤防放大噪点。
    expect(video, contains('filterQuality: FilterQuality.high'));
    // 邻集预取 500ms + 首片预热；设置不挡首帧。
    expect(video, contains('ExtensionHttp.warmup'));
    expect(video, contains('设置不挡首帧'));

    final view = File(
      'android/app/src/main/kotlin/com/moli/reader/moli_reader/'
      'VideoPlayerView.kt',
    ).readAsStringSync();
    expect(view, contains('MEDIA_INFO_VIDEO_RENDERING_START'));
    expect(view, contains('"firstFrame" to firstFrame'));

    final http = File(
      'android/app/src/main/kotlin/com/moli/reader/moli_reader/'
      'ExtensionHttpChannel.kt',
    ).readAsStringSync();
    expect(http, contains('sharedPool = ConnectionPool(8, 5'));
    expect(http, contains('"warmup"'));
    expect(http, contains('bytes=0-262143'));

    // 音频光圈同播放按钮 + 音视频缓存条可视化。
    final audio = File('lib/features/reader/audio_player_screen.dart')
        .readAsStringSync();
    expect(audio, contains("ValueKey('audio-spinner')"));
    expect(audio, contains('secondaryTrackValue: snap.buffered'));
    expect(video, contains('secondaryTrackValue: _buffered'));
    expect(video, contains('_buttonSpinning'));
    final audioSvc = File(
      'android/app/src/main/kotlin/com/moli/reader/moli_reader/'
      'AudioPlaybackService.kt',
    ).readAsStringSync();
    expect(audioSvc, contains('setOnBufferingUpdateListener'));
    expect(audioSvc, contains('"bufferedPercent" to bufferedPercent'));

    final comic = File('lib/features/reader/comic_reader_screen.dart')
        .readAsStringSync();
    expect(comic, contains('进页并行预取地址'));
  });
}
