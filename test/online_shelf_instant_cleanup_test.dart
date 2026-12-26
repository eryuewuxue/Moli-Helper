import 'dart:convert';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/data/reading_stats.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/features/reader/reader_screen.dart';
import 'package:moli_reader/features/sources/book_source.dart';
import 'package:moli_reader/features/sources/legado_engine.dart';
import 'package:moli_reader/features/sources/source_http.dart';
import 'package:moli_reader/features/sources/source_service.dart';
import 'package:moli_reader/import/import_service.dart';

/// 秒加入书架 + 移除书架时清理该书的全部缓存。
void main() {
  const sourceUrl = 'https://source.example.test';
  const bookUrl = 'https://source.example.test/book/1';
  const resolvedUrl = 'https://source.example.test/book/1?from=list';
  const otherUrl = 'https://source.example.test/book/2';

  late AppDatabase db;
  late LibraryRepository repo;
  late ImportService importService;
  late LibraryController controller;
  late SourceNetworkGuard originalGuard;
  final networkHosts = <String>[];

  BookSource source() => BookSource({
    'bookSourceName': '秒入架测试源',
    'bookSourceUrl': sourceUrl,
    'bookSourceType': 0,
    'enabled': true,
  });

  const seed = SourceBookItem(
    sourceUrl: sourceUrl,
    title: '秒入架之书',
    author: '测试作者',
    intro: '已经在搜索结果里看得到的简介。',
    bookUrl: bookUrl,
  );

  const info = SourceBookInfo(
    bookUrl: resolvedUrl,
    tocUrl: '$sourceUrl/toc/1',
    name: '秒入架之书',
    author: '测试作者',
    intro: '已经在搜索结果里看得到的简介。',
    kind: '玄幻',
    lastChapter: '第一章',
    wordCount: '12万字',
  );

  Future<void> seedToc(
    LibraryRepository target,
    String sourceUrl,
    String url,
    List<List<Object?>> rows,
  ) async {
    await target.db
        .into(target.db.appSettings)
        .insertOnConflictUpdate(
          AppSettingsCompanion(
            key: Value(SourceService.tocCacheKey(sourceUrl, url)),
            value: Value(jsonEncode(rows)),
          ),
        );
  }

  setUp(() async {
    networkHosts.clear();
    originalGuard = SourceHttp.networkGuard;
    SourceHttp.networkGuard = SourceNetworkGuard(
      resolver: (host) async {
        networkHosts.add(host);
        throw StateError('测试不允许联网：$host');
      },
      connector: (address, port) async {
        networkHosts.add('${address.address}:$port');
        throw StateError('测试不允许联网');
      },
    );
    db = AppDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db);
    importService = ImportService(repo);
    controller = LibraryController(
      repository: repo,
      importService: importService,
    );
  });

  tearDown(() async {
    SourceHttp.networkGuard = originalGuard;
    controller.dispose();
    await db.close();
  });

  test(
    'addToShelfInstant writes the shelf row at once from cached toc',
    () async {
      final src = source();
      await seedToc(repo, sourceUrl, bookUrl, [
        ['第一章', '$sourceUrl/read/1', '', 0],
        ['第二章', '$sourceUrl/read/2', '', 0],
      ]);
      final service = SourceService(repo);
      final result = await service.addToShelfInstant(src, seed, info: info);
      final id = onlineBookId(sourceUrl, bookUrl);
      expect(result.id, id);

      // Immediately usable: the shelf row and chapters exist before the
      // background completion even resolves.
      expect(await repo.getBook(id), isNotNull);
      final metas = await repo.getChapterMetas(id);
      expect(metas.map((m) => m.title).toList(), ['第一章', '第二章']);
      await result.completion;
      expect(networkHosts, isEmpty, reason: '缓存目录齐全时不应再联网');
      final meta = await service.metaFor(id);
      expect(meta?.bookUrl, bookUrl);
      expect(meta?.resolvedBookUrl, resolvedUrl);
      expect(meta?.chapterCount, 2);
      final saved = await repo.getBook(id);
      expect(saved?.title, '秒入架之书');
      expect(saved?.format, 'online');
      expect(saved?.sourcePath, bookUrl);
    },
  );

  test('addToShelfInstant rolls back when no chapters can be loaded', () async {
    final service = SourceService(repo);
    final result = await service.addToShelfInstant(source(), seed);
    final id = onlineBookId(sourceUrl, bookUrl);
    expect(await repo.getBook(id), isNotNull);
    await expectLater(result.completion, throwsA(anything));
    // The provisional row had no chapters and no TOC could be fetched; it
    // must not stay as a broken shelf entry.
    expect(await repo.getBook(id), isNull);
    expect((await repo.getChapterMetas(id)), isEmpty);
  });

  test('removing a book clears every cache row keyed by it', () async {
    final src = source();
    final service = SourceService.instanceFor(repo);
    final id = onlineBookId(sourceUrl, bookUrl);
    await seedToc(repo, sourceUrl, bookUrl, [
      ['第一章', '$sourceUrl/read/1', '', 0],
    ]);
    await service.addToShelf(src, seed, info: info);

    // Resolved-URL TOC cache + an unrelated book's cache from the same source.
    await seedToc(repo, sourceUrl, resolvedUrl, [
      ['第一章', '$sourceUrl/read/1', '', 0],
    ]);
    await seedToc(repo, sourceUrl, otherUrl, [
      ['别书第一章', '$sourceUrl/read/9', '', 0],
    ]);
    final tocKeys = [
      SourceService.tocCacheKey(sourceUrl, bookUrl),
      SourceService.tocCacheKey(sourceUrl, resolvedUrl),
      SourceService.tocCacheKey(sourceUrl, otherUrl),
    ];
    for (final key in tocKeys) {
      expect(await repo.getSetting(key), isNotNull, reason: key);
    }

    // Per-book settings and caches spread across app_settings.
    await repo.setSetting(statsBookSecondsKey(id), '3600');
    await repo.setSetting(statsBookSecondsKey('other-book'), '120');
    await repo.setSetting(ImportService.brokenBookSettingKey(id), '原书文件已不在设备上');
    await repo.setSetting(ImportService.brokenBookSettingKey('other-book'), '');
    final sigId =
        'layout-v12|table-fit-v1|$id|0|1|390.00x700.00|font|fingerprint';
    final sigOther =
        'layout-v12|table-fit-v1|other-book|0|1|390.00x700.00|font|fp';
    await repo.setSetting(
      'pagination_cache_v11',
      jsonEncode({
        sigId: [
          [
            {'t': '第一章'},
          ],
        ],
        sigOther: [
          [
            {'t': '别书'},
          ],
        ],
      }),
    );
    // Shelf group assignment persisted beside the shelf.
    await repo.setSetting(
      'shelf_groups_v1',
      jsonEncode([
        {'id': 'g1', 'name': '收藏'},
      ]),
    );
    await repo.setSetting('shelf_book_groups_v1', jsonEncode({id: 'g1'}));
    await repo.setSetting('shelf_pinned_ids_v1', jsonEncode([id]));
    await controller.reload();
    expect(controller.groupFor(id)?.id, 'g1');

    // Warm the in-memory TOC cache for this book before deleting it.
    final warm = await SourceService.instanceFor(repo)
        .cachedChapters(src, bookUrl);
    expect(warm, isNotNull);

    await controller.deleteBook(id);

    expect(await repo.getBook(id), isNull);
    expect(await repo.getChapterMetas(id), isEmpty);
    expect(await repo.getSetting(OnlineBookMeta.settingKey(id)), isNull);
    expect(await repo.getSetting(statsBookSecondsKey(id)), isNull);
    expect(
      await repo.getSetting(ImportService.brokenBookSettingKey(id)),
      isNull,
      reason: 'deleteBookSafely 重新写入的 broken 标记也要清掉',
    );
    // Other books keep their own caches.
    expect(await repo.getSetting(statsBookSecondsKey('other-book')), '120');
    expect(
      await repo.getSetting(ImportService.brokenBookSettingKey('other-book')),
      '',
    );
    expect(await repo.getSetting(tocKeys[2]), isNotNull);
    // This book's TOC caches are gone (both click-through and resolved URL).
    expect(await repo.getSetting(tocKeys[0]), isNull);
    expect(await repo.getSetting(tocKeys[1]), isNull);

    final pagination = await repo.getSetting('pagination_cache_v11');
    expect(pagination, isNotNull);
    final decoded = jsonDecode(pagination!) as Map;
    expect(decoded.containsKey(sigId), isFalse);
    expect(decoded.containsKey(sigOther), isTrue);

    expect(controller.groupFor(id), isNull);
    expect(controller.isPinned(id), isFalse);
    var assignmentsRaw = await repo.getSetting('shelf_book_groups_v1');
    for (var i = 0; i < 20; i++) {
      if (!(assignmentsRaw ?? '').contains(id)) break;
      await Future<void>.delayed(const Duration(milliseconds: 10));
      assignmentsRaw = await repo.getSetting('shelf_book_groups_v1');
    }
    expect(assignmentsRaw ?? '', isNot(contains(id)));

    // The in-memory TOC cache was dropped too: a stale copy must not be
    // served after the row was cached again under the same key.
    await seedToc(repo, sourceUrl, bookUrl, [
      ['新第一章', '$sourceUrl/read/1', '', 0],
    ]);
    final fresh = await SourceService.instanceFor(repo)
        .cachedChapters(src, bookUrl);
    expect(fresh?.map((c) => c.title).toList(), ['新第一章']);

    // Clearing reader-side caches is safe to call directly as well.
    ReaderScreen.clearBookCaches(id);
  });
}
