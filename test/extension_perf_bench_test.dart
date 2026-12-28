import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';

const _script = '''
var config = { id: "com.test.perf", name: "性能测试", version: "1.0.0",
  type: "book", permissions: ["network", "storage"] };
async function search(key, page) { return [{ id: "1", title: "测试书" }]; }
async function getChapters(item) { return [{ id: "c1", title: "第1章" }]; }
async function getContent(chapter, item) { return "正文内容"; }
''';

Future<int> _timeMs(Future<void> Function() fn) async {
  final sw = Stopwatch()..start();
  await fn();
  return sw.elapsedMilliseconds;
}

void main() {
  test('扩展书打开/返回路径耗时基准（3000 章 × 5 本）', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = LibraryRepository(db);
    final store = ExtensionStore(repo);
    final ext = await store.importScript(_script);
    final chapters = [
      for (var i = 0; i < 3000; i++)
        ExtensionChapter(
          id: 'c$i',
          title: '第${i + 1}章 章节标题占位文本',
          extra: {'url': 'https://example.com/book/1/$i'},
        ),
    ];
    for (var b = 0; b < 5; b++) {
      await store.addToShelf(
        ext,
        ExtensionItem(id: '$b', title: '书$b', author: '作者'),
        chapters,
      );
    }
    final meta = await repo.getSetting(
      ExtensionStore.bookMetaKey('ext:com.test.perf:0'),
    );
    // ignore: avoid_print
    print('ext_book meta bytes: ${meta?.length}');

    // 打开阅读器：目录未变时 ensurePreviewBook（现实现全量重写）。
    Future<int> firstRowId() async {
      final row = await db
          .customSelect(
            "SELECT rowid AS r FROM chapters WHERE book_id = "
            "'ext:com.test.perf:0' AND idx = 0",
          )
          .getSingle();
      return row.read<int>('r');
    }

    final rowIdBefore = await firstRowId();
    var reopenMs = 1 << 30;
    for (var i = 0; i < 3; i++) {
      final ms = await _timeMs(() async {
        await store.ensurePreviewBook(
          ext,
          const ExtensionItem(id: '0', title: '书0', author: '作者'),
          chapters,
        );
      });
      if (ms < reopenMs) reopenMs = ms;
    }
    final rowIdAfter = await firstRowId();
    // ignore: avoid_print
    print('BENCH chapterRowId $rowIdBefore -> $rowIdAfter');
    expect(rowIdAfter, rowIdBefore, reason: '目录未变不得重写章节行');
    // 返回书架：controller.reload → listShelf。
    var listMs = 1 << 30;
    for (var i = 0; i < 5; i++) {
      final ms = await _timeMs(() async => repo.listShelf());
      if (ms < listMs) listMs = ms;
    }
    var shelfMs = 1 << 30;
    for (var i = 0; i < 5; i++) {
      final ms = await _timeMs(() async => store.isOnShelf(ext.config.id, '0'));
      if (ms < shelfMs) shelfMs = ms;
    }
    // ignore: avoid_print
    print(
      'BENCH reopenEnsureMs=$reopenMs listShelfMs=$listMs isOnShelfMs=$shelfMs',
    );
    final metasMs = await _timeMs(
      () async => repo.getChapterMetas('ext:com.test.perf:0'),
    );
    final emitMs = await _timeMs(
      () async => store.runtimeFor(ext).emit('shelf.add', {'item': {}}),
    );
    // ignore: avoid_print
    print('BENCH chapterMetasMs=$metasMs emitMs=$emitMs');
    expect(reopenMs, lessThan(5000));
    expect((await repo.listShelf()).length, 5);

    // 目录真变化时仍重写并更新指纹。
    final changed = [
      ...chapters,
      const ExtensionChapter(id: 'c3000', title: '第3001章'),
    ];
    await store.ensurePreviewBook(
      ext,
      const ExtensionItem(id: '0', title: '书0', author: '作者'),
      changed,
    );
    expect(await repo.chapterCount('ext:com.test.perf:0'), 3001);

    // 旧数据无小标记：listShelf 解码一次并回填，预览书仍隐藏。
    await repo.setSetting('ext_shelf:ext:com.test.perf:1', '');
    await db.customStatement(
      "DELETE FROM app_settings WHERE key = 'ext_shelf:ext:com.test.perf:1'",
    );
    expect((await repo.listShelf()).length, 5);
    expect(
      await repo.getSetting('ext_shelf:ext:com.test.perf:1'),
      '1',
      reason: '旧数据标记已回填',
    );
  });

  test('详情 build 取 buttons：首次同步加载大脚本 + 每 build 求值', () async {
    final fanqie = File(
      '${Platform.environment['HOME']}/workspace/your_files/extensions/fanqie.js',
    );
    if (!fanqie.existsSync()) {
      markTestSkipped('fanqie.js 不在云电脑');
      return;
    }
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = LibraryRepository(db);
    final store = ExtensionStore(repo);
    final ext = await store.importScript(await fanqie.readAsString());
    final runtime = store.runtimeFor(ext);
    final sw = Stopwatch()..start();
    final first = runtime.buttons;
    final firstMs = sw.elapsedMilliseconds;
    sw
      ..reset()
      ..start();
    for (var i = 0; i < 100; i++) {
      runtime.buttons;
    }
    final hundredMs = sw.elapsedMilliseconds;
    // ignore: avoid_print
    print(
      'BENCH buttonsFirstMs=$firstMs buttons100Ms=$hundredMs count=${first.length}',
    );
  });
}
