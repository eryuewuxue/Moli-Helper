// batch105：自定义事件全链路（发现/搜索/详情/目录/正文/容器）
// + 自定义按钮各 place 渲染。事件在 store 层统一触发，
// 按钮 home/search/detail.more/chapters/reader/comic/player/
// item.longPress 全部接通。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/extensions/extension_screens.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:provider/provider.dart';

const _script = '''
var config = { id: "com.demo.events", name: "事件示例", version: "1", type: "book",
  categories: [{ id: "hot", title: "热门", weight: 0.25 }],
  buttons: [
    { id: "homeBtn", place: "home.toolbar", label: "发现按钮" },
    { id: "searchBtn", place: "search.toolbar", label: "搜索按钮" },
    { id: "moreBtn", place: "detail.more", label: "详情更多" },
    { id: "tocBtn", place: "chapters.toolbar", label: "目录按钮" },
    { id: "readerBtn", place: "reader.menu", label: "阅读按钮" },
    { id: "longBtn", place: "item.longPress", label: "长按按钮" }
  ] };
function log(name) {
  var arr = JSON.parse(localStorage.getItem("events") || "[]");
  arr.push(name);
  localStorage.setItem("events", JSON.stringify(arr));
}
["extension.open","discover.open","discover.before","discover.after",
 "search.before","search.after","detail.open","detail.loaded",
 "chapters.loaded","chapter.open","container.open","shelf.add","shelf.remove"]
 .forEach(function (n) { moli.event.on(n, function () { log(n); }); });
moli.event.on("button.tap", function (ctx) {
  log("button.tap:" + ctx.place + ":" + ctx.buttonId);
  return { toast: "已点击 " + ctx.buttonId };
});
async function search(k, p) { return [{ id: "1", title: "事件之书", author: "甲" }]; }
async function explore(c, f, p) { return [{ id: "1", title: "事件之书", author: "甲" }]; }
async function getDetail(i) { return { id: i.id, title: i.title, intro: "简介" }; }
async function getChapters(i) { return [{ id: "c1", title: "第1章" }]; }
async function getContent(c, i) { return "正文一段。"; }
''';

void main() {
  testWidgets('事件全链路触发 + 发现按钮渲染截图', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final store = ExtensionStore(LibraryRepository(db));
    late InstalledExtension ext;
    await tester.runAsync(() async {
      ext = await store.importScript(_script);
      // 搜索/发现/详情/目录事件（store 层）
      final found = await store.search(ext, '事件', 1);
      expect(found.single.title, '事件之书');
      await store.explore(ext, 'hot', const {}, 1);
      final detail = await store.getDetail(ext, found.single);
      final chapters = await store.getChapters(ext, detail);
      expect(chapters.single.title, '第1章');
      // 入架 + 正文/容器事件
      final bookId = await store.addToShelf(ext, detail, chapters);
      final blocks = await store.fetchChapterBlocks(bookId, 'c1');
      expect(blocks.single.text, '正文一段。');
      // 按钮各 place 可查
      for (final place in [
        'home.toolbar',
        'search.toolbar',
        'detail.more',
        'chapters.toolbar',
        'reader.menu',
        'item.longPress',
      ]) {
        expect(await store.buttonsFor(ext, place), hasLength(1), reason: place);
      }
      await Future<void>.delayed(const Duration(milliseconds: 300));
      final events =
          await store.runtimeFor(ext).call('__eventsProbe', []).catchError(
            (_) => null,
          );
      // 事件日志经 localStorage 读回：用 emit 探针按钮触发后查存储
      expect(events, isNull); // 无此函数，日志断言走下方 storage
      final raw = await LibraryRepository(db).getSetting(
        'ext_storage:com.demo.events',
      );
      expect(raw, isNotNull);
      for (final name in [
        'search.before',
        'search.after',
        'discover.before',
        'discover.after',
        'detail.loaded',
        'chapters.loaded',
        'shelf.add',
        'chapter.open',
        'container.open',
      ]) {
        expect(raw, contains(name), reason: name);
      }
    });

    await tester.pumpWidget(
      Provider<ExtensionStore>.value(
        value: store,
        child: RepaintBoundary(
          key: const ValueKey('shot105'),
          child: MaterialApp(
            theme: MoliTheme.light(),
            home: ExtensionHomePage(extension: ext),
          ),
        ),
      ),
    );
    for (var i = 0; i < 16; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 80)),
      );
      await tester.pump(const Duration(milliseconds: 80));
    }
    expect(find.text('发现按钮'), findsOneWidget);
    expect(find.text('事件之书'), findsWidgets);

    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot105')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      const outDir = '/home/hatch/workspace/your_files/screenshots';
      Directory(outDir).createSync(recursive: true);
      File(
        '$outDir/batch105-custom-events.png',
      ).writeAsBytesSync(bytes!.buffer.asUint8List());
    });
  });
}
