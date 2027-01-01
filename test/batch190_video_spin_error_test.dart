// batch190：视频一直转圈——取址 30 秒超时、缓冲看门狗、
// 原生错误码明确文案、空地址明确报错停圈。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/reader/video_player_screen.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

void main() {
  test('缓冲看门狗：15 秒不动重播，再 15 秒报错', () {
    expect(
      videoBufferingAction(
        elapsed: const Duration(seconds: 14),
        positionAdvanced: false,
        retries: 0,
      ),
      VideoBufferingAction.wait,
    );
    expect(
      videoBufferingAction(
        elapsed: const Duration(seconds: 15),
        positionAdvanced: false,
        retries: 0,
      ),
      VideoBufferingAction.retry,
    );
    expect(
      videoBufferingAction(
        elapsed: const Duration(seconds: 15),
        positionAdvanced: false,
        retries: 1,
      ),
      VideoBufferingAction.fail,
    );
    expect(
      videoBufferingAction(
        elapsed: const Duration(minutes: 5),
        positionAdvanced: true,
        retries: 1,
      ),
      VideoBufferingAction.wait,
    );
  });

  test('原生错误码明确文案', () {
    expect(videoNativeErrorText(1, -1004), contains('网络读取失败'));
    expect(videoNativeErrorText(1, -1004), contains('extra=-1004'));
    expect(videoNativeErrorText(1, -1010), contains('不支持的视频编码'));
    expect(videoNativeErrorText(100, null), contains('播放服务中断'));
  });

  testWidgets('空播放地址明确报错停圈并截图', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    addTearDown(db.close);
    const book = Book(
      id: 'video190',
      title: '根本没有这种副本',
      author: '导演甲',
      format: 'extension',
      fileName: 'video190',
      totalWords: 0,
      addedAt: 0,
      sourcePath: '',
      sourceBytes: 0,
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: RepaintBoundary(
          key: const ValueKey('shot190'),
          child: VideoPlayerScreen(
            book: book,
            repository: repo,
            initialLandscape: false,
            debugContent: const VideoContent(url: ''),
            debugMetas: const [
              ChapterMeta(
                index: 0,
                title: '第75集',
                wordCount: 0,
                locator: 'e75',
              ),
            ],
          ),
        ),
      ),
    );
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    final error = tester.widget<Text>(
      find.byKey(const ValueKey('video-error-text')),
    );
    expect(error.data, contains('扩展没返回播放地址'));
    expect(find.byKey(const ValueKey('video-spinner')), findsNothing);
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot190')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      await Directory(_outDir).create(recursive: true);
      await File('$_outDir/batch190-video-error.png')
          .writeAsBytes(data!.buffer.asUint8List());
    });
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
