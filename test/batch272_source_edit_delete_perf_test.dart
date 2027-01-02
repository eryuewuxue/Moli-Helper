// batch272：编辑源码大脚本连续删除性能与不回归。
// 4000 行脚本，模拟长按删除连发 50 次（每次删一字+一帧），
// 量总耗时/单帧均值；并断言编辑、未保存标记、保存校验、
// 整页滚动与快速定位滚轮不回归。
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/features/extensions/extension_terminal_page.dart';

String _bigScript() {
  final b = StringBuffer(
    'var config={id:"com.test.b272",name:"大脚本",type:"book",'
    'permissions:["network"]};\n',
  );
  for (var i = 0; i < 4000; i++) {
    b.writeln(
      'async function fn$i(key, page) { return fetch("https://example.com/'
      'api/$i?q=" + encodeURIComponent(key) + "&page=" + page); }',
    );
  }
  b.writeln('async function search(){return [];}');
  b.writeln('async function explore(){return [];}');
  b.writeln('async function getDetail(i){return i;}');
  b.writeln('async function getChapters(){return [];}');
  b.writeln('async function getContent(){return "";}');
  return b.toString();
}

void main() {
  testWidgets('大脚本连续删除 50 次耗时 + 编辑保存滚动不回归', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final store = ExtensionStore(LibraryRepository(db));
    final script = _bigScript();
    final ext = InstalledExtension(
      config: ExtensionConfig.fromJson({
        'id': 'com.test.b272',
        'name': '大脚本',
        'type': 'book',
      }),
      script: script,
    );
    await tester.runAsync(() => store.importScript(script));
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: ExtensionSourceEditPage(extension: ext, store: store),
      ),
    );
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      if (find
          .byKey(const ValueKey('extension-terminal-source'))
          .evaluate()
          .isNotEmpty) {
        break;
      }
    }
    final field = tester.widget<TextField>(
      find.byKey(const ValueKey('extension-terminal-source')),
    );
    final controller = field.controller!;
    // batch274 分块后首框只含第一块（约 150 行）。
    expect(controller.text.split('\n').length, 150);
    final chunkLength = controller.text.length;
    // 光标放块中段，模拟长按删除。
    var cursor = chunkLength ~/ 2;
    controller.selection = TextSelection.collapsed(offset: cursor);
    await tester.pump();

    final watch = Stopwatch()..start();
    for (var i = 0; i < 50; i++) {
      final text = controller.text;
      controller.value = TextEditingValue(
        text: text.replaceRange(cursor - 1, cursor, ''),
        selection: TextSelection.collapsed(offset: cursor - 1),
      );
      cursor--;
      await tester.pump();
    }
    watch.stop();
    // ignore: avoid_print
    print(
      'batch272/274 delete50 total=${watch.elapsedMilliseconds}ms '
      'avg=${(watch.elapsedMilliseconds / 50).toStringAsFixed(1)}ms/frame '
      'chars=${script.length} lines=4002',
    );
    expect(controller.text.length, chunkLength - 50);
    expect(find.text('未保存', skipOffstage: false), findsOneWidget);

    // 快速定位滚轮存在（内容超一屏）。
    expect(
      find.byKey(const ValueKey('extension-source-fast-scroll')),
      findsOneWidget,
    );
    // 整页滚动：拖滚轮后滚动位置变化。
    final listFinder = find.byType(SingleChildScrollView);
    final before = tester
        .state<ScrollableState>(find.byType(Scrollable).first)
        .position
        .pixels;
    await tester.drag(
      find.byKey(const ValueKey('extension-source-fast-scroll')),
      const Offset(0, 300),
    );
    await tester.pump(const Duration(milliseconds: 300));
    final after = tester
        .state<ScrollableState>(find.byType(Scrollable).first)
        .position
        .pixels;
    expect(after, greaterThan(before), reason: '滚轮拖动整页滚动');
    expect(listFinder, findsWidgets);

    // 保存校验（小脚本单独验，大脚本 QuickJS 校验耗时与删除无关）。
    const small =
        'var config={id:"com.test.b272s",name:"小脚本",type:"book",'
        'permissions:["network"]};'
        'async function search(){return [];}'
        'async function explore(){return [];}'
        'async function getDetail(i){return i;}'
        'async function getChapters(){return [];}'
        'async function getContent(){return "";}';
    await tester.runAsync(() => store.importScript(small));
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: ExtensionSourceEditPage(
          key: const ValueKey('small-edit-page'),
          extension: InstalledExtension(
            config: ExtensionConfig.fromJson({
              'id': 'com.test.b272s',
              'name': '小脚本',
              'type': 'book',
            }),
            script: small,
          ),
          store: store,
        ),
      ),
    );
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      if (find
          .byKey(const ValueKey('extension-terminal-source'))
          .evaluate()
          .isNotEmpty) {
        break;
      }
    }
    final smallController = tester
        .widget<TextField>(
          find.byKey(const ValueKey('extension-terminal-source')),
        )
        .controller!;
    smallController.text = small.replaceFirst('小脚本', '小脚本改');
    await tester.pump();
    expect(find.text('未保存', skipOffstage: false), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('extension-terminal-save')));
    for (var i = 0; i < 80; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      if (find.text('未保存', skipOffstage: false).evaluate().isEmpty) {
        break;
      }
    }
    final saveError = find.byKey(
      const ValueKey('extension-terminal-save-error'),
    );
    expect(
      saveError.evaluate().isEmpty ? null : tester.widget<Text>(saveError).data,
      isNull,
      reason: '保存无校验错误',
    );
    expect(
      find.text('未保存', skipOffstage: false),
      findsNothing,
      reason: '保存成功清未保存标记',
    );
  });
}
