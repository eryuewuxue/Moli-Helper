// Batch81: 导入在线音视频单入口自动识别（直链/m3u8/播放网页
// 嗅探形态），落书架进对应播放器 payload。
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_http.dart';
import 'package:moli_reader/features/extensions/extension_screens.dart'
    show OnlineMediaImportPage, showMoliImportDrawer;
import 'package:moli_reader/features/extensions/online_media_import.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:provider/provider.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

ExtensionHttpResponse _response(
  Uri uri, {
  String contentType = 'text/html',
  String body = '',
}) => ExtensionHttpResponse(
  status: 200,
  statusText: 'OK',
  headers: {
    'content-type': [contentType],
  },
  bodyBytes: utf8.encode(body),
  url: uri,
  redirected: false,
  engine: 'test',
);

void main() {
  test('自动识别：直链/m3u8/网页/Content-Type/不支持', () async {
    Future<OnlineMediaClassification> classify(
      String url, {
      OnlineMediaProbe? probe,
    }) => classifyOnlineMedia(Uri.parse(url), probe: probe);

    expect((await classify('https://x.test/a/song.mp3')).type, 'audio');
    expect(
      (await classify('https://x.test/a/movie.mp4?token=1')).type,
      'video',
    );
    expect((await classify('https://x.test/a/movie.mp4')).isWebPage, isFalse);
    await expectLater(
      classify('https://x.test/a/old.avi'),
      throwsA(isA<FormatException>()),
    );

    // m3u8：视频列表 vs 纯音频列表。
    final videoHls = await classify(
      'https://x.test/live/index.m3u8',
      probe: (uri, {required method, headers = const {}}) async => _response(
        uri,
        contentType: 'application/vnd.apple.mpegurl',
        body: '#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1,RESOLUTION=1280x720,CODECS="avc1.4d,mp4a.40"\nv.m3u8',
      ),
    );
    expect(videoHls.type, 'video');
    expect(videoHls.format, 'm3u8');
    final audioHls = await classify(
      'https://x.test/radio/index.m3u8',
      probe: (uri, {required method, headers = const {}}) async => _response(
        uri,
        contentType: 'application/vnd.apple.mpegurl',
        body:
            '#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1,CODECS="mp4a.40.2"\na.m3u8',
      ),
    );
    expect(audioHls.type, 'audio');

    // 播放网页：<audio> 页判音频，<video> 页判视频，均走嗅探形态。
    final audioPage = await classify(
      'https://x.test/play/ep1.html',
      probe: (uri, {required method, headers = const {}}) async =>
          method == 'HEAD'
          ? _response(uri)
          : _response(uri, body: '<html><audio src="/a.mp3"></audio></html>'),
    );
    expect(audioPage.type, 'audio');
    expect(audioPage.isWebPage, isTrue);
    final videoPage = await classify(
      'https://x.test/watch/123',
      probe: (uri, {required method, headers = const {}}) async =>
          method == 'HEAD'
          ? _response(uri)
          : _response(uri, body: '<html><video src="/v.mp4"></video></html>'),
    );
    expect(videoPage.type, 'video');
    expect(videoPage.isWebPage, isTrue);

    // 无后缀直链按 Content-Type。
    final typed = await classify(
      'https://x.test/stream/abc',
      probe: (uri, {required method, headers = const {}}) async =>
          _response(uri, contentType: 'audio/mpeg'),
    );
    expect(typed.type, 'audio');
    expect(typed.isWebPage, isFalse);
  });

  test('导入落书架 payload/重复/在线健康判定', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = LibraryRepository(db);

    final video = await importOnlineMedia(
      repo,
      'https://x.test/movie/%E7%9F%AD%E5%89%A7%E7%AC%AC1%E9%9B%86.mp4',
    );
    expect(video.type, 'video');
    expect(video.duplicate, isFalse);
    expect(video.title, '短剧第1集');
    final book = await repo.getBook(video.bookId);
    expect(book?.format, 'video');
    expect(book?.sourcePath, startsWith('https://'));
    final chapter = await repo.getChapter(video.bookId, 0);
    expect(chapter?.blocksJson, startsWith('video:'));
    expect(chapter?.blocksJson, contains('.mp4'));
    // 在线链接不查本地文件：不判损坏、不被启动清理删掉。
    expect(await repo.isBookBroken(book!), isFalse);
    expect(await ImportService(repo).brokenReasonOf(book), isNull);

    final dup = await importOnlineMedia(
      repo,
      'https://x.test/movie/%E7%9F%AD%E5%89%A7%E7%AC%AC1%E9%9B%86.mp4',
    );
    expect(dup.duplicate, isTrue);
    expect(dup.bookId, video.bookId);

    // 网页形态 payload 存 webviewUrl，播放器嗅探。
    final page = await importOnlineMedia(
      repo,
      'https://x.test/listen/ep1.html',
      title: '有声剧第一集',
      probe: (uri, {required method, headers = const {}}) async =>
          method == 'HEAD'
          ? _response(uri)
          : _response(uri, body: '<audio src="/a.m4a"></audio>'),
    );
    expect(page.type, 'audio');
    expect(page.title, '有声剧第一集');
    final audioChapter = await repo.getChapter(page.bookId, 0);
    expect(audioChapter?.blocksJson, startsWith('audio:'));
    expect(audioChapter?.blocksJson, contains('webviewUrl'));
    expect((await repo.listShelf()).length, 2);

    await expectLater(
      importOnlineMedia(repo, 'ftp://x.test/a.mp3'),
      throwsA(isA<FormatException>()),
    );
  });

  testWidgets('导入抽屉单入口 + 在线导入页截图', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = LibraryRepository(db);
    final controller = LibraryController(
      repository: repo,
      importService: ImportService(repo),
    );
    await tester.pumpWidget(
      RepaintBoundary(
        key: const ValueKey('shot81'),
        child: ChangeNotifierProvider<LibraryController>.value(
          value: controller,
          child: MaterialApp(
            theme: MoliTheme.light(),
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: FilledButton(
                    key: const ValueKey('open-import'),
                    onPressed: () => showMoliImportDrawer(
                      context,
                      onImportBook: () async {},
                    ),
                    child: const Text('导入'),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('open-import')));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }
    expect(find.text('导入本地文件'), findsOneWidget);
    expect(find.text('导入在线音视频'), findsOneWidget);
    expect(find.text('导入 JS 扩展'), findsOneWidget);
    await tester.tap(find.text('导入在线音视频'));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }
    expect(find.byType(OnlineMediaImportPage), findsOneWidget);
    expect(find.byKey(const ValueKey('online-media-link')), findsOneWidget);
    expect(find.byKey(const ValueKey('online-media-confirm')), findsOneWidget);
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot81')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await Directory(_outDir).create(recursive: true);
      await File('$_outDir/batch81-online-media-import.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });
  });
}
