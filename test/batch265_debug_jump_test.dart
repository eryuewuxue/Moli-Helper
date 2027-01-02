// batch265：调试分类定位贴顶。点搜索/发现/详情/目录/正文，
// 对应区域标题行（▶ 搜索…/▶ 目录…/▶ 正文…）成为输出框内
// 第一行、贴面板顶部，不露出上一区域、不半行截断。构造长
// 链接换行 + 字体放大 1.4 倍（真机字体缩放是旧估算定位偏差
// 主因），详情/目录/正文两段定位第一段；发现跳过行同样贴顶。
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
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/features/extensions/extension_terminal_page.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

const _longScript = '''
var config = { id: "com.test.b265", name: "定位演示书城", version: "1.0.0",
  type: "book", categories: [{ id: "hot", title: "热门榜" }] };
async function search(key, page) {
  var out = [];
  for (var i = 1; i <= 25; i++) {
    out.push({ id: "s" + i,
      title: "一本名字很长很长的搜索书第" + i + "本续集外传合集",
      author: "作者" + i, category: "都市",
      extra: { url: "https://example.com/very/long/path/to/book/number/"
        + i + "?from=search&token=abcdefghijklmnopqrstuvwxyz0123456789" } });
  }
  return out;
}
async function explore(c, f, page) {
  return [
    { id: "e1", title: "发现书一名字也很长很长很长", author: "作者甲",
      kind: "玄幻" },
    { id: "e2", title: "发现书二", author: "作者乙" },
  ];
}
async function getDetail(item) { return { ...item, intro: "简介。" }; }
async function getChapters(item) {
  return [
    { id: "c1", title: "第一章一个很长很长的章节名字",
      extra: { url: "https://example.com/very/long/path/" + item.id
        + "/chapter/1?token=abcdefghijklmnopqrstuvwxyz0123456789" } },
    { id: "c2", title: "第二章" },
  ];
}
async function getContent(chapter, item) {
  return "《" + item.title + "》正文内容，足够长的一段正文预览文字。";
}
''';

const _skipScript = '''
var config = { id: "com.test.b265skip", name: "无发现扩展",
  version: "1.0.0", type: "book" };
async function search(key, page) {
  var out = [];
  for (var i = 1; i <= 25; i++) {
    out.push({ id: "s" + i, title: "搜索书" + i, author: "作者" + i,
      extra: { url: "https://example.com/very/long/path/to/book/"
        + i + "?token=abcdefghijklmnopqrstuvwxyz0123456789" } });
  }
  return out;
}
async function explore(c, f, page) { return []; }
async function getDetail(item) { return item; }
async function getChapters(item) {
  return [{ id: "c1", title: "第一章" }];
}
async function getContent(chapter, item) { return "正文。"; }
''';

void main() {
  late AppDatabase db;
  late ExtensionStore store;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    store = ExtensionStore(LibraryRepository(db));
  });
  tearDown(() async {
    await db.close();
  });

  Future<void> pumpDebugPage(WidgetTester tester, String script) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late InstalledExtension ext;
    await tester.runAsync(() async {
      ext = await store.importScript(script);
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        builder: (context, navigator) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(1.4)),
          child: RepaintBoundary(key: const ValueKey('shot'), child: navigator),
        ),
        home: ExtensionDebugPage(extension: ext, store: store),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.byKey(const ValueKey('extension-terminal-run')));
    for (var i = 0; i < 400; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 50));
      final runButton = tester.widget<FilledButton>(
        find.byKey(const ValueKey('extension-terminal-run')),
      );
      if (i > 4 && runButton.onPressed != null) break;
    }
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 300));
  }

  /// 点分类按钮后断言标题行贴面板顶部成为第一行。
  Future<void> expectJumpToTop(
    WidgetTester tester,
    String id,
    String headerText, {
    String? headerContains,
  }) async {
    // 字体放大后分类按钮横排可能超出屏幕，先滚进可见区再点。
    final button = find.byKey(ValueKey('extension-terminal-jump-$id'));
    await tester.ensureVisible(button);
    await tester.pumpAndSettle();
    await tester.tap(button);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 300));
    final panelRect = tester.getRect(
      find.byKey(const ValueKey('extension-terminal-panel')),
    );
    final header = find.textContaining(headerText).first;
    expect(header, findsOneWidget, reason: '$id 标题行已建');
    if (headerContains != null) {
      expect(
        tester.widget<Text>(header).data,
        contains(headerContains),
        reason: '$id 定位到第一段',
      );
    }
    final headerRect = tester.getRect(header);
    expect(
      (headerRect.top - panelRect.top).abs(),
      lessThanOrEqualTo(2),
      reason:
          '$id 标题行贴顶：headerTop=${headerRect.top} '
          'panelTop=${panelRect.top}',
    );
    expect(headerRect.bottom, greaterThan(panelRect.top + 4));
    expect(headerRect.bottom, lessThan(panelRect.bottom));
  }

  testWidgets('五分类定位标题行贴顶（长链接换行+字体放大）+ 截图', (tester) async {
    await pumpDebugPage(tester, _longScript);
    expect(find.textContaining('8/8 步通过'), findsOneWidget);

    // 从底部先跳正文（末尾区域，后面内容不够一屏也要贴顶），
    // 再逐个跳回各区域，最后目录截图。
    await expectJumpToTop(tester, 'content', '▶ 正文', headerContains: '第1本');
    await expectJumpToTop(tester, 'search', '▶ 搜索');
    await expectJumpToTop(tester, 'explore', '▶ 发现');
    await expectJumpToTop(tester, 'detail', '▶ 详情', headerContains: '第1本');
    await expectJumpToTop(tester, 'chapters', '▶ 目录', headerContains: '第1本');

    // 截图前把分类按钮行滚回起点，面板仍停在目录标题贴顶处。
    await tester.ensureVisible(
      find.byKey(const ValueKey('extension-terminal-jump-search')),
    );
    await tester.pumpAndSettle();
    tester.binding.focusManager.primaryFocus?.unfocus();
    await tester.pump(const Duration(milliseconds: 300));
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await Directory(_outDir).create(recursive: true);
      await File('$_outDir/batch265-debug-jump.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });

    // 再跳正文确认末尾区域二次定位仍贴顶，自动滚动保持关。
    await expectJumpToTop(tester, 'content', '▶ 正文', headerContains: '第1本');
    expect(
      tester
          .widget<Switch>(
            find.byKey(const ValueKey('extension-terminal-autoscroll')),
          )
          .value,
      isFalse,
    );
  });

  testWidgets('发现跳过行定位贴顶', (tester) async {
    await pumpDebugPage(tester, _skipScript);
    await expectJumpToTop(tester, 'explore', '－ 发现');
    await expectJumpToTop(tester, 'content', '▶ 正文', headerContains: '第1本');
  });
}
