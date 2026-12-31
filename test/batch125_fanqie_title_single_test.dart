// batch125：番茄普通书章节标题重复（真机截图《网游之死亡武侠》
// 第1章 通过面试双显）。
// 根因：番茄 v1.4.0 html 原样保留普通标题
// <h1 class="chapterTitle1">第1章 通过面试</h1>（无 titleBg/
// 颜色/背景图），text 已剥标题但 html 没剥；软件只对设计
// 标题（背景图/颜色）不叠加合成标题，普通 h1 与合成标题
// 双显。用户定过标题不去重尊重原来源，软件层不做去重；
// 修复在番茄扩展 v1.4.1：html 普通重复标题与 text 一样剥
// 掉，设计标题保留。本测试以扩展修复后返回的普通 html
// （无 h1）验证阅读器只出合成标题一份，设计标题仍单份。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_html_content.dart';
import 'package:moli_reader/features/reader/pagination.dart';
import 'package:moli_reader/features/reader/reader_screen.dart';
import 'package:moli_reader/import/parsed_book.dart';

// 番茄 v1.4.1 对《网游之死亡武侠》第1章实际返回的 html 形状
// （node 真跑核对：h1 已剥，正文 blk 段保留）。
const _plainHtml = '''
<header></header><article>
<p idx="0"><blk>（看过网络黑侠网游的兄弟姐妹请戳这里，笔芯）</blk></p>
<p idx="1"><blk>2030年。</blk></p>
<p idx="2"><blk>AI的爆炸式增长，越来越多工厂二十四小时熄灯连轴转，导致全球失业率急剧攀升。</blk></p>
<p idx="3"><blk>大部分学校倒闭。</blk></p>
<p idx="4"><blk>年轻人开始走上娱乐赛道。</blk></p>
</article>
''';

// 设计标题（十日终焉形状）：扩展保留，软件不叠加合成标题。
const _designedHtml = '''
<html><head><style>
.titleBg { background-image: url(https://img.test/title-line.png); }
.title-l { color: #946C47 !important; text-align: left; }
</style></head><body>
<h1 class="chapterTitle1 chapterTitle titleBg title-l"><blk>第一章<br/>空屋</blk></h1>
<p><blk>一个老旧的钨丝灯被黑色的电线悬在屋子中央。</blk></p>
</body></html>
''';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('普通 html 无重复标题、设计标题仍单份', () {
    final plain = extensionHtmlToBlocks(_plainHtml);
    expect(
      plain.where((b) => b.type == BlockType.heading),
      isEmpty,
      reason: '扩展已剥普通 h1，blocks 不应再有标题块',
    );
    expect(plain.any((b) => b.text.contains('通过面试')), isFalse);
    expect(
      chapterNeedsTitleBlock(plain, '第1章 通过面试'),
      isTrue,
      reason: '只出阅读器合成标题一份',
    );

    final designed = extensionHtmlToBlocks(_designedHtml);
    expect(designed.where((b) => b.type == BlockType.heading).length, 1);
    expect(
      chapterNeedsTitleBlock(designed, '第1章 空屋'),
      isFalse,
      reason: '设计标题保留且不叠加合成标题',
    );
  });

  testWidgets('截图：普通章只显示一份标题', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = LibraryRepository(db);
    await tester.runAsync(() async {
      await repo.insertParsedBook(
        ParsedBook(
          id: 'fanqie-plain-title-book',
          title: '网游之死亡武侠',
          author: '夜眸藏锋',
          format: 'extension',
          fileName: 'test',
          assets: const [],
          chapters: [
            ParsedChapter(
              title: '第1章 通过面试',
              blocks: extensionHtmlToBlocks(_plainHtml),
            ),
          ],
        ),
      );
    });
    final book = await repo.getBook('fanqie-plain-title-book');
    await tester.pumpWidget(
      RepaintBoundary(
        key: const ValueKey('shot125'),
        child: MaterialApp(
          theme: MoliTheme.light(),
          home: ReaderScreen(book: book!, repository: repo),
        ),
      ),
    );
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pump();
    expect(find.byType(ReaderScreen), findsOneWidget);
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot125')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      const outDir = '/home/hatch/workspace/your_files/screenshots';
      Directory(outDir).createSync(recursive: true);
      File('$outDir/batch125-fanqie-single-title.png')
          .writeAsBytesSync(bytes!.buffer.asUint8List());
    });
  });
}
