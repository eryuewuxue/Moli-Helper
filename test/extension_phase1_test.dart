import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/extensions/extension_runtime.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';

String _script(String base, {String id = 'com.test.books'}) =>
    '''
var config = {
  id: "$id", name: "测试扩展", version: "1.0.0", type: "book",
  permissions: ["network", "storage"],
  categories: [{ id: "hot", title: "热门" }],
  buttons: [{ id: "hi", place: "detail.actions", label: "招呼" }]
};
async function search(key, page) {
  const res = await moli.http.get("$base/search?q=" + encodeURIComponent(key));
  if (res.status !== 200) throw new Error("搜索 HTTP " + res.status);
  return res.json().books;
}
async function explore(categoryId, filters, page) {
  const res = await moli.http.get("$base/list?cat=" + categoryId);
  return res.json().books;
}
async function getDetail(item) {
  await moli.storage.set("lastDetail", item.id);
  return { ...item, intro: "详情简介", sections: [
    { title: "相关", items: [{ id: "2", title: "另一本" }] } ] };
}
async function getChapters(item) {
  return [
    { id: "c1", title: "第1章" },
    { id: "c2", title: "第2章", isVip: true }
  ];
}
async function getContent(chapter, item) {
  const seen = await moli.storage.get("lastDetail", "");
  return "正文-" + chapter.id + "-" + seen + "\\n\\n第二段 " + moli.crypto.md5("x");
}
moli.event.on("button.tap", async (ctx) => ({ toast: "点了 " + ctx.buttonId }));
''';

void main() {
  late HttpServer server;
  late String base;
  late AppDatabase db;
  late LibraryRepository repo;
  late ExtensionStore store;

  setUp(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = 'http://${server.address.host}:${server.port}';
    server.listen((req) async {
      req.response.headers.contentType = ContentType.json;
      req.response.write(
        jsonEncode({
          'books': [
            {
              'id': '1',
              'title': '测试书',
              'author': '作者甲',
              'kind': '玄幻',
              'latest': '第2章',
              'extra': {'slug': 'a'},
            },
            {'id': '', 'title': '坏条目'},
          ],
        }),
      );
      await req.response.close();
    });
    db = AppDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db);
    store = ExtensionStore(repo);
  });

  tearDown(() async {
    await server.close(force: true);
    await db.close();
  });

  test('导入提取 config 与函数表，缺失明确报错', () async {
    final ext = await store.importScript(_script(base));
    expect(ext.config.name, '测试扩展');
    expect(ext.config.categories.single.title, '热门');
    await expectLater(
      ExtensionRuntime.extractConfig('var x = 1;'),
      throwsA(isA<FormatException>()),
    );
    await expectLater(
      ExtensionRuntime.extractConfig('''
var config = {id:"a.b",name:"x",version:"1",type:"book"};
function search(k,p){return [];}
'''),
      throwsA(predicate((e) => '$e'.contains('getChapters'))),
    );
    // 导入阶段禁网络
    await expectLater(
      ExtensionRuntime.extractConfig('''
var config = {id:"a.b",name:"x",version:"1",type:"book"};
moli.http.get("https://example.com");
function search(k,p){return [];}
function getChapters(i){return [];}
function getContent(c,i){return "";}
'''),
      throwsA(isA<FormatException>()),
    );
  });

  test('五函数全链路 + 丢弃日志 + 按钮事件 + 入书架现取正文', () async {
    final logs = <String>[];
    store.onLog = (e) => logs.add(e.message);
    final ext = await store.importScript(_script(base));

    final found = await store.search(ext, '测试', 1);
    expect(found.length, 1);
    expect(found.single.title, '测试书');
    expect(logs.any((l) => l.contains('丢弃 1 条')), isTrue);

    final explored = await store.explore(ext, 'hot', {}, 1);
    expect(explored.single.id, '1');

    final detail = await store.getDetail(ext, found.single);
    expect(detail.intro, '详情简介');
    expect(detail.sections.single.items.single.title, '另一本');

    final chapters = await store.getChapters(ext, detail);
    expect(chapters.length, 2);
    expect(chapters.last.isVip, isTrue);

    final text = await store.getContent(ext, chapters.first, detail);
    expect(text, contains('正文-c1-1'));
    expect(text, contains('第二段'));

    final runtime = store.runtimeFor(ext);
    expect(runtime.buttons.single.id, 'hi');
    final result = await runtime.emit('button.tap', {'buttonId': 'hi'});
    expect((result as Map)['toast'], '点了 hi');

    final bookId = await store.addToShelf(ext, detail, chapters);
    expect(await store.isOnShelf(ext.config.id, detail.id), isTrue);
    final book = await repo.getBook(bookId);
    expect(book!.format, 'extension');
    final fetched = await store.fetchChapterText(bookId, 'c2');
    expect(fetched, contains('正文-c2-1'));

    // 阅读器路径：loadChapterContent 现取并缓存
    LibraryRepository.extensionChapterFetcher = store.fetchChapterText;
    final chapter = await repo.getChapter(bookId, 0);
    final loaded = await repo.loadChapterContent(book, chapter!);
    expect(loaded.blocks.first.text, contains('正文-c1-1'));
    final cached = await repo.getChapter(bookId, 0);
    expect(cached!.blocksJson, isNotEmpty);
  });

  test('storage 按扩展隔离，错误诊断不静默', () async {
    final a = await store.importScript(_script(base, id: 'com.test.a'));
    final b = await store.importScript(_script(base, id: 'com.test.b'));
    await store.getDetail(a, const ExtensionItem(id: '9', title: 'x'));
    final textB = await store.getContent(
      b,
      const ExtensionChapter(id: 'c1', title: 't'),
      const ExtensionItem(id: '9', title: 'x'),
    );
    expect(textB, contains('正文-c1-\n')); // b 没读到 a 的 storage

    final bad = await store.importScript('''
var config = {id:"com.test.bad",name:"坏扩展",version:"1",type:"book"};
async function search(k,p){ throw new Error("接口炸了 code=500"); }
async function getChapters(i){ return "不是数组"; }
async function getContent(c,i){ return ""; }
''');
    await expectLater(
      store.search(bad, 'x', 1),
      throwsA(predicate((e) => '$e'.contains('接口炸了'))),
    );
    await expectLater(
      store.getChapters(bad, const ExtensionItem(id: '1', title: 'x')),
      throwsA(predicate((e) => '$e'.contains('应返回数组'))),
    );
  });

  test('示例与七猫扩展可提取 config', () async {
    for (final path in [
      '/home/hatch/workspace/your_files/extensions/example-books.js',
      '/home/hatch/workspace/your_files/extensions/qimao.js',
    ]) {
      final script = await File(path).readAsString();
      final config = await ExtensionRuntime.extractConfig(script);
      expect(config.type, 'book', reason: path);
      expect(config.categories, isNotEmpty, reason: path);
    }
  });
}
