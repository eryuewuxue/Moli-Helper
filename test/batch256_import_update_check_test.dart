// batch256：导入同 id 无更新（脚本逐字相同）自动不勾选，
// 有更新（脚本有任何差异）勾选并显示「更新」；新扩展勾选，
// 已锁定同 id 有差异不勾选。判定不看版本号。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/extensions/extension_screens.dart';

ExtensionConfig _config(String id, String name, {bool idGenerated = false}) =>
    ExtensionConfig(
      id: id,
      name: name,
      type: 'book',
      icon: '📖',
      idGenerated: idGenerated,
    );

InstalledExtension _installed(
  String id,
  String name,
  String script, {
  bool locked = false,
}) => InstalledExtension(
  config: _config(id, name),
  script: script,
  locked: locked,
);

void main() {
  test('extensionImportStatuses 逐字对比判定', () {
    final installed = [
      _installed('same', '同版扩展', 'var config={};\n// v1'),
      _installed('diff', '有更新扩展', 'var config={};\n// v1'),
      _installed('space', '空白差异扩展', 'var config={};'),
      _installed('locked', '锁定扩展', 'var config={};', locked: true),
      _installed('taken', '别人扩展', 'var config={};'),
    ];
    final statuses = extensionImportStatuses(
      configs: [
        _config('brand-new', '新扩展'),
        _config('same', '同版扩展'),
        _config('diff', '有更新扩展'),
        _config('space', '空白差异扩展'),
        _config('locked', '锁定扩展'),
        // 自动生成 id 与已装不同名撞车：导入加后缀另装，按新扩展。
        _config('taken', '新来扩展', idGenerated: true),
      ],
      scripts: [
        'var config={};',
        'var config={};\n// v1',
        'var config={};\n// v2',
        'var config={}; ', // 只多一个空格也算更新（逐字对比）
        'var config={};\n// v2',
        'var config={};\n// other',
      ],
      installed: installed,
    );
    expect(statuses, [
      ExtensionImportStatus.newExtension,
      ExtensionImportStatus.unchanged,
      ExtensionImportStatus.updated,
      ExtensionImportStatus.updated,
      ExtensionImportStatus.locked,
      ExtensionImportStatus.newExtension,
    ]);
    // 缺省 scripts/installed（旧调用）全部按新扩展、默认全选不变。
    expect(extensionImportStatuses(configs: [_config('same', '同版扩展')]), [
      ExtensionImportStatus.newExtension,
    ]);
  });

  testWidgets('导入框默认勾选与更新字样', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late BuildContext ctx;
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: Builder(
          builder: (context) {
            ctx = context;
            return const Scaffold(body: Center(child: Text('扩展')));
          },
        ),
      ),
    );
    final result = showExtensionImportSelectDialog(
      ctx,
      configs: [
        _config('brand-new', '新扩展'),
        _config('same', '同版扩展'),
        _config('diff', '有更新扩展'),
        _config('locked', '锁定扩展'),
      ],
      scripts: const [
        'var config={};',
        'var config={};\n// v1',
        'var config={};\n// v2',
        'var config={};\n// v2',
      ],
      installed: [
        _installed('same', '同版扩展', 'var config={};\n// v1'),
        _installed('diff', '有更新扩展', 'var config={};\n// v1'),
        _installed('locked', '锁定扩展', 'var config={};', locked: true),
      ],
    );
    await tester.pumpAndSettle();
    expect(find.text('更新'), findsOneWidget);
    expect(find.text('无更新'), findsOneWidget);
    expect(find.text('已锁定'), findsOneWidget);
    bool checked(int i) => tester
        .widget<CheckboxListTile>(
          find.byKey(ValueKey('extension-import-select-$i')),
        )
        .value!;
    expect(checked(0), isTrue, reason: '新扩展默认勾选');
    expect(checked(1), isFalse, reason: '同 id 无更新默认不勾选');
    expect(checked(2), isTrue, reason: '同 id 有更新默认勾选');
    expect(checked(3), isFalse, reason: '已锁定默认不勾选');
    await expectLater(
      find.byType(AlertDialog),
      matchesGoldenFile(
        '../../your_files/screenshots/batch256-import-update-check.png',
      ),
    );
    await tester.tap(find.text('确认导入'));
    await tester.pumpAndSettle();
    expect(await result, [0, 2]);
  });

  testWidgets('单个无更新确认按钮不可点、手动勾选可重导', (tester) async {
    late BuildContext ctx;
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: Builder(
          builder: (context) {
            ctx = context;
            return const Scaffold(body: Center(child: Text('扩展')));
          },
        ),
      ),
    );
    final result = showExtensionImportSelectDialog(
      ctx,
      configs: [_config('same', '同版扩展')],
      scripts: const ['var config={};'],
      installed: [_installed('same', '同版扩展', 'var config={};')],
    );
    await tester.pumpAndSettle();
    final confirm = tester.widget<FilledButton>(
      find.byKey(const ValueKey('extension-import-select-confirm')),
    );
    expect(confirm.onPressed, isNull);
    await tester.tap(find.byKey(const ValueKey('extension-import-select-0')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认导入'));
    await tester.pumpAndSettle();
    expect(await result, [0]);
  });
}
