import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../core/content_block.dart';
import '../data/chapter_codec.dart';
import 'parsed_book.dart';
import 'text_encoding.dart';
import 'txt_parser.dart';

/// Pure-Dart Markdown importer for the reader's existing ContentBlock model.
///
/// Supported block syntax: YAML front matter (title/author scalar subset),
/// ATX and setext headings, paragraphs with soft and hard breaks, nested
/// blockquotes, unordered/ordered lists with nesting, backtick and tilde
/// fenced code, thematic breaks, and GFM pipe tables.
///
/// Inline syntax: backslash escapes, inline code, emphasis/strong, GFM
/// strikethrough, inline links and autolinks, common HTML entities.
///
/// Deliberate limits (source text is never silently dropped):
/// * Reference links, raw HTML blocks, task-list checkboxes and YAML anchors
///   are not interpreted. Images degrade to alt text linking to the image URL.
/// * A quote is one text block in the model. Headings and list items inside a
///   quote become quote text (list bullets are kept in the text); fenced code
///   inside a quote keeps monospace spans but not the preformatted flag. A
///   quote containing a table keeps the table intact.
/// * Fenced code has no synthetic trailing newline; all other indentation and
///   blank lines are preserved.
/// * A table body row continues only while it has an unescaped pipe. A
///   pipe-less following paragraph ends the table and is never swallowed.
/// * Missing table cells are padded and excess cells are ignored (GFM).
class MarkdownParser {
  MarkdownParser._();

  /// Same ceiling as the TXT importer.
  static const int maxBytes = 100 * 1024 * 1024;

  /// Extensions that import_service should accept next to TXT/EPUB.
  static const List<String> supportedExtensions = <String>[
    '.md',
    '.markdown',
    '.mdown',
    '.mkd',
  ];

  static bool isSupportedFileName(String fileName) {
    final lower = fileName.toLowerCase();
    for (final extension in supportedExtensions) {
      if (lower.endsWith(extension)) return true;
    }
    return false;
  }

  /// Parse and encode for storage in one call, mirroring TxtParser's API.
  ///   MarkdownParser.parseEncoded(bytes: bytes, fileName: name, fileHash: hash)
  static EncodedParsedBook parseEncoded({
    required Uint8List bytes,
    required String fileName,
    required String fileHash,
  }) {
    final parsed = parse(bytes: bytes, fileName: fileName, fileHash: fileHash);
    return EncodedParsedBook(
      id: parsed.id,
      title: parsed.title,
      author: parsed.author,
      format: parsed.format,
      fileName: parsed.fileName,
      chapters: <EncodedChapter>[
        for (final chapter in parsed.chapters)
          EncodedChapter(
            title: chapter.title,
            storedBlocks: encodeStoredChapterBlocks(chapter.blocks),
            wordCount: chapter.wordCount,
            locator: chapter.locator,
            kind: chapter.kind,
          ),
      ],
    );
  }

  /// Parse Markdown bytes. UTF-8 is the normal encoding; the app's BOM-aware
  /// decoder is reused so UTF-16 and GBK notes still open.
  static ParsedBook parse({
    required Uint8List bytes,
    required String fileName,
    required String fileHash,
  }) {
    if (bytes.isEmpty) {
      throw BookImportException(
        '这个 Markdown 文件是空的',
        kind: BookImportFailureKind.empty,
      );
    }
    if (bytes.length > maxBytes) {
      final sizeMb = (bytes.length / (1024 * 1024)).round();
      final limitMb = maxBytes ~/ (1024 * 1024);
      throw BookImportException(
        '这个 Markdown 文件太大了（约 $sizeMb MB），超过 $limitMb MB 上限，'
        '为避免内存不足已停止导入。可以把文件拆成几部分再分别导入',
        kind: BookImportFailureKind.tooLarge,
      );
    }
    var text = decodeBookText(bytes);
    if (text.startsWith('\uFEFF')) text = text.substring(1);
    return _parseText(text, fileName: fileName, fileHash: fileHash);
  }

  /// Parse already-decoded text. Callers previewing a string may omit hash.
  static ParsedBook parseText(
    String text, {
    required String fileName,
    String fileHash = 'markdown-text',
  }) {
    var input = text;
    if (input.startsWith('\uFEFF')) input = input.substring(1);
    return _parseText(input, fileName: fileName, fileHash: fileHash);
  }

  static ParsedBook _parseText(
    String input, {
    required String fileName,
    required String fileHash,
  }) {
    final normalized = input.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    final front = _extractFrontMatter(normalized);
    final body = front.body;
    final lines = body.isEmpty ? const <String>[] : body.split('\n');
    final blocks = _parseBlocks(lines);

    final fallback = TxtParser.metadataFromFileName(fileName);
    String? metaTitle = front.title?.trim();
    if (metaTitle != null && metaTitle.isEmpty) metaTitle = null;
    final String title;
    if (metaTitle != null) {
      title = truncateMetadata(metaTitle, 512);
    } else {
      String? h1;
      for (final block in blocks) {
        if (block.type == BlockType.heading && block.level == 1) {
          final candidate = block.text.trim();
          if (candidate.isNotEmpty) {
            h1 = candidate;
            break;
          }
        }
      }
      title = h1 == null ? fallback.title : truncateMetadata(h1, 512);
    }

    String? metaAuthor = front.author?.trim();
    if (metaAuthor != null && metaAuthor.isEmpty) metaAuthor = null;
    final author = truncateMetadata(metaAuthor ?? fallback.author, 256);

    return ParsedBook(
      id: fileHash,
      title: title,
      author: author,
      format: 'markdown',
      fileName: p.basename(fileName),
      chapters: <ParsedChapter>[ParsedChapter(title: title, blocks: blocks)],
    );
  }
}

// ---------------------------------------------------------------------------
// YAML front matter (small scalar-only subset)
// ---------------------------------------------------------------------------

class _FrontMatter {
  const _FrontMatter({this.title, this.author, required this.body});
  final String? title;
  final String? author;
  final String body;
}

_FrontMatter _extractFrontMatter(String source) {
  String? title;
  String? author;
  var body = source;
  if (source.startsWith('---\n') || source == '---') {
    final lines = source.split('\n');
    var closing = -1;
    for (var k = 1; k < lines.length; k++) {
      final l = lines[k].trim();
      if (l == '---' || l == '...') {
        closing = k;
        break;
      }
    }
    if (closing > 0) {
      String? pendingKey;
      final continuation = <String>[];
      void flushContinuation() {
        if (pendingKey == null) {
          continuation.clear();
          return;
        }
        final joined = continuation.join(' ').trim();
        if (joined.isNotEmpty) {
          if (pendingKey == 'title' && title == null) title = joined;
          if (pendingKey == 'author' && author == null) author = joined;
        }
        continuation.clear();
        pendingKey = null;
      }

      for (var k = 1; k < closing; k++) {
        final line = lines[k];
        if (line.trim().isEmpty || line.trimLeft().startsWith('#')) continue;
        if (line.startsWith(' ') || line.startsWith('\t')) {
          if (pendingKey != null) {
            continuation.add(line.trim());
            continue;
          }
        }
        flushContinuation();
        final colon = line.indexOf(':');
        if (colon <= 0) continue;
        final key = line.substring(0, colon).trim().toLowerCase();
        if (key != 'title' && key != 'author') continue;
        final raw = line.substring(colon + 1).trim();
        if (raw.isEmpty) {
          pendingKey = key;
          continue;
        }
        if (raw == '|' ||
            raw == '>' ||
            raw == '|-' ||
            raw == '>-' ||
            raw == '|+' ||
            raw == '>+') {
          pendingKey = key;
          continue;
        }
        final value = _scalarValue(raw);
        if (value != null) {
          if (key == 'title' && title == null) title = value;
          if (key == 'author' && author == null) author = value;
        }
      }
      flushContinuation();
      body = closing + 1 >= lines.length
          ? ''
          : lines.sublist(closing + 1).join('\n');
    }
  }
  return _FrontMatter(title: title, author: author, body: body);
}

String? _scalarValue(String raw) {
  final t = raw.trim();
  if (t.isEmpty) return null;
  if (t.startsWith('"')) {
    final end = t.lastIndexOf('"');
    if (end > 0) return _unescapeDoubleQuoted(t.substring(1, end));
    return null;
  }
  if (t.startsWith("'")) {
    final end = t.lastIndexOf("'");
    if (end > 0) return t.substring(1, end).replaceAll("''", "'");
    return null;
  }
  var cut = t.length;
  for (var i = 0; i < t.length; i++) {
    if (t.codeUnitAt(i) == 0x23 &&
        i > 0 &&
        (t[i - 1] == ' ' || t[i - 1] == '\t')) {
      cut = i;
      break;
    }
  }
  final v = t.substring(0, cut).trimRight();
  return v.isEmpty ? null : v;
}

String _unescapeDoubleQuoted(String s) {
  final out = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    final c = s.codeUnitAt(i);
    if (c == 0x5C && i + 1 < s.length) {
      final n = s.codeUnitAt(i + 1);
      if (n == 0x6E) {
        out.write('\n');
      } else if (n == 0x74) {
        out.write('\t');
      } else if (n == 0x72) {
        out.write('\r');
      } else if (n == 0x22) {
        out.write('"');
      } else if (n == 0x5C) {
        out.write('\\');
      } else {
        out.writeCharCode(n);
      }
      i++;
    } else {
      out.writeCharCode(c);
    }
  }
  return out.toString();
}

// ---------------------------------------------------------------------------
// Block-level parsing
// ---------------------------------------------------------------------------

const int _charSpace = 0x20;
const int _charTab = 0x09;
const int _charNewline = 0x0A;
const int _charBacktick = 0x60;
const int _charTilde = 0x7E;
const int _charStar = 0x2A;
const int _charUnderscore = 0x5F;
const int _charBackslash = 0x5C;

bool _isBlankLine(String line) {
  for (var i = 0; i < line.length; i++) {
    final c = line.codeUnitAt(i);
    if (c != _charSpace && c != _charTab) return false;
  }
  return true;
}

int _leadingSpaces(String line, [int limit = 1000000]) {
  var n = 0;
  while (n < line.length && n < limit && line.codeUnitAt(n) == _charSpace) {
    n++;
  }
  return n;
}

int _indentColumns(String line) {
  var columns = 0;
  for (var i = 0; i < line.length; i++) {
    final c = line.codeUnitAt(i);
    if (c == _charSpace) {
      columns++;
    } else if (c == _charTab) {
      columns += 4 - (columns % 4);
    } else {
      break;
    }
  }
  return columns;
}

String _stripParagraphIndent(String line) {
  final n = _leadingSpaces(line, 3);
  return line.substring(n);
}

String _stripIndentColumns(String line, int columns) {
  var removed = 0;
  var i = 0;
  while (i < line.length && removed < columns) {
    final c = line.codeUnitAt(i);
    if (c == _charSpace) {
      i++;
      removed++;
    } else if (c == _charTab) {
      final next = removed + (4 - (removed % 4));
      i++;
      removed = next;
    } else {
      break;
    }
  }
  return line.substring(i);
}

List<ContentBlock> _parseBlocks(List<String> lines) {
  final blocks = <ContentBlock>[];
  var i = 0;
  while (i < lines.length) {
    final line = lines[i];
    if (_isBlankLine(line)) {
      i++;
      continue;
    }

    final fence = _matchFenceOpen(line);
    if (fence != null) {
      i = _consumeFence(lines, i, fence, blocks);
      continue;
    }

    if (_isThematicBreak(line)) {
      blocks.add(const ContentBlock.divider());
      i++;
      continue;
    }

    final atx = _matchAtxHeading(line);
    if (atx != null) {
      blocks.add(atx);
      i++;
      continue;
    }

    if (_isBlockQuoteLine(line)) {
      i = _consumeBlockquote(lines, i, blocks);
      continue;
    }

    final table = _tryParseTable(lines, i);
    if (table != null) {
      blocks.add(table.block);
      i = table.next;
      continue;
    }

    final listMarker = _matchListMarker(line);
    if (listMarker != null) {
      i = _consumeList(lines, i, listMarker, blocks);
      continue;
    }

    final para = <String>[];
    var becameHeading = false;
    while (i < lines.length) {
      final l = lines[i];
      if (_isBlankLine(l)) break;
      if (para.isNotEmpty) {
        final setext = _setextLevel(l);
        if (setext != null) {
          final raw = _trimTrailingLineWhitespace(para.join('\n'));
          final inline = _parseInline(raw);
          blocks.add(
            ContentBlock.heading(
              inline.text,
              level: setext,
              spans: inline.spans,
            ),
          );
          i++;
          becameHeading = true;
          break;
        }
        if (_interruptsParagraph(l)) break;
      }
      para.add(_stripParagraphIndent(l));
      i++;
    }
    if (becameHeading) continue;
    if (para.isNotEmpty) {
      final raw = _trimTrailingLineWhitespace(para.join('\n'));
      final inline = _parseInline(raw);
      blocks.add(ContentBlock.paragraph(inline.text, spans: inline.spans));
    }
  }
  return blocks;
}

String _trimTrailingLineWhitespace(String s) {
  var end = s.length;
  while (end > 0) {
    final c = s.codeUnitAt(end - 1);
    if (c != _charSpace && c != _charTab) break;
    end--;
  }
  return end == s.length ? s : s.substring(0, end);
}

bool _interruptsParagraph(String line) {
  if (_matchAtxHeading(line) != null) return true;
  if (_matchFenceOpen(line) != null) return true;
  if (_isBlockQuoteLine(line)) return true;
  if (_isThematicBreak(line)) return true;
  final m = _matchListMarker(line);
  if (m != null) {
    if (m.content.isEmpty) return false;
    if (!m.ordered) return true;
    return m.number == 1;
  }
  return false;
}

// ---- Headings -------------------------------------------------------------

ContentBlock? _matchAtxHeading(String line) {
  var i = _leadingSpaces(line, 4);
  if (i > 3 || i >= line.length) return null;
  var hashes = 0;
  while (i < line.length && line.codeUnitAt(i) == 0x23) {
    hashes++;
    i++;
  }
  if (hashes == 0 || hashes > 6) return null;
  if (i < line.length) {
    final c = line.codeUnitAt(i);
    if (c != _charSpace && c != _charTab) return null;
  }
  var rest = line.substring(i);
  rest = rest.replaceFirst(RegExp(r'^[ \t]+'), '');
  rest = rest.replaceFirst(RegExp(r'[ \t]+$'), '');
  if (RegExp(r'^#+$').hasMatch(rest)) {
    rest = '';
  } else {
    final closing = RegExp(r'(?:^|[ \t])#+$').firstMatch(rest);
    if (closing != null) {
      rest = rest
          .substring(0, closing.start)
          .replaceFirst(RegExp(r'[ \t]+$'), '');
    }
  }
  final inline = _parseInline(rest);
  return ContentBlock.heading(inline.text, level: hashes, spans: inline.spans);
}

int? _setextLevel(String line) {
  var i = _leadingSpaces(line, 4);
  if (i > 3 || i >= line.length) return null;
  final marker = line.codeUnitAt(i);
  if (marker != 0x3D && marker != 0x2D) return null;
  var count = 0;
  while (i < line.length && line.codeUnitAt(i) == marker) {
    count++;
    i++;
  }
  if (count == 0) return null;
  while (i < line.length) {
    final c = line.codeUnitAt(i);
    if (c != _charSpace && c != _charTab) return null;
    i++;
  }
  return marker == 0x3D ? 1 : 2;
}

// ---- Thematic break -------------------------------------------------------

bool _isThematicBreak(String line) {
  var i = _leadingSpaces(line, 4);
  if (i > 3 || i >= line.length) return false;
  final marker = line.codeUnitAt(i);
  if (marker != _charStar && marker != 0x2D && marker != _charUnderscore) {
    return false;
  }
  var count = 0;
  for (; i < line.length; i++) {
    final c = line.codeUnitAt(i);
    if (c == marker) {
      count++;
    } else if (c != _charSpace && c != _charTab) {
      return false;
    }
  }
  return count >= 3;
}

// ---- Fenced code ----------------------------------------------------------

class _FenceOpen {
  const _FenceOpen({
    required this.marker,
    required this.length,
    required this.indent,
    required this.info,
  });
  final int marker;
  final int length;
  final int indent;
  final String info;
}

_FenceOpen? _matchFenceOpen(String line) {
  final indent = _leadingSpaces(line, 4);
  if (indent > 3 || indent >= line.length) return null;
  final marker = line.codeUnitAt(indent);
  if (marker != _charBacktick && marker != _charTilde) return null;
  var length = 0;
  var i = indent;
  while (i < line.length && line.codeUnitAt(i) == marker) {
    length++;
    i++;
  }
  if (length < 3) return null;
  final rest = line.substring(i);
  if (marker == _charBacktick && rest.contains('\x60')) return null;
  return _FenceOpen(
    marker: marker,
    length: length,
    indent: indent,
    info: rest.trim(),
  );
}

bool _isFenceClose(String line, _FenceOpen opener) {
  final indent = _leadingSpaces(line, 4);
  if (indent > 3 || indent >= line.length) return false;
  if (line.codeUnitAt(indent) != opener.marker) return false;
  var i = indent;
  var count = 0;
  while (i < line.length && line.codeUnitAt(i) == opener.marker) {
    count++;
    i++;
  }
  if (count < opener.length) return false;
  for (; i < line.length; i++) {
    final c = line.codeUnitAt(i);
    if (c != _charSpace && c != _charTab) return false;
  }
  return true;
}

int _consumeFence(
  List<String> lines,
  int start,
  _FenceOpen opener,
  List<ContentBlock> blocks,
) {
  final content = <String>[];
  var i = start + 1;
  while (i < lines.length) {
    final line = lines[i];
    if (_isFenceClose(line, opener)) {
      i++;
      break;
    }
    content.add(_stripIndentColumns(line, opener.indent));
    i++;
  }
  final text = content.join('\n');
  String? language;
  if (opener.info.isNotEmpty) {
    final first = opener.info.split(RegExp(r'[ \t]+')).first;
    final lang = first.trim();
    if (lang.isNotEmpty) language = lang;
  }
  blocks.add(
    ContentBlock.paragraph(
      text,
      preformatted: true,
      codeLanguage: language,
      spans: text.isEmpty
          ? const <InlineSpanData>[]
          : <InlineSpanData>[
              InlineSpanData(
                start: 0,
                end: text.length,
                style: const InlineStyle(monospace: true),
              ),
            ],
    ),
  );
  return i;
}

// ---- Blockquote -----------------------------------------------------------

bool _isBlockQuoteLine(String line) {
  final n = _leadingSpaces(line, 4);
  return n <= 3 && n < line.length && line.codeUnitAt(n) == 0x3E;
}

String? _stripBlockQuotePrefix(String line) {
  final n = _leadingSpaces(line, 4);
  if (n > 3 || n >= line.length || line.codeUnitAt(n) != 0x3E) return null;
  var i = n + 1;
  if (i < line.length &&
      (line.codeUnitAt(i) == _charSpace || line.codeUnitAt(i) == _charTab)) {
    i++;
  }
  return line.substring(i);
}

bool _startsBlockForLazyContinuation(String line) {
  if (_matchAtxHeading(line) != null) return true;
  if (_matchFenceOpen(line) != null) return true;
  if (_isThematicBreak(line)) return true;
  if (_isBlockQuoteLine(line)) return true;
  if (_matchListMarker(line) != null) return true;
  return false;
}

int _consumeBlockquote(
  List<String> lines,
  int start,
  List<ContentBlock> blocks,
) {
  final inner = <String>[];
  var i = start;
  while (i < lines.length) {
    final stripped = _stripBlockQuotePrefix(lines[i]);
    if (stripped != null) {
      inner.add(stripped);
      i++;
      continue;
    }
    if (_isBlankLine(lines[i])) break;
    if (inner.isNotEmpty &&
        !_isBlankLine(inner.last) &&
        !_startsBlockForLazyContinuation(lines[i])) {
      inner.add(lines[i]);
      i++;
      continue;
    }
    break;
  }
  final innerBlocks = _parseBlocks(inner);
  for (final b in innerBlocks) {
    blocks.add(_asQuoteBlock(b));
  }
  if (innerBlocks.isEmpty) blocks.add(const ContentBlock.quote(''));
  return i;
}

ContentBlock _asQuoteBlock(ContentBlock block) {
  if (block.type == BlockType.quote) return block;
  if (block.type == BlockType.divider) return block;
  if (block.isTable) return block;
  if (block.listKind != null) {
    var marker = '• ';
    if (block.listKind == ListKind.ordered) {
      final original = block.listMarker;
      final punct = original != null && original.endsWith(')') ? ')' : '.';
      final number = block.listIndex;
      marker = '$number$punct ';
    }
    final prefix = '  ' * (block.listDepth ?? 0) + marker;
    return ContentBlock.quote(
      prefix + block.text,
      spans: <InlineSpanData>[
        for (final span in block.spans)
          InlineSpanData(
            start: span.start + prefix.length,
            end: span.end + prefix.length,
            style: span.style,
          ),
      ],
    );
  }
  return ContentBlock.quote(block.text, spans: block.spans);
}

// ---- Lists ----------------------------------------------------------------

class _ListMarker {
  const _ListMarker({
    required this.ordered,
    required this.number,
    required this.delimiter,
    required this.indent,
    required this.markerWidth,
    required this.contentIndent,
    required this.content,
  });
  final bool ordered;
  final int number;
  final String delimiter;
  final int indent;
  final int markerWidth;
  final int contentIndent;
  final String content;
}

_ListMarker? _matchListMarker(String line) {
  final indent = _leadingSpaces(line, 4);
  if (indent > 3 || indent >= line.length) return null;
  var i = indent;
  var ordered = false;
  var number = 0;
  var markerWidth = 0;
  var delimiter = '';
  final c = line.codeUnitAt(i);
  if (c == 0x2D || c == 0x2B || c == _charStar) {
    markerWidth = 1;
    i++;
  } else if (c >= 0x30 && c <= 0x39) {
    ordered = true;
    final digitStart = i;
    var digits = 0;
    while (i < line.length && digits < 9) {
      final d = line.codeUnitAt(i);
      if (d < 0x30 || d > 0x39) break;
      i++;
      digits++;
    }
    if (i >= line.length) return null;
    final delim = line.codeUnitAt(i);
    if (delim != 0x2E && delim != 0x29) return null;
    number = int.parse(line.substring(digitStart, i));
    delimiter = String.fromCharCode(delim);
    markerWidth = i - digitStart + 1;
    i++;
  } else {
    return null;
  }
  final markerEnd = i;
  if (markerEnd < line.length) {
    final after = line.codeUnitAt(markerEnd);
    if (after != _charSpace && after != _charTab) return null;
  }
  while (i < line.length) {
    final w = line.codeUnitAt(i);
    if (w != _charSpace && w != _charTab) break;
    i++;
  }
  final contentIndent = i == markerEnd ? markerEnd + 1 : i;
  return _ListMarker(
    ordered: ordered,
    number: number,
    delimiter: delimiter,
    indent: indent,
    markerWidth: markerWidth,
    contentIndent: contentIndent,
    content: line.substring(i),
  );
}

int _consumeList(
  List<String> lines,
  int start,
  _ListMarker first,
  List<ContentBlock> blocks, [
  int depth = 0,
]) {
  final baseIndent = first.indent;
  final ordered = first.ordered;
  final delimiter = first.delimiter;
  var ordinal = first.number;
  var i = start;
  while (i < lines.length) {
    final marker = _matchListMarker(lines[i]);
    if (marker == null || marker.indent != baseIndent) break;
    if (marker.ordered != ordered) break;
    if (ordered && marker.delimiter != delimiter) break;

    final contentIndent = marker.contentIndent;
    final itemLines = <String>[marker.content];
    final pendingBlank = <String>[];
    i++;
    while (i < lines.length) {
      final line = lines[i];
      if (_isBlankLine(line)) {
        pendingBlank.add('');
        i++;
        continue;
      }
      final ind = _indentColumns(line);
      if (ind >= contentIndent) {
        if (pendingBlank.isNotEmpty) {
          itemLines.addAll(pendingBlank);
          pendingBlank.clear();
        }
        itemLines.add(_stripIndentColumns(line, contentIndent));
        i++;
        continue;
      }
      if (pendingBlank.isNotEmpty) break;
      if (_matchListMarker(line) != null) break;
      if (_startsBlockForLazyContinuation(line)) break;
      itemLines.add(_stripParagraphIndent(line));
      i++;
    }

    final itemBlocks = _parseBlocks(itemLines);
    final currentMarker = ordered ? '$ordinal$delimiter' : '•';
    final currentIndex = ordered ? ordinal : null;
    var coveredFirst = false;
    final out = <ContentBlock>[];
    for (final block in itemBlocks) {
      final isPlainParagraph =
          block.type == BlockType.paragraph &&
          block.listKind == null &&
          !block.preformatted &&
          !block.isTable;
      if (!coveredFirst && isPlainParagraph) {
        out.add(
          ContentBlock.listItem(
            block.text,
            kind: ordered ? ListKind.ordered : ListKind.unordered,
            depth: depth,
            marker: currentMarker,
            index: currentIndex,
            spans: block.spans,
          ),
        );
        coveredFirst = true;
      } else if (block.listKind != null) {
        out.add(_shiftListDepth(block, depth + 1));
      } else {
        out.add(block);
      }
    }
    if (!coveredFirst) {
      out.insert(
        0,
        ContentBlock.listItem(
          '',
          kind: ordered ? ListKind.ordered : ListKind.unordered,
          depth: depth,
          marker: currentMarker,
          index: currentIndex,
        ),
      );
    }
    blocks.addAll(out);
    if (ordered) ordinal++;
  }
  return i;
}

ContentBlock _shiftListDepth(ContentBlock block, int by) {
  final kind = block.listKind;
  if (kind == null) return block;
  return ContentBlock.listItem(
    block.text,
    kind: kind,
    depth: (block.listDepth ?? 0) + by,
    marker: block.listMarker,
    index: block.listIndex,
    spans: block.spans,
  );
}

// ---- GFM pipe tables ------------------------------------------------------

class _ParsedTable {
  const _ParsedTable(this.block, this.next);
  final ContentBlock block;
  final int next;
}

bool _hasUnescapedPipe(String line) {
  for (var i = 0; i < line.length; i++) {
    if (line.codeUnitAt(i) == 0x7C) {
      var slashes = 0;
      for (var j = i - 1; j >= 0 && line.codeUnitAt(j) == _charBackslash; j--) {
        slashes++;
      }
      if (slashes.isEven) return true;
    }
  }
  return false;
}

bool _isEscapedAt(String s, int at) {
  var slashes = 0;
  for (var j = at - 1; j >= 0 && s.codeUnitAt(j) == _charBackslash; j--) {
    slashes++;
  }
  return slashes.isOdd;
}

List<String> _splitTableRow(String line) {
  var s = line.trim();
  if (s.startsWith('|')) s = s.substring(1);
  if (s.endsWith('|') && !_isEscapedAt(s, s.length - 1)) {
    s = s.substring(0, s.length - 1);
  }
  final cells = <String>[];
  final buffer = StringBuffer();
  var i = 0;
  while (i < s.length) {
    final c = s.codeUnitAt(i);
    if (c == _charBackslash) {
      var j = i;
      while (j < s.length && s.codeUnitAt(j) == _charBackslash) {
        j++;
      }
      final run = j - i;
      if (j < s.length && s.codeUnitAt(j) == 0x7C) {
        if (run.isOdd) {
          buffer.write(s.substring(i, j - 1));
          buffer.write('|');
        } else {
          buffer.write(s.substring(i, j));
        }
        i = j + 1;
      } else {
        buffer.write(s.substring(i, j));
        i = j;
      }
      continue;
    }
    if (c == 0x7C) {
      cells.add(buffer.toString().trim());
      buffer.clear();
    } else {
      buffer.writeCharCode(c);
    }
    i++;
  }
  cells.add(buffer.toString().trim());
  return cells;
}

bool _isTableDelimiterCell(String raw) {
  final c = raw.trim();
  if (c.isEmpty) return false;
  var i = 0;
  var hyphens = 0;
  if (c.codeUnitAt(i) == 0x3A) i++;
  while (i < c.length && c.codeUnitAt(i) == 0x2D) {
    i++;
    hyphens++;
  }
  if (hyphens == 0) return false;
  if (i < c.length && c.codeUnitAt(i) == 0x3A) i++;
  return i == c.length;
}

ContentTextAlign? _tableAlign(String raw) {
  final c = raw.trim();
  final left = c.startsWith(':');
  final right = c.endsWith(':');
  if (left && right) return ContentTextAlign.center;
  if (right) return ContentTextAlign.end;
  if (left) return ContentTextAlign.start;
  return null;
}

_ParsedTable? _tryParseTable(List<String> lines, int start) {
  if (start + 1 >= lines.length) return null;
  final headLine = lines[start];
  final delimLine = lines[start + 1];
  if (_indentColumns(headLine) > 3 || _indentColumns(delimLine) > 3) {
    return null;
  }
  if (!_hasUnescapedPipe(headLine) && !_hasUnescapedPipe(delimLine)) {
    return null;
  }
  final delimParts = _splitTableRow(delimLine);
  if (delimParts.isEmpty) return null;
  for (final part in delimParts) {
    if (!_isTableDelimiterCell(part)) return null;
  }
  final headerParts = _splitTableRow(headLine);
  if (headerParts.length != delimParts.length) return null;
  final columns = delimParts.length;
  final aligns = <ContentTextAlign?>[
    for (final part in delimParts) _tableAlign(part),
  ];

  TableCellData makeCell(String raw, int col, bool header) {
    final inline = _parseInline(raw);
    return TableCellData(
      text: inline.text,
      spans: inline.spans,
      header: header,
      align: aligns[col],
    );
  }

  final rows = <TableRowData>[
    TableRowData(<TableCellData>[
      for (var c = 0; c < columns; c++) makeCell(headerParts[c], c, true),
    ], header: true),
  ];
  var i = start + 2;
  while (i < lines.length) {
    final line = lines[i];
    if (_isBlankLine(line)) break;
    if (!_hasUnescapedPipe(line)) break;
    if (_startsBlockForLazyContinuation(line)) break;
    final parts = _splitTableRow(line);
    final cells = <TableCellData>[];
    for (var c = 0; c < columns; c++) {
      final raw = c < parts.length ? parts[c] : '';
      cells.add(makeCell(raw, c, false));
    }
    rows.add(TableRowData(cells));
    i++;
  }
  return _ParsedTable(ContentBlock.table(rows, tableBorderCollapse: true), i);
}

// ---------------------------------------------------------------------------
// Inline parsing
// ---------------------------------------------------------------------------

class _InlineResult {
  const _InlineResult(this.text, this.spans);
  final String text;
  final List<InlineSpanData> spans;
}

class _MutableSpan {
  _MutableSpan(this.start, this.end, this.style);
  final int start;
  int end;
  final InlineStyle style;
}

class _SpanBuilder {
  final StringBuffer _buffer = StringBuffer();
  final List<_MutableSpan> _spans = <_MutableSpan>[];
  int? _lastRune;

  int get length => _buffer.length;
  int? get lastRune => _lastRune;
  String get text => _buffer.toString();

  void add(String text, InlineStyle style) {
    if (text.isEmpty) return;
    final start = _buffer.length;
    _buffer.write(text);
    final end = _buffer.length;
    _lastRune = text.runes.last;
    if (style.isPlain) return;
    if (_spans.isNotEmpty &&
        _spans.last.end == start &&
        _spans.last.style == style) {
      _spans.last.end = end;
    } else {
      _spans.add(_MutableSpan(start, end, style));
    }
  }

  List<InlineSpanData> buildSpans() => <InlineSpanData>[
    for (final span in _spans)
      InlineSpanData(start: span.start, end: span.end, style: span.style),
  ];
}

class _InlinePiece {
  _InlinePiece.text(this.text, this.style)
    : isDelimiter = false,
      canOpen = false,
      canClose = false,
      isSoftBreak = false,
      delimiter = null;

  _InlinePiece.delimiter(this.text, this.style, this.canOpen, this.canClose)
    : isDelimiter = true,
      isSoftBreak = false,
      delimiter = text.codeUnitAt(0);

  _InlinePiece.softBreak(this.style)
    : text = '',
      isDelimiter = false,
      canOpen = false,
      canClose = false,
      isSoftBreak = true,
      delimiter = null;

  String text;
  final InlineStyle style;
  final bool isDelimiter;
  final bool canOpen;
  final bool canClose;
  final bool isSoftBreak;
  final int? delimiter;

  int leftTrim = 0;
  int rightTrim = 0;

  int get remaining => text.length - leftTrim - rightTrim;

  String get remainingText => text.substring(leftTrim, text.length - rightTrim);
}

class _FinalAtom {
  const _FinalAtom.text(this.text, this.style) : isBreak = false;
  const _FinalAtom.breakAt(this.style) : text = '', isBreak = true;
  final String text;
  final InlineStyle style;
  final bool isBreak;
}

class _DelimMatch {
  const _DelimMatch(this.openPiece, this.closePiece, this.use);
  final int openPiece;
  final int closePiece;
  final int use;
}

_InlineResult _parseInline(String source) {
  return _finalizeInline(_scanInline(source, const InlineStyle(), true));
}

void _appendTextPiece(List<_InlinePiece> out, String text, InlineStyle style) {
  if (text.isEmpty) return;
  if (out.isNotEmpty) {
    final last = out.last;
    if (!last.isDelimiter && !last.isSoftBreak && last.style == style) {
      last.text += text;
      return;
    }
  }
  out.add(_InlinePiece.text(text, style));
}

void _appendResultPieces(
  List<_InlinePiece> out,
  _InlineResult result,
  InlineStyle fallback,
) {
  var cursor = 0;
  for (final span in result.spans) {
    if (span.start > cursor) {
      _appendTextPiece(
        out,
        result.text.substring(cursor, span.start),
        fallback,
      );
    }
    _appendTextPiece(
      out,
      result.text.substring(span.start, span.end),
      span.style,
    );
    cursor = span.end;
  }
  if (cursor < result.text.length) {
    _appendTextPiece(out, result.text.substring(cursor), fallback);
  }
}

bool _isAsciiPunctuation(int c) {
  return (c >= 0x21 && c <= 0x2F) ||
      (c >= 0x3A && c <= 0x40) ||
      (c >= 0x5B && c <= 0x60) ||
      (c >= 0x7B && c <= 0x7E);
}

int _runLength(String s, int start, int codeUnit) {
  var i = start;
  while (i < s.length && s.codeUnitAt(i) == codeUnit) {
    i++;
  }
  return i - start;
}

int _findCodeSpanClose(String s, int from, int runLength) {
  var i = from;
  while (i < s.length) {
    if (s.codeUnitAt(i) != _charBacktick) {
      i++;
      continue;
    }
    final run = _runLength(s, i, _charBacktick);
    if (run == runLength) return i;
    i += run;
  }
  return -1;
}

int? _runeAt(String s, int index) {
  if (index < 0 || index >= s.length) return null;
  final c = s.codeUnitAt(index);
  if (c >= 0xD800 && c <= 0xDBFF && index + 1 < s.length) {
    final low = s.codeUnitAt(index + 1);
    if (low >= 0xDC00 && low <= 0xDFFF) {
      return 0x10000 + ((c - 0xD800) << 10) + (low - 0xDC00);
    }
  }
  return c;
}

int? _runeBefore(String s, int index) {
  if (index <= 0) return null;
  final c = s.codeUnitAt(index - 1);
  if (c >= 0xDC00 && c <= 0xDFFF && index >= 2) {
    final high = s.codeUnitAt(index - 2);
    if (high >= 0xD800 && high <= 0xDBFF) {
      return 0x10000 + ((high - 0xD800) << 10) + (c - 0xDC00);
    }
  }
  return c;
}

bool _isUnicodeWhitespace(int? r) {
  if (r == null) return true;
  if (r == 0x20 ||
      r == 0x09 ||
      r == 0x0A ||
      r == 0x0D ||
      r == 0x0B ||
      r == 0x0C ||
      r == 0x85 ||
      r == 0xA0) {
    return true;
  }
  return (r >= 0x2000 && r <= 0x200A) ||
      r == 0x2028 ||
      r == 0x2029 ||
      r == 0x202F ||
      r == 0x205F ||
      r == 0x1680 ||
      r == 0x3000;
}

bool _isUnicodePunctuation(int? r) {
  if (r == null) return false;
  if ((r >= 0x21 && r <= 0x2F) ||
      (r >= 0x3A && r <= 0x40) ||
      (r >= 0x5B && r <= 0x60) ||
      (r >= 0x7B && r <= 0x7E)) {
    return true;
  }
  return (r >= 0x2010 && r <= 0x2027) ||
      (r >= 0x2030 && r <= 0x205E) ||
      (r >= 0x3001 && r <= 0x303F) ||
      (r >= 0xFF01 && r <= 0xFF0F) ||
      (r >= 0xFF1A && r <= 0xFF20) ||
      (r >= 0xFF3B && r <= 0xFF40) ||
      (r >= 0xFF5B && r <= 0xFF65);
}

class _Flanking {
  const _Flanking(this.canOpen, this.canClose);
  final bool canOpen;
  final bool canClose;
}

_Flanking _delimiterFlanking(String s, int start, int end, int marker) {
  final before = _runeBefore(s, start);
  final after = _runeAt(s, end);
  final beforeWhite = _isUnicodeWhitespace(before);
  final afterWhite = _isUnicodeWhitespace(after);
  final beforePunct = _isUnicodePunctuation(before);
  final afterPunct = _isUnicodePunctuation(after);
  final leftFlanking =
      !afterWhite && (!afterPunct || beforeWhite || beforePunct);
  final rightFlanking =
      !beforeWhite && (!beforePunct || afterWhite || afterPunct);
  if (marker == _charUnderscore) {
    return _Flanking(
      leftFlanking && (!rightFlanking || beforePunct),
      rightFlanking && (!leftFlanking || afterPunct),
    );
  }
  return _Flanking(leftFlanking, rightFlanking);
}

bool _isCjkOrWideRune(int? r) {
  if (r == null) return false;
  return (r >= 0x2E80 && r <= 0x9FFF) ||
      (r >= 0xAC00 && r <= 0xD7AF) ||
      (r >= 0xF900 && r <= 0xFAFF) ||
      (r >= 0xFE30 && r <= 0xFE4F) ||
      (r >= 0xFF00 && r <= 0xFFEF) ||
      (r >= 0x20000 && r <= 0x3FFFF) ||
      (r >= 0x2000 && r <= 0x206F);
}

List<_InlinePiece> _scanInline(String s, InlineStyle style, bool allowLinks) {
  final pieces = <_InlinePiece>[];
  var i = 0;
  var textStart = 0;
  void flushPlain(int end) {
    if (end > textStart) {
      _appendTextPiece(pieces, s.substring(textStart, end), style);
    }
  }

  while (i < s.length) {
    final c = s.codeUnitAt(i);

    if (c == _charNewline) {
      flushPlain(i);
      var j = i + 1;
      while (j < s.length) {
        final w = s.codeUnitAt(j);
        if (w != _charSpace && w != _charTab) break;
        j++;
      }
      pieces.add(_InlinePiece.softBreak(style));
      i = j;
      textStart = i;
      continue;
    }

    if (c == _charSpace || c == _charTab) {
      var j = i;
      while (j < s.length) {
        final w = s.codeUnitAt(j);
        if (w != _charSpace && w != _charTab) break;
        j++;
      }
      if (j < s.length && s.codeUnitAt(j) == _charNewline) {
        flushPlain(i);
        var trailingSpaces = 0;
        for (var k = i; k < j; k++) {
          if (s.codeUnitAt(k) == _charSpace) trailingSpaces++;
        }
        var k = j + 1;
        while (k < s.length) {
          final w = s.codeUnitAt(k);
          if (w != _charSpace && w != _charTab) break;
          k++;
        }
        if (trailingSpaces >= 2) {
          _appendTextPiece(pieces, '\n', style);
        } else {
          pieces.add(_InlinePiece.softBreak(style));
        }
        i = k;
        textStart = i;
        continue;
      }
      i = j;
      continue;
    }

    if (c == _charBackslash) {
      if (i + 1 < s.length) {
        final next = s.codeUnitAt(i + 1);
        if (next == _charNewline) {
          flushPlain(i);
          _appendTextPiece(pieces, '\n', style);
          var k = i + 2;
          while (k < s.length) {
            final w = s.codeUnitAt(k);
            if (w != _charSpace && w != _charTab) break;
            k++;
          }
          i = k;
          textStart = i;
          continue;
        }
        if (_isAsciiPunctuation(next)) {
          flushPlain(i);
          _appendTextPiece(pieces, s.substring(i + 1, i + 2), style);
          i += 2;
          textStart = i;
          continue;
        }
      }
      i++;
      continue;
    }

    if (c == _charBacktick) {
      flushPlain(i);
      final run = _runLength(s, i, _charBacktick);
      final contentStart = i + run;
      final closeStart = _findCodeSpanClose(s, contentStart, run);
      if (closeStart < 0) {
        _appendTextPiece(pieces, s.substring(i, contentStart), style);
      } else {
        var code = s.substring(contentStart, closeStart).replaceAll('\n', ' ');
        if (code.length >= 2 &&
            code.startsWith(' ') &&
            code.endsWith(' ') &&
            code.trim().isNotEmpty) {
          code = code.substring(1, code.length - 1);
        }
        _appendTextPiece(pieces, code, style.copyWith(monospace: true));
      }
      i = closeStart < 0 ? contentStart : closeStart + run;
      textStart = i;
      continue;
    }

    if (c == _charStar || c == _charUnderscore || c == _charTilde) {
      final run = _runLength(s, i, c);
      if (c == _charTilde && run > 2) {
        i += run;
        continue;
      }
      flushPlain(i);
      final flanking = _delimiterFlanking(s, i, i + run, c);
      pieces.add(
        _InlinePiece.delimiter(
          s.substring(i, i + run),
          style,
          flanking.canOpen,
          flanking.canClose,
        ),
      );
      i += run;
      textStart = i;
      continue;
    }

    if (c == 0x21 &&
        i + 1 < s.length &&
        s.codeUnitAt(i + 1) == 0x5B &&
        allowLinks) {
      final image = _parseLinkAt(s, i + 1);
      if (image != null) {
        flushPlain(i);
        final linkStyle = _withLinkStyle(style, image.destination);
        final altPieces = _scanInline(image.label, linkStyle, false);
        final alt = _finalizeInline(altPieces);
        _appendResultPieces(pieces, alt, linkStyle);
        i = image.end;
        textStart = i;
        continue;
      }
    }

    if (c == 0x5B && allowLinks) {
      final link = _parseLinkAt(s, i);
      if (link != null) {
        flushPlain(i);
        final linkStyle = _withLinkStyle(style, link.destination);
        final labelPieces = _scanInline(link.label, linkStyle, false);
        final label = _finalizeInline(labelPieces);
        _appendResultPieces(pieces, label, linkStyle);
        i = link.end;
        textStart = i;
        continue;
      }
    }

    if (c == 0x3C) {
      final auto = _tryAutolink(s, i);
      if (auto != null) {
        flushPlain(i);
        final linkStyle = _withLinkStyle(style, auto.destination);
        _appendTextPiece(pieces, auto.label, linkStyle);
        i = auto.end;
        textStart = i;
        continue;
      }
    }

    if (c == 0x26) {
      final entity = _decodeEntityAt(s, i);
      if (entity != null) {
        flushPlain(i);
        _appendTextPiece(pieces, entity.text, style);
        i = entity.end;
        textStart = i;
        continue;
      }
    }

    i++;
  }
  flushPlain(s.length);
  return pieces;
}

InlineStyle _withLinkStyle(InlineStyle base, String href) {
  final lower = href.toLowerCase();
  final external =
      lower.startsWith('http://') ||
      lower.startsWith('https://') ||
      lower.startsWith('mailto:') ||
      lower.startsWith('ftp://') ||
      lower.startsWith('tel:');
  return base.copyWith(
    linkHref: href,
    linkKind: external ? 'external' : 'internal',
  );
}

class _ParsedLink {
  const _ParsedLink(this.label, this.destination, this.end);
  final String label;
  final String destination;
  final int end;
}

int _findClosingBracket(String s, int openBracket) {
  var depth = 0;
  var i = openBracket;
  while (i < s.length) {
    final c = s.codeUnitAt(i);
    if (c == _charBackslash) {
      i += 2;
      continue;
    }
    if (c == _charBacktick) {
      final run = _runLength(s, i, _charBacktick);
      final close = _findCodeSpanClose(s, i + run, run);
      if (close >= 0) {
        i = close + run;
      } else {
        i += run;
      }
      continue;
    }
    if (c == 0x5B) {
      depth++;
    } else if (c == 0x5D) {
      depth--;
      if (depth == 0) return i;
      if (depth < 0) return -1;
    }
    i++;
  }
  return -1;
}

bool _isLinkSpace(int c) {
  return c == _charSpace || c == _charTab || c == _charNewline;
}

_ParsedLink? _parseLinkAt(String s, int openBracket) {
  final close = _findClosingBracket(s, openBracket);
  if (close < 0 || close + 1 >= s.length) return null;
  if (s.codeUnitAt(close + 1) != 0x28) return null;
  var k = close + 2;
  while (k < s.length && _isLinkSpace(s.codeUnitAt(k))) {
    k++;
  }
  var destination = '';
  if (k < s.length && s.codeUnitAt(k) == 0x3C) {
    k++;
    final start = k;
    while (k < s.length) {
      final c = s.codeUnitAt(k);
      if (c == _charBackslash && k + 1 < s.length) {
        k += 2;
        continue;
      }
      if (c == 0x3E || c == _charNewline) break;
      k++;
    }
    if (k >= s.length || s.codeUnitAt(k) != 0x3E) return null;
    destination = s.substring(start, k);
    k++;
  } else if (k < s.length &&
      (s.codeUnitAt(k) == 0x22 || s.codeUnitAt(k) == 0x27)) {
    destination = '';
  } else {
    final start = k;
    var parens = 0;
    while (k < s.length) {
      final c = s.codeUnitAt(k);
      if (c == _charBackslash && k + 1 < s.length) {
        k += 2;
        continue;
      }
      if (_isLinkSpace(c)) break;
      if (c == 0x28) {
        parens++;
        k++;
        continue;
      }
      if (c == 0x29) {
        if (parens == 0) break;
        parens--;
        k++;
        continue;
      }
      k++;
    }
    destination = s.substring(start, k);
  }
  while (k < s.length && _isLinkSpace(s.codeUnitAt(k))) {
    k++;
  }
  if (k < s.length) {
    final quote = s.codeUnitAt(k);
    if (quote == 0x22 || quote == 0x27 || quote == 0x28) {
      final closer = quote == 0x28 ? 0x29 : quote;
      k++;
      var found = false;
      while (k < s.length) {
        final c = s.codeUnitAt(k);
        if (c == _charBackslash && k + 1 < s.length) {
          k += 2;
          continue;
        }
        if (c == closer) {
          found = true;
          k++;
          break;
        }
        k++;
      }
      if (!found) return null;
      while (k < s.length && _isLinkSpace(s.codeUnitAt(k))) {
        k++;
      }
    }
  }
  if (k >= s.length || s.codeUnitAt(k) != 0x29) return null;
  return _ParsedLink(
    s.substring(openBracket + 1, close),
    _unescapeMarkdown(destination),
    k + 1,
  );
}

class _ParsedAutolink {
  const _ParsedAutolink(this.label, this.destination, this.end);
  final String label;
  final String destination;
  final int end;
}

final RegExp _uriAutolink = RegExp(r'^[A-Za-z][A-Za-z0-9+.-]{1,31}:[^\s<>]*>');
final RegExp _emailAutolink = RegExp(
  r"^[A-Za-z0-9.!#$%&'*+/=?^_\x60{|}~-]+@[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?(?:\.[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?)*>",
);

_ParsedAutolink? _tryAutolink(String s, int start) {
  if (start + 1 >= s.length || s.codeUnitAt(start) != 0x3C) return null;
  final rest = s.substring(start + 1);
  final uri = _uriAutolink.firstMatch(rest);
  if (uri != null) {
    final matched = uri.group(0)!;
    final label = matched.substring(0, matched.length - 1);
    return _ParsedAutolink(label, label, start + 1 + matched.length);
  }
  final email = _emailAutolink.firstMatch(rest);
  if (email != null) {
    final matched = email.group(0)!;
    final label = matched.substring(0, matched.length - 1);
    return _ParsedAutolink(label, 'mailto:$label', start + 1 + matched.length);
  }
  return null;
}

class _EntityMatch {
  const _EntityMatch(this.text, this.end);
  final String text;
  final int end;
}

const Map<String, String> _namedEntities = <String, String>{
  'amp': '&',
  'lt': '<',
  'gt': '>',
  'quot': '"',
  'apos': '\u0027',
  'nbsp': '\u00A0',
  'copy': '\u00A9',
  'reg': '\u00AE',
  'trade': '\u2122',
  'mdash': '\u2014',
  'ndash': '\u2013',
  'hellip': '\u2026',
  'ldquo': '\u201C',
  'rdquo': '\u201D',
  'lsquo': '\u2018',
  'rsquo': '\u2019',
  'middot': '\u00B7',
  'times': '\u00D7',
  'divide': '\u00F7',
  'deg': '\u00B0',
  'plusmn': '\u00B1',
  'yen': '\u00A5',
  'euro': '\u20AC',
  'pound': '\u00A3',
  'laquo': '\u00AB',
  'raquo': '\u00BB',
  'bull': '\u2022',
};

final RegExp _hexEntityDigits = RegExp(r'^[0-9A-Fa-f]+$');
final RegExp _decimalEntityDigits = RegExp(r'^[0-9]+$');

String _entityTextFromCodePoint(int? cp) {
  if (cp == null ||
      cp <= 0 ||
      cp > 0x10FFFF ||
      (cp >= 0xD800 && cp <= 0xDFFF)) {
    return '\uFFFD';
  }
  return String.fromCharCode(cp);
}

_EntityMatch? _decodeEntityAt(String s, int amp) {
  if (amp >= s.length || s.codeUnitAt(amp) != 0x26) return null;
  final semi = s.indexOf(';', amp + 1);
  if (semi < 0 || semi - amp > 34) return null;
  final body = s.substring(amp + 1, semi);
  if (body.isEmpty) return null;
  String? text;
  if (body.startsWith('#x') || body.startsWith('#X')) {
    final digits = body.substring(2);
    if (_hexEntityDigits.hasMatch(digits)) {
      text = _entityTextFromCodePoint(int.tryParse(digits, radix: 16));
    }
  } else if (body.startsWith('#')) {
    final digits = body.substring(1);
    if (_decimalEntityDigits.hasMatch(digits)) {
      text = _entityTextFromCodePoint(int.tryParse(digits));
    }
  } else {
    text = _namedEntities[body];
  }
  if (text == null) return null;
  return _EntityMatch(text, semi + 1);
}

String _unescapeMarkdown(String s) {
  final out = StringBuffer();
  var i = 0;
  while (i < s.length) {
    final c = s.codeUnitAt(i);
    if (c == _charBackslash &&
        i + 1 < s.length &&
        _isAsciiPunctuation(s.codeUnitAt(i + 1))) {
      out.writeCharCode(s.codeUnitAt(i + 1));
      i += 2;
      continue;
    }
    if (c == 0x26) {
      final entity = _decodeEntityAt(s, i);
      if (entity != null) {
        out.write(entity.text);
        i = entity.end;
        continue;
      }
    }
    var j = i + 1;
    while (j < s.length) {
      final next = s.codeUnitAt(j);
      if (next == _charBackslash || next == 0x26) break;
      j++;
    }
    out.write(s.substring(i, j));
    i = j;
  }
  return out.toString();
}

class _DelimEntry {
  _DelimEntry(this.pieceIndex, this.piece);
  final int pieceIndex;
  final _InlinePiece piece;
  bool active = true;
}

_InlineResult _finalizeInline(List<_InlinePiece> pieces) {
  final entries = <_DelimEntry>[];
  for (var p = 0; p < pieces.length; p++) {
    if (pieces[p].isDelimiter) entries.add(_DelimEntry(p, pieces[p]));
  }
  final matches = <_DelimMatch>[];

  for (var ci = 0; ci < entries.length; ci++) {
    final closer = entries[ci];
    if (!closer.active || !closer.piece.canClose) continue;
    while (closer.active && closer.piece.remaining > 0) {
      _DelimEntry? opener;
      var openerIndex = -1;
      for (var k = ci - 1; k >= 0; k--) {
        final candidate = entries[k];
        if (!candidate.active) continue;
        if (candidate.piece.delimiter != closer.piece.delimiter) continue;
        if (!candidate.piece.canOpen || candidate.piece.remaining <= 0) {
          continue;
        }
        final ruleOfThree =
            closer.piece.delimiter != _charTilde &&
            (candidate.piece.canClose || closer.piece.canOpen) &&
            (candidate.piece.text.length + closer.piece.text.length) % 3 == 0 &&
            !(candidate.piece.text.length % 3 == 0 &&
                closer.piece.text.length % 3 == 0);
        if (ruleOfThree) continue;
        opener = candidate;
        openerIndex = k;
        break;
      }
      if (opener == null) break;
      final openPiece = opener.piece;
      final closePiece = closer.piece;
      final use = openPiece.remaining >= 2 && closePiece.remaining >= 2 ? 2 : 1;
      openPiece.rightTrim += use;
      closePiece.leftTrim += use;
      matches.add(_DelimMatch(opener.pieceIndex, closer.pieceIndex, use));
      for (var k = openerIndex + 1; k < ci; k++) {
        entries[k].active = false;
      }
    }
  }

  final boldDiff = List<int>.filled(pieces.length + 1, 0);
  final italicDiff = List<int>.filled(pieces.length + 1, 0);
  for (final match in matches) {
    final start = match.openPiece + 1;
    final end = match.closePiece;
    if (start >= end) continue;
    if (match.use >= 2) {
      boldDiff[start]++;
      boldDiff[end]--;
    } else {
      italicDiff[start]++;
      italicDiff[end]--;
    }
  }

  final atoms = <_FinalAtom>[];
  var boldActive = 0;
  var italicActive = 0;
  for (var p = 0; p < pieces.length; p++) {
    boldActive += boldDiff[p];
    italicActive += italicDiff[p];
    final piece = pieces[p];
    var style = piece.style;
    if (boldActive > 0 || italicActive > 0) {
      style = style.copyWith(
        bold: boldActive > 0 ? true : null,
        italic: italicActive > 0 ? true : null,
      );
    }
    if (piece.isSoftBreak) {
      atoms.add(_FinalAtom.breakAt(style));
      continue;
    }
    final text = piece.isDelimiter ? piece.remainingText : piece.text;
    if (text.isEmpty) continue;
    atoms.add(_FinalAtom.text(text, style));
  }

  return _renderFinalAtoms(atoms);
}

int? _nextVisibleRune(List<_FinalAtom> atoms, int from) {
  for (var j = from + 1; j < atoms.length; j++) {
    final atom = atoms[j];
    if (atom.isBreak || atom.text.isEmpty) continue;
    return atom.text.runes.first;
  }
  return null;
}

_InlineResult _renderFinalAtoms(List<_FinalAtom> atoms) {
  final out = _SpanBuilder();
  for (var i = 0; i < atoms.length; i++) {
    final atom = atoms[i];
    if (!atom.isBreak) {
      out.add(atom.text, atom.style);
      continue;
    }
    final left = out.lastRune;
    final right = _nextVisibleRune(atoms, i);
    if (left != null &&
        right != null &&
        !_isCjkOrWideRune(left) &&
        !_isCjkOrWideRune(right)) {
      out.add(' ', atom.style);
    }
  }
  return _InlineResult(out.text, out.buildSpans());
}
