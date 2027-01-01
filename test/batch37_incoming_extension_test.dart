import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_screens.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/features/library/book_file_picker.dart';
import 'package:provider/provider.dart';

const _script = '''
var config = { name: "示例漫画", version: "1.2.0", type: "comic",
  author: "作者甲", icon: "🎨", note: "第三方打开确认示例" };
async function search(key, page) { return []; }
async function getChapters(item) { return []; }
async function getContent(chapter, item) { return { images: [] }; }
''';

void main() {
  test('incoming kind decode: extension vs book', () {
    final batch = NativeBookPicker.decodeBatch([
      {'name': 'a.js', 'path': '/tmp/a.js', 'size': 10, 'kind': 'extension'},
      {'name': 'b.epub', 'path': '/tmp/b.epub', 'size': 20},
    ]);
    expect(batch.files.first.isExtension, isTrue);
    expect(batch.files.last.isExtension, isFalse);
  });

  testWidgets('第三方打开 js 先确认，取消不导入、确认才导入 + 截图', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final store = ExtensionStore(LibraryRepository(db));
    late BuildContext ctx;
    await tester.pumpWidget(
      Provider<ExtensionStore>.value(
        value: store,
        child: MaterialApp(
          theme: MoliTheme.light(),
          builder: (context, navigator) =>
              RepaintBoundary(key: const ValueKey('shot'), child: navigator),
          home: Builder(
            builder: (context) {
              ctx = context;
              return const Scaffold(body: Center(child: Text('书架')));
            },
          ),
        ),
      ),
    );
    // batch116: 导入提取在后台 isolate，步进须给真实时间。
    Future<void> waitConfirm() async {
      for (var i = 0; i < 40; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump(const Duration(milliseconds: 100));
        if (find.text('导入扩展？').evaluate().isNotEmpty) return;
      }
    }

    // 取消：不导入
    final cancelled = showIncomingExtensionConfirm(
      ctx,
      fileName: 'example-comic.js',
      script: _script,
    );
    await waitConfirm();
    expect(find.text('导入扩展？'), findsOneWidget);
    expect(find.textContaining('示例漫画'), findsOneWidget);
    expect(find.textContaining('类型：漫画'), findsOneWidget);
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      final dir = Directory('/home/hatch/workspace/your_files/screenshots');
      await dir.create(recursive: true);
      await File('${dir.path}/batch37-incoming-js-confirm.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(await tester.runAsync(() => cancelled), isFalse);
    expect(await store.list(), isEmpty);
    // 确认：导入
    final confirmed = showIncomingExtensionConfirm(
      ctx,
      fileName: 'example-comic.javascript',
      script: _script,
    );
    await waitConfirm();
    await tester.tap(find.text('确认导入'));
    // 导入提取在后台 isolate：给真实时间完成再断言。
    bool? confirmedResult;
    confirmed.then((v) => confirmedResult = v);
    for (var i = 0; i < 40 && confirmedResult == null; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(confirmedResult, isTrue);
    expect((await store.list()).single.config.name, '示例漫画');
  });
}
