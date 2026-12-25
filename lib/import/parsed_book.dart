import 'dart:typed_data';

import '../core/content_block.dart';

class ParsedAsset {
  ParsedAsset({required this.bytes, required this.mimeType});

  final Uint8List bytes;
  final String mimeType;
}

/// One embedded `@font-face` face extracted from an EPUB.
///
/// Registration interface for the rendering layer: load [assetIndex]'s
/// bytes (eager books: `ParsedBook.assets[assetIndex]`; lazy chapters:
/// `EpubLazyChapterContent.assets[assetIndex]`) with Flutter's
/// `FontLoader(family)..addFont(Future.value(ByteData.sublistView(bytes)))`
/// inside try/catch, then reference [family] in TextStyle.fontFamily with
/// the reader font as fontFamilyFallback. Any failure (woff2, corrupt
/// font, platform refusal) must degrade to the fallback chain — the text
/// data only carries the family name, never a hard dependency.
/// [weight]/[italic] distinguish faces of one family; when several faces
/// share a family the renderer may register them under suffixed family
/// names (e.g. `Family#700`) and map bold/italic spans accordingly, or
/// register just the regular face and let Flutter synthesise emphasis.
class ParsedFont {
  const ParsedFont({
    required this.family,
    this.assetIndex,
    this.locator,
    this.weight,
    this.italic = false,
    this.format,
  });

  final String family;

  /// Index into the owning asset collection, when bytes were extracted.
  final int? assetIndex;

  /// Container path of the font file (lazy books, before extraction).
  final String? locator;

  /// CSS font-weight (100-900), null = regular/unspecified.
  final int? weight;
  final bool italic;

  /// `truetype`, `opentype`, `woff`, `woff2`, … when declared/known.
  /// Flutter's FontLoader reliably takes ttf/otf; woff/woff2 may fail
  /// and must fall back.
  final String? format;
}

class ParsedChapter {
  ParsedChapter({
    required this.title,
    required List<ContentBlock> blocks,
    this.locator,
    this.kind = 'chapter',
  }) : blocks = List.unmodifiable(blocks),
       wordCount = kind == 'volume' ? 0 : countReadableCharacters(blocks);

  /// Caller already counted readable characters while building the
  /// blocks (the TXT parser does, line by line), so the constructor
  /// must not recount by regex-stripping every paragraph again —
  /// that recount was a measurable slice of large-TXT import time.
  ParsedChapter.withWordCount({
    required this.title,
    required List<ContentBlock> blocks,
    required this.wordCount,
    this.locator,
    this.kind = 'chapter',
  }) : blocks = List.unmodifiable(blocks);

  final String title;

  /// 'chapter' or 'volume' （卷扉页）.
  final String kind;
  bool get isVolume => kind == 'volume';
  final List<ContentBlock> blocks;
  final int wordCount;

  /// Container path of the source document (EPUB spine entry), used to
  /// resolve internal link targets (`OEBPS/ch2.xhtml#note1`) to this
  /// chapter. Null for TXT. The repository should persist it into the
  /// chapters table's existing locator column for eager books too.
  final String? locator;
}

/// Platform-independent result of reading a local TXT or EPUB file.
class ParsedBook {
  ParsedBook({
    required this.id,
    required this.title,
    required this.author,
    required this.format,
    required this.fileName,
    required List<ParsedChapter> chapters,
    List<ParsedAsset> assets = const [],
    this.coverAssetIndex,
    List<ParsedFont> fonts = const [],
    this.fixedLayout = false,
  }) : chapters = List.unmodifiable(chapters),
       assets = List.unmodifiable(assets),
       fonts = List.unmodifiable(fonts),
       totalWords = chapters.fold(0, (sum, c) => sum + c.wordCount);

  /// Lower-case SHA-256 of the imported file, also used as dedupe key.
  final String id;
  final String title;
  final String author;

  /// `txt` or `epub`.
  final String format;
  final String fileName;
  final List<ParsedChapter> chapters;
  final List<ParsedAsset> assets;

  /// Index into [assets], or null for a typographic fallback cover.
  final int? coverAssetIndex;

  /// Embedded @font-face faces; their bytes live in [assets].
  final List<ParsedFont> fonts;

  /// EPUB declared `rendition:layout = pre-paginated`. Content is still
  /// extracted in reading order and reflowed by our engine (degradation,
  /// not a crash); the flag lets the UI hint that layout is approximate
  /// and treat image-only pages as page-sized.
  final bool fixedLayout;
  final int totalWords;
}

/// One chapter already encoded for storage: [storedBlocks] is the exact
/// string that goes into `chapters.blocks_json` (plain JSON, or the
/// compressed form from chapter_codec.dart). Produced inside the parse
/// isolate so neither the block object graph nor the JSON encoding /
/// compression ever touches the UI isolate, and so the cross-isolate
/// payload is a flat list of strings instead of hundreds of thousands
/// of block objects (1.0.6 TXT import + storage governance).
class EncodedChapter {
  const EncodedChapter({
    required this.title,
    required this.storedBlocks,
    required this.wordCount,
    this.locator,
    this.kind = 'chapter',
  });

  final String title;
  final String storedBlocks;
  final int wordCount;
  final String? locator;
  final String kind;
  bool get isVolume => kind == 'volume';
}

/// Storage-ready book with no assets (TXT). EPUBs keep using
/// [ParsedBook] because their blocks reference asset rows whose ids
/// only exist at insert time.
class EncodedParsedBook {
  EncodedParsedBook({
    required this.id,
    required this.title,
    required this.author,
    required this.format,
    required this.fileName,
    required List<EncodedChapter> chapters,
  }) : chapters = List.unmodifiable(chapters),
       totalWords = chapters.fold(0, (sum, c) => sum + c.wordCount);

  final String id;
  final String title;
  final String author;
  final String format;
  final String fileName;
  final List<EncodedChapter> chapters;
  final int totalWords;
}

/// Why an import failed, in user-distinguishable categories (1.0.7).
///
/// The message alone used to be the only signal, and raw exception
/// text interpolated into it (`导入失败：$e`) was then sanitised away
/// by the UI into one generic “请确认文件完整后重试”, hiding whether
/// the file was empty, oversize, unreadable where it lives, or
/// simply not a parseable book. [kind] lets the import service pick
/// a recovery (e.g. copy a referenced EPUB into app storage when
/// its location cannot be read in place) and lets the UI show the
/// specific reason without ever showing a stack trace.
enum BookImportFailureKind {
  /// The file really contains zero bytes (verified by reading it,
  /// never inferred from a provider-reported size of 0).
  empty,

  /// Single-file / batch / decompression budget exceeded.
  tooLarge,

  /// The document cannot be read where it lives (moved, grant
  /// revoked, or the provider's fd path is not openable/seekable).
  /// Recoverable by copying the bytes into app storage.
  unreadable,

  /// Unsupported file type.
  unsupported,

  /// Bytes were read but are not a valid TXT/EPUB.
  parse,

  /// Local storage / database write failed (e.g. disk full).
  storage,

  /// Anything else; message stays generic but distinct from parse.
  unknown,
}

class BookImportException implements Exception {
  BookImportException(this.message, {this.kind = BookImportFailureKind.parse});

  /// User-facing wording. Must never embed raw exception text, local
  /// paths or stack fragments — the UI sanitiser drops the whole
  /// message to a generic fallback when it spots those.
  final String message;
  final BookImportFailureKind kind;

  @override
  String toString() => message;
}

/// Caps a metadata string (book/chapter title, author, file name) at
/// [maxChars] characters. EPUB/TXT metadata is attacker-controlled and
/// unbounded in the wild; a multi-megabyte "title" would otherwise be
/// stored, indexed and laid out on every shelf render.
String truncateMetadata(String value, int maxChars) {
  final trimmed = value.trim();
  if (trimmed.length <= maxChars) return trimmed;
  var end = maxChars;
  // Do not split a surrogate pair.
  final unit = trimmed.codeUnitAt(end - 1);
  if (unit >= 0xD800 && unit <= 0xDBFF) end--;
  return '${trimmed.substring(0, end)}…';
}
