// batch138：搜索范围选择持久记住——确认后落盘，退出重进恢复同一勾选；
// 「全部扩展」(null) 与明确子集、只书架都原样恢复，损坏数据回退全部。
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/features/library/shelf_search_screen.dart';
import 'package:moli_reader/import/import_service.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';
const _scopeKey = 'shelf_search_scope_v1';

class _FakeStore extends ExtensionStore {
  _FakeStore(super.repository);

  final List<String> calls = [];

  @override
  Future<List<InstalledExtension>> list() async => [
    for (final (id, name) in [('a', '甲源'), ('b', '乙源')])
      InstalledExtension(
        config: ExtensionConfig(id: id, name: name, version: '1', type: 'book'),
        script: '',
        enabled: true,
      ),
  ];

  @override
  Future<List<ExtensionItem>> search(
    InstalledExtension ext,
    String key,
    int page, {
    String? sourceId,
  }) async {
    calls.add(ext.config.id);
    return [
      ExtensionItem(
        id: '${ext.config.id}-1',
        title: '$key·${ext.config.name}版',
        author: '作者',
      ),
    ];
  }
}

void main() {
  late AppDatabase db;
  late LibraryRepository repo;
  late LibraryController controller;
  late _FakeStore store;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db);
    controller = LibraryController(
      repository: repo,
      importService: ImportService(repo),
    );
    store = _FakeStore(repo);
  });
  tearDown(() async {
    controller.dispose();
    await db.close();
  });

  Widget wrap(Widget child) => MultiProvider(
    providers: [
      ChangeNotifierProvider<LibraryController>.value(value: controller),
      Provider<ExtensionStore>.value(value: store),
    ],
    child: RepaintBoundary(
      key: const ValueKey('shot'),
      child: MaterialApp(theme: MoliTheme.light(), home: child),
    ),
  );

  Future<void> pumpSearch(WidgetTester tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(wrap(const ShelfSearchScreen()));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> leaveAndReenter(WidgetTester tester) async {
    await tester.pumpWidget(wrap(const SizedBox()));
    await tester.pump(const Duration(milliseconds: 100));
    await pumpSearch(tester);
  }

  Future<void> openScope(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey('shelf-search-scope')));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('搜索范围'), findsOneWidget);
  }

  bool checked(WidgetTester tester, String key) => tester
      .widget<Checkbox>(
        find.descendant(
          of: find.byKey(ValueKey(key)),
          matching: find.byType(Checkbox),
        ),
      )
      .value!;

  testWidgets('只选甲源：确认落盘，退出重进仍是甲源且只搜甲源', (tester) async {
    await pumpSearch(tester);
    expect(find.text('全部'), findsOneWidget);

    await openScope(tester);
    await tester.tap(find.byKey(const ValueKey('shelf-search-scope-shelf')));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.byKey(const ValueKey('shelf-search-scope-ext-b')));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.byKey(const ValueKey('shelf-search-scope-confirm')));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('甲源'), findsOneWidget);

    // 已落盘：书架关、扩展明确子集 [a]（不是 null 全部）。
    final raw = await tester.runAsync(() => repo.getSetting(_scopeKey));
    expect(jsonDecode(raw!), {
      'shelf': false,
      'extensionIds': ['a'],
    });

    await leaveAndReenter(tester);
    expect(find.text('全部'), findsNothing);
    expect(find.text('甲源'), findsOneWidget);

    await openScope(tester);
    expect(checked(tester, 'shelf-search-scope-all'), isFalse);
    expect(checked(tester, 'shelf-search-scope-shelf'), isFalse);
    expect(checked(tester, 'shelf-search-scope-ext-a'), isTrue);
    expect(checked(tester, 'shelf-search-scope-ext-b'), isFalse);
    await tester.pump(const Duration(milliseconds: 400));
    await _shot(tester, 'batch138-search-scope-remembered.png');
    await tester.tap(find.byKey(const ValueKey('shelf-search-scope-confirm')));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    // 重进后实际搜索也只调甲源。
    await tester.enterText(find.byType(TextField), '斗破');
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.search);
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(store.calls, ['a']);
    expect(find.text('斗破·甲源版'), findsOneWidget);
    expect(find.text('斗破·乙源版'), findsNothing);
  });

  testWidgets('只书架与全部扩展两种选择都原样恢复', (tester) async {
    await tester.runAsync(
      () => repo.setSetting(
        _scopeKey,
        jsonEncode({'shelf': true, 'extensionIds': <String>[]}),
      ),
    );
    await pumpSearch(tester);
    expect(find.text('书架'), findsOneWidget);
    await openScope(tester);
    expect(checked(tester, 'shelf-search-scope-shelf'), isTrue);
    expect(checked(tester, 'shelf-search-scope-ext-a'), isFalse);
    expect(checked(tester, 'shelf-search-scope-ext-b'), isFalse);
    // 关闭抽屉（点遮罩上方）。
    await tester.tapAt(const Offset(206, 80));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    // extensionIds=null：不含书架、全部扩展（新装扩展也纳入）。
    await tester.runAsync(
      () => repo.setSetting(
        _scopeKey,
        jsonEncode({'shelf': false, 'extensionIds': null}),
      ),
    );
    await leaveAndReenter(tester);
    expect(find.text('全部'), findsNothing);
    await openScope(tester);
    expect(checked(tester, 'shelf-search-scope-all'), isFalse);
    expect(checked(tester, 'shelf-search-scope-shelf'), isFalse);
    expect(checked(tester, 'shelf-search-scope-ext-a'), isTrue);
    expect(checked(tester, 'shelf-search-scope-ext-b'), isTrue);
  });

  testWidgets('损坏或空选的持久化数据回退全部，不堵搜索', (tester) async {
    await tester.runAsync(() => repo.setSetting(_scopeKey, '不是JSON'));
    await pumpSearch(tester);
    expect(find.text('全部'), findsOneWidget);

    await tester.runAsync(
      () => repo.setSetting(
        _scopeKey,
        jsonEncode({'shelf': false, 'extensionIds': <String>[]}),
      ),
    );
    await leaveAndReenter(tester);
    expect(find.text('全部'), findsOneWidget);
  });
}

Future<void> _shot(WidgetTester tester, String name) async {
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
