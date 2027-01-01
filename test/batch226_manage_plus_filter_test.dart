// batch226：扩展管理只显普通扩展，扩展+管理只显扩展+
// （config.plus 与手动移入都算扩展+）。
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
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:provider/provider.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

String _script(String id, String name, {bool plus = false}) =>
    '''
var config = { id: "$id", name: "$name", version: "1.0.0", type: "book"${plus ? ', plus: true' : ''} };
async function search(key, page) { return []; }
async function explore(categoryId, filters, page) { return []; }
async function getDetail(item) { return item; }
async function getChapters(item) { return []; }
async function getContent(chapter, item) { return ""; }
''';

void main() {
  late AppDatabase db;
  late LibraryRepository repo;
  late LibraryController controller;
  late ExtensionStore store;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db);
    controller = LibraryController(
      repository: repo,
      importService: ImportService(repo),
    );
    store = ExtensionStore(repo);
  });
  tearDown(() async {
    controller.dispose();
    await db.close();
  });

  testWidgets('扩展管理不显扩展+，扩展+管理不显普通扩展', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      await store.importScript(_script('t.normal', '普通扩展'));
      await store.importScript(_script('t.plus', '增强扩展', plus: true));
      await store.importScript(_script('t.moved', '移入扩展'));
      await store.setPlus('t.moved', true);
    });

    Widget app(Widget home) => ChangeNotifierProvider<LibraryController>.value(
      value: controller,
      child: MaterialApp(
        theme: MoliTheme.light(),
        builder: (context, navigator) =>
            RepaintBoundary(key: const ValueKey('shot226'), child: navigator),
        home: home,
      ),
    );

    Future<void> settle(String text) async {
      for (var i = 0; i < 30; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump(const Duration(milliseconds: 100));
        if (find.text(text).evaluate().isNotEmpty) break;
      }
    }

    await tester.pumpWidget(app(ExtensionManagePage(store: store)));
    await settle('普通扩展');
    expect(find.text('扩展管理'), findsOneWidget);
    expect(find.text('普通扩展'), findsOneWidget);
    expect(find.text('增强扩展'), findsNothing);
    expect(find.text('移入扩展'), findsNothing);

    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot226')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await Directory(_outDir).create(recursive: true);
      await File('$_outDir/batch226-extension-manage.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });

    await tester.pumpWidget(
      app(ExtensionManagePage(store: store, plusOnly: true)),
    );
    await settle('增强扩展');
    expect(find.text('扩展+管理'), findsOneWidget);
    expect(find.text('增强扩展'), findsOneWidget);
    expect(find.text('移入扩展'), findsOneWidget);
    expect(find.text('普通扩展'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
