// batch269 长用户名左右滑动不省略不换行；
// batch270 竖屏视频画质 1080p 完整显示不省略。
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
import 'package:moli_reader/features/reader/video_player_screen.dart';
import 'package:moli_reader/import/import_service.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';
const _longName = '这是一个非常非常长的登录用户名一直到尾巴XYZ';

const _script = '''
var config = {
  id: "com.test.b269", name: "长名登录源", version: "1.0.0", type: "book",
  categories: [{ id: "hot", title: "热门" }],
  login: { title: "账号登录", fields: [
    { id: "username", label: "用户名", type: "text" }
  ] }
};
moli.event.on("login.check", async function () {
  return { loggedIn: true, username: "$_longName" };
});
async function search(key, page) { return [{ id: "1", title: "书" }]; }
async function explore(c, f, page) { return search("", page); }
async function getDetail(item) { return item; }
async function getChapters(item) { return [{ id: "c1", title: "第一章" }]; }
async function getContent(chapter, item) { return "正文。"; }
''';

Future<void> _shot(WidgetTester tester, String key, String file) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(ValueKey(key)),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    await Directory(_outDir).create(recursive: true);
    await File('$_outDir/$file').writeAsBytes(data!.buffer.asUint8List());
  });
}

void main() {
  testWidgets('batch269 长用户名横滑看全，点按仍打开登录抽屉', (tester) async {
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
    late InstalledExtension ext;
    await tester.runAsync(() async {
      ext = await store.importScript(_script);
    });
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<LibraryController>.value(value: controller),
          Provider<ExtensionStore>.value(value: store),
        ],
        child: MaterialApp(
          theme: MoliTheme.light(),
          home: RepaintBoundary(
            key: const ValueKey('shot269'),
            child: ExtensionHomePage(extension: ext),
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
    final scrollFinder = find.byKey(
      const ValueKey('extension-home-login-username-scroll'),
    );
    expect(scrollFinder, findsOneWidget);
    final nameText = tester.widget<Text>(find.text(_longName));
    expect(nameText.maxLines, 1);
    expect(nameText.softWrap, isFalse);
    expect(nameText.overflow, isNull);
    // 按钮宽度不撑爆：仍在 120 约束内。
    expect(tester.getSize(scrollFinder).width, lessThanOrEqualTo(120));

    ScrollableState scrollState() => tester.state<ScrollableState>(
      find.descendant(of: scrollFinder, matching: find.byType(Scrollable)),
    );
    expect(scrollState().position.maxScrollExtent, greaterThan(0));
    await tester.drag(scrollFinder, const Offset(-160, 0));
    await tester.pumpAndSettle();
    expect(scrollState().position.pixels, greaterThan(0));
    await _shot(tester, 'shot269', 'batch269-long-username.png');

    // 点按仍打开登录抽屉，抽屉用户名同样横滑不换行。
    await tester.tap(find.byKey(const ValueKey('extension-home-login')));
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 60)),
      );
      await tester.pump(const Duration(milliseconds: 60));
    }
    final sheetScroll = find.byKey(
      const ValueKey('extension-login-username-scroll'),
    );
    expect(sheetScroll, findsOneWidget);
    final sheetText = tester.widget<Text>(find.text('已登录：$_longName'));
    expect(sheetText.maxLines, 1);
    expect(sheetText.softWrap, isFalse);
    expect(sheetText.overflow, isNull);
    final sheetState = tester.state<ScrollableState>(
      find.descendant(of: sheetScroll, matching: find.byType(Scrollable)),
    );
    await tester.drag(sheetScroll, const Offset(-200, 0));
    await tester.pumpAndSettle();
    expect(sheetState.position.pixels, greaterThan(0));
    expect(find.byKey(const ValueKey('extension-login-logout')), findsOneWidget);
  });

  testWidgets('batch270 竖屏画质 1080p 全文可见，横屏不截断', (tester) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async => null,
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = LibraryRepository(db);
    const book = Book(
      id: 'video270',
      title: '测试短剧',
      author: '',
      format: 'extension',
      fileName: 'video270',
      totalWords: 0,
      addedAt: 0,
      sourcePath: '',
      sourceBytes: 0,
    );

    Future<void> pumpAt(Size size) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      await tester.pumpWidget(
        RepaintBoundary(
          key: const ValueKey('shot270'),
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: MoliTheme.light(),
            home: VideoPlayerScreen(
              book: book,
              repository: repo,
              debugContent: parseVideoContent({
                'url': 'https://cdn.x.com/ep1-1080p.mp4',
                'width': 1920,
                'height': 1080,
                'duration': 372,
                'qualities': [
                  {'label': '画质', 'url': 'https://cdn.x.com/ep1-720p.mp4'},
                  {'label': '画质', 'url': 'https://cdn.x.com/ep1-1080p.mp4'},
                ],
              }),
              debugMetas: const [
                ChapterMeta(index: 0, title: '第1集', wordCount: 0, locator: 'ep1'),
                ChapterMeta(index: 1, title: '第2集', wordCount: 0, locator: 'ep2'),
              ],
            ),
          ),
        ),
      );
      for (var i = 0; i < 8; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 60)),
        );
        await tester.pump(const Duration(milliseconds: 60));
      }
    }

    addTearDown(tester.view.reset);
    // 竖屏（用户确认场景）。
    await pumpAt(const Size(412, 915));
    expect(find.byKey(const ValueKey('video-quality-button')), findsOneWidget);
    final label = find.text('1080p');
    expect(label, findsOneWidget);
    final text = tester.widget<Text>(label);
    expect(text.overflow, isNull);
    expect(text.softWrap, isFalse);
    // 文字完整落在按钮内不溢出。
    final buttonRect = tester.getRect(
      find.byKey(const ValueKey('video-quality-button')),
    );
    final labelRect = tester.getRect(label);
    expect(labelRect.left, greaterThanOrEqualTo(buttonRect.left));
    expect(labelRect.right, lessThanOrEqualTo(buttonRect.right));
    await _shot(tester, 'shot270', 'batch270-video-quality-portrait.png');

    // 横屏核对不截断。
    await pumpAt(const Size(915, 412));
    expect(find.text('1080p'), findsOneWidget);
    final labelRect2 = tester.getRect(find.text('1080p'));
    final buttonRect2 = tester.getRect(
      find.byKey(const ValueKey('video-quality-button')),
    );
    expect(labelRect2.right, lessThanOrEqualTo(buttonRect2.right));
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
