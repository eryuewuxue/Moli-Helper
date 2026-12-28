// 新建 JS 扩展向导：模板生成可导入源码、八步填写、预览保存入口、
// + 抽屉含「新建 JS 扩展」。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/features/extensions/extension_runtime.dart';
import 'package:moli_reader/features/extensions/extension_screens.dart';
import 'package:moli_reader/features/extensions/extension_template.dart';
import 'package:moli_reader/features/extensions/extension_wizard_page.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

Future<void> _shot(WidgetTester tester, String name) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byType(RepaintBoundary).first,
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    Directory(_outDir).createSync(recursive: true);
    File('$_outDir/$name').writeAsBytesSync(bytes!.buffer.asUint8List());
  });
}

void main() {
  test('万能模板生成源码 config 可提取、五函数齐全', () {
    final spec = ExtensionTemplateSpec()
      ..name = '测试源'
      ..id = 'com.example.test'
      ..withLogin = true
      ..withCaptcha = true
      ..withFilters = true
      ..withHome = true;
    final src = generateExtensionSource(spec);
    final config = ExtensionRuntime.extractConfig(src);
    expect(config.name, '测试源');
    expect(config.id, 'com.example.test');
    expect(config.categories.length, 3);
    for (final fn in [
      'async function search',
      'async function explore',
      'async function getDetail',
      'async function getChapters',
      'async function getContent',
      'async function getCaptcha',
      'login.submit',
      'TODO',
    ]) {
      expect(src, contains(fn), reason: fn);
    }
    // HTML 全链 + 签名解密 + 登录全型 + 字段行变体
    final specHtml = ExtensionTemplateSpec()
      ..searchFormat = 'html'
      ..exploreFormat = 'html'
      ..detailFormat = 'html'
      ..chaptersFormat = 'html'
      ..contentFormat = 'html'
      ..signType = 'hmacSha256'
      ..signSecret = 'secret'
      ..decryptType = 'aes'
      ..decryptKey = '0123456789abcdef'
      ..withLogin = true
      ..withCaptcha = true
      ..withSms = true
      ..withRegister = true
      ..withFilters = true
      ..withHome = true
      ..homeFields = [
        PanelFieldSpec(
          id: 'go',
          title: '去榜单',
          type: 'button',
          categoryId: 'hot',
          row: 'r1',
          weight: '2',
        ),
        PanelFieldSpec(
          id: 'kind',
          title: '类型',
          type: 'dropdown',
          row: 'r1',
          optionsText: 'a=甲\nb=乙',
        ),
      ];
    final srcHtml = generateExtensionSource(specHtml);
    ExtensionRuntime.extractConfig(srcHtml);
    for (final fn in [
      'function htmlToItems',
      'function pick(html, rule)',
      'xpathToCss',
      'hmacSha256',
      'aesDecrypt',
      'login.sendSms',
      'login.register',
      'filter.change',
      'home.change',
      'button.tap',
      'categoryId: "hot"',
      'weight: 2.0',
    ]) {
      expect(srcHtml, contains(fn), reason: fn);
    }
    // DES/XOR 变体
    final specDes = ExtensionTemplateSpec()
      ..signType = 'des'
      ..decryptType = 'xor';
    final srcDes = generateExtensionSource(specDes);
    expect(srcDes, contains('desEncrypt'));
    expect(srcDes, contains('xorText'));
    ExtensionRuntime.extractConfig(srcDes);
    // POST + 正则正文变体
    final spec2 = ExtensionTemplateSpec()
      ..searchMethod = 'POST'
      ..contentFormat = 'html'
      ..contentRegex = r'<div id="c">([\s\S]*?)</div>';
    final src2 = generateExtensionSource(spec2);
    expect(src2, contains('method: "POST"'));
    expect(src2, contains('new RegExp'));
    ExtensionRuntime.extractConfig(src2);
    // 模板精确回填：标记还原全部规格
    final (back, exact) = wizardSpecFromScript(
      srcHtml,
      ExtensionRuntime.extractConfig(srcHtml),
    );
    expect(exact, isTrue);
    expect(back.searchFormat, 'html');
    expect(back.signType, 'hmacSha256');
    expect(back.withSms, isTrue);
    expect(back.homeFields.length, 2);
    expect(back.homeFields.first.categoryId, 'hot');
    // 非模板启发式回填：config 字段可填、exact=false
    const raw =
        'var config = { id: "com.x.y", name: "手写源",'
        ' version: "2.0", type: "book", categories:'
        ' [{id:"hot",title:"热门"}] };'
        'async function search(k,p){ return []; }'
        'async function explore(c,f,p){ return []; }'
        'async function getDetail(i){ return i; }'
        'async function getChapters(i){ return []; }'
        'async function getContent(c,i){ return ""; }';
    final (back2, exact2) = wizardSpecFromScript(
      raw,
      ExtensionRuntime.extractConfig(raw),
    );
    expect(exact2, isFalse);
    expect(back2.name, '手写源');
    expect(back2.categories, 'hot=热门');
  });

  testWidgets('向导九步走到预览，抽屉含新建项', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: RepaintBoundary(
          child: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: FilledButton(
                  onPressed: () =>
                      showMoliImportDrawer(context, onImportBook: () async {}),
                  child: const Text('打开抽屉'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开抽屉'));
    await tester.pumpAndSettle();
    expect(find.text('新建 JS 扩展'), findsOneWidget);
    expect(find.text('导入 JS 扩展'), findsOneWidget);
    await _shot(tester, 'batch15-import-drawer.png');
    await tester.tap(find.text('新建 JS 扩展'));
    await tester.pumpAndSettle();
    expect(find.textContaining('第 1/9 步'), findsOneWidget);
    // 无上/下一步，只用顶部步骤自由切换
    expect(find.text('下一步'), findsNothing);
    expect(find.text('上一步'), findsNothing);
    await _shot(tester, 'batch16-wizard-free-switch.png');
    // 直接跳到签名步、再跳回搜索步（自由切换保留已填）
    await tester.ensureVisible(find.byKey(const ValueKey('wizard-step-6')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('wizard-step-6')));
    await tester.pumpAndSettle();
    expect(find.textContaining('第 7/9 步'), findsOneWidget);
    await _shot(tester, 'batch16-wizard-sign.png');
    await tester.ensureVisible(find.byKey(const ValueKey('wizard-step-2')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('wizard-step-2')));
    await tester.pumpAndSettle();
    expect(find.textContaining('第 3/9 步'), findsOneWidget);
    await _shot(tester, 'batch15-wizard-search.png');
    await tester.ensureVisible(find.byKey(const ValueKey('wizard-step-7')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('wizard-step-7')));
    await tester.pumpAndSettle();
    await _shot(tester, 'batch16-wizard-panel.png');
    await tester.ensureVisible(find.byKey(const ValueKey('wizard-step-8')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('wizard-step-8')));
    await tester.pumpAndSettle();
    expect(find.textContaining('第 9/9 步'), findsOneWidget);
    expect(find.text('保存为扩展'), findsOneWidget);
    expect(find.text('校验 config'), findsOneWidget);
    final preview = tester.widget<TextField>(find.byType(TextField).last);
    expect(preview.controller!.text, contains('var config'));
    expect(preview.controller!.text, contains('async function search'));
    await _shot(tester, 'batch15-wizard-preview.png');
  });

  testWidgets('编辑现有扩展进向导表单回填', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final spec = ExtensionTemplateSpec()
      ..name = '回填书城'
      ..id = 'com.example.backfill'
      ..searchFormat = 'html';
    final src = generateExtensionSource(spec);
    final (back, exact) = wizardSpecFromScript(
      src,
      ExtensionRuntime.extractConfig(src),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: RepaintBoundary(
          child: ExtensionWizardPage(
            initialSpec: back,
            editingId: back.id,
            exactBackfill: exact,
            originalScript: src,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('编辑扩展'), findsWidgets);
    expect(find.text('回填书城'), findsOneWidget);
    expect(find.text('下一步'), findsNothing);
    await _shot(tester, 'batch16-wizard-edit.png');
  });
}
