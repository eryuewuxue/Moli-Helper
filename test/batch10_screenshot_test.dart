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
import 'package:moli_reader/features/extensions/extension_terminal_page.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/import/import_service.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';
const _script = '''
var config = { id: "com.demo.batch10", name: "演示书城", version: "1.0.0",
  type: "book", description: "演示", icon: "📚",
  categories: [{ id: "hot", title: "热门榜" }] };
async function search(key, page) { return explore("", {}, page); }
async function explore(c, f, page) {
  var out = [];
  for (var i = 1; i <= 10; i++) {
    out.push({ id: String(i), title: "演示书籍第" + i + "本",
      author: "作者甲", latest: "第" + (30 + i) + "章",
      intro: "旧书页里夹着一朵干茉莉，故事从这里开始。" });
  }
  return out;
}
async function getDetail(item) { return item; }
async function getChapters(item) { return [{ id: "c1", title: "第1章" }]; }
async function getContent(chapter, item) { return "正文"; }
''';

Future<void> _shoot(WidgetTester tester, String name) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(const ValueKey('shot')),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    await Directory(_outDir).create(recursive: true);
    await File('$_outDir/$name').writeAsBytes(bytes!.buffer.asUint8List());
  });
}

void main() {
  late AppDatabase db;
  late LibraryRepository repo;
  late ExtensionStore store;
  late LibraryController controller;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db);
    store = ExtensionStore(repo);
    controller = LibraryController(
      repository: repo,
      importService: ImportService(repo),
    );
  });
  tearDown(() async {
    controller.dispose();
    await db.close();
  });

  Widget wrap(Widget child) => MultiProvider(
    providers: [
      Provider<ExtensionStore>.value(value: store),
      ChangeNotifierProvider<LibraryController>.value(value: controller),
    ],
    child: MaterialApp(
      theme: MoliTheme.light(),
      builder: (context, navigator) =>
          RepaintBoundary(key: const ValueKey('shot'), child: navigator),
      home: child,
    ),
  );

  testWidgets('batch11 截图：扩展首页恢复 + 终端页三点初始化扩展（batch235）', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late InstalledExtension ext;
    await tester.runAsync(() async {
      ext = await store.importScript(_script);
      await repo.setSetting(
        'ext_storage:com.demo.batch10',
        '{"__cookies":{"demo.example.com":"sid=1"}}',
      );
    });
    // 扩展首页恢复之前：无三点钮，只有搜索钮。
    await tester.pumpWidget(wrap(ExtensionHomePage(extension: ext)));
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.byKey(const ValueKey('extension-home-more')), findsNothing);
    expect(find.byKey(const ValueKey('extension-home-search')), findsOneWidget);
    await _shoot(tester, 'batch11-extension-home-restored.png');

    // 终端页右上竖三点抽屉含初始化扩展（batch235 替代清除 Cookie）。
    await tester.pumpWidget(
      wrap(ExtensionTerminalPage(extension: ext, store: store)),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      find.byKey(const ValueKey('extension-terminal-more')),
      findsOneWidget,
    );
    expect(find.byIcon(Icons.more_vert_rounded), findsOneWidget);
    await _shoot(tester, 'batch11-terminal-more.png');

    await tester.tap(find.byKey(const ValueKey('extension-terminal-more')));
    await tester.pumpAndSettle(const Duration(milliseconds: 50));
    expect(find.text('初始化扩展'), findsOneWidget);
    expect(find.text('清除 Cookie'), findsNothing);
    await _shoot(tester, 'batch11-terminal-drawer.png');

    await tester.tap(find.text('初始化扩展'));
    await tester.pumpAndSettle(const Duration(milliseconds: 50));
    expect(find.textContaining('Cookie、本地存储'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '初始化'));
    await tester.pumpAndSettle(const Duration(milliseconds: 50));
    expect(find.textContaining('已初始化「演示书城」'), findsOneWidget);
    await _shoot(tester, 'batch11-clear-cookie-toast.png');
  });
}
