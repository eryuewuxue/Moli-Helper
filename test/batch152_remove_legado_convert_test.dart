// batch152：删除阅读 JSON 自动转换，导入恢复原貌。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/core/picker_filters.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_screens.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/import/import_service.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

void main() {
  test('阅读 JSON 不再自动转换，明确报错；选择器恢复 JS 扩展', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final store = ExtensionStore(LibraryRepository(db));
    for (final script in [
      '{"bookSourceName":"甲","bookSourceUrl":"https://a.example.com"}',
      '[{"bookSourceName":"甲","bookSourceUrl":"https://a.example.com"},'
          '{"bookSourceName":"乙","bookSourceUrl":"https://b.example.com"}]',
    ]) {
      await expectLater(
        store.importScript(script),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('config.sources'),
          ),
        ),
      );
    }
    expect(extensionPickerGroup.label, 'JS 扩展');
    expect(extensionPickerGroup.extensions, ['js', 'mjs', 'javascript', 'txt']);
  });

  testWidgets('导入页恢复原貌截图', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = LibraryRepository(db);
    final controller = LibraryController(
      repository: repo,
      importService: ImportService(repo),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<LibraryController>.value(value: controller),
          Provider<ExtensionStore>.value(value: ExtensionStore(repo)),
        ],
        child: RepaintBoundary(
          key: const ValueKey('shot'),
          child: MaterialApp(
            theme: MoliTheme.light(),
            home: const ExtensionImportPage(),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('导入 JS 扩展'), findsOneWidget);
    expect(find.text('从文件导入 .js'), findsOneWidget);
    expect(find.textContaining('阅读'), findsNothing);
    expect(find.textContaining('.json'), findsNothing);
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await Directory(_outDir).create(recursive: true);
      await File('$_outDir/batch152-import-original.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });
  });
}
