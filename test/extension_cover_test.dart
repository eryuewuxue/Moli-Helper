import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';

// 1x1 透明 PNG（真实图片字节，校验落库字节一致）。
final _pngBytes = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8Xw8AAwMCAO+ip1sAAAAASUVORK5CYII=',
);
final _jpegBytes = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3, 4]);
final _gifBytes = Uint8List.fromList([...'GIF89a'.codeUnits, 1, 0, 1, 0]);
final _webpBytes = Uint8List.fromList([
  ...'RIFF'.codeUnits,
  16,
  0,
  0,
  0,
  ...'WEBP'.codeUnits,
  1,
  2,
]);

InstalledExtension _ext() => const InstalledExtension(
  config: ExtensionConfig(
    id: 'com.test.cover',
    name: '封面测试扩展',
    version: '1.0.0',
    type: 'book',
  ),
  script: '''
var config = {id:"com.test.cover",name:"封面测试扩展",version:"1.0.0",type:"book"};
async function search(k,p){return [];}
async function getChapters(i){return [];}
async function getContent(c,i){return "";}
''',
);

const _chapters = [ExtensionChapter(id: 'c1', title: '第1章')];

void main() {
  late HttpServer server;
  late String base;
  late AppDatabase db;
  late LibraryRepository repo;
  late ExtensionStore store;
  late List<String> logs;
  final hits = <String, int>{};

  setUp(() async {
    hits.clear();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = 'http://${server.address.host}:${server.port}';
    server.listen((req) async {
      final path = req.uri.path;
      hits[path] = (hits[path] ?? 0) + 1;
      switch (path) {
        case '/cover.png':
          req.response.headers.contentType = ContentType('image', 'png');
          req.response.add(_pngBytes);
        case '/cover.jpg':
          req.response.headers.contentType = ContentType('image', 'jpeg');
          req.response.add(_jpegBytes);
        case '/cover.gif':
          req.response.add(_gifBytes);
        case '/cover.webp':
          req.response.add(_webpBytes);
        case '/notimage':
          // 200 但返回 HTML 错误页（content-type 还伪装成图片）。
          req.response.headers.contentType = ContentType('image', 'png');
          req.response.write('<html>not an image</html>');
        case '/big.png':
          req.response.headers.contentType = ContentType('image', 'png');
          req.response.add(_pngBytes);
          req.response.add(Uint8List(8 * 1024 * 1024));
        default:
          req.response.statusCode = HttpStatus.notFound;
          req.response.write('nope');
      }
      await req.response.close();
    });
    db = AppDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db);
    store = ExtensionStore(repo);
    logs = [];
    store.onLog = (e) => logs.add(e.message);
  });

  tearDown(() async {
    await server.close(force: true);
    await db.close();
  });

  Future<({Uint8List bytes, String mimeType})?> coverOf(String bookId) async {
    final book = await repo.getBook(bookId);
    final assetId = book?.coverAssetId;
    if (assetId == null) return null;
    final asset = await (db.select(
      db.bookAssets,
    )..where((t) => t.id.equals(assetId))).getSingle();
    return (bytes: asset.bytes, mimeType: asset.mimeType);
  }

  test('addToShelf 下载封面落库，字节一致；同 URL 重入架不重复下载', () async {
    final item = ExtensionItem(
      id: '1',
      title: '有封面的书',
      cover: '$base/cover.png',
    );
    final bookId = await store.addToShelf(_ext(), item, _chapters);
    final cover = await coverOf(bookId);
    expect(cover, isNotNull);
    expect(cover!.mimeType, 'image/png');
    expect(cover.bytes, _pngBytes);
    expect(hits['/cover.png'], 1);

    // 刷新目录式重入架：cover URL 未变且已有封面，不再下载、不换 asset。
    final again = await store.addToShelf(_ext(), item, _chapters);
    expect(again, bookId);
    expect(hits['/cover.png'], 1);
    expect((await repo.getBook(bookId))!.coverAssetId, isNotNull);
    expect((await coverOf(bookId))!.bytes, _pngBytes);
  });

  test('jpeg/gif/webp 魔数识别并落对应 mime', () async {
    final cases = {
      '/cover.jpg': ('image/jpeg', _jpegBytes),
      '/cover.gif': ('image/gif', _gifBytes),
      '/cover.webp': ('image/webp', _webpBytes),
    };
    var i = 0;
    for (final entry in cases.entries) {
      i++;
      final bookId = await store.addToShelf(
        _ext(),
        ExtensionItem(id: 'fmt$i', title: '格式$i', cover: '$base${entry.key}'),
        _chapters,
      );
      final cover = await coverOf(bookId);
      expect(cover, isNotNull, reason: entry.key);
      expect(cover!.mimeType, entry.value.$1, reason: entry.key);
      expect(cover.bytes, entry.value.$2, reason: entry.key);
    }
  });

  test('无 cover / 404 / 非图片 / 超上限都不阻断入架，失败记日志', () async {
    final noCover = await store.addToShelf(
      _ext(),
      const ExtensionItem(id: 'nc', title: '无封面'),
      _chapters,
    );
    expect((await repo.getBook(noCover))!.coverAssetId, isNull);

    final notFound = await store.addToShelf(
      _ext(),
      ExtensionItem(id: 'nf', title: '封面404', cover: '$base/missing.png'),
      _chapters,
    );
    expect(await store.isOnShelf('com.test.cover', 'nf'), isTrue);
    expect((await repo.getBook(notFound))!.coverAssetId, isNull);
    expect(logs.any((l) => l.contains('封面404') && l.contains('404')), isTrue);

    final notImage = await store.addToShelf(
      _ext(),
      ExtensionItem(id: 'ni', title: '假图片', cover: '$base/notimage'),
      _chapters,
    );
    expect((await repo.getBook(notImage))!.coverAssetId, isNull);
    expect(logs.any((l) => l.contains('假图片') && l.contains('不是')), isTrue);

    final big = await store.addToShelf(
      _ext(),
      ExtensionItem(id: 'big', title: '超大封面', cover: '$base/big.png'),
      _chapters,
    );
    expect((await repo.getBook(big))!.coverAssetId, isNull);
    expect(logs.any((l) => l.contains('超大封面') && l.contains('8MB')), isTrue);

    final badUrl = await store.addToShelf(
      _ext(),
      const ExtensionItem(
        id: 'bu',
        title: '坏URL',
        cover: 'data:image/png;base64,xx',
      ),
      _chapters,
    );
    expect((await repo.getBook(badUrl))!.coverAssetId, isNull);
    expect(logs.any((l) => l.contains('坏URL') && l.contains('http')), isTrue);
  });

  test('backfillShelfCovers 补旧书、跳过已有封面/非扩展书、并发只扫一次', () async {
    // 模拟修复前入架的旧书：books 行无封面 + ext_book 元数据带 cover。
    Future<void> seedOldBook(
      String bookId,
      String title, {
      String format = 'extension',
      String? cover,
      bool withMeta = true,
    }) async {
      await db
          .into(db.books)
          .insert(
            BooksCompanion.insert(
              id: bookId,
              title: title,
              format: format,
              fileName: title,
              addedAt: 1,
            ),
          );
      if (withMeta) {
        await repo.setSetting(
          ExtensionStore.bookMetaKey(bookId),
          jsonEncode({
            'extensionId': 'com.test.cover',
            'item': {'id': bookId, 'title': title, 'cover': cover},
            'chapters': [],
          }),
        );
      }
    }

    await seedOldBook(
      'ext:com.test.cover:old1',
      '旧书一',
      cover: '$base/cover.png',
    );
    await seedOldBook('ext:com.test.cover:old2', '旧书无封面源');
    await seedOldBook(
      'ext:com.test.cover:old3',
      '旧书封面404',
      cover: '$base/gone.png',
    );
    await seedOldBook('local1', '本地书', format: 'txt', cover: '$base/cover.jpg');
    // 已有封面的扩展书：不应被扫描/覆盖。
    final shelved = await store.addToShelf(
      _ext(),
      ExtensionItem(id: 'has', title: '已有封面', cover: '$base/cover.jpg'),
      _chapters,
    );
    final shelvedAsset = (await repo.getBook(shelved))!.coverAssetId;
    expect(shelvedAsset, isNotNull);
    final jpgHitsBefore = hits['/cover.jpg'] ?? 0;

    // 并发调用共享同一次扫描。
    final results = await Future.wait([
      store.backfillShelfCovers(),
      store.backfillShelfCovers(),
    ]);
    expect(results, [1, 1]);
    expect(hits['/cover.png'], 1);
    expect(hits['/cover.jpg'], jpgHitsBefore); // 本地书与已有封面都没下载

    final filled = await coverOf('ext:com.test.cover:old1');
    expect(filled, isNotNull);
    expect(filled!.bytes, _pngBytes);
    expect(filled.mimeType, 'image/png');
    expect((await repo.getBook('local1'))!.coverAssetId, isNull);
    expect((await repo.getBook(shelved))!.coverAssetId, shelvedAsset);
    expect(logs.any((l) => l.contains('旧书封面404') && l.contains('404')), isTrue);
    expect(logs.any((l) => l.contains('补好 1 本')), isTrue);

    // 再跑一次：旧书一已有封面，只剩补不上的，补好 0 本。
    expect(await store.backfillShelfCovers(), 0);
  });
}
