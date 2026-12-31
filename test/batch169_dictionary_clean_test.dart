// batch169：必应词典抽屉垃圾例句/实体/释义缺失修复。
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
  test('真机结构：多 class 释义、实体解码、垃圾例句过滤', () {
    const html = '''
<div class="qdef"><div class="hd_area">
<div id="headword"><strong>飘舞</strong></div>
<div class="hd_tf_lh">piāo wǔ</div></div>
<ul><li><span class="pos web">v.</span><span class="def b_regtxt">飘扬飞舞 &#187; flutter</span></li></ul>
</div>
<div id="sentenceSeg"><ul>
<li class="sen_li"><div class="sen_en">Leaves flutter in the wind.</div>
<div class="sen_cn">树叶在风中飘舞。</div></li>
<li class="sen_li">xh.5156edu.com | 基于78个网页 Wave have a vision</li>
</ul></div>
''';
    final text = extractDictionaryText(html, '飘舞');
    expect(text, contains('飘舞'));
    expect(text, contains('piāo wǔ'));
    expect(text, contains('v. 飘扬飞舞 » flutter'));
    expect(text, contains('Leaves flutter in the wind. 树叶在风中飘舞。'));
    expect(text, isNot(contains('5156edu')));
    expect(text, isNot(contains('基于78个网页')));
    expect(text, isNot(contains('&#')));
  });

  test('释义缺失不拿垃圾例句充数', () {
    const html = '''
<div class="qdef"><div id="headword"><strong>飘舞</strong></div></div>
<div id="sentenceSeg"><ul>
<li class="sen_li">www.jzgjkj.com | 基于28个网页 leafinfall 美德乐</li>
</ul></div>
''';
    final text = extractDictionaryText(html, '飘舞');
    expect(text, contains('没有查到释义'));
    expect(text, isNot(contains('jzgjkj')));
    expect(text, isNot(contains('例句')));
  });

  testWidgets('字典抽屉干净内容截图', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = LibraryRepository(db);
    await saveDictionaryRules(repo, const [
      DictionaryRule.defaultRule,
      DictionaryRule(
        id: 'other',
        name: '备用词典',
        urlTemplate: 'https://dict.example/search?q={word}',
      ),
    ]);
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        builder: (context, navigator) =>
            RepaintBoundary(key: const ValueKey('shot169'), child: navigator),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: FilledButton(
                onPressed: () => showDictionarySheet(
                  context,
                  word: '飘舞',
                  repository: repo,
                  lookupOverride: (rule, _) async =>
                      rule.id == 'other' ? '备用词典结果：飘舞 flutter' : '飘舞\npiāo wǔ\nv. 飘扬飞舞 » flutter\n例句\nLeaves flutter in the wind. 树叶在风中飘舞。',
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
    expect(find.textContaining('飘扬飞舞'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('dictionary-switch-other')),
      findsOneWidget,
    );
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.text('备用词典'));
    await tester.pump(const Duration(milliseconds: 500));
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      if (find.textContaining('备用词典结果').evaluate().isNotEmpty) break;
    }
    expect(find.textContaining('备用词典结果'), findsOneWidget);
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot169')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await Directory(_outDir).create(recursive: true);
      await File('$_outDir/batch169-dictionary-clean.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });
  });
}
