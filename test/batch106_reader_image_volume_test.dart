// batch106：阅读器正文图片渲染 + 目录分卷。
// 扩展正文 Markdown/HTML/裸链接图片段转图片块；章节 volumeName
// 自动插卷行（番茄十日终焉 10 卷），卷行不计章数。
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/features/extensions/paragraph_comments.dart';
import 'package:moli_reader/features/reader/contents_sheet.dart';

void main() {
  test('正文图片段：Markdown/HTML/裸链接/段内混排转图片块', () {
    final blocks = extensionTextToContentBlocks(
      '![卷首图](https://img.test/pager.png)\n'
      '第一段文字。\n'
      '<img src="https://img.test/a.jpg">\n'
      'https://img.test/b.webp\n'
      '前文 ![插图](https://img.test/c.png) 后文。\n'
      '普通链接 https://example.com 不是图片。',
    );
    expect(blocks.map((b) => b.type), [
      BlockType.image,
      BlockType.paragraph,
      BlockType.image,
      BlockType.image,
      BlockType.paragraph,
      BlockType.image,
      BlockType.paragraph,
      BlockType.paragraph,
    ]);
    expect(blocks[0].imageUrl, 'https://img.test/pager.png');
    expect(blocks[0].imageRole, 'volumeCover');
    expect(blocks[0].imageCaption, isNull);
    expect(blocks[5].imageCaption, '插图');
    // JSON 往返保留 imageUrl（章节缓存落盘后重开仍能渲染）。
    final round = ContentBlock.fromJson(blocks[0].toJson());
    expect(round.type, BlockType.image);
    expect(round.imageUrl, 'https://img.test/pager.png');
    // 段评路径同样出图片块，不把图片段当文字加气泡。
    final withPara = extensionBlocksWithParagraphComments(
      '![卷首图](https://img.test/pager.png)\n正文段。',
      [const ParagraphCommentRef(index: 1, count: 5667, url: 'https://x/p')],
    );
    expect(withPara[0].type, BlockType.image);
    expect(withPara[1].text, contains('💬5667'));
  });

  test('目录分卷：volumeName 变化插卷行，已有卷行不重复', () {
    final chapters = withVolumeRows([
      const ExtensionChapter(
        id: '1',
        title: '第1章 空屋',
        volumeName: '第一卷：我听到了你们',
      ),
      const ExtensionChapter(
        id: '2',
        title: '第2章 说谎',
        volumeName: '第一卷：我听到了你们',
      ),
      const ExtensionChapter(
        id: '3',
        title: '第101章 破灾',
        volumeName: '第二卷：我看到了你们',
      ),
    ]);
    expect(chapters.map((c) => c.title), [
      '第一卷：我听到了你们',
      '第1章 空屋',
      '第2章 说谎',
      '第二卷：我看到了你们',
      '第101章 破灾',
    ]);
    expect(chapters.where((c) => c.isVolume).length, 2);
    expect(chapters.where((c) => !c.isVolume).length, 3);
    // 扩展自己返回卷行（番茄 v1.2.0）不重复插。
    final explicit = withVolumeRows([
      const ExtensionChapter(
        id: 'volume:第一卷',
        title: '第一卷',
        isVolume: true,
        volumeName: '第一卷',
      ),
      const ExtensionChapter(id: '1', title: '第1章', volumeName: '第一卷'),
    ]);
    expect(explicit.length, 2);
    // 解析别名：extra.volumeName / kind volume。
    final parsed = ExtensionChapter.tryFromJson({
      'id': '9',
      'title': '第9章',
      'extra': {'volumeName': '第三卷'},
    });
    expect(parsed?.volumeName, '第三卷');
    final volumeRow = ExtensionChapter.tryFromJson({
      'id': 'v1',
      'title': '第三卷',
      'kind': 'volume',
    });
    expect(volumeRow?.isVolume, isTrue);
    // 无卷名原样。
    expect(
      withVolumeRows([const ExtensionChapter(id: '1', title: '第1章')]).length,
      1,
    );
  });

  test('图片头宽高比与 MIME 嗅探', () {
    // PNG 390x844（番茄卷首图尺寸）。
    final png = Uint8List.fromList([
      0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, //
      0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52, //
      0, 0, 0x01, 0x86, 0, 0, 0x03, 0x4C,
    ]);
    expect(imageAspectRatio(png), closeTo(390 / 844, 0.001));
    expect(sniffImageMime(png, 'https://x/a'), 'image/png');
    expect(imageAspectRatio(Uint8List.fromList([1, 2, 3])), isNull);
  });

  testWidgets('分卷目录 + 卷首图页截图', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final metas = <ChapterMeta>[
      const ChapterMeta(
        index: 0,
        title: '第一卷：我听到了你们',
        wordCount: 0,
        kind: 'volume',
      ),
      const ChapterMeta(index: 1, title: '第1章 空屋', wordCount: 2400),
      const ChapterMeta(index: 2, title: '第2章 说谎', wordCount: 2300),
      const ChapterMeta(
        index: 3,
        title: '第二卷：我看到了你们',
        wordCount: 0,
        kind: 'volume',
      ),
      const ChapterMeta(index: 4, title: '第101章 破灾', wordCount: 2200),
    ];
    await tester.pumpWidget(
      RepaintBoundary(
        key: const ValueKey('shot106'),
        child: MaterialApp(
          theme: MoliTheme.light(),
          home: Scaffold(
            body: SafeArea(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(28, 20, 28, 0),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const Text(
                          '第1章 空屋',
                          style: TextStyle(
                            fontSize: 22,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 16),
                        // 卷首图占位（真机为下载落缓存的真实图片）。
                        Container(
                          height: 220,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(12),
                            gradient: const LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [Color(0xFF3A3F4A), Color(0xFF14161C)],
                            ),
                          ),
                          child: const Center(
                            child: Icon(
                              Icons.image_outlined,
                              color: Colors.white70,
                              size: 40,
                            ),
                          ),
                        ),
                        const SizedBox(height: 16),
                        const Text(
                          '一个老旧的钨丝灯被黑色的电线悬在屋子中央，闪烁着昏暗的光芒。',
                          style: TextStyle(fontSize: 18, height: 1.8),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  Expanded(
                    child: TocChaptersView(
                      metas: metas,
                      currentIndex: 1,
                      fallbackTitle: '十日终焉',
                      onSelect: (_) {},
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.textContaining('共 3 章'), findsOneWidget);
    expect(find.textContaining('共 2 卷'), findsOneWidget);

    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot106')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      const outDir = '/home/hatch/workspace/your_files/screenshots';
      Directory(outDir).createSync(recursive: true);
      File('$outDir/batch106-reader-image-volume.png')
          .writeAsBytesSync(bytes!.buffer.asUint8List());
    });
  });
}
