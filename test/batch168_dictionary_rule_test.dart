// batch168：字典规则（默认必应原规则、JS 导入导出、
// 阅读器抽屉查词不跳转）。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/reader/dictionary_rule.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

void main() {
  late AppDatabase db;
  late LibraryRepository repo;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db);
  });
  tearDown(() => db.close());

  test('默认必应原规则 url 与 {{key}} 替换', () async {
    final rules = await loadDictionaryRules(repo);
    expect(rules.single.name, '必应词典');
    expect(
      rules.single.urlFor('hello world'),
      'https://cn.bing.com/dict/search?q=hello+world&qs=ds&form=CM',
    );
  });

  test('JS 导入导出往返，只填地址也能加', () {
    final rule = parseDictionaryRuleImport("""
export default {
  name: '必应词典',
  urlTemplate: 'https://cn.bing.com/dict/search?q={{key}}&qs=ds&form=CM',
};
""");
    expect(rule.name, '必应词典');
    final again = parseDictionaryRuleImport(rule.toJsRule());
    expect(again.urlTemplate, rule.urlTemplate);
    final bare = parseDictionaryRuleImport('https://dict.example/search');
    expect(bare.urlFor('词'), 'https://dict.example/search?q=%E8%AF%8D');
  });

  test('必应结构解析：词头/音标/释义/例句', () {
    const html = '''
<div class="qdef"><div class="hd_area"><h1><strong>hello</strong></h1>
<div class="hd_prUS">美 [həˈloʊ]</div><div class="hd_pr">英 [həˈləʊ]</div></div>
<ul><li><span class="pos">int.</span><span class="def">你好；喂</span></li>
<li><span class="pos">n.</span><span class="def">问候</span></li></ul>
<div class="se_div"></div>
<ul><li class="sen_li">Hello, how are you? 你好吗？</li></ul></div>
''';
    final text = extractDictionaryText(html, 'hello');
    expect(text, contains('hello'));
    expect(text, contains('美 [həˈloʊ]'));
    expect(text, contains('int. 你好；喂'));
    expect(text, contains('例句'));
    expect(text, contains('Hello, how are you?'));
  });

  testWidgets('字典抽屉显示查词内容截图', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        builder: (context, navigator) =>
            RepaintBoundary(key: const ValueKey('shot168'), child: navigator),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: FilledButton(
                onPressed: () => showDictionarySheet(
                  context,
                  word: 'hello',
                  repository: repo,
                  lookupOverride: (_, _) async => 'hello\n美 [həˈloʊ]\nint. 你好；喂\n例句\nHello, how are you? 你好吗？',
                ),
                child: const Text('字典'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('字典'));
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      if (find
          .byKey(const ValueKey('dictionary-result'))
          .evaluate()
          .isNotEmpty) {
        break;
      }
    }
    expect(find.byKey(const ValueKey('dictionary-word')), findsOneWidget);
    expect(find.textContaining('你好；喂'), findsOneWidget);
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot168')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await Directory(_outDir).create(recursive: true);
      await File('$_outDir/batch168-dictionary-sheet.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });
  });

  testWidgets('字典规则页默认必应、竖三点三导入截图', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        builder: (context, navigator) =>
            RepaintBoundary(key: const ValueKey('shot168'), child: navigator),
        home: DictionaryRulesPage(repository: repo),
      ),
    );
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      if (find.text('必应词典').evaluate().isNotEmpty) break;
    }
    expect(find.text('字典规则'), findsOneWidget);
    expect(find.byKey(const ValueKey('dictionary-copy-bing')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('dictionary-more')));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      if (find.text('新建导入').evaluate().isNotEmpty) break;
    }
    expect(find.text('网络导入'), findsOneWidget);
    expect(find.text('本地导入'), findsOneWidget);
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot168')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await Directory(_outDir).create(recursive: true);
      await File('$_outDir/batch168-dictionary-rules.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });
  });
}
