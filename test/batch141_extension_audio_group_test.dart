// batch141：扩展分组补「音频」，默认顺序与我的宝藏一致
// （全部/小说/漫画/音频/视频），扩展独有的聚合排在固定
// 分类最后、自建分组之前。旧存量行（无音频、聚合第二）
// 一次迁移到新默认顺序，自建相对顺序与隐藏状态保留；
// 迁移落盘后用户拖动顺序照常尊重。点音频只显音频扩展，
// 聚合扩展不重复进音频组。
import 'dart:convert';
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

String _script(String id, String name, String type) =>
    '''
var config = { id: "$id", name: "$name", version: "1.0.0", type: "$type"
  ${type == 'aggregate' ? ', sources: [{id:"s1",name:"子源一"},{id:"s2",name:"子源二"}]' : ''} };
async function search(key, page) { return []; }
async function explore(categoryId, filters, page) { return []; }
async function getDetail(item) { return item; }
async function getChapters(item) { return []; }
async function getContent(chapter, item) { return ""; }
''';

void main() {
  late AppDatabase db;
  late LibraryRepository repo;
  late ExtensionStore store;
  late LibraryController controller;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db);
    store = ExtensionStore(repo);
    controller = LibraryController(
      repository: repo,
      importService: ImportService(repo),
    );
  });
  tearDown(() async {
    controller.dispose();
    await db.close();
  });

  Future<void> shot(WidgetTester tester, String name) async {
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot141')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await Directory(_outDir).create(recursive: true);
      await File('$_outDir/$name').writeAsBytes(bytes!.buffer.asUint8List());
    });
  }

  test('默认顺序同宝藏，旧存量行一次迁移', () async {
    expect(ExtensionStore.fixedGroupKeys, [
      'fixed:all',
      'fixed:book',
      'fixed:comic',
      'fixed:audio',
      'fixed:video',
      'fixed:aggregate',
    ]);
    // 全新安装：固定分类按新默认顺序，自建排后面。
    final fresh = await store.createGroup('最爱');
    expect((await store.groupRow()).$1, [
      ...ExtensionStore.fixedGroupKeys,
      'custom:${fresh!.id}',
    ]);

    // 旧存量（独立库模拟重启后首读）：无音频、聚合第二、
    // 自建夹在中间、视频被隐藏。迁移后音频进漫画与视频
    // 之间、聚合落到视频后，自建相对顺序与隐藏保留。
    final db2 = AppDatabase(NativeDatabase.memory());
    addTearDown(db2.close);
    final repo2 = LibraryRepository(db2);
    await repo2.setSetting(
      ExtensionStore.groupsSettingKey,
      jsonEncode([
        {'id': 'g1', 'name': '最爱'},
        {'id': 'g2', 'name': '稍后看'},
      ]),
    );
    await repo2.setSetting(
      ExtensionStore.groupRowSettingKey,
      jsonEncode({
        'order': [
          'fixed:all',
          'fixed:aggregate',
          'fixed:book',
          'custom:g1',
          'fixed:comic',
          'fixed:video',
          'custom:g2',
        ],
        'hidden': ['fixed:video'],
      }),
    );
    final store2 = ExtensionStore(repo2);
    final migrated = await store2.groupRow();
    expect(migrated.$1, [
      'fixed:all',
      'fixed:book',
      'custom:g1',
      'fixed:comic',
      'fixed:audio',
      'fixed:video',
      'fixed:aggregate',
      'custom:g2',
    ]);
    expect(migrated.$2, {'fixed:video'});

    // 迁移落盘后（音频已在行里）拖动顺序照常尊重，不再重排。
    await store2.reorderGroupRow(0, 3);
    final dragged = await store2.groupRow();
    expect(dragged.$1.first, 'fixed:book');
    expect(dragged.$1[3], 'fixed:all');
  });

  testWidgets('扩展页分组行含音频同宝藏顺序，点音频只显音频', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      await store.importScript(_script('a.book', '小说扩展', 'book'));
      await store.importScript(_script('a.comic', '漫画扩展', 'comic'));
      await store.importScript(_script('a.audio', '音频扩展', 'audio'));
      await store.importScript(_script('a.video', '视频扩展', 'video'));
      await store.importScript(_script('a.agg', '聚合扩展', 'aggregate'));
    });
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<LibraryController>.value(value: controller),
          Provider<ExtensionStore>.value(value: store),
        ],
        child: MaterialApp(
          theme: MoliTheme.light(),
          builder: (context, navigator) =>
              RepaintBoundary(key: const ValueKey('shot141'), child: navigator),
          home: const ExtensionDiscoverPage(),
        ),
      ),
    );
    for (var i = 0; i < 40; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      if (find.text('音频扩展').evaluate().isNotEmpty) break;
    }
    expect(find.text('音频扩展'), findsOneWidget);

    // 六个固定分类同行、从左到右顺序同宝藏+聚合最后。
    final centers = [
      for (final group in [
        'all',
        'book',
        'comic',
        'audio',
        'video',
        'aggregate',
      ])
        tester.getCenter(find.byKey(ValueKey('extension-group-$group'))),
    ];
    for (var i = 1; i < centers.length; i++) {
      expect(centers[i].dx, greaterThan(centers[i - 1].dx));
      expect(centers[i].dy, centers.first.dy);
    }
    for (final label in ['全部 5', '小说 1', '漫画 1', '音频 1', '视频 1', '聚合 1']) {
      expect(find.text(label), findsOneWidget, reason: label);
    }
    await shot(tester, 'batch141-extension-audio-group.png');

    // 点音频只显音频扩展，聚合不重复进来。
    await tester.ensureVisible(
      find.byKey(const ValueKey('extension-group-audio')),
    );
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(find.byKey(const ValueKey('extension-group-audio')));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('音频扩展'), findsOneWidget);
    expect(find.text('小说扩展'), findsNothing);
    expect(find.text('聚合扩展'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
