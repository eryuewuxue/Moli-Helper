// batch271：扩展管理「更多功能」只留导出两项；仓库订阅、
// 发布自检、锁定/解锁、回滚整个删除（含底层与规则写法）。
// 旧 locked 标记读到忽略，更新检查 updateUrl 保留。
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
import 'package:moli_reader/features/extensions/extension_screens.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';

String _script(String version) =>
    'var config={id:"com.test.b271",name:"删除测试",type:"book",'
    'version:"$version",locked:true,permissions:["network"]};'
    'async function search(){return [];}'
    'async function explore(){return [];}'
    'async function getDetail(i){return i;}'
    'async function getChapters(){return [];}'
    'async function getContent(){return "";}';

void main() {
  test('四功能底层无残留引用、规则两处一致', () {
    final lib = Directory('lib')
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.dart'))
        .map((f) => f.readAsStringSync())
        .join('\n');
    for (final gone in [
      '仓库订阅',
      '发布自检',
      '锁定/解锁所选',
      '回滚所选到更新前',
      'repository.json',
      'selfCheckExtensionScript',
      'ExtensionRepositoryEntry',
      'rollbackExtension',
      'setLockedMany',
      'lockedDeclared',
      'extension_rollback_v1',
      'extension_repository_urls_v1',
      'ExtensionImportStatus.locked',
    ]) {
      expect(lib, isNot(contains(gone)), reason: gone);
    }
    // 更新检查保留。
    expect(lib, contains('previewUpdate'));
    expect(lib, contains('applyUpdatePreview'));
    final rules = File('docs/茉莉规则.md').readAsStringSync();
    for (final gone in ['仓库订阅', '发布自检', 'locked', '回滚', 'repository']) {
      expect(rules, isNot(contains(gone)), reason: '规则含 $gone');
    }
    expect(rules, contains('updateUrl'));
    expect(rules, contains('contractVersion'));
    expect(rules, contains('permissions'));
    final copy = File(
      '${Platform.environment['HOME']}/workspace/your_files/茉莉规则.md',
    );
    if (copy.existsSync()) expect(copy.readAsStringSync(), rules);
  });

  test('旧 locked 标记忽略：读旧数据与同 id 覆盖都不报错', () async {
    final old = InstalledExtension.fromJson({
      'config': {'id': 'com.test.b271', 'name': '删除测试', 'type': 'book'},
      'script': _script('1.0.0'),
      'enabled': true,
      'installedAt': 1,
      'locked': true,
    });
    expect(old.config.id, 'com.test.b271');
    expect(old.toJson().containsKey('locked'), isFalse);

    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final store = ExtensionStore(LibraryRepository(db));
    await store.importScript(_script('1.0.0'));
    // config.locked:true 不再拦截同 id 覆盖。
    await store.importScript(_script('2.0.0'));
    expect((await store.list()).single.config.version, '2.0.0');
  });

  testWidgets('更多功能抽屉只剩导出两项', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final store = ExtensionStore(LibraryRepository(db));
    await tester.runAsync(() => store.importScript(_script('1.0.0')));
    final boundary = GlobalKey();
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        builder: (context, child) =>
            RepaintBoundary(key: boundary, child: child),
        home: ExtensionManagePage(store: store),
      ),
    );
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      if (find
          .byKey(const ValueKey('extension-manage-more'))
          .evaluate()
          .isNotEmpty) {
        break;
      }
    }
    await tester.tap(find.byKey(const ValueKey('extension-manage-more')));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      if (find.text('导出为网络链接').evaluate().isNotEmpty) break;
    }
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('导出为网络链接'), findsOneWidget);
    expect(find.text('导出为 JS 文件'), findsOneWidget);
    for (final gone in ['仓库订阅', '发布自检', '锁定/解锁所选', '回滚所选到更新前']) {
      expect(find.text(gone), findsNothing, reason: gone);
    }
    await tester.runAsync(() async {
      final render =
          boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await render.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await File(
        '/home/hatch/workspace/your_files/screenshots/'
        'batch271-manage-more.png',
      ).writeAsBytes(bytes!.buffer.asUint8List());
    });
  });
}
