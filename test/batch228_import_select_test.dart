// batch228：合集导入确认框可勾选（默认全选、取消不导入、
// 成功按所选 N），单个也加勾选，全选勾点击全不选再点击全选；
// 应用内粘贴与第三方打开一致。
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_export.dart';
import 'package:moli_reader/features/extensions/extension_screens.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:provider/provider.dart';

String _script(String name) =>
    '''
var config = { name: "$name", version: "1.0.0", type: "book" };
async function search(key, page) { return []; }
async function getChapters(item) { return []; }
async function getContent(chapter, item) { return ""; }
''';

String _bundle(List<String> names) {
  final encoded = [
    for (final name in names) base64Encode(utf8.encode(_script(name))),
  ];
  return '$extensionBundleMarker\n'
      '// 茉莉扩展合集（${names.length} 个），导入茉莉自动拆开安装。\n'
      'const __moliExtensionBundle = ${jsonEncode(encoded)};\n';
}

Future<void> _waitFor(WidgetTester tester, Finder finder) async {
  for (var i = 0; i < 40; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump(const Duration(milliseconds: 100));
    if (finder.evaluate().isNotEmpty) return;
  }
}

void main() {
  testWidgets('第三方合集勾选：全选切换、取消乙只导入甲丙成功 2/2（截图）', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final store = ExtensionStore(LibraryRepository(db));
    late BuildContext ctx;
    await tester.pumpWidget(
      Provider<ExtensionStore>.value(
        value: store,
        child: MaterialApp(
          theme: MoliTheme.light(),
          builder: (context, navigator) =>
              RepaintBoundary(key: const ValueKey('shot228'), child: navigator),
          home: Builder(
            builder: (context) {
              ctx = context;
              return const Scaffold(body: Center(child: Text('书架')));
            },
          ),
        ),
      ),
    );
    final result = showIncomingExtensionConfirm(
      ctx,
      fileName: '茉莉扩展合集-3个.js',
      script: _bundle(['合集甲', '合集乙', '合集丙']),
    );
    await _waitFor(tester, find.text('导入扩展合集？'));
    expect(find.text('导入扩展合集？'), findsOneWidget);
    bool? boxValue(String key) =>
        tester.widget<CheckboxListTile>(find.byKey(ValueKey(key))).value;
    // 默认全选。
    expect(boxValue('extension-import-select-all'), isTrue);
    for (var i = 0; i < 3; i++) {
      expect(boxValue('extension-import-select-$i'), isTrue);
    }
    // 点全选 -> 全不选，确认禁用。
    await tester.tap(find.byKey(const ValueKey('extension-import-select-all')));
    await tester.pump();
    expect(boxValue('extension-import-select-all'), isFalse);
    for (var i = 0; i < 3; i++) {
      expect(boxValue('extension-import-select-$i'), isFalse);
    }
    expect(
      tester
          .widget<FilledButton>(
            find.byKey(const ValueKey('extension-import-select-confirm')),
          )
          .onPressed,
      isNull,
    );
    // 再点全选 -> 全选回来。
    await tester.tap(find.byKey(const ValueKey('extension-import-select-all')));
    await tester.pump();
    expect(boxValue('extension-import-select-all'), isTrue);
    // 取消乙。
    await tester.tap(find.byKey(const ValueKey('extension-import-select-1')));
    await tester.pump();
    expect(boxValue('extension-import-select-1'), isFalse);
    expect(boxValue('extension-import-select-all'), isNull);
    await tester.pump(const Duration(milliseconds: 350));
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot228')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      const dir = '/home/hatch/workspace/your_files/screenshots';
      await Directory(dir).create(recursive: true);
      await File('$dir/batch228-bundle-select.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });
    await tester.tap(
      find.byKey(const ValueKey('extension-import-select-confirm')),
    );
    bool? done;
    result.then((v) => done = v);
    for (var i = 0; i < 40 && done == null; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(done, isTrue);
    expect([for (final e in await store.list()) e.config.name], ['合集甲', '合集丙']);
    expect(find.textContaining('成功 2/2'), findsOneWidget);
  });

  testWidgets('单个扩展也有勾选默认选中，取消后确认禁用', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final store = ExtensionStore(LibraryRepository(db));
    late BuildContext ctx;
    await tester.pumpWidget(
      Provider<ExtensionStore>.value(
        value: store,
        child: MaterialApp(
          theme: MoliTheme.light(),
          home: Builder(
            builder: (context) {
              ctx = context;
              return const Scaffold(body: Center(child: Text('书架')));
            },
          ),
        ),
      ),
    );
    final result = showIncomingExtensionConfirm(
      ctx,
      fileName: 'single.js',
      script: _script('单个扩展'),
    );
    await _waitFor(tester, find.text('导入扩展？'));
    expect(
      tester
          .widget<CheckboxListTile>(
            find.byKey(const ValueKey('extension-import-select-0')),
          )
          .value,
      isTrue,
    );
    await tester.tap(find.byKey(const ValueKey('extension-import-select-0')));
    await tester.pump();
    expect(
      tester
          .widget<FilledButton>(
            find.byKey(const ValueKey('extension-import-select-confirm')),
          )
          .onPressed,
      isNull,
    );
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(await tester.runAsync(() => result), isFalse);
    expect(await store.list(), isEmpty);
  });

  testWidgets('应用内粘贴合集同样勾选，取消一个成功 2/2', (tester) async {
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
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<ExtensionStore>.value(value: store),
          ChangeNotifierProvider<LibraryController>.value(value: controller),
        ],
        child: MaterialApp(
          theme: MoliTheme.light(),
          home: const ExtensionImportPage(),
        ),
      ),
    );
    await tester.pump();
    for (var i = 0; i < 6; i++) {
      await tester.dragFrom(const Offset(206, 760), const Offset(0, -500));
      await tester.pump(const Duration(milliseconds: 120));
    }
    await tester.enterText(
      find.byKey(const ValueKey('extension-import-paste')),
      _bundle(['粘贴甲', '粘贴乙', '粘贴丙']),
    );
    await tester.pump();
    for (var i = 0; i < 6; i++) {
      await tester.dragFrom(const Offset(206, 760), const Offset(0, -500));
      await tester.pump(const Duration(milliseconds: 120));
    }
    await tester.tap(
      find.byKey(const ValueKey('extension-import-confirm-paste')),
    );
    await _waitFor(tester, find.text('导入扩展合集？'));
    expect(find.text('导入扩展合集？'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('extension-import-select-1')));
    await tester.pump();
    await tester.tap(
      find.byKey(const ValueKey('extension-import-select-confirm')),
    );
    var done = false;
    for (var i = 0; i < 40 && !done; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump(const Duration(milliseconds: 80));
      done = find.textContaining('成功 2 / 2').evaluate().isNotEmpty;
    }
    expect(done, isTrue, reason: '应用内合集取消一个后按所选显示成功 2 / 2');
    expect([for (final e in await store.list()) e.config.name], ['粘贴甲', '粘贴丙']);
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
  });
}
