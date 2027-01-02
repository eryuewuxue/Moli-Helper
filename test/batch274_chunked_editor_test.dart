// batch274：分块编辑器——只建可见块、滚轮按行精准定位、
// 跨块选区复制完整、块边界退格合并、连删帧耗时、保存不丢字。
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/features/extensions/extension_terminal_page.dart';

String _script(int fnCount, String id) {
  final b = StringBuffer(
    'var config={id:"$id",name:"分块",type:"book",'
    'permissions:["network"]};\n',
  );
  for (var i = 0; i < fnCount; i++) {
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

Future<void> _pumpEditor(
  WidgetTester tester,
  ExtensionStore store,
  String script,
  String id,
) async {
  await tester.runAsync(() => store.importScript(script));
  await tester.pumpWidget(
    MaterialApp(
      theme: MoliTheme.light(),
      home: ExtensionSourceEditPage(
        extension: InstalledExtension(
          config: ExtensionConfig.fromJson({
            'id': id,
            'name': '分块',
            'type': 'book',
          }),
          script: script,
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
  await tester.pump();
}

void main() {
  testWidgets('分块只建可见块+滚轮按行定位+连删耗时+截图', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final store = ExtensionStore(LibraryRepository(db));
    final script = _script(4000, 'com.test.b274');
    await _pumpEditor(tester, store, script, 'com.test.b274');

    // 只建可见块：4002 行 / 150 ≈ 27 块，屏上 TextField 远少于总块数。
    final fieldCount = find.byType(TextField).evaluate().length;
    expect(fieldCount, lessThanOrEqualTo(5), reason: '只建可见块');
    final first = tester.widget<TextField>(
      find.byKey(const ValueKey('extension-terminal-source')),
    );
    expect(first.controller!.text.split('\n').length, 150);

    // 滚轮拖到中段：气泡行号与落点可见行一致（误差一行内）。
    final thumb = find.byKey(const ValueKey('extension-source-fast-scroll'));
    final gesture = await tester.startGesture(tester.getCenter(thumb));
    await gesture.moveBy(const Offset(0, 320));
    await tester.pump(const Duration(milliseconds: 100));
    final bubble = tester.widget<Text>(
      find.descendant(
        of: find.byKey(const ValueKey('extension-source-scroll-bubble')),
        matching: find.byType(Text),
      ),
    );
    final match = RegExp(r'第 (\d+) / (\d+) 行').firstMatch(bubble.data!)!;
    final targetLine = int.parse(match.group(1)!);
    expect(int.parse(match.group(2)!), 4007);
    expect(targetLine, greaterThan(1000));
    // 落点行附近（±1 行）的函数标记应在某个可见块里。
    final visibleText = find
        .byType(TextField)
        .evaluate()
        .map((e) => (e.widget as TextField).controller!.text)
        .join('\n');
    final fnIndex = targetLine - 2; // 第1行 config，第2行 fn0
    final hit = [
      fnIndex - 1,
      fnIndex,
      fnIndex + 1,
    ].any((i) => visibleText.contains('function fn$i('));
    expect(hit, isTrue, reason: '气泡行 $targetLine 落点可见');
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile(
        '../../your_files/screenshots/batch274-chunked-editor.png',
      ),
    );
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 100));

    // 中段可见块连删 50 次帧耗时（基线整段约 390ms/帧）。
    final midField = tester.widget<TextField>(find.byType(TextField).first);
    final controller = midField.controller!;
    var cursor = controller.text.length ~/ 2;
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
      'batch274 delete50 total=${watch.elapsedMilliseconds}ms '
      'avg=${(watch.elapsedMilliseconds / 50).toStringAsFixed(1)}ms/frame',
    );
    expect(watch.elapsedMilliseconds / 50, lessThan(100));
  });

  testWidgets('跨块选区复制完整+块首退格合并+保存不丢字', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    String? clipboard;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          clipboard = (call.arguments as Map)['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final store = ExtensionStore(LibraryRepository(db));
    final script = _script(400, 'com.test.b274b');
    await _pumpEditor(tester, store, script, 'com.test.b274b');

    // 跳到第一块尾附近（第 148 行上下），长按拖选跨过块界（150/151）。
    final thumb = find.byKey(const ValueKey('extension-source-fast-scroll'));
    final thumbGesture = await tester.startGesture(tester.getCenter(thumb));
    // 总行 406，目标约 148 行：轨道比例约 0.36，中心起拖约 +? 直接点轨道上部。
    await thumbGesture.moveTo(const Offset(388, 386));
    await tester.pump(const Duration(milliseconds: 100));
    await thumbGesture.up();
    await tester.pump(const Duration(milliseconds: 100));

    final gesture = await tester.startGesture(const Offset(80, 210));
    await tester.pump(const Duration(milliseconds: 600));
    await gesture.moveTo(
      const Offset(80, 860),
      timeStamp: const Duration(milliseconds: 600),
    );
    await tester.pump(const Duration(milliseconds: 100));
    await gesture.up(timeStamp: const Duration(milliseconds: 700));
    await tester.pump(const Duration(milliseconds: 100));
    final copyButton = find.byKey(
      const ValueKey('extension-source-copy-selection'),
    );
    expect(copyButton, findsOneWidget, reason: '跨块选区出现复制按钮');
    await tester.tap(copyButton);
    await tester.pump(const Duration(milliseconds: 100));
    expect(clipboard, isNotNull);
    final indices = RegExp(r'function fn(\d+)\(')
        .allMatches(clipboard!)
        .map((m) => int.parse(m.group(1)!))
        .toList();
    expect(indices, isNotEmpty);
    expect(
      indices.first < 149 && indices.last >= 149,
      isTrue,
      reason: '选区跨过块界 fn149：$indices',
    );

    // 块首退格：聚焦第二块，光标置 0，退格删换行合并。
    final chunk2 = find.byKey(
      const ValueKey('extension-terminal-source-chunk-1'),
    );
    expect(chunk2, findsOneWidget);
    // 点块的可见区域聚焦（块中心在屏外）。
    await tester.tapAt(const Offset(80, 820));
    await tester.pump(const Duration(milliseconds: 100));
    final chunk2Controller = tester.widget<TextField>(chunk2).controller!;
    chunk2Controller.selection = const TextSelection.collapsed(offset: 0);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('未保存', skipOffstage: false), findsOneWidget);

    // 保存往返：总长少 1（删掉的换行），内容不丢。
    await tester.tap(find.byKey(const ValueKey('extension-terminal-save')));
    for (var i = 0; i < 80; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      if (find.text('未保存', skipOffstage: false).evaluate().isEmpty) break;
    }
    final saved = await tester.runAsync(() => store.list());
    final ext = saved!.firstWhere((e) => e.config.id == 'com.test.b274b');
    expect(ext.script.length, script.length - 1);
    expect(ext.script, contains('function fn148('));
    expect(ext.script, contains('function fn149('));
    expect(ext.script.split('\n').length, script.split('\n').length - 1);
  });
}
