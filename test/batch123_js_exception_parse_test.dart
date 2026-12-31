// batch123：米读 explore 间歇报
// 「JS 异常（解析失败：Exception: JSValue cannot convert to
// string）」+ 整段 Dart 栈，一会又正常。
// 根因（探针实测复现）：异常值是 Error 且 message 读取抛错
// （毒 getter / 栈溢出 / OOM 同理）时，_parseJSException 与
// _jsToDart 的 Error 分支走 JS_ToCString，它调用
// Error.prototype.toString 读 message 再抛错返回 NULL，旧实现
// 把解析失败冒充扩展错误，且新设的待处理异常不清、毒化 ctx；
// prelude catch 里 String(e.message) 同样二次抛错。
// 修复：异常解析只安全读 name/message/stack 字段、转换失败清
// 待处理异常、prelude 安全格式化、JSError 不再默认填 Dart 栈。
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
import 'package:moli_reader/features/extensions/extension_runtime.dart';
import 'package:moli_reader/features/extensions/extension_screens.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/third_party/quickjs/quickjs_runtime2.dart';
import 'package:provider/provider.dart';

const _poisonError = '''
var e = new Error('real');
Object.defineProperty(e, 'name', { value: '米读接口异常' });
Object.defineProperty(e, 'message', {
  get: function () { throw new Error('getter-boom'); }
});
throw e;
''';

void main() {
  test('毒 message 的 Error 不再报 cannot convert，后续调用不被毒化', () {
    final rt = QuickJsRuntime2(timeout: 5000);
    addTearDown(rt.dispose);

    final r = rt.evaluate(_poisonError);
    expect(r.isError, isTrue);
    expect(r.stringResult, contains('米读接口异常'));
    expect(r.stringResult, isNot(contains('cannot convert')));
    expect(r.stringResult, isNot(contains('解析失败')));
    expect(r.stringResult, isNot(contains('package:moli_reader')));

    // 间歇性关键：失败后下一次正常调用必须照常工作。
    final ok = rt.evaluate('1+1');
    expect(ok.isError, isFalse);
    expect(ok.stringResult, '2');

    // 普通 Error 原文保留。
    final plain = rt.evaluate("throw new TypeError('类型不对')");
    expect(plain.stringResult, contains('TypeError: 类型不对'));

    // Symbol / 非 Error 对象不冒充解析失败。
    final symbol = rt.evaluate("throw Symbol('x')");
    expect(symbol.stringResult, contains('Symbol'));
    expect(symbol.stringResult, isNot(contains('cannot convert')));
    final obj = rt.evaluate(
      "throw { message: '接口返回异常', toString: function () { throw new Error('boom'); } }",
    );
    expect(obj.stringResult, contains('接口返回异常'));
    expect(rt.evaluate('2+2').stringResult, '4');
  });

  test('explore 抛毒异常后重试恢复正常（间歇场景）', () async {
    final runtime = ExtensionRuntime(
      const InstalledExtension(
        config: ExtensionConfig(
          id: 'com.test.poison',
          name: '毒异常示例',
          version: '1',
          type: 'book',
        ),
        script:
            '''
var config = { id: "com.test.poison", name: "毒异常示例",
  version: "1", type: "book" };
var __calls = 0;
async function explore(c, f, p) {
  __calls++;
  if (__calls === 1) { $_poisonError }
  return [{ id: "1", title: "恢复之书", author: "甲" }];
}
async function search(k, p) { return explore("", null, p); }
async function getChapters(i) { return [{ id: "c1", title: "第1章" }]; }
async function getContent(c, i) { return "正文。"; }
''',
      ),
      loadStorage: () async => {},
      saveStorage: (_) async {},
    );
    addTearDown(runtime.dispose);

    await expectLater(
      runtime.call('explore', ['hot', null, 1]),
      throwsA(
        isA<ExtensionException>()
            .having((e) => e.message, 'message', contains('米读接口异常'))
            .having(
              (e) => e.message,
              'message',
              isNot(contains('cannot convert')),
            ),
      ),
    );
    final found = await runtime.call('explore', ['hot', null, 1]) as List;
    expect(found.length, 1);
    expect((found.first as Map)['title'], '恢复之书');
  });

  testWidgets('explore 毒异常错误页截图（可读错误、无 Dart 栈）', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final store = ExtensionStore(LibraryRepository(db));
    late InstalledExtension ext;
    await tester.runAsync(() async {
      ext = await store.importScript('''
var config = { id: "com.demo.poison", name: "米读小说", version: "1",
  type: "book", categories: [{ id: "hot", title: "男频 · 玄幻" }] };
async function explore(c, f, p) { $_poisonError }
async function search(k, p) { return explore("", null, p); }
async function getDetail(i) { return { id: i.id, title: i.title }; }
async function getChapters(i) { return [{ id: "c1", title: "第1章" }]; }
async function getContent(c, i) { return "正文。"; }
''');
    });
    await tester.pumpWidget(
      Provider<ExtensionStore>.value(
        value: store,
        child: RepaintBoundary(
          key: const ValueKey('shot123'),
          child: MaterialApp(
            theme: MoliTheme.light(),
            home: ExtensionHomePage(extension: ext),
          ),
        ),
      ),
    );
    for (var i = 0; i < 24; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 80)),
      );
      await tester.pump(const Duration(milliseconds: 80));
      if (find.textContaining('米读接口异常').evaluate().isNotEmpty) break;
    }
    expect(find.textContaining('米读接口异常'), findsWidgets);
    expect(find.textContaining('cannot convert'), findsNothing);
    expect(tester.takeException(), isNull);
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot123')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      const outDir = '/home/hatch/workspace/your_files/screenshots';
      Directory(outDir).createSync(recursive: true);
      File('$outDir/batch123-explore-poison-error.png')
          .writeAsBytesSync(bytes!.buffer.asUint8List());
    });
  });
}
