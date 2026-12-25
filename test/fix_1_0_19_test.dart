// 1.0.19: EPUB style completion (@media, structural pseudo-classes,
// sibling selectors, ::first-letter, float/width, block margins,
// background-size, table col widths + cell vertical-align, cjk/kana
// list markers, @font-face src preference, fixed-layout single-image
// page) + SnackBar no-animation first-frame position.
import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/import/epub_parser.dart';
import 'package:moli_reader/import/parsed_book.dart';
import 'package:drift/native.dart';
import 'package:moli_reader/core/reader_settings.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/features/reader/reader_screen.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:moli_reader/widgets/moli_page_route.dart';
import 'package:moli_reader/widgets/moli_snackbar.dart';

const _png1x1 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8Xw8AAwMCAO+ip1sAAAAASUVORK5CYII=';

ParsedBook parseBody(
  String body, {
  String css = '',
  Map<String, Object> extraFiles = const {},
  String opfExtra = '',
}) {
  final archive = Archive();
  void add(String path, Object content) {
    final bytes = content is String
        ? Uint8List.fromList(utf8.encode(content))
        : content as Uint8List;
    archive.add(ArchiveFile.bytes(path, bytes));
  }

  add('mimetype', 'application/epub+zip');
  add(
    'META-INF/container.xml',
    '<?xml version="1.0"?><container version="1.0" '
        'xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
        '<rootfiles><rootfile full-path="OEBPS/content.opf" '
        'media-type="application/oebps-package+xml"/></rootfiles></container>',
  );
  final manifest = StringBuffer(
    '<item id="ch1" href="ch1.xhtml" media-type="application/xhtml+xml"/>',
  );
  if (css.isNotEmpty) {
    manifest.write('<item id="css" href="style.css" media-type="text/css"/>');
    add('OEBPS/style.css', css);
  }
  var i = 0;
  for (final entry in extraFiles.entries) {
    final ext = entry.key.split('.').last.toLowerCase();
    final mime = switch (ext) {
      'png' => 'image/png',
      'ttf' => 'font/ttf',
      'woff2' => 'font/woff2',
      _ => 'application/octet-stream',
    };
    manifest.write(
      '<item id="extra${i++}" href="${entry.key}" media-type="$mime"/>',
    );
    add('OEBPS/${entry.key}', entry.value);
  }
  add(
    'OEBPS/content.opf',
    '<?xml version="1.0" encoding="UTF-8"?>'
        '<package xmlns="http://www.idpf.org/2007/opf" version="3.0" '
        'unique-identifier="book-id">'
        '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">'
        '<dc:identifier id="book-id">urn:uuid:rich-test</dc:identifier>'
        '<dc:title>测试书</dc:title><dc:creator>测试</dc:creator>'
        '<dc:language>zh-CN</dc:language>$opfExtra</metadata>'
        '<manifest>$manifest</manifest>'
        '<spine><itemref idref="ch1"/></spine></package>',
  );
  add(
    'OEBPS/ch1.xhtml',
    '<?xml version="1.0" encoding="utf-8"?>'
        '<html xmlns="http://www.w3.org/1999/xhtml">'
        '<head><title>第一章</title></head>'
        '<body>$body</body></html>',
  );
  return EpubParser.parse(
    bytes: ZipEncoder().encodeBytes(archive),
    fileName: 'rich.epub',
    fileHash: 'rich-hash',
  );
}

List<ContentBlock> blocksOf(
  String body, {
  String css = '',
  Map<String, Object> extraFiles = const {},
  String opfExtra = '',
}) => parseBody(
  body,
  css: css,
  extraFiles: extraFiles,
  opfExtra: opfExtra,
).chapters.first.blocks;

ContentBlock blockWith(List<ContentBlock> blocks, String text) =>
    blocks.firstWhere((b) => b.text.contains(text));

void main() {
  test('@media screen applies, print does not', () {
    final blocks = blocksOf(
      '<p class="a">甲</p><p class="b">乙</p>',
      css:
          '@media screen { .a { color: #ff0000; } }'
          '@media print { .b { color: #00ff00; } }',
    );
    expect(blockWith(blocks, '甲').colorArgb, 0xFFFF0000);
    expect(blockWith(blocks, '乙').colorArgb, isNot(0xFF00FF00));
  });

  test('structural pseudo-classes and sibling selectors', () {
    final blocks = blocksOf(
      '<div><p>一</p><p>二</p><p>三</p></div><h2>题</h2><p>邻</p><p>远</p>',
      css:
          'div p:first-child { color: #ff0000; }'
          'div p:nth-child(2) { color: #00aa00; }'
          'div p:last-child { color: #0000ff; }'
          'h2 + p { color: #aa00aa; }',
    );
    expect(blockWith(blocks, '一').colorArgb, 0xFFFF0000);
    expect(blockWith(blocks, '二').colorArgb, 0xFF00AA00);
    expect(blockWith(blocks, '三').colorArgb, 0xFF0000FF);
    expect(blockWith(blocks, '邻').colorArgb, 0xFFAA00AA);
    expect(blockWith(blocks, '远').colorArgb, isNot(0xFFAA00AA));
  });

  test('::first-letter drop cap span, indent cleared', () {
    final blocks = blocksOf(
      '<p class="cap">茉莉花开满园香。</p>',
      css: '.cap::first-letter { font-size: 2.6em; color: #c00000; }',
    );
    final block = blockWith(blocks, '茉莉');
    final span = block.spans.firstWhere((s) => s.start == 0);
    expect(span.end, 1);
    expect(span.style.fontScale, closeTo(2.6, 0.01));
    expect(span.style.colorArgb, 0xFFC00000);
    expect(block.firstLineIndentEm, 0);
  });

  test('float and width on image, block margins, background-size', () {
    final blocks = blocksOf(
      '<figure class="fl"><img src="a.png" alt="图"/></figure>'
      '<p class="m">正文段落。</p>',
      css:
          '.fl { float: right; width: 40%; }'
          '.m { margin-top: 1.5em; margin-bottom: 0.5em;'
          ' background-size: contain; }',
      extraFiles: {'a.png': base64Decode(_png1x1)},
    );
    final image = blocks.firstWhere((b) => b.type == BlockType.image);
    expect(image.floatSide, 'right');
    expect(image.widthFraction, closeTo(0.4, 0.001));
    final para = blockWith(blocks, '正文');
    expect(para.spaceBeforeEm, closeTo(1.5, 0.001));
    expect(para.spaceAfterEm, closeTo(0.5, 0.001));
    expect(para.backgroundSize, 'contain');
    // JSON round-trip keeps the new fields.
    final decoded = ContentBlock.fromJson(image.toJson());
    expect(decoded.floatSide, 'right');
    expect(decoded.widthFraction, closeTo(0.4, 0.001));
  });

  test('table col widths and cell vertical-align', () {
    final blocks = blocksOf(
      '<table><colgroup><col style="width:30%"/><col style="width:70%"/>'
      '</colgroup><tr><td class="v">左</td><td>右</td></tr></table>',
      css: '.v { vertical-align: bottom; }',
    );
    final table = blocks.firstWhere((b) => b.isTable);
    final cells = table.tableRows.first.cells;
    expect(cells[0].widthFraction, closeTo(0.3, 0.001));
    expect(cells[1].widthFraction, closeTo(0.7, 0.001));
    expect(cells[0].verticalAlign, 'bottom');
  });

  test('cjk and kana list markers', () {
    final blocks = blocksOf(
      '<ol class="cjk"><li>甲</li><li>乙</li></ol>'
      '<ol class="kana"><li>丙</li></ol>',
      css:
          '.cjk { list-style-type: cjk-ideographic; }'
          '.kana { list-style-type: katakana; }',
    );
    final items = blocks.where((b) => b.isListItem).toList();
    expect(items[0].listMarker, '一、');
    expect(items[1].listMarker, '二、');
    expect(items[2].listMarker, 'ア、');
  });

  test('@font-face prefers ttf over woff2 in src list', () {
    final book = parseBody(
      '<p class="f">字体段落。</p>',
      css:
          '@font-face { font-family: "MyFont";'
          ' src: url(font.woff2) format("woff2"),'
          ' url(font.ttf) format("truetype"); }'
          '.f { font-family: serif, "MyFont"; }',
      extraFiles: {
        'font.woff2': Uint8List.fromList([1, 2, 3]),
        'font.ttf': Uint8List.fromList([4, 5, 6, 7]),
      },
    );
    expect(book.fonts, hasLength(1));
    expect(book.fonts.first.format, 'truetype');
    final para = blockWith(book.chapters.first.blocks, '字体');
    expect(para.fontFamily, 'MyFont');
  });

  test('fixed-layout single-image chapter becomes whole page', () {
    final blocks = blocksOf(
      '<img src="a.png" alt="页"/>',
      extraFiles: {'a.png': base64Decode(_png1x1)},
      opfExtra: '<meta property="rendition:layout">pre-paginated</meta>',
    );
    final image = blocks.firstWhere((b) => b.type == BlockType.image);
    expect(image.imageRole, 'background');
  });

  test('small-caps and opacity degrade gracefully', () {
    final blocks = blocksOf(
      '<p class="sc">hello</p><p class="op">淡</p>',
      css:
          '.sc { font-variant: small-caps; }'
          '.op { color: #000000; opacity: 0.5; }',
    );
    expect(blockWith(blocks, 'HELLO').text, contains('HELLO'));
    final faded = blockWith(blocks, '淡');
    expect((faded.colorArgb! >> 24) & 0xFF, inInclusiveRange(120, 135));
  });

  testWidgets('SnackBar 首帧即目标位置无闪位', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    late BuildContext ctx;
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: Builder(
          builder: (c) {
            ctx = c;
            return const Scaffold(body: SizedBox.expand());
          },
        ),
      ),
    );
    showMoliSnackBar(ctx, '已保存');
    await tester.pump();
    final first = tester.getRect(find.text('已保存'));
    // First frame already at the raised target (96dp inset), fully
    // opaque — no heightFactor slice flash above the final spot.
    expect(844 - first.bottom, greaterThanOrEqualTo(90));
    await tester.pump(const Duration(milliseconds: 16));
    final second = tester.getRect(find.text('已保存'));
    expect(second, first);
    await tester.pump(const Duration(milliseconds: 1400));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(SnackBar), findsNothing);
  });

  test('九宫格默认映射（1.0.20 删自定义设置，映射保留）', () {
    expect(defaultTapZones, [
      TapAction.prevPage,
      TapAction.prevPage,
      TapAction.nextPage,
      TapAction.prevPage,
      TapAction.menu,
      TapAction.nextPage,
      TapAction.prevPage,
      TapAction.nextPage,
      TapAction.nextPage,
    ]);
    // Legacy persisted tapZones are ignored, not crashing decode.
    final restored = ReaderSettings.decode(
      '{"_v":3,"tapZones":["none","none","none","none",'
      '"bookmark","none","none","none","none"]}',
    );
    expect(restored, const ReaderSettings());
  });

  testWidgets('连击翻页不丢页（九宫格右下连点）', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = LibraryRepository(db);
    await tester.runAsync(() async {
      await repo.setSetting('reader_settings', ReaderSettings().encode());
      await repo.insertParsedBook(
        ParsedBook(
          id: 'rapid',
          title: '连击书',
          author: '作者',
          format: 'txt',
          fileName: 'r.txt',
          chapters: [
            ParsedChapter(
              title: '第一章',
              blocks: [
                for (var i = 0; i < 120; i++)
                  ContentBlock.paragraph(
                    '段落$i。茉莉在窗边慢慢翻着旧书，纸页间有淡淡的香气，'
                    '窗外的雨声一阵一阵，像谁在远处轻轻敲着门。她把这一页读完，'
                    '又忍不住再读一遍，心里想着明天要去的地方和要见的人。',
                  ),
              ],
            ),
          ],
        ),
      );
    });
    final book = await repo.getBook('rapid');
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: ReaderScreen(book: book!, repository: repo),
      ),
    );
    // Chunked pagination + partial first screen settle.
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    final footerRe = RegExp(r'^(\d+)/(\d+)$');
    int currentPage() {
      for (final e in find.byType(Text).evaluate()) {
        final data = (e.widget as Text).data ?? '';
        final m = footerRe.firstMatch(data);
        if (m != null) return int.parse(m.group(1)!);
      }
      return -1;
    }

    final start = currentPage();
    expect(start, greaterThan(0));
    // Five rapid taps on the bottom-right zone.
    for (var i = 0; i < 5; i++) {
      await tester.tapAt(const Offset(340, 760));
      await tester.pump(const Duration(milliseconds: 60));
    }
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(
      currentPage(),
      greaterThanOrEqualTo(start + 4),
      reason: 'start=$start now=${currentPage()}',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('导入进度胶囊延迟300ms防闪', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = LibraryRepository(db);
    final controller = LibraryController(
      repository: repo,
      importService: ImportService(repo),
    );
    addTearDown(controller.dispose);
    controller.debugOnImportProgress(
      const ImportProgress(
        name: '小书.txt',
        index: 1,
        total: 1,
        phase: ImportProgressPhase.started,
      ),
    );
    // Fast import: capsule never appears.
    expect(controller.importProgress, isNull);
    await tester.pump(const Duration(milliseconds: 200));
    expect(controller.importProgress, isNull);
    controller.debugClearImportProgress();
    await tester.pump(const Duration(milliseconds: 200));
    expect(controller.importProgress, isNull);
    // Slow import: appears after ~300ms.
    controller.debugOnImportProgress(
      const ImportProgress(
        name: '大书.epub',
        index: 1,
        total: 2,
        phase: ImportProgressPhase.started,
      ),
    );
    await tester.pump(const Duration(milliseconds: 350));
    expect(controller.importProgress, isNotNull);
    controller.debugClearImportProgress();
    expect(controller.importProgress, isNull);
  });

  testWidgets('预返回框架门禁：入场未完不认领（用户拍板接受），日志保留', (tester) async {
    late MoliPageRoute<void> route;
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () {
              route = MoliPageRoute<void>(
                builder: (_) => const Scaffold(body: Text('第二页')),
              );
              Navigator.of(context).push(route);
            },
            child: const Text('进入'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('进入'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    // Entrance (250ms) still running: stock framework gate
    // refuses the gesture until the animation completes
    // (user decision 2026-12-23: accept framework behaviour).
    expect(route.animation!.isCompleted, isFalse);
    expect(route.popGestureEnabled, isFalse);
    // System progress drives the route controller in real time.
    route.handleStartBackGesture(progress: 1);
    route.handleUpdateBackGestureProgress(progress: 0.6);
    await tester.pump();
    expect(route.animation!.value, closeTo(0.6, 0.01));
    // Cancel restores the page to rest; gate opens afterwards.
    route.handleCancelBackGesture();
    await tester.pumpAndSettle();
    expect(route.animation!.value, 1);
    expect(route.popGestureEnabled, isTrue);
    expect(find.text('第二页'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('EPUB 背景渐变/repeat/position 与 ::marker 颜色', () {
    final book = parseBody(
      '<div class="g"><p>渐变盒</p></div>'
      '<ul class="m"><li>甲</li><li>乙</li></ul>',
      css:
          '.g { background: linear-gradient(90deg, #112233, #445566); '
          'background-repeat: repeat; background-position: left top; } '
          '.m li::marker { color: #ff0000; }',
    );
    final blocks = book.chapters.expand((c) => c.blocks).toList();
    final grad = blocks.firstWhere((b) => b.text.contains('渐变盒'));
    expect(grad.backgroundArgb, 0xFF112233);
    expect(grad.backgroundRepeat, isTrue);
    expect(grad.backgroundPosition, 'left top');
    final item = blocks.firstWhere((b) => b.isListItem);
    expect(item.markerColorArgb, 0xFFFF0000);
    // JSON round-trip keeps the new fields.
    final restored = ContentBlock.fromJson(grad.toJson());
    expect(restored.backgroundRepeat, isTrue);
    expect(restored.backgroundPosition, 'left top');
  });
}
