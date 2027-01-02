// batch286：编辑源码点按落点准确性。旧估算（容量取整+
// 每视觉行满容量推列+贪心折行模拟）在长行折行/CJK/滚动后
// 与手指位置差很多；改 RenderEditable 真实坐标映射 +
// TextPainter 精确块高后，点任意行列落点差一行一列内。
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/features/extensions/extension_terminal_page.dart';

String _script(String id) {
  final b = StringBuffer(
    'var config={id:"$id",name:"落点",type:"book",'
    'permissions:["network"]};\n',
  );
  // 第 2 行：长行词边界折行（每视觉行不满容量，旧推列漂移）。
  b.writeln(
    '// alpha bravo charlie delta echo foxtrot golf hotel india '
    'juliet kilo lima mike november oscar papa quebec romeo sierra',
  );
  // 第 3 行：CJK 混排长行。
  b.writeln('// 中文注释中文注释中文注释中文注释中文注释中文注释中文注释中文注释中文注释中文');
  for (var i = 4; i <= 400; i++) {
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
  String id, {
  double textScale = 1,
}) async {
  await tester.runAsync(() => store.importScript(script));
  await tester.pumpWidget(
    MaterialApp(
      theme: MoliTheme.light(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: ExtensionSourceEditPage(
        extension: InstalledExtension(
          config: ExtensionConfig.fromJson({
            'id': id,
            'name': '落点',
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

int _lineOf(String text, int offset) =>
    '\n'.allMatches(text.substring(0, offset.clamp(0, text.length))).length + 1;

int _columnOf(String text, int offset) {
  final start = text.lastIndexOf('\n', offset - 1);
  return offset - start - 1;
}

void main() {
  testWidgets('长行折行第二视觉行与 CJK 行点按落点准', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final store = ExtensionStore(LibraryRepository(db));
    final script = _script('com.test.b286a');
    await _pumpEditor(tester, store, script, 'com.test.b286a');

    final field = find.byKey(const ValueKey('extension-terminal-source'));
    final rect = tester.getRect(field);
    final controller = tester.widget<TextField>(field).controller!;
    const lineHeight = 12.5 * 1.45;
    // 按真实排版算第 2 逻辑行第二视觉行的行号（测试字体
    // 折行数与真机不同，不写死）。
    final lines = script.split('\n');
    int visualOf(String text) {
      final painter = TextPainter(
        text: TextSpan(
          text: text,
          style: const TextStyle(
            fontFamily: 'monospace',
            fontSize: 12.5,
            height: 1.45,
          ),
        ),
        textDirection: TextDirection.ltr,
        textScaler: TextScaler.noScaling,
      )..layout(maxWidth: 412 - 74);
      final n = painter.computeLineMetrics().length;
      painter.dispose();
      return n;
    }

    final row = visualOf(lines[0]) + 1; // 第 2 行的第二视觉行（0 基）
    controller.selection = const TextSelection.collapsed(offset: 0);
    await tester.tapAt(
      Offset(rect.left + 12 + 30, rect.top + 12 + row * lineHeight + 9),
    );
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump();
    expect(
      _lineOf(controller.text, controller.selection.baseOffset),
      2,
      reason: '落第 2 逻辑行',
    );
    // 第二视觉行起点之后：列应明显大于第一视觉行容量附近，
    // 且在行长内（旧估算按满容量推列会偏小/偏大数列）。
    final col = _columnOf(controller.text, controller.selection.baseOffset);
    expect(col, greaterThan(20), reason: '第二视觉行列位置，实际 $col');

    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile(
        '../../your_files/screenshots/batch286-editor-tap-accuracy.png',
      ),
    );
  });

  testWidgets('滚动跨块后点按落可见行', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final store = ExtensionStore(LibraryRepository(db));
    final script = _script('com.test.b286b');
    await _pumpEditor(tester, store, script, 'com.test.b286b');

    // 向上拖滚动多屏（整页 Listener 手动滚动）。
    for (var i = 0; i < 6; i++) {
      await tester.dragFrom(const Offset(200, 700), const Offset(0, -500));
      await tester.pump(const Duration(milliseconds: 300));
    }
    await tester.pump();
    // 点屏幕中部一行：光标所在逻辑行应与该处可见行一致——
    // 用第二块/第三块字段的控制器校验焦点块与行号范围。
    await tester.tapAt(const Offset(120, 450));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump();
    var focusedLine = -1;
    for (var i = 0; i < 4; i++) {
      final f = find.byKey(
        i == 0
            ? const ValueKey('extension-terminal-source')
            : ValueKey('extension-terminal-source-chunk-$i'),
      );
      if (f.evaluate().isEmpty) continue;
      final w = tester.widget<TextField>(f);
      if (w.focusNode!.hasFocus) {
        final before = script.indexOf(w.controller!.text.split('\n').first);
        focusedLine =
            _lineOf(script, before) +
            _lineOf(w.controller!.text, w.controller!.selection.baseOffset) -
            1;
      }
    }
    expect(focusedLine, greaterThan(150), reason: '已滚到深处，落点行 $focusedLine');
  });

  testWidgets('字体放大 1.3 倍点按仍落对行', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final store = ExtensionStore(LibraryRepository(db));
    final script = _script('com.test.b286c');
    await _pumpEditor(tester, store, script, 'com.test.b286c', textScale: 1.3);

    final field = find.byKey(const ValueKey('extension-terminal-source'));
    final rect = tester.getRect(field);
    final controller = tester.widget<TextField>(field).controller!;
    const lineHeight = 12.5 * 1.3 * 1.45;
    // 放大后首行折行更多；点第 8 视觉行（0 基 7）应落在
    // 前几逻辑行内且不是第 1 行（行高按缩放走）。
    await tester.tapAt(
      Offset(rect.left + 12 + 30, rect.top + 12 + 7 * lineHeight + 10),
    );
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump();
    final line = _lineOf(controller.text, controller.selection.baseOffset);
    expect(line, inInclusiveRange(2, 6), reason: '放大后落点行 $line');
  });
}
