import 'dart:math' as math;
import 'dart:typed_data';

import '../../core/content_block.dart';

/// A background-coloured range painted behind block text: a persisted
/// highlight or the live long-press selection. Offsets are into the
/// block text; colour is ARGB.
enum HighlightKind { background, underline }

class HighlightSpan {
  const HighlightSpan({
    required this.start,
    required this.end,
    required this.colorArgb,
    this.kind = HighlightKind.background,
  });

  final int start;
  final int end;
  final int colorArgb;

  /// Saved 划线 render as a real underline; only the live selection
  /// (drawn separately as an overlay) uses a background block.
  final HighlightKind kind;

  @override
  bool operator ==(Object other) =>
      other is HighlightSpan &&
      other.start == start &&
      other.end == end &&
      other.colorArgb == colorArgb &&
      other.kind == kind;

  @override
  int get hashCode => Object.hash(start, end, colorArgb, kind);
}

/// Column index of every table cell, honouring row-spans from earlier
/// rows. Shared by table measuring and painting.
List<List<int>> tableCellColumns(ContentBlock block) {
  final rows = block.tableRows;
  final occupied = <int, Set<int>>{};
  final result = <List<int>>[];
  for (var r = 0; r < rows.length; r++) {
    final columnsOfRow = <int>[];
    var column = 0;
    for (final cell in rows[r].cells) {
      while (occupied[r]?.contains(column) ?? false) {
        column++;
      }
      columnsOfRow.add(column);
      for (var dr = 1; dr < cell.rowSpan; dr++) {
        for (var dc = 0; dc < cell.colSpan; dc++) {
          (occupied[r + dr] ??= <int>{}).add(column + dc);
        }
      }
      column += cell.colSpan;
    }
    result.add(columnsOfRow);
  }
  return result;
}

/// Start offset of every table cell in [ContentBlock.text] (cells are
/// tab-joined, rows newline-joined). Lets block-level highlight ranges
/// be mapped into cell-local ranges for painting (1.0.5).
List<List<int>> tableCellTextOffsets(ContentBlock block) {
  final result = <List<int>>[];
  var offset = 0;
  for (final row in block.tableRows) {
    final rowOffsets = <int>[];
    for (final cell in row.cells) {
      rowOffsets.add(offset);
      offset += cell.text.length + 1; // tab (or the row's newline)
    }
    result.add(rowOffsets);
  }
  return result;
}

/// Estimated resident bytes of one loaded chapter: asset bytes plus
/// block text (UTF-16) and a per-span allowance. Used by the reader's
/// chapter-cache byte budget (1.0.5 memory audit): three cached
/// chapters of a picture book must not pin the whole book in RAM.
int estimateChapterBytes(
  List<ContentBlock> blocks,
  Map<int, Uint8List> assets,
) {
  var bytes = 0;
  for (final value in assets.values) {
    bytes += value.length;
  }
  for (final block in blocks) {
    bytes += block.text.length * 2 + 128;
    bytes += block.spans.length * 96;
    for (final row in block.tableRows) {
      for (final cell in row.cells) {
        bytes += cell.text.length * 2 + 64 + cell.spans.length * 96;
      }
    }
    bytes += (block.svgText?.length ?? 0) * 2;
    bytes += (block.imageCaption?.length ?? 0) * 2;
  }
  return bytes;
}

/// Evicts entries from [cache] (oldest first, never [keepKey]) until
/// the summed [bytesOf] fits [budgetBytes]. Returns the evicted keys.
/// A single kept entry larger than the budget stays: the current
/// chapter must remain readable; its neighbours go instead.
List<int> evictToByteBudget<T>(
  Map<int, T> cache, {
  required int keepKey,
  required int Function(T value) bytesOf,
  required int budgetBytes,
}) {
  var total = 0;
  for (final value in cache.values) {
    total += bytesOf(value);
  }
  final evicted = <int>[];
  for (final key in cache.keys.toList()) {
    if (total <= budgetBytes) break;
    if (key == keepKey) continue;
    total -= bytesOf(cache[key] as T);
    cache.remove(key);
    evicted.add(key);
  }
  return evicted;
}

/// Merges highlight/selection background ranges into a block's styled
/// spans. Existing spans are split at highlight boundaries and gain the
/// highlight background (publisher foreground/bold/link behaviour is
/// preserved); uncovered highlight ranges become plain highlighted
/// spans. Background colour does not affect layout, so pagination
/// measured without highlights stays exact with them.
List<InlineSpanData> mergeHighlightSpans(
  List<InlineSpanData> spans,
  List<HighlightSpan> highlights,
  int rangeStart,
  int rangeEnd,
) {
  if (highlights.isEmpty) return spans;
  final clipped = <HighlightSpan>[
    for (final h in highlights)
      if (h.end > rangeStart && h.start < rangeEnd)
        HighlightSpan(
          start: h.start.clamp(rangeStart, rangeEnd),
          end: h.end.clamp(rangeStart, rangeEnd),
          colorArgb: h.colorArgb,
          kind: h.kind,
        ),
  ]..sort((a, b) => a.start.compareTo(b.start));
  if (clipped.isEmpty) return spans;

  HighlightSpan? highlightAt(int offset) {
    for (final h in clipped) {
      if (offset >= h.start && offset < h.end) return h;
    }
    return null;
  }

  InlineStyle applyHighlight(InlineStyle style, HighlightSpan? h) {
    if (h == null) return style;
    return h.kind == HighlightKind.underline
        ? style.copyWith(underlineArgb: h.colorArgb)
        : style.copyWith(backgroundArgb: h.colorArgb);
  }

  final result = <InlineSpanData>[];
  final covered = <(int, int)>[];
  for (final span in spans) {
    // Split at every highlight boundary inside this span.
    final cuts = <int>{span.start, span.end};
    for (final h in clipped) {
      if (h.start > span.start && h.start < span.end) cuts.add(h.start);
      if (h.end > span.start && h.end < span.end) cuts.add(h.end);
    }
    final sorted = cuts.toList()..sort();
    for (var i = 0; i + 1 < sorted.length; i++) {
      final from = sorted[i];
      final to = sorted[i + 1];
      if (to <= from) continue;
      result.add(
        InlineSpanData(
          start: from,
          end: to,
          style: applyHighlight(span.style, highlightAt(from)),
        ),
      );
      covered.add((from, to));
    }
  }
  // Highlight ranges with no styled span underneath.
  for (final h in clipped) {
    var cursor = h.start;
    final overlaps =
        covered.where((c) => c.$2 > h.start && c.$1 < h.end).toList()
          ..sort((a, b) => a.$1.compareTo(b.$1));
    for (final (from, to) in overlaps) {
      if (from > cursor) {
        result.add(
          InlineSpanData(
            start: cursor,
            end: from,
            style: applyHighlight(const InlineStyle(), h),
          ),
        );
      }
      cursor = math.max(cursor, to);
    }
    if (cursor < h.end) {
      result.add(
        InlineSpanData(
          start: cursor,
          end: h.end,
          style: applyHighlight(const InlineStyle(), h),
        ),
      );
    }
  }
  result.sort((a, b) => a.start.compareTo(b.start));
  return result;
}

/// Decode width for a page image: display width in physical pixels,
/// clamped so a huge source photo is never decoded at full size on
/// the page-turn path (the pure-image-page jank), while staying sharp.
int imageDecodeWidth({
  required double displayWidth,
  required double devicePixelRatio,
}) {
  final px = (displayWidth * devicePixelRatio).round();
  return px.clamp(320, 1600);
}
