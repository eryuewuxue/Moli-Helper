/// Pure selection-range logic for long-press text selection.
///
/// The reader paints pages with [Text] widgets (not a hand-drawn
/// canvas), but pagination splits blocks into fragments, so Flutter's
/// built-in [SelectableText] cannot span fragments or report block
/// offsets. Selection therefore works on (blockIndex, start, end)
/// anchors — the same anchor space as progress/bookmarks/highlights —
/// and this file holds the testable range maths: expanding a tapped
/// offset to a word, sentence or paragraph.
library;

import 'dart:ui' show Rect;

/// A selected range inside one content block. Offsets are UTF-16
/// indices into the block text, `start < end` for a real selection.
class SelectionRange {
  const SelectionRange({
    required this.blockIndex,
    required this.start,
    required this.end,
  });

  final int blockIndex;
  final int start;
  final int end;

  bool get isEmpty => end <= start;
  int get length => end - start;

  SelectionRange copyWith({int? start, int? end}) => SelectionRange(
    blockIndex: blockIndex,
    start: start ?? this.start,
    end: end ?? this.end,
  );

  @override
  bool operator ==(Object other) =>
      other is SelectionRange &&
      other.blockIndex == blockIndex &&
      other.start == start &&
      other.end == end;

  @override
  int get hashCode => Object.hash(blockIndex, start, end);

  @override
  String toString() => 'SelectionRange(block $blockIndex, $start..$end)';
}

/// One endpoint of a free-form selection: a block plus a UTF-16
/// offset into that block's text. Ordered by (blockIndex, offset).
class SelectionAnchor implements Comparable<SelectionAnchor> {
  const SelectionAnchor(this.blockIndex, this.offset);

  final int blockIndex;
  final int offset;

  @override
  int compareTo(SelectionAnchor other) {
    final byBlock = blockIndex.compareTo(other.blockIndex);
    return byBlock != 0 ? byBlock : offset.compareTo(other.offset);
  }

  bool operator <(SelectionAnchor other) => compareTo(other) < 0;
  bool operator >(SelectionAnchor other) => compareTo(other) > 0;
  bool operator <=(SelectionAnchor other) => compareTo(other) <= 0;
  bool operator >=(SelectionAnchor other) => compareTo(other) >= 0;

  @override
  bool operator ==(Object other) =>
      other is SelectionAnchor &&
      other.blockIndex == blockIndex &&
      other.offset == offset;

  @override
  int get hashCode => Object.hash(blockIndex, offset);

  @override
  String toString() => 'Anchor($blockIndex:$offset)';
}

/// A free-form selection spanning one or more blocks (1.0.4 drag
/// handles). [start] <= [end] always; construction normalises.
class SelectionSpan {
  SelectionSpan(SelectionAnchor a, SelectionAnchor b)
    : start = a <= b ? a : b,
      end = a <= b ? b : a;

  final SelectionAnchor start;
  final SelectionAnchor end;

  bool get isEmpty => start == end;
  bool get isSingleBlock => start.blockIndex == end.blockIndex;

  /// The (start, end) offsets this span covers inside [blockIndex]
  /// (whose text is [blockTextLength] long), or null when the block
  /// is outside the span.
  ({int start, int end})? rangeInBlock(int blockIndex, int blockTextLength) {
    if (blockIndex < start.blockIndex || blockIndex > end.blockIndex) {
      return null;
    }
    final s = blockIndex == start.blockIndex ? start.offset : 0;
    final e = blockIndex == end.blockIndex ? end.offset : blockTextLength;
    final cs = s.clamp(0, blockTextLength);
    final ce = e.clamp(cs, blockTextLength);
    if (ce <= cs) return null;
    return (start: cs, end: ce);
  }

  /// Selected text across blocks; paragraph breaks are preserved as
  /// blank lines so a copied multi-paragraph selection keeps its shape.
  String textOf(List<String> blockTexts) {
    final parts = <String>[];
    for (var i = start.blockIndex; i <= end.blockIndex; i++) {
      if (i < 0 || i >= blockTexts.length) continue;
      final range = rangeInBlock(i, blockTexts[i].length);
      if (range == null) continue;
      parts.add(blockTexts[i].substring(range.start, range.end));
    }
    return parts.join('\n\n');
  }

  @override
  bool operator ==(Object other) =>
      other is SelectionSpan && other.start == start && other.end == end;

  @override
  int get hashCode => Object.hash(start, end);

  @override
  String toString() => 'SelectionSpan($start..$end)';
}

const _sentenceEnders = '。！？!?；;…';
const _closers = '」』”’）)】》〉';

bool _isCjk(int unit) =>
    (unit >= 0x4E00 && unit <= 0x9FFF) ||
    (unit >= 0x3400 && unit <= 0x4DBF) ||
    (unit >= 0xF900 && unit <= 0xFAFF);

bool _isWordUnit(int unit) =>
    _isCjk(unit) ||
    (unit >= 0x30 && unit <= 0x39) ||
    (unit >= 0x41 && unit <= 0x5A) ||
    (unit >= 0x61 && unit <= 0x7A) ||
    unit == 0x5F; // _

bool _isSpaceUnit(int unit) =>
    unit == 0x20 ||
    unit == 0x09 ||
    unit == 0x0A ||
    unit == 0x0D ||
    unit == 0x3000;

/// Expands [offset] to the word around it. Latin/digit runs expand to
/// the whole run; CJK text has no spaces, so a short window (up to
/// [cjkWindow] characters centred on the tap, clipped at punctuation)
/// is used — good enough as the seed the user then adjusts, and what
/// the dictionary lookup receives.
({int start, int end}) wordRangeAt(
  String text,
  int offset, {
  int cjkWindow = 4,
}) {
  if (text.isEmpty) return (start: 0, end: 0);
  var at = offset.clamp(0, text.length - 1);
  // Tapping just past a word (on the following space/punctuation)
  // selects the word before it rather than nothing.
  if (!_isWordUnit(text.codeUnitAt(at)) && at > 0) {
    if (_isWordUnit(text.codeUnitAt(at - 1))) at -= 1;
  }
  if (!_isWordUnit(text.codeUnitAt(at))) {
    return (start: at, end: at + 1);
  }
  if (_isCjk(text.codeUnitAt(at))) {
    var start = at;
    var end = at + 1;
    // Grow alternately left/right up to the window, stopping at
    // punctuation or non-CJK so the seed stays inside one phrase.
    while (end - start < cjkWindow) {
      var grew = false;
      if (start > 0 && _isCjk(text.codeUnitAt(start - 1))) {
        start--;
        grew = true;
        if (end - start >= cjkWindow) break;
      }
      if (end < text.length && _isCjk(text.codeUnitAt(end))) {
        end++;
        grew = true;
      }
      if (!grew) break;
    }
    return (start: start, end: end);
  }
  var start = at;
  while (start > 0 &&
      _isWordUnit(text.codeUnitAt(start - 1)) &&
      !_isCjk(text.codeUnitAt(start - 1))) {
    start--;
  }
  var end = at + 1;
  while (end < text.length &&
      _isWordUnit(text.codeUnitAt(end)) &&
      !_isCjk(text.codeUnitAt(end))) {
    end++;
  }
  return (start: start, end: end);
}

/// Expands [offset] to the sentence containing it: from just after the
/// previous sentence ender (or paragraph start) to the next ender,
/// including trailing closing quotes/brackets. Leading whitespace and
/// opening quotes of the *next* sentence are not swallowed.
({int start, int end}) sentenceRangeAt(String text, int offset) {
  if (text.isEmpty) return (start: 0, end: 0);
  final at = offset.clamp(0, text.length - 1);
  var start = at;
  while (start > 0) {
    final prev = text[start - 1];
    if (_sentenceEnders.contains(prev) || prev == '\n') break;
    start--;
  }
  while (start < text.length && _isSpaceUnit(text.codeUnitAt(start))) {
    start++;
  }
  var end = at;
  while (end < text.length) {
    final ch = text[end];
    end++;
    if (_sentenceEnders.contains(ch)) {
      // Absorb a run of enders (……, ？！) and closing quotes.
      while (end < text.length &&
          (_sentenceEnders.contains(text[end]) ||
              _closers.contains(text[end]))) {
        end++;
      }
      break;
    }
    if (ch == '\n') {
      end--;
      break;
    }
  }
  while (end > start && _isSpaceUnit(text.codeUnitAt(end - 1))) {
    end--;
  }
  if (end <= start) return wordRangeAt(text, at);
  return (start: start, end: end);
}

/// The whole paragraph (block), trimmed of surrounding whitespace.
({int start, int end}) paragraphRange(String text) {
  var start = 0;
  var end = text.length;
  while (start < end && _isSpaceUnit(text.codeUnitAt(start))) {
    start++;
  }
  while (end > start && _isSpaceUnit(text.codeUnitAt(end - 1))) {
    end--;
  }
  return (start: start, end: end);
}

/// True when [text] looks like a single dictionary headword (short, no
/// sentence punctuation), so the toolbar can offer 字典 directly.
bool looksLikeHeadword(String text) {
  final t = text.trim();
  if (t.isEmpty || t.length > 24) return false;
  for (var i = 0; i < t.length; i++) {
    final ch = t[i];
    if (_sentenceEnders.contains(ch) || ch == '\n' || ch == '，' || ch == ',') {
      return false;
    }
  }
  return true;
}

// ---------------------------------------------------------------------------
// Grapheme-cluster boundaries (1.0.5)
//
// Selection endpoints are UTF-16 offsets; landing inside a surrogate
// pair, a combining sequence, a ZWJ emoji, a flag, or a keycap would
// copy/highlight half a character. These helpers snap an offset to a
// cluster boundary without a unicode-tables dependency: they cover
// surrogate pairs, combining marks (main Mn/Me blocks), variation
// selectors, emoji skin-tone modifiers, ZWJ chains, regional-indicator
// flag pairs, keycap sequences and CRLF.
// ---------------------------------------------------------------------------

bool _isHighSurrogateUnit(int u) => u >= 0xD800 && u <= 0xDBFF;
bool _isLowSurrogateUnit(int u) => u >= 0xDC00 && u <= 0xDFFF;

int _codePointAt(String text, int offset) {
  final u = text.codeUnitAt(offset);
  if (_isHighSurrogateUnit(u) && offset + 1 < text.length) {
    final v = text.codeUnitAt(offset + 1);
    if (_isLowSurrogateUnit(v)) {
      return 0x10000 + ((u - 0xD800) << 10) + (v - 0xDC00);
    }
  }
  return u;
}

int _codePointBefore(String text, int offset) {
  // offset is exclusive; returns the code point ending at offset.
  final u = text.codeUnitAt(offset - 1);
  if (_isLowSurrogateUnit(u) && offset >= 2) {
    final v = text.codeUnitAt(offset - 2);
    if (_isHighSurrogateUnit(v)) {
      return 0x10000 + ((v - 0xD800) << 10) + (u - 0xDC00);
    }
  }
  return u;
}

int _codePointLength(int cp) => cp > 0xFFFF ? 2 : 1;

bool _isCombiningMark(int cp) =>
    (cp >= 0x0300 && cp <= 0x036F) || // combining diacriticals
    (cp >= 0x0483 && cp <= 0x0489) ||
    (cp >= 0x0591 && cp <= 0x05BD) ||
    (cp >= 0x0610 && cp <= 0x061A) ||
    (cp >= 0x064B && cp <= 0x065F) ||
    cp == 0x0670 ||
    (cp >= 0x06D6 && cp <= 0x06DC) ||
    (cp >= 0x0E31 && cp <= 0x0E3A) || // Thai marks
    (cp >= 0x0E47 && cp <= 0x0E4E) ||
    (cp >= 0x1AB0 && cp <= 0x1AFF) ||
    (cp >= 0x1DC0 && cp <= 0x1DFF) ||
    (cp >= 0x20D0 && cp <= 0x20F0) || // incl. keycap U+20E3
    (cp >= 0x3099 && cp <= 0x309A) ||
    (cp >= 0xFE00 && cp <= 0xFE0F) || // variation selectors
    (cp >= 0xFE20 && cp <= 0xFE2F) ||
    (cp >= 0x1F3FB && cp <= 0x1F3FF) || // skin-tone modifiers
    (cp >= 0xE0100 && cp <= 0xE01EF); // variation selectors supplement

bool _isRegionalIndicator(int cp) => cp >= 0x1F1E6 && cp <= 0x1F1FF;

const _zwj = 0x200D;

/// Whether [offset] (0..text.length) is a grapheme-cluster boundary.
bool isGraphemeBoundary(String text, int offset) {
  if (offset <= 0 || offset >= text.length) return true;
  final before = _codePointBefore(text, offset);
  final after = _codePointAt(text, offset);
  // Inside a surrogate pair.
  if (_isHighSurrogateUnit(text.codeUnitAt(offset - 1)) &&
      _isLowSurrogateUnit(text.codeUnitAt(offset))) {
    return false;
  }
  if (before == 0x0D && after == 0x0A) return false; // CRLF
  if (_isCombiningMark(after)) return false;
  if (before == _zwj || after == _zwj) return false;
  if (_isRegionalIndicator(before) && _isRegionalIndicator(after)) {
    // Flags pair up: boundary only after an even run of indicators.
    var count = 0;
    var i = offset;
    while (i > 0) {
      final cp = _codePointBefore(text, i);
      if (!_isRegionalIndicator(cp)) break;
      count++;
      i -= _codePointLength(cp);
    }
    return count.isEven;
  }
  return true;
}

/// Snaps [offset] to the nearest cluster boundary at or before it
/// ([forward] false, for a selection start) or at or after it
/// ([forward] true, for a selection end), so a selection always covers
/// whole characters.
int snapToGraphemeBoundary(String text, int offset, {required bool forward}) {
  var at = offset.clamp(0, text.length);
  if (forward) {
    while (at < text.length && !isGraphemeBoundary(text, at)) {
      at++;
    }
  } else {
    while (at > 0 && !isGraphemeBoundary(text, at)) {
      at--;
    }
  }
  return at;
}

/// Offset one whole grapheme cluster after [offset] (clamped).
int nextGraphemeOffset(String text, int offset) {
  if (offset >= text.length) return text.length;
  return snapToGraphemeBoundary(text, offset + 1, forward: true);
}

/// Offset one whole grapheme cluster before [offset] (clamped).
int previousGraphemeOffset(String text, int offset) {
  if (offset <= 0) return 0;
  return snapToGraphemeBoundary(text, offset - 1, forward: false);
}

// ---------------------------------------------------------------------------
// Highlight anchor validation / relocation (1.0.5)
//
// A stored highlight anchor (block/offset) can go stale when a book is
// re-imported or its parsing changes. Painting it anyway underlines
// the wrong words. Validate against the stored excerpt: exact match
// keeps the anchor; otherwise search the chapter text for the excerpt
// and relocate; not found means the highlight is invalid and must not
// be painted at the stale position.
// ---------------------------------------------------------------------------

typedef HighlightAnchor = ({
  int startBlock,
  int startOffset,
  int endBlock,
  int endOffset,
  bool valid,
  bool relocated,
});

HighlightAnchor validateHighlightAnchor({
  required List<String> blockTexts,
  required int startBlock,
  required int startOffset,
  required int endBlock,
  required int endOffset,
  required String excerpt,
}) {
  final wanted = excerpt.trim();
  HighlightAnchor invalid() => (
    startBlock: startBlock,
    startOffset: startOffset,
    endBlock: endBlock,
    endOffset: endOffset,
    valid: false,
    relocated: false,
  );
  if (wanted.isEmpty || blockTexts.isEmpty) return invalid();
  // Fast path: the stored anchor still holds the excerpt.
  if (startBlock >= 0 &&
      endBlock >= startBlock &&
      endBlock < blockTexts.length) {
    final span = SelectionSpan(
      SelectionAnchor(startBlock, startOffset),
      SelectionAnchor(endBlock, endOffset),
    );
    if (span.textOf(blockTexts).trim() == wanted) {
      return (
        startBlock: startBlock,
        startOffset: startOffset,
        endBlock: endBlock,
        endOffset: endOffset,
        valid: true,
        relocated: false,
      );
    }
  }
  // Search the chapter, mapping concatenated offsets back to blocks.
  // Blocks join with the same blank line selection text uses; also try
  // the excerpt with blank lines collapsed to single newlines.
  final buffer = StringBuffer();
  final blockStarts = <int>[];
  for (var i = 0; i < blockTexts.length; i++) {
    if (i > 0) buffer.write('\n\n');
    blockStarts.add(buffer.length);
    buffer.write(blockTexts[i]);
  }
  final joined = buffer.toString();
  var found = joined.indexOf(wanted);
  var foundLength = wanted.length;
  if (found < 0 && wanted.contains('\n\n')) {
    final collapsed = wanted.replaceAll('\n\n', '\n');
    // Search per-block text joined by single newline instead.
    final single = blockTexts.join('\n');
    final at = single.indexOf(collapsed);
    if (at >= 0) {
      // Map through single-newline joins.
      var acc = 0;
      (int, int)? locate(int pos) {
        acc = 0;
        for (var i = 0; i < blockTexts.length; i++) {
          final len = blockTexts[i].length;
          if (pos <= acc + len) return (i, pos - acc);
          acc += len + 1;
        }
        return null;
      }

      final start = locate(at);
      final end = locate(at + collapsed.length);
      if (start != null && end != null) {
        return (
          startBlock: start.$1,
          startOffset: start.$2,
          endBlock: end.$1,
          endOffset: end.$2,
          valid: true,
          relocated: true,
        );
      }
    }
  }
  if (found < 0) return invalid();
  (int, int) locate(int pos) {
    var block = 0;
    for (var i = 0; i < blockStarts.length; i++) {
      if (blockStarts[i] <= pos) block = i;
    }
    final within = pos - blockStarts[block];
    return (block, within.clamp(0, blockTexts[block].length));
  }

  final start = locate(found);
  final end = locate(found + foundLength);
  return (
    startBlock: start.$1,
    startOffset: start.$2,
    endBlock: end.$1,
    endOffset: end.$2,
    valid: true,
    relocated: true,
  );
}

// ---------------------------------------------------------------------------
// Selection overlay box sanitising (1.0.10)
//
// Root cause of the "long thin line before every paragraph" bug: an
// EPUB paragraph with a source first-line indent is built with a
// WidgetSpan placeholder prefix (SizedBox(width: indent, height: 1))
// that maps to zero block-text characters. The display offset of the
// paragraph start therefore points *before* that placeholder, so
// TextPainter.getBoxesForSelection includes it and returns an extra
// box for it: indent-wide (≈2em) but only 1dp tall — painted by the
// overlay as a long thin line floating at the paragraph head, on
// every selected paragraph. (TXT paragraphs use full-height U+3000
// indent characters, whose box merges into the first line box, so
// they never showed the line.)
//
// The overlay must paint text line boxes only. [sanitizeSelectionBoxes]
// drops degenerate sliver boxes — anything far shorter than the
// tallest line box in the same selection (the 1dp placeholder, or a
// sub/superscript placeholder sliver) — while keeping every real
// line box, including a short final line (full line height, narrow
// width) and a single-character selection. If every box is a sliver
// (selection covering only a placeholder run) the input is returned
// unchanged rather than painting nothing.
// ---------------------------------------------------------------------------

/// True when [box] is a placeholder sliver rather than a text line
/// box, judged against [lineHeight] (the tallest box in the set).
bool isSelectionSliverBox(Rect box, double lineHeight) =>
    box.height <= 0 || box.width <= 0 || box.height < lineHeight * 0.35;

/// [boxes] with placeholder slivers removed (see above). Order and
/// the surviving rects are unchanged.
List<Rect> sanitizeSelectionBoxes(List<Rect> boxes) {
  if (boxes.length < 2) return boxes;
  var lineHeight = 0.0;
  for (final box in boxes) {
    if (box.height > lineHeight) lineHeight = box.height;
  }
  if (lineHeight <= 0) return boxes;
  final kept = [
    for (final box in boxes)
      if (!isSelectionSliverBox(box, lineHeight)) box,
  ];
  return kept.isEmpty ? boxes : kept;
}

// ---------------------------------------------------------------------------
// Selection read-aloud chunks
//
// The selection toolbar's 朗读 speaks only the selected text, in
// place. Chunks carry their offsets in the selection text so the
// reader can paint the chunk currently being spoken as a stronger
// colour block and follow it across pages.
// ---------------------------------------------------------------------------

typedef SelectionSpeechChunk = ({String text, int start, int end});

/// Splits [text] into speakable chunks on sentence boundaries,
/// each at most [limit] UTF-16 units where possible, preserving
/// the offset of every chunk in [text]. Whitespace-only spans
/// are skipped; chunk text is trimmed but [SelectionSpeechChunk]
/// offsets still cover the trimmed span exactly.
List<SelectionSpeechChunk> splitSelectionSpeechChunks(
  String text, {
  int limit = 80,
}) {
  final chunks = <SelectionSpeechChunk>[];
  var start = 0;
  while (start < text.length) {
    while (start < text.length && _isSpaceUnit(text.codeUnitAt(start))) {
      start++;
    }
    if (start >= text.length) break;
    var end = start;
    var lastBreak = -1;
    while (end < text.length && end - start < limit) {
      final ch = text[end];
      end++;
      if (_sentenceEnders.contains(ch) || ch == '\n') {
        // Absorb trailing closers / ender runs into this chunk.
        while (end < text.length &&
            (_sentenceEnders.contains(text[end]) ||
                _closers.contains(text[end]))) {
          end++;
        }
        lastBreak = end;
        break;
      }
      if (ch == '，' || ch == ',' || ch == '、' || ch == ' ') {
        lastBreak = end;
      }
    }
    if (end >= text.length) {
      end = text.length;
    } else if (end - start >= limit && lastBreak > start) {
      end = lastBreak;
    }
    var trimmedEnd = end;
    while (trimmedEnd > start &&
        _isSpaceUnit(text.codeUnitAt(trimmedEnd - 1))) {
      trimmedEnd--;
    }
    if (trimmedEnd > start) {
      chunks.add((
        text: text.substring(start, trimmedEnd),
        start: start,
        end: trimmedEnd,
      ));
    }
    start = end;
  }
  return chunks;
}

/// Maps an offset in [SelectionSpan.textOf] output back to a
/// block anchor. Blocks join with a blank line in that output;
/// offsets inside the separator map to the end of the block
/// before it.
SelectionAnchor anchorForSelectionTextOffset(
  SelectionSpan span,
  List<String> blockTexts,
  int offset,
) {
  var remaining = offset;
  for (var i = span.start.blockIndex; i <= span.end.blockIndex; i++) {
    if (i < 0 || i >= blockTexts.length) continue;
    final range = span.rangeInBlock(i, blockTexts[i].length);
    if (range == null) continue;
    final length = range.end - range.start;
    if (remaining <= length) {
      return SelectionAnchor(i, range.start + remaining);
    }
    remaining -= length;
    // Blank-line separator between blocks in textOf output.
    if (remaining < 2) return SelectionAnchor(i, range.end);
    remaining -= 2;
  }
  return span.end;
}
