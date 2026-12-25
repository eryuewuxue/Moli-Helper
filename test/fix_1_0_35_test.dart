// 1.0.35 DS 补丁落地（排版审计后修正）：
// 1) 表格能在一页全显示就全在一页（整表原子块），但先守住
//    可读字号下限；放不下就降级逐行拆/切片/横滚，不再缩到 ~6dp。
// 2) 长按表格像图片：400ms 菜单（查看大图/复制表格文本），
//    全屏 fit 后捏合/双击放大矢量文本层。
// 3) 排版末行齐平/边距0无色块/药丸尊重源 CSS 不回归。
// 4) 缓存 layout-v12/pagination_cache_v11 + 表格布局版本入键。
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/core/reader_settings.dart';
import 'package:moli_reader/features/reader/image_viewer.dart';
import 'package:moli_reader/features/reader/pagination.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const settings = ReaderSettings();
  final styles = ReaderStyles(
    settings: settings,
    palette: readingPalettes.first,
  );

  TableCellData cell(
    String t, {
    int cs = 1,
    int rs = 1,
    double? w,
    bool header = false,
    double scale = 1.5,
  }) => TableCellData(
    text: t,
    colSpan: cs,
    rowSpan: rs,
    widthFraction: w,
    fontScale: header ? 2.0 : scale,
    header: header,
    align: ContentTextAlign.center,
  );

  /// 巨石城式 6 列宽表（声明 30/10/40/40 + auto、rowspan）。
  ContentBlock giantTable() => ContentBlock.table([
    TableRowData([cell('巨石城经济战纲要', cs: 6, header: true)]),
    TableRowData([
      cell('闭门会议楚光预测巨石城会谈判', rs: 3, w: 0.3),
      cell('第一张牌打出', w: 0.1),
      cell('2亿筹码贷款分八十年归还利息', w: 0.4),
      cell('让巨石城尝到贸易顺差的甜头', w: 0.4),
      cell('楚光开始预测巨石城会在这件事上让步', cs: 2, rs: 2),
    ]),
    TableRowData([
      cell('第二张牌打出'),
      cell('发行联合债券五年内放开兑换'),
      cell('联盟债务逐渐扩展到五点一亿'),
    ]),
    TableRowData([
      cell('第三张牌打出'),
      cell('让巨石城的老爷把自己的产业'),
      cell('老爷们迫不及待地把自己的'),
      cell('这张牌本来也应该是楚光主导', cs: 2),
    ]),
  ]);

  List<PageFragment> tableFragments(List<ReaderPage> pages) => [
    for (final page in pages)
      for (final f in page.fragments)
        if (f.tableRowEnd > f.tableRowStart || f.entireTable) f,
  ];

  test('版本与缓存同步 1.0.35 / layout-v12', () {
    expect(File('pubspec.yaml').readAsStringSync(), contains('1.1.0+110'));
    expect(MoliAppInfo.versionLabel, '1.1.0');
    expect(File('README.md').readAsStringSync(), contains('当前版本：1.1.0'));
    final src = File('lib/features/reader/reader_screen.dart')
        .readAsStringSync();
    expect(src, contains("'layout-v12'"));
    expect(src, contains("'pagination_cache_v11'"));
    expect(kTableLayoutCacheVersion, 2);
  });

  group('整表原子块', () {
    test('巨石城 6 列表整页全显示：不拆行、不横滚、允许字小到6dp档', () {
      final table = giantTable();
      final base = styles.tableLayout(table, 320);
      // 基线（降级路径）仍是宽表横滚几何，未被整页路径污染。
      expect(base.layoutWidth, greaterThan(320));
      expect(base.wholeOnPage, isFalse);

      final pages = paginateBlocks(
        blocks: [table],
        styles: styles,
        maxWidth: 320,
        maxHeight: 560,
      );
      final frags = tableFragments(pages);
      expect(frags, hasLength(1), reason: '整表只出一个 fragment');
      final frag = frags.single;
      expect(frag.entireTable, isTrue);
      expect(frag.tableRowStart, 0);
      expect(frag.tableRowEnd, table.tableRows.length);
      expect(frag.isSlice, isFalse);
      expect(frag.height, lessThanOrEqualTo(560.5));

      // 绘制端按 fragment 的 shrink 重放同一几何。
      final painted = styles.tableLayoutWhole(table, 320, frag.tableFontShrink);
      expect(painted.wholeOnPage, isTrue);
      expect(painted.layoutWidth, lessThanOrEqualTo(320.5));
      expect(painted.totalHeight, closeTo(frag.height, 0.01));
      // 用户明确选择“先整表一页，再长按放大”：最大单元格不低于
      // ~6dp 地板；这张巨石城 6 列表整页比多页/横滚优先。
      expect(19 * 2.0 * frag.tableFontShrink, greaterThanOrEqualTo(5.9));
    });

    test('剩余高度不够时整表推到下一页，不拆行', () {
      final table = ContentBlock.table([
        for (var r = 0; r < 6; r++)
          TableRowData([
            cell('第$r行左列内容', scale: 1),
            cell('第$r行右列内容', scale: 1),
          ]),
      ]);
      final filler = ContentBlock.paragraph('正文填充段落。' * 90);
      final pages = paginateBlocks(
        blocks: [filler, table],
        styles: styles,
        maxWidth: 340,
        maxHeight: 560,
      );
      final frags = tableFragments(pages);
      expect(frags, hasLength(1));
      expect(frags.single.entireTable, isTrue);
      // 表格不在第一页被拆出一部分。
      final firstPageTables = pages.first.fragments.where(
        (f) => f.entireTable || f.tableRowEnd > f.tableRowStart,
      );
      if (pages.length > 1) {
        expect(firstPageTables, isEmpty);
      }
    });

    test('小表行为不变：整表且不压缩', () {
      final table = ContentBlock.table([
        TableRowData([cell('甲', scale: 1), cell('乙', scale: 1)]),
        TableRowData([cell('丙', scale: 1), cell('丁', scale: 1)]),
      ]);
      final base = styles.tableLayout(table, 340);
      final pages = paginateBlocks(
        blocks: [table],
        styles: styles,
        maxWidth: 340,
        maxHeight: 560,
      );
      final frag = tableFragments(pages).single;
      expect(frag.entireTable, isTrue);
      expect(frag.tableFontShrink, base.fontShrink);
      expect(frag.height, closeTo(base.totalHeight, 0.01));
    });

    test('超页大表降级拆分：行全覆盖、无空白页、不崩', () {
      final table = ContentBlock.table([
        TableRowData([cell('表头甲', header: true), cell('表头乙', header: true)]),
        for (var r = 0; r < 90; r++)
          TableRowData([
            cell('第$r行这是一个比较长的单元格文本内容用于撑高表格行高啊', scale: 1),
            cell('第$r行右侧同样是比较长的单元格文本内容继续撑高啊啊', scale: 1),
          ]),
      ]);
      final pages = paginateBlocks(
        blocks: [table],
        styles: styles,
        maxWidth: 340,
        maxHeight: 500,
      );
      final frags = tableFragments(pages);
      expect(frags.length, greaterThan(1));
      expect(frags.every((f) => !f.entireTable), isTrue);
      expect(
        frags.map((f) => f.tableRowEnd).reduce((a, b) => a > b ? a : b),
        table.tableRows.length,
      );
      expect(pages.every((p) => p.fragments.isNotEmpty), isTrue);
    });

    test('极小页高收敛降级、无限高返回自然几何', () {
      final table = giantTable();
      final tiny = styles.tableLayoutForPage(table, 320, 40);
      expect(tiny.wholeOnPage, isFalse);
      final natural = styles.tableLayoutForPage(table, 320, double.infinity);
      expect(natural.wholeOnPage, isFalse);
      expect(natural.layoutWidth, greaterThan(320));
    });

    test('单格/空文本表不崩且整表', () {
      final table = ContentBlock.table([
        TableRowData([cell('', scale: 1)]),
      ]);
      final pages = paginateBlocks(
        blocks: [table],
        styles: styles,
        maxWidth: 340,
        maxHeight: 560,
      );
      expect(tableFragments(pages).single.entireTable, isTrue);
    });

    test('整页判定有缓存：同参数返回同一布局对象', () {
      final table = giantTable();
      final a = styles.tableLayoutForPage(table, 320, 560);
      final b = styles.tableLayoutForPage(table, 320, 560);
      expect(identical(a, b), isTrue);
      final painted = styles.tableLayoutWhole(table, 320, a.fontShrink);
      expect(painted.totalHeight, closeTo(a.totalHeight, 0.01));
    });

    test('超宽六列表用宽画布等比缩放，守住6dp并整表只占一页', () {
      // 用户书第15章表格的块级 JSON：11 行、不定长单元格、声明宽度、
      // rowspan 和 1.5/2.0 字号层级。放在仓库内，回归不依赖外部 EPUB。
      final raw = File('test/fixtures/jushi_table_block.json')
          .readAsStringSync();
      final table = ContentBlock.fromJson(
        jsonDecode(raw) as Map<String, dynamic>,
      );
      expect(table.tableRows.length, 11);
      final base = styles.tableLayout(table, 320);
      final layout = styles.tableLayoutForPage(table, 320, 504);
      expect(layout.wholeOnPage, isTrue);
      expect(layout.fitScale, lessThan(1));
      expect(layout.layoutWidth, closeTo(640, 1));
      expect(layout.paintedWidth, lessThanOrEqualTo(320.5));
      expect(layout.paintedHeight, lessThanOrEqualTo(504.5));
      // 原始窄画布的缩字量与 fitScale 的乘积才是屏幕上的有效缩字。
      expect(layout.fontShrink * layout.fitScale, lessThan(base.fontShrink));
      var maxCellScale = 0.0;
      for (final row in table.tableRows) {
        for (final cell in row.cells) {
          final s = (cell.fontScale ?? 1).clamp(0.5, 2.0).toDouble();
          if (s > maxCellScale) maxCellScale = s;
        }
      }
      final effectiveMaxFont =
          styles.styleFor(table).fontSize! *
          maxCellScale *
          layout.fontShrink *
          layout.fitScale;
      expect(effectiveMaxFont, greaterThanOrEqualTo(6.0));
      expect(
        effectiveMaxFont,
        greaterThan(7.5),
        reason: '宽画布减少折行后应比窄幅6dp方案更大，不是只把字缩得更小',
      );

      final pages = paginateBlocks(
        blocks: [table],
        styles: styles,
        maxWidth: 320,
        maxHeight: 504,
      );
      expect(pages, hasLength(1));
      final frag = tableFragments(pages).single;
      expect(frag.entireTable, isTrue);
      expect(frag.tableRowStart, 0);
      expect(frag.tableRowEnd, table.tableRows.length);
      // 分页会再扣掉块自身的内边距/标题预留，所以 fragment 的 fit 与
      // 直接传 504 的独立布局数值不同；它也必须仍满足同一组上限。
      expect(frag.tableFitScale, lessThan(1));
      expect(frag.tableCanvasWidth, greaterThan(320.5));
      expect(
        frag.tableFitScale * frag.tableFontShrink,
        lessThan(base.fontShrink),
      );
      expect(
        styles.styleFor(table).fontSize! *
            maxCellScale *
            frag.tableFontShrink *
            frag.tableFitScale,
        greaterThanOrEqualTo(6.0),
      );
      expect(frag.height, lessThanOrEqualTo(504.5));
      // 绘制端必须按同一大画布重排，再以 fitScale 同时缩宽高；
      // 不能只缩字号仍按320重排，也不能水平拉伸或裁掉右边列。
      final replay = styles
          .tableLayoutWhole(table, frag.tableCanvasWidth, frag.tableFontShrink)
          .copyWith(fitScale: frag.tableFitScale);
      expect(replay.paintedWidth, lessThanOrEqualTo(320.5));
      // frag.height = 上/下内边距 + 表格画布等比缩放后的高度。实测
      // 471.225 + 32.775 = 504.0，不能再要求表格本体等于整块高度。
      expect(replay.paintedHeight, lessThanOrEqualTo(frag.height + 0.01));
      expect(frag.height - replay.paintedHeight, greaterThan(0));
      expect(frag.height, lessThanOrEqualTo(504.5));
      // 同参数返回同一缓存对象由上一组既有测试负责；这里先后调用分页器
      // 与独立布局会切换 LRU，不能用对象同一性代替几何断言。
      final again = styles.tableLayoutForPage(table, 320, 504);
      expect(again.wholeOnPage, isTrue);
      expect(again.paintedWidth, closeTo(layout.paintedWidth, 0.01));
    });

    test('表格忽略继承来的行内 vertical-align：窄格文字必须正常折行', () {
      final raw = File('test/fixtures/jushi_table_block.json')
          .readAsStringSync();
      final table = ContentBlock.fromJson(
        jsonDecode(raw) as Map<String, dynamic>,
      );
      final layout = styles.tableLayoutForPage(table, 320, 504);
      final sourceCell = table.tableRows
          .expand((row) => row.cells)
          .singleWhere((cell) => cell.text == '第一张');
      // 原书 td 的 vertical-align:middle 会继承到每个行内 span。
      expect(
        sourceCell.spans.any((s) => s.style.verticalAlign == 'middle'),
        isTrue,
      );
      final built = styles.buildCellSpan(table, sourceCell, layout.fontShrink);
      // 修复前该段被包成软换行 false 的 WidgetSpan，行数恒为1，文字被裁。
      expect(built.placeholderDimensions, isEmpty);
      var widgetSpans = 0;
      built.span.visitChildren((span) {
        if (span is WidgetSpan) widgetSpans++;
        return true;
      });
      expect(widgetSpans, 0);
      final painter = TextPainter(
        text: built.span,
        textDirection: TextDirection.ltr,
        textScaler: TextScaler.noScaling,
      )..layout(maxWidth: 20.0);
      expect(painter.computeLineMetrics().length, greaterThan(1));
      expect(painter.height, greaterThan(21.5));
      painter.dispose();
    });

    test('缓存签名含 table-fit-v1，旧整表 fragment 可序列化新字段', () {
      final src = File('lib/features/reader/reader_screen.dart')
          .readAsStringSync();
      expect(src, contains('table-fit-v1'));
      expect(src, contains('f.tableFitScale'));
      expect(src, contains('f.tableCanvasWidth'));
    });
    test('极小页高低于6dp下限时收敛为不整页（超页拆行由上一组覆盖）', () {
      final table = giantTable();
      final base = styles.tableLayout(table, 320);
      // 极矮的 40dp 页连 ~6dp 地板也塞不下，才放弃整表缩放；
      // 300dp 已恢复为可整页（见上一组），不能再用旧 9dp 要求。
      final noFit = styles.tableLayoutForPage(table, 320, 40);
      expect(noFit.wholeOnPage, isFalse);
      expect(noFit.fontShrink, closeTo(base.fontShrink, 1e-9));

      // 真实“超页大表”回退逐行拆/不空白页由上一组覆盖；这里仅验证
      // 极矮页不会无限缩字来硬撑整页，返回可降级的 base 几何。
    });
  });

  group('长按表格 + 全屏查看', () {
    test('接线：400ms 独占、菜单两项、查看器入口', () {
      final src = File('lib/features/reader/reader_screen.dart')
          .readAsStringSync();
      expect(src, contains('_onTableLongPress'));
      expect(src, contains('onTableLongPress'));
      expect(src, contains("'查看大图'"));
      expect(src, contains("'复制表格文本'"));
      expect(src, contains('showReaderTableViewer'));
      expect(src, contains('表格，长按查看大图'));
      final viewer = File('lib/features/reader/image_viewer.dart')
          .readAsStringSync();
      expect(viewer, contains('class ReaderTableViewer'));
      expect(viewer, contains('showReaderTableViewer'));
      expect(viewer, contains('_ZoomableScaffold'));
    });

    testWidgets('全屏先 fit 全表、双击放大、关闭按钮在', (tester) async {
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        const MaterialApp(
          home: ReaderTableViewer(
            naturalSize: Size(800, 1200),
            table: ColoredBox(color: Colors.white),
          ),
        ),
      );
      await tester.pump();
      final viewer = tester.widget<InteractiveViewer>(
        find.byType(InteractiveViewer),
      );
      expect(viewer.constrained, isFalse);
      expect(viewer.maxScale, 6);
      final controller = viewer.transformationController!;
      // fit = min(400/800, 800/1200) = 0.5，全表可见。
      expect(controller.value.getMaxScaleOnAxis(), closeTo(0.5, 0.01));
      expect(find.byTooltip('关闭表格'), findsOneWidget);

      await tester.tap(find.byType(InteractiveViewer));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(find.byType(InteractiveViewer));
      await tester.pumpAndSettle();
      expect(
        controller.value.getMaxScaleOnAxis(),
        greaterThan(0.5 * 2),
        reason: '双击放大到约 2.5x fit',
      );
      await tester.tap(find.byType(InteractiveViewer));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(find.byType(InteractiveViewer));
      await tester.pumpAndSettle();
      expect(controller.value.getMaxScaleOnAxis(), closeTo(0.5, 0.01));
    });

    testWidgets('图片查看器行为不变（fit=1、双击 2.5x）', (tester) async {
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        const MaterialApp(home: ReaderImageViewer(caption: '图注')),
      );
      await tester.pump();
      final viewer = tester.widget<InteractiveViewer>(
        find.byType(InteractiveViewer),
      );
      expect(viewer.constrained, isTrue);
      expect(viewer.minScale, 1);
      expect(viewer.maxScale, 5);
      expect(find.byTooltip('关闭图片'), findsOneWidget);
      expect(find.text('图注'), findsOneWidget);
    });
  });

  group('排版回归（末行/边距0/药丸）', () {
    test('长文单元格左对齐不拉散末行、表头居中', () {
      const long = TableCellData(
        text: '这是一个很长的单元格文本内容需要左对齐阅读才舒服一些啊',
        align: ContentTextAlign.center,
      );
      expect(styles.cellAlign(long), TextAlign.start);
      const head = TableCellData(text: '题', header: true);
      expect(styles.cellAlign(head), TextAlign.center);
    });

    test('边距 0 贴分割线：dividerGap 恒声明值', () {
      const s = ReaderSettings(
        headerMarginBottom: 0,
        footerMarginTop: 0,
        marginTop: 0,
        marginBottom: 0,
      );
      final g = ReaderChromeGeometry.compute(
        390,
        844,
        settings: s,
        topInset: 24,
        bottomInset: 16,
      );
      expect(g.headerDividerGap, 0);
      expect(g.footerDividerGap, 0);
    });
  });
}
