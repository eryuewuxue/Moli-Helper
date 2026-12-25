import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/reader/custom_font_import.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:moli_reader/import/epub_source_channel.dart';
import 'package:moli_reader/import/markdown_parser.dart';
import 'package:moli_reader/import/woff2_decoder.dart';

import 'mobi_parser_test.dart' as mobi_fixture;

void main() {
  late AppDatabase db;
  late LibraryRepository repo;
  late ImportService service;
  late Directory temp;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db);
    service = ImportService(repo);
    temp = await Directory.systemTemp.createTemp('moli_new_formats_');
  });

  tearDown(() async {
    await db.close();
    if (await temp.exists()) await temp.delete(recursive: true);
  });

  test(
    'Markdown bytes import to stored chapters, tables and configured metadata',
    () async {
      final markdown = utf8.encode(
        '---\n'
        'title: 格式测试\n'
        'author: 测试作者\n'
        '---\n\n'
        '# 第一章 起点\n\n'
        '第一段包含**粗体**和[链接](https://example.test)。\n\n'
        '| 项目 | 数值 |\n'
        '| --- | ---: |\n'
        '| 筹码 | 30 |\n\n'
        '# 第二章 收尾\n\n'
        '最后一段。\n',
      );
      final outcome = await service.importFileData(
        ImportFileData(name: '测试笔记.md', bytes: Uint8List.fromList(markdown)),
      );
      expect(outcome.status, ImportStatus.imported, reason: outcome.message);
      final book = await repo.getBook(outcome.bookId!);
      expect(book, isNotNull);
      expect(book!.format, 'markdown');
      expect(book.title, '格式测试');
      expect(book.author, '测试作者');
      final metas = await repo.getChapterMetas(book.id);
      expect(metas, isNotEmpty);
      final allBlocks = <ContentBlock>[];
      for (var i = 0; i < metas.length; i++) {
        final row = await repo.getChapter(book.id, i);
        expect(row, isNotNull);
        allBlocks.addAll((await repo.loadChapterContent(book, row!)).blocks);
      }
      final text = allBlocks.map((block) => block.text).join(' ');
      expect(text, contains('粗体'));
      expect(text, contains('起点'));
      expect(text, contains('收尾'));
      expect(text, contains('筹码'));
      expect(allBlocks.any((block) => block.isTable), isTrue);

      final duplicate = await service.importFileData(
        ImportFileData(name: '测试笔记.md', bytes: Uint8List.fromList(markdown)),
      );
      expect(duplicate.status, ImportStatus.duplicate);
    },
  );

  test(
    'Markdown native-file path is accepted with another supported suffix',
    () async {
      final source = File('${temp.path}/notes.markdown');
      await source.writeAsString('# 原生文件\n\n原生正文。', flush: true);
      final outcome = await service.importNativeFile(
        file: source,
        displayName: 'notes.markdown',
        booksDirectory: Directory('${temp.path}/books'),
      );
      expect(outcome.status, ImportStatus.imported, reason: outcome.message);
      final book = await repo.getBook(outcome.bookId!);
      expect(book!.format, 'markdown');
      final chapter = await repo.getChapter(book.id, 0);
      final loaded = await repo.loadChapterContent(book, chapter!);
      expect(loaded.blocks.map((block) => block.text).join(), contains('原生正文'));
    },
  );

  test('oversize Markdown is refused at 100 MiB before parsing', () async {
    final huge = File('${temp.path}/huge.md');
    final raf = await huge.open(mode: FileMode.write);
    await raf.truncate(MarkdownParser.maxBytes + 1);
    await raf.close();
    final outcome = await service.importNativeFile(
      file: huge,
      displayName: 'huge.md',
      booksDirectory: Directory('${temp.path}/books'),
    );
    expect(outcome.status, ImportStatus.failed);
    expect(outcome.message, contains('100 MB'));
    expect(await huge.exists(), isFalse, reason: 'incoming copy cleaned');
  });

  test('WOFF2 custom font is decoded to SFNT, saved by content hash and registered', () async {
    final original = File('test/fixtures/woff2_fixture.woff2')
        .readAsBytesSync();
    expect(original.sublist(0, 4), [0x77, 0x4F, 0x46, 0x32]);
    final sfnt = decodeWoffToSfnt(original);
    expect(sfnt.length, greaterThan(original.length));
    final dir = Directory('${temp.path}/fonts');
    final font = await saveCustomFontBytes(
      dir: dir,
      sourceName: '网页字体.woff2',
      bytes: original,
    );
    expect(font.name, '网页字体');
    expect(font.fileName, endsWith('.ttf'));
    expect(font.id, crypto.sha256.convert(sfnt).toString().substring(0, 16));
    expect(await File('${dir.path}/${font.fileName}').readAsBytes(), sfnt);
    expect(await registerCustomFont(font, directory: dir), isTrue);
  });

  test(
    'corrupt WOFF2 gives a user-facing import error, not a bad stored font',
    () async {
      final corrupted = Uint8List.fromList([
        0x77,
        0x4F,
        0x46,
        0x32,
        1,
        2,
        3,
        4,
      ]);
      final dir = Directory('${temp.path}/badfonts');
      await expectLater(
        saveCustomFontBytes(
          dir: dir,
          sourceName: 'bad.woff2',
          bytes: corrupted,
        ),
        throwsA(
          isA<CustomFontImportException>().having(
            (error) => error.message,
            'message',
            contains('WOFF 字体解码失败'),
          ),
        ),
      );
      expect(
        await dir.exists() ? await dir.list().toList() : <FileSystemEntity>[],
        isEmpty,
      );
    },
  );

  test(
    'MOBI bytes and AZW3 native-file imports reach reader-readable chapters',
    () async {
      final mobiBytes = mobi_fixture.buildMobiSmokeForImport(title: '导入的MOBI');
      expect(mobiBytes.sublist(60, 68), ascii.encode('BOOKMOBI'));
      final mobiOutcome = await service.importFileData(
        ImportFileData(name: '小说.mobi', bytes: mobiBytes),
      );
      expect(
        mobiOutcome.status,
        ImportStatus.imported,
        reason: mobiOutcome.message,
      );
      final mobiBook = await repo.getBook(mobiOutcome.bookId!);
      expect(mobiBook!.format, 'mobi');
      expect(mobiBook.title, '导入的MOBI');
      expect(mobiBook.author, '测试作者');
      final mobiText = <String>[];
      for (
        var i = 0;
        i < (await repo.getChapterMetas(mobiBook.id)).length;
        i++
      ) {
        final row = await repo.getChapter(mobiBook.id, i);
        final loaded = await repo.loadChapterContent(mobiBook, row!);
        mobiText.addAll(loaded.blocks.map((block) => block.text));
      }
      expect(mobiText.join(' '), contains('MOBI 导入正文'));
      expect(mobiText.join(' '), contains('第二章正文'));

      final azwSource = File('${temp.path}/重点.azw3');
      await azwSource.writeAsBytes(
        mobi_fixture.buildMobiSmokeForImport(title: '导入的AZW3'),
        flush: true,
      );
      final azwOutcome = await service.importNativeFile(
        file: azwSource,
        displayName: '重点.azw3',
        booksDirectory: Directory('${temp.path}/books'),
      );
      expect(
        azwOutcome.status,
        ImportStatus.imported,
        reason: azwOutcome.message,
      );
      final azwBook = await repo.getBook(azwOutcome.bookId!);
      expect(azwBook!.format, 'mobi');
      expect(azwBook.title, '导入的AZW3');
    },
  );

  test('new formats are accepted by the central extension whitelist', () {
    for (final extension in [
      '.md',
      '.markdown',
      '.mdown',
      '.mkd',
      '.mobi',
      '.azw',
      '.azw3',
    ]) {
      expect(isSupportedBookExtension(extension), isTrue, reason: extension);
      expect(isSupportedBookExtension(extension.toUpperCase()), isTrue);
    }
    expect(isSupportedBookExtension('.pdf'), isFalse);
  });

  test(
    'third-party content:// handoff imports referenced MD and AZW3',
    () async {
      final access = _LocalSourceAccess();
      final refService = ImportService(repo, sourceAccess: access);
      final mdFile = File('${temp.path}/随手记.md');
      await mdFile.writeAsString('# 随手记\n\n第三方选择茉莉保存后的正文。', flush: true);
      access.files['content://moli.test/document/md-1'] = mdFile;
      final mdOutcome = await refService.importReferencedBook(
        uri: 'content://moli.test/document/md-1',
        displayName: '随手记.md',
      );
      expect(
        mdOutcome.status,
        ImportStatus.imported,
        reason: mdOutcome.message,
      );
      final mdBook = (await repo.getBook(mdOutcome.bookId!))!;
      expect(mdBook.format, 'markdown');
      // Eager formats keep their parsed content and need no lasting grant.
      expect(mdBook.sourcePath, isNull);
      final mdRow = await repo.getChapter(mdBook.id, 0);
      final mdLoaded = await repo.loadChapterContent(mdBook, mdRow!);
      expect(mdLoaded.blocks.map((b) => b.text).join(), contains('第三方选择茉莉'));

      final azwFile = File('${temp.path}/长篇.azw3');
      await azwFile.writeAsBytes(
        mobi_fixture.buildMobiSmokeForImport(title: '第三方 AZW3'),
        flush: true,
      );
      access.files['content://moli.test/document/azw3-1'] = azwFile;
      final azwOutcome = await refService.importReferencedBook(
        uri: 'content://moli.test/document/azw3-1',
        displayName: '长篇.azw3',
      );
      expect(
        azwOutcome.status,
        ImportStatus.imported,
        reason: azwOutcome.message,
      );
      final azwBook = (await repo.getBook(azwOutcome.bookId!))!;
      expect(azwBook.format, 'mobi');
      expect(azwBook.title, '第三方 AZW3');
      expect(azwBook.sourcePath, isNull);
      final azwRow = await repo.getChapter(azwBook.id, 0);
      final azwLoaded = await repo.loadChapterContent(azwBook, azwRow!);
      expect(azwLoaded.blocks.map((b) => b.text).join(), contains('MOBI 导入正文'));
      // Parsing used a transient copy. Both grants are released and neither
      // temp copy nor the user's originals is lost/retained as an app book.
      expect(
        access.released,
        unorderedEquals([
          'content://moli.test/document/md-1',
          'content://moli.test/document/azw3-1',
        ]),
      );
      expect(File('${temp.path}/incoming-随手记.md').existsSync(), isFalse);
      expect(File('${temp.path}/incoming-长篇.azw3').existsSync(), isFalse);
      expect(await mdFile.exists(), isTrue);
      expect(await azwFile.exists(), isTrue);
    },
  );
}

/// Minimal SAF-like fixture backed by real files: enough for eager formats,
/// which are checked, digested and copied to the temporary parse path.
class _LocalSourceAccess extends EpubSourceAccess {
  final files = <String, File>{};
  final released = <String>[];

  @override
  Future<ExternalSourceCheck> check(String uri) async {
    final file = files[uri];
    if (file == null || !await file.exists()) {
      return const ExternalSourceCheck.missing();
    }
    return ExternalSourceCheck(
      exists: true,
      readable: true,
      size: await file.length(),
      hasPersistablePermission: true,
    );
  }

  @override
  Future<String?> sha256(String uri) async {
    final file = files[uri];
    if (file == null || !await file.exists()) return null;
    final hash = await crypto.sha256.bind(file.openRead()).first;
    return hash.toString();
  }

  @override
  Future<ExternalSourceFd?> openFd(String uri) async => null;

  @override
  Future<void> closeFd(int fd) async {}

  @override
  Future<void> releasePersistable(String uri) async {
    released.add(uri);
  }

  @override
  Future<String?> copyToTemp(String uri, String displayName) async {
    final file = files[uri];
    if (file == null || !await file.exists()) return null;
    final copy = File('${file.parent.path}/incoming-$displayName');
    await file.copy(copy.path);
    return copy.path;
  }
}
