// Batch73: data:text/html 自定义播放器嗅探/可见兜底、
// 错误不铺屏、视频界面专业化截图。
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:drift/native.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/reader/video_player_screen.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';
const _playerHtml =
    '<!DOCTYPE html><html><head><meta charset="utf-8">'
    '<title>自定义播放器</title></head><body>'
    '<video src="https://cdn.x.com/ep1.m3u8"></video>'
    '<script>/* 解密后请求真实地址 */</script></body></html>';

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 60)),
    );
    await tester.pump(const Duration(milliseconds: 60));
  }
}

Future<void> _shot(WidgetTester tester, String key, String name) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(ValueKey(key)),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    final png = data!.buffer.asUint8List();
    await Directory(_outDir).create(recursive: true);
    await File('$_outDir/$name').writeAsBytes(png);
    expect(png.length, greaterThan(1000));
  });
}

void main() {
  test('data html 自定义播放器各形态解码走嗅探', () {
    final encoded = Uri.encodeComponent(_playerHtml);
    final variants = <Object?>[
      'data:text/html;charset=utf-8,$encoded',
      {'webview': 'data:text/html;charset=utf-8,$encoded'},
      {'url': 'data:text/html,$encoded'},
      {'webview': encoded},
      {'html': _playerHtml},
      {
        'webview':
            'data:text/html;base64,${base64Encode(utf8.encode(_playerHtml))}',
      },
      _playerHtml,
    ];
    for (final v in variants) {
      final c = parseVideoContent(v, base: Uri.parse('https://x.com/'));
      expect(c, isNotNull, reason: '$v');
      expect(c!.needsWebViewSniff, isTrue, reason: '$v');
      expect(c.webviewHtml, contains('自定义播放器'), reason: '$v');
      expect(c.url, isNull, reason: '$v');
      expect(c.webviewBaseUrl, 'https://x.com/');
    }
    // 直链优先，不被 html 字段抢走。
    final direct = parseVideoContent({
      'url': 'https://x.com/ep1.mp4',
      'html': _playerHtml,
    });
    expect(direct!.url, 'https://x.com/ep1.mp4');
    expect(direct.needsWebViewSniff, isFalse);
    // 缓存往返保留播放器页。
    final cached = VideoContent.fromCacheJson(
      jsonDecode(
        jsonEncode(
          variants.isEmpty
              ? null
              : parseVideoContent(variants[1])!.toCacheJson(),
        ),
      ),
    );
    expect(cached!.webviewHtml, contains('自定义播放器'));
    // ts 分片不抢 m3u8。
    expect(
      pickSniffedVideoUrl([
        'https://x.com/seg001.ts',
        'https://x.com/ep1.m3u8',
      ]),
      'https://x.com/ep1.m3u8',
    );
  });

  test('错误文案不铺屏', () {
    final err = videoErrorText(
      ArgumentError(
        'Missing scheme in uri: data:text/html;charset=utf-8,'
        '${Uri.encodeComponent(_playerHtml * 20)}',
      ),
    );
    expect(err, '自定义播放器页加载失败');
    expect(videoErrorText('x' * 500).length, lessThanOrEqualTo(121));
  });

  testWidgets('视频界面与可见兜底截图', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    addTearDown(db.close);
    const book = Book(
      id: 'video73',
      title: '斗破：炎帝助我登临帝境',
      author: '导演甲',
      format: 'extension',
      fileName: 'video73',
      totalWords: 0,
      addedAt: 0,
      sourcePath: '',
      sourceBytes: 0,
    );
    const metas = [
      ChapterMeta(index: 0, title: '第1集', wordCount: 0, locator: 'ep1'),
      ChapterMeta(index: 1, title: '第2集', wordCount: 0, locator: 'ep2'),
    ];
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: RepaintBoundary(
          key: const ValueKey('shot73'),
          child: VideoPlayerScreen(
            book: book,
            repository: repo,
            debugContent: parseVideoContent({
              'url': 'https://cdn.x.com/ep1.mp4?sign=9',
              'duration': 372,
              'subtitle': '[00:00.00]上一行字幕\n[00:01.00]正在读的字幕\n[00:04.00]下一行字幕',
              'qualities': [
                {'label': '720p', 'url': 'https://cdn.x.com/ep1-720.mp4'},
              ],
            }),
            debugMetas: metas,
          ),
        ),
      ),
    );
    await _settle(tester);
    expect(find.byKey(const ValueKey('video-function-row')), findsOneWidget);
    expect(find.text('选集'), findsOneWidget);
    expect(find.text('1.0×'), findsOneWidget);
    expect(find.text('720p'), findsOneWidget); // batch235 菜单显具体档位
    expect(find.byIcon(Icons.play_arrow), findsOneWidget);
    expect(find.byIcon(Icons.replay_10), findsOneWidget);
    expect(find.byIcon(Icons.forward_10), findsOneWidget);
    await _shot(tester, 'shot73', 'batch73-video-player-ui.png');

    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: RepaintBoundary(
          key: const ValueKey('shot73f'),
          child: VideoPlayerScreen(
            book: book,
            repository: repo,
            debugForceFallback: true,
            debugContent: parseVideoContent({
              'webview':
                  'data:text/html;charset=utf-8,${Uri.encodeComponent(_playerHtml)}',
            }),
            debugMetas: metas,
          ),
        ),
      ),
    );
    await _settle(tester);
    expect(find.text('自定义播放器'), findsOneWidget);
    expect(find.byIcon(Icons.arrow_back), findsOneWidget);
    // 兜底页不显示原生底部功能行、不铺错误原文。
    expect(find.byKey(const ValueKey('video-function-row')), findsNothing);
    expect(find.textContaining('Missing scheme'), findsNothing);
    expect(find.textContaining('%3C'), findsNothing);
    await _shot(tester, 'shot73f', 'batch73-video-fallback.png');
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
