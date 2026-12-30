// Batch93: 哔哩弹幕真链路（真跑扩展 getDanmaku + 软件调用链）。
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_http.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';

void main() {
  test('deflate/gzip 内容编码解压（哔哩弹幕 XML 恒定 deflate）', () {
    const xml = '<i><d p="1,1,25,16777215">弹幕</d></i>';
    for (final encoded in [
      ZLibEncoder().convert(utf8.encode(xml)),
      ZLibEncoder(raw: true).convert(utf8.encode(xml)),
    ]) {
      final headers = {
        'content-encoding': ['deflate'],
      };
      final decoded = ExtensionHttpResponse.decodeContentEncoding(
        encoded,
        headers,
      );
      expect(utf8.decode(decoded), xml);
      expect(headers.containsKey('content-encoding'), isFalse);
    }
    final gzHeaders = {
      'content-encoding': ['gzip'],
    };
    expect(
      utf8.decode(
        ExtensionHttpResponse.decodeContentEncoding(
          gzip.encode(utf8.encode(xml)),
          gzHeaders,
        ),
      ),
      xml,
    );
    // 后台交接 CENC+封面等待源码断言（真机行为云端测不了）。
    final video = File('lib/features/reader/video_player_screen.dart')
        .readAsStringSync();
    expect(video, contains("'decryptKey': _activeDecryptKey"));
    expect(video, contains('_coverFuture'));
    final service = File(
      'android/app/src/main/kotlin/com/moli/reader/moli_reader/'
      'AudioPlaybackService.kt',
    ).readAsStringSync();
    expect(service, contains('CencDecryptProxy(url, headers, keyBytes)'));
    final channel = File(
      'android/app/src/main/kotlin/com/moli/reader/moli_reader/'
      'ExtensionHttpChannel.kt',
    ).readAsStringSync();
    expect(channel, contains('InflaterInputStream'));
  });

  test('哔哩 getDanmaku 软件链取到弹幕', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    final store = ExtensionStore(repo);
    store.onLog = (e) => print('[ext-log] ${e.message}');
    final script = await File(
      '/home/hatch/workspace/your_files/extensions/bilibili.js',
    ).readAsString();
    final ext = await store.importScript(script);
    final items = await store.explore(ext, 'popular', {}, 1);
    print(
      'explore=${items.length} first=${items.first.id} ${items.first.title}',
    );
    expect(items, isNotEmpty);
    final detail = await store.getDetail(ext, items.first);
    final chapters = await store.getChapters(ext, detail);
    print('chapters=${chapters.map((c) => c.id).toList()}');
    expect(chapters, isNotEmpty);
    final bookId = await store.ensurePreviewBook(ext, detail, chapters);
    final video = await store.fetchChapterVideo(bookId, chapters.first.id);
    print('video url=${video.url != null} danmaku=${video.danmaku.length}');
    final danmaku = await store.fetchChapterDanmaku(
      bookId,
      chapters.first.id,
      danmakuUrl: video.danmakuUrl,
      headers: video.headers,
    );
    print('danmaku=${danmaku.length} first=${danmaku.firstOrNull?.text}');
    expect(danmaku, isNotEmpty);
    await db.close();
  }, timeout: const Timeout(Duration(minutes: 3)));
}
