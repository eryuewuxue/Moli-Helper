// batch288：扩展首页登录色块固定宽度（与未登录「登录」
// 同宽 66），长用户名只在块内单行左右滑动，不撑宽不
// 省略，点按仍开登录抽屉；分类胶囊不被挤压。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/extensions/extension_screens.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/import/import_service.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';
const _longName = '这是一个非常非常长的登录用户名一直到尾巴XYZ';
const _shortName = '小明';

String _script(String id, String checkReturn) =>
    '''
var config = {
  id: "$id", name: "固定宽登录源", version: "1.0.0", type: "book",
  categories: [{ id: "hot", title: "热门" }],
  login: { title: "账号登录", fields: [
    { id: "username", label: "用户名", type: "text" }
  ] }
};
moli.event.on("login.check", async function () {
  return $checkReturn;
});
async function search(key, page) { return [{ id: "1", title: "书" }]; }
async function explore(c, f, page) { return search("", page); }
async function getDetail(item) { return item; }
async function getChapters(item) { return [{ id: "c1", title: "第一章" }]; }
async function getContent(chapter, item) { return "正文。"; }
''';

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
  // 主题无衬线回退首选名，借衬线字体文件让截图中文成形。
  await load('Noto Sans CJK SC', 'assets/fonts/NotoSerifSC-VF.ttf');
  await load('Noto Serif SC', 'assets/fonts/NotoSerifSC-VF.ttf');
}

Future<void> _shot(WidgetTester tester, String file) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(const ValueKey('shot288')),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    await Directory(_outDir).create(recursive: true);
    await File('$_outDir/$file').writeAsBytes(data!.buffer.asUint8List());
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(_loadFonts);

  testWidgets('batch288 登录色块三态固定宽 66，长名块内横滑，点按开抽屉', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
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

    late InstalledExtension loggedOut;
    late InstalledExtension shortName;
    late InstalledExtension longName;
    await tester.runAsync(() async {
      loggedOut = await store.importScript(
        _script('com.test.b288.out', '{ loggedIn: false }'),
      );
      shortName = await store.importScript(
        _script(
          'com.test.b288.short',
          '{ loggedIn: true, username: "$_shortName" }',
        ),
      );
      longName = await store.importScript(
        _script(
          'com.test.b288.long',
          '{ loggedIn: true, username: "$_longName" }',
        ),
      );
    });

    Future<void> pumpHome(InstalledExtension ext) async {
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<LibraryController>.value(value: controller),
            Provider<ExtensionStore>.value(value: store),
          ],
          child: MaterialApp(
            theme: MoliTheme.light(),
            home: RepaintBoundary(
              key: const ValueKey('shot288'),
              child: ExtensionHomePage(
                key: ValueKey(ext.config.id),
                extension: ext,
              ),
            ),
          ),
        ),
      );
      for (var i = 0; i < 10; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 60)),
        );
        await tester.pump(const Duration(milliseconds: 60));
      }
    }

    const loginKey = ValueKey('extension-home-login');
    const categoryKey = ValueKey('extension-home-category');
    final categoryWidths = <double>[];

    // 未登录态：文案「登录」，色块 66×40，文字居中。
    await pumpHome(loggedOut);
    expect(find.text('登录'), findsOneWidget);
    expect(tester.getSize(find.byKey(loginKey)), const Size(66, 40));
    categoryWidths.add(tester.getSize(find.byKey(categoryKey)).width);
    var blockCenter = tester.getCenter(find.byKey(loginKey));
    var textCenter = tester.getCenter(find.text('登录'));
    expect((textCenter.dx - blockCenter.dx).abs(), lessThan(1.5));
    expect((textCenter.dy - blockCenter.dy).abs(), lessThan(1.5));
    await _shot(tester, 'batch288-login-logged-out.png');

    // 短名已登录：同宽 66，名字居中，分类胶囊宽不变。
    await pumpHome(shortName);
    expect(find.text(_shortName), findsOneWidget);
    expect(tester.getSize(find.byKey(loginKey)), const Size(66, 40));
    categoryWidths.add(tester.getSize(find.byKey(categoryKey)).width);
    blockCenter = tester.getCenter(find.byKey(loginKey));
    textCenter = tester.getCenter(find.text(_shortName));
    expect((textCenter.dx - blockCenter.dx).abs(), lessThan(1.5));
    expect((textCenter.dy - blockCenter.dy).abs(), lessThan(1.5));
    await _shot(tester, 'batch288-login-short-name.png');

    // 长名已登录：仍 66 不撑宽，分类胶囊宽不变；名字
    // 单行不省略，块内可横滑看全。
    await pumpHome(longName);
    expect(find.text(_longName), findsOneWidget);
    expect(tester.getSize(find.byKey(loginKey)), const Size(66, 40));
    categoryWidths.add(tester.getSize(find.byKey(categoryKey)).width);
    expect(categoryWidths[1], categoryWidths[0]);
    expect(categoryWidths[2], categoryWidths[0]);
    final nameText = tester.widget<Text>(find.text(_longName));
    expect(nameText.maxLines, 1);
    expect(nameText.softWrap, isFalse);
    expect(nameText.overflow, isNull);
    await _shot(tester, 'batch288-login-long-name.png');

    const scrollKey = ValueKey('extension-home-login-username-scroll');
    // 内窗固定 30（66 - 左右留白 18×2）。
    expect(tester.getSize(find.byKey(scrollKey)).width, 30);
    ScrollableState scrollState() => tester.state<ScrollableState>(
      find.descendant(
        of: find.byKey(scrollKey),
        matching: find.byType(Scrollable),
      ),
    );
    expect(scrollState().position.maxScrollExtent, greaterThan(0));
    await tester.drag(find.byKey(scrollKey), const Offset(-400, 0));
    await tester.pumpAndSettle();
    expect(
      scrollState().position.pixels,
      closeTo(scrollState().position.maxScrollExtent, 1),
    );
    // 横拖只滑名字，不误触打开抽屉。
    expect(
      find.byKey(const ValueKey('extension-login-username-scroll')),
      findsNothing,
    );
    await _shot(tester, 'batch288-login-long-name-scrolled.png');

    // 点按仍打开登录抽屉；抽屉已登录行整行宽固定，
    // 名字横滑、登出按钮位置不变（核对 batch269 行）。
    await tester.tap(find.byKey(loginKey));
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 60)),
      );
      await tester.pump(const Duration(milliseconds: 60));
    }
    const sheetScrollKey = ValueKey('extension-login-username-scroll');
    expect(find.byKey(sheetScrollKey), findsOneWidget);
    expect(
      find.byKey(const ValueKey('extension-login-logout')),
      findsOneWidget,
    );
    final sheetText = tester.widget<Text>(find.text('已登录：$_longName'));
    expect(sheetText.maxLines, 1);
    expect(sheetText.softWrap, isFalse);
    expect(sheetText.overflow, isNull);
    final logoutRightBefore = tester
        .getRect(find.byKey(const ValueKey('extension-login-logout')))
        .right;
    final sheetState = tester.state<ScrollableState>(
      find.descendant(
        of: find.byKey(sheetScrollKey),
        matching: find.byType(Scrollable),
      ),
    );
    await tester.drag(find.byKey(sheetScrollKey), const Offset(-200, 0));
    await tester.pumpAndSettle();
    expect(sheetState.position.pixels, greaterThan(0));
    expect(
      tester
          .getRect(find.byKey(const ValueKey('extension-login-logout')))
          .right,
      logoutRightBefore,
    );
  });
}
