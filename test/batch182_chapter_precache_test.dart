// batch182：向前/向后预缓存按目录章节（四容器通用、不写页）、
// 光遇段评抽屉压过旧缓存 browser 声明、网络图限解码。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/reader/player_settings.dart';

void main() {
  test('按目录章节数：卷行跳过不占数、向前优先、0 不预缓存', () {
    // 目录：章 卷 章 章 章（下标 0..4），当前 2。
    const isVolume = [false, true, false, false, false];
    expect(
      precacheChapterIndices(
        isVolume: isVolume,
        current: 2,
        settings: const PlayerSettings(forwardPrecache: 2, backwardPrecache: 1),
      ),
      [3, 0, 4],
    );
    expect(
      precacheChapterIndices(
        isVolume: isVolume,
        current: 2,
        settings: const PlayerSettings(forwardPrecache: 0, backwardPrecache: 0),
      ),
      isEmpty,
    );
    expect(
      precacheChapterIndices(
        isVolume: isVolume,
        current: 4,
        settings: const PlayerSettings(
          forwardPrecache: 30,
          backwardPrecache: 30,
        ),
      ),
      [3, 2, 0],
    );
  });

  test('四容器都接章节预缓存，光遇段评走抽屉', () {
    String read(String p) => File(p).readAsStringSync();
    for (final f in [
      'lib/features/reader/reader_screen.dart',
      'lib/features/reader/comic_reader_screen.dart',
      'lib/features/reader/audio_player_screen.dart',
      'lib/features/reader/video_player_screen.dart',
    ]) {
      expect(read(f), contains('precacheChapterIndices'), reason: f);
    }
    final settings = read('lib/features/reader/player_settings.dart');
    expect(settings, isNot(contains("} 页'")));
    // tap 当前逻辑压过旧缓存声明。
    final store = read('lib/features/extensions/extension_store.dart');
    expect(
      store.indexOf('paragraphComment.tap'),
      lessThan(store.indexOf('paragraphCommentDeclaredResult(ref)')),
    );
    final guangyu = File(
      '/home/hatch/workspace/your_files/extensions/guangyu-aggregate.js',
    ).readAsStringSync();
    expect(guangyu, contains('paragraphComment.tap'));
    expect(guangyu, contains('getParagraphComments'));
    expect(guangyu, contains('open: "drawer"'));
    // 网络兜底图/封面限解码宽。
    expect(
      read('lib/features/reader/reader_screen.dart'),
      contains('cacheWidth:'),
    );
    expect(
      read('lib/features/reader/audio_player_screen.dart'),
      contains('cacheWidth: 720'),
    );
  });

  testWidgets('其它设置预缓存只显数字截图', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    playerSettingsCache.value = const PlayerSettings();
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: RepaintBoundary(
          key: const ValueKey('shot'),
          child: OtherSettingsPage(repository: LibraryRepository(db)),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('向前预缓存'), findsOneWidget);
    expect(find.text('向后预缓存'), findsOneWidget);
    expect(find.text('1'), findsNWidgets(2));
    expect(find.text('1 页'), findsNothing);
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      final dir = Directory('/home/hatch/workspace/your_files/screenshots');
      await dir.create(recursive: true);
      await File('${dir.path}/batch182-chapter-precache-settings.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });
  });
}
