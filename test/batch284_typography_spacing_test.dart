// batch284：段距精确生效（fontSize×段距，不再整行取整）、
// 行距只管行内不改变段间空白；quote/list 全效；同盒最小距
// 改叠加；EPUB 源声明 margin 不被段距覆盖（口径保持）。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/core/reader_settings.dart';
import 'package:moli_reader/features/reader/interface_panel.dart';
import 'package:moli_reader/features/reader/pagination.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

Future<void> _loadFonts() async {
  Future<void> load(String family, String path) async {
    final file = File(path);
    if (!file.existsSync()) return;
    final loader = FontLoader(family)
      ..addFont(Future.value(ByteData.view(file.readAsBytesSync().buffer)));
    await loader.load();
  }

  var dir = File(Platform.resolvedExecutable).parent;
  for (var i = 0; i < 8; i++) {
    final fontsDir = '${dir.path}/bin/cache/artifacts/material_fonts';
    if (File('$fontsDir/Roboto-Regular.ttf').existsSync()) {
      await load('Roboto', '$fontsDir/Roboto-Regular.ttf');
      break;
    }
    if (dir.parent.path == dir.path) break;
    dir = dir.parent;
  }
  await load('Noto Serif SC', 'assets/fonts/NotoSerifSC-VF.ttf');
}

ReaderStyles _styles(ReaderSettings s) =>
    ReaderStyles(settings: s, palette: readingPalettes.first);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const a = ContentBlock.paragraph('甲段落。');
  const b = ContentBlock.paragraph('乙段落。');

  test('段距每 0.1 档精确 distinct：gap = 字号×段距', () {
    var previous = -1.0;
    for (var i = 0; i <= 15; i++) {
      final ps = i / 10;
      final gap = _styles(ReaderSettings(paragraphSpacing: ps))
          .gapBetween(a, b);
      expect(gap, closeTo(19 * ps, 0.001), reason: 'ps=$ps');
      expect(gap, greaterThan(previous), reason: 'ps=$ps 必须比上一档大');
      previous = gap;
    }
    // 用户原话复现点：1 之前一样、之后一样 —— 现在 0.9/1.0/1.1 全不同。
    double gapAt(double ps) =>
        _styles(ReaderSettings(paragraphSpacing: ps)).gapBetween(a, b);
    expect(gapAt(0.5), closeTo(9.5, 0.001));
    expect(gapAt(1.0), closeTo(19, 0.001));
    expect(gapAt(1.5), closeTo(28.5, 0.001));
  });

  test('行距变化不改变段间空白像素', () {
    for (final ps in [0.0, 0.5, 1.0, 1.5]) {
      final gaps = {
        for (final lh in [1.4, 1.7, 1.9, 2.1, 2.4])
          _styles(ReaderSettings(lineHeight: lh, paragraphSpacing: ps))
              .gapBetween(a, b),
      };
      expect(gaps, hasLength(1), reason: 'ps=$ps 行距不得影响段距');
      expect(gaps.single, closeTo(19 * ps, 0.001));
    }
  });

  test('行距每 0.1 档行盒 distinct（字号 14/19/32）', () {
    for (final fs in [14.0, 19.0, 32.0]) {
      var previous = -1.0;
      for (var i = 14; i <= 24; i++) {
        final unit = ReaderChromeGeometry.lineUnitFor(
          ReaderSettings(fontSize: fs, lineHeight: i / 10),
        );
        expect(unit, greaterThan(previous), reason: 'fs=$fs lh=${i / 10}');
        previous = unit;
      }
    }
  });

  test('quote/list 段距全效（旧 ×0.5 半效已理顺）', () {
    final styles = _styles(const ReaderSettings(paragraphSpacing: 1.0));
    const quote = ContentBlock.quote('引文。');
    const item = ContentBlock.listItem('条目', kind: ListKind.unordered);
    expect(styles.gapBetween(quote, b), closeTo(19, 0.001));
    expect(styles.gapBetween(a, quote), closeTo(19, 0.001));
    expect(styles.gapBetween(item, item), closeTo(19, 0.001));
    // ps=0 时与旧版一致（发明基础距整行取整后为 0）。
    final zero = _styles(const ReaderSettings());
    expect(zero.gapBetween(quote, b), 0);
    expect(zero.gapBetween(item, item), 0);
    expect(zero.gapBetween(a, b), 0);
  });

  test('标题整行间距为下限，段距不叠加不缩小', () {
    const head = ContentBlock.heading('标题');
    for (final ps in [0.0, 0.5, 1.0, 1.5]) {
      final styles = _styles(ReaderSettings(paragraphSpacing: ps));
      expect(styles.gapBetween(a, head), closeTo(36, 0.001), reason: 'ps=$ps');
      expect(styles.gapBetween(head, b), 0, reason: 'ps=$ps');
    }
  });

  test('EPUB 源声明 margin/spaceBefore 不被段距覆盖（口径保持）', () {
    const cssB = ContentBlock.paragraph('乙', spaceBeforeEm: 1.0);
    const physB = ContentBlock.paragraph('乙', marginTopEm: 1.0);
    for (final ps in [0.0, 1.5]) {
      final styles = _styles(ReaderSettings(paragraphSpacing: ps));
      // 源声明 1em=19dp，旧口径整行取整为一整行 36，段距不叠加。
      expect(styles.gapBetween(a, cssB), closeTo(36, 0.001), reason: 'ps=$ps');
      expect(styles.gapBetween(a, physB), closeTo(36, 0.001), reason: 'ps=$ps');
    }
    // 负 margin 精确不取整（旧行为保持）。
    const negB = ContentBlock.paragraph('乙', marginTopEm: -0.5);
    expect(
      _styles(const ReaderSettings(paragraphSpacing: 1.5)).gapBetween(a, negB),
      closeTo(-9.5, 0.001),
    );
  });

  test('同盒段距：0.18em 最小距叠加，每档 distinct，ps=0 不变', () {
    const boxA = ContentBlock.paragraph('甲', backgroundArgb: 0xFFF0F0F0);
    const boxB = ContentBlock.paragraph('乙', backgroundArgb: 0xFFF0F0F0);
    double gapAt(double ps) =>
        _styles(ReaderSettings(paragraphSpacing: ps)).gapBetween(boxA, boxB);
    expect(gapAt(0), closeTo(19 * 0.18, 0.001));
    expect(gapAt(0.1), closeTo(19 * 0.28, 0.001));
    expect(gapAt(1.0), closeTo(19 * 1.18, 0.001));
  });

  test('章末 trailing 段距精确；分页 fragment leadingGap 精确', () {
    final styles = _styles(const ReaderSettings(paragraphSpacing: 0.5));
    expect(styles.trailingGapFor(a), closeTo(9.5, 0.001));
    final blocks = List.generate(
      40,
      (i) => ContentBlock.paragraph('第$i段。${'春日读书字句铺开清晨的风进来。' * 3}'),
    );
    final pages = paginateBlocks(
      blocks: blocks,
      styles: styles,
      maxWidth: 350,
      maxHeight: 760,
    );
    for (final page in pages) {
      for (var i = 0; i < page.fragments.length; i++) {
        final f = page.fragments[i];
        if (i == 0) {
          expect(f.leadingGap, 0);
        } else if (f.start == 0) {
          expect(f.leadingGap, closeTo(9.5, 0.001), reason: '新段段距精确');
        }
      }
      // 不溢出内容盒。
      final used = page.fragments.fold<double>(
        page.chapterTitleHeight,
        (sum, f) => sum + f.leadingGap + f.height + f.trailingGap,
      );
      expect(used, lessThanOrEqualTo(760 + 0.5));
    }
  });

  test('引用字号/行高无死档（字号 14/15、行距 1.4–1.9）', () {
    expect(_styles(const ReaderSettings(fontSize: 14)).quote.fontSize, 13);
    expect(_styles(const ReaderSettings(fontSize: 15)).quote.fontSize, 14);
    var previous = -1.0;
    for (var i = 14; i <= 19; i++) {
      final h = _styles(ReaderSettings(lineHeight: i / 10)).quote.height!;
      expect(h, greaterThan(previous), reason: 'lh=${i / 10}');
      previous = h;
    }
    // 默认值不变。
    expect(_styles(const ReaderSettings()).quote.fontSize, 18);
    expect(_styles(const ReaderSettings()).quote.height, closeTo(1.8, 0.001));
  });

  testWidgets('截图：排版设置页 + 正文段距 0/0.5/1/1.5 对比', (tester) async {
    await tester.runAsync(_loadFonts);
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);

    Widget shot(Widget child) => MaterialApp(
      theme: MoliTheme.light(),
      home: RepaintBoundary(
        key: const ValueKey('shot'),
        child: Scaffold(backgroundColor: const Color(0xFFFAF8F5), body: child),
      ),
    );
    Future<void> capture(String name) async {
      await tester.pump();
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(const ValueKey('shot')),
      );
      await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 2);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        final dir = Directory(_outDir);
        await dir.create(recursive: true);
        await File('${dir.path}/$name')
            .writeAsBytes(bytes!.buffer.asUint8List());
      });
    }

    // 排版设置页（界面面板，段距 0.5）。
    await tester.pumpWidget(
      shot(
        ReaderInterfacePanel(
          settings: const ReaderSettings(paragraphSpacing: 0.5),
          onChanged: (_) {},
        ),
      ),
    );
    await capture('batch284-interface-panel.png');

    // 正文段距四档：同一组段落，段间空白 = 0/9.5/19/28.5dp。
    Widget column(double ps) {
      final styles = _styles(ReaderSettings(paragraphSpacing: ps));
      const paras = ['春日读书，字句在纸页上安静地铺开。', '清晨的风从窗缝里进来，远山如黛。', '她合上书，望着窗外的雨。'];
      return Expanded(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '段距 $ps',
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  fontFamily: 'Roboto',
                ),
              ),
              const SizedBox(height: 12),
              for (var i = 0; i < paras.length; i++) ...[
                if (i > 0)
                  SizedBox(
                    height: styles.gapBetween(
                      ContentBlock.paragraph(paras[i - 1]),
                      ContentBlock.paragraph(paras[i]),
                    ),
                  ),
                Text(
                  paras[i],
                  style: const TextStyle(
                    fontSize: 19,
                    height: 36 / 19,
                    fontFamily: 'Noto Serif SC',
                  ),
                ),
              ],
            ],
          ),
        ),
      );
    }

    await tester.pumpWidget(
      shot(
        Padding(
          padding: const EdgeInsets.only(top: 60),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [column(0), column(0.5), column(1.0), column(1.5)],
          ),
        ),
      ),
    );
    await capture('batch284-paragraph-spacing.png');
  });
}
