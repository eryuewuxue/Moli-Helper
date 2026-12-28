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
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/features/library/settings_screen.dart';
import 'package:moli_reader/import/import_service.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';
const _script = '''
var config = { id: "com.demo.batch9", name: "演示书城", version: "1.0.0",
  type: "book", description: "演示", icon: "📚",
  categories: [{ id: "hot", title: "热门榜" }, { id: "new", title: "新书榜" }],
  login: { title: "演示书城", fields: [
    { id: "account", type: "text", label: "账号" },
    { id: "password", type: "password", label: "密码" } ] } };
async function search(key, page) { return explore("", {}, page); }
async function explore(c, f, page) {
  var out = [];
  for (var i = 1; i <= 30; i++) {
    out.push({ id: String(i), title: "演示书籍第" + i + "本",
      author: "作者甲", latest: "第" + (30 + i) + "章",
      intro: "旧书页里夹着一朵干茉莉，故事从这里开始。" });
  }
  return out;
}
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

  testWidgets('batch9 截图：分类行随滚+回顶钮/设置无诊断', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late InstalledExtension ext;
    await tester.runAsync(() async {
      ext = await store.importScript(_script);
    });
    await tester.pumpWidget(wrap(ExtensionHomePage(extension: ext)));
    await tester.pump(const Duration(milliseconds: 600));
    // 顶部：分类行在列表首项可见，回顶钮隐藏（透明+不响应）。
    expect(
      find.byKey(const ValueKey('extension-home-category')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('extension-home-login')), findsOneWidget);
    final topOpacity = tester.widget<AnimatedOpacity>(
      find.ancestor(
        of: find.byKey(const ValueKey('extension-home-back-to-top')),
        matching: find.byType(AnimatedOpacity),
      ),
    );
    expect(topOpacity.opacity, 0);
    await _shoot(tester, 'batch9-extension-home-top.png');

    // 下滚：分类行随页面移走，回顶钮出现。
    await tester.drag(find.byType(ListView), const Offset(0, -900));
    await tester.pumpAndSettle(const Duration(milliseconds: 50));
    expect(find.byKey(const ValueKey('extension-home-category')), findsNothing);
    final scrolledOpacity = tester.widget<AnimatedOpacity>(
      find.ancestor(
        of: find.byKey(const ValueKey('extension-home-back-to-top')),
        matching: find.byType(AnimatedOpacity),
      ),
    );
    expect(scrolledOpacity.opacity, 1);
    await _shoot(tester, 'batch9-extension-home-scrolled.png');

    // 点回顶：分类行回来，回顶钮隐藏。
    await tester.tap(find.byKey(const ValueKey('extension-home-back-to-top')));
    await tester.pumpAndSettle(const Duration(milliseconds: 50));
    expect(
      find.byKey(const ValueKey('extension-home-category')),
      findsOneWidget,
    );

    await tester.pumpWidget(wrap(SettingsScreen(repository: repo)));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('诊断'), findsNothing);
    expect(find.text('复制诊断日志'), findsNothing);
    await _shoot(tester, 'batch9-settings.png');
  });
}
