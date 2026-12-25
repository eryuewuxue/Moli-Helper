import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:drift/native.dart';
import 'package:fast_gbk/fast_gbk.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/import/epub_parser.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:moli_reader/import/parsed_book.dart';
import 'package:moli_reader/import/txt_parser.dart';

Uint8List _utf8(String s) => Uint8List.fromList(utf8.encode(s));

/// Builds a minimal EPUB. [spineIds] defaults to the chapter ids in
/// order; pass duplicates to exercise spine dedupe.
Uint8List buildEpub({
  String title = '测试书',
  String author = '作者',
  Map<String, String> chapters = const {
    'ch1': '<h1>第一章</h1><p>正文一。</p>',
    'ch2': '<h1>第二章</h1><p>正文二。</p>',
  },
  List<String>? spineIds,
  Map<String, List<int>> extraEntries = const {},
  String extraManifest = '',
  String? opfOverride,
}) {
  final archive = Archive();
  void add(String name, List<int> bytes) =>
      archive.addFile(ArchiveFile(name, bytes.length, bytes));
  add('mimetype', utf8.encode('application/epub+zip'));
  add(
    'META-INF/container.xml',
    utf8.encode(
      '<?xml version="1.0"?><container><rootfiles>'
      '<rootfile full-path="OEBPS/content.opf"/></rootfiles></container>',
    ),
  );
  final items = StringBuffer(extraManifest);
  for (final id in chapters.keys) {
    items.write(
      '<item id="$id" href="$id.xhtml" media-type="application/xhtml+xml"/>',
    );
  }
  final refs = (spineIds ?? chapters.keys.toList())
      .map((id) => '<itemref idref="$id"/>')
      .join();
  add(
    'OEBPS/content.opf',
    utf8.encode(
      opfOverride ??
          '<?xml version="1.0"?><package><metadata>'
              '<dc:title>$title</dc:title><dc:creator>$author</dc:creator>'
              '</metadata><manifest>$items</manifest>'
              '<spine>$refs</spine></package>',
    ),
  );
  chapters.forEach((id, body) {
    add(
      'OEBPS/$id.xhtml',
      utf8.encode(
        '<html><head><title>$id</title></head><body>$body</body></html>',
      ),
    );
  });
  extraEntries.forEach(add);
  return ZipEncoder().encodeBytes(archive);
}

/// An EPUB above the lazy threshold (incompressible image payload).
Uint8List buildBigEpub({int imageBytes = 5 * 1024 * 1024}) {
  final rnd = Random(7);
  final img = Uint8List(imageBytes);
  for (var i = 0; i < imageBytes; i++) {
    img[i] = rnd.nextInt(256);
  }
  img[0] = 0xFF;
  img[1] = 0xD8;
  return buildEpub(
    title: '大图册',
    chapters: const {'ch1': '<h1>第一章 图</h1><p>看图。</p><img src="big.jpg"/>'},
    extraManifest: '<item id="big" href="big.jpg" media-type="image/jpeg"/>',
    extraEntries: {'OEBPS/big.jpg': img},
  );
}

void main() {
  group('#27 encoding detection', () {
    const simp =
        '第一章 晴天\n窗外的风很轻，他推开门，看见桌上放着一封没有署名的信。'
        '这是一个关于离别和重逢的故事，他们说好要在春天回来。\n'
        '第二章 再会\n春天来的时候，巷口的树开花了，他们又回到了那家小书店，'
        '谈起这些年的经历，心里满是感慨。\n';

    test('GBK simplified is not misread as Big5', () {
      final bytes = Uint8List.fromList(gbk.encode(simp));
      expect(TxtParser.decodeText(bytes), simp);
    });

    test('Big5 traditional decodes as traditional, not GBK mojibake', () {
      // 繁體 fixture encoded with a standard Big5 codec.
      final bytes = Uint8List.fromList(const [
        178,
        196,
        164,
        64,
        179,
        185,
        32,
        180,
        184,
        164,
        209,
        10,
        181,
        161,
        165,
        126,
        170,
        186,
        173,
        183,
        171,
        220,
        187,
        180,
        161,
        65,
        165,
        76,
        177,
        192,
        182,
        125,
        170,
        249,
        161,
        65,
        172,
        221,
        168,
        163,
        174,
        224,
        164,
        87,
        169,
        241,
        181,
        219,
        164,
        64,
        171,
        202,
        168,
        83,
        166,
        179,
        184,
        112,
        166,
        87,
        170,
        186,
        171,
        72,
        161,
        67,
        179,
        111,
        172,
        79,
        164,
        64,
        173,
        211,
        195,
        246,
        169,
        243,
        194,
        247,
        167,
        79,
        169,
        77,
        173,
        171,
        179,
        123,
        170,
        186,
        172,
        71,
        168,
        198,
        161,
        65,
        165,
        76,
        173,
        204,
        187,
        161,
        166,
        110,
        173,
        110,
        166,
        98,
        172,
        75,
        164,
        209,
        166,
        94,
        168,
        211,
        161,
        67,
        10,
        178,
        196,
        164,
        71,
        179,
        185,
        32,
        166,
        65,
        183,
        124,
        10,
        172,
        75,
        164,
        209,
        168,
        211,
        170,
        186,
        174,
        201,
        173,
        212,
        161,
        65,
        171,
        209,
        164,
        102,
        170,
        186,
        190,
        240,
        182,
        125,
        170,
        225,
        164,
        70,
        161,
        65,
        165,
        76,
        173,
        204,
        164,
        83,
        166,
        94,
        168,
        236,
        164,
        70,
        168,
        186,
        174,
        97,
        164,
        112,
        174,
        209,
        169,
        177,
        161,
        65,
        189,
        205,
        176,
        95,
        179,
        111,
        168,
        199,
        166,
        126,
        170,
        186,
        184,
        103,
        190,
        250,
        161,
        65,
        164,
        223,
        184,
        204,
        186,
        161,
        172,
        79,
        183,
        80,
        180,
        110,
        161,
        67,
        10,
      ]);
      final text = TxtParser.decodeText(bytes);
      expect(text, contains('窗外的風很輕'));
      expect(text, contains('這是一個關於離別和重逢的故事'));
      expect(text, contains('心裡滿是感慨'));
    });

    test('GB18030 four-byte characters decode', () {
      final bytes = Uint8List.fromList(const [
        181,
        218,
        210,
        187,
        213,
        194,
        32,
        149,
        50,
        130,
        54,
        10,
        213,
        226,
        202,
        199,
        201,
        250,
        198,
        167,
        215,
        214,
        144,
        48,
        129,
        48,
        178,
        226,
        202,
        212,
        163,
        172,
        180,
        176,
        205,
        226,
        181,
        196,
        183,
        231,
        186,
        220,
        199,
        225,
        163,
        172,
        203,
        251,
        205,
        198,
        191,
        170,
        195,
        197,
        163,
        172,
        191,
        180,
        188,
        251,
        215,
        192,
        201,
        207,
        183,
        197,
        215,
        197,
        210,
        187,
        183,
        226,
        208,
        197,
        161,
        163,
        10,
      ]);
      final text = TxtParser.decodeText(bytes);
      expect(text, contains('𠀀'));
      expect(text, contains('生僻字𐀀测试'));
    });

    test('UTF-32 LE/BE with and without BOM', () {
      Uint8List utf32(String s, {required bool le, bool bom = true}) {
        final out = BytesBuilder();
        if (bom) {
          out.add(le ? [0xFF, 0xFE, 0, 0] : [0, 0, 0xFE, 0xFF]);
        }
        for (final rune in s.runes) {
          final b = ByteData(4)
            ..setUint32(0, rune, le ? Endian.little : Endian.big);
          out.add(b.buffer.asUint8List());
        }
        return out.takeBytes();
      }

      expect(TxtParser.decodeText(utf32(simp, le: true)), simp);
      expect(TxtParser.decodeText(utf32(simp, le: false)), simp);
      expect(TxtParser.decodeText(utf32(simp, le: true, bom: false)), simp);
      expect(TxtParser.decodeText(utf32(simp, le: false, bom: false)), simp);
    });

    test('windows-1252 western text', () {
      final bytes = Uint8List.fromList([
        ...utf8.encode('Chapter 1\nIt was a '),
        0x93,
        ...utf8.encode('bright'),
        0x94,
        ...utf8.encode(' day '),
        0x97,
        ...utf8.encode(' she said hello at the caf'),
        0xE9,
        ...utf8.encode('.\n'),
      ]);
      final text = TxtParser.decodeText(bytes);
      expect(text, contains('“bright”'));
      expect(text, contains('café'));
    });

    test('binary garbage is rejected instead of shelved as mojibake', () {
      final junk = Uint8List.fromList(
        List.generate(8192, (i) => (i * 37 + 11) % 256),
      );
      expect(
        () => TxtParser.decodeText(junk),
        throwsA(isA<BookImportException>()),
      );
      expect(
        () => TxtParser.parse(bytes: junk, fileName: 'x.txt', fileHash: 'h'),
        throwsA(isA<BookImportException>()),
      );
    });
  });

  group('#8/#A size limits and memory budgets', () {
    test('eager EPUB decompressed budget is 128 MB', () {
      expect(EpubArchiveBudget.eager.maxTotalBytes, 128 * 1024 * 1024);
      expect(ImportService.lazyEpubThresholdBytes, 4 * 1024 * 1024);
      expect(TxtParser.maxBytes, 100 * 1024 * 1024);
    });

    test('oversize TXT native file is refused before parsing', () async {
      final dir = await Directory.systemTemp.createTemp('moli_105_');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/huge.txt');
      final raf = await file.open(mode: FileMode.write);
      await raf.truncate(TxtParser.maxBytes + 1);
      await raf.close();
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final service = ImportService(LibraryRepository(db));
      final outcome = await service.importNativeFile(
        file: file,
        displayName: 'huge.txt',
        booksDirectory: Directory('${dir.path}/books'),
      );
      expect(outcome.status, ImportStatus.failed);
      expect(outcome.message, contains('100 MB'));
      expect(await file.exists(), isFalse, reason: 'incoming copy cleaned');
    });
  });

  group('#28 EPUB bounds', () {
    test('spine duplicates are deduped', () {
      final parsed = EpubParser.parse(
        bytes: buildEpub(spineIds: ['ch1', 'ch1', 'ch2', 'ch1', 'ch2']),
        fileName: 'x.epub',
        fileHash: 'h',
      );
      expect(parsed.chapters, hasLength(2));
    });

    test('metadata is truncated', () {
      final parsed = EpubParser.parse(
        bytes: buildEpub(title: '题' * 5000, author: '作' * 5000),
        fileName: 'x.epub',
        fileHash: 'h',
      );
      expect(parsed.title.length, lessThanOrEqualTo(513));
      expect(parsed.author.length, lessThanOrEqualTo(257));
    });

    test('deeply nested XHTML does not stack-overflow and keeps text', () {
      const depth = 5000;
      final body = '${'<div>' * depth}<p>深处的正文。</p>${'</div>' * depth}';
      final parsed = EpubParser.parse(
        bytes: buildEpub(chapters: {'ch1': body}),
        fileName: 'x.epub',
        fileHash: 'h',
      );
      final text = parsed.chapters
          .expand((c) => c.blocks)
          .map((b) => b.text)
          .join();
      expect(text, contains('深处的正文'));
    });

    test('case-insensitive entry lookup still works (findKey map)', () {
      final parsed = EpubParser.parse(
        bytes: buildEpub(
          chapters: const {'ch1': '<h1>第一章</h1><p>正文。</p><img src="PIC.JPG"/>'},
          extraEntries: {
            'OEBPS/pic.jpg': [0xFF, 0xD8, 0xFF, 0xD9],
          },
        ),
        fileName: 'x.epub',
        fileHash: 'h',
      );
      expect(parsed.assets, isNotEmpty);
    });
  });

  group('#40 SVG sanitising and XML entities', () {
    test('sanitiser strips script/handlers/external refs everywhere', () {
      final dirty = '''
<svg xmlns="http://www.w3.org/2000/svg" onload="alert(1)">
<script>alert(2)</script>
<foreignObject><body>hi</body></foreignObject>
<a href="https://evil.example/x"><rect width="10" height="10"/></a>
<image href=javascript:alert(3) />
<image xlink:href="data:image/png;base64,AAAA"/>
<use href="#local"/>
<style>.a{fill:url(#grad)} .b{fill:url(http://evil.example/x.png)}</style>
<rect style="fill:url(http://evil.example/y.png)" width="5" height="5"/>
<rect style="fill:url(#grad)" width="5" height="5"/>
</svg>''';
      final clean = utf8.decode(sanitiseSvgBytes(utf8.encode(dirty)));
      expect(clean, isNot(contains('<script')));
      expect(clean, isNot(contains('onload')));
      expect(clean, isNot(contains('foreignObject')));
      expect(clean, isNot(contains('evil.example')));
      expect(clean, isNot(contains('javascript:')));
      expect(clean, contains('data:image/png'));
      expect(clean, contains('#local'));
      expect(clean, contains('url(#grad)'));
    });

    test('.svg entries are sanitised before storage', () {
      final svg =
          '<svg xmlns="http://www.w3.org/2000/svg" onload="x()">'
          '<script>bad()</script><rect width="9" height="9"/></svg>';
      final parsed = EpubParser.parse(
        bytes: buildEpub(
          chapters: const {'ch1': '<h1>第一章</h1><p>正文。</p><img src="pic.svg"/>'},
          extraEntries: {'OEBPS/pic.svg': utf8.encode(svg)},
        ),
        fileName: 'x.epub',
        fileHash: 'h',
      );
      final stored = parsed.assets
          .where((a) => a.mimeType == 'image/svg+xml')
          .map((a) => utf8.decode(a.bytes))
          .join();
      expect(stored, contains('<rect'));
      expect(stored, isNot(contains('<script')));
      expect(stored, isNot(contains('onload')));
    });

    test('XXE / entity-expansion fixture cannot leak or expand', () {
      final opf =
          '<?xml version="1.0"?>'
          '<!DOCTYPE package ['
          '<!ENTITY xxe SYSTEM "file:///etc/passwd">'
          '<!ENTITY a "xxxxxxxxxx">'
          '<!ENTITY b "&a;&a;&a;&a;&a;&a;&a;&a;&a;&a;">'
          '<!ENTITY c "&b;&b;&b;&b;&b;&b;&b;&b;&b;&b;">'
          ']>'
          '<package><metadata><dc:title>&xxe;标题&c;</dc:title>'
          '<dc:creator>作者</dc:creator></metadata>'
          '<manifest><item id="ch1" href="ch1.xhtml" '
          'media-type="application/xhtml+xml"/></manifest>'
          '<spine><itemref idref="ch1"/></spine></package>';
      final parsed = EpubParser.parse(
        bytes: buildEpub(
          chapters: const {'ch1': '<h1>第一章</h1><p>正文。</p>'},
          opfOverride: opf,
        ),
        fileName: 'x.epub',
        fileHash: 'h',
      );
      expect(parsed.title, isNot(contains('root:')));
      expect(parsed.title, isNot(contains('&xxe;')));
      expect(parsed.title.length, lessThan(100));
      expect(parsed.chapters, hasLength(1));
    });

    test('stripXmlDoctype removes internal subsets only', () {
      expect(stripXmlDoctype('<!DOCTYPE r [<!ENTITY x "y">]><r/>'), '<r/>');
      expect(stripXmlDoctype('<r>&amp;</r>'), '<r>&amp;</r>');
    });
  });

  group('#3/#4 lazy self-healing, reconcile, guarded delete', () {
    late AppDatabase db;
    late LibraryRepository repo;
    late ImportService service;
    late Directory dir;
    late Directory booksDir;

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      repo = LibraryRepository(db);
      service = ImportService(repo);
      dir = await Directory.systemTemp.createTemp('moli_105_');
      booksDir = Directory('${dir.path}/books');
    });

    tearDown(() async {
      await db.close();
      await dir.delete(recursive: true);
    });

    Future<File> incomingCopy(Uint8List bytes, String name) async {
      final file = File(
        '${dir.path}/incoming_${DateTime.now().microsecondsSinceEpoch}_$name',
      );
      await file.writeAsBytes(bytes);
      return file;
    }

    test('big EPUB imports lazily; missing original heals on re-import '
        'keeping progress', () async {
      final bytes = buildBigEpub();
      expect(bytes.length, greaterThan(ImportService.lazyEpubThresholdBytes));
      final first = await service.importNativeFile(
        file: await incomingCopy(bytes, 'big.epub'),
        displayName: 'big.epub',
        booksDirectory: booksDir,
      );
      expect(first.status, ImportStatus.imported, reason: first.message);
      final book = await repo.getBook(first.bookId!);
      expect(book!.sourcePath, isNotNull);
      final metas = await repo.getChapterMetas(first.bookId!);
      expect(
        metas.single.title,
        contains('第一章'),
        reason: 'lazy title peek fills missing TOC label',
      );
      await repo.saveProgress(
        bookId: first.bookId!,
        chapterIndex: 0,
        blockIndex: 1,
        charOffset: 3,
        percent: 0.5,
        finished: false,
      );

      // Simulate the crash window: row exists, original is gone.
      await File(book.sourcePath!).delete();
      expect(await service.brokenReasonOf(book), isNotNull);

      final healed = await service.importNativeFile(
        file: await incomingCopy(bytes, 'big.epub'),
        displayName: 'big.epub',
        booksDirectory: booksDir,
      );
      expect(healed.status, ImportStatus.imported, reason: healed.message);
      expect(await File(book.sourcePath!).exists(), isTrue);
      final progress = await repo.getProgress(first.bookId!);
      expect(progress?.percent, 0.5, reason: 'progress survives healing');
      final again = await service.importNativeFile(
        file: await incomingCopy(bytes, 'big.epub'),
        displayName: 'big.epub',
        booksDirectory: booksDir,
      );
      expect(again.status, ImportStatus.duplicate);
    });

    test('reconcile marks broken books and clears old orphans only', () async {
      final bytes = buildBigEpub();
      final outcome = await service.importNativeFile(
        file: await incomingCopy(bytes, 'big.epub'),
        displayName: 'big.epub',
        booksDirectory: booksDir,
      );
      final book = await repo.getBook(outcome.bookId!);
      await File(book!.sourcePath!).delete();
      final oldOrphan = File('${booksDir.path}/deadbeef.epub')
        ..writeAsBytesSync([1, 2, 3]);
      await oldOrphan.setLastModified(
        DateTime.now().subtract(const Duration(days: 2)),
      );
      final freshOrphan = File('${booksDir.path}/.tmp123.tmp.epub')
        ..writeAsBytesSync([1]);
      final report = await service.reconcileLibrary(booksDirectory: booksDir);
      expect(report.brokenBookIds, contains(outcome.bookId));
      expect(report.orphansRemoved, 1);
      expect(await oldOrphan.exists(), isFalse);
      expect(
        await freshOrphan.exists(),
        isTrue,
        reason: 'grace period protects in-flight imports',
      );
      final mark = await repo.getSetting(
        ImportService.brokenBookSettingKey(outcome.bookId!),
      );
      expect(mark, isNotEmpty);
    });

    test('stale delete cannot remove a newer re-import', () async {
      final text = '第一章 初见\n窗外的雨下了一整夜。\n第二章 再会\n春天来了。';
      final first = await service.importFileData(
        ImportFileData(name: '雨季.txt', bytes: _utf8(text)),
      );
      final firstBook = await repo.getBook(first.bookId!);
      expect(
        await service.deleteBookSafely(
          first.bookId!,
          expectedAddedAt: firstBook!.addedAt,
        ),
        isTrue,
      );
      final second = await service.importFileData(
        ImportFileData(name: '雨季.txt', bytes: _utf8(text)),
      );
      expect(second.status, ImportStatus.imported);
      // A delayed second tap of the old delete arrives now.
      final stale = await service.deleteBookSafely(
        first.bookId!,
        expectedAddedAt: firstBook.addedAt - 1000,
      );
      expect(stale, isFalse);
      expect(await repo.getBook(first.bookId!), isNotNull);
    });

    test('broken eager copy is overwritten by re-import', () async {
      final text = '第一章 初见\n窗外的雨下了一整夜。';
      final first = await service.importFileData(
        ImportFileData(name: '雨季.txt', bytes: _utf8(text)),
      );
      // Damage it: remove its chapters behind the repository's back.
      await db.customStatement('DELETE FROM chapters WHERE book_id = ?', [
        first.bookId,
      ]);
      final healed = await service.importFileData(
        ImportFileData(name: '雨季.txt', bytes: _utf8(text)),
      );
      expect(healed.status, ImportStatus.imported, reason: healed.message);
      expect(await repo.getChapterMetas(first.bookId!), hasLength(1));
    });

    test('bytes-path big EPUB with booksDirectory imports lazily', () async {
      final bytes = buildBigEpub();
      final outcome = await service.importFileData(
        ImportFileData(name: 'big.epub', bytes: bytes),
        booksDirectory: booksDir,
      );
      expect(outcome.status, ImportStatus.imported, reason: outcome.message);
      final book = await repo.getBook(outcome.bookId!);
      expect(book!.sourcePath, isNotNull, reason: 'lazy, not eager');
      expect(await File(book.sourcePath!).length(), bytes.length);
    });

    test(
      'memory evidence: lazy index retains ~nothing vs eager assets',
      () async {
        // 5 MB incompressible image book. Eager parse materialises the
        // image bytes in RAM (peak tracks book size); the lazy index
        // retains only titles/locators, so resident memory is decoupled
        // from book size and one chapter is read on demand.
        final bytes = buildBigEpub();
        final eager = EpubParser.parse(
          bytes: bytes,
          fileName: 'big.epub',
          fileHash: 'eager',
        );
        final eagerAssetBytes = eager.assets.fold<int>(
          0,
          (sum, a) => sum + a.bytes.length,
        );
        expect(eagerAssetBytes, greaterThan(4 * 1024 * 1024));

        final file = await incomingCopy(bytes, 'big.epub');
        final index = indexEpubFileLazily(file, fileName: 'big.epub');
        final retainedChars =
            index.title.length +
            index.author.length +
            index.chapters.fold<int>(
              0,
              (sum, c) => sum + c.title.length + c.locator.length,
            );
        expect(index.coverBytes, isNull);
        expect(
          retainedChars,
          lessThan(1024),
          reason: 'lazy index for a 5 MB book retains <1K chars',
        );
        expect(EpubArchiveBudget.maxLazyChapterAssetBytes, 96 * 1024 * 1024);
      },
    );
  });
}
