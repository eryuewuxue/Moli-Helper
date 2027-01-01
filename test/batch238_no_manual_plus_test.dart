// batch238：删除扩展长按「移入扩展+」/扩展+长按「移出扩展+」，
// 扩展+只认 config.plus 声明。
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_screens.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';

String _script(String id, String name, {bool plus = false}) =>
    '''
var config = { id: "$id", name: "$name", version: "1.0.0", type: "book"${plus ? ', plus: true' : ''} };
async function search(key, page) { return []; }
async function getDetail(item) { return item; }
async function getChapters(item) { return []; }
async function getContent(chapter, item) { return ""; }
''';

void main() {
  late AppDatabase db;
  late ExtensionStore store;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    store = ExtensionStore(LibraryRepository(db));
  });
  tearDown(() => db.close());

  testWidgets('长按菜单无移入/移出扩展+（普通与扩展+都一样）', (tester) async {
    await tester.runAsync(() async {
      await store.importScript(_script('t.normal', '普通扩展'));
      await store.importScript(_script('t.plus', '增强扩展', plus: true));
    });
    final list = await tester.runAsync(store.list);
    for (final ext in list!) {
      late BuildContext ctx;
      await tester.pumpWidget(
        MaterialApp(
          theme: MoliTheme.light(),
          home: Builder(
            builder: (context) {
              ctx = context;
              return const SizedBox();
            },
          ),
        ),
      );
      final menu = showExtensionMenu(ctx, store, ext, () async {});
      await tester.pumpAndSettle();
      expect(find.text('调试日志'), findsOneWidget);
      expect(find.text('删除扩展'), findsOneWidget);
      expect(find.text('移入扩展+'), findsNothing);
      expect(find.text('移出扩展+'), findsNothing);
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      await menu;
    }
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
  });
}
