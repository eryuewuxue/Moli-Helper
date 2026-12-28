import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';

String _script(String id, String host) =>
    '''
var config = { id: "$id", name: "$id", version: "1.0.0",
  type: "book", permissions: ["network", "storage"] };
async function search(key, page) {
  await moli.http.setCookie("https://$host/", "sid=$id");
  localStorage.setItem("keep", "$id");
  return [{ id: "1", title: "测试书" }];
}
async function getDetail(item) {
  var c = await moli.http.getCookie("https://$host/");
  return { id: "1", title: c || "(empty)" };
}
async function getChapters(item) { return [{ id: "c1", title: "第1章" }]; }
async function getContent(chapter, item) { return "正文"; }
''';

void main() {
  late AppDatabase db;
  late LibraryRepository repo;
  late ExtensionStore store;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db);
    store = ExtensionStore(repo);
  });
  tearDown(() async => db.close());

  Future<Map<String, dynamic>> storageOf(String id) async {
    final raw = await repo.getSetting('ext_storage:$id');
    if (raw == null || raw.isEmpty) return {};
    return (jsonDecode(raw) as Map).cast<String, dynamic>();
  }

  test('清除 Cookie 只清单源：清 A 不影响 B，localStorage 保留', () async {
    final a = await store.importScript(_script('com.test.a', 'a.example.com'));
    final b = await store.importScript(_script('com.test.b', 'b.example.com'));
    await store.search(a, 'x', 1);
    await store.search(b, 'x', 1);
    expect((await storageOf('com.test.a'))['__cookies'], isNotNull);
    expect((await storageOf('com.test.b'))['__cookies'], isNotNull);

    final cleared = await store.clearCookies('com.test.a');

    expect(cleared, 1);
    final aStorage = await storageOf('com.test.a');
    expect(aStorage.containsKey('__cookies'), isFalse, reason: 'A 的 jar 已清');
    expect(
      (aStorage['__localStorage'] as Map?)?['keep'],
      'com.test.a',
      reason: 'A 的 localStorage 不受影响',
    );
    final bStorage = await storageOf('com.test.b');
    expect(
      (bStorage['__cookies'] as Map?)?.values.join(),
      contains('sid=com.test.b'),
      reason: 'B 的 Cookie 原样保留',
    );
    // 运行时内存缓存同步清除：再读 A 的 cookie 为空。
    final detail = await store.getDetail(
      a,
      (await store.search(a, 'y', 1)).first,
    );
    // search 会重新 setCookie，故此处应能读到新值，证明清除后可重建。
    expect(detail.title, contains('sid=com.test.a'));
  });

  test('运行时已创建时清除后 getCookie 为空；无 Cookie 时返回 0', () async {
    final a = await store.importScript(_script('com.test.a', 'a.example.com'));
    final items = await store.search(a, 'x', 1);
    expect((await store.getDetail(a, items.first)).title, contains('sid='));

    expect(await store.clearCookies('com.test.a'), 1);
    expect((await store.getDetail(a, items.first)).title, '(empty)');
    expect(await store.clearCookies('com.test.a'), 0);
    expect(await store.clearCookies('com.test.nonexistent'), 0);
  });

  test('运行时未创建时直接清持久化存储', () async {
    await repo.setSetting(
      'ext_storage:com.test.cold',
      jsonEncode({
        '__cookies': {'c.example.com': 'sid=cold', 'd.example.com': 'x=1'},
        '__localStorage': {'keep': 'v'},
      }),
    );
    expect(await store.clearCookies('com.test.cold'), 2);
    final storage = await storageOf('com.test.cold');
    expect(storage.containsKey('__cookies'), isFalse);
    expect((storage['__localStorage'] as Map?)?['keep'], 'v');
  });
}
