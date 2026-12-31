// batch140：宝藏详情与直接进阅读器后台自动刷新目录。
// 此前只有从扩展搜索/发现进详情会自动拉目录；从宝藏进
// 详情、点书直接进阅读器都不拉，追更的新章要手动点
// 「刷新详情与目录」才出。修复：两入口触发后台刷新，
// 缓存目录先行不挡打开，拉到新目录落库并广播，已打开
// 的详情/容器原位换上；同书去重+60 秒冷却，失败/空
// 目录保留旧目录不报错，刷新期间书被移除不复活。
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
import 'package:moli_reader/features/library/book_detail_screen.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/features/reader/comic_reader_screen.dart';
import 'package:moli_reader/features/reader/reader_screen.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:provider/provider.dart';

String _script(int chapters, {bool fail = false, int delayMs = 0}) {
  final list = [
    for (var i = 1; i <= chapters; i++) '{ id: "c$i", title: "第$i章" }',
  ].join(', ');
  return '''
var config = { id: "com.demo.tocrefresh", name: "追更书城",
  version: "1", type: "book",
  categories: [{ id: "hot", title: "热门" }] };
async function search(k, p) { return explore("", {}, p); }
async function explore(c, f, p) {
  return [{ id: "b1", title: "追更书", author: "作者", latest: "第${chapters}章" }];
}
async function getDetail(item) {
  return { ...item, intro: "简介", latest: "第${chapters}章" };
}
async function getChapters(item) {
  ${delayMs > 0 ? 'await new Promise(r => setTimeout(r, $delayMs));' : ''}
  ${fail ? 'throw new Error("源站抽风");' : 'return [$list];'}
}
async function getContent(c, i) { return "正文内容，慢慢读。"; }
''';
}

const _item = ExtensionItem(id: 'b1', title: '追更书', author: '作者');
const _bookId = 'ext:com.demo.tocrefresh:b1';

void main() {
  late AppDatabase db;
  late LibraryRepository repo;
  late ExtensionStore store;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db);
    store = ExtensionStore(repo);
  });
  tearDown(() => db.close());

  /// 以 [chapters] 章入架，再把脚本换成源站已更新到
  /// [updated] 章的版本，并清冷却模拟隔了一段时间重进。
  Future<void> seedShelf(int chapters, int updated) async {
    await store.importScript(_script(chapters));
    final ext = (await store.list()).single;
    final detail = await store.getDetail(ext, _item);
    await store.addToShelf(ext, detail, await store.getChapters(ext, detail));
    await store.importScript(_script(updated));
    store.debugClearTocRefreshState();
  }

  test('后台刷新拉到新章落库广播，进度保留，冷却内不重复拉', () async {
    await seedShelf(2, 3);
    await repo.saveProgress(
      bookId: _bookId,
      chapterIndex: 1,
      blockIndex: 0,
      charOffset: 0,
      percent: 0.5,
      finished: false,
    );
    final ok = await store.refreshBookTocInBackground(_bookId);
    expect(ok, isTrue);
    final metas = await repo.getChapterMetas(_bookId);
    expect(metas.length, 3);
    expect(metas.last.title, '第3章');
    expect(store.tocUpdates.value?.bookId, _bookId);
    expect(store.tocUpdates.value?.chapterCount, 3);
    // 进度不被刷新冲掉。
    expect((await repo.getProgress(_bookId))?.chapterIndex, 1);
    // 仍在书架（ensurePreview 保持成员资格）。
    expect(await store.isOnShelf('com.demo.tocrefresh', 'b1'), isTrue);
    // 冷却内再触发不重复拉。
    final serial = store.tocUpdates.value!.serial;
    expect(await store.refreshBookTocInBackground(_bookId), isFalse);
    expect(store.tocUpdates.value!.serial, serial);
  });

  test('源站失败/目录为空保留旧目录不抛错，已删书不复活', () async {
    await seedShelf(2, 2);
    await store.importScript(_script(0, fail: true));
    store.debugClearTocRefreshState();
    expect(await store.refreshBookTocInBackground(_bookId), isFalse);
    expect((await repo.getChapterMetas(_bookId)).length, 2);

    await store.importScript(_script(0));
    store.debugClearTocRefreshState();
    expect(await store.refreshBookTocInBackground(_bookId), isFalse);
    expect((await repo.getChapterMetas(_bookId)).length, 2);

    await store.removeFromShelf('com.demo.tocrefresh', 'b1');
    store.debugClearTocRefreshState();
    expect(await store.refreshBookTocInBackground(_bookId), isFalse);
    expect(await repo.getBook(_bookId), isNull);
  });

  test('tocExtendsSession：追加可原位换，重构不硬换', () {
    ChapterMeta m(int i, String id, [String kind = 'chapter']) => ChapterMeta(
      index: i,
      title: '第${i + 1}章',
      wordCount: 0,
      locator: id,
      kind: kind,
    );
    final session = [m(0, 'c1'), m(1, 'c2')];
    expect(
      ExtensionStore.tocExtendsSession(session, [...session, m(2, 'c3')]),
      isTrue,
    );
    expect(ExtensionStore.tocExtendsSession(session, session), isTrue);
    // 删章/换序/换 locator：会话内不硬换。
    expect(ExtensionStore.tocExtendsSession(session, [m(0, 'c1')]), isFalse);
    expect(
      ExtensionStore.tocExtendsSession(session, [m(0, 'c2'), m(1, 'c1')]),
      isFalse,
    );
    expect(ExtensionStore.tocExtendsSession(const [], session), isFalse);
  });

  testWidgets('宝藏详情打开自动刷新，章数原位更新不重进', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final controller = LibraryController(
      repository: repo,
      importService: ImportService(repo),
    );
    addTearDown(controller.dispose);
    await tester.runAsync(() async {
      await seedShelf(2, 3);
      await controller.reload();
    });
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<ExtensionStore>.value(value: store),
          ChangeNotifierProvider<LibraryController>.value(value: controller),
        ],
        child: MaterialApp(
          theme: MoliTheme.light(),
          builder: (context, navigator) =>
              RepaintBoundary(key: const ValueKey('shot'), child: navigator),
          home: BookDetailScreen(bookId: _bookId, onRead: (_) {}),
        ),
      ),
    );
    var done = false;
    for (var i = 0; i < 40 && !done; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 150)),
      );
      await tester.pump(const Duration(milliseconds: 80));
      done = find.textContaining('共 3 章').evaluate().isNotEmpty;
    }
    expect(done, isTrue, reason: '详情章数应后台刷新为 3 章');
    expect(find.textContaining('刷新失败'), findsNothing);
    expect(tester.takeException(), isNull);
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      const outDir = '/home/hatch/workspace/your_files/screenshots';
      Directory(outDir).createSync(recursive: true);
      File('$outDir/batch140-treasure-detail-toc-refresh.png')
          .writeAsBytesSync(bytes!.buffer.asUint8List());
    });
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
  });

  testWidgets('直接进阅读器缓存先行，后台刷到新章落库', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    late Book book;
    await tester.runAsync(() async {
      await store.importScript(_script(2));
      final ext = (await store.list()).single;
      final detail = await store.getDetail(ext, _item);
      await store.addToShelf(ext, detail, await store.getChapters(ext, detail));
      // 源站已更新到 3 章且目录接口慢：打开不应等它。
      await store.importScript(_script(3, delayMs: 600));
      store.debugClearTocRefreshState();
      book = (await repo.getBook(_bookId))!;
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: ReaderContainer(book: book, repository: repo),
      ),
    );
    // 阅读器先打开（缓存目录 2 章），不等目录刷新。
    var reading = false;
    for (var i = 0; i < 20 && !reading; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump(const Duration(milliseconds: 80));
      reading = find.byType(ReaderScreen).evaluate().isNotEmpty;
    }
    expect(reading, isTrue, reason: '阅读器应先打开');
    final cachedCount = await tester.runAsync(
      () async => (await repo.getChapterMetas(_bookId)).length,
    );
    expect(cachedCount, 2, reason: '打开时仍是缓存目录，刷新在后台');
    // 后台刷新完成后新章落库，阅读不被打断。
    var refreshed = false;
    for (var i = 0; i < 80 && !refreshed; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 150)),
      );
      await tester.pump(const Duration(milliseconds: 80));
      refreshed =
          await tester.runAsync(
            () async => (await repo.getChapterMetas(_bookId)).length == 3,
          ) ??
          false;
    }
    expect(refreshed, isTrue, reason: '新章应后台落库');
    expect(find.byType(ReaderScreen), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
  });
}
