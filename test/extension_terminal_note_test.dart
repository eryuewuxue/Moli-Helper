// 终端页作者注释板块：config.note（兼容 comment）填了显示多行卡片，
// 不填/空白不显示；向导模板生成带 note。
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
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/features/extensions/extension_template.dart';
import 'package:moli_reader/features/extensions/extension_terminal_page.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

String _script(String id, String extra) =>
    '''
var config = { id: "$id", name: "演示书城", version: "1.0.0",
  type: "book", icon: "📚" $extra };
async function search(key, page) { return []; }
async function explore(c, f, page) { return []; }
async function getChapters(item) { return []; }
async function getContent(chapter, item) { return "正文"; }
''';

Future<void> _shoot(WidgetTester tester, String name) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(const ValueKey('shot')),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    await Directory(_outDir).create(recursive: true);
    await File('$_outDir/$name').writeAsBytes(bytes!.buffer.asUint8List());
  });
}

void main() {
  test('config.note 解析：多行/别名 comment/数组/空白未填', () {
    Map<String, dynamic> base(Object? note, {bool alias = false}) => {
      'id': 'com.demo.note',
      'name': '演示',
      'version': '1.0.0',
      'type': 'book',
      if (alias) 'comment': note else 'note': note,
    };
    expect(ExtensionConfig.fromJson(base('第一行\n第二行')).note, '第一行\n第二行');
    expect(ExtensionConfig.fromJson(base('别名注释', alias: true)).note, '别名注释');
    expect(ExtensionConfig.fromJson(base(['甲', '乙'])).note, '甲\n乙');
    expect(ExtensionConfig.fromJson(base('   ')).note, isNull);
    expect(ExtensionConfig.fromJson(base(null)).note, isNull);
    // 模板生成带 note 且可提取；不填不生成 note 字段。
    final spec = ExtensionTemplateSpec()..note = '使用说明\n第二行';
    final src = generateExtensionSource(spec);
    expect(ExtensionRuntime.extractConfig(src).note, '使用说明\n第二行');
    final bare = generateExtensionSource(ExtensionTemplateSpec());
    expect(bare, isNot(contains('note:')));
    expect(ExtensionRuntime.extractConfig(bare).note, isNull);
  });

  testWidgets('终端页注释板块：有注释显示、无注释不显示（截图对比）', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final store = ExtensionStore(LibraryRepository(db));
    late InstalledExtension withNote;
    late InstalledExtension withoutNote;
    late InstalledExtension shortNote;
    await tester.runAsync(() async {
      withNote = await store.importScript(
        _script(
          'com.demo.withnote',
          ', note: "使用前先登录，验证码点图可刷新。\\n'
              '付费章节不绕过，服务端不给正文时如实报错。\\n'
              '有问题先在终端跑全链调试看日志。\\n'
              '搜索无结果时先换关键词，再检查筛选条件。\\n'
              '目录不完整时刷新目录，仍异常把日志发给作者。\\n'
              '登录失效后重新登录，验证码过期点图换一张。"',
        ),
      );
      withoutNote = await store.importScript(_script('com.demo.nonote', ''));
      shortNote = await store.importScript(
        _script('com.demo.shortnote', ', note: "短注释一行。"'),
      );
    });

    Widget wrap(InstalledExtension ext) => MaterialApp(
      theme: MoliTheme.light(),
      builder: (context, navigator) =>
          RepaintBoundary(key: const ValueKey('shot'), child: navigator),
      home: ExtensionTerminalPage(extension: ext, store: store),
    );

    await tester.pumpWidget(wrap(withNote));
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      find.byKey(const ValueKey('extension-terminal-note')),
      findsOneWidget,
    );
    expect(find.text('作者注释'), findsOneWidget);
    // 注释板块在调试/编辑两个入口下面，不在标题下方。
    final noteTop = tester
        .getTopLeft(find.byKey(const ValueKey('extension-terminal-note')))
        .dy;
    final editBottom = tester
        .getBottomLeft(
          find.byKey(const ValueKey('extension-terminal-open-edit')),
        )
        .dy;
    final debugBottom = tester
        .getBottomLeft(
          find.byKey(const ValueKey('extension-terminal-open-debug')),
        )
        .dy;
    expect(noteTop, greaterThanOrEqualTo(editBottom));
    expect(noteTop, greaterThan(debugBottom));
    expect(
      find.byWidgetPredicate(
        (w) => w is SelectableText && (w.data ?? '').contains('付费章节不绕过'),
      ),
      findsOneWidget,
    );
    final longHeight = tester
        .getSize(find.byKey(const ValueKey('extension-terminal-note')))
        .height;
    await _shoot(tester, 'batch15-terminal-note.png');

    // 短注释：边框最低五行文字高。
    await tester.pumpWidget(wrap(shortNote));
    await tester.pump(const Duration(milliseconds: 300));
    final shortHeight = tester
        .getSize(find.byKey(const ValueKey('extension-terminal-note')))
        .height;
    // 内边距 14+16 + 标题行约 19 + 间距 10 + 五行 14.5*1.55*5 ≈ 171。
    expect(shortHeight, greaterThanOrEqualTo(170));
    expect(longHeight, greaterThan(shortHeight));
    await _shoot(tester, 'batch15-terminal-note-short.png');

    await tester.pumpWidget(wrap(withoutNote));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const ValueKey('extension-terminal-note')), findsNothing);
    expect(find.text('作者注释'), findsNothing);
    expect(find.text('调试扩展'), findsOneWidget);
    await _shoot(tester, 'batch15-terminal-no-note.png');
  });
}
