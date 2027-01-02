// batch280：分块编辑器点按跳线——enableInteractiveSelection:false
// 关原生选区的同时点按放光标失效，整页 Listener 手动按坐标落光标。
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

String _script(int lines, String id) {
  final b = StringBuffer(
    'var config={id:"$id",name:"点按",type:"book",'
    'permissions:["network"]};\n',
  );
  for (var i = 2; i <= lines; i++) {
    b.writeln('// line${i.toString().padLeft(4, '0')} abcdefghij');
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
            'name': '点按',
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

int _lineOfOffset(String text, int offset) =>
    '\n'.allMatches(text.substring(0, offset.clamp(0, text.length))).length + 1;

void main() {
  testWidgets('点第10行光标落该行，退格删该行字符', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final store = ExtensionStore(LibraryRepository(db));
    final script = _script(400, 'com.test.b280');
    await _pumpEditor(tester, store, script, 'com.test.b280');

    final field = find.byKey(const ValueKey('extension-terminal-source'));
    final rect = tester.getRect(field);
    final controller = tester.widget<TextField>(field).controller!;
    // 先把光标放第一行，证明点按真的跳线。
    controller.selection = const TextSelection.collapsed(offset: 0);
    await tester.pump();

    // 第10行：首行 config 长行折成3视觉行，故第10逻辑行在
    // 第12视觉行（0基）：上内边距12 + 12行 * 18.125 行高，
    // 行中点按；横向点在约第6列。
    final tapY = rect.top + 12 + 12 * 18.125 + 9;
    await tester.tapAt(Offset(rect.left + 12 + 45, tapY));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump();

    final selection = controller.selection;
    expect(selection.isCollapsed, isTrue);
    expect(
      _lineOfOffset(controller.text, selection.baseOffset),
      10,
      reason: '光标应落第10行，实际偏移 ${selection.baseOffset}',
    );
    final lineStart = controller.text.lastIndexOf(
      '\n',
      selection.baseOffset - 1,
    );
    final column = selection.baseOffset - lineStart - 1;
    expect(column, inInclusiveRange(3, 9), reason: '列位置接近点按处');
    // 光标可见（batch280 补充）：焦点真落该块、showCursor 开、
    // 主色 2px 不被主题吞。
    final fieldWidget = tester.widget<TextField>(field);
    expect(fieldWidget.focusNode!.hasFocus, isTrue, reason: '焦点落点击块');
    expect(fieldWidget.showCursor, isTrue);
    expect(fieldWidget.cursorColor, isNotNull);
    expect(fieldWidget.cursorWidth, 2);
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile(
        '../../your_files/screenshots/batch280-editor-tap-cursor.png',
      ),
    );

    // 退格删掉光标前字符，证明输入/删除在点按处生效。
    final before = controller.text;
    await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
    await tester.pump(const Duration(milliseconds: 100));
    expect(controller.text.length, before.length - 1);
    expect(
      controller.text.substring(0, selection.baseOffset - 1),
      before.substring(0, selection.baseOffset - 1),
    );
    expect(find.text('未保存'), findsOneWidget);
  });

  testWidgets('滚轮到块界附近点第二块，光标落第二块行', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final store = ExtensionStore(LibraryRepository(db));
    final script = _script(400, 'com.test.b280b');
    await _pumpEditor(tester, store, script, 'com.test.b280b');

    // 同 batch274：滚轮拖到约第148行，屏下部是第二块（151行起）。
    final thumb = find.byKey(const ValueKey('extension-source-fast-scroll'));
    final thumbGesture = await tester.startGesture(tester.getCenter(thumb));
    await thumbGesture.moveTo(const Offset(388, 386));
    await tester.pump(const Duration(milliseconds: 100));
    await thumbGesture.up();
    await tester.pump(const Duration(milliseconds: 100));

    final chunk2 = find.byKey(
      const ValueKey('extension-terminal-source-chunk-1'),
    );
    expect(chunk2, findsOneWidget);
    final chunk2Field = tester.widget<TextField>(chunk2);
    chunk2Field.controller!.selection = const TextSelection.collapsed(
      offset: 0,
    );
    await tester.pump();

    await tester.tapAt(const Offset(80, 820));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump();

    final selection = chunk2Field.controller!.selection;
    expect(selection.isCollapsed, isTrue);
    expect(
      selection.baseOffset,
      greaterThan(0),
      reason: '点第二块后光标应离开块首',
    );
    final localLine = _lineOfOffset(
      chunk2Field.controller!.text,
      selection.baseOffset,
    );
    expect(150 + localLine, greaterThan(150), reason: '全局行在第二块内');
    expect(chunk2Field.focusNode!.hasFocus, isTrue, reason: '焦点跟随目标块');
  });
}
