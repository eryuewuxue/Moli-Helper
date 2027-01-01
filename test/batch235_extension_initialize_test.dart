// Batch235: 「清除 Cookie」改为「初始化扩展」——清单个扩展/
// 扩展+全部运行状态（ext_storage 全量/登录输入/筛选值/聚合
// 子源选择/校验状态）+ dispose 运行时重置 JS 内存态；不删
// 本体/脚本/启停/分组/宝藏/进度，其它扩展不受影响；排队/
// 在途 storage 写回不复活已清状态。终端抽屉截图落
// your_files/screenshots/batch235-extension-init.png。
import 'dart:async';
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
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/features/extensions/extension_terminal_page.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

String _script(String id, String host, {bool aggregate = false}) =>
    '''
var config = { id: "$id", name: "$id", version: "1.0.0",
  type: "${aggregate ? 'aggregate' : 'book'}",
  ${aggregate ? 'sources: [{ id: "s1", name: "子源一", type: "book" }, { id: "s2", name: "子源二", type: "book" }],' : ''}
  permissions: ["network", "storage"] };
var mem = 0;
async function search(key, page) {
  mem++;
  await moli.http.setCookie("https://$host/", "sid=$id");
  localStorage.setItem("keep", "$id");
  await moli.storage.set("token", "$id");
  return [{ id: "1", title: "测试书" }];
}
async function getDetail(item) {
  var c = await moli.http.getCookie("https://$host/");
  var ls = localStorage.getItem("keep") || "";
  var tk = await moli.storage.get("token", "");
  return { id: "1", title: mem + "|" + c + "|" + ls + "|" + tk };
}
async function getChapters(item) { return [{ id: "c1", title: "第1章" }]; }
async function getContent(chapter, item) { return "正文"; }
''';

/// ext_storage 写可被闸门卡住的仓库：构造「落盘在途时初始化」
/// 的竞态，验证删除不会被晚到写回盖掉。
class _GatedRepository extends LibraryRepository {
  _GatedRepository(super.db);

  Completer<void>? gate;
  bool gateEntered = false;

  @override
  Future<void> setSetting(String key, String value) async {
    final g = gate;
    if (g != null && key.startsWith('ext_storage:')) {
      gateEntered = true;
      await g.future;
    }
    return super.setSetting(key, value);
  }
}

void main() {
  late AppDatabase db;
  late _GatedRepository repo;
  late ExtensionStore store;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repo = _GatedRepository(db);
    store = ExtensionStore(repo);
  });
  tearDown(() async => db.close());

  test('初始化只清单扩展全状态：本体/启停/分组/宝藏/进度与其它扩展保留', () async {
    final a = await store.importScript(
      _script('com.test.a', 'a.example.com', aggregate: true),
    );
    final b = await store.importScript(_script('com.test.b', 'b.example.com'));
    await store.search(a, 'x', 1);
    await store.search(b, 'x', 1);
    // A 的其余状态：登录输入/筛选值（两个分类）/子源选择/校验。
    await repo.setSetting(
      ExtensionStore.loginValuesKey('com.test.a'),
      jsonEncode({'user': '甲', 'pass': 'secret'}),
    );
    await store.saveFilterValues(a, 'hot', {'sort': 'new'});
    await store.saveFilterValues(a, 'rank', {'sort': 'hot'});
    await store.setSelectedSource(a, 's2');
    await store.saveValidationResult(
      a,
      ExtensionValidationResult(
        ok: false,
        message: '失效',
        checkedAt: 1,
        scriptFingerprint: ExtensionStore.scriptFingerprint(a.script),
      ),
    );
    await store.saveValidationResult(
      b,
      ExtensionValidationResult(
        ok: true,
        message: '正常',
        checkedAt: 1,
        scriptFingerprint: ExtensionStore.scriptFingerprint(b.script),
      ),
    );
    // B 的同类状态（不应被误伤）。
    await repo.setSetting(
      ExtensionStore.loginValuesKey('com.test.b'),
      jsonEncode({'user': '乙'}),
    );
    await store.saveFilterValues(b, 'hot', {'sort': 'old'});
    // A 的分组/宝藏/进度（不应删）。
    final group = await store.createGroup('常用');
    await store.moveExtensionsToGroup(['com.test.a'], group!.id);
    final item = (await store.search(a, 'y', 1)).first;
    final chapters = await store.getChapters(a, item);
    final bookId = await store.addToShelf(a, item, chapters);
    await repo.saveProgress(
      bookId: bookId,
      chapterIndex: 0,
      blockIndex: 3,
      charOffset: 10,
      percent: 0.5,
      finished: false,
    );
    final beforeTitle = (await store.getDetail(a, item)).title;
    expect(
      beforeTitle,
      contains('|sid=com.test.a|com.test.a|com.test.a'),
      reason: '初始化前 Cookie/localStorage/moli 存储都在',
    );
    expect(
      int.parse(beforeTitle.split('|').first),
      greaterThan(0),
      reason: '初始化前 JS 内存态计数非零（聚合扇出次数不定）',
    );

    await store.initializeExtension('com.test.a');

    // 全状态已清。
    expect(await repo.getSetting('ext_storage:com.test.a'), isNull);
    expect(
      await repo.getSetting(ExtensionStore.loginValuesKey('com.test.a')),
      isNull,
    );
    expect(await store.savedFilterValues(a, 'hot'), isEmpty);
    expect(await store.savedFilterValues(a, 'rank'), isEmpty);
    expect(await store.selectedSource(a), '', reason: '子源选择回全部聚合');
    final validation = await store.validationResults([a, b]);
    expect(validation.containsKey('com.test.a'), isFalse);
    expect(validation['com.test.b']?.ok, isTrue, reason: 'B 校验标记保留');
    // JS 内存态重置 + 存储为空：新运行时从零跑。
    expect(
      (await store.getDetail(a, item)).title,
      '0|||',
      reason: 'mem 归零、Cookie/localStorage/moli 存储全空',
    );
    // 本体/脚本/启停/分组保留。
    final listed = await store.list();
    final aAfter = listed.firstWhere((e) => e.config.id == 'com.test.a');
    expect(aAfter.script, a.script);
    expect(aAfter.enabled, isTrue);
    expect((await store.extensionGroupIds())['com.test.a'], group.id);
    // 宝藏/进度保留。
    expect(await store.isOnShelf('com.test.a', item.id), isTrue);
    expect((await repo.getProgress(bookId))?.percent, 0.5);
    // B 全状态原样。
    final bStorage = (jsonDecode(
      (await repo.getSetting('ext_storage:com.test.b'))!,
    ) as Map).cast<String, dynamic>();
    expect(
      (bStorage['__cookies'] as Map).values.join(),
      contains('sid=com.test.b'),
    );
    expect((bStorage['__localStorage'] as Map)['keep'], 'com.test.b');
    expect(bStorage['token'], 'com.test.b');
    expect(
      await repo.getSetting(ExtensionStore.loginValuesKey('com.test.b')),
      contains('乙'),
    );
    expect(await store.savedFilterValues(b, 'hot'), {'sort': 'old'});
  });

  test('运行时未创建/扩展不存在时初始化不报错，冷状态照清', () async {
    await repo.setSetting(
      'ext_storage:com.test.cold',
      jsonEncode({
        '__cookies': {'c.example.com': 'sid=cold'},
        '__localStorage': {'keep': 'v'},
        'token': 't',
      }),
    );
    await repo.setSetting('ext_filters:com.test.cold:hot', '{"sort":"new"}');
    await store.initializeExtension('com.test.cold');
    expect(await repo.getSetting('ext_storage:com.test.cold'), isNull);
    expect(await repo.getSetting('ext_filters:com.test.cold:hot'), isNull);
    await store.initializeExtension('com.test.nonexistent');
  });

  test('筛选值清理不误伤 id 以「本 id:」开头的另一扩展', () async {
    final a = await store.importScript(_script('com.test.a', 'a.example.com'));
    final ab = await store.importScript(
      _script('com.test.a:sub', 'ab.example.com'),
    );
    await store.saveFilterValues(a, 'hot', {'sort': 'new'});
    await store.saveFilterValues(ab, 'hot', {'sort': 'old'});
    await store.initializeExtension('com.test.a');
    expect(await store.savedFilterValues(a, 'hot'), isEmpty);
    expect(await store.savedFilterValues(ab, 'hot'), {'sort': 'old'});
  });

  test('排队/在途 storage 落盘不复活已初始化状态', () async {
    final a = await store.importScript(_script('com.test.a', 'a.example.com'));
    // 预置旧状态，search 只写 localStorage（异步排队同步，
    // 整表落盘带上旧 Cookie/token）。
    await repo.setSetting(
      'ext_storage:com.test.a',
      jsonEncode({
        '__cookies': {'a.example.com': 'sid=old'},
        'token': 'old',
      }),
    );
    repo.gate = Completer<void>();
    // 直接调运行时 search 会被 setCookie 的落盘闸门卡住，
    // 故只触发 localStorage 排队同步的那条路径：用 getDetail
    // 前先 search 并等闸门被进入（落盘在途）。
    final searching = store.search(a, 'x', 1);
    searching.ignore();
    for (var i = 0; i < 200 && !repo.gateEntered; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(repo.gateEntered, isTrue, reason: 'storage 落盘已在途被闸门卡住');

    var initialized = false;
    final initializing = store.initializeExtension('com.test.a').then((_) {
      initialized = true;
    });
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(initialized, isFalse, reason: '初始化等在途落盘跑完才删库');

    repo.gate!.complete();
    repo.gate = null;
    await initializing;
    expect(initialized, isTrue);
    expect(
      await repo.getSetting('ext_storage:com.test.a'),
      isNull,
      reason: '晚到落盘先于删除完成，旧状态不复活',
    );
    // 排队中的 localStorage 同步晚到也不写回。
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(await repo.getSetting('ext_storage:com.test.a'), isNull);
  });

  testWidgets('batch235 截图：终端抽屉初始化扩展 + 确认框 + 完成提示', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late InstalledExtension ext;
    await tester.runAsync(() async {
      ext = await store.importScript(_script('com.test.a', 'a.example.com'));
      await repo.setSetting(
        'ext_storage:com.test.a',
        '{"__cookies":{"a.example.com":"sid=1"}}',
      );
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        builder: (context, navigator) =>
            RepaintBoundary(key: const ValueKey('shot'), child: navigator),
        home: ExtensionTerminalPage(extension: ext, store: store),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.byKey(const ValueKey('extension-terminal-more')));
    await tester.pumpAndSettle(const Duration(milliseconds: 50));
    expect(find.text('初始化扩展'), findsOneWidget);
    expect(find.text('清除 Cookie'), findsNothing);
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await Directory(_outDir).create(recursive: true);
      await File('$_outDir/batch235-extension-init.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });

    await tester.tap(find.text('初始化扩展'));
    await tester.pumpAndSettle(const Duration(milliseconds: 50));
    expect(find.textContaining('Cookie、本地存储'), findsOneWidget);
    expect(find.textContaining('全局'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '初始化'));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.runAsync(() async {
      // 初始化落库在真异步区完成。
      for (var i = 0; i < 100; i++) {
        if (await repo.getSetting('ext_storage:com.test.a') == null) break;
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('已初始化'), findsOneWidget);
    expect(
      await tester.runAsync(() => repo.getSetting('ext_storage:com.test.a')),
      isNull,
    );
  });
}
