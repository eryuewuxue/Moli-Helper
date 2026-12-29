// 新建 JS 扩展向导：分区对齐 legado-E 书源编辑（基本/搜索/发现/
// 详情/目录/正文/登录/预览；筛选归发现、登录面板归登录），模板生成可导入源码、预览保存入口、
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
      ..jsLib = 'function mySign(x) { return x + "!"; }';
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
      ..filterFields = [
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
    expect(back.filterFields.length, 2);
    expect(back.filterFields.first.categoryId, 'hot');
    // jsLib 精确回填保留
    final (backLib, _) = wizardSpecFromScript(
      src,
      ExtensionRuntime.extractConfig(src),
    );
    expect(backLib.jsLib, contains('mySign'));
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

  testWidgets('向导八页签自由切换走到预览，抽屉含新建项', (tester) async {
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
    await tester.tap(find.text('新建 JS 扩展'));
    await tester.pumpAndSettle();
    // 页签分区对齐 legado-E：基本/搜索/发现/详情/目录/正文/登录/面板/预览
    for (final t in ['基本', '搜索', '发现', '详情', '目录', '正文', '登录', '预览']) {
      expect(find.textContaining(t), findsWidgets, reason: t);
    }
    expect(find.text('下一步'), findsNothing);
    expect(find.text('上一步'), findsNothing);
    expect(find.text('扩展信息'), findsOneWidget);
    expect(find.text('站点与请求'), findsOneWidget);
    await _shot(tester, 'batch17-wizard-basic.png');
    // 逐页签自由切换并截图对比
    const shots = [
      'batch17-wizard-search.png',
      'batch17-wizard-explore.png',
      'batch17-wizard-detail.png',
      'batch17-wizard-toc.png',
      'batch17-wizard-content.png',
      'batch17-wizard-login.png',
    ];
    for (var i = 1; i <= 6; i++) {
      await tester.ensureVisible(find.byKey(ValueKey('wizard-step-$i')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ValueKey('wizard-step-$i')));
      await tester.pumpAndSettle();
      if (i == 2) {
        // 筛选字段编辑在发现页内
        await tester.drag(find.byType(ListView), const Offset(0, -600));
        await tester.pumpAndSettle();
        expect(find.text('筛选面板'), findsWidgets);
      }
      await _shot(tester, shots[i - 1]);
    }
    // 无单独面板页；筛选归发现页（下方断言在发现页验证）、
    // 登录面板归登录页；按钮网格首页已下线。
    expect(find.text('按钮网格首页'), findsNothing);
    // 回基本页展开签名加密折叠（茉莉独有保留）
    await tester.ensureVisible(find.byKey(const ValueKey('wizard-step-0')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('wizard-step-0')));
    await tester.pumpAndSettle();
    await tester.drag(find.byType(ListView), const Offset(0, -900));
    await tester.pumpAndSettle();
    expect(find.textContaining('jsLib'), findsWidgets);
    await _shot(tester, 'batch17-wizard-jslib.png');
    await tester.drag(find.byType(ListView), const Offset(0, -600));
    await tester.pumpAndSettle();
    await tester.tap(find.text('签名加密').last);
    await tester.pumpAndSettle();
    expect(find.text('请求签名'), findsOneWidget);
    await _shot(tester, 'batch17-wizard-sign.png');
    // 预览页（先滚回顶部，页签才在树里）
    await tester.drag(find.byType(ListView), const Offset(0, 3000));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('wizard-step-7')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('wizard-step-7')));
    await tester.pumpAndSettle();
    expect(find.text('保存为扩展'), findsOneWidget);
    expect(find.text('校验 config'), findsOneWidget);
    final preview = tester.widget<TextField>(find.byType(TextField).last);
    expect(preview.controller!.text, contains('var config'));
    expect(preview.controller!.text, contains('async function search'));
    await _shot(tester, 'batch17-wizard-preview.png');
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
