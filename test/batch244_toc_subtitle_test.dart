// batch244：目录章节小字。扩展章节 wordCount/updateTime/subtitle
// （顶层或 extra）解析，软件拼小字，目录抽屉标题下方显示；
// 无小字目录行高不变。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/reader/contents_sheet.dart';

void main() {
  test('章节小字解析：extra 字数时间、自声明优先、时长、容错', () {
    final a = ExtensionChapter.tryFromJson({
      'id': '1',
      'title': '第1章 空屋',
      'extra': {'wordCount': 2345, 'firstPassTime': 'x'},
      'updateTime': '2022-12-04',
    })!;
    expect(a.title, '第1章 空屋');
    expect(a.wordCount, 2345);
    expect(a.tocSubtitle, '2345字 · 2022-12-04');

    final b = ExtensionChapter.tryFromJson({
      'id': '2',
      'title': '第2章',
      'wordCount': '3,000',
      'extra': {'updateTime': '2023-01-01', 'subtitle': '作者的话'},
    })!;
    expect(b.wordCount, 3000);
    expect(b.tocSubtitle, '作者的话');

    final c = ExtensionChapter.tryFromJson({
      'id': '3',
      'title': '第1集',
      'duration': 754,
    })!;
    expect(c.tocSubtitle, '12:34');

    final d = ExtensionChapter.tryFromJson({
      'id': '4',
      'title': '第3章',
      'wordCount': '',
      'updateTime': {'bad': true},
    })!;
    expect(d.tocSubtitle, isNull);

    // JSON 往返保留（入架 meta 重进不丢）。
    final round = ExtensionChapter.tryFromJson(a.toJson())!;
    expect(round.tocSubtitle, a.tocSubtitle);
    expect(round.wordCount, 2345);
  });

  testWidgets('目录抽屉显示小字并截图', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const metas = [
      ChapterMeta(
        index: 0,
        title: '第1章 空屋',
        wordCount: 2345,
        subtitle: '2345字 · 2022-12-04',
      ),
      ChapterMeta(
        index: 1,
        title: '第2章 说谎的人与很长很长的章节标题需要两行显示完整',
        wordCount: 3000,
        subtitle: '3000字 · 2022-12-05',
        isVip: true,
      ),
      ChapterMeta(index: 2, title: '第3章 无小字', wordCount: 0),
    ];
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: Scaffold(
          body: RepaintBoundary(
            key: const ValueKey('shot244'),
            child: TocChaptersView(
              metas: metas,
              currentIndex: 0,
              fallbackTitle: '示例书',
              onSelect: (_) {},
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('2345字 · 2022-12-04'), findsOneWidget);
    expect(find.text('3000字 · 2022-12-05'), findsOneWidget);
    expect(find.text('VIP'), findsOneWidget);
    expect(tester.takeException(), isNull);

    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot244')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      const outDir = '/home/hatch/workspace/your_files/screenshots';
      Directory(outDir).createSync(recursive: true);
      File('$outDir/batch244-toc-subtitle.png')
          .writeAsBytesSync(bytes!.buffer.asUint8List());
    });
  });
}
