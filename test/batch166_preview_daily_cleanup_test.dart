// batch166：每天清理一次不在宝藏的缓存和进度。
// 防误判硬口径：只清 format='extension' 且标记 ext_shelf
// 明确 '0' 且 ext_book 元数据 onShelf 明确 false 的预览
// 记录；宝藏内、本地书、旧数据无标记/无字段、元数据
// 缺失/冲突一律不动。冷启动后台触发，每天最多一次。
import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';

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

  Future<void> seed(
    String id, {
    String format = 'extension',
    String? marker,
    Map<String, dynamic>? meta,
    bool withCacheAndProgress = false,
  }) async {
    await db
        .into(db.books)
        .insert(
          BooksCompanion.insert(
            id: id,
            title: '书-$id',
            format: format,
            fileName: '$id.bin',
            addedAt: 1000,
          ),
        );
    if (marker != null) {
      await repo.setSetting(ExtensionStore.shelfMarkerKey(id), marker);
    }
    if (meta != null) {
      await repo.setSetting(ExtensionStore.bookMetaKey(id), jsonEncode(meta));
    }
    if (withCacheAndProgress) {
      await db
          .into(db.chapters)
          .insert(
            ChaptersCompanion.insert(
              bookId: id,
              idx: 0,
              title: '第一章',
              blocksJson: '[{"text":"缓存正文"}]',
              wordCount: const Value(4),
            ),
          );
      await repo.saveProgress(
        bookId: id,
        chapterIndex: 0,
        blockIndex: 0,
        charOffset: 0,
        percent: 0.5,
        finished: false,
      );
    }
  }

  test('只清双确认预览，宝藏/本地/旧数据/冲突全不动，每天一次', () async {
    // 明确预览：标记 0 + onShelf=false，带缓存与进度 → 清。
    await seed(
      'ext:a:preview',
      marker: '0',
      meta: {'onShelf': false},
      withCacheAndProgress: true,
    );
    // 宝藏内：标记 1 + onShelf=true → 不动。
    await seed(
      'ext:a:treasure',
      marker: '1',
      meta: {'onShelf': true},
      withCacheAndProgress: true,
    );
    // 本地书：即使标记/元数据像预览 → 不动。
    await seed(
      'local-1',
      format: 'txt',
      marker: '0',
      meta: {'onShelf': false},
      withCacheAndProgress: true,
    );
    // 旧数据无标记、元数据无 onShelf 字段 → 按宝藏不清。
    await seed('ext:a:legacy', meta: {'extensionId': 'a'});
    // 标记 0 但元数据无 onShelf 字段 → 不清。
    await seed('ext:a:legacy2', marker: '0', meta: {'extensionId': 'a'});
    // 标记 0 但元数据缺失 → 不清。
    await seed('ext:a:nometa', marker: '0');
    // 标记 1 与元数据 false 冲突 → 按宝藏不清。
    await seed('ext:a:conflict', marker: '1', meta: {'onShelf': false});
    // 元数据 false 但无标记（未回填）→ 本轮不清。
    await seed('ext:a:nomarker', meta: {'onShelf': false});

    final day1 = DateTime(2026, 12, 31, 23, 30);
    expect(await store.cleanupPreviewCacheDaily(now: day1), 1);

    // 预览整本清掉：书/章节缓存/进度/元数据/标记全没。
    expect(await repo.getBook('ext:a:preview'), isNull);
    expect(await repo.getProgress('ext:a:preview'), isNull);
    expect(
      await repo.getSetting(ExtensionStore.bookMetaKey('ext:a:preview')),
      isNull,
    );
    expect(
      await repo.getSetting(ExtensionStore.shelfMarkerKey('ext:a:preview')),
      isNull,
    );
    final previewChapters = await (db.select(
      db.chapters,
    )..where((t) => t.bookId.equals('ext:a:preview'))).get();
    expect(previewChapters, isEmpty);

    // 其余全部保留，宝藏进度与缓存原样。
    for (final id in [
      'ext:a:treasure',
      'local-1',
      'ext:a:legacy',
      'ext:a:legacy2',
      'ext:a:nometa',
      'ext:a:conflict',
      'ext:a:nomarker',
    ]) {
      expect(await repo.getBook(id), isNotNull, reason: id);
    }
    expect(await repo.getProgress('ext:a:treasure'), isNotNull);
    expect(await repo.getProgress('local-1'), isNotNull);

    // 同一天再跑：不重复清理，新出现的预览也留到明天。
    await seed('ext:a:preview2', marker: '0', meta: {'onShelf': false});
    expect(await store.cleanupPreviewCacheDaily(now: day1), 0);
    expect(await repo.getBook('ext:a:preview2'), isNotNull);

    // 第二天：清理新预览，宝藏仍不动。
    final day2 = DateTime(2027, 1, 1, 0, 5);
    expect(await store.cleanupPreviewCacheDaily(now: day2), 1);
    expect(await repo.getBook('ext:a:preview2'), isNull);
    expect(await repo.getBook('ext:a:treasure'), isNotNull);
    expect(await repo.getProgress('ext:a:treasure'), isNotNull);
  });
}
