import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../data/library_repository.dart';
import 'diagnostic_log.dart';
import 'epub_parser.dart';
import 'markdown_parser.dart';
import 'mobi_parser.dart';
import 'fd_file_handle.dart';
import 'epub_source_channel.dart';
import 'parsed_book.dart';
import 'txt_parser.dart';

/// Extensions accepted by the byte, streaming and SAF import paths.
/// Kept in one place so picker validation, error copy and parser dispatch
/// cannot drift apart.
const Set<String> kSupportedBookExtensions = {
  '.txt',
  '.epub',
  '.md',
  '.markdown',
  '.mdown',
  '.mkd',
  '.mobi',
  '.azw',
  '.azw3',
};

bool isSupportedBookExtension(String extension) =>
    kSupportedBookExtensions.contains(extension.toLowerCase());

/// 本地媒体扩展名 → 容器类型。音频/视频为原生播放器可播格式
/// （avi/flv/rmvb/wmv 等不支持，明确报错）；漫画为 cbz/zip
/// 图片包与单张图片。
const Map<String, String> kLocalMediaTypeByExtension = {
  '.mp3': 'audio',
  '.m4a': 'audio',
  '.m4b': 'audio',
  '.aac': 'audio',
  '.ogg': 'audio',
  '.opus': 'audio',
  '.flac': 'audio',
  '.wav': 'audio',
  '.amr': 'audio',
  '.mp4': 'video',
  '.m4v': 'video',
  '.webm': 'video',
  '.mkv': 'video',
  '.mov': 'video',
  '.ts': 'video',
  '.3gp': 'video',
  '.cbz': 'comic',
  '.zip': 'comic',
  '.jpg': 'comic',
  '.jpeg': 'comic',
  '.png': 'comic',
  '.webp': 'comic',
  '.gif': 'comic',
  '.bmp': 'comic',
  '.avif': 'comic',
};

String? localMediaTypeForExtension(String extension) =>
    kLocalMediaTypeByExtension[extension.toLowerCase()];

bool isSupportedLocalFileExtension(String extension) =>
    isSupportedBookExtension(extension) ||
    localMediaTypeForExtension(extension) != null;

const String kUnsupportedLocalFileMessage =
    '请选择书籍（TXT、EPUB、Markdown、MOBI、AZW3）、音频、视频或漫画（CBZ/ZIP/图片）文件';

class ImportOutcome {
  const ImportOutcome._({
    required this.status,
    this.bookId,
    this.title,
    this.message,
    this.failureKind,
  });

  /// [message] on success is an optional note about how the book was
  /// imported (e.g. the 1.0.7 copy-into-app-storage fallback), so the
  /// wording stays consistent wherever it is surfaced/logged.
  const ImportOutcome.imported({
    required String bookId,
    required String title,
    String? message,
  }) : this._(
         status: ImportStatus.imported,
         bookId: bookId,
         title: title,
         message: message,
       );

  const ImportOutcome.duplicate(String title)
    : this._(
        status: ImportStatus.duplicate,
        title: title,
        message: '这本书已经在书架上了',
      );

  const ImportOutcome.failed(
    String message, {
    BookImportFailureKind? failureKind,
  }) : this._(
         status: ImportStatus.failed,
         message: message,
         failureKind: failureKind,
       );

  final ImportStatus status;
  final String? bookId;
  final String? title;

  /// User-facing wording, already sanitised: never raw exception
  /// text, paths or stack fragments (the UI drops technical-looking
  /// messages to one generic fallback, which is how every 1.0.6
  /// referenced-import failure became “请确认文件完整后重试”).
  final String? message;

  /// Distinguishable failure category for [ImportStatus.failed]:
  /// empty / tooLarge / unreadable / unsupported / parse / storage.
  final BookImportFailureKind? failureKind;

  bool get isSuccess => status == ImportStatus.imported;
}

enum ImportStatus { imported, duplicate, failed }

/// A referenced document cannot be read in place (non-seekable
/// provider, or its fd path is not openable). Internal signal: the
/// importer falls back to copying the bytes into app storage when
/// it can, instead of failing a book that is perfectly readable
/// as a stream (1.0.7 — 能用优先于存储治理).
class _ReferencedAccessFailure implements Exception {
  const _ReferencedAccessFailure(this.message);

  final String message;
}

class ImportFileData {
  const ImportFileData({required this.name, required this.bytes});

  final String name;
  final Uint8List bytes;
}

class ReconcileReport {
  const ReconcileReport({
    required this.checkedBooks,
    required this.brokenBookIds,
    required this.orphansRemoved,
  });

  final int checkedBooks;

  /// Shelved books whose stored content is damaged; re-importing the
  /// same file heals them in place.
  final List<String> brokenBookIds;
  final int orphansRemoved;
}

/// Per-book import progress (1.0.9), for UI feedback during a
/// multi-book import: one [ImportProgressPhase.started] and one
/// [ImportProgressPhase.finished] event per book, in import order.
/// [index] is 1-based within the batch the caller declared
/// ([total] is 1 for a lone import), and the finished event
/// carries the book's [outcome] so the UI can show ✓/重复/失败
/// per row without waiting for the whole batch.
enum ImportProgressPhase { started, finished }

class ImportProgress {
  const ImportProgress({
    required this.name,
    required this.index,
    required this.total,
    required this.phase,
    this.outcome,
  });

  /// Display name of the file being imported.
  final String name;

  /// 1-based position in the batch.
  final int index;
  final int total;
  final ImportProgressPhase phase;

  /// Set on the finished event only.
  final ImportOutcome? outcome;

  /// Books fully processed before this event, as a 0..1 fraction
  /// (started: index-1 done; finished: index done).
  double get fraction => total <= 0
      ? 1
      : (phase == ImportProgressPhase.finished ? index : index - 1) / total;

  @override
  String toString() =>
      'ImportProgress($index/$total $phase $name ${outcome?.status})';
}

typedef ImportProgressCallback = void Function(ImportProgress progress);

/// Turns picked local files into shelf-ready books. Local files
/// only: no HTTP or browser dependencies.
class ImportService {
  ImportService(this.repository, {EpubSourceAccess? sourceAccess})
    : sourceAccess = sourceAccess ?? repository.sourceAccess;

  final LibraryRepository repository;

  /// External-document access for referenced EPUBs / saved TXT files
  /// (1.0.6 storage governance). Injectable for tests.
  final EpubSourceAccess sourceAccess;

  final _progressController = StreamController<ImportProgress>.broadcast();

  /// Per-book progress events for every import entry point
  /// (importFiles / importFileData / importNativeFile /
  /// importReferencedBook / rebindBookSource). UI wiring: listen
  /// once (e.g. in the library controller) and render
  /// "正在导入 index/total《name》"; or pass `onProgress` to a
  /// single call. Broadcast: late listeners miss past events.
  Stream<ImportProgress> get progressEvents => _progressController.stream;

  void _emitProgress(
    ImportProgress progress,
    ImportProgressCallback? onProgress,
  ) {
    if (!_progressController.isClosed) _progressController.add(progress);
    onProgress?.call(progress);
  }

  /// Runs [body] bracketed by started/finished progress events.
  /// [body] is expected to convert failures into outcomes (all
  /// import entry points do); a throw still emits finished with a
  /// failed outcome before propagating, so the UI never sticks on
  /// "正在导入".
  Future<ImportOutcome> _withProgress({
    required String name,
    required int index,
    required int total,
    ImportProgressCallback? onProgress,
    required Future<ImportOutcome> Function() body,
  }) async {
    _emitProgress(
      ImportProgress(
        name: name,
        index: index,
        total: total,
        phase: ImportProgressPhase.started,
      ),
      onProgress,
    );
    try {
      final outcome = await body();
      _emitProgress(
        ImportProgress(
          name: name,
          index: index,
          total: total,
          phase: ImportProgressPhase.finished,
          outcome: outcome,
        ),
        onProgress,
      );
      return outcome;
    } catch (error, stack) {
      logMoliDegradation('import entry point threw', error, stackTrace: stack);
      _emitProgress(
        ImportProgress(
          name: name,
          index: index,
          total: total,
          phase: ImportProgressPhase.finished,
          outcome: const ImportOutcome.failed('导入失败，请重试'),
        ),
        onProgress,
      );
      rethrow;
    }
  }

  /// Above this size an EPUB is indexed lazily: the original file is kept once
  /// and chapters/images are read from it on demand. Ordinary novels stay on
  /// the fast eager path.
  ///
  /// 1.0.5 memory audit: lowered 12 MB -> 4 MB. The eager path holds the
  /// whole decompressed book (text + every image) in RAM, copies it out
  /// of the parse isolate, then copies it again into SQLite — peak heap
  /// tracks book size, which is exactly the reported "导入多大的书内存
  /// 就多大". A 4 MB+ EPUB is almost always image-heavy, so it now keeps
  /// only the original file and reads one chapter at a time.
  static const int lazyEpubThresholdBytes = 4 * 1024 * 1024;

  /// Absolute ceiling for one imported file (matches the native SAF
  /// copy limit). Beyond this the import is refused with a clear
  /// message instead of filling the disk / OOMing.
  static const int maxImportBytes = 600 * 1024 * 1024;

  /// Above this size hashing/parsing/compressing moves to a background
  /// isolate so importing never blocks UI frames (1.0.6 frame budget:
  /// even a 1 MB TXT parse + chapter compression is several frames of
  /// work on the UI isolate). TXT results cross back as flat encoded
  /// strings (EncodedParsedBook), not a block object graph.
  static const int txtIsolateThresholdBytes = 256 * 1024;

  /// Per-digest import locks, shared across ImportService instances.
  /// Concurrent imports of the same file (double-tap, duplicate picks)
  /// serialise here: the loser re-checks the shelf inside the lock and
  /// reports duplicate instead of racing the winner's stored file/row.
  static final Map<String, Future<void>> _digestLocks = {};

  static int _tempCounter = 0;

  static Future<T> _withDigestLock<T>(
    String digest,
    Future<T> Function() body,
  ) async {
    final previous = _digestLocks[digest] ?? Future<void>.value();
    final release = Completer<void>();
    // Stored for the next waiter to await; completed in finally below.
    final releaseFuture = release.future;
    _digestLocks[digest] = releaseFuture;
    try {
      await previous;
      return await body();
    } finally {
      release.complete();
      if (identical(_digestLocks[digest], releaseFuture)) {
        _digestLocks.remove(digest);
      }
    }
  }

  static Future<String> _digestOfBytes(Uint8List bytes) {
    if (bytes.length > txtIsolateThresholdBytes) {
      return Isolate.run(() => sha256.convert(bytes).toString());
    }
    return Future.value(sha256.convert(bytes).toString());
  }

  /// Raw errors go to the developer log only; the user gets a clean,
  /// category-specific message. (1.0.6 interpolated `$e` into the
  /// outcome message, the UI sanitiser recognised the technical
  /// text and replaced every distinct failure with the same generic
  /// “导入失败，请确认文件完整后重试”.)
  static void _logFailure(String context, Object error, StackTrace stack) {
    logMoliDegradation('import failed ($context)', error, stackTrace: stack);
  }

  static ImportOutcome _failedFromError(
    Object error,
    StackTrace stack,
    String context,
  ) {
    _logFailure(context, error, stack);
    if (error is BookImportException) {
      return ImportOutcome.failed(error.message, failureKind: error.kind);
    }
    if (error is FileSystemException) {
      // ENOSPC: copying a several-hundred-MB EPUB into app storage
      // on a full device is a storage problem, not a bad book.
      if (error.osError?.errorCode == 28) {
        return const ImportOutcome.failed(
          '设备存储空间不足，无法保存这本书，请清理空间后重试',
          failureKind: BookImportFailureKind.storage,
        );
      }
      return const ImportOutcome.failed(
        '文件无法读取，可能已被移动或所在位置不支持直接读取，请重新选择文件',
        failureKind: BookImportFailureKind.unreadable,
      );
    }
    if (error is TimeoutException) {
      return const ImportOutcome.failed(
        '读取文件超时，请确认文件在本机存储上后重试',
        failureKind: BookImportFailureKind.unreadable,
      );
    }
    // Errors crossing an isolate boundary can arrive wrapped, with
    // only their string form intact; classify by that, show none of it.
    final text = error.toString();
    if (text.contains('FileSystemException') ||
        text.contains('No such file') ||
        text.contains('Permission denied')) {
      return const ImportOutcome.failed(
        '文件无法读取，可能已被移动或所在位置不支持直接读取，请重新选择文件',
        failureKind: BookImportFailureKind.unreadable,
      );
    }
    if (error is FormatException ||
        text.contains('XmlParserException') ||
        text.contains('ArchiveException')) {
      return const ImportOutcome.failed(
        '文件解析失败，可能已损坏或不是完整的电子书文件，请确认文件完整后重试',
        failureKind: BookImportFailureKind.parse,
      );
    }
    return const ImportOutcome.failed(
      '导入时应用内处理出错，请重试；若反复出现，请把文件保存到本地存储后再导入',
      failureKind: BookImportFailureKind.unknown,
    );
  }

  /// app_settings key marking a shelved book whose stored content is
  /// damaged (lazy source file missing/truncated, or no chapters).
  /// Written by [reconcileLibrary]; cleared when the book is healed.
  /// Kept in settings so no schema change is needed.
  static String brokenBookSettingKey(String bookId) => 'book_broken:$bookId';

  /// Why [book] cannot be read as stored, or null when healthy.
  /// A lazy book is broken when its original file is gone or its size
  /// no longer matches what was recorded at import (a crash mid-copy
  /// leaves exactly that). An eager book is broken when it has no
  /// chapter rows at all.
  Future<String?> brokenReasonOf(Book book) async {
    // Book sources were removed and the v7 migration deletes online
    // books; a survivor is broken by definition (its sourcePath is a
    // remote URL, not a local file).
    if (book.format == 'online') return '在线书籍已随书源功能移除';
    final sourcePath = book.sourcePath;
    // 在线音视频 sourcePath 为链接，不查本地文件。
    if (sourcePath != null &&
        (sourcePath.startsWith('http://') ||
            sourcePath.startsWith('https://'))) {
      return null;
    }
    if (sourcePath != null) {
      if (sourceAccess.isExternalReference(sourcePath)) {
        // Referenced EPUB (1.0.6): the document lives in the user's
        // chosen location. Gone, unreadable (grant revoked) or a
        // different size than at import all mean "re-select the file
        // to heal" — progress and highlights stay on the shelf row.
        final check = await sourceAccess.check(sourcePath);
        if (!check.exists) return '原书文件已不在设备上，请重新选择文件恢复';
        if (!check.readable) return '原书文件授权已失效，请重新选择文件恢复';
        // check.size == 0 means the provider did not report a size,
        // not that the file is empty (1.0.7): only a counted read
        // proves emptiness, and a size mismatch is only meaningful
        // when both sides are actually known.
        if (book.sourceBytes > 0 &&
            check.size > 0 &&
            check.size != book.sourceBytes) {
          return '原书文件不完整（大小与导入时不一致），请重新选择文件恢复';
        }
        return null;
      }
      // 本地漫画图片目录：目录在且非空即健康。
      if (book.format == 'comic' && await Directory(sourcePath).exists()) {
        final hasPage = await Directory(sourcePath)
            .list()
            .any((e) => e is File);
        return hasPage ? null : '漫画图片已不在设备上';
      }
      final file = File(sourcePath);
      if (!await file.exists()) return '原书文件已不在设备上';
      final length = await file.length();
      if (length == 0) return '原书文件已损坏（大小为 0）';
      if (book.sourceBytes > 0 && length != book.sourceBytes) {
        return '原书文件不完整（大小与导入时不一致）';
      }
      return null;
    }
    final metas = await repository.getChapterMetas(book.id);
    return metas.isEmpty ? '章节数据缺失' : null;
  }

  Future<void> _markBroken(String bookId, String? reason) async {
    try {
      await repository.setSetting(brokenBookSettingKey(bookId), reason ?? '');
    } catch (error) {
      // Marking is best-effort; the import-time check re-derives it.
      logMoliDegradation(
        'mark broken book failed (book: $bookId)',
        error,
        level: 500,
      );
    }
  }

  /// Startup reconciliation between shelf rows and the books directory
  /// (crash self-healing, #3):
  ///
  /// * lazy books whose original file vanished/shrank are marked
  ///   broken (row, progress and highlights are kept; re-importing the
  ///   same file restores the original in place — see [_importLazyEpub]);
  /// * healthy books have any stale broken mark cleared;
  /// * files in [booksDirectory] that no shelf row references and that
  ///   are older than [orphanGrace] are deleted (temp copies and final
  ///   files orphaned by a crash between insert and rename). The grace
  ///   period protects an import running in another process/instance.
  ///
  /// Call once at startup, before imports begin. (Wiring lives in
  /// main/library controller; this service only provides the pass.)
  Future<ReconcileReport> reconcileLibrary({
    required Directory booksDirectory,
    Duration orphanGrace = const Duration(hours: 1),
  }) async {
    final shelf = await repository.listShelf();
    final referenced = <String>{};
    final broken = <String>[];
    for (final item in shelf) {
      final book = item.book;
      final sourcePath = book.sourcePath;
      if (sourcePath != null && !sourceAccess.isExternalReference(sourcePath)) {
        referenced.add(File(sourcePath).absolute.path);
      }
      final reason = await brokenReasonOf(book);
      if (reason != null) {
        broken.add(book.id);
        await _markBroken(book.id, reason);
      } else {
        await _markBroken(book.id, null);
      }
    }
    var orphansRemoved = 0;
    if (await booksDirectory.exists()) {
      final cutoff = DateTime.now().subtract(orphanGrace);
      await for (final entity in booksDirectory.list()) {
        if (entity is! File) continue;
        if (referenced.contains(entity.absolute.path)) continue;
        try {
          final stat = await entity.stat();
          if (stat.modified.isAfter(cutoff)) continue;
          await entity.delete();
          orphansRemoved++;
        } catch (error) {
          // Locked/vanished orphan: leave it for the next pass.
          logMoliDegradation(
            'orphan cleanup skipped one file',
            error,
            level: 500,
          );
        }
      }
    }
    return ReconcileReport(
      checkedBooks: shelf.length,
      brokenBookIds: broken,
      orphansRemoved: orphansRemoved,
    );
  }

  /// Deletes a book under the same per-digest lock imports use, so the
  /// row+file removal can never interleave with a re-import of the same
  /// file and delete the new copy's original (#4). Pass
  /// [expectedAddedAt] (the `addedAt` of the copy the user tapped
  /// delete on) to make a stale/double delete a no-op when the book on
  /// the shelf is already a newer re-import. Returns whether a book
  /// was deleted.
  ///
  /// Callers must use this instead of `repository.deleteBook` directly
  /// (library controller wiring).
  Future<bool> deleteBookSafely(String bookId, {int? expectedAddedAt}) {
    return _withDigestLock(bookId, () async {
      final existing = await repository.getBook(bookId);
      if (existing == null) return false;
      if (expectedAddedAt != null && existing.addedAt != expectedAddedAt) {
        return false;
      }
      await repository.deleteBook(bookId);
      await _markBroken(bookId, null);
      // The lazy-chapter worker may hold this book's archive (and
      // a duplicated fd for referenced books); evict it so the
      // descriptor is closed and no stale document can be served.
      unawaited(clearLazyEpubWorkerCache());
      return true;
    });
  }

  /// Deletes a broken shelf copy ahead of its re-import, first
  /// preserving progress/bookmarks/highlights as pending backup
  /// records. Deleting the row outright (the old behaviour on all
  /// four re-import paths) destroyed those records even though the
  /// same file was being re-shelved seconds later; the pending
  /// records backfill onto the fresh row in
  /// [_backfillPreservedRecords] (and, if this import then fails,
  /// on the next successful one). Rollback of a just-inserted row
  /// must NOT use this: it would overwrite the preserved pending
  /// records with the fresh row's empty ones.
  Future<void> _deleteBrokenPreservingRecords(String digest) async {
    await repository.preserveBookRecordsAsPending(digest);
    await repository.deleteBook(digest);
    await _markBroken(digest, null);
  }

  /// Backfills pending records (preserved from a broken copy, or
  /// waiting from a backup restore) onto newly shelved books.
  /// Best-effort: the import itself already succeeded, and the
  /// shelf refresh retries this after every import.
  Future<void> _backfillPreservedRecords() async {
    try {
      await repository.applyPendingBackupRecords();
    } catch (error, stack) {
      logMoliDegradation(
        'pending records backfill after import failed',
        error,
        stackTrace: stack,
      );
    }
  }

  static Future<ParsedBook> _parseEpubBytes(
    ImportFileData file,
    String digest,
  ) {
    // Above the threshold parsing (unzip + XML/HTML) runs in a
    // background isolate. Eager EPUBs up to the lazy threshold used to
    // parse synchronously on the UI isolate and freeze the shelf for
    // seconds. Only sendable locals are captured by the closure.
    if (file.bytes.length > txtIsolateThresholdBytes) {
      final bytes = file.bytes;
      final name = file.name;
      return Isolate.run(
        () => EpubParser.parse(bytes: bytes, fileName: name, fileHash: digest),
      );
    }
    return Future.value(
      EpubParser.parse(
        bytes: file.bytes,
        fileName: file.name,
        fileHash: digest,
      ),
    );
  }

  /// Markdown shares the TXT text size ceiling but uses its own parser
  /// (headings, lists, quotes, code, GFM tables, inline emphasis/links).
  /// Large files parse off the UI isolate, just like TXT/EPUB.
  static Future<ParsedBook> _parseMarkdownBytes(
    ImportFileData file,
    String digest,
  ) {
    if (file.bytes.length > txtIsolateThresholdBytes) {
      final bytes = file.bytes;
      final name = file.name;
      return Isolate.run(
        () => MarkdownParser.parse(
          bytes: bytes,
          fileName: name,
          fileHash: digest,
        ),
      );
    }
    return Future.value(
      MarkdownParser.parse(
        bytes: file.bytes,
        fileName: file.name,
        fileHash: digest,
      ),
    );
  }

  /// Large MOBI/AZW3 containers parse off the UI isolate like EPUB/TXT.
  /// Encryption and malformed Palmdoc/KF8 errors surface as the parser's
  /// typed [BookImportException], never as a crash on the UI thread.
  static Future<ParsedBook> _parseMobiBytes(
    ImportFileData file,
    String digest,
  ) {
    if (file.bytes.length > txtIsolateThresholdBytes) {
      final bytes = file.bytes;
      final name = file.name;
      return Isolate.run(
        () => MobiParser.parse(bytes: bytes, fileName: name, fileHash: digest),
      );
    }
    return Future.value(
      MobiParser.parse(
        bytes: file.bytes,
        fileName: file.name,
        fileHash: digest,
      ),
    );
  }

  /// Non-TXT eager formats go here; EPUB keeps its lazy-capable route.
  static Future<ParsedBook> _parseOtherBytes(
    ImportFileData file,
    String digest,
  ) {
    if (MarkdownParser.isSupportedFileName(file.name)) {
      return _parseMarkdownBytes(file, digest);
    }
    if (MobiParser.isMobiFileName(file.name)) {
      return _parseMobiBytes(file, digest);
    }
    return _parseEpubBytes(file, digest);
  }

  /// TXT parse + chapter encode/compress. Above the threshold this
  /// runs in a background isolate and returns flat encoded strings;
  /// the UI isolate never sees the block graph or pays JSON/gzip.
  static Future<EncodedParsedBook> _parseTxtBytes(
    ImportFileData file,
    String digest,
  ) {
    if (file.bytes.length > txtIsolateThresholdBytes) {
      final bytes = file.bytes;
      final name = file.name;
      return Isolate.run(
        () => TxtParser.parseEncoded(
          bytes: bytes,
          fileName: name,
          fileHash: digest,
        ),
      );
    }
    return Future.value(
      TxtParser.parseEncoded(
        bytes: file.bytes,
        fileName: file.name,
        fileHash: digest,
      ),
    );
  }

  /// Static so the isolate closure captures only sendable locals; a closure
  /// created in an instance method would drag `this` (and the database)
  /// into the isolate message.
  /// Lazy-index [path] in a background isolate. Indexing a several-
  /// hundred-MB EPUB scans the ZIP central directory and peeks at
  /// chapter heads; doing that on the UI isolate (the old
  /// _importLazyEpub did) freezes the shelf for the duration.
  static Future<EpubLazyIndex> _indexLazyInIsolate(
    String path,
    String displayName,
  ) {
    return Isolate.run(
      () => indexEpubFileLazily(File(path), fileName: displayName),
    );
  }

  /// Referenced TXT: read the bytes straight from the descriptor
  /// in the isolate — no transient copy at all (1.0.8).
  static Future<EncodedParsedBook> _parseTxtFdInIsolate(
    int fd,
    int size,
    String displayName,
    String digest,
  ) {
    return Isolate.run(() {
      final bytes = readAllFdBytes(fd, size);
      return TxtParser.parseEncoded(
        bytes: bytes,
        fileName: displayName,
        fileHash: digest,
      );
    });
  }

  static Future<EncodedParsedBook> _parseTxtFileInIsolate(
    String path,
    String displayName,
    String digest,
  ) {
    return Isolate.run(() {
      final bytes = File(path).readAsBytesSync();
      return TxtParser.parseEncoded(
        bytes: bytes,
        fileName: displayName,
        fileHash: digest,
      );
    });
  }

  /// Shelf check + parse + insert. Must be called under [_withDigestLock]
  /// for [digest]; [parse] runs only when the book is not already shelved.
  Future<ImportOutcome> _importParsed(
    String digest,
    Future<ParsedBook> Function() parse,
  ) async {
    final existing = await repository.getBook(digest);
    if (existing != null) {
      if (await brokenReasonOf(existing) == null) {
        return ImportOutcome.duplicate(existing.title);
      }
      // Broken shelf copy (crash-damaged): re-import overwrites it
      // instead of reporting "already on the shelf" forever. The row
      // goes first so the fresh insert cannot conflict; its
      // progress/bookmarks/highlights are preserved as pending
      // records first and backfilled onto the fresh row below.
      await _deleteBrokenPreservingRecords(digest);
    }
    final parsed = await parse();
    try {
      await repository.insertParsedBook(parsed);
    } catch (error) {
      logMoliDegradation(
        'insert parsed book conflict check (book: $digest)',
        error,
        level: 500,
      );
      // A primary-key conflict means another import (e.g. another process,
      // beyond the in-process lock) shelved it first: that is a duplicate,
      // not a failure. The insert is transactional, so a shelved row here
      // is complete.
      final raced = await repository.getBook(digest);
      if (raced != null) return ImportOutcome.duplicate(raced.title);
      rethrow;
    }
    await _backfillPreservedRecords();
    return ImportOutcome.imported(bookId: parsed.id, title: parsed.title);
  }

  /// TXT variant of [_importParsed]: chapters arrive pre-encoded and
  /// compressed from the parse isolate and are batch-inserted as-is.
  /// Must be called under [_withDigestLock] for [digest].
  Future<ImportOutcome> _importEncoded(
    String digest,
    Future<EncodedParsedBook> Function() parse,
  ) async {
    final existing = await repository.getBook(digest);
    if (existing != null) {
      if (await brokenReasonOf(existing) == null) {
        return ImportOutcome.duplicate(existing.title);
      }
      await _deleteBrokenPreservingRecords(digest);
    }
    final parsed = await parse();
    try {
      await repository.insertEncodedBook(parsed);
    } catch (error) {
      logMoliDegradation(
        'insert encoded book conflict check (book: $digest)',
        error,
        level: 500,
      );
      final raced = await repository.getBook(digest);
      if (raced != null) return ImportOutcome.duplicate(raced.title);
      rethrow;
    }
    await _backfillPreservedRecords();
    return ImportOutcome.imported(bookId: parsed.id, title: parsed.title);
  }

  // ---- 本地媒体（音频/视频/漫画）----
  // 一本书 + 一章落书架，format 即容器类型，章节 payload 与
  // 扩展容器同槽，打开直接进对应容器。音频/视频引用原文件
  // （SAF 长期授权）或落应用内副本；漫画图片解出落应用内
  // 目录（删书整目录清理）。

  String _mediaTitle(String displayName) {
    final base = p.basenameWithoutExtension(displayName).trim();
    return base.isEmpty ? '未命名文件' : base;
  }

  String _mediaPayload(String type, String ext, String locator) {
    final format = ext.startsWith('.') ? ext.substring(1) : ext;
    return '$type:${jsonEncode({'url': locator, 'format': format})}';
  }

  /// 重复检查后才 materialize（落副本/解图），重复不写文件。
  /// 须在 digest 锁内调用。
  Future<ImportOutcome> _importLocalMediaLocked({
    required String digest,
    required String displayName,
    required String type,
    required Future<({String sourcePath, String locator, String payload})>
    Function()
    materialize,
    required int sourceBytes,
  }) async {
    final existing = await repository.getBook(digest);
    if (existing != null && await brokenReasonOf(existing) == null) {
      return ImportOutcome.duplicate(existing.title);
    }
    if (existing != null) await _deleteBrokenPreservingRecords(digest);
    final m = await materialize();
    final title = _mediaTitle(displayName);
    await repository.insertLocalMediaBook(
      id: digest,
      title: title,
      format: type,
      fileName: p.basename(displayName),
      sourcePath: m.sourcePath,
      sourceBytes: sourceBytes,
      chapterTitle: title,
      locator: m.locator,
      payload: m.payload,
    );
    await _backfillPreservedRecords();
    return ImportOutcome.imported(bookId: digest, title: title);
  }

  Future<Directory> _localMediaDir(Directory booksDirectory) async {
    final dir = Directory(p.join(booksDirectory.path, 'local_media'));
    await dir.create(recursive: true);
    return dir;
  }

  /// 漫画图片落盘：cbz/zip 解出图片条目（自然序），单图原样。
  /// 返回图片目录与 comic payload。无图片条目明确报错。
  Future<({String sourcePath, String locator, String payload})>
  _materializeComic({
    required String digest,
    required String ext,
    required Uint8List bytes,
    required Directory booksDirectory,
  }) async {
    final mediaDir = await _localMediaDir(booksDirectory);
    final dir = Directory(p.join(mediaDir.path, digest));
    final imageExts = {
      '.jpg',
      '.jpeg',
      '.png',
      '.webp',
      '.gif',
      '.bmp',
      '.avif',
    };
    final pages = <({String name, Uint8List bytes})>[];
    if (ext == '.cbz' || ext == '.zip') {
      final archive = ZipDecoder().decodeBytes(bytes, verify: false);
      for (final entry in archive) {
        if (!entry.isFile) continue;
        final name = entry.name.replaceAll('\\', '/');
        if (name.startsWith('__MACOSX/')) continue;
        final e = p.extension(name).toLowerCase();
        if (!imageExts.contains(e)) continue;
        pages.add((name: name, bytes: Uint8List.fromList(entry.content)));
      }
      pages.sort((a, b) => _naturalCompare(a.name, b.name));
      if (pages.isEmpty) {
        throw BookImportException(
          '这个压缩包里没有漫画图片（JPG/PNG/WebP 等），无法作为漫画导入',
          kind: BookImportFailureKind.unsupported,
        );
      }
    } else {
      pages.add((name: 'page$ext', bytes: bytes));
    }
    if (await dir.exists()) await dir.delete(recursive: true);
    await dir.create(recursive: true);
    final urls = <String>[];
    for (var i = 0; i < pages.length; i++) {
      final e = p.extension(pages[i].name).toLowerCase();
      final file = File(
        p.join(dir.path, '${(i + 1).toString().padLeft(4, '0')}$e'),
      );
      await file.writeAsBytes(pages[i].bytes, flush: true);
      urls.add(file.path);
    }
    return (
      sourcePath: dir.path,
      locator: dir.path,
      payload:
          'comic:${jsonEncode([
            for (final u in urls) {'url': u},
          ])}',
    );
  }

  static int _naturalCompare(String a, String b) {
    final ra = RegExp(r'\d+|\D+')
        .allMatches(a)
        .map((m) => m.group(0)!)
        .toList();
    final rb = RegExp(r'\d+|\D+')
        .allMatches(b)
        .map((m) => m.group(0)!)
        .toList();
    for (var i = 0; i < ra.length && i < rb.length; i++) {
      final na = int.tryParse(ra[i]);
      final nb = int.tryParse(rb[i]);
      final c = (na != null && nb != null)
          ? na.compareTo(nb)
          : ra[i].compareTo(rb[i]);
      if (c != 0) return c;
    }
    return ra.length.compareTo(rb.length);
  }

  Future<List<ImportOutcome>> importFiles(
    Iterable<ImportFileData> files, {
    Directory? booksDirectory,
    ImportProgressCallback? onProgress,
  }) async {
    final list = files.toList(growable: false);
    final results = <ImportOutcome>[];
    for (var i = 0; i < list.length; i++) {
      results.add(
        await importFileData(
          list[i],
          booksDirectory: booksDirectory,
          progressIndex: i + 1,
          progressTotal: list.length,
          onProgress: onProgress,
        ),
      );
    }
    return results;
  }

  /// Bytes-path import. Callers that already hold the file in RAM
  /// (picker fallback) should pass [booksDirectory] so an EPUB above
  /// [lazyEpubThresholdBytes] is staged to disk and indexed lazily
  /// instead of materialising the whole decompressed book; without it
  /// the eager parse is still bounded by the 128 MB archive budget.
  /// Prefer [importNativeFile] whenever a real file exists — it never
  /// loads the book into memory at all.
  Future<ImportOutcome> importFileData(
    ImportFileData file, {
    Directory? booksDirectory,
    int progressIndex = 1,
    int progressTotal = 1,
    ImportProgressCallback? onProgress,
  }) {
    return _withProgress(
      name: file.name,
      index: progressIndex,
      total: progressTotal,
      onProgress: onProgress,
      body: () => _importFileDataBody(file, booksDirectory: booksDirectory),
    );
  }

  Future<ImportOutcome> _importFileDataBody(
    ImportFileData file, {
    Directory? booksDirectory,
  }) async {
    try {
      if (file.bytes.isEmpty) {
        return const ImportOutcome.failed(
          '文件是空的',
          failureKind: BookImportFailureKind.empty,
        );
      }
      if (file.bytes.length > maxImportBytes) {
        return ImportOutcome.failed(
          '文件太大了（超过 ${maxImportBytes ~/ (1024 * 1024)} MB），已停止导入',
          failureKind: BookImportFailureKind.tooLarge,
        );
      }
      final ext = p.extension(file.name).toLowerCase();
      final mediaType = localMediaTypeForExtension(ext);
      if (!isSupportedBookExtension(ext) && mediaType == null) {
        return ImportOutcome.failed(
          '暂不支持「${p.basename(file.name)}」，$kUnsupportedLocalFileMessage',
          failureKind: BookImportFailureKind.unsupported,
        );
      }
      if (mediaType != null) {
        if (booksDirectory == null) {
          return const ImportOutcome.failed(
            '本地媒体需要应用存储目录，当前环境无法导入',
            failureKind: BookImportFailureKind.storage,
          );
        }
        final digest = await _digestOfBytes(file.bytes);
        return await _withDigestLock(
          digest,
          () => _importLocalMediaLocked(
            digest: digest,
            displayName: file.name,
            type: mediaType,
            sourceBytes: file.bytes.length,
            materialize: () async {
              if (mediaType == 'comic') {
                return _materializeComic(
                  digest: digest,
                  ext: ext,
                  bytes: file.bytes,
                  booksDirectory: booksDirectory,
                );
              }
              final dir = await _localMediaDir(booksDirectory);
              final dest = File(p.join(dir.path, '$digest$ext'));
              await dest.writeAsBytes(file.bytes, flush: true);
              return (
                sourcePath: dest.path,
                locator: dest.path,
                payload: _mediaPayload(mediaType, ext, dest.path),
              );
            },
          ),
        );
      }
      if (ext == '.txt' && file.bytes.length > TxtParser.maxBytes) {
        return ImportOutcome.failed(
          '这个 TXT 太大了（约 ${(file.bytes.length / (1024 * 1024)).round()} MB），'
          '超过 ${TxtParser.maxBytes ~/ (1024 * 1024)} MB 上限，为避免内存不足已停止导入',
          failureKind: BookImportFailureKind.tooLarge,
        );
      }
      if (MarkdownParser.isSupportedFileName(file.name) &&
          file.bytes.length > MarkdownParser.maxBytes) {
        return ImportOutcome.failed(
          '这个 Markdown 文件太大了（约 ${(file.bytes.length / (1024 * 1024)).round()} MB），'
          '超过 ${MarkdownParser.maxBytes ~/ (1024 * 1024)} MB 上限，为避免内存不足已停止导入',
          failureKind: BookImportFailureKind.tooLarge,
        );
      }
      final digest = await _digestOfBytes(file.bytes);
      if (ext == '.epub' &&
          booksDirectory != null &&
          file.bytes.length > lazyEpubThresholdBytes) {
        return await _withDigestLock(digest, () async {
          await booksDirectory.create(recursive: true);
          final staging = File(
            p.join(
              booksDirectory.path,
              '.incoming-$digest-${_tempCounter++}.epub',
            ),
          );
          try {
            await staging.writeAsBytes(file.bytes, flush: true);
            return await _importLazyEpub(
              file: staging,
              displayName: file.name,
              booksDirectory: booksDirectory,
              digest: digest,
            );
          } finally {
            // The write itself is inside the try: an ENOSPC mid-write
            // used to strand a partial .incoming-*.epub until the
            // orphan sweep's grace period expired.
            await _deleteQuietly(staging);
          }
        });
      }
      return await _withDigestLock(
        digest,
        () => ext == '.txt'
            ? _importEncoded(digest, () => _parseTxtBytes(file, digest))
            : _importParsed(digest, () => _parseOtherBytes(file, digest)),
      );
    } catch (e, stack) {
      return _failedFromError(e, stack, 'importFileData');
    }
  }

  Future<void> _deleteQuietly(File file) async {
    try {
      if (await file.exists()) await file.delete();
    } catch (error) {
      // Best-effort cleanup of our own incoming copy.
      logMoliDegradation('incoming copy cleanup failed', error, level: 500);
    }
  }

  /// Native/Android streaming import from a private temporary copy created by
  /// our SAF picker. The file is never loaded into memory as a whole here:
  /// hashing streams chunks, large EPUBs are lazily indexed and the original
  /// is moved into the app's books directory as the single persistent copy.
  Future<ImportOutcome> importNativeFile({
    required File file,
    required String displayName,
    required Directory booksDirectory,
    int progressIndex = 1,
    int progressTotal = 1,
    ImportProgressCallback? onProgress,
  }) {
    return _withProgress(
      name: displayName,
      index: progressIndex,
      total: progressTotal,
      onProgress: onProgress,
      body: () => _importNativeFileBody(
        file: file,
        displayName: displayName,
        booksDirectory: booksDirectory,
      ),
    );
  }

  Future<ImportOutcome> _importNativeFileBody({
    required File file,
    required String displayName,
    required Directory booksDirectory,
  }) async {
    try {
      if (!await file.exists()) {
        return const ImportOutcome.failed(
          '所选文件已不在设备上，请重新选择文件',
          failureKind: BookImportFailureKind.unreadable,
        );
      }
      final size = await file.length();
      if (size == 0) {
        await _deleteQuietly(file);
        return const ImportOutcome.failed(
          '文件是空的',
          failureKind: BookImportFailureKind.empty,
        );
      }
      final ext = p.extension(displayName).toLowerCase();
      final mediaType = localMediaTypeForExtension(ext);
      if (!isSupportedBookExtension(ext) && mediaType == null) {
        await _deleteQuietly(file);
        return ImportOutcome.failed(
          '暂不支持「${p.basename(displayName)}」，$kUnsupportedLocalFileMessage',
          failureKind: BookImportFailureKind.unsupported,
        );
      }
      if (size > maxImportBytes) {
        await _deleteQuietly(file);
        return ImportOutcome.failed(
          '文件太大了（约 ${(size / (1024 * 1024)).round()} MB，'
          '超过 ${maxImportBytes ~/ (1024 * 1024)} MB 上限），已停止导入',
          failureKind: BookImportFailureKind.tooLarge,
        );
      }
      if (ext == '.txt' && size > TxtParser.maxBytes) {
        await _deleteQuietly(file);
        return ImportOutcome.failed(
          '这个 TXT 太大了（约 ${(size / (1024 * 1024)).round()} MB），'
          '超过 ${TxtParser.maxBytes ~/ (1024 * 1024)} MB 上限，为避免内存不足已停止导入。'
          '可以把文件拆成几部分再分别导入',
          failureKind: BookImportFailureKind.tooLarge,
        );
      }
      if (MarkdownParser.isSupportedFileName(displayName) &&
          size > MarkdownParser.maxBytes) {
        await _deleteQuietly(file);
        return ImportOutcome.failed(
          '这个 Markdown 文件太大了（约 ${(size / (1024 * 1024)).round()} MB），'
          '超过 ${MarkdownParser.maxBytes ~/ (1024 * 1024)} MB 上限，为避免内存不足已停止导入。'
          '可以把文件拆成几部分再分别导入',
          failureKind: BookImportFailureKind.tooLarge,
        );
      }
      final digest = (await sha256.bind(file.openRead()).first).toString();
      if (mediaType != null) {
        final outcome = await _withDigestLock(
          digest,
          () => _importLocalMediaLocked(
            digest: digest,
            displayName: displayName,
            type: mediaType,
            sourceBytes: size,
            materialize: () async {
              if (mediaType == 'comic') {
                return _materializeComic(
                  digest: digest,
                  ext: ext,
                  bytes: await file.readAsBytes(),
                  booksDirectory: booksDirectory,
                );
              }
              final dir = await _localMediaDir(booksDirectory);
              final dest = File(p.join(dir.path, '$digest$ext'));
              try {
                await file.rename(dest.path);
              } on FileSystemException {
                await file.copy(dest.path);
              }
              return (
                sourcePath: dest.path,
                locator: dest.path,
                payload: _mediaPayload(mediaType, ext, dest.path),
              );
            },
          ),
        );
        await _deleteQuietly(file);
        return outcome;
      }
      // The streamed digest is reused below; the file is never re-hashed.
      final outcome = await _withDigestLock(digest, () async {
        if (ext == '.epub' && size > lazyEpubThresholdBytes) {
          return _importLazyEpub(
            file: file,
            displayName: displayName,
            booksDirectory: booksDirectory,
            digest: digest,
          );
        }
        if (ext == '.txt' && size > txtIsolateThresholdBytes) {
          // Parse + encode/compress in a background isolate straight
          // from the temp file, so neither the bytes nor the parse
          // touch the UI isolate. The temp copy is deleted by the
          // caller after import: no original is retained for TXT.
          final path = file.path;
          return _importEncoded(
            digest,
            () => _parseTxtFileInIsolate(path, displayName, digest),
          );
        }
        if (ext == '.txt') {
          return _importEncoded(digest, () async {
            final bytes = await file.readAsBytes();
            return _parseTxtBytes(
              ImportFileData(name: displayName, bytes: bytes),
              digest,
            );
          });
        }
        return _importParsed(digest, () async {
          final bytes = await file.readAsBytes();
          return _parseOtherBytes(
            ImportFileData(name: displayName, bytes: bytes),
            digest,
          );
        });
      });
      await _deleteQuietly(file);
      return outcome;
    } catch (e, stack) {
      await _deleteQuietly(file);
      return _failedFromError(e, stack, 'importNativeFile');
    }
  }

  /// Imports a document that stays where the user put it (1.0.6
  /// storage governance). [uri] is a SAF `content://` URI the app
  /// holds a persistable read permission for — from the in-app picker
  /// (ACTION_OPEN_DOCUMENT) or from the third-party save flow, where
  /// the user chose the save location and the saved document is
  /// referenced from there.
  ///
  /// * EPUB: indexed lazily and referenced by URI at any size; the
  ///   original is not copied into app storage. Chapters are read
  ///   from the document on demand (see LibraryRepository). A 231 MB
  ///   EPUB therefore never touches the 128 MB eager budget — lazy
  ///   indexing reads only container/OPF/nav/cover, and the single
  ///   file ceiling is [maxImportBytes] (600 MB).
  /// * TXT: parsed (in a background isolate) and stored compressed
  ///   in SQLite; no original copy is retained. The user's file is
  ///   only read.
  ///
  /// A document that cannot be read in place is not copied into app
  /// storage as a hidden fallback. The import fails with guidance to
  /// save/re-select the book in a local location. [booksDirectory] is
  /// kept for source compatibility with older callers; it is no longer
  /// used to retain an app-private copy here. Re-importing the original
  /// of a copy-backed book from an older version still migrates it to a
  /// reference and deletes the old copy.
  ///
  /// Dedupe is by content digest, exactly like the copy-based paths:
  /// re-importing the same file reports duplicate, and importing the
  /// file of a broken referenced book heals it in place.
  Future<ImportOutcome> importReferencedBook({
    required String uri,
    required String displayName,
    Directory? booksDirectory,
    int progressIndex = 1,
    int progressTotal = 1,
    ImportProgressCallback? onProgress,
  }) {
    return _withProgress(
      name: displayName,
      index: progressIndex,
      total: progressTotal,
      onProgress: onProgress,
      body: () => _importReferencedBookBody(
        uri: uri,
        displayName: displayName,
        booksDirectory: booksDirectory,
      ),
    );
  }

  Future<ImportOutcome> _importReferencedBookBody({
    required String uri,
    required String displayName,
    Directory? booksDirectory,
  }) async {
    try {
      final ext = p.extension(displayName).toLowerCase();
      final mediaType = localMediaTypeForExtension(ext);
      if (!isSupportedBookExtension(ext) && mediaType == null) {
        return ImportOutcome.failed(
          '暂不支持「${p.basename(displayName)}」，$kUnsupportedLocalFileMessage',
          failureKind: BookImportFailureKind.unsupported,
        );
      }
      final check = await sourceAccess.check(uri);
      if (!check.exists || !check.readable) {
        return const ImportOutcome.failed(
          '原书文件已不在设备上或授权已失效，请重新选择文件',
          failureKind: BookImportFailureKind.unreadable,
        );
      }
      // A declared size over the ceiling is rejected before hashing
      // hundreds of MB. A declared size of 0 is NOT emptiness: some
      // providers omit SIZE for large files, and 1.0.6 rejected those
      // books as “文件是空的” without reading a byte. Emptiness and
      // the real size come from the counted hashing pass below.
      if (check.size > maxImportBytes) {
        return ImportOutcome.failed(
          '文件太大了（约 ${(check.size / (1024 * 1024)).round()} MB，'
          '超过 ${maxImportBytes ~/ (1024 * 1024)} MB 上限），已停止导入',
          failureKind: BookImportFailureKind.tooLarge,
        );
      }
      final digestResult = await sourceAccess.sha256WithSize(uri);
      if (!digestResult.isSuccess) {
        return switch (digestResult.error) {
          ExternalDigestError.empty => const ImportOutcome.failed(
            '文件是空的',
            failureKind: BookImportFailureKind.empty,
          ),
          ExternalDigestError.tooLarge => ImportOutcome.failed(
            '文件太大了（超过 ${maxImportBytes ~/ (1024 * 1024)} MB 上限），已停止导入',
            failureKind: BookImportFailureKind.tooLarge,
          ),
          _ => const ImportOutcome.failed(
            '无法读取所选文件，可能已被移动或授权已失效，请重新选择文件',
            failureKind: BookImportFailureKind.unreadable,
          ),
        };
      }
      final digest = digestResult.digest!;
      // Authoritative size: bytes counted while hashing, else the
      // declared size, else 0 = unknown (never “empty”).
      final size = digestResult.size ?? check.size;
      if (size > maxImportBytes) {
        return ImportOutcome.failed(
          '文件太大了（约 ${(size / (1024 * 1024)).round()} MB，'
          '超过 ${maxImportBytes ~/ (1024 * 1024)} MB 上限），已停止导入',
          failureKind: BookImportFailureKind.tooLarge,
        );
      }
      if (ext == '.txt' && size > TxtParser.maxBytes) {
        return ImportOutcome.failed(
          '这个 TXT 太大了（约 ${(size / (1024 * 1024)).round()} MB），'
          '超过 ${TxtParser.maxBytes ~/ (1024 * 1024)} MB 上限，为避免内存不足已停止导入',
          failureKind: BookImportFailureKind.tooLarge,
        );
      }
      if (MarkdownParser.isSupportedFileName(displayName) &&
          size > MarkdownParser.maxBytes) {
        return ImportOutcome.failed(
          '这个 Markdown 文件太大了（约 ${(size / (1024 * 1024)).round()} MB），'
          '超过 ${MarkdownParser.maxBytes ~/ (1024 * 1024)} MB 上限，为避免内存不足已停止导入',
          failureKind: BookImportFailureKind.tooLarge,
        );
      }
      return await _withDigestLock(digest, () async {
        final existing = await repository.getBook(digest);
        final existingHealthy =
            existing != null && await brokenReasonOf(existing) == null;
        // Copy-to-reference migration (1.0.8): a healthy EPUB still
        // backed by an app-private copy (the 1.0.7 fallback, or a
        // pre-1.0.6 import) is NOT a duplicate when the user picks
        // the original again — repoint the row at the document and
        // delete the copy, freeing its bytes. Only lazy rows (with
        // chapter metas) migrate in place; anything else keeps the
        // duplicate answer so records are never put at risk.
        final migratesCopy =
            existingHealthy &&
            ext == '.epub' &&
            existing.sourcePath != null &&
            !sourceAccess.isExternalReference(existing.sourcePath!) &&
            (await repository.getChapterMetas(digest)).isNotEmpty;
        if (existingHealthy && !migratesCopy) {
          // The picker took a persistable grant for this document;
          // if the shelf references a different document (or a
          // copy), this grant would leak a limited system slot.
          if (existing.sourcePath != uri) {
            await sourceAccess.releasePersistable(uri);
          }
          return ImportOutcome.duplicate(existing.title);
        }
        if (mediaType != null) {
          // 音频/视频引用原文件播放（长期授权已由调用方取得）；
          // 漫画图片解出落应用内目录后释放授权。
          return _importLocalMediaLocked(
            digest: digest,
            displayName: displayName,
            type: mediaType,
            sourceBytes: size,
            materialize: () async {
              if (mediaType == 'comic') {
                if (booksDirectory == null) {
                  throw BookImportException(
                    '本地漫画需要应用存储目录，当前环境无法导入',
                    kind: BookImportFailureKind.storage,
                  );
                }
                final tempPath = await sourceAccess.copyToTemp(
                  uri,
                  displayName,
                );
                if (tempPath == null) {
                  throw BookImportException(
                    '无法读取所选文件，可能已被移动或授权已失效，请重新选择文件',
                    kind: BookImportFailureKind.unreadable,
                  );
                }
                final temp = File(tempPath);
                try {
                  final m = await _materializeComic(
                    digest: digest,
                    ext: ext,
                    bytes: await temp.readAsBytes(),
                    booksDirectory: booksDirectory,
                  );
                  await sourceAccess.releasePersistable(uri);
                  return m;
                } finally {
                  await _deleteQuietly(temp);
                }
              }
              return (
                sourcePath: uri,
                locator: uri,
                payload: _mediaPayload(mediaType, ext, uri),
              );
            },
          );
        }
        if (ext == '.txt') {
          // _importEncoded re-checks the shelf under the lock and
          // replaces a broken row; a healthy row was handled above.
          return _importReferencedTxt(
            uri: uri,
            displayName: displayName,
            digest: digest,
            size: size,
          );
        }
        if (ext != '.epub') {
          return _importReferencedEager(
            uri: uri,
            displayName: displayName,
            digest: digest,
          );
        }
        try {
          return await _importReferencedEpub(
            uri: uri,
            displayName: displayName,
            digest: digest,
            size: size,
            existing: existing,
          );
        } on _ReferencedAccessFailure catch (failure) {
          return ImportOutcome.failed(
            '${failure.message}，请把 EPUB 保存到本地存储后再导入',
            failureKind: BookImportFailureKind.unreadable,
          );
        }
      });
    } catch (e, stack) {
      return _failedFromError(e, stack, 'importReferencedBook');
    }
  }

  /// Reference-first EPUB import. Throws [_ReferencedAccessFailure]
  /// when the document cannot be read in place (fallback-eligible);
  /// parse/budget failures propagate as [BookImportException] and
  /// leave any existing broken row untouched, because the index is
  /// validated before the shelf is modified.
  Future<ImportOutcome> _importReferencedEpub({
    required String uri,
    required String displayName,
    required String digest,
    required int size,
    required Book? existing,
  }) async {
    final fd = await sourceAccess.openFd(uri);
    if (fd == null || !fd.seekable) {
      if (fd != null) await sourceAccess.closeFd(fd.fd);
      throw const _ReferencedAccessFailure('这个文件所在的位置不支持按章读取');
    }
    final EpubLazyIndex index;
    try {
      // Indexing reads only container/OPF/nav/cover; do it in a
      // background isolate so import never blocks UI frames. The
      // descriptor is process-wide and read with pread in the
      // isolate while the native side holds it open here — the
      // document is never reopened by path and never copied
      // (1.0.8; the /proc/self/fd reopen was the device failure
      // behind the 1.0.7 copy fallback).
      final descriptor = fd.fd;
      final byteSize = fd.size > size ? fd.size : size;
      index = await Isolate.run(
        () => indexEpubFdLazily(
          descriptor,
          size: byteSize,
          fileName: displayName,
        ),
      );
    } on BookImportException catch (e) {
      if (e.kind == BookImportFailureKind.unreadable) {
        throw _ReferencedAccessFailure(e.message);
      }
      rethrow;
    } on FileSystemException {
      throw const _ReferencedAccessFailure('这个文件所在的位置不支持直接读取');
    } catch (e) {
      // Isolate-wrapped filesystem errors arrive as plain errors
      // whose string form still names the cause.
      final text = e.toString();
      if (text.contains('FileSystemException') ||
          text.contains('No such file') ||
          text.contains('Permission denied')) {
        throw const _ReferencedAccessFailure('这个文件所在的位置不支持直接读取');
      }
      rethrow;
    } finally {
      await sourceAccess.closeFd(fd.fd);
    }
    if (existing != null) {
      // Broken copy of this very file. A lazy/referenced row with
      // chapter metas heals in place (progress, bookmarks and
      // highlights untouched); an eager row without metas is
      // replaced by the fresh lazy insert below.
      final metas = await repository.getChapterMetas(digest);
      if (existing.sourcePath != null && metas.isNotEmpty) {
        final oldSource = existing.sourcePath!;
        var freedBytes = 0;
        if (!sourceAccess.isExternalReference(oldSource)) {
          try {
            freedBytes = await File(oldSource).length();
          } catch (error) {
            logMoliDegradation(
              'measure replaced copy failed (book: $digest)',
              error,
              level: 500,
            );
            freedBytes = existing.sourceBytes;
          }
        }
        await _replaceBookSource(existing, newSource: uri, size: size);
        return ImportOutcome.imported(
          bookId: digest,
          title: existing.title,
          message: freedBytes > 0
              ? '已改为直接引用手机里的原文件，应用内副本已删除，'
                    '释放约 ${(freedBytes / 1048576).toStringAsFixed(1)} MB'
              : null,
        );
      }
      await _deleteBrokenPreservingRecords(digest);
    }
    try {
      await repository.insertLazyEpub(
        id: digest,
        index: index,
        sourcePath: uri,
        sourceBytes: size,
      );
    } catch (error) {
      logMoliDegradation(
        'insert lazy EPUB conflict check (book: $digest)',
        error,
        level: 500,
      );
      final raced = await repository.getBook(digest);
      if (raced != null) return ImportOutcome.duplicate(raced.title);
      rethrow;
    }
    await _backfillPreservedRecords();
    return ImportOutcome.imported(bookId: digest, title: index.title);
  }

  /// Points [book] at [newSource] and cleans up the replaced source:
  /// a legacy app-private copy named for this digest is deleted, a
  /// replaced external reference's grant is released. Never touches
  /// an arbitrary path or the user's file.
  Future<void> _replaceBookSource(
    Book book, {
    required String newSource,
    required int size,
  }) async {
    final oldSource = book.sourcePath;
    await repository.updateBookSource(
      book.id,
      sourcePath: newSource,
      sourceBytes: size,
    );
    // 本地音视频重新关联：播放 payload 同步新地址（locator
    // 保持原值，缓存按 locator 定位章节行）。
    if (book.format == 'audio' || book.format == 'video') {
      final ext = p.extension(book.fileName).toLowerCase();
      await repository.storeExtensionChapterCache(
        book.id,
        0,
        _mediaPayload(book.format, ext, newSource),
        0,
      );
    }
    await _markBroken(book.id, null);
    if (oldSource == null || oldSource == newSource) return;
    if (!sourceAccess.isExternalReference(oldSource) &&
        p.basename(oldSource).contains(book.id)) {
      await _deleteQuietly(File(oldSource));
    } else if (sourceAccess.isExternalReference(oldSource)) {
      await sourceAccess.releasePersistable(oldSource);
    }
  }

  /// Markdown/MOBI/AZW3 are eager formats (no per-chapter lazy index), so
  /// a referenced pick only needs a transient private copy for parsing.
  /// The copy is always deleted and no grant/source is retained.
  Future<ImportOutcome> _importReferencedEager({
    required String uri,
    required String displayName,
    required String digest,
  }) async {
    final tempPath = await sourceAccess.copyToTemp(uri, displayName);
    if (tempPath == null) {
      return const ImportOutcome.failed(
        '无法读取所选文件，可能已被移动或授权已失效，请重新选择文件',
        failureKind: BookImportFailureKind.unreadable,
      );
    }
    final temp = File(tempPath);
    try {
      final bytes = await temp.readAsBytes();
      final outcome = await _importParsed(
        digest,
        () => _parseOtherBytes(
          ImportFileData(name: displayName, bytes: bytes),
          digest,
        ),
      );
      if (outcome.isSuccess) await sourceAccess.releasePersistable(uri);
      return outcome;
    } finally {
      await _deleteQuietly(temp);
    }
  }

  Future<ImportOutcome> _importReferencedTxt({
    required String uri,
    required String displayName,
    required String digest,
    required int size,
  }) async {
    final fd = await sourceAccess.openFd(uri);
    final byteSize = fd == null ? 0 : (fd.size > size ? fd.size : size);
    if (fd != null && fd.seekable && byteSize > 0) {
      try {
        return await _importEncoded(
          digest,
          () => _parseTxtFdInIsolate(fd.fd, byteSize, displayName, digest),
        );
      } on BookImportException catch (e) {
        // Parse/encoding failures are final; only an unreadable
        // descriptor falls through to the copy below.
        if (e.kind != BookImportFailureKind.unreadable) rethrow;
      } on FileSystemException {
        // Descriptor unreadable in place: transient-copy parse.
      } catch (e) {
        final text = e.toString();
        if (!text.contains('FileSystemException') &&
            !text.contains('No such file') &&
            !text.contains('Permission denied')) {
          rethrow;
        }
      } finally {
        await sourceAccess.closeFd(fd.fd);
      }
      logMoliDegradation(
        'referenced TXT unreadable via descriptor (book: $digest); '
            'parsing from a transient copy instead',
        'descriptor read failed',
      );
    } else if (fd != null) {
      await sourceAccess.closeFd(fd.fd);
    }
    // Non-seekable provider (or unreadable descriptor): stream one
    // transient private copy for parsing, delete it right after.
    // Nothing is retained.
    final tempPath = await sourceAccess.copyToTemp(uri, displayName);
    if (tempPath == null) {
      return const ImportOutcome.failed(
        '无法读取所选文件，可能已被移动或授权已失效，请重新选择文件',
        failureKind: BookImportFailureKind.unreadable,
      );
    }
    final temp = File(tempPath);
    try {
      return await _importEncoded(
        digest,
        () => _parseTxtFileInIsolate(tempPath, displayName, digest),
      );
    } finally {
      await _deleteQuietly(temp);
    }
  }

  /// Re-select recovery for a broken referenced/lazy book (1.0.6):
  /// the user picks the file again (it moved, or the grant lapsed),
  /// we verify it is byte-identical to the shelved book by digest,
  /// then point the row at the new document. Progress, bookmarks and
  /// highlights are preserved because the row itself never changes.
  /// A different file (different digest) is refused so records can
  /// never silently attach to the wrong edition.
  Future<ImportOutcome> rebindBookSource({
    required String bookId,
    required String uri,
    required String displayName,
    Directory? booksDirectory,
    int progressIndex = 1,
    int progressTotal = 1,
    ImportProgressCallback? onProgress,
  }) {
    return _withProgress(
      name: displayName,
      index: progressIndex,
      total: progressTotal,
      onProgress: onProgress,
      body: () => _rebindBookSourceBody(
        bookId: bookId,
        uri: uri,
        displayName: displayName,
        booksDirectory: booksDirectory,
      ),
    );
  }

  Future<ImportOutcome> _rebindBookSourceBody({
    required String bookId,
    required String uri,
    required String displayName,
    Directory? booksDirectory,
  }) async {
    try {
      final book = await repository.getBook(bookId);
      if (book == null) {
        return const ImportOutcome.failed(
          '这本书已不在书架上',
          failureKind: BookImportFailureKind.unknown,
        );
      }
      final check = await sourceAccess.check(uri);
      if (!check.exists || !check.readable) {
        return const ImportOutcome.failed(
          '所选文件无法读取，可能已被移动或授权已失效，请重新选择文件',
          failureKind: BookImportFailureKind.unreadable,
        );
      }
      // Counted bytes, not the declared size: a provider reporting
      // SIZE=0 must not make a good file look empty (1.0.7).
      final digestResult = await sourceAccess.sha256WithSize(uri);
      if (!digestResult.isSuccess) {
        return switch (digestResult.error) {
          ExternalDigestError.empty => const ImportOutcome.failed(
            '所选文件是空的，未做修改',
            failureKind: BookImportFailureKind.empty,
          ),
          ExternalDigestError.tooLarge => const ImportOutcome.failed(
            '所选文件太大了，未做修改',
            failureKind: BookImportFailureKind.tooLarge,
          ),
          _ => const ImportOutcome.failed(
            '所选文件无法读取，请重新选择文件',
            failureKind: BookImportFailureKind.unreadable,
          ),
        };
      }
      if (digestResult.digest != bookId) {
        return const ImportOutcome.failed(
          '所选文件与书架上的这本书不一致（内容不同），未做修改',
          failureKind: BookImportFailureKind.parse,
        );
      }
      final size = digestResult.size ?? check.size;
      return await _withDigestLock(bookId, () async {
        final current = await repository.getBook(bookId);
        if (current == null) {
          return const ImportOutcome.failed(
            '这本书已不在书架上',
            failureKind: BookImportFailureKind.unknown,
          );
        }
        final healed = await _rebindLocked(
          current,
          uri: uri,
          displayName: displayName,
          size: size,
        );
        if (healed != null) {
          // Source document changed: drop any cached lazy archive
          // (and its duplicated fd) for the old document.
          unawaited(clearLazyEpubWorkerCache());
          return healed;
        }
        // Cannot be read in place: do not heal by quietly retaining an
        // app-private copy. The verified-row state is unchanged.
        return const ImportOutcome.failed(
          '这个文件所在的位置不支持按章读取，请把文件保存到本地存储后再试',
          failureKind: BookImportFailureKind.unreadable,
        );
      });
    } catch (e, stack) {
      final outcome = _failedFromError(e, stack, 'rebindBookSource');
      // Keep the recovery context in the wording without losing the
      // distinguishable category.
      return ImportOutcome.failed(
        '恢复失败：${outcome.message}',
        failureKind: outcome.failureKind,
      );
    }
  }

  /// Shared rebind body. Caller holds the digest lock and has already
  /// verified the digest. Returns null when the document cannot be
  /// read lazily (non-seekable provider).
  Future<ImportOutcome?> _rebindLocked(
    Book book, {
    required String uri,
    required String displayName,
    required int size,
  }) async {
    if (book.format == 'epub') {
      final fd = await sourceAccess.openFd(uri);
      if (fd == null || !fd.seekable) {
        if (fd != null) await sourceAccess.closeFd(fd.fd);
        return null;
      }
      try {
        // Validate the document still indexes before repointing,
        // reading the descriptor in place (never by path).
        final descriptor = fd.fd;
        final byteSize = fd.size > size ? fd.size : size;
        await Isolate.run(
          () => indexEpubFdLazily(
            descriptor,
            size: byteSize,
            fileName: displayName,
          ),
        );
      } on BookImportException catch (e) {
        if (e.kind == BookImportFailureKind.unreadable) return null;
        rethrow;
      } on FileSystemException {
        return null;
      } finally {
        await sourceAccess.closeFd(fd.fd);
      }
    }
    await _replaceBookSource(book, newSource: uri, size: size);
    return ImportOutcome.imported(bookId: book.id, title: book.title);
  }

  /// Moves [from] onto [to] (rename, falling back to copy+delete across
  /// filesystems). [to] may already exist (a damaged original being
  /// replaced); rename overwrites atomically on POSIX/Android.
  Future<void> _moveIntoPlace(File from, File to) async {
    try {
      await from.rename(to.path);
      return;
    } catch (error) {
      // Fall through to copy.
      logMoliDegradation(
        'rename into place failed, copying instead',
        error,
        level: 500,
      );
    }
    await from.copy(to.path);
    await _deleteQuietly(from);
  }

  /// Lazy EPUB import under the digest lock. The incoming copy is moved
  /// to a unique temp name in the books directory, indexed there,
  /// shelved, and only then renamed to its final name. A crash between
  /// insert and rename leaves a row pointing at a missing file:
  /// [reconcileLibrary] marks it broken and re-importing the same file
  /// restores the original in place below (same digest = same bytes,
  /// so progress/highlights survive). Cleanup only ever deletes files
  /// this call created, or a verified orphan of the same digest.
  Future<ImportOutcome> _importLazyEpub({
    required File file,
    required String displayName,
    required Directory booksDirectory,
    required String digest,
  }) async {
    final existing = await repository.getBook(digest);
    if (existing != null) {
      final reason = await brokenReasonOf(existing);
      if (reason == null) {
        await _deleteQuietly(file);
        return ImportOutcome.duplicate(existing.title);
      }
      final metas = await repository.getChapterMetas(digest);
      if (existing.sourcePath != null && metas.isNotEmpty) {
        // Heal in place: validate the incoming file indexes cleanly
        // first, so a corrupt re-import cannot destroy the row.
        // The shelf row (progress, bookmarks, highlights) is kept.
        await _indexLazyInIsolate(file.path, displayName);
        if (sourceAccess.isExternalReference(existing.sourcePath!)) {
          // Broken referenced book, now arriving as an app-storage
          // copy (1.0.7 fallback): move the copy into the books
          // directory and repoint the row at it. The old code built
          // File('content://…') here and wrote into a nonsense path.
          await booksDirectory.create(recursive: true);
          final target = File(p.join(booksDirectory.path, '$digest.epub'));
          final unique =
              '${DateTime.now().microsecondsSinceEpoch}-${_tempCounter++}';
          final staging = File(
            p.join(booksDirectory.path, '.$digest.$unique.tmp.epub'),
          );
          await _moveIntoPlace(file, staging);
          try {
            await _moveIntoPlace(staging, target);
            await _replaceBookSource(
              existing,
              newSource: target.path,
              size: await target.length(),
            );
          } catch (error) {
            logMoliDegradation(
              'heal referenced book from copy failed (book: $digest)',
              error,
            );
            await _deleteQuietly(staging);
            await _deleteQuietly(target);
            rethrow;
          }
          return ImportOutcome.imported(bookId: digest, title: existing.title);
        }
        // App-private original missing/damaged: atomically replace it.
        final target = File(existing.sourcePath!);
        await target.parent.create(recursive: true);
        final unique =
            '${DateTime.now().microsecondsSinceEpoch}-${_tempCounter++}';
        final staging = File(
          p.join(target.parent.path, '.$digest.$unique.tmp.epub'),
        );
        await _moveIntoPlace(file, staging);
        try {
          await _moveIntoPlace(staging, target);
        } catch (error) {
          logMoliDegradation(
            'replace damaged original failed (book: $digest)',
            error,
          );
          await _deleteQuietly(staging);
          rethrow;
        }
        // The recorded size may be stale/unknown; refresh it from
        // the copy that actually landed.
        await _replaceBookSource(
          existing,
          newSource: target.path,
          size: await target.length(),
        );
        return ImportOutcome.imported(bookId: digest, title: existing.title);
      }
      // Broken eager copy (or lazy row without chapter metas) of the
      // same file: replace the row entirely with the fresh insert.
      await _deleteBrokenPreservingRecords(digest);
    }
    await booksDirectory.create(recursive: true);
    final unique = '${DateTime.now().microsecondsSinceEpoch}-${_tempCounter++}';
    final tempFile = File(
      p.join(booksDirectory.path, '.$digest.$unique.tmp.epub'),
    );
    final finalFile = File(p.join(booksDirectory.path, '$digest.epub'));
    if (await finalFile.exists()) {
      // No shelf row (checked above): an orphan from a crashed import.
      // Re-verify no row appeared, then reclaim the name — the file is
      // either a complete copy of this very book or a partial one, and
      // either way our verified incoming copy replaces it. (Previously
      // a unique name was used and the orphan leaked forever.)
      final raced = await repository.getBook(digest);
      if (raced != null && await brokenReasonOf(raced) == null) {
        await _deleteQuietly(file);
        return ImportOutcome.duplicate(raced.title);
      }
      await _deleteQuietly(finalFile);
    }
    await _moveIntoPlace(file, tempFile);
    var inserted = false;
    try {
      final index = await _indexLazyInIsolate(tempFile.path, displayName);
      final sourceBytes = await tempFile.length();
      try {
        await repository.insertLazyEpub(
          id: digest,
          index: index,
          sourcePath: finalFile.path,
          sourceBytes: sourceBytes,
        );
        inserted = true;
      } catch (error) {
        logMoliDegradation(
          'insert lazy EPUB conflict check (book: $digest)',
          error,
          level: 500,
        );
        final raced = await repository.getBook(digest);
        if (raced != null) {
          await _deleteQuietly(tempFile);
          return ImportOutcome.duplicate(raced.title);
        }
        rethrow;
      }
      try {
        await _moveIntoPlace(tempFile, finalFile);
      } catch (error) {
        logMoliDegradation(
          'move lazy EPUB into place failed (book: $digest)',
          error,
        );
        // Roll back our own shelf row so it does not point at a missing
        // file; deleteBook also removes any partial final copy of ours.
        try {
          await repository.deleteBook(digest);
        } catch (error) {
          // Best effort; the original error is reported either way.
          logMoliDegradation(
            'rollback shelf row failed (book: $digest)',
            error,
          );
        }
        await _deleteQuietly(tempFile);
        rethrow;
      }
      // The book may have been deleted (via a path not holding the
      // digest lock) while the rename was in flight; do not leave an
      // orphaned original behind for a row that no longer exists.
      final shelved = await repository.getBook(digest);
      if (shelved == null || shelved.sourcePath != finalFile.path) {
        await _deleteQuietly(finalFile);
        return const ImportOutcome.failed(
          '导入期间这本书被删除了，请重新导入',
          failureKind: BookImportFailureKind.unknown,
        );
      }
      await _backfillPreservedRecords();
      return ImportOutcome.imported(bookId: digest, title: index.title);
    } catch (error) {
      logMoliDegradation('lazy EPUB import failed (book: $digest)', error);
      if (!inserted) await _deleteQuietly(tempFile);
      rethrow;
    }
  }
}
