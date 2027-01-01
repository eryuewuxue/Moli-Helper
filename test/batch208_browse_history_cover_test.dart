// batch208：浏览记录入口移工具图标左边；封面支持动态图与
// 扩展+加密封面；详情有封面浏览列表没有的补回。
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/browse_history.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_cover_image.dart';
import 'package:moli_reader/features/extensions/extension_crypto.dart';
import 'package:moli_reader/features/extensions/extension_screens.dart'
    show OnlineMediaImportPage, plusBridgeSave, shrinkPlusPageImageBytes;
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/features/library/browse_history_screen.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/features/library/library_screen.dart';
import 'package:moli_reader/features/library/liquid_glass_settings.dart';
import 'package:moli_reader/features/library/settings_screen.dart';
import 'package:moli_reader/features/library/stats_screen.dart';
import 'package:moli_reader/features/library/shelf_tools.dart';
import 'package:moli_reader/import/import_service.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';
const _key = '0123456789abcdef';
const _iv = 'abcdef0123456789';
final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAFgAAAB4CAIAAAD5W6JVAAAAsUlEQVR4nO3QQQ0AIBDAMOScfxXIAgV82aPJBCxde0a39f0gEggQIECAAAECBAgQIECAAAECBAgQIBKBAAECBAgQIECAAAECBAgQIECAAAEiEQgQIECAAAECBAgQIECAAAECBAgQIBKBAAECBAgQIECAAAECBAgQIECAAAEiEQgQIECAAAECBAgQIECAAAECBAgQIBKBAAECBAgQIECAAAECBAgQIECAAAEiEQgQIECAAAECBAgQIECAAAECBAgQIBKBAAECBAgQIEC8OshXIKSK7RGiAAAAAElFTkSuQmCC',
);
final _gif = base64Decode(
  'R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7',
);

Future<void> _shot(WidgetTester tester, String key, String file) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(ValueKey(key)),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    await Directory(_outDir).create(recursive: true);
    await File('$_outDir/$file').writeAsBytes(bytes!.buffer.asUint8List());
  });
}

void main() {
  tearDown(() {
    ExtensionCoverImage.debugFetcher = null;
    ExtensionCoverImage.debugClearCache();
  });

  test('空封面不冲掉已有封面，解密声明往返，补封面落盘', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final store = BrowseHistoryStore(LibraryRepository(db));
    await store.record(
      BrowseHistoryEntry(
        key: 'ext:one:1',
        title: '甲',
        author: '作者',
        lastAt: 1000,
        coverUrl: 'https://img.x.com/a.jpg',
        coverDecrypt: {'scheme': 'aes-cbc', 'key': _key, 'iv': _iv},
        extensionId: 'one',
      ),
    );
    // 详情补全前列表条目无封面再记一次，不冲掉。
    await store.record(
      BrowseHistoryEntry(
        key: 'ext:one:1',
        title: '甲',
        author: '作者',
        lastAt: 2000,
        coverUrl: '',
        extensionId: 'one',
      ),
    );
    var entry = (await store.list()).single;
    expect(entry.coverUrl, 'https://img.x.com/a.jpg');
    expect(entry.coverDecrypt?['key'], _key);
    await store.backfillCover('ext:one:1', coverAssetId: 7);
    entry = (await store.list()).single;
    expect(entry.coverAssetId, 7);
    expect(entry.lastAt, 2000);
  });

  test('存储规则三类：宝藏留缓存进度/浏览只留进度/都无全清', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = LibraryRepository(db);
    final store = ExtensionStore(repo);
    final history = BrowseHistoryStore(repo);
    Future<void> seed(String id, {required String marker}) async {
      await db
          .into(db.books)
          .insert(
            BooksCompanion.insert(
              id: id,
              title: id,
              format: 'extension',
              fileName: '$id.bin',
              addedAt: 1000,
            ),
          );
      await repo.setSetting(ExtensionStore.shelfMarkerKey(id), marker);
      await repo.setSetting(
        ExtensionStore.bookMetaKey(id),
        jsonEncode({'extensionId': 'a', 'onShelf': marker == '1'}),
      );
      await db
          .into(db.chapters)
          .insert(
            ChaptersCompanion.insert(
              bookId: id,
              idx: 0,
              title: '第一章',
              blocksJson: '[{"text":"缓存"}]',
              wordCount: const Value(2),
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

    Future<String> blocks(String id) async {
      final rows = await (db.select(
        db.chapters,
      )..where((t) => t.bookId.equals(id))).get();
      return rows.isEmpty ? '' : rows.single.blocksJson;
    }

    // 宝藏内 + 不在宝藏但在浏览 + 都不在。
    await seed('ext:a:treasure', marker: '1');
    await seed('ext:a:history', marker: '0');
    await seed('ext:a:orphan', marker: '0');
    await history.record(
      BrowseHistoryEntry(
        key: 'ext:a:history',
        title: 'h',
        author: 'x',
        lastAt: 1000,
        extensionId: 'a',
      ),
    );
    await store.cleanupPreviewCacheDaily(now: DateTime(2027, 1, 1));
    expect(await blocks('ext:a:treasure'), isNotEmpty);
    expect(await repo.getProgress('ext:a:treasure'), isNotNull);
    expect(await repo.getBook('ext:a:history'), isNotNull);
    expect(await blocks('ext:a:history'), isEmpty);
    expect(await repo.getProgress('ext:a:history'), isNotNull);
    expect(await repo.getBook('ext:a:orphan'), isNull);
    expect(await repo.getProgress('ext:a:orphan'), isNull);

    // 移除宝藏但在浏览记录：清缓存留进度；删浏览后清孤儿。
    await history.record(
      BrowseHistoryEntry(
        key: 'ext:a:treasure',
        title: 't',
        author: 'x',
        lastAt: 2000,
        extensionId: 'a',
      ),
    );
    await store.removeFromShelf('a', 'treasure');
    expect(await repo.getBook('ext:a:treasure'), isNotNull);
    expect(await blocks('ext:a:treasure'), isEmpty);
    expect(await repo.getProgress('ext:a:treasure'), isNotNull);
    expect(
      await repo.getSetting(ExtensionStore.shelfMarkerKey('ext:a:treasure')),
      '0',
    );
    await history.remove('ext:a:treasure');
    await store.purgeOrphanAfterHistoryRemoved('ext:a:treasure');
    expect(await repo.getBook('ext:a:treasure'), isNull);
    expect(await repo.getProgress('ext:a:treasure'), isNull);
  });

  testWidgets('浏览入口在工具图标左边，工具抽屉不再重复', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    final controller = LibraryController(
      repository: repo,
      importService: ImportService(repo),
    );
    addTearDown(() async {
      controller.dispose();
      await db.close();
    });
    await tester.pumpWidget(
      ChangeNotifierProvider<LibraryController>.value(
        value: controller,
        child: MaterialApp(
          theme: MoliTheme.light(),
          home: const RepaintBoundary(
            key: ValueKey('shot208-home'),
            child: LibraryScreen(),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 600));
    final history = find.byTooltip('浏览记录');
    final tools = find.byTooltip('我的工具');
    expect(history, findsOneWidget);
    expect(tools, findsOneWidget);
    expect(tester.getCenter(history).dx, lessThan(tester.getCenter(tools).dx));
    expect(
      (tester.getCenter(history).dy - tester.getCenter(tools).dy).abs(),
      lessThan(1),
    );
    await _shot(tester, 'shot208-home', 'batch208-history-entry.png');
    await tester.tap(tools);
    await tester.pumpAndSettle();
    expect(find.text('我的管理'), findsOneWidget);
    expect(find.text('浏览记录'), findsNothing);
  });

  testWidgets('浏览列表动态封面、扩展+加密封面、缺封面补回', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    final controller = LibraryController(
      repository: repo,
      importService: ImportService(repo),
    );
    addTearDown(() async {
      controller.dispose();
      await db.close();
    });
    final cipher = MoliCrypto.aesBytes(
      Uint8List.fromList(_png),
      Uint8List.fromList(utf8.encode(_key)),
      true,
      mode: 'CBC',
      iv: Uint8List.fromList(utf8.encode(_iv)),
    );
    ExtensionCoverImage.debugFetcher = (url) async =>
        url.contains('cipher') ? cipher : Uint8List.fromList(_png);
    final now = DateTime.now().millisecondsSinceEpoch;
    final store = BrowseHistoryStore(repo);
    await tester.runAsync(() async {
      await db
          .into(db.books)
          .insert(
            BooksCompanion.insert(
              id: 'local-gif',
              title: '动态封面书',
              format: 'epub',
              fileName: 'gif.epub',
              addedAt: now,
            ),
          );
      final assetId = await repo.insertBookAsset(
        'local-gif',
        'image/gif',
        Uint8List.fromList(_gif),
      );
      await store.record(
        BrowseHistoryEntry(
          key: 'local-gif',
          title: '动态封面书',
          author: '作者',
          lastAt: now,
          coverAssetId: assetId,
          type: 'book',
        ),
      );
      await store.record(
        BrowseHistoryEntry(
          key: 'ext:one:2',
          title: '扩展加密封面',
          author: '作者',
          lastAt: now - 1000,
          coverUrl: 'https://img.x.com/cipher.jpg',
          coverDecrypt: {'scheme': 'aes-cbc', 'key': _key, 'iv': _iv},
          extensionId: 'one',
          type: 'video',
          sourceName: '一个APP',
          itemJson: {'id': '2', 'title': '扩展加密封面'},
        ),
      );
      // 旧记录：coverUrl 空，封面只在 itemJson 别名字段里。
      await store.record(
        BrowseHistoryEntry(
          key: 'ext:one:3',
          title: '详情有封面旧记录',
          author: '作者',
          lastAt: now - 2000,
          extensionId: 'one',
          type: 'comic',
          sourceName: '一个APP',
          itemJson: {
            'id': '3',
            'title': '详情有封面旧记录',
            'poster': 'https://img.x.com/poster.jpg',
          },
        ),
      );
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: RepaintBoundary(
          key: const ValueKey('shot208-list'),
          child: BrowseHistoryPage(controller: controller),
        ),
      ),
    );
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 400)),
    );
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 400)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('动态封面书'), findsOneWidget);
    expect(find.text('扩展加密封面'), findsWidgets);
    // 三行都有真实图片（动态 gif / 解密图 / 补回图）。
    expect(find.byType(Image), findsNWidgets(3));
    final entries = await tester.runAsync(() => store.list());
    expect(
      entries!.firstWhere((e) => e.key == 'ext:one:3').coverUrl,
      'https://img.x.com/poster.jpg',
    );
    await _shot(tester, 'shot208-list', 'batch208-browse-covers.png');
  });

  testWidgets('我的工具抽屉无浏览记录', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    final controller = LibraryController(
      repository: repo,
      importService: ImportService(repo),
    );
    addTearDown(() async {
      controller.dispose();
      await db.close();
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: Scaffold(
          body: Builder(
            builder: (context) => FilledButton(
              onPressed: () => showShelfToolsSheet(
                context: context,
                controller: controller,
                onDetail: (_) {},
              ),
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    expect(find.text('浏览记录'), findsNothing);
    expect(find.text('我的布局'), findsOneWidget);
  });

  testWidgets('点击导入先收键盘', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    final controller = LibraryController(
      repository: repo,
      importService: ImportService(repo),
    );
    addTearDown(() async {
      controller.dispose();
      await db.close();
    });
    await tester.pumpWidget(
      ChangeNotifierProvider<LibraryController>.value(
        value: controller,
        child: MaterialApp(
          theme: MoliTheme.light(),
          home: const OnlineMediaImportPage(),
        ),
      ),
    );
    await tester.ensureVisible(find.byKey(const ValueKey('online-media-link')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('online-media-link')));
    await tester.pump();
    expect(
      '${FocusManager.instance.primaryFocus?.context?.widget}',
      contains('EditableText'),
    );
    await tester.tap(find.byKey(const ValueKey('online-media-confirm')));
    await tester.pump();
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      isNot('EditableText'),
    );
  });

  test('大图封面降采样能换上，动图保留动态', () async {
    // 900x900 随机噪点 PNG 必超 1.5MB。
    final rnd = Random(7);
    final rgba = Uint8List(900 * 900 * 4);
    for (var i = 0; i < rgba.length; i++) {
      rgba[i] = rnd.nextInt(256);
    }
    final descriptor = ui.ImageDescriptor.raw(
      await ui.ImmutableBuffer.fromUint8List(rgba),
      width: 900,
      height: 900,
      pixelFormat: ui.PixelFormat.rgba8888,
    );
    final codec = await descriptor.instantiateCodec();
    final frame = await codec.getNextFrame();
    final png = (await frame.image.toByteData(format: ui.ImageByteFormat.png))!
        .buffer
        .asUint8List();
    frame.image.dispose();
    codec.dispose();
    expect(png.length, greaterThan(1536 * 1024));
    final shrunk = await shrinkPlusPageImageBytes(png);
    expect(shrunk, isNotNull);
    expect(shrunk!.length, lessThanOrEqualTo(1536 * 1024));
    // 3MB GIF 原样保留动态。
    final gif = Uint8List(3 * 1024 * 1024);
    gif.setAll(0, 'GIF89a'.codeUnits);
    expect(await shrinkPlusPageImageBytes(gif), same(gif));
    // 超 8MB 放弃。
    expect(await shrinkPlusPageImageBytes(Uint8List(9 * 1024 * 1024)), isNull);
  });

  testWidgets('设置小字删除名字居中，液态玻璃底部小字删', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    addTearDown(db.close);
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: RepaintBoundary(
          key: const ValueKey('shot208-settings'),
          child: SettingsScreen(repository: repo),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('多选、分组与导出'), findsNothing);
    expect(find.text('版本、作者与声明'), findsNothing);
    final title = tester.widget<Text>(find.text('液态玻璃'));
    expect(title.textAlign, TextAlign.center);
    await _shot(tester, 'shot208-settings', 'batch208-settings.png');
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: RepaintBoundary(
          key: const ValueKey('shot208-glass'),
          child: LiquidGlassSettingsPage(repository: repo),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.textContaining('玻璃只用于'), findsNothing);
    expect(find.textContaining('点按时光泽移动'), findsNothing);
    await _shot(tester, 'shot208-glass', 'batch208-liquid-glass.png');
  });

  testWidgets('统计时长长按删单条，统计同步不误删', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    addTearDown(db.close);
    await tester.runAsync(() async {
      for (final (id, title, secs) in [
        ('b1', '甲书', 3600),
        ('b2', '乙书', 1800),
      ]) {
        await db
            .into(db.books)
            .insert(
              BooksCompanion.insert(
                id: id,
                title: title,
                format: 'txt',
                fileName: '$id.txt',
                addedAt: 1000,
              ),
            );
        await repo.setSetting('stats_book_seconds_$id', '$secs');
      }
      await repo.setSetting('stats_total_seconds', '5400');
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: RepaintBoundary(
          key: const ValueKey('shot208-stats'),
          child: StatsScreen(repository: repo),
        ),
      ),
    );
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 400)),
    );
    await tester.pump();
    await tester.tap(find.text('时长'));
    await tester.pumpAndSettle();
    expect(find.text('甲书'), findsWidgets);
    expect(find.text('乙书'), findsWidgets);
    await _shot(tester, 'shot208-stats', 'batch208-stats-duration.png');
    await tester.longPress(find.byKey(const ValueKey('stats-book-row-b1')));
    await tester.pumpAndSettle();
    expect(find.text('删除时长记录'), findsOneWidget);
    await tester.tap(find.text('删除'));
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 400)),
    );
    await tester.pump();
    expect(find.byKey(const ValueKey('stats-book-row-b1')), findsNothing);
    expect(find.byKey(const ValueKey('stats-book-row-b2')), findsOneWidget);
    final total = await tester.runAsync(
      () => repo.getSetting('stats_total_seconds'),
    );
    expect(total, '5400');
    expect(await tester.runAsync(() => repo.getBook('b1')), isNotNull);
  });

  test('moli://save 桥解析', () {
    expect(
      plusBridgeSave(
        Uri.parse('moli://save?url=${Uri.encodeComponent('https://img.x.com/a b.jpg')}'),
      ),
      'https://img.x.com/a b.jpg',
    );
    expect(plusBridgeSave(Uri.parse('moli://save?url=javascript:alert(1)')), isNull);
    expect(plusBridgeSave(Uri.parse('moli://item?data=x')), isNull);
  });
}
