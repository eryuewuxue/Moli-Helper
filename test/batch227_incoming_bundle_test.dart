// batch227：第三方打开合集文件此前整包当单个扩展校验，
// 报缺少顶层 var config。现先拆合集逐个校验，确认后逐条
// 导入并报成功 N/N。
import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_export.dart';
import 'package:moli_reader/features/extensions/extension_screens.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:provider/provider.dart';

String _script(String name) =>
    '''
var config = { name: "$name", version: "1.0.0", type: "book" };
async function search(key, page) { return []; }
async function getChapters(item) { return []; }
async function getContent(chapter, item) { return ""; }
''';

void main() {
  testWidgets('第三方打开合集逐个校验确认，导入成功 2/2', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final store = ExtensionStore(LibraryRepository(db));
    late BuildContext ctx;
    await tester.pumpWidget(
      Provider<ExtensionStore>.value(
        value: store,
        child: MaterialApp(
          theme: MoliTheme.light(),
          home: Builder(
            builder: (context) {
              ctx = context;
              return const Scaffold(body: Center(child: Text('书架')));
            },
          ),
        ),
      ),
    );
    final encoded = [
      for (final name in ['合集甲', '合集乙'])
        base64Encode(utf8.encode(_script(name))),
    ];
    final bundle =
        '$extensionBundleMarker\n'
        '// 茉莉扩展合集（2 个），导入茉莉自动拆开安装。\n'
        'const __moliExtensionBundle = ${jsonEncode(encoded)};\n';
    final result = showIncomingExtensionConfirm(
      ctx,
      fileName: '茉莉扩展合集-2个.js',
      script: bundle,
    );
    for (var i = 0; i < 40; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      if (find.text('导入扩展合集？').evaluate().isNotEmpty) break;
    }
    expect(find.text('导入扩展合集？'), findsOneWidget);
    expect(find.textContaining('合集甲'), findsOneWidget);
    expect(find.textContaining('合集乙'), findsOneWidget);
    await tester.tap(find.text('确认导入'));
    bool? done;
    result.then((v) => done = v);
    for (var i = 0; i < 40 && done == null; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(done, isTrue);
    expect([for (final e in await store.list()) e.config.name], ['合集甲', '合集乙']);
    expect(find.textContaining('成功 2/2'), findsOneWidget);
  });
}
