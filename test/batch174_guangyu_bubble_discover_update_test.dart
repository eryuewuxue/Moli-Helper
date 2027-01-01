// batch174：段评气泡样式选择、发现页搜索框跳搜索页、
// 扩展更新地址声明解析。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/extensions/extension_screens.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/features/extensions/paragraph_comments.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/import/import_service.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

Future<void> _shot(WidgetTester tester, String name) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(const ValueKey('shot')),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    final dir = Directory(_outDir);
    await dir.create(recursive: true);
    await File('${dir.path}/$name').writeAsBytes(bytes!.buffer.asUint8List());
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('bubble style parse, label, href roundtrip, strip', () {
    final refs = parseParagraphCommentRefs([
      {
        'index': 0,
        'count': 109141,
        'style': 'pill',
        'open': 'browser',
        'openUrl': 'https://example.com/p',
      },
      {'index': 1, 'count': 12, 'style': '纯文字'},
      {'index': 2, 'count': 3, 'style': 'icon'},
      {'index': 3, 'count': 5},
    ]);
    expect(refs.map(paragraphCommentBubbleLabel).toList(), [
      '〔10.9万条〕',
      '12条',
      '💬',
      '💬5',
    ]);
    final back = paragraphCommentRefFromHref(paragraphCommentHref(refs[0]))!;
    expect(back.style, ParagraphCommentStyle.pill);
    expect(back.openUrl, 'https://example.com/p');
    expect(stripParagraphCommentBubble('正文 〔10.9万条〕'), '正文');
    expect(stripParagraphCommentBubble('正文 💬'), '正文');
    final blocks = extensionBlocksWithParagraphComments('第一段\n第二段', refs);
    expect(blocks.first.text, contains('〔10.9万条〕'));
  });

  test('updateUrl from raw config', () {
    final config = ExtensionConfig.fromJson({
      'id': 'com.demo.x',
      'name': '演示',
      'version': '1',
      'type': 'book',
      'updateUrl': 'https://example.com/x.js',
    });
    expect(config.updateUrl, 'https://example.com/x.js');
  });

  testWidgets('discover search input jumps to search page with keyword', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);

    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = LibraryRepository(db);
    final store = ExtensionStore(repo);
    final controller = LibraryController(
      repository: repo,
      importService: ImportService(repo),
    );
    addTearDown(controller.dispose);

    late InstalledExtension ext;
    await tester.runAsync(() async {
      ext = await store.importScript('''
var config = { id: "com.demo.disc174", name: "演示聚合", version: "1", type: "aggregate",
  sources: [{id:"小说",name:"小说",type:"book"}],
  discoverSearch: true, search: { placeholder: "搜书名或作者" },
  categories: [{ id: "d|小说|都市|type=1", title: "都市", sourceId: "小说" }] };
async function search(k, p, ctx) { return [{ id: "1", title: "结果:" + k, author: "甲", type: "book" }]; }
async function explore(c, f, p, ctx) { return [{ id: "2", title: "发现书", author: "乙", type: "book" }]; }
async function getChapters(i) { return []; }
async function getContent(c, i) { return ""; }
''');
    });

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<ExtensionStore>.value(value: store),
          ChangeNotifierProvider<LibraryController>.value(value: controller),
        ],
        child: MaterialApp(
          theme: MoliTheme.light(),
          home: RepaintBoundary(
            key: const ValueKey('shot'),
            child: ExtensionHomePage(extension: ext),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 600));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 800)),
    );
    await tester.pump(const Duration(milliseconds: 300));

    final input = find.byKey(const ValueKey('extension-discover-search-input'));
    expect(input, findsOneWidget);
    await _shot(tester, 'batch174-discover-search-input.png');

    await tester.enterText(input, '十日终焉');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 400));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 400)),
      );
      await tester.pump();
      if (find.textContaining('结果:十日终焉').evaluate().isNotEmpty) break;
    }

    expect(find.byType(ExtensionSearchPage), findsOneWidget);
    expect(find.textContaining('结果:十日终焉'), findsWidgets);
  });
}
