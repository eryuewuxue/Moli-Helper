import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:drift/native.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/browser/embedded_web_page.dart';
import 'package:moli_reader/features/extensions/extension_html_area.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/features/extensions/paragraph_comments.dart';

void main() {
  group('batch252 普通扩展 HTML 区域', () {
    test('htmlBlocks 解析：高度钳制、空块丢弃、单块形态', () {
      final blocks = ExtensionHtmlBlock.parseList([
        {'id': 'a', 'html': '<b>hi</b>', 'height': 9999},
        {'id': 'b', 'html': '  '},
        '<i>raw</i>',
      ]);
      expect(blocks.length, 2);
      expect(blocks.first.height, 1200);
      expect(ExtensionHtmlBlock.parseList({'html': '<p>x</p>'}).length, 1);
      expect(
        ExtensionHtmlBlock.ofMap({
          'htmlBlocks': [
            {'html': '<p>1</p>'},
          ],
          'htmlBlock': {'html': '<p>2</p>'},
        }).length,
        2,
      );
    });

    test('详情 Item htmlBlocks 往返落库', () {
      final item = ExtensionItem.tryFromJson({
        'id': '1',
        'title': '书',
        'htmlBlocks': [
          {'id': 'promo', 'html': '<div>书评区</div>', 'height': 300},
        ],
      })!;
      expect(item.htmlBlocks.single.id, 'promo');
      final back = ExtensionItem.decode(item.encode());
      expect(back.htmlBlocks.single.html, contains('书评区'));
      expect(back.htmlBlocks.single.height, 300);
    });

    test('正文插入：文前/段后/文后占位框不丢段', () {
      final blocks = [
        const ContentBlock.paragraph('第一段'),
        const ContentBlock.paragraph('第二段'),
      ];
      final out = insertHtmlBlocks(blocks, [
        const ExtensionHtmlBlock(
          id: 'head',
          html: '<p>h</p>',
          position: 'start',
        ),
        const ExtensionHtmlBlock(id: 'mid', html: '<p>m</p>', afterIndex: 0),
        const ExtensionHtmlBlock(id: 'tail', html: '<p>t</p>'),
      ]);
      expect(out.length, 5);
      expect(isHtmlBlockBlock(out[0]), isTrue);
      expect(out[1].text, '第一段');
      expect(isHtmlBlockBlock(out[2]), isTrue);
      expect(out[3].text, '第二段');
      expect(isHtmlBlockBlock(out[4]), isTrue);
      final href = out[2].spans.first.style.linkHref!;
      expect(htmlBlockFromHref(href)?.id, 'mid');
    });

    test('面板 html 字段无值不进 values', () {
      final f = ExtensionPanelField.tryFromJson({
        'id': 'banner',
        'type': 'html',
        'title': '横幅',
        'html': '<div>x</div>',
        'height': 160,
      })!;
      expect(f.isHtml, isTrue);
      expect(f.isValueless, isTrue);
    });

    test('桥接请求透传 buttonId/data，注入 MoliBridge 别名', () {
      final parsed = embeddedPlusBridgeRequest(
        '{"id":"m1","action":"button.tap","buttonId":"rate","data":{"v":5}}',
      );
      expect(parsed, isNotNull);
      expect(parsed!.request['buttonId'], 'rate');
      expect((parsed.request['data'] as Map)['v'], 5);
      final html = embeddedPlusBridgeHtml(
        '<html><head></head><body>x</body></html>',
      );
      expect(html, contains('window.MoliBridge=window.MoliPlusBridge'));
    });

    testWidgets('截图 batch252-html-area（MOLI_SCREENSHOT=1 时写文件）', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final store = ExtensionStore(LibraryRepository(db));
      const ext = InstalledExtension(
        config: ExtensionConfig(id: 'demo', name: '演示扩展', type: 'book'),
        script: '',
        enabled: true,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: RepaintBoundary(
              key: const ValueKey('shot'),
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  const Text(
                    '详情 HTML 自定义区域',
                    style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
                  ),
                  ExtensionHtmlAreas(
                    blocks: const [
                      ExtensionHtmlBlock(
                        id: 'reviews',
                        html: '<div>书评 · 6620</div>',
                        height: 260,
                      ),
                      ExtensionHtmlBlock(
                        id: 'rec',
                        html: '<div>推荐</div>',
                        height: 180,
                      ),
                    ],
                    store: store,
                    extension: ext,
                    place: 'detail',
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
      expect(
        find.byKey(const ValueKey('ext-html-detail-reviews')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('ext-html-detail-rec')), findsOneWidget);
      if (Platform.environment['MOLI_SCREENSHOT'] == '1') {
        final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(const ValueKey('shot')),
        );
        await tester.runAsync(() async {
          final image = await boundary.toImage(pixelRatio: 2);
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          const dir = '/home/hatch/workspace/your_files/screenshots';
          await Directory(dir).create(recursive: true);
          await File('$dir/batch252-html-area.png')
              .writeAsBytes(bytes!.buffer.asUint8List());
        });
      }
    });
  });
}
