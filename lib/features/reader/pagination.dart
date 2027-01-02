import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

import '../../core/content_block.dart';
import '../../core/reader_settings.dart';
import 'chinese_conversion.dart';
import 'pagination_helpers.dart';
import 'bubble_rule.dart';
import 'reader_chrome_geometry.dart';

export 'bubble_rule.dart' show BubbleRule, ParagraphCommentBubble;
export 'chinese_conversion.dart';
export 'pagination_helpers.dart';
export 'reader_chrome_geometry.dart';

/// How a fragment participates in page layout (1.0.21 EPUB layout
/// blocks). [normal] is the untouched body-text path; every special
/// layout is isolated behind one of the other values so selection
/// geometry and the painter can opt in or out explicitly.
enum FragmentLayout {
  normal,

  /// Floated image: zero flow height, painted overflowing downward
  /// from its slot; following text wraps beside it ([floatWrap]).
  floatImage,

  /// A floated text box (chat bubble): zero flow height, painted at its
  /// natural box height; following text wraps beside it ([floatWrap]).
  floatText,

  /// Text narrowed beside an active float (see [PageFragment.indentLeft]
  /// / [PageFragment.indentRight]).
  floatWrap,

  /// Fixed-layout page image: contain-scaled, alone on its page.
  fixedPage,

  /// `position:absolute/fixed`: zero flow height, painted as a page
  /// overlay at the pos* fractions.
  overlay,

  /// Vertical writing: columns right-to-left, glyphs top-to-bottom.
  vertical,

  /// Multi-column text (`column-count >= 2`), left column first.
  columns,

  /// Invisible filler restoring the flow column height after a
  /// cleared float (the float image itself is zero-height in flow,
  /// so without this the next block would paint over it).
  spacer,
}

/// One rendered piece of a content block on a page.
class PageFragment {
  const PageFragment({
    required this.blockIndex,
    required this.type,
    required this.start,
    required this.end,
    required this.leadingGap,
    required this.trailingGap,
    required this.height,
    this.boxTop = false,
    this.boxBottom = false,
    this.tableRowStart = 0,
    this.tableRowEnd = 0,
    this.sliceOffset = 0,
    this.sliceContentHeight = 0,
    this.layout = FragmentLayout.normal,
    this.indentLeft = 0,
    this.indentRight = 0,
    this.visualHeight = 0,
    this.visualWidthFraction = 0,
    this.floatSide,
    this.columnCount = 0,
    this.charsPerColumn = 0,
    this.posTop,
    this.posLeft,
    this.posRight,
    this.posBottom,
    this.posTopEm,
    this.posBottomEm,
    this.entireTable = false,
    this.tableFontShrink = 0,
    this.tableFitScale = 1.0,
    this.tableCanvasWidth = 0,
    this.flexLeft = 0,
    this.flexWidth = 0,
    this.flexTopOffset = 0,
  });

  final int blockIndex;
  final BlockType type;

  /// UTF-16 offsets into [ContentBlock.text]. Always `0..0` for image blocks;
  /// for tables they span the rows in [tableRowStart]..[tableRowEnd].
  final int start;
  final int end;
  final double leadingGap;
  final double trailingGap;

  /// Total painted height, including colour-box vertical padding on the
  /// outer edges ([boxTop]/[boxBottom]), image captions and repeated table
  /// header rows. Pagination and painting share this number.
  final double height;

  /// This fragment carries the box's top padding (outer edge of a run of
  /// same-background blocks, or the first fragment on a page).
  final bool boxTop;

  /// This fragment carries the box's bottom padding.
  final bool boxBottom;

  /// Table row range `[tableRowStart, tableRowEnd)` for table blocks.
  final int tableRowStart;
  final int tableRowEnd;

  /// Intra-fragment slice (1.0.5): when one table row, or an image plus
  /// a very long caption, is taller than a whole page, pagination emits
  /// several fragments for the same content, each [height] tall, and the
  /// painter translates the full [sliceContentHeight]-tall content up by
  /// [sliceOffset] inside a clip. Every pixel stays reachable by turning
  /// pages instead of being clipped away on a single page.
  final double sliceOffset;
  final double sliceContentHeight;

  /// Special-layout participation (1.0.21); [FragmentLayout.normal]
  /// for every ordinary body fragment.
  final FragmentLayout layout;

  /// Side reserve for [FragmentLayout.floatWrap] text: the float's
  /// width plus gutter on the float's side, 0 on the other. Pagination
  /// measured the text at `contentWidth - indentLeft - indentRight`;
  /// the painter pads by exactly these amounts.
  final double indentLeft;
  final double indentRight;

  /// Painted height for zero-flow fragments (float image incl.
  /// caption, overlay block). 0 for in-flow fragments, whose painted
  /// height is [height].
  final double visualHeight;

  /// Painted width as a fraction of the page content width for
  /// float/overlay fragments (0 otherwise), so the painter scales
  /// with the actual page width instead of a stale dp value.
  final double visualWidthFraction;

  /// Float side (`left`/`right`) for [FragmentLayout.floatImage].
  final String? floatSide;

  /// Effective column count for [FragmentLayout.columns] (after
  /// narrow-page clamping) and columns used by a vertical fragment.
  final int columnCount;

  /// Glyphs per column for [FragmentLayout.vertical]; the painter
  /// re-splits the fragment text with exactly this capacity.
  final int charsPerColumn;

  /// `position` offsets as 0..1 page fractions for
  /// [FragmentLayout.overlay] fragments.
  final double? posTop;
  final double? posLeft;
  final double? posRight;
  final double? posBottom;

  /// px/em top/bottom offsets in em (1.0.33, see
  /// [ContentBlock.posTopEm]); wins over the fractions.
  final double? posTopEm;
  final double? posBottomEm;

  /// Whole table on one page (1.0.35): pagination compressed the
  /// table (allow small type) instead of splitting rows, so the
  /// painter must reproduce that exact geometry — [tableFontShrink]
  /// is the shrink pagination solved, fed back through
  /// [ReaderStyles.tableLayoutWhole]. 0 = ordinary base layout.
  final bool entireTable;
  final double tableFontShrink;

  /// Uniform scale applied after measuring the whole table on its
  /// (possibly wider) [tableCanvasWidth] canvas (2026-12-24).
  /// 1 = measured at the page width; old snapshots default to 1.
  final double tableFitScale;

  /// Raw layout width the whole table was measured at before
  /// [tableFitScale]. 0 on old snapshots / non-whole fragments.
  final double tableCanvasWidth;

  /// Flex-row geometry: left/width as fractions of the content width
  /// (flexWidth 0 = not a row item), top offset within the row (dp).
  final double flexLeft;
  final double flexWidth;
  final double flexTopOffset;

  bool get isSlice => sliceContentHeight > height + 0.5;
  bool get isOverlay => layout == FragmentLayout.overlay;
  bool get isSpecialLayout => layout != FragmentLayout.normal;

  bool get isImage => type == BlockType.image;
  bool get isText => !isImage;
  bool get startsBlock => start == 0;

  PageFragment copyWith({
    double? height,
    bool? boxTop,
    bool? boxBottom,
    double? trailingGap,
    FragmentLayout? layout,
  }) {
    return PageFragment(
      blockIndex: blockIndex,
      type: type,
      start: start,
      end: end,
      leadingGap: leadingGap,
      trailingGap: trailingGap ?? this.trailingGap,
      height: height ?? this.height,
      boxTop: boxTop ?? this.boxTop,
      boxBottom: boxBottom ?? this.boxBottom,
      tableRowStart: tableRowStart,
      tableRowEnd: tableRowEnd,
      sliceOffset: sliceOffset,
      sliceContentHeight: sliceContentHeight,
      layout: layout ?? this.layout,
      indentLeft: indentLeft,
      indentRight: indentRight,
      visualHeight: visualHeight,
      visualWidthFraction: visualWidthFraction,
      floatSide: floatSide,
      columnCount: columnCount,
      charsPerColumn: charsPerColumn,
      posTop: posTop,
      posLeft: posLeft,
      posRight: posRight,
      posBottom: posBottom,
      posTopEm: posTopEm,
      posBottomEm: posBottomEm,
      entireTable: entireTable,
      tableFontShrink: tableFontShrink,
      tableFitScale: tableFitScale,
      tableCanvasWidth: tableCanvasWidth,
      flexLeft: flexLeft,
      flexWidth: flexWidth,
      flexTopOffset: flexTopOffset,
    );
  }

  Map<String, dynamic> toJson() => {
    'blockIndex': blockIndex,
    'type': type.name,
    'start': start,
    'end': end,
    'leadingGap': leadingGap,
    'trailingGap': trailingGap,
    'height': height,
    'layout': layout.name,
  };
}

class ReaderPage {
  const ReaderPage({
    required this.fragments,
    this.chapterTitle,
    this.chapterTitleHeight = 0,
    this.volumeTitle,
    this.volumeCoverBlockIndex,
  });

  final List<PageFragment> fragments;

  /// Chapter title block painted at the top of the first page of a
  /// chapter (1.0.3). Null on later pages. The body is shown as the
  /// source has it, even when its first heading repeats the title
  /// (no de-duplication, per user decision 2026-12-28).
  /// [chapterTitleHeight] is the exact height pagination reserved for
  /// it, so measuring and painting share one number.
  final String? chapterTitle;
  final double chapterTitleHeight;

  /// Volume title page （卷扉页）: a whole page with only the volume
  /// name, centred. No body fragments, no chapter header mixing.
  final String? volumeTitle;

  /// 卷首图 block 下标（batch108）：卷扉页有图时全屏显示该图，
  /// 不再只居中卷名。图块本身不进正文分页。
  final int? volumeCoverBlockIndex;
  bool get isVolumePage => volumeTitle != null;

  bool get isEmpty => fragments.isEmpty;

  int get startBlockIndex => fragments.isEmpty ? 0 : fragments.first.blockIndex;
  int get startOffset => fragments.isEmpty ? 0 : fragments.first.start;

  /// Plain text shown on this page, used for bookmark excerpts.
  String plainText(Iterable<ContentBlock> blocks, {int maxChars = 72}) {
    final list = blocks.toList(growable: false);
    final buffer = StringBuffer();
    for (final f in fragments) {
      if (f.isImage || f.blockIndex >= list.length) continue;
      final block = list[f.blockIndex];
      final part = block.text.substring(
        f.start.clamp(0, block.text.length),
        f.end.clamp(0, block.text.length),
      );
      if (block.type == BlockType.paragraph &&
          f.start == 0 &&
          !block.isListItem &&
          !block.isTable &&
          !block.preformatted) {
        buffer.write('\u3000\u3000');
      }
      buffer.write(part);
      buffer.write('\n');
      if (buffer.length >= maxChars + 8) break;
    }
    final clean = buffer
        .toString()
        .replaceAll(RegExp(r'[ \t\u3000]+'), ' ')
        .replaceAll(RegExp(r'\n+'), ' ')
        .trim();
    if (clean.length <= maxChars) return clean;
    return '${clean.substring(0, maxChars).trimRight()}…';
  }
}

int argbOfColor(Color color) {
  int channel(double v) => (v.clamp(0.0, 1.0) * 255).round();
  return (channel(color.a) << 24) |
      (channel(color.r) << 16) |
      (channel(color.g) << 8) |
      channel(color.b);
}

/// Callback for a tapped link run. [start]/[end] are offsets into the
/// block (or cell) text.
typedef LinkTapCallback = void Function(InlineStyle style, int start, int end);

// ---------------------------------------------------------------------------
// Chinese typesetting rules (1.0.9): 行首/行尾禁则 (kinsoku), 标点挤压
// (punctuation compression) and 孤行控制 (widow/orphan) at page breaks.
//
// Scope, deliberately conservative: the framework line breaker already
// applies kinsoku inside a paragraph, so these helpers only guard the
// boundaries pagination itself chooses — a page must not open with a
// closing punctuation mark or close with an opening one, a paragraph
// must not strand a single line at a page top/bottom when one line can
// move with it — plus half-em compression where two full-width
// punctuation marks sit adjacent (the classic 标点挤压 case, e.g. 。」).
// Measuring and painting share the same span tree, so compression can
// never desync pagination from paint; anchors/offsets are untouched.
// ---------------------------------------------------------------------------

/// Punctuation that must never start a line/page （行首禁则）: closing
/// marks, sentence punctuation and closing quotes/brackets.
const _kinsokuLineStartForbidden = <int>{
  0x3001, 0x3002, 0xFF0C, 0xFF0E, 0xFF1B, 0xFF1A, 0xFF1F, 0xFF01, // 、。，．；：？！
  0xFF09, 0x3015, 0xFF3D, 0xFF5D, 0x3009, 0x300B, 0x300D, 0x300F, // ）〕］｝〉》」』
  0x3011, 0x3017, 0x3019, 0x301F, 0x201D, 0x2019, 0x00BB, // 】〗〙〟”’»
  0x30FB, 0x30FC, 0x2026, 0x2025, 0x2014, 0xFF5E, 0xFF05, 0x2030, // ・ー…‥—～％‰
  0x2103, 0x0029, 0x005D, 0x007D, 0x002C, 0x002E, 0x003B, 0x003A, // ℃)]}.,;:
  0x003F, 0x0021, // ?!
};

/// Punctuation that must never end a line/page （行尾禁则）: opening
/// quotes/brackets.
const _kinsokuLineEndForbidden = <int>{
  0xFF08, 0x3014, 0xFF3B, 0xFF5B, 0x3008, 0x300A, 0x300C, 0x300E, // （〔［｛〈《「『
  0x3010, 0x3016, 0x3018, 0x301D, 0x201C, 0x2018, 0x00AB, // 【〖〘〝“‘«
  0x0028, 0x005B, 0x007B, // ([{
};

/// Full-width punctuation eligible for 标点挤压 when adjacent to another
/// full-width punctuation mark.
const _squeezablePunctuation = <int>{
  0x3001,
  0x3002,
  0xFF0C,
  0xFF0E,
  0xFF1B,
  0xFF1A,
  0xFF1F,
  0xFF01,
  0xFF09,
  0x3015,
  0xFF3D,
  0xFF5D,
  0x3009,
  0x300B,
  0x300D,
  0x300F,
  0x3011,
  0x3017,
  0x3019,
  0x301F,
  0x201D,
  0x2019,
  0xFF08,
  0x3014,
  0xFF3B,
  0xFF5B,
  0x3008,
  0x300A,
  0x300C,
  0x300E,
  0x3010,
  0x3016,
  0x3018,
  0x301D,
  0x201C,
  0x2018,
  0x30FB,
  0x2026,
  0x2014,
  0x00B7,
};

bool isKinsokuLineStartForbidden(int codeUnit) =>
    _kinsokuLineStartForbidden.contains(codeUnit);

bool isKinsokuLineEndForbidden(int codeUnit) =>
    _kinsokuLineEndForbidden.contains(codeUnit);

/// Indices in `text[start..end]` whose full-width punctuation should be
/// compressed by half an em because another full-width punctuation mark
/// follows it immediately （标点挤压）. The last index of the range is
/// never squeezed: what follows it is on another page/line.
List<int> punctuationSqueezeIndices(String text, int start, int end) {
  final indices = <int>[];
  final safeEnd = end.clamp(start, text.length);
  for (var i = start; i + 1 < safeEnd; i++) {
    if (_squeezablePunctuation.contains(text.codeUnitAt(i)) &&
        _squeezablePunctuation.contains(text.codeUnitAt(i + 1))) {
      indices.add(i);
    }
  }
  return indices;
}

/// How many of [lineEnds] (block-text offsets where each fitted line
/// ends, in order) a page fragment may take without breaking kinsoku
/// at the page boundary: the next page must not open with a closing
/// mark and this page must not close with an opening mark. Lines move
/// to the next page whole; at least one line always stays so pagination
/// still makes progress on a one-line page.
int kinsokuAdjustedLineCount(String text, List<int> lineEnds) {
  var count = lineEnds.length;
  while (count > 1) {
    final end = lineEnds[count - 1];
    if (end <= 0 || end >= text.length) break;
    final opensNextPageBadly = isKinsokuLineStartForbidden(
      text.codeUnitAt(end),
    );
    final closesPageBadly = isKinsokuLineEndForbidden(text.codeUnitAt(end - 1));
    if (!opensNextPageBadly && !closesPageBadly) break;
    count--;
  }
  return count;
}

class _SpanSegment {
  const _SpanSegment(
    this.displayStart,
    this.displayEnd,
    this.textStart,
    this.textEnd,
  );
  final int displayStart;
  final int displayEnd;
  final int textStart;
  final int textEnd;
}

/// A built [InlineSpan] tree plus the mapping between display offsets
/// (what [TextPainter] line boundaries report, where a ruby/sub/superscript
/// widget run or an indent widget occupies one placeholder character) and
/// offsets into the block text (what pagination anchors use). Measuring
/// and painting both consume this exact tree, so they cannot disagree.
class BuiltSpan {
  BuiltSpan(
    this.span,
    this.plainText,
    this._segments,
    this.recognizers,
    this.placeholderDimensions,
  );

  final InlineSpan span;

  /// Display plain text: block text with widget runs collapsed to U+FFFC.
  final String plainText;
  final List<_SpanSegment> _segments;

  /// Tap recognizers created for link runs; the painting widget owns and
  /// disposes them. Empty when measured without a link callback.
  final List<TapGestureRecognizer> recognizers;

  /// Intrinsic sizes of the widget runs (indent/ruby/sub/superscript),
  /// in order. [TextPainter] requires these before layout; the painted
  /// widgets have the same intrinsic sizes, so measuring and painting
  /// agree.
  final List<PlaceholderDimensions> placeholderDimensions;

  int get plainLength => plainText.length;

  /// Block-text offset corresponding to a display offset (line boundary).
  int textOffsetForDisplay(int displayOffset) {
    if (_segments.isEmpty) return displayOffset;
    for (final segment in _segments) {
      if (displayOffset <= segment.displayStart) return segment.textStart;
      if (displayOffset < segment.displayEnd) {
        final displayLength = segment.displayEnd - segment.displayStart;
        final textLength = segment.textEnd - segment.textStart;
        if (displayLength == textLength) {
          return segment.textStart + (displayOffset - segment.displayStart);
        }
        // Inside a widget run: only its edges are real boundaries.
        return segment.textEnd;
      }
      if (displayOffset == segment.displayEnd) return segment.textEnd;
    }
    return _segments.last.textEnd;
  }

  /// Display offset corresponding to a block-text offset (inverse of
  /// [textOffsetForDisplay]); used to place selection handles at a
  /// caret. Offsets inside a collapsed widget run map to its start.
  int displayOffsetForText(int textOffset) {
    if (_segments.isEmpty) return textOffset;
    for (final segment in _segments) {
      if (textOffset <= segment.textStart) return segment.displayStart;
      if (textOffset < segment.textEnd) {
        final displayLength = segment.displayEnd - segment.displayStart;
        final textLength = segment.textEnd - segment.textStart;
        if (displayLength == textLength) {
          return segment.displayStart + (textOffset - segment.textStart);
        }
        return segment.displayStart;
      }
      if (textOffset == segment.textEnd) return segment.displayEnd;
    }
    return _segments.last.displayEnd;
  }

  void disposeRecognizers() {
    for (final recognizer in recognizers) {
      recognizer.dispose();
    }
    recognizers.clear();
  }
}

/// Table-layout algorithm version (1.0.35): whole-page fit +
/// 6dp shrink floor changed measured geometry, so every table
/// cache key carries this and stale entries can never be served.
const int kTableLayoutCacheVersion = 2;

/// Measured table geometry, shared by pagination and painting.
class TableLayout {
  const TableLayout({
    required this.columnWidths,
    required this.rowHeights,
    required this.headerRowCount,
    required this.fontShrink,
    required this.cellPaddingH,
    required this.cellPaddingV,
    this.rowSliceUnits = const [],
    this.rowSlicePads = const [],
    this.wholeOnPage = false,
    this.fitScale = 1.0,
  });

  final List<double> columnWidths;
  final List<double> rowHeights;

  /// Leading `<thead>` rows, repeated when a table splits across pages.
  final int headerRowCount;

  /// Extra font shrink for very wide tables (1 = none).
  final double fontShrink;
  final double cellPaddingH;
  final double cellPaddingV;

  /// Per-row dominant cell line height / top padding (1.0.33):
  /// an over-tall row slices at whole multiples of its dominant
  /// cell's line height (offset by that cell's top padding), so
  /// a page cut never lands inside a glyph line.
  final List<double> rowSliceUnits;
  final List<double> rowSlicePads;

  /// Pagination must place this table as one atomic block on a
  /// single page (1.0.35): no row split, no glyph slice. Only
  /// [ReaderStyles.tableLayoutForPage] sets it, after proving
  /// [totalHeight] fits the page and [layoutWidth] fits the
  /// content box (small type allowed, down to ~6dp).
  final bool wholeOnPage;

  /// Uniform post-layout scale for an over-wide whole-page fit
  /// (2026-12-24). The table is first measured on a wider virtual
  /// canvas so cells wrap into fewer lines, then the whole painted
  /// geometry (type, padding, borders and spans) is scaled by this
  /// factor. 1 = paint at the measured geometry.
  final double fitScale;

  /// Width/height after [fitScale]; these are the boxes pagination
  /// and the page painter reserve. The raw [layoutWidth]/[totalHeight]
  /// remain the coordinates in which the table was measured.
  double get paintedWidth => layoutWidth * fitScale;
  double get paintedHeight => totalHeight * fitScale;

  TableLayout copyWith({bool? wholeOnPage, double? fitScale}) => TableLayout(
    columnWidths: columnWidths,
    rowHeights: rowHeights,
    headerRowCount: headerRowCount,
    fontShrink: fontShrink,
    cellPaddingH: cellPaddingH,
    cellPaddingV: cellPaddingV,
    rowSliceUnits: rowSliceUnits,
    rowSlicePads: rowSlicePads,
    wholeOnPage: wholeOnPage ?? this.wholeOnPage,
    fitScale: fitScale ?? this.fitScale,
  );

  double get totalHeight => rowHeights.fold(0.0, (a, b) => a + b);

  /// Painted table width (1.0.34): may exceed the content box
  /// for wide tables — the painter wraps it in a horizontal
  /// scroll view instead of shrinking type below readability.
  double get layoutWidth => columnWidths.fold(0.0, (a, b) => a + b);
  double get headerHeight =>
      rowHeights.take(headerRowCount).fold(0.0, (a, b) => a + b);

  double columnX(int column) => columnWidths
      .take(column.clamp(0, columnWidths.length))
      .fold(0.0, (a, b) => a + b);

  double columnsWidth(int column, int span) => columnWidths
      .skip(column.clamp(0, columnWidths.length))
      .take(span)
      .fold(0.0, (a, b) => a + b);

  double rowsHeight(int row, int span) => rowHeights
      .skip(row.clamp(0, rowHeights.length))
      .take(span)
      .fold(0.0, (a, b) => a + b);
}

/// Solved table columns (1.0.35): widths (possibly widened past
/// the content box), the width-driven shrink, and the font
/// facts the whole-page floor needs.
class _TableColumns {
  const _TableColumns({
    required this.widths,
    required this.columnsOf,
    required this.columns,
    required this.widthShrink,
    required this.baseFont,
    required this.maxCellScale,
  });

  final List<double> widths;
  final List<List<int>> columnsOf;
  final int columns;
  final double widthShrink;
  final double baseFont;
  final double maxCellScale;
}

/// Computes the exact text styles once so measuring and painting agree.
///
/// Rich-text policy (EPUB): publisher colours are adapted for readability
/// against the page (or the colour box they sit in) with
/// [adaptArgbForBackground]; bright colour boxes are blended toward the
/// theme surface on dark palettes so they do not glare, and highlights are
/// blended toward the page on dark palettes before the foreground is
/// contrast-checked against them. Layout-affecting source hints (align,
/// first-line indent, line height, list markers, box padding, table grid,
/// image aspect/caption) are all resolved here, in one place, so the
/// paginator's measurements are the painter's measurements.
class ReaderStyles {
  ReaderStyles({
    required this.settings,
    required this.palette,
    this.fontFamilies = const {},
  });

  final ReaderSettings settings;
  final ReadingPalette palette;

  /// Embedded-font resolution for this book: source family name (and
  /// `#700` / `#italic` / `#700italic` variants) to the registered family
  /// name, or null when the embedded face failed to load and the reader
  /// font should be used. Families absent from the map are treated as
  /// named system fonts and referenced verbatim with reader fallback.
  final Map<String, String?> fontFamilies;

  List<String> get _fallback => settings.font.fallback;
  double get _em => settings.fontSize;

  /// Baseline-grid line unit (1.0.32): fixed body line height,
  /// shared by geometry, pagination and rendering so a full
  /// page always ends on the same bottom edge.
  double get lineUnit => ReaderChromeGeometry.lineUnitFor(settings);

  /// [height] snapped UP to a whole number of grid lines (a
  /// heading/quote/divider block occupies whole lines; its text
  /// paints top-aligned and the slack stays inside the block).
  double gridCeil(double height) {
    if (height <= 0) return 0;
    return (height / lineUnit).ceil() * lineUnit;
  }

  /// Invented plain-flow base gaps (heading/image/divider
  /// separation, positive source margins) snapped to the nearest
  /// whole number of grid lines (1.0.32), so at the default
  /// paragraph spacing 0 every full page still ends on the same
  /// bottom edge. The reader's own paragraph spacing is NOT
  /// snapped (batch284): it is exact fontSize × paragraphSpacing
  /// — snapping it made every setting under ~0.95em collapse to
  /// 0 and everything above to one whole line, and changing line
  /// height moved the threshold, so 段距 looked broken and 行距
  /// appeared to change it. Boxed (EPUB frame) interiors are
  /// exempt; see [gapBetween].
  double gridGap(double gap) {
    if (gap <= 0) return 0;
    return (gap / lineUnit).round() * lineUnit;
  }

  int get pageBackgroundArgb => argbOfColor(palette.background);

  /// Body text colour. 黑夜 (dark [palette]) always paints the
  /// dedicated night ink — never the daytime palette/custom-
  /// background colour, which on the night background was dark-on-
  /// dark and unreadable (1.0.13). In 白天 a custom background's
  /// own colour (or contrast-protection light ink) wins.
  /// At night the palette carries the night ink; follow it instead of
  /// the daytime settings ink.
  Color get _textColor => palette.isDark || palette.usesResolvedInk
      ? palette.text
      : settings.effectiveTextColor;

  /// Muted companion of [_textColor] for quotes/captions: the
  /// palette secondary on plain palettes, a blend toward the
  /// background base colour on custom backgrounds. Day/night
  /// switching is instant (no colour animation), so this is always
  /// the settled endpoint colour.
  Color get _secondaryColor =>
      palette.isDark ||
          palette.usesResolvedInk ||
          settings.customBackground == null
      ? palette.secondary
      : Color.lerp(_textColor, palette.background, 0.38)!;

  // Line-height single source (1.0.34): the base style height
  // IS the quantized grid unit, not the raw fontSize*lineHeight
  // float — measured and painted line boxes can never drift a
  // fraction per line away from the baseline grid.
  TextStyle get _base => TextStyle(
    color: _textColor,
    fontSize: settings.fontSize,
    height: lineUnit / settings.fontSize,
    fontFamily: settings.font.fontFamily,
    fontFamilyFallback: _fallback,
    // 中/粗/细 (1.0.10): the base weight every style derives from.
    fontWeight: settings.fontWeightMode.weight,
    letterSpacing: settings.letterSpacing,
    leadingDistribution: TextLeadingDistribution.even,
  );

  TextStyle get body => _base;

  TextStyle get quote => _base.copyWith(
    color: _secondaryColor,
    // batch284: no dead steps — fontSize 14/15 used to share the
    // 14 floor, and the 1.65 height floor made line-height
    // 1.4–1.75 identical for boxed quotes (plain quotes are
    // grid-normalised to the body line unit in styleFor).
    fontSize: math.max(12, settings.fontSize - 1),
    height: math.max(1.3, settings.lineHeight - 0.1),
    letterSpacing: settings.letterSpacing + 0.1,
  );

  TextStyle heading(int? level) {
    final l = level ?? 2;
    final extra = l <= 1
        ? 7.0
        : l == 2
        ? 4.5
        : 2.0;
    return _base.copyWith(
      fontSize: settings.fontSize + extra,
      fontWeight: settings.fontWeightMode == ReaderFontWeightMode.bold
          ? FontWeight.w800
          : FontWeight.w700,
      height: 1.45,
      letterSpacing: settings.letterSpacing + 0.5,
    );
  }

  /// Chapter-head title (1.0.3): clearly larger and bolder than body
  /// text, in the reading face, so the chapter name reads as a title
  /// block rather than another paragraph.
  TextStyle get chapterTitleStyle => _base.copyWith(
    fontSize: settings.effectiveTitleFontSize,
    fontWeight: FontWeight.w800,
    height: 1.35,
    letterSpacing: settings.letterSpacing + 0.6,
  );

  /// Exact height of the chapter title block at [maxWidth]: top
  /// breathing room, the title lines, a short accent rule and the gap
  /// before the first body line. Pagination reserves this and the
  /// painter draws inside it — one shared calculation.
  double chapterTitleHeight(String title, double maxWidth) {
    // 正文标题「隐藏」 (1.0.10): reserve nothing, paint nothing.
    if (settings.titleHidden) return 0;
    final painter = TextPainter(
      text: TextSpan(
        text: convertChineseText(title, settings.chineseConversion),
        style: chapterTitleStyle,
      ),
      textDirection: TextDirection.ltr,
      textScaler: TextScaler.noScaling,
    )..layout(maxWidth: maxWidth);
    // Title margins (1.0.10) replace the legacy em spacing when
    // set; the defaults reproduce it exactly (0.55em above,
    // 0.5em + 2dp rule + 0.85em below).
    // Line-box height = advance (1.0.28): sum the line metrics
    // (each line's full advance), not the ink height, so the
    // reserved title block height always contains the painted
    // title lines and cannot overlap the first body line.
    final metrics = painter.computeLineMetrics();
    final advance =
        (chapterTitleStyle.fontSize ?? _em) *
        (chapterTitleStyle.height ?? 1.35);
    final linesHeight = math.max(
      metrics.fold<double>(0, (sum, line) => sum + line.height),
      metrics.length * advance,
    );
    final height =
        settings.effectiveTitleMarginTop +
        math.max(painter.height, linesHeight) +
        settings.effectiveTitleMarginBottom;
    painter.dispose();
    // Exact reserve (batch146): gridCeil here padded the title
    // block up to a whole number of lines and dumped the slack
    // (up to a full line, 33dp at defaults) below the accent
    // rule — a chapter opening with an image showed that as a
    // big blank above the picture. The first body text still
    // lands on the baseline grid: the phase snap in the text
    // path adjusts its leading gap to the nearest grid line.
    return height;
  }

  /// Volume title page type: clearly larger than the chapter title.
  TextStyle get volumeTitleStyle => _base.copyWith(
    fontSize: settings.fontSize * 1.72,
    fontWeight: FontWeight.w800,
    height: 1.4,
    letterSpacing: settings.letterSpacing + 1.2,
  );

  TextStyle get divider => _base.copyWith(
    color: _secondaryColor,
    fontSize: math.max(13, settings.fontSize - 5),
    height: 1.6,
    letterSpacing: 7,
  );

  // --- Colour adaptation ---------------------------------------------------

  /// The box background as painted: on a dark palette a bright publisher
  /// box is blended toward the theme surface (anti-glare); otherwise the
  /// publisher colour is kept. Null when the block has no box background
  /// (a `<pre>` block gets a subtle surface tint).
  int? _adaptedBoxBackgroundForPalette(
    ContentBlock block,
    ReadingPalette palette,
  ) {
    final bg = palette.isDark
        ? (block.darkBackgroundArgb ?? block.backgroundArgb)
        : block.backgroundArgb;
    final page = argbOfColor(palette.background);
    final surface = argbOfColor(palette.surface);
    if (bg == null) {
      if (block.preformatted) {
        return blendArgbToward(surface, page, 0.35);
      }
      return null;
    }
    if (palette.isDark && argbLuminance(bg) > 0.32) {
      return blendArgbToward(bg, surface, 0.78);
    }
    if (!palette.isDark &&
        argbLuminance(bg) < 0.004 &&
        block.colorArgb == null) {
      // A pure-black box with no stated foreground on a light page is
      // almost always a night-mode artefact in the source; soften it so
      // the theme text stays readable. Intentional dark boxes state a
      // light foreground and are kept verbatim.
      return blendArgbToward(bg, surface, 0.82);
    }
    return bg;
  }

  int? adaptedBoxBackgroundArgb(ContentBlock block) =>
      _adaptedBoxBackgroundForPalette(block, palette);

  /// Background the block's text actually sits on (box or page).
  int effectiveBackgroundArgb(ContentBlock block) =>
      adaptedBoxBackgroundArgb(block) ?? pageBackgroundArgb;

  Color? boxBackgroundColor(ContentBlock block) {
    final argb = adaptedBoxBackgroundArgb(block);
    return argb == null ? null : Color(argb);
  }

  /// Per-side border resolved from the new physical-side list, or from
  /// the legacy uniform fields for books imported before 1.0.35.
  BlockBorderSide? borderSideAt(ContentBlock block, int index) {
    final sides = block.borderSides;
    if (sides != null) {
      return index < sides.length ? sides[index] : null;
    }
    if (block.borderColorArgb == null) return null;
    return BlockBorderSide(
      colorArgb: block.borderColorArgb,
      widthEm: block.boxBorderWidthEm,
      style: block.borderStyle,
    );
  }

  /// Stroke width for one physical edge (top/right/bottom/left). A missing
  /// colour, `none`, an explicit zero width or no border means zero.
  double borderWidthForSide(ContentBlock block, int index) {
    final side = borderSideAt(block, index);
    if (side == null || side.style == 'none' || side.colorArgb == null) {
      return 0;
    }
    final em = side.widthEm;
    if (em != null) return em <= 0 ? 0 : (em * _em).clamp(0.5, 4.0);
    return 1;
  }

  Color? borderColorForSide(ContentBlock block, int index) {
    final side = borderSideAt(block, index);
    if (side == null ||
        side.style == 'none' ||
        side.colorArgb == null ||
        borderWidthForSide(block, index) <= 0) {
      return null;
    }
    return Color(
      adaptArgbForBackground(
        side.colorArgb!,
        pageBackgroundArgb,
        minContrast: 1.6,
      ),
    );
  }

  /// Existing paint functions that do not take a side still get the legacy
  /// first-visible border colour.
  Color? borderColor(ContentBlock block) {
    for (var i = 0; i < 4; i++) {
      final color = borderColorForSide(block, i);
      if (color != null) return color;
    }
    return null;
  }

  bool hasVisibleBorder(ContentBlock block) {
    if (block.borderSides != null) {
      for (var i = 0; i < 4; i++) {
        if (borderWidthForSide(block, i) > 0 &&
            borderColorForSide(block, i) != null) {
          return true;
        }
      }
      return false;
    }
    return borderWidthForSide(block, 0) > 0;
  }

  /// Border width plus the inner second stroke of CSS `double`.
  double borderExtentForSide(ContentBlock block, int index) {
    final width = borderWidthForSide(block, index);
    if (width <= 0) return 0;
    final style = borderSideAt(block, index)?.style ?? block.borderStyle;
    return width + (style == 'double' ? 3 : 0);
  }

  Color dividerColor(ContentBlock block) {
    final color = block.colorArgb;
    if (color == null) return palette.divider;
    return Color(
      adaptArgbForBackground(color, pageBackgroundArgb, minContrast: 1.8),
    );
  }

  int _highlightArgb(int highlight) {
    if (palette.isDark) {
      // Lower the glare: blend toward the page before contrast-checking
      // the foreground against the result.
      final blended = blendArgbToward(
        highlight,
        argbOfColor(palette.background),
        0.5,
      );
      return (blended & 0x00FFFFFF) | 0xE6000000;
    }
    return highlight;
  }

  // --- Box / inset geometry --------------------------------------------------

  bool hasBox(ContentBlock block) =>
      block.backgroundArgb != null ||
      block.darkBackgroundArgb != null ||
      hasVisibleBorder(block) ||
      block.backgroundAssetId != null ||
      block.darkBackgroundAssetId != null ||
      // 远程背景图下载失败只剩 URL 时同样是盒（batch113）：
      // 几何与下载成功一致，绘制走网络兜底，不整张消失。
      block.backgroundImageUrl != null ||
      block.darkBackgroundImageUrl != null ||
      (block.boxShadows?.isNotEmpty ?? false) ||
      block.preformatted;

  /// Publisher shadows are authored for a light page (the reference
  /// chat nicknames carry `text-shadow: 0 2px 2px #fff`). On a dark
  /// palette the foreground is recoloured light but a near-white
  /// shadow stayed verbatim, painting a ghost copy of every glyph.
  /// Blend bright shadows toward the page on dark palettes (and
  /// near-black shadows toward the page on light ones) so the halo
  /// keeps its softening role without becoming a second copy.
  int adaptedShadowArgb(int argb) {
    if (palette.isDark && argbLuminance(argb) > 0.5) {
      return blendArgbToward(argb, pageBackgroundArgb, 0.88);
    }
    if (!palette.isDark && argbLuminance(argb) < 0.004) {
      return blendArgbToward(argb, pageBackgroundArgb, 0.55);
    }
    return argb;
  }

  /// CSS-like outer shadows resolved to painter units.
  List<BoxShadow>? boxShadowsFor(ContentBlock block) {
    final shadows = block.boxShadows;
    if (shadows == null || shadows.isEmpty) return null;
    return [
      for (final s in shadows)
        BoxShadow(
          color: Color(adaptedShadowArgb(s.colorArgb)),
          offset: Offset(s.dxEm * _em, s.dyEm * _em),
          blurRadius: s.blurEm * _em,
          spreadRadius: s.spreadEm * _em,
        ),
    ];
  }

  String boxShadowSignature(ContentBlock block) =>
      (block.boxShadows ?? const [])
          .map(
            (s) =>
                '${s.dxEm}/${s.dyEm}/${s.blurEm}/${s.spreadEm}/${s.colorArgb}',
          )
          .join(',');

  /// Identity of a colour box: consecutive blocks with the same signature
  /// came from one source box and are painted as one merged outer edge.
  /// Padding/radius are deliberately NOT part of the identity
  /// (1.0.26): an inner title/paragraph declaring its own padding
  /// used to split one source box into separately bordered segments
  /// （边框断成一段段）; padding is per-fragment inset, not box
  /// identity. Horizontal margin stays in: blocks inset by
  /// different margins cannot share one continuous side border.
  String? boxSignature(ContentBlock block) {
    if (!hasBox(block)) return null;
    // 1.0.27: identity is the frame itself — border colour/width
    // and horizontal margin. Background, artwork, border style
    // and preformatted used to split one source frame into
    // segments whose side borders broke at every paragraph gap
    // (device screenshot: regular dashed-looking segments).
    // Background-only boxes (no border) keep background identity.
    // Box instance identity (1.0.33): distinct source containers
    // never merge even when every style value matches (23
    // identical div.cha frames were one giant box, swallowing
    // each frame's top border/padding and the pill anchor).
    // Null on pre-1.0.33 books: pagination splits those by
    // title-overlay boundaries instead.
    // Only the horizontal inset changes where the frame's sides sit.
    // Vertical margins are per-paragraph spacing inside the merged frame
    // and must not split it (a container's vertical margin is not inherited).
    String margins() => [
      block.marginHorizontalEm,
      block.marginRightEm,
      block.marginLeftEm,
      block.boxGroupId,
    ].join('|');
    if (hasVisibleBorder(block)) {
      // The 1.0.27 identity rule still applies to style: child runs may
      // declare a different border-style while belonging to one source
      // frame, so style is not identity (baseline regression: solid
      // title + dashed paragraph still share the frame's continuous edge).
      // Per-side colour/width/presence ARE identity now: a one-sided rule
      // must never merge with the opposite side or an absent edge.
      String sideKey(BlockBorderSide? s) {
        if (s == null ||
            s.style == 'none' ||
            s.colorArgb == null ||
            (s.widthEm != null && s.widthEm! <= 0)) {
          return '-';
        }
        return '${s.colorArgb}/${s.widthEm}';
      }

      final sides = block.borderSides;
      final sideSignature = sides?.map(sideKey).join(',');
      return [
        block.borderColorArgb,
        block.boxBorderWidthEm,
        sideSignature,
        margins(),
        boxShadowSignature(block),
      ].join('|');
    }
    return [
      block.backgroundArgb,
      block.backgroundAssetId,
      block.marginHorizontalEm,
      block.marginRightEm,
      block.marginLeftEm,
      block.preformatted,
      block.boxGroupId,
      boxShadowSignature(block),
    ].join('|');
  }

  /// Minimum merged-box inner padding (1.0.26, raised 1.0.27):
  /// a declared `padding: 0` (or a pre-1.0.26 stored 0 from
  /// `padding: 0 1em`) must never let the border/background
  /// edge sit on the glyphs.
  static const double _minBoxPaddingEm = 0.5;

  double _boxPaddingEm(double? declared, ContentBlock block) =>
      (declared ?? (block.preformatted ? 0.6 : 0.75)).clamp(
        _minBoxPaddingEm,
        2.0,
      );

  // 1.0.27: the border paints INSIDE the box edge and content
  // padding starts at that same edge, so the glyph-to-border
  // gap was padding minus border width — a 4dp frame ate the
  // whole 0.35em minimum and text sat on the frame (top pill
  // second line clipped by the bottom border). Padding now
  // includes the border width on every side; pagination and
  // paint share these functions, so measure and render agree.
  /// THE box geometry (1.0.28 single source of truth): per-side
  /// CSS padding (exact top/right/bottom/left, axis fallback for
  /// older stored books, 0.5em floor so the frame never sits on
  /// glyphs) plus border width inside every side, radius and
  /// horizontal margin. Pagination measure and paint both read
  /// this — no second derivation anywhere.
  /// An absolutely/fixed positioned block is its OWN box (1.0.32):
  /// the original book's `#cha_name{position:absolute;top:-13px;
  /// left:8%;background:#346C9C;padding:3px 6px}` is a small pill
  /// straddling its frame's top border. The merged-frame floors
  /// below (0.5em horizontal / 0.8em vertical + inherited border)
  /// inflated that 3px/6px padding to 16/22dp a side and turned
  /// the pill into a giant block pressing over the body text
  /// (device screenshots 1.0.31). Overlay boxes therefore use
  /// their declared padding exactly — no floors, no radius
  /// clearance, no border added into the padding (a stored
  /// inherited border paints in the pill's own background colour
  /// and stays invisible; a genuinely bordered overlay keeps its
  /// stroke). Flow merged frames keep the floors unchanged.
  static bool isOverlayPositionBlock(ContentBlock block) =>
      block.positionMode == 'absolute' || block.positionMode == 'fixed';

  ({
    EdgeInsets padding,
    double radius,
    double borderWidth,
    double margin,
    double marginLeft,
    double marginRight,
    List<double> borderWidths,
  })
  boxGeometry(ContentBlock block) {
    final ml = marginLeft(block);
    final mr = marginRight(block);
    if (!hasBox(block)) {
      return (
        padding: EdgeInsets.zero,
        radius: 0,
        borderWidth: 0,
        margin: marginHorizontal(block),
        marginLeft: ml,
        marginRight: mr,
        borderWidths: const [0.0, 0.0, 0.0, 0.0],
      );
    }
    final widths = [for (var i = 0; i < 4; i++) borderWidthForSide(block, i)];
    final maxWidth = widths.reduce(math.max);
    if (isOverlayPositionBlock(block)) {
      double exact(double? css, double? axis) =>
          (css ?? axis ?? 0).clamp(0.0, 2.0) * _em;
      return (
        padding: EdgeInsets.fromLTRB(
          exact(
            block.boxPaddingLeftEm,
            block.boxPaddingHorizontalEm ?? block.boxPaddingEm,
          ),
          exact(block.boxPaddingTopEm, block.boxPaddingEm),
          exact(
            block.boxPaddingRightEm,
            block.boxPaddingHorizontalEm ?? block.boxPaddingEm,
          ),
          exact(block.boxPaddingBottomEm, block.boxPaddingEm),
        ),
        radius: boxRadius(block),
        borderWidth: maxWidth,
        margin: marginHorizontal(block),
        marginLeft: ml,
        marginRight: mr,
        borderWidths: widths,
      );
    }
    final radiusClear = math.min(boxRadius(block) / 2, _em * 0.6);
    double side(
      double? css,
      double? axis,
      int index, {
      bool horizontal = false,
    }) {
      final em = _boxPaddingEm(css ?? axis, block) * _em;
      // 1.0.29: vertical floor 0.8em. Custom-font glyphs paint
      // above/below their line box; at the old 0.5em floor the
      // top/bottom frame cut the first/last line.
      final clear = horizontal
          ? math.max(em, radiusClear)
          : math.max(em, _em * 0.8);
      // Each side only pays for its own border (plus the inner stroke of
      // CSS double). A bottom-only rule must not push every side inward.
      return clear + borderExtentForSide(block, index);
    }

    return (
      padding: EdgeInsets.fromLTRB(
        side(
          block.boxPaddingLeftEm,
          block.boxPaddingHorizontalEm ?? block.boxPaddingEm,
          3,
          horizontal: true,
        ),
        side(block.boxPaddingTopEm, block.boxPaddingEm, 0),
        side(
          block.boxPaddingRightEm,
          block.boxPaddingHorizontalEm ?? block.boxPaddingEm,
          1,
          horizontal: true,
        ),
        side(block.boxPaddingBottomEm, block.boxPaddingEm, 2),
      ),
      radius: boxRadius(block),
      borderWidth: maxWidth,
      margin: marginHorizontal(block),
      marginLeft: ml,
      marginRight: mr,
      borderWidths: widths,
    );
  }

  double boxPaddingTop(ContentBlock block) => boxGeometry(block).padding.top;
  double boxPaddingBottom(ContentBlock block) =>
      boxGeometry(block).padding.bottom;

  double boxHorizontalPadding(ContentBlock block) {
    final p = boxGeometry(block).padding;
    return math.max(p.left, p.right);
  }

  double boxVerticalPadding(ContentBlock block) {
    final p = boxGeometry(block).padding;
    return math.max(p.top, p.bottom);
  }

  /// Horizontal CSS margin inset (1.0.26), outside the border.
  double marginHorizontal(ContentBlock block) =>
      (block.marginHorizontalEm ?? 0).clamp(0.0, 3.0) * _em;

  /// Physical left margin in em: new per-side value with negative margins
  /// preserved; older stored books fall back to marginHorizontalEm.
  double marginLeft(ContentBlock block) =>
      (block.marginLeftEm ?? block.marginHorizontalEm ?? 0).clamp(-4.0, 4.0) *
      _em;

  double marginRight(ContentBlock block) =>
      (block.marginRightEm ?? block.marginHorizontalEm ?? 0).clamp(-4.0, 4.0) *
      _em;

  double boxRadius(ContentBlock block) =>
      (block.boxRadiusEm ?? 0).clamp(0.0, 1.0) * _em;

  /// Legacy uniform border width kept for old callers. Painting and layout
  /// use [borderWidthForSide] so a bottom rule is not drawn on all sides.
  double boxBorderWidth(ContentBlock block) {
    final max = [for (var i = 0; i < 4; i++) borderWidthForSide(block, i)]
        .reduce(math.max);
    if (max > 0) return max;
    if (block.borderColorArgb == null) return 0;
    final em = block.boxBorderWidthEm;
    if (em == null) return 1;
    return (em * _em).clamp(0.5, 4.0);
  }

  double boxBorderWidthLegacy(ContentBlock block) {
    if (block.borderColorArgb == null) return 0;
    final em = block.boxBorderWidthEm;
    if (em == null) return 1;
    return (em * _em).clamp(0.5, 4.0);
  }

  /// Left inset for the quote bar.
  double quoteInset(ContentBlock block) =>
      block.type == BlockType.quote ? _em * 0.95 : 0;

  /// Hanging-indent geometry for a list item: marker column plus one
  /// indent step per nesting depth. Wrapped lines align with the text,
  /// not under the marker.
  ({double indent, double marker}) listMetrics(ContentBlock block) {
    if (!block.isListItem) return (indent: 0, marker: 0);
    final depth = (block.listDepth ?? 0).clamp(0, 6);
    final markerText = block.listMarker ?? '';
    final markerWidth = markerText.isEmpty
        ? _em * 0.6
        : (_em * (0.55 + markerText.length * 0.52)).clamp(_em * 1.1, _em * 3.0);
    return (indent: depth * _em * 1.15, marker: markerWidth);
  }

  TextStyle listMarkerStyle(ContentBlock block) {
    final base = styleFor(block);
    return base.copyWith(
      color: block.markerColorArgb == null
          ? palette.secondary
          : Color(block.markerColorArgb!),
      fontSize: (base.fontSize ?? _em) * 0.94,
      fontWeight: FontWeight.w600,
      letterSpacing: 0,
    );
  }

  /// Width available to the block's text inside box/list/quote insets.
  double contentWidthFor(ContentBlock block, double maxWidth) {
    final list = listMetrics(block);
    final width =
        maxWidth -
        marginLeft(block) -
        marginRight(block) -
        boxGeometry(block).padding.horizontal -
        list.indent -
        list.marker -
        quoteInset(block);
    // Overlay pills are shrink-to-fit and can be narrower than
    // the flow floor; measure must match the painted width
    // (1.0.32), or the text wraps differently than reserved.
    return math.max(isOverlayPositionBlock(block) ? 1.0 : 40.0, width);
  }

  // --- Block style -----------------------------------------------------------

  ({String? family, bool variantUsed, bool knownFailed}) _resolveFamily(
    String family, {
    bool bold = false,
    bool italic = false,
  }) {
    final keys = <String>[
      if (bold && italic) '$family#700italic',
      if (bold) '$family#700',
      if (italic) '$family#italic',
      family,
    ];
    for (final key in keys) {
      if (fontFamilies.containsKey(key)) {
        final mapped = fontFamilies[key];
        return (
          family: mapped,
          variantUsed: key != family,
          knownFailed: mapped == null,
        );
      }
    }
    return (family: family, variantUsed: false, knownFailed: false);
  }

  List<String> _fallbackChain() {
    final chain = <String>[
      if (settings.font.fontFamily != null) settings.font.fontFamily!,
      ..._fallback,
    ];
    return chain.toSet().toList(growable: false);
  }

  /// Natural (glyph-full) line height ratio of a face (1.0.31):
  /// embedded display fonts carry ascent+descent far beyond
  /// 1.0em, so a CSS `line-height: 1` (or the heading 1.45)
  /// line box is shorter than the glyphs and
  /// TextOverflow.clip flat-cuts their tops at the paragraph
  /// edge — the blue title bar's white glyphs lost their
  /// upper half exactly this way. Probing the face with no
  /// height multiplier yields its full ascent+descent+leading;
  /// every effective line height is floored at that ratio, so
  /// the reserved line box always contains the whole glyph.
  /// Cached per face/weight/style; ratio is size-invariant.
  static final Map<String, double> _naturalLineHeightCache = {};

  static double naturalLineHeightRatio(TextStyle style) {
    final key = [
      style.fontFamily,
      style.fontFamilyFallback?.join(','),
      style.fontWeight?.value,
      style.fontStyle,
    ].join('|');
    final hit = _naturalLineHeightCache[key];
    if (hit != null) return hit;
    final painter = TextPainter(
      text: TextSpan(
        text: '国永Ag',
        style: TextStyle(
          fontFamily: style.fontFamily,
          fontFamilyFallback: style.fontFamilyFallback,
          fontWeight: style.fontWeight,
          fontStyle: style.fontStyle,
          fontSize: 100,
        ),
      ),
      textDirection: TextDirection.ltr,
      textScaler: TextScaler.noScaling,
    )..layout();
    final ratio = (painter.height / 100).clamp(1.0, 2.5);
    painter.dispose();
    if (_naturalLineHeightCache.length > 64) {
      _naturalLineHeightCache.clear();
    }
    _naturalLineHeightCache[key] = ratio;
    return ratio;
  }

  /// [declared] floored at the face's glyph-full height.
  static double glyphSafeLineHeight(TextStyle style, double declared) =>
      math.max(declared, naturalLineHeightRatio(style));

  /// Plain-flow text whose line box is normalised to whole grid
  /// lines (1.0.33): no box, not an overlay/table/vertical/
  /// preformatted block. EPUB paragraph blocks that merely LOOK
  /// like headings (fontScale/lineHeight/bold spans on a <p>)
  /// used to bypass the baseline grid entirely — one 1.19-line
  /// block shifted every following line by a fraction and the
  /// full page ended 0.8 line short of the shared bottom edge.
  bool isGridFlowText(ContentBlock block) =>
      !hasBox(block) &&
      !isOverlayPositionBlock(block) &&
      !block.isTable &&
      !block.verticalText &&
      !block.preformatted &&
      (block.type == BlockType.paragraph ||
          block.type == BlockType.heading ||
          block.type == BlockType.quote);

  /// Absolute/fixed block with a declared CSS line-height: the
  /// declaration is the box height (1.0.33). The glyph-full
  /// floor must not raise it — #cha_name{line-height:100%} in
  /// the z1 display face (hhea natural ratio 1.775) became a
  /// 34dp pill instead of the source 22.3dp. Glyphs paint
  /// unclipped (overflow visible), exactly as in CSS.
  bool overlayDeclaredLineHeight(ContentBlock block) =>
      isOverlayPositionBlock(block) && block.lineHeight != null;

  TextStyle styleFor(ContentBlock block) {
    var style = switch (block.type) {
      BlockType.heading => heading(block.level),
      BlockType.quote => quote,
      BlockType.divider => divider,
      BlockType.image || BlockType.paragraph => body,
    };
    // Overlay labels keep their declared size (1.0.32): the
    // flow readability floor (0.5) inflated `.cha_eng{font-size:
    // 0.4em}` and the reader's paragraph line-height (1.9)
    // inflated its height when the book declared none — CSS
    // `normal` is ~1.2. The glyph-full floor below still
    // protects tall display faces from clipping.
    final overlay = isOverlayPositionBlock(block);
    var scale = (block.fontScale ?? 1.0).clamp(overlay ? 0.3 : 0.5, 2.5);
    if (block.isFootnote && block.fontScale == null) scale *= 0.88;
    if (block.preformatted) scale *= 0.86;
    // Absolute cap (1.0.20): heading base x block scale x inline
    // scale stacked unbounded on EPUB title pages (nested %
    // font-sizes) and blew glyphs past the screen. Title text
    // stays complete within ~2.6em.
    final fontSize = ((style.fontSize ?? _em) * scale).clamp(
      overlay ? 6.0 : 8.0,
      _em * 2.6,
    );
    final declaredLineHeight =
        block.lineHeight?.clamp(1.0, 2.5) ??
        (overlay ? 1.2 : (block.preformatted ? 1.45 : style.height)) ??
        1.45;
    final background = effectiveBackgroundArgb(block);
    final isHeading = block.type == BlockType.heading;
    int foreground;
    final blockColor = palette.isDark
        ? (block.darkColorArgb ?? block.colorArgb)
        : block.colorArgb;
    if (blockColor != null && isDecorativeWatermarkBlock(block)) {
      // 1.0.22: faint watermark glyphs stay faint — contrast
      // adaptation turned them into solid display text over the
      // title. Decoration is exempt from readability boosting.
      foreground = blockColor;
    } else if (blockColor != null) {
      foreground = adaptArgbForBackground(
        blockColor,
        background,
        minContrast: isHeading ? 3.0 : 4.5,
      );
    } else if (adaptedBoxBackgroundArgb(block) != null) {
      foreground = adaptArgbForBackground(
        argbOfColor(style.color ?? palette.text),
        background,
        minContrast: isHeading ? 3.0 : 4.5,
      );
    } else {
      foreground = argbOfColor(style.color ?? palette.text);
    }
    String? family = style.fontFamily;
    List<String>? fallback = style.fontFamilyFallback;
    if (block.preformatted) {
      family = 'monospace';
      fallback = _fallbackChain();
    } else if (block.fontFamily != null) {
      final resolved = _resolveFamily(block.fontFamily!);
      if (resolved.knownFailed) {
        family = settings.font.fontFamily;
        fallback = _fallback;
      } else {
        family = resolved.family;
        fallback = _fallbackChain();
      }
    }
    final faceStyle = style.copyWith(
      fontFamily: family,
      fontFamilyFallback: fallback,
    );
    final double effectiveHeight;
    if (overlayDeclaredLineHeight(block)) {
      // Respect the source declaration exactly (1.0.33): no
      // glyph floor on a declared overlay line-height.
      effectiveHeight = declaredLineHeight;
    } else if (isGridFlowText(block)) {
      // Line-box normalisation (1.0.33): fontScale/declared
      // line-height scale the glyphs, not the line box — every
      // plain-flow line occupies whole grid lines, so a scaled
      // block (or a long scaled paragraph split across pages)
      // can never shift the phase. A face whose glyph-full
      // height exceeds one grid line occupies the next whole
      // number of lines instead of a fraction.
      final glyphNeed =
          fontSize * math.max(1.0, naturalLineHeightRatio(faceStyle));
      final lines = math.max(1, (glyphNeed / lineUnit).ceil());
      effectiveHeight = lines * lineUnit / fontSize;
    } else {
      // Glyph-full floor (1.0.31): never reserve a line box
      // shorter than the face's ascent+descent. Boxed/vertical/
      // table/preformatted interiors keep book geometry.
      effectiveHeight = glyphSafeLineHeight(faceStyle, declaredLineHeight);
    }
    return style.copyWith(
      color: Color(foreground),
      fontSize: fontSize,
      height: effectiveHeight,
      fontFamily: family,
      fontFamilyFallback: fallback,
      letterSpacing: block.preformatted ? 0 : style.letterSpacing,
    );
  }

  TextAlign alignFor(ContentBlock block) {
    switch (block.align) {
      case ContentTextAlign.center:
        return TextAlign.center;
      case ContentTextAlign.end:
        return TextAlign.end;
      case ContentTextAlign.justify:
        return TextAlign.justify;
      case ContentTextAlign.start:
        return TextAlign.start;
      case null:
        break;
    }
    // Flex column align-items centres/ends items without their own
    // text-align (title pages).
    final flex = block.flex;
    if (flex != null && flex.direction == 'column') {
      if (flex.align == 'center') return TextAlign.center;
      if (flex.align == 'flex-end') return TextAlign.end;
      if (flex.align == 'flex-start') return TextAlign.start;
    }
    if (block.type == BlockType.divider) return TextAlign.center;
    if (block.preformatted || block.isListItem || block.isTable) {
      return TextAlign.start;
    }
    // Baseline-grid typography (1.0.32): plain body text is
    // justified by default (the mainstream reader default), so
    // the right edge meets the right margin on every line of
    // every page — left-aligned ragged right edges read as a
    // wandering right margin. An explicit book alignment above
    // still wins. settings.justify is retained only so saved
    // settings/backups keep parsing; it no longer gates this.
    if (block.type == BlockType.paragraph || block.type == BlockType.quote) {
      return TextAlign.justify;
    }
    return TextAlign.start;
  }

  TextDirection directionFor(ContentBlock block) =>
      block.rtl ? TextDirection.rtl : TextDirection.ltr;

  /// The reader's first-line indent is the ONE amount for ordinary body
  /// paragraphs and quotes. Books declare text-indent on almost every
  /// paragraph (2em / 32px / 1em / even 0 on a chapter's first paragraph);
  /// TXT leading whitespace becomes a per-paragraph em value. Honouring
  /// those made one page mix 1em/2em/4em/no indent and made the reader's
  /// 缩进 setting look broken. With a positive setting, every normal
  /// left/justified paragraph now indents — including explicit-0 and
  /// source-unindented paragraphs. Setting 0 turns the indent off.
  /// Centred/end-aligned lines, list items, continuations, tables,
  /// preformatted text and absolutely positioned labels never indent
  /// here (overlay labels keep their own declared indent).
  double _readerFirstLineIndentEm() =>
      settings.firstLineIndent.clamp(0, 4).toDouble();

  bool _wantsFirstLineIndent(ContentBlock block, int start) {
    if (start != 0 || block.isListItem || block.isTable || block.preformatted) {
      return false;
    }
    // Absolute/fixed labels indent only when the book declares
    // it (1.0.32); the reader's paragraph indent must not widen
    // a shrink-to-fit pill.
    if (isOverlayPositionBlock(block)) {
      return (block.firstLineIndentEm ?? 0) > 0;
    }
    if (block.type != BlockType.paragraph && block.type != BlockType.quote) {
      return false;
    }
    final align = alignFor(block);
    if (align == TextAlign.center || align == TextAlign.end) return false;
    if (_readerFirstLineIndentEm() <= 0) return false;
    // Explicit-0 wins only for the special layout cases handled above.
    // For normal-flow body text it used to suppress the indent on a
    // chapter's opening paragraph or every paragraph in books whose
    // stylesheet normalises text-indent: 0. The reader setting is
    // authoritative for body typography, like font size and alignment.
    return true;
  }

  /// Inter-block gap (1.0.31, margin collapsing): the ONE gap
  /// between two adjacent blocks, carried by the following
  /// block's leading gap (trailing gaps are 0 whenever a next
  /// block exists). Previously prev trailing (CSS margin-bottom
  /// + reader base) and next leading (CSS margin-top + reader
  /// base) were summed — inside a bordered box that stacked
  /// heading bases 0.72em+0.95em on top of both CSS margins,
  /// roughly tripling the source spacing (device screenshot:
  /// single-line headings floating ~2em apart). CSS collapses
  /// adjacent vertical margins to their max, and when the
  /// source declares margins the reader adds nothing of its
  /// own ("按原书 CSS 收，不要凭空放大"). With no CSS margins,
  /// reader bases collapse to their max too; inside one merged
  /// box the invented heading bases shrink to a modest step.
  /// CSS adjoining vertical margins collapse: the larger positive margin
  /// and the most negative margin both survive. Same-sign margins take the
  /// greater absolute value, opposite-sign margins subtract. Values are in
  /// em; the caller converts to pixels once so both sides compare in one
  /// font-size context.
  double _collapseVerticalMargin(double? previousBottom, double? nextTop) {
    final a = previousBottom ?? 0.0;
    final b = nextTop ?? 0.0;
    return math.max(0.0, math.max(a, b)) + math.min(0.0, math.min(a, b));
  }

  double gapBetween(ContentBlock previous, ContentBlock block) {
    final inSameBox = sameBoxSignature(previous, block);
    // The physical top/bottom margins are authoritative when the source
    // declares either one. Unlike the legacy reader spacing they may be
    // negative (overlapping dialogue rows / decorative borders) and are
    // asymmetric. Positive-only margins keep the old grid snapping so the
    // rhythm of ordinary paragraphs does not change.
    final hasPhysicalMargins =
        block.marginTopEm != null || previous.marginBottomEm != null;
    final hasNegativeMargin =
        (block.marginTopEm ?? 0) < 0 || (previous.marginBottomEm ?? 0) < 0;
    final cssBefore = block.spaceBeforeEm;
    final cssAfter = previous.spaceAfterEm;
    if (hasPhysicalMargins) {
      final raw =
          _collapseVerticalMargin(previous.marginBottomEm, block.marginTopEm) *
          settings.fontSize;
      // A negative or collapsed-opposite-sign margin is exact source
      // geometry. Rounding it up to the grid would erase the overlap.
      if (hasNegativeMargin) return raw;
      // Source-declared margins keep the 1.0.32 grid snap and are
      // never overridden or topped up by the reader's 段距
      // (batch284 keeps this contract; see report).
      return inSameBox ? raw : gridGap(raw);
    }
    if (cssBefore != null || cssAfter != null) {
      final raw = math.max(cssBefore ?? 0, cssAfter ?? 0) * settings.fontSize;
      return inSameBox ? raw : gridGap(raw);
    }
    if (inSameBox) {
      // Frame interior is not grid territory: exact spacing.
      // batch284: the 0.18em interior minimum is additive, not a
      // floor — max(ps, 0.18) made 段距 0/0.1/0.2 identical
      // inside a box. At ps=0 the gap is unchanged (0.18em).
      return settings.fontSize *
          (block.type == BlockType.heading
              ? 0.45
              : 0.18 + settings.paragraphSpacing);
    }
    // Plain flow (batch284): the reader's paragraph spacing is
    // exact — fontSize × paragraphSpacing, every 0.1 step a
    // distinct blank, independent of line height. The invented
    // base separation (heading/image/divider/quote/list) keeps
    // its grid-snapped value as a floor, so at ps=0 every gap is
    // byte-identical to before, and a heading keeps its whole
    // line above regardless of 段距 (max, never summed).
    final baseGap = gridGap(
      math.max(_trailingGapBase(previous), _leadingGapBase(block)),
    );
    return math.max(_readerParagraphGap(previous), baseGap);
  }

  /// The reader's exact paragraph spacing after [previous]
  /// (batch284): full fontSize × paragraphSpacing after body
  /// paragraphs, list items and quotes alike — the old
  /// quote/list half-effect (×0.5) is gone. Headings, dividers,
  /// images and tables carry their own invented separation and
  /// do not take 段距 on top.
  double _readerParagraphGap(ContentBlock previous) {
    if (settings.paragraphSpacing <= 0 || previous.isTable) return 0;
    return switch (previous.type) {
      BlockType.paragraph ||
      BlockType.quote => settings.fontSize * settings.paragraphSpacing,
      BlockType.heading || BlockType.divider || BlockType.image => 0,
    };
  }

  bool sameBoxSignature(ContentBlock a, ContentBlock b) {
    final signature = boxSignature(a);
    return signature != null && signature == boxSignature(b);
  }

  double leadingGapFor(ContentBlock block, {ContentBlock? previous}) {
    if (previous != null) return gapBetween(previous, block);
    final extra =
        (block.marginTopEm ?? block.spaceBeforeEm ?? 0) * settings.fontSize;
    final raw = extra + _leadingGapBase(block);
    if (raw < 0) return raw;
    return boxSignature(block) != null ? raw : gridGap(raw);
  }

  double trailingGapFor(ContentBlock block, {ContentBlock? next}) {
    // The inter-block gap rides on the next block's leading
    // gap (collapsed, see gapBetween); a trailing gap exists
    // only at the chapter end.
    if (next != null) return 0;
    final extra =
        (block.marginBottomEm ?? block.spaceAfterEm ?? 0) * settings.fontSize;
    final raw = extra + _trailingGapBase(block);
    if (raw < 0) return raw;
    if (boxSignature(block) != null) return raw;
    // Chapter-end trailing gap (batch284): with no source margin
    // the reader's exact paragraph spacing applies, floored by
    // the grid-snapped invented base — same rule as gapBetween.
    // A declared source margin keeps the old grid snap.
    if (extra == 0) {
      return math.max(_readerParagraphGap(block), gridGap(raw));
    }
    return gridGap(raw);
  }

  double _leadingGapBase(ContentBlock block) {
    switch (block.type) {
      case BlockType.heading:
        return settings.fontSize * (block.level == 1 ? 1.25 : 0.95);
      case BlockType.divider:
        return settings.fontSize * 0.55;
      case BlockType.quote:
        return settings.fontSize * 0.2;
      case BlockType.image:
        return settings.fontSize * 0.65;
      case BlockType.paragraph:
        return block.isTable ? settings.fontSize * 0.45 : 0;
    }
  }

  double _trailingGapBase(ContentBlock block) {
    switch (block.type) {
      case BlockType.heading:
        return settings.fontSize * 0.72;
      case BlockType.divider:
        return settings.fontSize * 0.55;
      case BlockType.quote:
        // Invented base only (batch284): 段距 itself is exact and
        // full-strength via _readerParagraphGap, no ×0.5 here.
        return settings.fontSize * 0.3;
      case BlockType.image:
        return settings.fontSize * 0.7;
      case BlockType.paragraph:
        if (block.isTable) return settings.fontSize * 0.55;
        if (block.isListItem) return settings.fontSize * 0.14;
        return 0;
    }
  }

  // --- Inline span tree ------------------------------------------------------

  /// Inline span line-height multiplier (1.0.33): the span's
  /// line BOX (fontSize x height) is what pagination sees.
  /// - Declared overlay: box = the declared container box
  ///   exactly; a larger span font gets a proportionally
  ///   smaller multiplier, never a glyph-floor raise.
  /// - Grid flow: box = the block's whole-grid-line box; a
  ///   span whose glyph-full need exceeds it rounds UP to the
  ///   next whole number of grid lines.
  /// - Otherwise the 1.0.31 glyph-full floor.
  double _inlineLineHeight(
    TextStyle base,
    double spanFontSize,
    String? family,
    List<String>? fallback, {
    required bool preserveDeclaredHeight,
    required bool gridNormalize,
  }) {
    final baseBox = (base.fontSize ?? _em) * (base.height ?? 1.45);
    if (preserveDeclaredHeight) return baseBox / spanFontSize;
    if (gridNormalize) {
      final need =
          spanFontSize *
          math.max(
            1.0,
            naturalLineHeightRatio(
              base.copyWith(fontFamily: family, fontFamilyFallback: fallback),
            ),
          );
      final box = math.max(baseBox, gridCeil(need));
      return box / spanFontSize;
    }
    return glyphSafeLineHeight(
      base.copyWith(fontFamily: family, fontFamilyFallback: fallback),
      base.height ?? 1.45,
    );
  }

  TextStyle _inlineStyle(
    TextStyle base,
    InlineStyle data, {
    required int effectiveBackground,
    required bool isHeading,
    bool keepFaintColor = false,
    bool preserveDeclaredHeight = false,
    bool gridNormalize = false,
  }) {
    final baseSize = base.fontSize ?? _em;
    var scale = (data.fontScale ?? 1.0).clamp(0.5, 2.0);
    if (data.baselineShift != 0 && data.fontScale == null) scale *= 0.72;
    final dataBackground = palette.isDark
        ? (data.darkBackgroundArgb ?? data.backgroundArgb)
        : data.backgroundArgb;
    final dataColor = palette.isDark
        ? (data.darkColorArgb ?? data.colorArgb)
        : data.colorArgb;
    final highlight = dataBackground == null
        ? null
        : _highlightArgb(dataBackground);
    final behind = highlight ?? effectiveBackground;
    final isLink = data.linkHref != null;
    int foreground;
    if (dataColor != null && keepFaintColor) {
      foreground = dataColor;
    } else if (dataColor != null) {
      foreground = adaptArgbForBackground(
        dataColor,
        behind,
        minContrast: isHeading ? 3.0 : 4.5,
      );
    } else if (isLink) {
      foreground = adaptArgbForBackground(
        palette.isDark ? 0xFF8AB4F8 : 0xFF2456A6,
        behind,
        minContrast: 4.5,
      );
    } else if (highlight != null) {
      foreground = adaptArgbForBackground(
        argbOfColor(base.color ?? palette.text),
        behind,
        minContrast: 4.5,
      );
    } else {
      foreground = argbOfColor(base.color ?? palette.text);
    }
    String? family = base.fontFamily;
    List<String>? fallback = base.fontFamilyFallback;
    var variantUsed = false;
    if (data.monospace) {
      family = 'monospace';
      fallback = _fallbackChain();
    } else if (data.fontFamily != null) {
      final resolved = _resolveFamily(
        data.fontFamily!,
        bold: data.bold,
        italic: data.italic,
      );
      if (resolved.knownFailed) {
        family = settings.font.fontFamily;
        fallback = _fallback;
      } else {
        family = resolved.family;
        fallback = _fallbackChain();
        variantUsed = resolved.variantUsed;
      }
    }
    final decorations = <TextDecoration>[
      // 段评气泡是原版默认样式（蓝气泡+数量），不带链接下划线。
      if (data.underline ||
          (isLink &&
              data.linkKind != 'paragraphComment' &&
              data.linkKind != 'commentBox') ||
          data.underlineArgb != null)
        TextDecoration.underline,
      if (data.strikethrough) TextDecoration.lineThrough,
    ];
    final spanSize = (baseSize * scale).clamp(8.0, _em * 2.6);
    // batch205: chat nicknames (《这游戏也太真实了》管理员/群主
    // name rows) carry `text-shadow: 0 2px 2px #fff` at ~0.65em.
    // Verbatim, the offset white copy sits a full 2px below the
    // black glyphs over the coloured label/background — a distinct
    // black/white double layer, not a halo. Cap the offset to a
    // sub-pixel nudge, widen the blur and fade the shadow so it
    // softens the glyph edge without painting a second copy.
    final shadows = data.textShadows == null
        ? base.shadows
        : [
            for (final shadow in data.textShadows!)
              () {
                final dx = shadow.dxEm * spanSize;
                final dy = shadow.dyEm * spanSize;
                final magnitude = math.sqrt(dx * dx + dy * dy);
                final cap = spanSize * 0.045;
                final scale = magnitude > cap ? cap / magnitude : 1.0;
                final faded = magnitude > spanSize * 0.08;
                final color = Color(adaptedShadowArgb(shadow.colorArgb));
                return Shadow(
                  color: faded
                      ? color.withValues(alpha: color.a * 0.55)
                      : color,
                  offset: Offset(dx * scale, dy * scale),
                  blurRadius: math.max(
                    shadow.blurEm * spanSize,
                    spanSize * 0.10,
                  ),
                );
              }(),
          ];
    return base.copyWith(
      color: Color(foreground),
      backgroundColor: highlight == null ? null : Color(highlight),
      shadows: shadows,
      // Same absolute cap as styleFor (title-page stack guard).
      fontSize: spanSize,
      fontWeight: data.bold && !variantUsed
          ? (settings.fontWeightMode == ReaderFontWeightMode.bold
                ? FontWeight.w800
                : FontWeight.w700)
          : (variantUsed ? FontWeight.w400 : base.fontWeight),
      fontStyle: data.italic && !variantUsed
          ? FontStyle.italic
          : (variantUsed ? FontStyle.normal : base.fontStyle),
      fontFamily: family,
      fontFamilyFallback: fallback,
      letterSpacing:
          (base.letterSpacing ?? 0) +
          (data.letterSpacingEm ?? 0).clamp(-0.2, 1.0) * baseSize,
      decoration: decorations.isEmpty
          ? TextDecoration.none
          : TextDecoration.combine(decorations),
      // 黑夜下划线色适配到 >=3:1 (1.0.13): 葡萄紫对夜底仅
      // 2.66:1, 2px 线基本看不见.
      decorationColor: data.underlineArgb != null
          ? Color(
              palette.isDark
                  ? adaptArgbForBackground(
                      data.underlineArgb!,
                      pageBackgroundArgb,
                      minContrast: 3.0,
                    )
                  : data.underlineArgb!,
            )
          : Color(foreground),
      decorationThickness: data.underlineArgb != null ? 2.0 : 1.1,
      height: _inlineLineHeight(
        base,
        (baseSize * scale).clamp(8.0, _em * 2.6),
        family,
        fallback,
        preserveDeclaredHeight: preserveDeclaredHeight,
        gridNormalize: gridNormalize,
      ),
    );
  }

  /// Builds the span tree for `text[start..end]` with [spans] clipped to
  /// that range. Ruby runs become a stacked annotation over the base text
  /// and sub/superscript runs a shifted widget; both occupy one display
  /// placeholder, mapped back to text offsets by [BuiltSpan].
  BuiltSpan buildInlineSpan({
    required String text,
    required int start,
    required int end,
    required List<InlineSpanData> spans,
    required TextStyle baseStyle,
    required int effectiveBackground,
    bool isHeading = false,
    bool keepFaintColor = false,
    String prefixText = '',
    double? prefixWidth,
    LinkTapCallback? onLinkTap,
    bool preserveDeclaredHeight = false,
    bool gridNormalize = false,
    // Tables align a whole cell in its container.  The inherited CSS
    // vertical-align also lands on every text run, and turning such a run
    // into a WidgetSpan would make its child single-line and stop normal
    // wrapping inside the column (long cell text was clipped).
    bool ignoreRunVerticalAlign = false,
    // How far an inline image may hang left of its slot (dp): the
    // block's own left inset plus the page's left margin. Books stored
    // before horizontal margins accumulated down the tree lost the
    // container inset, so a chat avatar's -3em hang started at the
    // page edge and its left half painted off-screen; capping the
    // hang at the available inset keeps the whole avatar visible
    // (the slot advance grows by the capped amount, so following
    // text shifts right instead of being covered).
    double inlineImageHangLimit = double.infinity,
    Widget Function(InlineImageData data, TextStyle style, Size size)?
    inlineImageBuilder,
  }) {
    // 简繁转换 (1.0.10): convert the display text once, here, so
    // measuring and painting share the converted glyphs. The table
    // is 1:1, so every offset/segment below still indexes the
    // original block text — selection and highlights stay exact.
    text = convertChineseText(text, settings.chineseConversion);
    final safeStart = start.clamp(0, text.length);
    final safeEnd = end.clamp(safeStart, text.length);
    final children = <InlineSpan>[];
    final segments = <_SpanSegment>[];
    final plain = StringBuffer();
    final recognizers = <TapGestureRecognizer>[];
    final placeholderDimensions = <PlaceholderDimensions>[];
    var displayCursor = 0;

    Size measureRun(String runText, TextStyle style) {
      final painter = TextPainter(
        text: TextSpan(text: runText, style: style),
        textDirection: TextDirection.ltr,
        textScaler: TextScaler.noScaling,
      )..layout();
      final size = Size(painter.width, painter.height);
      painter.dispose();
      return size;
    }

    void addPlaceholder(
      Size size,
      PlaceholderAlignment alignment, {
      double baselineFraction = 0.8,
    }) {
      placeholderDimensions.add(
        PlaceholderDimensions(
          size: size,
          alignment: alignment,
          baseline: TextBaseline.alphabetic,
          baselineOffset: size.height * baselineFraction,
        ),
      );
    }

    void addSegment(int displayLength, int textStart, int textEnd) {
      segments.add(
        _SpanSegment(
          displayCursor,
          displayCursor + displayLength,
          textStart,
          textEnd,
        ),
      );
      displayCursor += displayLength;
    }

    if (prefixWidth != null && prefixWidth > 0) {
      children.add(
        WidgetSpan(
          alignment: PlaceholderAlignment.middle,
          child: SizedBox(width: prefixWidth, height: 1),
        ),
      );
      plain.write('\uFFFC');
      addSegment(1, safeStart, safeStart);
      addPlaceholder(Size(prefixWidth, 1), PlaceholderAlignment.middle);
    } else if (prefixText.isNotEmpty) {
      children.add(TextSpan(text: prefixText, style: baseStyle));
      plain.write(prefixText);
      addSegment(prefixText.length, safeStart, safeStart);
    }

    // One text run, with 标点挤压 (1.0.9): a full-width punctuation mark
    // immediately followed by another is compressed by half an em via
    // negative letter spacing on that single character. The span tree
    // is shared by measuring and painting, and plain-text offsets are
    // unchanged, so anchors/selection geometry stay exact.
    void addTextRun(
      int from,
      int to,
      TextStyle style, {
      TapGestureRecognizer? recognizer,
    }) {
      if (to <= from) return;
      final run = text.substring(from, to);
      final squeeze = punctuationSqueezeIndices(text, from, to);
      if (squeeze.isEmpty) {
        children.add(TextSpan(text: run, style: style, recognizer: recognizer));
      } else {
        final squeezedStyle = style.copyWith(
          letterSpacing:
              (style.letterSpacing ?? 0) - 0.5 * (style.fontSize ?? _em),
        );
        var cursor = from;
        for (final index in squeeze) {
          if (index > cursor) {
            children.add(
              TextSpan(
                text: text.substring(cursor, index),
                style: style,
                recognizer: recognizer,
              ),
            );
          }
          children.add(
            TextSpan(
              text: text.substring(index, index + 1),
              style: squeezedStyle,
              recognizer: recognizer,
            ),
          );
          cursor = index + 1;
        }
        if (cursor < to) {
          children.add(
            TextSpan(
              text: text.substring(cursor, to),
              style: style,
              recognizer: recognizer,
            ),
          );
        }
      }
      plain.write(run);
      addSegment(run.length, from, to);
    }

    void addPlain(int from, int to) => addTextRun(from, to, baseStyle);

    var cursor = safeStart;
    final clipped = <InlineSpanData>[
      for (final span in spans)
        if (span.clippedTo(safeStart, safeEnd) != null)
          span.clippedTo(safeStart, safeEnd)!,
    ]..sort((a, b) => a.start.compareTo(b.start));
    for (final span in clipped) {
      if (span.end <= cursor) continue;
      final runStart = math.max(span.start, cursor);
      final runText = text.substring(runStart, span.end);
      final data = span.style;
      // batch291：软件气泡吃掉正文里为它插入的空格（旧缓存
      // ASCII 空格 / 新窄空格），间距改由气泡槽显式给出，
      // 不再随字体空格宽 + 字距漂移。
      final isSoftwareBubble =
          data.linkKind == 'paragraphComment' &&
          bubbleRuleConfig.value.enabled &&
          RegExp(r'^(💬|●)?[\d.]+万?条?$|^〔[\d.]+万?条〕$|^💬$')
              .hasMatch(runText.trim());
      final consumeBubbleSpace =
          isSoftwareBubble &&
          runStart > cursor &&
          (text[runStart - 1] == ' ' || text[runStart - 1] == '\u2009');
      addPlain(cursor, consumeBubbleSpace ? runStart - 1 : runStart);
      final runStyle = _inlineStyle(
        baseStyle,
        data,
        effectiveBackground: effectiveBackground,
        isHeading: isHeading,
        keepFaintColor: keepFaintColor,
        preserveDeclaredHeight: preserveDeclaredHeight,
        gridNormalize: gridNormalize,
      );
      final isLink = data.linkHref != null && onLinkTap != null;
      void tap() => onLinkTap!(data, runStart, span.end);
      final ruby = data.rubyText == null
          ? null
          : convertChineseText(data.rubyText!, settings.chineseConversion);
      final image = data.inlineImage;
      if (image != null && runText.isNotEmpty) {
        // The image run stays inside its paragraph: every U+FFFC is one
        // display cell mapped 1:1 to one UTF-16 offset, just like ruby.
        // Width follows the publisher's 24em nominal column (1.2em icon,
        // 12% portrait) and scales with this run's font size.
        final emNow = runStyle.fontSize ?? baseStyle.fontSize ?? _em;
        final w =
            ((image.widthFraction ?? 0.05).clamp(0.035, 0.6)) * 24 * emNow;
        final ratio = image.aspectRatio;
        final h = ratio != null && ratio > 0 ? w / ratio : w;
        final size = Size(w, h);
        // Horizontal margins belong to the inline replaced box: positive
        // margins reserve space and negative left margins let a chat avatar
        // hang outside the column without moving the text after it. The
        // painted image keeps its width; only the placeholder advance changes.
        final imageMarginLeft = math.max(
          (image.marginLeftEm ?? 0) * emNow,
          -inlineImageHangLimit,
        );
        final imageMarginRight = (image.marginRightEm ?? 0) * emNow;
        final hasImageMargins = imageMarginLeft != 0 || imageMarginRight != 0;
        final slotWidth = hasImageMargins
            ? math.max(0.0, w + imageMarginLeft + imageMarginRight)
            : w;
        final placedSize = Size(slotWidth, h);
        final PlaceholderAlignment alignment;
        final double baselineFraction;
        switch (data.verticalAlign) {
          case 'middle':
            alignment = PlaceholderAlignment.middle;
            baselineFraction = 0.5;
            break;
          case 'top':
          case 'text-top':
            alignment = PlaceholderAlignment.top;
            baselineFraction = 0.0;
            break;
          case 'bottom':
          case 'text-bottom':
            alignment = PlaceholderAlignment.bottom;
            baselineFraction = 1.0;
            break;
          default:
            alignment = PlaceholderAlignment.baseline;
            baselineFraction = 1.0;
        }
        var offset = runStart;
        for (final unit in runText.codeUnits) {
          if (unit != 0xFFFC) {
            addTextRun(offset, offset + 1, runStyle);
            offset++;
            continue;
          }
          // The builder (e.g. ReaderScreen._BlockImage) may be an unconstrained
          // Image whose intrinsic size comes from the resized decode provider.
          // WidgetSpan does not force the TextPainter placeholder size, so an
          // inline emoji without side margins would otherwise paint at its
          // source size, spill out of its bubble and cover neighbouring lines.
          // Always pin the inline replaced box to the geometry measured above.
          Widget child = SizedBox(
            width: w,
            height: h,
            child: inlineImageBuilder == null
                ? null
                : inlineImageBuilder(image, runStyle, size),
          );
          if (isLink) {
            child = GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: tap,
              child: child,
            );
          }
          if (hasImageMargins) {
            child = SizedBox(
              width: slotWidth,
              height: h,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  Positioned(
                    left: imageMarginLeft,
                    top: 0,
                    width: w,
                    height: h,
                    child: child,
                  ),
                ],
              ),
            );
          }
          // `alignment: baseline` requires an explicit baseline: without
          // it WidgetSpan asserts (debug) / breaks inline-image pagination
          // for every image whose vertical-align is the CSS default. That
          // threw during chunked pagination and left the reader stuck on
          // an empty page with a permanent spinner (taps dead).
          children.add(
            WidgetSpan(
              alignment: alignment,
              baseline: alignment == PlaceholderAlignment.baseline
                  ? TextBaseline.alphabetic
                  : null,
              child: child,
            ),
          );
          plain.write('\uFFFC');
          addSegment(1, offset, offset + 1);
          addPlaceholder(
            placedSize,
            alignment,
            baselineFraction: baselineFraction,
          );
          offset++;
        }
      } else if (isSoftwareBubble) {
        // 气泡规则开启（batch178，默认开）：强制软件气泡，
        // 压过扩展声明的 style；关闭时走扩展自己的文字样式。
        var count = runText
            .trim()
            .replaceFirst('💬', '')
            .replaceFirst('●', '')
            .replaceAll('〔', '')
            .replaceAll('〕', '');
        if (count.endsWith('条')) count = count.substring(0, count.length - 1);
        if (count.isEmpty) {
          // icon 样式只有 💬：数量从气泡链接里取。
          final hrefCount = Uri.tryParse(data.linkHref ?? '')
              ?.queryParameters['count'];
          final n = int.tryParse(hrefCount ?? '') ?? 0;
          count = n >= 10000
              ? '${(n / 10000).toStringAsFixed(1).replaceAll(RegExp(r'\.0$'), '')}万'
              : '$n';
        }
        final emNow = runStyle.fontSize ?? baseStyle.fontSize ?? _em;
        // 大小固定（batch179 用户定版）：不随数量位数变长，
        // 数量在气泡里面，字体固定，超过 999 显示 999+。
        final bubbleSize = paragraphCommentBubbleSize(emNow);
        // 行首（片段开头/换行后）不加间距，气泡贴行首；
        // 行内按前字与气泡尖角内边反推间距（batch307），
        // 标点后比汉字后更贴，负间距只吃透明内边不压字。
        final atLineStart =
            runStart == safeStart ||
            (runStart > 0 && text[runStart - 1] == '\n');
        final precedingIndex = consumeBubbleSpace ? runStart - 2 : runStart - 1;
        final gap = atLineStart
            ? 0.0
            : paragraphCommentBubbleGap(
                emNow,
                precedingChar: precedingIndex >= safeStart
                    ? text[precedingIndex]
                    : null,
                rule: bubbleRuleConfig.value.active,
              );
        final slotSize = paragraphCommentBubbleSlotSize(
          emNow,
          withGap: !atLineStart,
          gap: gap,
        );
        Widget bubble = SizedBox(
          width: slotSize.width,
          height: slotSize.height,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned(
                left: gap,
                top: 0,
                child: ParagraphCommentBubble(
                  count: count,
                  style: runStyle,
                  size: bubbleSize,
                  rule: bubbleRuleConfig.value.active,
                ),
              ),
            ],
          ),
        );
        if (isLink) {
          bubble = GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: tap,
            child: bubble,
          );
        }
        children.add(
          WidgetSpan(alignment: PlaceholderAlignment.middle, child: bubble),
        );
        plain.write('\uFFFC');
        addSegment(1, consumeBubbleSpace ? runStart - 1 : runStart, span.end);
        addPlaceholder(slotSize, PlaceholderAlignment.middle);
      } else if (ruby != null && ruby.isNotEmpty && runText.length <= 16) {
        final rubySize = (baseStyle.fontSize ?? _em) * 0.5;
        Widget stacked = Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              ruby,
              style: runStyle.copyWith(
                fontSize: rubySize,
                height: 1.1,
                letterSpacing: 0,
                decoration: TextDecoration.none,
              ),
              textScaler: TextScaler.noScaling,
              softWrap: false,
            ),
            Text(
              runText,
              style: runStyle,
              textScaler: TextScaler.noScaling,
              softWrap: false,
            ),
          ],
        );
        if (isLink) {
          stacked = GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: tap,
            child: stacked,
          );
        }
        children.add(
          WidgetSpan(alignment: PlaceholderAlignment.bottom, child: stacked),
        );
        plain.write('\uFFFC');
        addSegment(1, runStart, span.end);
        final baseSize = measureRun(runText, runStyle);
        final rubyMeasured = measureRun(
          ruby,
          runStyle.copyWith(
            fontSize: (baseStyle.fontSize ?? _em) * 0.5,
            height: 1.1,
            letterSpacing: 0,
            decoration: TextDecoration.none,
          ),
        );
        addPlaceholder(
          Size(
            math.max(baseSize.width, rubyMeasured.width),
            baseSize.height + rubyMeasured.height,
          ),
          PlaceholderAlignment.bottom,
        );
      } else if (!ignoreRunVerticalAlign &&
          data.verticalAlign != null &&
          runText.length <= 24) {
        final PlaceholderAlignment alignment;
        switch (data.verticalAlign) {
          case 'middle':
            alignment = PlaceholderAlignment.middle;
            break;
          case 'top':
          case 'text-top':
            alignment = PlaceholderAlignment.top;
            break;
          default:
            alignment = PlaceholderAlignment.bottom;
        }
        Widget aligned = Text(
          runText,
          style: runStyle,
          textScaler: TextScaler.noScaling,
          softWrap: false,
        );
        if (isLink) {
          aligned = GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: tap,
            child: aligned,
          );
        }
        children.add(WidgetSpan(alignment: alignment, child: aligned));
        plain.write('\uFFFC');
        addSegment(1, runStart, span.end);
        addPlaceholder(measureRun(runText, runStyle), alignment);
      } else if (data.baselineShift != 0 && runText.length <= 24) {
        final shift = data.baselineShift > 0
            ? -(baseStyle.fontSize ?? _em) * 0.38
            : (baseStyle.fontSize ?? _em) * 0.26;
        Widget shifted = Transform.translate(
          offset: Offset(0, shift),
          child: Text(
            runText,
            style: runStyle,
            textScaler: TextScaler.noScaling,
            softWrap: false,
          ),
        );
        if (isLink) {
          shifted = GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: tap,
            child: shifted,
          );
        }
        children.add(
          WidgetSpan(alignment: PlaceholderAlignment.middle, child: shifted),
        );
        plain.write('\uFFFC');
        addSegment(1, runStart, span.end);
        addPlaceholder(
          measureRun(runText, runStyle),
          PlaceholderAlignment.middle,
        );
      } else {
        TapGestureRecognizer? recognizer;
        if (isLink) {
          recognizer = TapGestureRecognizer()..onTap = tap;
          recognizers.add(recognizer);
        }
        addTextRun(runStart, span.end, runStyle, recognizer: recognizer);
      }
      cursor = span.end;
    }
    addPlain(cursor, safeEnd);
    if (children.isEmpty) {
      children.add(TextSpan(text: '', style: baseStyle));
    }
    return BuiltSpan(
      TextSpan(style: baseStyle, children: children),
      plain.toString(),
      segments,
      recognizers,
      placeholderDimensions,
    );
  }

  /// Span tree for one page fragment of [block] (`start..end`), including
  /// the first-line indent prefix when the fragment starts the block.
  BuiltSpan buildSpan(
    ContentBlock block,
    int start,
    int end, {
    LinkTapCallback? onLinkTap,
    List<HighlightSpan> highlights = const [],
    Widget Function(InlineImageData data, TextStyle style, Size size)?
    inlineImageBuilder,
  }) {
    if (block.type == BlockType.divider) {
      return buildInlineSpan(
        text: '·   ·   ·',
        start: 0,
        end: 9,
        spans: const [],
        baseStyle: styleFor(block),
        effectiveBackground: pageBackgroundArgb,
      );
    }
    final indent = _wantsFirstLineIndent(block, start);
    // One style lookup for both the glyphs and the indent measurement.
    final baseStyle = styleFor(block);
    return buildInlineSpan(
      text: block.text,
      start: start,
      end: end,
      spans: mergeHighlightSpans(
        block.spansInRange(start, end),
        highlights,
        start,
        end,
      ),
      baseStyle: baseStyle,
      effectiveBackground: effectiveBackgroundArgb(block),
      isHeading: block.type == BlockType.heading,
      keepFaintColor: isDecorativeWatermarkBlock(block),
      // Every body paragraph uses the same measured placeholder, whether
      // the source declared 0/1/2em or no indent at all. Previously only
      // source-indented blocks got a width placeholder; others used U+3000
      // glyphs (font-dependent) and explicit-0 blocks got nothing. The
      // width follows the reader setting in the block's own em (fontScale
      // is already folded into baseStyle.fontSize). No double indent:
      // the prefix is reserved once, replacing any source leading space.
      prefixWidth: indent
          ? _readerFirstLineIndentEm() * (baseStyle.fontSize ?? _em)
          : null,
      onLinkTap: onLinkTap,
      preserveDeclaredHeight: overlayDeclaredLineHeight(block),
      gridNormalize: isGridFlowText(block),
      // Available left hang: this block's inset inside the content
      // column plus the page's left margin (auto ≈ 20dp).
      inlineImageHangLimit:
          math.max(0.0, marginLeft(block)) + (settings.marginLeft ?? 20.0),
      inlineImageBuilder: inlineImageBuilder,
    );
  }

  // --- Image / caption ---------------------------------------------------------

  TextStyle get captionStyle => _base.copyWith(
    color: _secondaryColor,
    fontSize: math.max(11.5, _em * 0.8),
    height: glyphSafeLineHeight(_base, 1.45),
    letterSpacing: settings.letterSpacing,
  );

  /// Caption height including the gap above it; 0 without a caption.
  double captionHeightFor(ContentBlock block, double maxWidth) {
    final caption = block.imageCaption?.trim();
    if (caption == null || caption.isEmpty) return 0;
    final painter = TextPainter(
      text: TextSpan(
        text: convertChineseText(caption, settings.chineseConversion),
        style: captionStyle,
      ),
      textAlign: TextAlign.center,
      textDirection: TextDirection.ltr,
      textScaler: TextScaler.noScaling,
    )..layout(maxWidth: maxWidth);
    final height = painter.height + _em * 0.38;
    painter.dispose();
    return height;
  }

  /// Reserved image height: aspect-ratio aware for SVG/known images,
  /// capped so one image never takes the whole page.
  /// Display width of an image block: declared CSS width fraction,
  /// floated images default to a side column, else full column.
  double imageWidthFor(ContentBlock block, double maxWidth) {
    final fraction =
        block.widthFraction ?? (block.floatSide != null ? 0.42 : 1.0);
    return maxWidth * fraction.clamp(0.05, 1.0);
  }

  double imageHeightFor(ContentBlock block, double maxWidth, double maxHeight) {
    final width = imageWidthFor(block, maxWidth);
    final cap = math.min(maxWidth * 0.92, maxHeight * 0.62);
    final aspect = block.aspectRatio;
    if (aspect != null && aspect > 0) {
      return (width / aspect).clamp(_em * 2.2, cap);
    }
    if (block.isSvg) return math.min(width * 0.75, cap);
    return math.min(width * 0.86, maxHeight * 0.56);
  }

  // --- EPUB layout blocks (1.0.21): float / columns / vertical ------------
  //
  // Shared measure/paint geometry for the special layouts, in the same
  // spirit as tableLayout: pagination and the painter call these exact
  // helpers so a fragment's reserved height and its painted columns
  // cannot drift apart.

  /// Gutter between a floated image and the text wrapping beside it.
  double get floatGutter => _em * 0.75;

  /// Declared column count clamped to what [maxWidth] can actually
  /// hold: at most 4 columns, each at least ~6em wide, else fewer
  /// (1 = degrade to ordinary single-column flow).
  int effectiveColumnCount(ContentBlock block, double maxWidth) {
    var count = block.columnCount ?? 1;
    if (count < 2) return 1;
    count = math.min(count, 4);
    while (count >= 2 && columnWidthFor(block, maxWidth, count) < _em * 6) {
      count--;
    }
    return count;
  }

  double columnGapFor(ContentBlock block) => _em * 1.2;

  /// Width of one column inside the block's content box.
  double columnWidthFor(ContentBlock block, double maxWidth, int count) {
    final inner = contentWidthFor(block, maxWidth);
    if (count < 2) return inner;
    return math.max(40.0, (inner - columnGapFor(block) * (count - 1)) / count);
  }

  /// Splits `block.text[start..end]` into [count] column ranges
  /// (left column first, balanced by line count) measured at the
  /// column width. Ranges are block-text offsets; a range may end
  /// with the newline that terminated its last line.
  List<(int, int)> columnRanges(
    ContentBlock block,
    int start,
    int end,
    double maxWidth,
    int count,
  ) {
    if (end <= start) return const [];
    final built = buildSpan(block, start, end);
    final painter = TextPainter(
      text: built.span,
      textAlign: alignFor(block),
      textDirection: directionFor(block),
      textScaler: TextScaler.noScaling,
    );
    if (built.placeholderDimensions.isNotEmpty) {
      painter.setPlaceholderDimensions(built.placeholderDimensions);
    }
    painter.layout(maxWidth: columnWidthFor(block, maxWidth, count));
    final lines = painter.computeLineMetrics();
    if (lines.isEmpty) {
      painter.dispose();
      return [(start, end)];
    }
    final lineEnds = <int>[];
    var pos = 0;
    for (var i = 0; i < lines.length; i++) {
      final range = painter.getLineBoundary(TextPosition(offset: pos));
      lineEnds.add(built.textOffsetForDisplay(range.end));
      pos = range.end;
      if (pos < built.plainLength && built.plainText.codeUnitAt(pos) == 0x0D) {
        pos++;
      }
      if (pos < built.plainLength && built.plainText.codeUnitAt(pos) == 0x0A) {
        pos++;
      }
      if (pos >= built.plainLength && i + 1 < lines.length) {
        // Trailing empty line(s): fold them into the last range.
        lineEnds.addAll(List.filled(lines.length - i - 1, end));
        break;
      }
    }
    painter.dispose();
    final perColumn = (lines.length / count).ceil();
    final ranges = <(int, int)>[];
    var rangeStart = start;
    for (var c = 0; c < count; c++) {
      final lastLine = math.min(lines.length, (c + 1) * perColumn) - 1;
      if (lastLine < 0) break;
      final rangeEnd = c == count - 1 || lastLine >= lines.length - 1
          ? end
          : lineEnds[lastLine].clamp(rangeStart, end);
      ranges.add((rangeStart, rangeEnd));
      rangeStart = rangeEnd;
      if (rangeStart >= end) break;
    }
    if (ranges.isEmpty) return [(start, end)];
    if (ranges.last.$2 < end) {
      ranges[ranges.length - 1] = (ranges.last.$1, end);
    }
    return ranges;
  }

  /// Vertical glyph advance: one line unit per glyph, top to bottom.
  double verticalUnitFor(ContentBlock block) {
    final style = styleFor(block);
    return (style.fontSize ?? _em) * (style.height ?? 1.4);
  }

  /// Vertical column width (columns run right to left).
  double verticalColumnWidthFor(ContentBlock block) {
    final style = styleFor(block);
    final factor = (style.height ?? 1.4).clamp(1.25, 1.9);
    return (style.fontSize ?? _em) * factor;
  }

  /// Splits `block.text[start..end]` into vertical column ranges of
  /// at most [charsPerColumn] glyphs each, in reading order (the
  /// painter places the first range rightmost). A newline ends the
  /// current column early. Ranges are block-text offsets and include
  /// the terminating newline when present.
  List<(int, int)> verticalColumnRanges(
    ContentBlock block,
    int start,
    int end,
    int charsPerColumn,
  ) {
    final text = block.text;
    final capacity = math.max(1, charsPerColumn);
    final ranges = <(int, int)>[];
    var columnStart = start;
    var glyphs = 0;
    var i = start;
    while (i < end) {
      final unit = text.codeUnitAt(i);
      if (unit == 0x0A || unit == 0x0D) {
        // Swallow a CRLF pair into the column it terminates.
        var next = i + 1;
        if (unit == 0x0D && next < end && text.codeUnitAt(next) == 0x0A) {
          next++;
        }
        ranges.add((columnStart, next));
        columnStart = next;
        glyphs = 0;
        i = next;
        continue;
      }
      final step =
          _isHighSurrogate(unit) &&
              i + 1 < end &&
              _isLowSurrogate(text.codeUnitAt(i + 1))
          ? 2
          : 1;
      glyphs++;
      i += step;
      // A newline right at capacity belongs to this column (it ends
      // the column anyway); splitting before it would strand an
      // empty column.
      if (glyphs >= capacity &&
          i < end &&
          text.codeUnitAt(i) != 0x0A &&
          text.codeUnitAt(i) != 0x0D) {
        ranges.add((columnStart, i));
        columnStart = i;
        glyphs = 0;
      }
    }
    if (columnStart < end || ranges.isEmpty) {
      ranges.add((columnStart, end));
    }
    return ranges;
  }

  // --- Table -------------------------------------------------------------------

  /// Cell padding at whole-table [shrink] (1.0.33): declared
  /// td/th padding (10px/5px in the source book) scales with
  /// the table exactly like its fonts; undeclared cells keep
  /// the reader defaults. One derivation for measure + paint.
  ({double h, double v}) cellPaddingFor(TableCellData cell, double shrink) => (
    h: (cell.paddingHorizontalEm ?? 0.32).clamp(0.0, 2.0) * _em * shrink,
    v: (cell.paddingVerticalEm ?? 0.24).clamp(0.0, 2.0) * _em * shrink,
  );

  TextStyle cellStyle(ContentBlock block, TableCellData cell, double shrink) {
    final base = styleFor(block);
    final scale = shrink * (cell.fontScale ?? 1.0).clamp(0.5, 2.0);
    final cellBackground = _cellBackgroundForPalette(block, cell, palette);
    final foreground = cell.colorArgb != null
        ? adaptArgbForBackground(
            cell.colorArgb!,
            cellBackground,
            minContrast: 4.5,
          )
        : adaptArgbForBackground(
            argbOfColor(base.color ?? palette.text),
            cellBackground,
            minContrast: 4.5,
          );
    // Cell font family (1.0.33): th{font-family:ht} must reach
    // the cell style; it used to be stripped with the block
    // style and every cell painted in the table's face.
    String? family = base.fontFamily;
    List<String>? fallback = base.fontFamilyFallback;
    if (cell.fontFamily != null) {
      final resolved = _resolveFamily(cell.fontFamily!, bold: cell.header);
      if (resolved.knownFailed) {
        family = settings.font.fontFamily;
        fallback = _fallback;
      } else {
        family = resolved.family;
        fallback = _fallbackChain();
      }
    }
    return base.copyWith(
      color: Color(foreground),
      fontSize: (base.fontSize ?? _em) * scale,
      height: glyphSafeLineHeight(
        base.copyWith(fontFamily: family, fontFamilyFallback: fallback),
        block.lineHeight?.clamp(1.0, 2.5) ?? 1.45,
      ),
      fontWeight: cell.header ? FontWeight.w700 : base.fontWeight,
      fontFamily: family,
      fontFamilyFallback: fallback,
      letterSpacing: settings.letterSpacing * 0.5,
    );
  }

  int _cellBackgroundForPalette(
    ContentBlock block,
    TableCellData cell,
    ReadingPalette palette,
  ) {
    final page = argbOfColor(palette.background);
    final surface = argbOfColor(palette.surface);
    if (cell.backgroundArgb != null) {
      if (palette.isDark && argbLuminance(cell.backgroundArgb!) > 0.32) {
        return blendArgbToward(cell.backgroundArgb!, surface, 0.78);
      }
      return cell.backgroundArgb!;
    }
    if (cell.header) {
      return blendArgbToward(surface, page, 0.45);
    }
    return _adaptedBoxBackgroundForPalette(block, palette) ?? page;
  }

  int cellBackgroundArgb(ContentBlock block, TableCellData cell) =>
      _cellBackgroundForPalette(block, cell, palette);

  BuiltSpan buildCellSpan(
    ContentBlock block,
    TableCellData cell,
    double shrink, {
    LinkTapCallback? onLinkTap,
    List<HighlightSpan> highlights = const [],
  }) {
    return buildInlineSpan(
      text: cell.text,
      start: 0,
      end: cell.text.length,
      // Saved highlights that span across a table block (1.0.5): the
      // caller maps block offsets to cell-local offsets, so the
      // underline is actually painted inside the cells.
      spans: mergeHighlightSpans(cell.spans, highlights, 0, cell.text.length),
      baseStyle: cellStyle(block, cell, shrink),
      effectiveBackground: cellBackgroundArgb(block, cell),
      onLinkTap: onLinkTap,
      ignoreRunVerticalAlign: true,
    );
  }

  TextAlign cellAlign(TableCellData cell) {
    // Long body cells read left-aligned even when the source
    // centres everything (1.0.34); headers/short labels keep
    // the declared alignment.
    if (!cell.header && cell.text.trim().length > 24) {
      return TextAlign.start;
    }
    switch (cell.align) {
      case ContentTextAlign.center:
        return TextAlign.center;
      case ContentTextAlign.end:
        return TextAlign.end;
      case ContentTextAlign.justify:
        return TextAlign.justify;
      case ContentTextAlign.start:
        return TextAlign.start;
      case null:
        return cell.header ? TextAlign.center : TextAlign.start;
    }
  }

  /// Column widths weighted by content, shrunk type for wide tables, and
  /// row heights from measuring every cell at its final width. Row-span
  /// cells grow their last spanned row when they need more room.
  /// Measured table layouts, cached across the many [ReaderStyles]
  /// instances the reader creates (one per build). Measuring a table
  /// lays out every cell; doing that in every table fragment's build
  /// was the table-page jank (1.0.5). The block reference is held in
  /// the entry and verified with [identical], so an identity-hash
  /// collision can never serve another table's geometry. Bounded LRU.
  static final Map<String, ({ContentBlock block, TableLayout layout})>
  _tableLayoutCache = {};

  String _tableCacheKey(ContentBlock block, double maxWidth, String extra) => [
    identityHashCode(block),
    maxWidth.toStringAsFixed(2),
    settings.font.id,
    settings.fontSize,
    settings.lineHeight,
    settings.letterSpacing,
    settings.fontWeightMode.id,
    settings.chineseConversion.id,
    identityHashCode(fontFamilies),
    kTableLayoutCacheVersion,
    extra,
  ].join('|');

  TableLayout? _tableCacheHit(String key, ContentBlock block) {
    final hit = _tableLayoutCache.remove(key);
    if (hit != null && identical(hit.block, block)) {
      _tableLayoutCache[key] = hit; // most-recently-used
      return hit.layout;
    }
    return null;
  }

  TableLayout _tableCacheStore(
    String key,
    ContentBlock block,
    TableLayout layout,
  ) {
    _tableLayoutCache[key] = (block: block, layout: layout);
    // 12 (1.0.35): base + whole-page + per-page-height verdicts
    // for the same table coexist.
    while (_tableLayoutCache.length > 12) {
      _tableLayoutCache.remove(_tableLayoutCache.keys.first);
    }
    return layout;
  }

  TableLayout tableLayout(ContentBlock block, double maxWidth) {
    final key = _tableCacheKey(block, maxWidth, 'base');
    final hit = _tableCacheHit(key, block);
    if (hit != null) return hit;
    final cols = _solveTableColumns(block, maxWidth);
    return _tableCacheStore(
      key,
      block,
      _measureTableRows(block, cols, cols.widthShrink),
    );
  }

  /// Whole-page layout at an exact [shrink] (1.0.35): column
  /// proportions from the base solve, scaled to fit [maxWidth]
  /// when the base layout widened past it for horizontal scroll
  /// (a whole table must be fully visible, not scrollable).
  /// Pagination solves the shrink; the painter replays it from
  /// [PageFragment.tableFontShrink] through here, so measured
  /// and painted geometry are the same object (cache) or the
  /// same deterministic recomputation (evicted).
  TableLayout tableLayoutWhole(
    ContentBlock block,
    double maxWidth,
    double shrink,
  ) {
    final key = _tableCacheKey(
      block,
      maxWidth,
      'whole:${shrink.toStringAsFixed(4)}',
    );
    final hit = _tableCacheHit(key, block);
    if (hit != null) return hit;
    final cols = _solveTableColumns(block, maxWidth);
    final baseWidth = cols.widths.fold(0.0, (a, b) => a + b);
    final widthScale = baseWidth > maxWidth && baseWidth > 0
        ? maxWidth / baseWidth
        : 1.0;
    return _tableCacheStore(
      key,
      block,
      _measureTableRows(
        block,
        cols,
        shrink,
        wholeOnPage: true,
        widthScale: widthScale,
      ),
    );
  }

  /// Layout for pagination (1.0.35, user定版）: a table that can
  /// fit on one page does fit on one page, small type allowed;
  /// long-press opens the fullscreen zoom viewer instead of
  /// splitting. Only when even ~6dp type cannot fit the page
  /// height does this degrade to the base layout
  /// ([TableLayout.wholeOnPage] false) and the old row-split /
  /// slice / horizontal-scroll path runs unchanged.
  TableLayout tableLayoutForPage(
    ContentBlock block,
    double maxWidth,
    double pageContentHeight,
  ) {
    final base = tableLayout(block, maxWidth);
    if (!pageContentHeight.isFinite || pageContentHeight <= 0) return base;
    final verdictKey = _tableCacheKey(
      block,
      maxWidth,
      'pageH:${pageContentHeight.toStringAsFixed(2)}',
    );
    final verdict = _tableCacheHit(verdictKey, block);
    if (verdict != null) return verdict;
    TableLayout finish(TableLayout layout) =>
        _tableCacheStore(verdictKey, block, layout);
    if (base.totalHeight <= pageContentHeight + 0.5 &&
        base.layoutWidth <= maxWidth + 0.5) {
      return finish(
        _tableCacheStore(
          _tableCacheKey(
            block,
            maxWidth,
            'whole:${base.fontShrink.toStringAsFixed(4)}',
          ),
          block,
          base.copyWith(wholeOnPage: true),
        ),
      );
    }
    // Compress: widths fit the box, type shrinks step by step.
    // 用户 2026-12-24 明确要求：像《巨石城经济战纲要》这样的表先
    // 保持整表单页，字小由长按全屏放大/保存来补偿，不再为了维持
    // 9dp 而把它拆到多页。The 0.65em / 9dp floors belong to the
    // split path; the whole-page path may go to 6dp for the largest
    // cell (respecting source fontScale ratios throughout).
    final cols = _solveTableColumns(block, maxWidth);
    final baseWidth = cols.widths.fold(0.0, (a, b) => a + b);
    final widthScale = baseWidth > maxWidth && baseWidth > 0
        ? maxWidth / baseWidth
        : 1.0;
    const minWholeCellDp = 6.0;
    final floor = math.min(
      base.fontShrink,
      (minWholeCellDp / (cols.baseFont * cols.maxCellScale)).clamp(0.05, 1.0),
    );
    var shrink = base.fontShrink;
    while (true) {
      final candidate = _measureTableRows(
        block,
        cols,
        shrink,
        wholeOnPage: true,
        widthScale: widthScale,
      );
      if (candidate.totalHeight <= pageContentHeight + 0.5) {
        _tableCacheStore(
          _tableCacheKey(block, maxWidth, 'whole:${shrink.toStringAsFixed(4)}'),
          block,
          candidate,
        );
        return finish(candidate);
      }
      if (shrink <= floor + 1e-4) break;
      shrink = math.max(floor, shrink - 0.05);
    }
    // 2em-wide virtual canvas (user 2026-12-24): with six columns the
    // same glyphs still wrap into nearly the same number of lines at a
    // slightly smaller font, so shrinking type alone never makes the
    // table shorter. Re-flow it at twice the page width first (fewer
    // wraps per row), then shrink the whole canvas uniformly until it
    // is one page. This gives 巨石城经济战 far larger effective type
    // than a 1x page squeezed to 6dp: both width and height bounds are
    // met by the same scale, and padding / borders / colspan geometry
    // scale together. The raw canvas is never shown horizontally; the
    // painter wraps it in a FittedBox. If no candidate stays at the
    // 6dp floor, degrade to the original split path as before.
    final virtualWidth = maxWidth * 2.0;
    TableLayout? wideBest;
    var wideBestShrink = 0.0;
    var wideBestEffective = 0.0;
    for (var wideShrink = 1.0; wideShrink >= floor - 1e-4; wideShrink -= 0.05) {
      final raw = tableLayoutWhole(block, virtualWidth, wideShrink);
      final scale = math.min(
        1.0,
        math.min(
          maxWidth / raw.layoutWidth,
          pageContentHeight / raw.totalHeight,
        ),
      );
      final effectiveShrink = wideShrink * scale;
      if (effectiveShrink >= floor - 1e-4 &&
          effectiveShrink > wideBestEffective) {
        wideBestEffective = effectiveShrink;
        wideBestShrink = wideShrink;
        wideBest = raw.copyWith(fitScale: scale);
      }
    }
    if (wideBest != null) {
      // Move the winning raw layout back to the head of the replay
      // cache (the scan above visits more than the LRU capacity), so
      // painting this page normally needs no text measure at all.
      tableLayoutWhole(block, virtualWidth, wideBestShrink);
      return finish(wideBest);
    }
    return finish(base);
  }

  _TableColumns _solveTableColumns(ContentBlock block, double maxWidth) {
    final rows = block.tableRows;
    // Rowspan-aware column of every cell (1.0.33): the weight /
    // declared-width passes used naive `column += colSpan`
    // counting, so row 5's cells were recorded under columns
    // 0/1/2 instead of 1/2/3 — two different column numberings
    // for one table. Everything now shares tableCellColumns.
    final columnsOf = tableCellColumns(block);
    var columns = 1;
    for (var r = 0; r < rows.length; r++) {
      for (var i = 0; i < rows[r].cells.length; i++) {
        columns = math.max(columns, columnsOf[r][i] + rows[r].cells[i].colSpan);
      }
    }
    final weights = List<double>.filled(columns, 1);
    for (var r = 0; r < rows.length; r++) {
      for (var i = 0; i < rows[r].cells.length; i++) {
        final cell = rows[r].cells[i];
        final column = columnsOf[r][i];
        final weight = math.sqrt(math.min(cell.text.length, 48)) + 1;
        for (var k = 0; k < cell.colSpan && column + k < columns; k++) {
          weights[column + k] = math.max(
            weights[column + k],
            weight / cell.colSpan,
          );
        }
      }
    }
    // Declared widths (1.0.33): first single-column declaration
    // per column wins. A colspan cell's width does NOT define
    // its columns: the source th rule declares width:25% and
    // the title th spans all 6 columns — distributing that
    // 25% over every column (first declaration wins) erased
    // the real 30/10/40/40 td declarations below it and made
    // all six columns equal. Browsers size columns from
    // single-column cells first for the same reason.
    final declared = List<double?>.filled(columns, null);
    for (var r = 0; r < rows.length; r++) {
      for (var i = 0; i < rows[r].cells.length; i++) {
        final cell = rows[r].cells[i];
        if (cell.widthFraction == null || cell.colSpan != 1) continue;
        final column = columnsOf[r][i];
        if (column < columns) {
          declared[column] ??= cell.widthFraction!.clamp(0.03, 0.95);
        }
      }
    }
    final declaredTotal = declared.fold(0.0, (a, b) => a + (b ?? 0));
    final totalWeight = weights.fold(0.0, (a, b) => a + b);
    final autoColumns = [
      for (var i = 0; i < columns; i++)
        if (declared[i] == null) i,
    ];
    // Declared proportions are preserved (1.0.33): the source
    // table declares 30/10/40/40 (=120%) plus an auto column —
    // the old all-or-nothing rule discarded every declaration
    // and substituted content weights, so no column matched the
    // source. Now: declarations that fit keep their literal
    // share and auto columns split the remainder by weight;
    // declarations over 100% scale down proportionally (ratio
    // intact) and auto columns share a weight-derived slice
    // with a 12% floor.
    final widths = List<double>.filled(columns, 0);
    if (declaredTotal <= 0) {
      for (var i = 0; i < columns; i++) {
        widths[i] = maxWidth * weights[i] / totalWeight;
      }
    } else if (autoColumns.isEmpty) {
      for (var i = 0; i < columns; i++) {
        widths[i] = maxWidth * declared[i]! / declaredTotal;
      }
    } else if (declaredTotal < 1) {
      final autoWeight = autoColumns.fold(0.0, (a, i) => a + weights[i]);
      for (var i = 0; i < columns; i++) {
        widths[i] = declared[i] != null
            ? maxWidth * declared[i]!
            : maxWidth * (1 - declaredTotal) * weights[i] / autoWeight;
      }
    } else {
      final autoWeight = autoColumns.fold(0.0, (a, i) => a + weights[i]);
      final autoShare = (autoWeight / totalWeight).clamp(0.12, 0.5);
      for (var i = 0; i < columns; i++) {
        widths[i] = declared[i] != null
            ? maxWidth * (1 - autoShare) * declared[i]! / declaredTotal
            : maxWidth * autoShare * weights[i] / autoWeight;
      }
    }
    // A one-em floor keeps a degenerate column paintable
    // without flattening declared ratios (the old 2em floor
    // rewrote the 10% column outright).
    final minWidth = _em * 1.0;
    if (columns * minWidth <= maxWidth) {
      for (var pass = 0; pass < columns; pass++) {
        var deficit = 0.0;
        for (var i = 0; i < columns; i++) {
          if (widths[i] < minWidth) {
            deficit += minWidth - widths[i];
            widths[i] = minWidth;
          }
        }
        if (deficit <= 0) break;
        final flexible = widths
            .where((w) => w > minWidth)
            .fold(0.0, (a, b) => a + b);
        if (flexible <= 0) break;
        for (var i = 0; i < columns; i++) {
          if (widths[i] > minWidth) {
            widths[i] -= deficit * (widths[i] / flexible);
          }
        }
      }
    } else {
      widths.setAll(0, List<double>.filled(columns, maxWidth / columns));
    }
    // Whole-table proportional shrink (1.0.33): the source
    // table is designed wider than the page (duokan interactive
    // table), so fonts AND padding scale together — relative
    // sizes (td 1.5em / th 2em) stay source-true. The factor
    // is solved from the narrowest wrapping column counting
    // the cell's own fontScale (the old formula ignored it:
    // shrink 0.89 x td 1.5em = 25dp glyphs in a 48dp text
    // width, one character per line, a fake vertical layout).
    // Target: narrowest wrapping column fits >= 4 glyphs. The
    // floor is readability: the largest cell font never drops
    // below ~9dp (no fullscreen interactive page this release;
    // structure stays whole and legible at the floor).
    final baseFont = styleFor(block).fontSize ?? _em;
    var maxCellScale = 1.0;
    for (final row in rows) {
      for (final cell in row.cells) {
        maxCellScale = math.max(
          maxCellScale,
          (cell.fontScale ?? 1.0).clamp(0.5, 2.0),
        );
      }
    }
    var shrink = 1.0;
    for (var r = 0; r < rows.length; r++) {
      for (var i = 0; i < rows[r].cells.length; i++) {
        final cell = rows[r].cells[i];
        // Short label cells may wrap at 2-3 glyphs; only cells
        // that genuinely wrap drive the shrink.
        if (cell.text.trim().length <= 4) continue;
        final column = columnsOf[r][i];
        var cellWidth = 0.0;
        for (var k = 0; k < cell.colSpan && column + k < columns; k++) {
          cellWidth += widths[column + k];
        }
        final cellScale = (cell.fontScale ?? 1.0).clamp(0.5, 2.0);
        final padEm = (cell.paddingHorizontalEm ?? 0.32).clamp(0.0, 2.0);
        // cellWidth >= shrink * (4 glyphs + horizontal padding)
        final needed = cellWidth / (4 * baseFont * cellScale + 2 * padEm * _em);
        shrink = math.min(shrink, needed);
      }
    }
    final readableFloor = (9.0 / (baseFont * maxCellScale)).clamp(0.3, 0.65);
    shrink = shrink.clamp(readableFloor, 1.0);
    // Horizontal scroll before unreadable shrink (1.0.34): a
    // wide table (>=4 columns) whose cells would shrink below
    // ~0.65em body size (~12dp, the readable floor) instead
    // widens past the content box (column proportions
    // unchanged) and the painter scrolls it horizontally.
    // The giant-city table: td 1.5em at shrink 0.38 = 10.4dp
    // in 19dp columns (single-glyph vertical strips).
    if (columns >= 4) {
      var maxBodyScale = 1.0;
      for (final row in rows) {
        for (final cell in row.cells) {
          if (!cell.header) {
            maxBodyScale = math.max(
              maxBodyScale,
              (cell.fontScale ?? 1.0).clamp(0.5, 2.0),
            );
          }
        }
      }
      final targetShrink = (0.65 / maxBodyScale).clamp(0.3, 1.0);
      if (shrink < targetShrink) {
        final widen = math.min(targetShrink / shrink, 1.75);
        for (var i = 0; i < widths.length; i++) {
          widths[i] *= widen;
        }
        shrink = math.min(1.0, shrink * widen);
      }
    }
    return _TableColumns(
      widths: widths,
      columnsOf: columnsOf,
      columns: columns,
      widthShrink: shrink,
      baseFont: baseFont,
      maxCellScale: maxCellScale,
    );
  }

  /// Row heights at an exact [shrink] on solved [cols]
  /// (1.0.35 split of the old single measure; algorithm and
  /// rowspan compensation unchanged). [widthScale] < 1 fits a
  /// widened wide table back into the content box for the
  /// whole-page path; cell text then wraps at the narrower
  /// width and the smaller type together.
  TableLayout _measureTableRows(
    ContentBlock block,
    _TableColumns cols,
    double shrink, {
    bool wholeOnPage = false,
    double widthScale = 1.0,
  }) {
    final rows = block.tableRows;
    final columnsOf = cols.columnsOf;
    final baseFont = cols.baseFont;
    final widths = widthScale == 1.0
        ? cols.widths
        : [for (final w in cols.widths) w * widthScale];
    final paddingH = _em * 0.32 * shrink;
    final paddingV = _em * 0.24 * shrink;
    final rowSliceUnits = List<double>.filled(rows.length, 0);
    final rowSlicePads = List<double>.filled(rows.length, 0);
    final layout = TableLayout(
      columnWidths: widths,
      rowHeights: List<double>.filled(rows.length, 0),
      headerRowCount: rows.takeWhile((r) => r.header).length,
      fontShrink: shrink,
      cellPaddingH: paddingH,
      cellPaddingV: paddingV,
      rowSliceUnits: rowSliceUnits,
      rowSlicePads: rowSlicePads,
      wholeOnPage: wholeOnPage,
    );
    final minRow = baseFont * shrink * 1.45 + paddingV * 2;
    for (var i = 0; i < rows.length; i++) {
      layout.rowHeights[i] = minRow;
    }
    double measureCell(int rowIndex, int column, TableCellData cell) {
      final pad = cellPaddingFor(cell, shrink);
      if (cell.text.isEmpty) return minRow;
      final cellWidth = math.max(
        8.0,
        layout.columnsWidth(column, cell.colSpan) - pad.h * 2,
      );
      final built = buildCellSpan(block, cell, shrink);
      final painter = TextPainter(
        text: built.span,
        textAlign: cellAlign(cell),
        textDirection: directionFor(block),
        textScaler: TextScaler.noScaling,
      );
      if (built.placeholderDimensions.isNotEmpty) {
        painter.setPlaceholderDimensions(built.placeholderDimensions);
      }
      painter.layout(maxWidth: cellWidth);
      final height = painter.height + pad.v * 2;
      painter.dispose();
      return height;
    }

    // Dominant cell per row for slice alignment: the tallest
    // rowSpan-1 cell's line height + top padding.
    final dominantHeight = List<double>.filled(rows.length, 0);
    for (var r = 0; r < rows.length; r++) {
      for (var i = 0; i < rows[r].cells.length; i++) {
        final cell = rows[r].cells[i];
        if (cell.rowSpan > 1) continue;
        final needed = measureCell(r, columnsOf[r][i], cell);
        layout.rowHeights[r] = math.max(layout.rowHeights[r], needed);
        if (needed >= dominantHeight[r]) {
          dominantHeight[r] = needed;
          final style = cellStyle(block, cell, shrink);
          rowSliceUnits[r] = (style.fontSize ?? _em) * (style.height ?? 1.45);
          rowSlicePads[r] = cellPaddingFor(cell, shrink).v;
        }
      }
      if (rowSliceUnits[r] <= 0) {
        rowSliceUnits[r] = baseFont * shrink * 1.45;
        rowSlicePads[r] = paddingV;
      }
    }
    for (var r = 0; r < rows.length; r++) {
      for (var i = 0; i < rows[r].cells.length; i++) {
        final cell = rows[r].cells[i];
        if (cell.rowSpan <= 1) continue;
        final needed = measureCell(r, columnsOf[r][i], cell);
        final spanned = layout.rowsHeight(r, cell.rowSpan);
        if (needed > spanned) {
          final last = math.min(rows.length - 1, r + cell.rowSpan - 1);
          layout.rowHeights[last] += needed - spanned;
        }
      }
    }
    return layout;
  }
}

double _measureSpan(
  BuiltSpan built,
  double maxWidth, {
  TextAlign align = TextAlign.start,
  TextDirection direction = TextDirection.ltr,
}) {
  final painter = TextPainter(
    text: built.span,
    textAlign: align,
    textDirection: direction,
    textScaler: TextScaler.noScaling,
  );
  if (built.placeholderDimensions.isNotEmpty) {
    painter.setPlaceholderDimensions(built.placeholderDimensions);
  }
  painter.layout(maxWidth: maxWidth);
  final height = painter.height;
  painter.dispose();
  return height;
}

/// Intrinsic (unwrapped) width of a span — the shrink-to-fit
/// measure for `width:auto` absolute boxes (1.0.32). Explicit
/// newlines still break, so this is the widest line.
double _measureSpanWidth(
  BuiltSpan built, {
  TextAlign align = TextAlign.start,
  TextDirection direction = TextDirection.ltr,
}) {
  final painter = TextPainter(
    text: built.span,
    textAlign: align,
    textDirection: direction,
    textScaler: TextScaler.noScaling,
  );
  if (built.placeholderDimensions.isNotEmpty) {
    painter.setPlaceholderDimensions(built.placeholderDimensions);
  }
  painter.layout(maxWidth: double.infinity);
  final width = painter.width;
  painter.dispose();
  return width;
}

/// Whether the chapter needs a synthetic title block: whenever the
/// title is non-empty. The body's own heading is never de-duplicated
/// against it — the source is shown as-is (user decision 2026-12-28),
/// so a chapter whose body starts with the same title shows both.
/// Exception (batch111): a *designed* heading from EPUB-style HTML
/// (background artwork / publisher colour) that names this chapter
/// IS the chapter title presentation — painting the synthetic title
/// above it would duplicate 第1章 空屋 over 第一章/空屋.
bool chapterNeedsTitleBlock(List<ContentBlock> blocks, String? title) {
  final t = title?.trim() ?? '';
  if (t.isEmpty) return false;
  for (final block in blocks) {
    if (block.type == BlockType.image) continue;
    if (block.type != BlockType.heading) break;
    final designed =
        block.backgroundAssetId != null ||
        block.backgroundImageUrl != null ||
        block.colorArgb != null;
    if (designed && _sameChapterTitle(block.text, t)) return false;
    break;
  }
  return true;
}

/// 第1章 空屋 == 第一章空屋 == 空屋：剥章节号前缀后比对。
bool _sameChapterTitle(String a, String b) {
  String norm(String v) => v
      .replaceAll(RegExp(r'[\s\u200b：:·・\-—_]'), '')
      .replaceFirst(RegExp(r'^第[0-9一二三四五六七八九十百千零两]+[章节卷回]'), '');
  final na = norm(a);
  final nb = norm(b);
  return na.isNotEmpty && na == nb;
}

/// Decode height bound for a page image (1.0.4): bounding only the
/// width let a tall full-page illustration decode a bitmap far
/// taller than the page, whose first raster/upload hitched the turn.
int imageDecodeHeight({
  required double displayHeight,
  required double devicePixelRatio,
}) {
  final px = (displayHeight * devicePixelRatio).round();
  return px.clamp(320, 2400);
}

/// The one provider construction shared by precache and paint, so a
/// precached image is exactly the cache entry the page requests.
/// Fit policy bounds both dimensions without distorting aspect.
ImageProvider decodedPageImageProvider(
  Uint8List bytes,
  double displayWidth,
  double? displayHeight,
  double devicePixelRatio,
) {
  return ResizeImage(
    MemoryImage(bytes),
    width: imageDecodeWidth(
      displayWidth: displayWidth,
      devicePixelRatio: devicePixelRatio,
    ),
    height: displayHeight == null
        ? null
        : imageDecodeHeight(
            displayHeight: displayHeight,
            devicePixelRatio: devicePixelRatio,
          ),
    policy: ResizeImagePolicy.fit,
  );
}

/// Splits one chapter's blocks into pages that fit [maxWidth] × [maxHeight].
///
/// Pure layout code (no widgets / plugins), so it can be unit-tested for any
/// window size. It never drops characters: pagination is monotonic and a
/// single long paragraph is split at measured line boundaries, laying out
/// only a page-sized window at a time so cost stays linear in text length.
/// Rich blocks (colour boxes, lists, tables, SVG, captions, page breaks)
/// are measured with the same span trees and geometry the painter uses.
List<ReaderPage> paginateBlocks({
  required List<ContentBlock> blocks,
  required ReaderStyles styles,
  required double maxWidth,
  required double maxHeight,
  String? chapterTitle,
  String? volumeTitle,
}) {
  // Synchronous drain of the shared step generator (1.0.16): the
  // sync and chunked paths run literally the same layout code, so
  // their pages cannot drift apart.
  List<ReaderPage>? result;
  for (final step in _paginateBlocksSteps(
    blocks: blocks,
    styles: styles,
    maxWidth: maxWidth,
    maxHeight: maxHeight,
    chapterTitle: chapterTitle,
    volumeTitle: volumeTitle,
  )) {
    if (step != null && step.isFinal) result = step.pages;
  }
  return result ?? const [ReaderPage(fragments: [])];
}

/// Chunked [paginateBlocks] (1.0.16, reader heat/frame fix): the
/// same layout, but the work is sliced across frames — after each
/// [budget] of measuring (default 5ms, well inside one 120Hz
/// frame) it yields to the event loop so page turns, route
/// transitions and input never wait on a whole-chapter measure.
/// Neighbour pre-pagination and very large chapters use this; the
/// synchronous [paginateBlocks] stays for small chapters/tests.
///
/// Returns null when [isCancelled] reports true at a slice
/// boundary (chapter switch / settings change superseded this
/// job) — the caller must then drop the result, never apply it.
/// [onYield] is a test/diagnostic hook fired at every slice yield.
Future<List<ReaderPage>?> paginateBlocksChunked({
  required List<ContentBlock> blocks,
  required ReaderStyles styles,
  required double maxWidth,
  required double maxHeight,
  String? chapterTitle,
  String? volumeTitle,
  Duration budget = const Duration(milliseconds: 5),
  bool Function()? isCancelled,
  void Function()? onYield,
  void Function(List<ReaderPage> partial)? onPartial,
}) async {
  final steps = _paginateBlocksSteps(
    blocks: blocks,
    styles: styles,
    maxWidth: maxWidth,
    maxHeight: maxHeight,
    chapterTitle: chapterTitle,
    volumeTitle: volumeTitle,
  ).iterator;
  final watch = Stopwatch()..start();
  while (steps.moveNext()) {
    final step = steps.current;
    if (step != null && step.isFinal) return step.pages;
    if (step != null) onPartial?.call(step.pages);
    if (watch.elapsed >= budget) {
      if (isCancelled?.call() ?? false) return null;
      onYield?.call();
      await Future<void>.delayed(Duration.zero);
      if (isCancelled?.call() ?? false) return null;
      watch
        ..reset()
        ..start();
    }
  }
  return const [ReaderPage(fragments: [])];
}

/// Step generator behind both pagination entry points: yields
/// null at slice boundaries (every block, every page-fragment of
/// a split text/table/image block) and
/// yields the finished pages exactly once at the end. One slice
/// is therefore bounded by one fragment measure, never by the
/// chapter size.
Iterable<({List<ReaderPage> pages, bool isFinal})?> _paginateBlocksSteps({
  required List<ContentBlock> blocks,
  required ReaderStyles styles,
  required double maxWidth,
  required double maxHeight,
  String? chapterTitle,
  String? volumeTitle,
}) sync* {
  if (maxWidth <= 0 || maxHeight <= 0) {
    yield (pages: const [ReaderPage(fragments: [])], isFinal: true);
    return;
  }
  if (blocks.isEmpty) {
    // A volume entry has no body: exactly one centred title page,
    // never a blank page.
    if (volumeTitle != null && volumeTitle.trim().isNotEmpty) {
      yield (
        pages: [
          ReaderPage(fragments: const [], volumeTitle: volumeTitle.trim()),
        ],
        isFinal: true,
      );
      return;
    }
    if (chapterTitle != null && chapterTitle.trim().isNotEmpty) {
      final height = math.min(
        styles.chapterTitleHeight(
          chapterTitle.trim(),
          math.max(80.0, maxWidth),
        ),
        math.max(80.0, maxHeight),
      );
      yield (
        pages: [
          ReaderPage(
            fragments: const [],
            chapterTitle: chapterTitle.trim(),
            chapterTitleHeight: height,
          ),
        ],
        isFinal: true,
      );
      return;
    }
    yield (pages: const [ReaderPage(fragments: [])], isFinal: true);
    return;
  }
  final safeWidth = math.max(80.0, maxWidth);
  // Baseline grid (1.0.32): page capacity is a whole number of
  // fixed-height lines even when paginateBlocks is called
  // directly with a raw height (geometry already snaps the
  // content box; this keeps every caller on the same grid).
  final safeHeight = ReaderChromeGeometry.gridHeightFor(
    math.max(80.0, maxHeight),
    styles.settings,
  );
  // 1.0.22: a fixedPage stamp can come from a viewport meta alone,
  // which converters also emit on ordinary reflowable chapters.
  // Only a chapter that is essentially one image (plus a caption)
  // may let that image own a whole page; with real body text the
  // image flows inline like any illustration.
  final chapterTextChars = blocks.fold<int>(
    0,
    (sum, b) => sum + (b.isText ? b.text.trim().length : 0),
  );
  // 卷首图块（imageRole=volumeCover）：归卷扉页全屏，不进正文
  // 分页；普通章节里出现（如旧缓存首章）同样跳过不重复显示。
  final volumeCoverIndex = blocks.indexWhere(
    (b) => b.type == BlockType.image && b.imageRole == 'volumeCover',
  );
  final pages = <ReaderPage>[];
  var fragments = <PageFragment>[];
  var used = 0.0;
  // Reserve the chapter title block on the first page only. Anchors
  // (block/offset) are untouched, so progress and highlights do not
  // drift when the title appears.
  final showTitle = chapterNeedsTitleBlock(blocks, chapterTitle);
  // A very long chapter title at a large title size can exceed a whole
  // page (1.0.5): reserve at most one page and let the painter scale
  // the title block down into the reserve, so no title text is clipped
  // and body pagination still starts from a sane `used`.
  final titleHeight = showTitle
      ? math.min(
          styles.chapterTitleHeight(chapterTitle!.trim(), safeWidth),
          safeHeight,
        )
      : 0.0;
  if (showTitle) used = titleHeight;

  // Active float (1.0.21): a floated image reserves [floatReserve]
  // of side width from its slot down to [floatBottom] (in `used`
  // coordinates, chapter title included). Wrap-eligible text is
  // measured narrow until `used` passes the float's bottom; anything
  // else clears the float first. A float never carries across a page
  // break: the image stays on the page it was placed on.
  var floatActive = false;
  var floatSideActive = 'left';
  var floatReserve = 0.0;
  var floatBottom = 0.0;

  var contentPages = 0;

  /// No flow fragment yet (only carried overlays): the page is
  /// still empty for layout purposes (1.0.34).
  bool flowEmpty() => fragments.every((f) => f.isOverlay);

  bool isTitleOverlay(PageFragment f) {
    if (!f.isOverlay || f.blockIndex < 0 || f.blockIndex >= blocks.length) {
      return false;
    }
    final b = blocks[f.blockIndex];
    return (b.posTopEm ?? 0) < 0 || (b.posTop ?? 1) <= 0;
  }

  void flush({bool carryTitleOverlays = true}) {
    floatActive = false;
    if (flowEmpty()) {
      // Only overlays pending: they belong to the next flow
      // block's page, never a page of their own (final flush
      // of an overlay-only chapter excepted).
      if (carryTitleOverlays || fragments.isEmpty) return;
    }
    // Title pills ride with their box's FIRST slice (1.0.34):
    // a pill whose frame starts on the next page must not be
    // stranded at this page's bottom (药丸出现在页底/续片).
    var carried = <PageFragment>[];
    if (carryTitleOverlays) {
      while (fragments.isNotEmpty && isTitleOverlay(fragments.last)) {
        carried.insert(0, fragments.removeLast());
      }
      if (flowEmpty()) {
        fragments = carried;
        return;
      }
    }
    final isFirst = contentPages == 0;
    contentPages++;
    pages.add(
      ReaderPage(
        fragments: List.unmodifiable(fragments),
        chapterTitle: isFirst && showTitle ? chapterTitle!.trim() : null,
        chapterTitleHeight: isFirst && showTitle ? titleHeight : 0,
      ),
    );
    fragments = carried;
    used = 0;
  }

  /// Ends the active float before a block that cannot wrap beside
  /// it: flow resumes below the image (CSS `clear` semantics). The
  /// float fragment is zero-height in flow, so a spacer fragment
  /// restores the painted column height to `used`; without it the
  /// next block would paint over the image.
  void clearFloat() {
    if (!floatActive) return;
    floatActive = false;
    if (used < floatBottom) {
      final floatFragment = fragments.lastWhere(
        (f) =>
            f.layout == FragmentLayout.floatImage ||
            f.layout == FragmentLayout.floatText,
        orElse: () => fragments.last,
      );
      fragments.add(
        PageFragment(
          blockIndex: floatFragment.blockIndex,
          type: BlockType.divider,
          start: 0,
          end: 0,
          leadingGap: 0,
          trailingGap: 0,
          // Spacer lands flow back on the baseline grid
          // (1.0.34): the float's fractional bottom must not
          // shift every following line off-grid.
          height: styles.gridCeil(floatBottom) - used,
          layout: FragmentLayout.spacer,
        ),
      );
      used = styles.gridCeil(floatBottom);
    }
  }

  bool sameBox(ContentBlock a, ContentBlock b) {
    final signature = styles.boxSignature(a);
    return signature != null && signature == styles.boxSignature(b);
  }

  bool nextContinuesBox(int blockIndex, ContentBlock block) {
    // Old-book fallback (1.0.33): with no boxGroupId, a title
    // overlay (absolute, top <= 0 — the pill straddling the
    // next frame's top border) between two same-signature flow
    // blocks marks a NEW source box: the box ends here even
    // though every style value matches the next box. With
    // group ids the signature already differs and this never
    // fires.
    var crossedTitleOverlay = false;
    for (var i = blockIndex + 1; i < blocks.length; i++) {
      final next = blocks[i];
      if (ReaderStyles.isOverlayPositionBlock(next)) {
        if ((next.posTopEm ?? 0) < 0 || (next.posTop ?? 1) <= 0) {
          crossedTitleOverlay = true;
        }
        continue;
      }
      if (!sameBox(block, next)) return false;
      if (crossedTitleOverlay &&
          block.boxGroupId == null &&
          next.boxGroupId == null) {
        return false;
      }
      return true;
    }
    return false;
  }

  /// Whether a fragment starting [block] on the current page carries the
  /// box's top padding. No when the previous flow fragment is the
  /// same merged box continuing — UNLESS the background band
  /// changes (1.0.31): a solid title strip inside the frame is
  /// its own band and needs its top padding, or its glyphs sit
  /// flush on the band edge and clip (blue title bar). Overlay
  /// fragments between flow fragments do not reset the judgement.
  bool boxTopFor(int blockIndex, ContentBlock block) {
    if (!styles.hasBox(block)) return false;
    // Old-book fallback (1.0.33), mirror of nextContinuesBox:
    // crossing a title overlay while scanning back to the
    // previous flow fragment means this fragment starts a new
    // source box (its top border + padding-top return, and
    // the pill anchors to the real frame top).
    var crossedTitleOverlay = false;
    for (var i = fragments.length - 1; i >= 0; i--) {
      final previous = fragments[i];
      if (previous.isOverlay) {
        if (previous.blockIndex >= 0 && previous.blockIndex < blocks.length) {
          final overlayBlock = blocks[previous.blockIndex];
          if ((overlayBlock.posTopEm ?? 0) < 0 ||
              (overlayBlock.posTop ?? 1) <= 0) {
            crossedTitleOverlay = true;
          }
        }
        continue;
      }
      if (previous.blockIndex == blockIndex) return false;
      if (previous.blockIndex < 0 || previous.blockIndex >= blocks.length) {
        return true;
      }
      final previousBlock = blocks[previous.blockIndex];
      if (!sameBox(previousBlock, block)) return true;
      if (crossedTitleOverlay &&
          previousBlock.boxGroupId == null &&
          block.boxGroupId == null) {
        return true;
      }
      return previousBlock.backgroundArgb != block.backgroundArgb ||
          previousBlock.backgroundAssetId != block.backgroundAssetId;
    }
    return true;
  }

  /// Bottom padding for a fragment ending [block]: the box's
  /// bottom pad when the frame ends here, and also when the
  /// next block continues the frame but starts a different
  /// background band (1.0.31, mirror of [boxTopFor] — the
  /// title strip's bottom padding belongs inside the strip).
  double boxBottomPadFor(int blockIndex, ContentBlock block) {
    if (!styles.hasBox(block)) return 0;
    if (!nextContinuesBox(blockIndex, block)) {
      return styles.boxPaddingBottom(block);
    }
    final next = blocks[blockIndex + 1];
    return next.backgroundArgb != block.backgroundArgb ||
            next.backgroundAssetId != block.backgroundAssetId
        ? styles.boxPaddingBottom(block)
        : 0.0;
  }

  // Keep-together groups (1.0.34): break-inside:avoid containers
  // (chat bubbles) plus, for books stored before the flag
  // existed, the avatar+name+bubble shape. A group that fits a
  // page is never split across pages; a group taller than a
  // page splits normally (long bubble text stays reachable).
  final keepGroupEnd = <int, int>{};
  {
    var i = 0;
    while (i < blocks.length) {
      final id = blocks[i].keepTogetherGroupId;
      if (id != null) {
        var j = i + 1;
        while (j < blocks.length && blocks[j].keepTogetherGroupId == id) {
          j++;
        }
        if (j - i > 1) keepGroupEnd[i] = j;
        i = j;
        continue;
      }
      bool smallImage(ContentBlock b) =>
          b.type == BlockType.image &&
          (b.widthFraction ?? 1) <= 0.2 &&
          b.positionMode == null;
      bool nameLine(ContentBlock b) =>
          b.type == BlockType.paragraph &&
          !b.isTable &&
          b.backgroundArgb == null &&
          (b.fontScale ?? 1) <= 0.7 &&
          b.text.trim().isNotEmpty &&
          b.text.trim().length <= 30;
      bool bubble(ContentBlock b) =>
          b.type == BlockType.paragraph &&
          !b.isTable &&
          b.backgroundArgb != null &&
          b.borderColorArgb == null &&
          b.positionMode == null;
      if (smallImage(blocks[i]) || nameLine(blocks[i])) {
        var j = i;
        while (j < blocks.length &&
            j - i < 3 &&
            (smallImage(blocks[j]) || nameLine(blocks[j]))) {
          j++;
        }
        if (j > i && j < blocks.length && bubble(blocks[j])) {
          var end = j + 1;
          // Inline emoji image inside the bubble rides along.
          if (end < blocks.length &&
              blocks[end].type == BlockType.image &&
              blocks[end].backgroundArgb == blocks[j].backgroundArgb) {
            end++;
          }
          keepGroupEnd[i] = end;
          i = end;
          continue;
        }
      }
      i++;
    }
  }

  double measureBlockHeight(int i, double width) {
    final b = blocks[i];
    if (ReaderStyles.isOverlayPositionBlock(b)) return 0;
    if (b.type == BlockType.image) {
      if (b.assetId == null && b.svgText == null) return 0;
      return styles.imageHeightFor(b, width, safeHeight) +
          styles.captionHeightFor(b, width);
    }
    if (b.isTable) {
      return styles
          .tableLayoutForPage(b, styles.contentWidthFor(b, width), safeHeight)
          .paintedHeight;
    }
    if (b.text.trim().isEmpty) return 0;
    final h = _measureSpan(
      styles.buildSpan(b, 0, b.text.length),
      styles.contentWidthFor(b, width),
      align: styles.alignFor(b),
      direction: styles.directionFor(b),
    );
    var total = styles.isGridFlowText(b) ? styles.gridCeil(h) : h;
    if (styles.hasBox(b)) total += styles.boxGeometry(b).padding.vertical;
    return total;
  }

  double measureKeepGroup(int start, int end, [double? width]) {
    var total = 0.0;
    for (var i = start; i < end; i++) {
      if (ReaderStyles.isOverlayPositionBlock(blocks[i])) continue;
      if (i > start) total += styles.gapBetween(blocks[i - 1], blocks[i]);
      total += measureBlockHeight(i, width ?? safeWidth);
    }
    return total;
  }

  // Flex groups: consecutive blocks sharing a flex group id, split
  // into items by itemIndex. Column groups distribute extra height
  // as spacers; row groups are laid out as one unit.
  final flexGroupEnd = <int, int>{};
  {
    var i = 0;
    while (i < blocks.length) {
      final flex = blocks[i].flex;
      if (flex == null) {
        i++;
        continue;
      }
      var j = i + 1;
      while (j < blocks.length && blocks[j].flex?.groupId == flex.groupId) {
        j++;
      }
      if (j - i > 1) flexGroupEnd[i] = j;
      i = j;
    }
  }
  final flexSpacerBefore = <int, double>{};

  List<(int, int)> flexItems(int start, int end) {
    final items = <(int, int)>[];
    var i = start;
    while (i < end) {
      final itemIndex = blocks[i].flex!.itemIndex;
      var j = i + 1;
      while (j < end && blocks[j].flex!.itemIndex == itemIndex) {
        j++;
      }
      items.add((i, j));
      i = j;
    }
    return items;
  }

  var partialYielded = 0;
  for (var blockIndex = 0; blockIndex < blocks.length; blockIndex++) {
    // Slice boundary (1.0.16): chunked pagination may yield here.
    // 1.0.19: when finished pages exist, also yield them as a
    // provisional snapshot so a cold open / chapter switch can
    // show the first screen while the rest measures. Provisional
    // pages are already final-shaped (baseline grid, 1.0.32:
    // no end-of-chapter justification pass exists any more).
    if (pages.length > partialYielded) {
      partialYielded = pages.length;
      yield (pages: List.of(pages), isFinal: false);
    } else {
      yield null;
    }
    final block = blocks[blockIndex];
    // A CSS page background is painted by `_ReaderPageView` behind the page.
    // It is not a foreground plate: turning it into a fixedPage fragment both
    // painted the artwork twice (background + plate) and pushed the chapter's
    // real text onto an extra page. Skip it before the fixedPage branch so it
    // can never consume space or form a page of its own.
    if (block.type == BlockType.image && block.imageRole == 'background') {
      continue;
    }
    if (block.type == BlockType.image && block.imageRole == 'volumeCover') {
      continue;
    }
    // 页眉装饰图（batch111 pageBg）：画在第一页标题区背后，
    // 不占正文流高度。
    if (block.type == BlockType.image && block.imageRole == 'pageHeader') {
      continue;
    }
    if (block.pageBreakBefore && !flowEmpty()) flush();
    // CSS clear (source `<div class="clear">`, folded by the EPUB
    // importer onto this block): end the active float before laying out
    // the next member's name/avatar. `clear:left/right` only affects a
    // float on that side; our layout keeps at most one active float.
    final clear = block.cssClear;
    if (clear != null && (clear == 'both' || clear == floatSideActive)) {
      clearFloat();
    }
    final keepEnd = keepGroupEnd[blockIndex];
    if (keepEnd != null && !flowEmpty()) {
      final groupHeight = measureKeepGroup(blockIndex, keepEnd);
      final gap = styles.leadingGapFor(
        block,
        previous: blockIndex > 0 ? blocks[blockIndex - 1] : null,
      );
      if (groupHeight <= safeHeight + 0.5 &&
          used + gap + groupHeight > safeHeight + 0.5) {
        flush();
      }
    }
    // --- Flex groups -------------------------------------------------------
    final flexEnd = flexGroupEnd[blockIndex];
    if (flexEnd != null) {
      final spec = block.flex!;
      final items = flexItems(blockIndex, flexEnd);
      final gapPx = spec.gapEm * styles.settings.fontSize;
      if (spec.direction == 'column') {
        // Distribute the container's extra height (declared height,
        // or the rest of the page for a page-filling title layout)
        // between items per justify-content, as spacer fragments.
        final contentHeight = measureKeepGroup(blockIndex, flexEnd);
        final declared = spec.heightFraction != null
            ? spec.heightFraction! * safeHeight
            : spec.heightEm != null
            ? spec.heightEm! * styles.settings.fontSize
            : null;
        final container =
            declared ??
            (spec.justify != 'flex-start' && flowEmpty()
                ? safeHeight
                : contentHeight);
        if (declared != null &&
            declared <= safeHeight + 0.5 &&
            !flowEmpty() &&
            used + declared > safeHeight + 0.5) {
          flush();
        }
        final extra = container - contentHeight - gapPx * (items.length - 1);
        var leading = 0.0;
        var between = gapPx;
        if (extra > 0 && items.length > 1) {
          switch (spec.justify) {
            case 'center':
              leading = extra / 2;
            case 'flex-end':
              leading = extra;
            case 'space-between':
              between += extra / (items.length - 1);
            case 'space-around':
              leading = extra / items.length / 2;
              between += extra / items.length;
            case 'space-evenly':
              leading = extra / (items.length + 1);
              between += extra / (items.length + 1);
          }
        } else if (extra > 0 && items.length == 1) {
          if (spec.justify == 'center') leading = extra / 2;
          if (spec.justify == 'flex-end') leading = extra;
        }
        if (leading > 0) flexSpacerBefore[blockIndex] = leading;
        for (var k = 1; k < items.length; k++) {
          if (between > 0) flexSpacerBefore[items[k].$1] = between;
        }
      } else {
        // Row: items side by side as one unit. Widths from
        // flex-basis/width, else flex-grow shares, else equal shares;
        // leftover distributed per justify-content.
        final gapTotal = gapPx * (items.length - 1);
        final widths = List<double>.filled(items.length, 0);
        var fixed = 0.0;
        var growTotal = 0.0;
        for (var k = 0; k < items.length; k++) {
          final f = blocks[items[k].$1].flex!;
          final basis = f.basisFraction ?? blocks[items[k].$1].widthFraction;
          if (basis != null && basis > 0) {
            widths[k] = basis.clamp(0.05, 1.0) * safeWidth;
            fixed += widths[k];
          } else {
            growTotal += f.grow > 0 ? f.grow : 1;
          }
        }
        final free = math.max(0.0, safeWidth - gapTotal - fixed);
        for (var k = 0; k < items.length; k++) {
          if (widths[k] == 0) {
            final f = blocks[items[k].$1].flex!;
            final share = growTotal > 0
                ? (f.grow > 0 ? f.grow : 1) / growTotal
                : 1 / items.length;
            widths[k] = free * share;
          }
        }
        final usedWidth = widths.fold(0.0, (a, b) => a + b) + gapTotal;
        final leftover = math.max(0.0, safeWidth - usedWidth);
        var left = 0.0;
        var between = gapPx;
        if (leftover > 0 && items.length > 1) {
          switch (spec.justify) {
            case 'center':
              left = leftover / 2;
            case 'flex-end':
              left = leftover;
            case 'space-between':
              between += leftover / (items.length - 1);
            case 'space-around':
              left = leftover / items.length / 2;
              between += leftover / items.length;
            case 'space-evenly':
              left = leftover / (items.length + 1);
              between += leftover / (items.length + 1);
          }
        } else if (leftover > 0) {
          if (spec.justify == 'center') left = leftover / 2;
          if (spec.justify == 'flex-end') left = leftover;
        }
        final itemHeights = [
          for (var k = 0; k < items.length; k++)
            measureKeepGroup(items[k].$1, items[k].$2, widths[k]),
        ];
        final rowHeight = itemHeights.fold(0.0, math.max);
        final leadGap = flowEmpty()
            ? 0.0
            : styles.gapBetween(blocks[blockIndex - 1], block);
        if (!flowEmpty() && used + leadGap + rowHeight > safeHeight + 0.5) {
          flush();
        }
        final gap = flowEmpty() ? 0.0 : leadGap;
        var cursor = left;
        final emitted = <PageFragment>[];
        for (var k = 0; k < items.length; k++) {
          final align = blocks[items[k].$1].flex!.align;
          final topOffset = switch (align) {
            'center' => (rowHeight - itemHeights[k]) / 2,
            'flex-end' => rowHeight - itemHeights[k],
            _ => 0.0,
          };
          var itemY = 0.0;
          for (var i = items[k].$1; i < items[k].$2; i++) {
            final h = measureBlockHeight(i, widths[k]);
            emitted.add(
              PageFragment(
                type: blocks[i].type,
                blockIndex: i,
                start: 0,
                end: blocks[i].text.length,
                height: h,
                leadingGap: emitted.isEmpty ? gap : 0,
                trailingGap: -h,
                flexLeft: cursor / safeWidth,
                flexWidth: widths[k] / safeWidth,
                flexTopOffset: topOffset + itemY,
              ),
            );
            itemY += h;
            if (i + 1 < items[k].$2) {
              itemY += styles.gapBetween(blocks[i], blocks[i + 1]);
            }
          }
          cursor += widths[k] + between;
        }
        if (emitted.isNotEmpty) {
          final last = emitted.last;
          emitted[emitted.length - 1] = last.copyWith(
            trailingGap: rowHeight - last.height,
          );
          fragments.addAll(emitted);
          used += gap + rowHeight;
        }
        blockIndex = flexEnd - 1;
        continue;
      }
    }
    final flexSpacer = flexSpacerBefore[blockIndex];
    if (flexSpacer != null && flexSpacer > 0) {
      fragments.add(
        PageFragment(
          type: block.type,
          blockIndex: blockIndex,
          start: 0,
          end: 0,
          height: flexSpacer,
          leadingGap: 0,
          trailingGap: 0,
          layout: FragmentLayout.spacer,
        ),
      );
      used += flexSpacer;
    }

    // --- EPUB layout blocks (1.0.21) ---------------------------------------
    // Priority when several hints stack on one block: fixedPage image
    // > absolute/fixed overlay > float image > vertical > columns.
    // `position:relative` stays in flow (the painter translates it);
    // it needs no pagination branch.
    // Absolute box-title pill (1.0.31, original EPUB CSS:
    // div.cha{border:3px double;padding-top:5%} with
    // #cha_name{position:absolute;top:-13px;left:8%;
    // background:#346C9C;padding:3px 6px;line-height:100%}):
    // a small pill straddling the frame's top border, NOT a
    // full-width flow strip. The 1.0.30 demote-to-flow turned
    // it into a blue bar clipping glyphs. Keep it overlay;
    // the renderer anchors it to its DOM flow position.
    final isOverlayPosition =
        block.positionMode == 'absolute' || block.positionMode == 'fixed';

    // Fixed-layout page image: contain-scaled, alone on its page.
    // A publisher-declared small width (title-page logo at 50%)
    // means the image was never meant to own the page, whatever
    // fixedPage stamp the importer gave the chapter; it flows at
    // its declared fraction instead of being cover-cropped huge.
    if (block.type == BlockType.image &&
        block.fixedPage &&
        (block.widthFraction == null || block.widthFraction! >= 0.85) &&
        chapterTextChars <= 80) {
      if (block.assetId == null && block.svgText == null) continue;
      if (!flowEmpty()) flush();
      // On a chapter's first page the reserved title keeps its space
      // and the image contain-fits the rest of the page; on any other
      // page it owns the full content height.
      final height = math.max(40.0, safeHeight - used);
      fragments.add(
        PageFragment(
          blockIndex: blockIndex,
          type: block.type,
          start: 0,
          end: 0,
          leadingGap: 0,
          trailingGap: 0,
          height: height,
          layout: FragmentLayout.fixedPage,
          visualHeight: height,
          visualWidthFraction: 1,
        ),
      );
      used += height;
      flush();
      continue;
    }

    // position:absolute/fixed: out of flow, zero height, painted as
    // an overlay on the current page at the pos* fractions. It does
    // not clear an active float and never forces a page break; if it
    // is the chapter's only content it still forms its page.
    if (isOverlayPosition &&
        block.type != BlockType.divider &&
        (block.type == BlockType.image
            ? (block.assetId != null || block.svgText != null)
            : block.text.trim().isNotEmpty)) {
      var widthFraction =
          (block.posLeft != null && block.posRight != null
                  ? 1 - block.posLeft! - block.posRight!
                  : block.widthFraction ??
                        (block.type == BlockType.image ? 0.42 : 0.62))
              .clamp(0.1, 1.0);
      if (block.type != BlockType.image &&
          !block.isTable &&
          block.widthFraction == null &&
          !(block.posLeft != null && block.posRight != null)) {
        // CSS `width:auto` on an absolute box is shrink-to-fit
        // (1.0.32): measure the glyphs themselves and add the
        // box's own horizontal insets. The old per-glyph estimate
        // (glyphs x scale clamped >=0.5 x 1.05em, padding ignored)
        // both wrapped #cha_name into two lines (content width
        // left after padding < glyph width) and stretched
        // .cha_eng (0.4em Latin) to half the page, overflowing
        // its left:60% anchor. Shrink-to-fit is capped by the
        // space remaining from the declared left/right offset,
        // exactly like the containing block caps it in CSS;
        // longer text wraps inside that cap.
        final available = block.posLeft != null
            ? safeWidth * (1 - block.posLeft!)
            : block.posRight != null
            ? safeWidth * (1 - block.posRight!)
            : safeWidth;
        final geo = styles.boxGeometry(block);
        final insets =
            geo.padding.horizontal + geo.marginLeft + geo.marginRight;
        final glyphs = block.text.trim().length;
        final intrinsic = glyphs > 0 && glyphs <= 160
            ? _measureSpanWidth(
                styles.buildSpan(block, 0, block.text.length),
                align: styles.alignFor(block),
                direction: styles.directionFor(block),
              )
            : double.infinity;
        final fitted = math.min(intrinsic + insets + 1, available);
        widthFraction = (fitted / safeWidth).clamp(0.05, 1.0);
      }
      final visualWidth = safeWidth * widthFraction;
      final double visualHeight;
      if (block.type == BlockType.image) {
        final captionHeight = styles.captionHeightFor(block, visualWidth);
        final aspect = block.aspectRatio;
        final imageHeight = aspect != null && aspect > 0
            ? visualWidth / aspect
            : visualWidth * (block.isSvg ? 0.75 : 0.86);
        visualHeight = math.min(imageHeight + captionHeight, safeHeight * 0.95);
      } else if (block.isTable) {
        visualHeight = math.min(
          styles.tableLayout(block, visualWidth).totalHeight,
          safeHeight * 0.95,
        );
      } else {
        visualHeight = math.min(
          _measureSpan(
            styles.buildSpan(block, 0, block.text.length),
            styles.contentWidthFor(block, visualWidth),
            align: styles.alignFor(block),
            direction: styles.directionFor(block),
          ),
          safeHeight * 0.95,
        );
      }
      // Boxed overlay: visual height includes the vertical
      // insets so the frame never paints over glyphs/image
      // (acceptance B1, 1.0.29).
      final overlayPads = styles.hasBox(block)
          ? styles.boxGeometry(block).padding.vertical
          : 0.0;
      fragments.add(
        PageFragment(
          blockIndex: blockIndex,
          type: block.type,
          start: 0,
          end: block.type == BlockType.image ? 0 : block.text.length,
          leadingGap: 0,
          trailingGap: 0,
          height: 0,
          layout: FragmentLayout.overlay,
          visualHeight: visualHeight + overlayPads,
          visualWidthFraction: widthFraction,
          posTop: block.posTop,
          posLeft: block.posLeft,
          posRight: block.posRight,
          posBottom: block.posBottom,
          posTopEm: block.posTopEm,
          posBottomEm: block.posBottomEm,
        ),
      );
      continue;
    }

    // Floated image: zero flow height; following wrap-eligible text
    // is measured narrow beside it until the float's bottom.
    // Degrade to the ordinary in-flow image below when the float is
    // too wide to leave a readable column (>= ~6em and >= 30% of the
    // page), when its caption is page-sized, or when image+caption
    // cannot fit one page beside text.
    if (block.type == BlockType.image &&
        (block.floatSide == 'left' || block.floatSide == 'right') &&
        block.imageRole != 'background' &&
        (block.assetId != null || block.svgText != null)) {
      final floatWidth = styles.imageWidthFor(block, safeWidth);
      final reserve = floatWidth + styles.floatGutter;
      final narrowWidth = safeWidth - reserve;
      final captionHeight = styles.captionHeightFor(block, floatWidth);
      final imageHeight = styles.imageHeightFor(block, safeWidth, safeHeight);
      final totalHeight = imageHeight + captionHeight;
      final canFloat =
          floatWidth <= safeWidth * 0.62 &&
          narrowWidth >=
              math.max(styles.settings.fontSize * 6, safeWidth * 0.3) &&
          captionHeight <= safeHeight * 0.35 &&
          totalHeight <= safeHeight + 0.5;
      if (canFloat) {
        clearFloat();
        var gap = flowEmpty()
            ? 0.0
            : styles.leadingGapFor(
                block,
                previous: blockIndex > 0 ? blocks[blockIndex - 1] : null,
              );
        if (!flowEmpty() && used + gap + totalHeight > safeHeight + 0.5) {
          flush();
          gap = 0;
        }
        fragments.add(
          PageFragment(
            blockIndex: blockIndex,
            type: block.type,
            start: 0,
            end: 0,
            leadingGap: gap,
            trailingGap: 0,
            height: 0,
            layout: FragmentLayout.floatImage,
            visualHeight: totalHeight,
            visualWidthFraction: floatWidth / safeWidth,
            floatSide: block.floatSide,
          ),
        );
        used += gap;
        floatActive = true;
        floatSideActive = block.floatSide!;
        floatReserve = reserve;
        floatBottom = used + totalHeight;
        continue;
      }
      // else: fall through to the in-flow image path.
    }

    // --- Image (raster or SVG, inline) -------------------------------------
    if (block.type == BlockType.image) {
      clearFloat();
      if (block.assetId == null && block.svgText == null) continue;
      final captionHeight = styles.captionHeightFor(block, safeWidth);
      var imageHeight = styles.imageHeightFor(block, safeWidth, safeHeight);
      if (imageHeight + captionHeight > safeHeight &&
          captionHeight <= safeHeight - 40) {
        imageHeight = math.max(40.0, safeHeight - captionHeight);
      }
      // Boxed image: vertical insets are part of the fragment
      // height (acceptance B1) so the frame rect is reserved in
      // pagination, not painted over neighbours/clipped.
      final imagePads = styles.hasBox(block)
          ? styles.boxGeometry(block).padding
          : EdgeInsets.zero;
      final totalHeight = imageHeight + captionHeight + imagePads.vertical;
      if (totalHeight > safeHeight + 0.5) {
        // Caption alone nearly fills/exceeds a page (1.0.5): slice the
        // image+caption column across pages instead of clipping the
        // caption tail. The painter translates by sliceOffset.
        if (!flowEmpty()) flush();
        var sliceOffset = 0.0;
        while (sliceOffset < totalHeight - 0.5) {
          yield null; // slice boundary: one image slice per step
          final sliceHeight = math.min(safeHeight, totalHeight - sliceOffset);
          fragments.add(
            PageFragment(
              blockIndex: blockIndex,
              type: block.type,
              start: 0,
              end: 0,
              leadingGap: 0,
              trailingGap: 0,
              height: sliceHeight,
              boxTop: styles.hasBox(block) && sliceOffset == 0,
              boxBottom:
                  styles.hasBox(block) &&
                  sliceOffset + sliceHeight >= totalHeight - 0.5,
              sliceOffset: sliceOffset,
              sliceContentHeight: totalHeight,
            ),
          );
          used += sliceHeight;
          sliceOffset += sliceHeight;
          flush();
        }
        continue;
      }
      final gap = flowEmpty()
          ? 0.0
          : styles.leadingGapFor(
              block,
              previous: blockIndex > 0 ? blocks[blockIndex - 1] : null,
            );
      final trailing = styles.trailingGapFor(
        block,
        next: blockIndex + 1 < blocks.length ? blocks[blockIndex + 1] : null,
      );
      if (!flowEmpty() && used + gap + totalHeight > safeHeight + 0.5) {
        flush();
      }
      final initialGap = flowEmpty() ? 0.0 : gap;
      final canTrail =
          used + initialGap + totalHeight + trailing <= safeHeight + 0.5;
      fragments.add(
        PageFragment(
          blockIndex: blockIndex,
          type: block.type,
          start: 0,
          end: 0,
          leadingGap: initialGap,
          trailingGap: canTrail ? trailing : 0,
          height: totalHeight,
          boxTop: styles.hasBox(block),
          boxBottom: styles.hasBox(block),
        ),
      );
      used += initialGap + totalHeight + (canTrail ? trailing : 0);
      if (!canTrail) flush();
      continue;
    }

    // --- Divider / hr --------------------------------------------------------
    if (block.type == BlockType.divider) {
      clearFloat();
      final dividerPads = styles.hasBox(block)
          ? styles.boxGeometry(block).padding.vertical
          : 0.0;
      // Baseline grid (1.0.32): a plain divider occupies whole
      // grid lines; boxed dividers keep book geometry.
      final height = styles.hasBox(block)
          ? styles.settings.fontSize * 1.5 + dividerPads
          : styles.gridCeil(styles.settings.fontSize * 1.5);
      var gap = flowEmpty()
          ? 0.0
          : styles.leadingGapFor(
              block,
              previous: blockIndex > 0 ? blocks[blockIndex - 1] : null,
            );
      if (!flowEmpty() &&
          used + gap + height > safeHeight + 0.5 &&
          used + height <= safeHeight + 0.5) {
        gap = math.max(0.0, safeHeight - used - height);
      }
      final trailing = styles.trailingGapFor(
        block,
        next: blockIndex + 1 < blocks.length ? blocks[blockIndex + 1] : null,
      );
      if (!flowEmpty() && used + gap + height > safeHeight + 0.5) {
        flush();
      }
      final initialGap = flowEmpty() ? 0.0 : gap;
      final canTrail =
          used + initialGap + height + trailing <= safeHeight + 0.5;
      fragments.add(
        PageFragment(
          blockIndex: blockIndex,
          type: block.type,
          start: 0,
          end: 0,
          leadingGap: initialGap,
          trailingGap: canTrail ? trailing : 0,
          height: height,
          boxTop: styles.hasBox(block),
          boxBottom: styles.hasBox(block),
        ),
      );
      used += initialGap + height + (canTrail ? trailing : 0);
      if (!canTrail) flush();
      continue;
    }

    // --- Table -----------------------------------------------------------------
    if (block.isTable) {
      clearFloat();
      final contentWidth = styles.contentWidthFor(block, safeWidth);
      // Whole table on one page (1.0.35): if the table can fit a
      // page at all (small type allowed, ~6dp floor), it is an
      // atomic block — pushed whole to the next page rather than
      // split, never horizontally scrolled. Only a table that
      // cannot fit even compressed degrades to the split path.
      var wholeBoxTop = boxTopFor(blockIndex, block);
      final wholeTopPad = wholeBoxTop ? styles.boxPaddingTop(block) : 0.0;
      final wholeBottomPad = boxBottomPadFor(blockIndex, block);
      var wholeLayout = styles.tableLayoutForPage(
        block,
        contentWidth,
        safeHeight - wholeTopPad - wholeBottomPad,
      );
      if (wholeLayout.wholeOnPage) {
        var leading = flowEmpty()
            ? 0.0
            : styles.leadingGapFor(
                block,
                previous: blockIndex > 0 ? blocks[blockIndex - 1] : null,
              );
        var topPad = wholeTopPad;
        var bottomPad = wholeBottomPad;
        var fragmentHeight = topPad + wholeLayout.paintedHeight + bottomPad;
        if (!flowEmpty() &&
            used + leading + fragmentHeight > safeHeight + 0.5) {
          flush();
          leading = 0;
          wholeBoxTop = boxTopFor(blockIndex, block);
          topPad = wholeBoxTop ? styles.boxPaddingTop(block) : 0.0;
          bottomPad = boxBottomPadFor(blockIndex, block);
          fragmentHeight = topPad + wholeLayout.paintedHeight + bottomPad;
        }
        // First page under a reserved chapter title: flow is
        // empty but `used` holds the title, and flush() cannot
        // emit a title-only page. Re-solve against the space
        // actually left under the title (more compression);
        // if even that cannot fit, fall through to splitting.
        if (flowEmpty() && used + fragmentHeight > safeHeight + 0.5) {
          final underTitle = styles.tableLayoutForPage(
            block,
            contentWidth,
            safeHeight - used - topPad - bottomPad,
          );
          if (underTitle.wholeOnPage) {
            wholeLayout = underTitle;
            fragmentHeight = topPad + wholeLayout.paintedHeight + bottomPad;
          }
        }
        if (used + leading + fragmentHeight <= safeHeight + 0.5) {
          final trailing = styles.trailingGapFor(
            block,
            next: blockIndex + 1 < blocks.length
                ? blocks[blockIndex + 1]
                : null,
          );
          final canTrail =
              used + leading + fragmentHeight + trailing <= safeHeight + 0.5;
          fragments.add(
            PageFragment(
              blockIndex: blockIndex,
              type: block.type,
              start: 0,
              end: block.text.length,
              leadingGap: leading,
              trailingGap: canTrail ? trailing : 0,
              height: fragmentHeight,
              boxTop: wholeBoxTop,
              boxBottom: bottomPad > 0,
              tableRowStart: 0,
              tableRowEnd: block.tableRows.length,
              entireTable: true,
              tableFontShrink: wholeLayout.fontShrink,
              tableFitScale: wholeLayout.fitScale,
              tableCanvasWidth: wholeLayout.layoutWidth,
            ),
          );
          used += leading + fragmentHeight + (canTrail ? trailing : 0);
          if (!canTrail) flush();
          continue;
        }
        // Defensive: geometry said whole but placement cannot
        // honour it (title reserve) — split below, never clip.
      }
      final layout = styles.tableLayout(block, contentWidth);
      final rowOffsets = <int>[0];
      for (final row in block.tableRows) {
        final rowTextLength =
            row.cells.fold<int>(0, (sum, c) => sum + c.text.length) +
            math.max<int>(0, row.cells.length - 1);
        rowOffsets.add(rowOffsets.last + rowTextLength + 1);
      }
      var rowStart = 0;
      var rowSliceOffset = 0.0;
      while (rowStart < block.tableRows.length) {
        yield null; // slice boundary: one table page per step
        final leading = rowStart == 0 && !flowEmpty()
            ? styles.leadingGapFor(
                block,
                previous: blockIndex > 0 ? blocks[blockIndex - 1] : null,
              )
            : 0.0;
        final boxTop = boxTopFor(blockIndex, block);
        final topPad = boxTop ? styles.boxPaddingTop(block) : 0.0;
        final headerRepeat = rowStart > 0 ? layout.headerHeight : 0.0;
        final available = safeHeight - used - leading - topPad - headerRepeat;
        var rowsFit = 0;
        var rowsHeight = 0.0;
        while (rowStart + rowsFit < block.tableRows.length &&
            rowsHeight + layout.rowHeights[rowStart + rowsFit] <=
                available + 0.5) {
          rowsHeight += layout.rowHeights[rowStart + rowsFit];
          rowsFit++;
        }
        // Rowspan groups are not cut (1.0.34): if a span crosses
        // the page cut and the whole group fits a page, the
        // group moves to the next page instead of splitting
        // its merged relationship. Groups taller than a page
        // still split (painter redraws the span continuation).
        if (rowsFit > 0 && rowSliceOffset == 0) {
          var cut = rowStart + rowsFit;
          for (var r = rowStart; r < cut; r++) {
            for (final cell in block.tableRows[r].cells) {
              if (cell.rowSpan > 1 && r + cell.rowSpan > cut) {
                final groupHeight = layout.rowsHeight(r, cell.rowSpan);
                if (r > rowStart && groupHeight <= safeHeight + 0.5) {
                  cut = r;
                }
              }
            }
          }
          if (cut < rowStart + rowsFit) {
            rowsFit = cut - rowStart;
            rowsHeight = layout.rowsHeight(rowStart, rowsFit);
          }
        }
        if (rowsFit == 0 || rowSliceOffset > 0) {
          if (!flowEmpty() && rowSliceOffset == 0) {
            flush();
            continue;
          }
          // A single row taller than the page (1.0.5): slice it across
          // pages (painter translates by sliceOffset) so the whole row
          // is reachable, instead of clipping it on one page.
          final rowHeight = layout.rowHeights[rowStart];
          // A repeated header that itself eats most of the page cannot
          // repeat on every slice; drop the repeat for sliced rows.
          final effectiveHeaderRepeat = headerRepeat > safeHeight * 0.5
              ? 0.0
              : headerRepeat;
          final sliceAvailable =
              safeHeight - used - leading - topPad - effectiveHeaderRepeat;
          // Slice on the dominant cell's line grid (1.0.33):
          // the first cut sits at topPad + k whole lines, later
          // cuts at k whole lines, so no cut lands inside a
          // glyph line (the old arbitrary-height slice cropped
          // half-glyphs at both page edges). Slack stays at the
          // page bottom, same principle as the baseline grid.
          // The final slice takes the exact remainder.
          final sliceUnit = rowStart < layout.rowSliceUnits.length
              ? layout.rowSliceUnits[rowStart]
              : 0.0;
          final slicePad = rowStart < layout.rowSlicePads.length
              ? layout.rowSlicePads[rowStart]
              : 0.0;
          final remainingRow = rowHeight - rowSliceOffset;
          double sliceHeight;
          if (remainingRow <= sliceAvailable + 0.5) {
            sliceHeight = remainingRow;
          } else if (sliceUnit > 0) {
            final firstPad = rowSliceOffset == 0 ? slicePad : 0.0;
            final wholeLines = ((sliceAvailable - firstPad) / sliceUnit)
                .floor();
            sliceHeight = firstPad + wholeLines * sliceUnit;
            if (sliceHeight < sliceUnit) {
              if (!flowEmpty()) {
                flush();
                continue;
              }
              sliceHeight = math.min(remainingRow, firstPad + sliceUnit);
            }
          } else {
            sliceHeight = math.min(
              math.max(40.0, sliceAvailable),
              remainingRow,
            );
          }
          final sliceFragmentHeight =
              topPad + effectiveHeaderRepeat + sliceHeight;
          fragments.add(
            PageFragment(
              blockIndex: blockIndex,
              type: block.type,
              start: rowOffsets[rowStart],
              end: math.min(block.text.length, rowOffsets[rowStart + 1] - 1),
              leadingGap: leading,
              trailingGap: 0,
              height: sliceFragmentHeight,
              boxTop: boxTop,
              tableRowStart: rowStart,
              tableRowEnd: rowStart + 1,
              sliceOffset: rowSliceOffset,
              sliceContentHeight: effectiveHeaderRepeat + rowHeight,
            ),
          );
          used += leading + sliceFragmentHeight;
          rowSliceOffset += sliceHeight;
          if (rowSliceOffset >= rowHeight - 0.5) {
            rowStart++;
            rowSliceOffset = 0;
          }
          flush();
          continue;
        }
        final rowEnd = rowStart + rowsFit;
        final isLast = rowEnd >= block.tableRows.length;
        var bottomPad = isLast ? boxBottomPadFor(blockIndex, block) : 0.0;
        if (isLast &&
            rowsFit > 1 &&
            leading + topPad + headerRepeat + rowsHeight + bottomPad >
                safeHeight - used + 0.5) {
          // Leave the last row for the next page so the box can close.
          rowsFit--;
          rowsHeight -= layout.rowHeights[rowStart + rowsFit];
          bottomPad = 0;
        }
        final effectiveRowEnd = rowStart + rowsFit;
        final effectiveIsLast = effectiveRowEnd >= block.tableRows.length;
        final fragmentHeight = topPad + headerRepeat + rowsHeight + bottomPad;
        final trailing = effectiveIsLast
            ? styles.trailingGapFor(
                block,
                next: blockIndex + 1 < blocks.length
                    ? blocks[blockIndex + 1]
                    : null,
              )
            : 0.0;
        final canTrail =
            used + leading + fragmentHeight + trailing <= safeHeight + 0.5;
        fragments.add(
          PageFragment(
            blockIndex: blockIndex,
            type: block.type,
            start: rowOffsets[rowStart],
            end: math.min(block.text.length, rowOffsets[effectiveRowEnd] - 1),
            leadingGap: leading,
            trailingGap: canTrail ? trailing : 0,
            height: fragmentHeight,
            boxTop: boxTop,
            boxBottom: bottomPad > 0,
            tableRowStart: rowStart,
            tableRowEnd: effectiveRowEnd,
          ),
        );
        used += leading + fragmentHeight + (canTrail ? trailing : 0);
        rowStart = effectiveRowEnd;
        if (!effectiveIsLast || !canTrail) flush();
      }
      continue;
    }

    // --- Vertical writing (1.0.21) -------------------------------------------
    // Columns right-to-left, glyphs top-to-bottom. The block is a
    // self-contained segment: it clears any float, takes the height
    // its columns need (balanced, never past the page), and splits
    // across pages by whole columns when it cannot fit the width.
    // Tables/lists/preformatted degrade to the ordinary paths below.
    if (block.verticalText &&
        !block.isTable &&
        !block.isListItem &&
        !block.preformatted &&
        block.text.trim().isNotEmpty) {
      clearFloat();
      final unit = styles.verticalUnitFor(block);
      final columnWidth = styles.verticalColumnWidthFor(block);
      final contentWidth = styles.contentWidthFor(block, safeWidth);
      final maxColumns = math.max(1, (contentWidth / columnWidth).floor());
      final trailing = styles.trailingGapFor(
        block,
        next: blockIndex + 1 < blocks.length ? blocks[blockIndex + 1] : null,
      );
      final bottomPadFull = boxBottomPadFor(blockIndex, block);
      var offset = 0;
      while (offset < block.text.length) {
        yield null; // slice boundary: one vertical page-fragment
        final gap = offset == 0 && !flowEmpty()
            ? styles.leadingGapFor(
                block,
                previous: blockIndex > 0 ? blocks[blockIndex - 1] : null,
              )
            : 0.0;
        final boxTop = boxTopFor(blockIndex, block);
        final topPad = boxTop ? styles.boxPaddingTop(block) : 0.0;
        final available = safeHeight - used - gap - topPad;
        if (!flowEmpty() && available < unit * 2) {
          flush();
          continue;
        }
        final maxCharsPerColumn = math.max(1, (available / unit).floor());
        final natural = styles.verticalColumnRanges(
          block,
          offset,
          block.text.length,
          maxCharsPerColumn,
        );
        final int end;
        final int charsPerColumn;
        final int columnsUsed;
        if (natural.length <= maxColumns) {
          // Whole remainder fits this page: balance the columns so
          // the segment is as short as its natural column count
          // allows (a short poem stays a few tall columns, it does
          // not smear across the page width).
          end = block.text.length;
          var capacity = maxCharsPerColumn;
          for (var c = 1; c <= maxCharsPerColumn; c++) {
            if (styles.verticalColumnRanges(block, offset, end, c).length <=
                natural.length) {
              capacity = c;
              break;
            }
          }
          charsPerColumn = capacity;
          columnsUsed = styles
              .verticalColumnRanges(block, offset, end, capacity)
              .length;
        } else {
          charsPerColumn = maxCharsPerColumn;
          columnsUsed = maxColumns;
          end = natural[maxColumns - 1].$2;
        }
        final endsBlock = end >= block.text.length;
        final bottomPad = endsBlock ? bottomPadFull : 0.0;
        final fragmentHeight = math.min(
          topPad + charsPerColumn * unit + bottomPad,
          math.max(unit, available + topPad),
        );
        final fitsTrailing =
            endsBlock &&
            used + gap + fragmentHeight + trailing <= safeHeight + 0.5;
        fragments.add(
          PageFragment(
            blockIndex: blockIndex,
            type: block.type,
            start: offset,
            end: end,
            leadingGap: gap,
            trailingGap: fitsTrailing ? trailing : 0,
            height: fragmentHeight,
            boxTop: boxTop,
            boxBottom: bottomPad > 0,
            layout: FragmentLayout.vertical,
            columnCount: columnsUsed,
            charsPerColumn: charsPerColumn,
          ),
        );
        used += gap + fragmentHeight + (fitsTrailing ? trailing : 0);
        offset = end;
        if (!endsBlock || !fitsTrailing) flush();
      }
      continue;
    }

    // --- Multi-column text (1.0.21) ------------------------------------------
    // Measured at the column width, height folded by the column
    // count (balanced columns, left first). Splits across pages by
    // whole columnfuls. Headings/tables/lists/preformatted and
    // too-narrow pages degrade to ordinary flow.
    final columnCount = styles.effectiveColumnCount(block, safeWidth);
    if (columnCount >= 2 &&
        (block.type == BlockType.paragraph || block.type == BlockType.quote) &&
        !block.isTable &&
        !block.isListItem &&
        !block.preformatted &&
        block.text.trim().isNotEmpty) {
      clearFloat();
      final style = styles.styleFor(block);
      final align = styles.alignFor(block);
      final direction = styles.directionFor(block);
      final columnWidth = styles.columnWidthFor(block, safeWidth, columnCount);
      final lineUnit = style.fontSize! * (style.height ?? 1.4);
      final trailing = styles.trailingGapFor(
        block,
        next: blockIndex + 1 < blocks.length ? blocks[blockIndex + 1] : null,
      );
      final bottomPadFull = boxBottomPadFor(blockIndex, block);
      var offset = 0;
      var charsPerLine = math.max(8.0, columnWidth / style.fontSize!);
      while (offset < block.text.length) {
        yield null; // slice boundary: one column page-fragment
        final gap = offset == 0 && !flowEmpty()
            ? styles.leadingGapFor(
                block,
                previous: blockIndex > 0 ? blocks[blockIndex - 1] : null,
              )
            : 0.0;
        final boxTop = boxTopFor(blockIndex, block);
        final topPad = boxTop ? styles.boxPaddingTop(block) : 0.0;
        final available = safeHeight - used - gap - topPad;
        if (!flowEmpty() && available < lineUnit * 2) {
          flush();
          continue;
        }
        var linesPerColumn = math.max(1, (available / lineUnit).floor());
        // Lay out a window of the remainder at the column width:
        // enough lines to fill every column plus lookahead, growing
        // geometrically like the body-text path.
        final remaining = block.text.length - offset;
        var windowChars = math.min(
          remaining,
          math.max(
            1,
            ((linesPerColumn * columnCount + 2) * charsPerLine * 1.3 + 16)
                .ceil(),
          ),
        );
        late BuiltSpan built;
        late TextPainter painter;
        late List<LineMetrics> lines;
        late int windowEnd;
        while (true) {
          windowEnd = math.min(block.text.length, offset + windowChars);
          if (windowEnd < block.text.length &&
              windowEnd > offset &&
              _isLowSurrogate(block.text.codeUnitAt(windowEnd)) &&
              _isHighSurrogate(block.text.codeUnitAt(windowEnd - 1))) {
            windowEnd--;
          }
          built = styles.buildSpan(block, offset, windowEnd);
          painter = TextPainter(
            text: built.span,
            textAlign: align,
            textDirection: direction,
            textScaler: TextScaler.noScaling,
          );
          if (built.placeholderDimensions.isNotEmpty) {
            painter.setPlaceholderDimensions(built.placeholderDimensions);
          }
          painter.layout(maxWidth: columnWidth);
          lines = painter.computeLineMetrics();
          if (windowEnd >= block.text.length) break;
          if (lines.length > linesPerColumn * columnCount) break;
          painter.dispose();
          windowChars *= 2;
        }
        if (lines.isNotEmpty && windowEnd > offset) {
          charsPerLine = math.max(4.0, (windowEnd - offset) / lines.length);
        }
        // Tallest balanced column for [takeLines] lines grouped
        // [perColumn] at a time (the painter's columnRanges groups
        // the same way, so reserved and painted heights agree).
        double columnHeight(int takeLines, int perColumn) {
          var tallest = 0.0;
          for (var c = 0; c < columnCount; c++) {
            var sum = 0.0;
            for (
              var i = c * perColumn;
              i < math.min(takeLines, (c + 1) * perColumn);
              i++
            ) {
              sum += lines[i].height;
            }
            if (sum > tallest) tallest = sum;
          }
          return tallest;
        }

        final int end;
        final double textHeight;
        final balancedPerColumn = math.max(
          1,
          (lines.length / columnCount).ceil(),
        );
        if (windowEnd >= block.text.length &&
            lines.length <= linesPerColumn * columnCount &&
            columnHeight(lines.length, balancedPerColumn) <= available + 0.5) {
          // Remainder fits: balance across the columns.
          end = block.text.length;
          textHeight = columnHeight(lines.length, balancedPerColumn);
        } else {
          // Fill every column; shrink the columnful until the
          // tallest column really fits the page.
          while (linesPerColumn > 1 &&
              columnHeight(
                    math.min(lines.length, linesPerColumn * columnCount),
                    linesPerColumn,
                  ) >
                  available + 0.5) {
            linesPerColumn--;
          }
          final takeLines = math.min(
            lines.length,
            linesPerColumn * columnCount,
          );
          var pos = 0;
          var mapped = offset;
          for (var i = 0; i < takeLines; i++) {
            final range = painter.getLineBoundary(TextPosition(offset: pos));
            mapped = built.textOffsetForDisplay(range.end);
            pos = range.end;
            if (pos < built.plainLength &&
                built.plainText.codeUnitAt(pos) == 0x0D) {
              pos++;
            }
            if (pos < built.plainLength &&
                built.plainText.codeUnitAt(pos) == 0x0A) {
              pos++;
            }
          }
          if (mapped > offset && block.text.codeUnitAt(mapped - 1) == 0x0A) {
            mapped--;
            if (mapped > offset && block.text.codeUnitAt(mapped - 1) == 0x0D) {
              mapped--;
            }
          }
          end = math.max(offset + 1, mapped);
          textHeight = columnHeight(takeLines, linesPerColumn);
        }
        painter.dispose();
        final endsBlock = end >= block.text.length;
        final bottomPad = endsBlock ? bottomPadFull : 0.0;
        final fragmentHeight = topPad + textHeight + bottomPad;
        final fitsTrailing =
            endsBlock &&
            used + gap + fragmentHeight + trailing <= safeHeight + 0.5;
        fragments.add(
          PageFragment(
            blockIndex: blockIndex,
            type: block.type,
            start: offset,
            end: end,
            leadingGap: gap,
            trailingGap: fitsTrailing ? trailing : 0,
            height: fragmentHeight,
            boxTop: boxTop,
            boxBottom: bottomPad > 0,
            layout: FragmentLayout.columns,
            columnCount: columnCount,
          ),
        );
        used += gap + fragmentHeight + (fitsTrailing ? trailing : 0);
        offset = end;
        if (!endsBlock || !fitsTrailing) flush();
      }
      continue;
    }

    // --- Text --------------------------------------------------------------------
    final text = block.text;
    if (text.trim().isEmpty) continue;

    // Floated text (CSS float on a paragraph/quote): a chat bubble keeps
    // its own box, but occupies only its natural width on one side. It is
    // zero-height in the flow like a floated image; subsequent plain text
    // is measured beside it with floatWrap below. Width:auto uses CSS's
    // shrink-to-fit (preferred width capped to the available column).
    if ((block.type == BlockType.paragraph ||
            block.type == BlockType.quote ||
            block.type == BlockType.heading) &&
        (block.floatSide == 'left' || block.floatSide == 'right') &&
        !block.isListItem &&
        !block.preformatted) {
      final fAlign = styles.alignFor(block);
      final fDirection = styles.directionFor(block);
      final fBuilt = styles.buildSpan(block, 0, text.length);
      final probe = TextPainter(
        text: fBuilt.span,
        textAlign: fAlign,
        textDirection: fDirection,
        textScaler: TextScaler.noScaling,
      );
      if (fBuilt.placeholderDimensions.isNotEmpty) {
        probe.setPlaceholderDimensions(fBuilt.placeholderDimensions);
      }
      probe.layout(maxWidth: math.max(1.0, safeWidth * 0.82));
      final natural = probe.maxIntrinsicWidth.isFinite
          ? probe.maxIntrinsicWidth
          : safeWidth * 0.7;
      probe.dispose();
      final horizontalExtras = math.max(
        0.0,
        safeWidth - styles.contentWidthFor(block, safeWidth),
      );
      final maxOuter = safeWidth * 0.78;
      final autoWidth = block.widthFraction == null;
      final requiredNarrow = math.max(
        styles.settings.fontSize * 6,
        safeWidth * 0.3,
      );
      // A width:auto bubble may shrink below its preferred width when its
      // message is long. Leave enough room for a readable text column beside
      // it; explicit publisher widths keep the old limit/degrade contract.
      final autoMaxOuter = math.max(
        0.0,
        math.min(
          maxOuter,
          safeWidth - styles.floatGutter - requiredNarrow - 0.5,
        ),
      );
      final minContent = math.max(
        styles.settings.fontSize * 5,
        safeWidth * 0.22,
      );
      final minOuter = math.min(maxOuter, horizontalExtras + minContent);
      final declared = autoWidth
          ? math.min(natural + horizontalExtras, maxOuter)
          : safeWidth * block.widthFraction!;
      // Ignore publisher boxes wider than the readable float limit; they
      // fall back to normal full-width flow below instead of squeezing the
      // following text to a sliver.
      final maxFloatOuter = autoWidth ? autoMaxOuter : maxOuter;
      if (maxFloatOuter >= minOuter &&
          (autoWidth || declared <= maxOuter + 0.5)) {
        final floatWidth = declared.clamp(minOuter, maxFloatOuter);
        final innerWidth = styles.contentWidthFor(block, floatWidth);
        final body = TextPainter(
          text: fBuilt.span,
          textAlign: fAlign,
          textDirection: fDirection,
          textScaler: TextScaler.noScaling,
        );
        if (fBuilt.placeholderDimensions.isNotEmpty) {
          body.setPlaceholderDimensions(fBuilt.placeholderDimensions);
        }
        body.layout(maxWidth: innerWidth);
        final textHeight = body.height;
        body.dispose();
        final topPadF = styles.boxPaddingTop(block);
        final bottomPadF = styles.boxPaddingBottom(block);
        final totalHeight = topPadF + textHeight + bottomPadF;
        final reserve = floatWidth + styles.floatGutter;
        final narrow = safeWidth - reserve;
        final canFloat =
            totalHeight <= safeHeight + 0.5 &&
            narrow >= requiredNarrow &&
            innerWidth >= 40.0;
        if (canFloat) {
          clearFloat();
          var gap = flowEmpty()
              ? 0.0
              : styles.leadingGapFor(
                  block,
                  previous: blockIndex > 0 ? blocks[blockIndex - 1] : null,
                );
          if (!flowEmpty() && used + gap + totalHeight > safeHeight + 0.5) {
            flush();
            gap = 0;
          }
          if (used + gap + totalHeight <= safeHeight + 0.5) {
            fragments.add(
              PageFragment(
                blockIndex: blockIndex,
                type: block.type,
                start: 0,
                end: text.length,
                leadingGap: gap,
                trailingGap: 0,
                height: 0,
                boxTop: true,
                boxBottom: true,
                layout: FragmentLayout.floatText,
                visualHeight: totalHeight,
                visualWidthFraction: floatWidth / safeWidth,
                floatSide: block.floatSide,
              ),
            );
            used += gap;
            floatActive = true;
            floatSideActive = block.floatSide!;
            floatReserve = reserve;
            floatBottom = used + totalHeight;
            continue;
          }
        }
        // Too tall/narrow for floating: clear any previous float and fall
        // through to the ordinary full-column text path below.
        clearFloat();
      }
    }

    // Float wrap eligibility (1.0.21): plain paragraph/quote text
    // wraps beside an active float. Headings, list items, preformatted
    // and colour-box blocks clear the float instead (their insets /
    // merged-box geometry assume the full column).
    final wrapEligible =
        (block.type == BlockType.paragraph || block.type == BlockType.quote) &&
        !block.isListItem &&
        !block.preformatted &&
        !styles.hasBox(block);
    if (!wrapEligible) clearFloat();
    final style = styles.styleFor(block);
    final align = styles.alignFor(block);
    final direction = styles.directionFor(block);
    final contentWidth = styles.contentWidthFor(block, safeWidth);
    final trailing = styles.trailingGapFor(
      block,
      next: blockIndex + 1 < blocks.length ? blocks[blockIndex + 1] : null,
    );
    final bottomPadFull = boxBottomPadFor(blockIndex, block);
    // Baseline grid (1.0.32, widened 1.0.33): ALL plain-flow
    // text occupies whole grid lines (text top-aligned, slack
    // inside the fragment) — paragraph included. Type alone
    // used to decide: an EPUB <p> styled as a volume title
    // (fontScale 1.2, bold) occupied 1.19 lines and shifted
    // the whole page off the shared bottom edge. Boxed EPUB
    // interiors keep book geometry; float-wrap fragments are
    // excluded at the use sites below.
    final gridBlock = styles.isGridFlowText(block);
    var offset = 0;
    var charsPerLine = math.max(8.0, contentWidth / style.fontSize!);

    while (offset < text.length) {
      yield null; // slice boundary: one text page-fragment per step
      final leading = offset == 0 && !flowEmpty()
          ? styles.leadingGapFor(
              block,
              previous: blockIndex > 0 ? blocks[blockIndex - 1] : null,
            )
          : 0.0;
      final boxTop = boxTopFor(blockIndex, block);
      final topPad = boxTop ? styles.boxPaddingTop(block) : 0.0;
      var gap = flowEmpty() ? 0.0 : leading;
      if (flowEmpty() && boxTop && offset == 0) {
        // Pill first-slice avoidance (1.0.34): a frame starting
        // at the page top reserves the title pill's protrusion
        // above its border, so the pill (top:-13px) paints in
        // the reserve instead of being clamped down over the
        // first line.
        for (var i = blockIndex - 1; i >= 0; i--) {
          final prev = blocks[i];
          if (!ReaderStyles.isOverlayPositionBlock(prev)) break;
          final protrusion = -(prev.posTopEm ?? 0) * styles.settings.fontSize;
          if (protrusion > gap) gap = protrusion;
        }
      }
      if (gridBlock &&
          offset == 0 &&
          (!flowEmpty() || used > 0) &&
          styles.settings.paragraphSpacing == 0) {
        // Baseline-grid phase snap (1.0.34, nearest batch146).
        // batch284: only at paragraph spacing 0 — exact 段距 and
        // a strict baseline grid cannot both hold, and the snap
        // would silently re-quantise the exact gap (9.5dp back to
        // a whole 36dp line). With 段距 > 0 gaps stay exact and
        // full pages end wherever the last line lands.
        // after an atomic block (image/table/box/float) or the
        // exact-height chapter title reserve, plain flow resumes
        // on a grid line so the page tail keeps the shared bottom
        // edge. Snap to the NEAREST line instead of always
        // padding up: padding up stacked up to a full extra line
        // on top of the declared margin (image caption sat 67dp
        // below the picture for a 28.5dp declared margin). The
        // declared gap may shrink to half at most; below that
        // (or for exact negative margins) keep padding up. After
        // the title reserve the snap may eat into the title's
        // own bottom margin, which is inside `used`.
        final unit = styles.lineUnit;
        final phase = (used + gap) % unit;
        if (phase > 0.5 && phase < unit - 0.5) {
          final snappedGap = (used + gap) - phase - used;
          final afterTitle = flowEmpty() && used > 0;
          if (gap >= 0 &&
              (snappedGap >= gap * 0.5 ||
                  (afterTitle &&
                      snappedGap >=
                          -styles.settings.effectiveTitleMarginBottom * 0.6))) {
            gap = snappedGap;
          } else {
            gap += unit - phase;
          }
        }
      }
      // The engine quantizes line boxes to whole dp (1.0.32):
      // compare against the rounded line height, or a grid
      // page with exactly one unit left (36dp at 19x1.9,
      // nominal 36.1) would flush a line short.
      final minimumLine = (style.fontSize! * (style.height ?? 1.4))
          .roundToDouble();
      // Beside an active float this fragment is measured narrow and
      // capped at the float's bottom, so the next fragment resumes
      // full width exactly where the image ends. When less than one
      // line fits beside the float, the float expires and flow
      // resumes below it on the same page when there is room.
      var wrapActive = wrapEligible && floatActive && used < floatBottom - 0.5;
      if (wrapActive && floatBottom - used - gap - topPad < minimumLine) {
        clearFloat();
        wrapActive = false;
      }
      final effectiveWidth = wrapActive
          ? math.max(40.0, contentWidth - floatReserve)
          : contentWidth;
      var availableNow = safeHeight - used - gap - topPad;
      // Baseline grid (1.0.32): a snapped paragraph gap must not
      // strand the page one line short — when the gap alone
      // blocks the last grid line, compress the gap so the line
      // lands on the shared bottom edge. batch284: never compress
      // an exact 段距 gap; the page simply ends a line short.
      if (!wrapActive &&
          !flowEmpty() &&
          styles.settings.paragraphSpacing == 0 &&
          gap > 0 &&
          availableNow < minimumLine &&
          safeHeight - used - topPad >= minimumLine - 0.5) {
        gap = math.max(0.0, safeHeight - used - topPad - minimumLine);
        availableNow = safeHeight - used - gap - topPad;
      }
      if (wrapActive) {
        availableNow = math.min(
          availableNow,
          floatBottom - used - gap - topPad,
        );
      }
      if (!flowEmpty() && (availableNow < minimumLine || availableNow <= 0)) {
        flush();
        continue;
      }

      // Lay out only a window of the remainder: enough lines to fill this
      // page plus a lookahead line, so the last line taken ends at a real
      // line break. The window grows geometrically when the estimate is
      // short, keeping total layout work linear in the block length.
      final remaining = text.length - offset;
      final linesWanted = math.max(1, (availableNow / minimumLine).ceil()) + 2;
      final estimate = linesWanted * charsPerLine * 1.3 + 16;
      var windowChars = estimate.isFinite
          ? math.min(remaining.toDouble(), estimate).ceil()
          : remaining;
      windowChars = math.max(1, windowChars);
      late BuiltSpan built;
      late TextPainter painter;
      late List<LineMetrics> lines;
      late int windowEnd;
      while (true) {
        windowEnd = math.min(text.length, offset + windowChars);
        if (windowEnd < text.length &&
            windowEnd > offset &&
            _isLowSurrogate(text.codeUnitAt(windowEnd)) &&
            _isHighSurrogate(text.codeUnitAt(windowEnd - 1))) {
          windowEnd--;
        }
        built = styles.buildSpan(block, offset, windowEnd);
        painter = TextPainter(
          text: built.span,
          textAlign: align,
          textDirection: direction,
          textScaler: TextScaler.noScaling,
        );
        if (built.placeholderDimensions.isNotEmpty) {
          painter.setPlaceholderDimensions(built.placeholderDimensions);
        }
        painter.layout(maxWidth: effectiveWidth);
        lines = painter.computeLineMetrics();
        if (windowEnd >= text.length) break;
        var fit = 0;
        var fitHeight = 0.0;
        while (fit < lines.length &&
            fitHeight + lines[fit].height <= availableNow + 0.5) {
          fitHeight += lines[fit].height;
          fit++;
        }
        if (fit < lines.length) break;
        painter.dispose();
        windowChars *= 2;
      }
      if (lines.isNotEmpty && windowEnd > offset) {
        charsPerLine = math.max(4.0, (windowEnd - offset) / lines.length);
      }

      final fullHeight = painter.height;
      final fullFragmentHeight = gridBlock && !wrapActive
          ? math.min(
              styles.gridCeil(topPad + fullHeight + bottomPadFull),
              availableNow + topPad,
            )
          : topPad + fullHeight + bottomPadFull;
      // Whole-block take only when the PHYSICAL height fits: the
      // grid clamp above (min(gridCeil, available)) must not make
      // an over-tall block "fit" — that swallowed whole
      // paragraphs onto a page they overflowed (widow/orphan and
      // rapid-tap page counts, 1.0.33 regression). The clamp only
      // absorbs grid slack when the glyphs themselves fit.
      if (windowEnd >= text.length &&
          fullHeight + bottomPadFull <= availableNow + 0.5) {
        final fragmentHeight = fullFragmentHeight;
        final fitsTrailing =
            used + gap + fragmentHeight + trailing <= safeHeight + 0.5;
        fragments.add(
          PageFragment(
            blockIndex: blockIndex,
            type: block.type,
            start: offset,
            end: text.length,
            leadingGap: gap,
            trailingGap: fitsTrailing ? trailing : 0,
            height: fragmentHeight,
            boxTop: boxTop,
            boxBottom: bottomPadFull > 0,
            layout: wrapActive
                ? FragmentLayout.floatWrap
                : FragmentLayout.normal,
            indentLeft: wrapActive && floatSideActive == 'left'
                ? floatReserve
                : 0,
            indentRight: wrapActive && floatSideActive == 'right'
                ? floatReserve
                : 0,
          ),
        );
        used += gap + fragmentHeight + (fitsTrailing ? trailing : 0);
        offset = text.length;
        painter.dispose();
        if (!fitsTrailing) flush();
        break;
      }

      // Take as many whole lines as fit. A line range excludes its
      // terminating newline, so that newline starts the next fragment.
      var fitLines = 0;
      var height = 0.0;
      while (fitLines < lines.length &&
          height + lines[fitLines].height <= availableNow + 0.5) {
        height += lines[fitLines].height;
        fitLines++;
      }
      var end = offset;
      final lineEnds = <int>[];
      if (fitLines > 0) {
        var pos = 0;
        var lastRangeStart = 0;
        var lastRangeEnd = 0;
        for (var i = 0; i < fitLines; i++) {
          final range = painter.getLineBoundary(TextPosition(offset: pos));
          lastRangeStart = range.start;
          lastRangeEnd = range.end;
          lineEnds.add(built.textOffsetForDisplay(range.end));
          pos = range.end;
          if (pos < built.plainLength &&
              built.plainText.codeUnitAt(pos) == 0x0D) {
            pos++;
          }
          if (pos < built.plainLength &&
              built.plainText.codeUnitAt(pos) == 0x0A) {
            pos++;
          }
        }
        // A range ending at the very end of the window may include a
        // trailing newline; rendering it would add an empty line that
        // fitLines did not count, so leave it for the next fragment.
        if (lastRangeEnd > lastRangeStart && lineEnds.isNotEmpty) {
          var mapped = lineEnds.last;
          if (mapped > offset && text.codeUnitAt(mapped - 1) == 0x0A) {
            mapped--;
            if (mapped > offset && text.codeUnitAt(mapped - 1) == 0x0D) {
              mapped--;
            }
            lineEnds[lineEnds.length - 1] = mapped;
          } else if (mapped > offset && text.codeUnitAt(mapped - 1) == 0x0D) {
            lineEnds[lineEnds.length - 1] = mapped - 1;
          }
        }
        end = lineEnds.last;
      }
      // Page-break rules on the baseline grid (1.0.32): a full
      // page always takes every line that fits — widow/orphan
      // carry-over (1.0.9) shortened full pages by a line and
      // broke the shared bottom edge, so it is deleted. Kinsoku
      // survives as a character-level adjustment that keeps the
      // line count: pull a closing mark up onto this page's
      // last line, or push an opening mark to the next page.
      var takeLines = fitLines;
      if (takeLines > 0 && end < text.length && !wrapActive) {
        var adjusted = end;
        var guard = 0;
        while (adjusted > offset + 1 &&
            adjusted < text.length &&
            guard++ < 4 &&
            (isKinsokuLineStartForbidden(text.codeUnitAt(adjusted)) ||
                isKinsokuLineEndForbidden(text.codeUnitAt(adjusted - 1)))) {
          adjusted += isKinsokuLineStartForbidden(text.codeUnitAt(adjusted))
              ? 1
              : -1;
        }
        end = adjusted;
      }

      if (wrapActive && takeLines > 0 && end < text.length) {
        takeLines = kinsokuAdjustedLineCount(
          text,
          lineEnds.sublist(0, takeLines),
        );
        end = lineEnds[takeLines - 1];
      }
      painter.dispose();

      // The fragment is rendered on its own, and the line breaker may
      // rebalance its lines differently than in the window, so measure the
      // exact fragment span and drop trailing lines until it really fits
      // (including the box's bottom padding when this ends the block).
      if (end > offset) {
        height = _measureSpan(
          styles.buildSpan(block, offset, end),
          effectiveWidth,
          align: align,
          direction: direction,
        );
        while (lineEnds.length > 1 &&
            height + (end >= text.length ? bottomPadFull : 0) >
                availableNow + 0.5) {
          lineEnds.removeLast();
          end = lineEnds.last;
          if (end <= offset) break;
          height = _measureSpan(
            styles.buildSpan(block, offset, end),
            effectiveWidth,
            align: align,
            direction: direction,
          );
        }
      }

      final endsBlock = end >= text.length;
      final totalHeight = height + (endsBlock ? bottomPadFull : 0);
      if (end <= offset || totalHeight > availableNow + 0.5) {
        if (wrapActive) {
          // Not even one line fits beside the float (oversized
          // inline spans): expire it and retry full width below.
          clearFloat();
          continue;
        }
        if (!flowEmpty()) {
          flush();
          continue;
        }
        // Even a single character is taller than the whole page, or the
        // page would hold only an empty first line. Force progress.
        var best = math.min(offset + 1, text.length);
        if (best < text.length &&
            _isLowSurrogate(text.codeUnitAt(best)) &&
            _isHighSurrogate(text.codeUnitAt(best - 1))) {
          best = math.min(best + 1, text.length);
        }
        final partHeight = _measureSpan(
          styles.buildSpan(block, offset, best),
          effectiveWidth,
          align: align,
          direction: direction,
        );
        final fragmentHeight = topPad + partHeight;
        fragments.add(
          PageFragment(
            blockIndex: blockIndex,
            type: block.type,
            start: offset,
            end: best,
            leadingGap: gap,
            trailingGap: 0,
            height: fragmentHeight,
            boxTop: boxTop,
            layout: wrapActive
                ? FragmentLayout.floatWrap
                : FragmentLayout.normal,
            indentLeft: wrapActive && floatSideActive == 'left'
                ? floatReserve
                : 0,
            indentRight: wrapActive && floatSideActive == 'right'
                ? floatReserve
                : 0,
          ),
        );
        used += gap + fragmentHeight;
        offset = best;
        flush();
        continue;
      }

      final fragmentHeight = gridBlock && !wrapActive
          ? math.min(
              styles.gridCeil(topPad + totalHeight),
              availableNow + topPad,
            )
          : topPad + totalHeight;
      final fitsTrailing =
          endsBlock &&
          used + gap + fragmentHeight + trailing <= safeHeight + 0.5;
      fragments.add(
        PageFragment(
          blockIndex: blockIndex,
          type: block.type,
          start: offset,
          end: end,
          leadingGap: gap,
          trailingGap: fitsTrailing ? trailing : 0,
          height: fragmentHeight,
          boxTop: boxTop,
          boxBottom: endsBlock && bottomPadFull > 0,
          layout: wrapActive ? FragmentLayout.floatWrap : FragmentLayout.normal,
          indentLeft: wrapActive && floatSideActive == 'left'
              ? floatReserve
              : 0,
          indentRight: wrapActive && floatSideActive == 'right'
              ? floatReserve
              : 0,
        ),
      );
      used += gap + fragmentHeight + (fitsTrailing ? trailing : 0);
      offset = end;
      if (!endsBlock || !fitsTrailing) flush();
    }
  }
  flush(carryTitleOverlays: false);
  if (pages.isEmpty) {
    if (volumeTitle != null && volumeTitle.trim().isNotEmpty) {
      yield (
        pages: [
          ReaderPage(
            fragments: const [],
            volumeTitle: volumeTitle.trim(),
            volumeCoverBlockIndex: volumeCoverIndex >= 0
                ? volumeCoverIndex
                : null,
          ),
        ],
        isFinal: true,
      );
      return;
    }
    yield (
      pages: [
        ReaderPage(
          fragments: const [],
          chapterTitle: showTitle ? chapterTitle!.trim() : null,
          chapterTitleHeight: showTitle ? titleHeight : 0,
        ),
      ],
      isFinal: true,
    );
    return;
  }
  if (volumeTitle != null && volumeTitle.trim().isNotEmpty) {
    pages.insert(
      0,
      ReaderPage(
        fragments: const [],
        volumeTitle: volumeTitle.trim(),
        volumeCoverBlockIndex: volumeCoverIndex >= 0 ? volumeCoverIndex : null,
      ),
    );
  }
  // Baseline grid (1.0.32): no bottom-edge justification pass.
  // Page capacity, paragraph gaps, chapter title and plain
  // heading/quote/divider heights are whole grid lines and the
  // line height is fixed, so full pages end on the shared
  // bottom edge by construction. The 1.0.15 stretch/shrink
  // logic is deleted, not capped.
  yield (pages: pages, isFinal: true);
}

bool _isHighSurrogate(int unit) => unit >= 0xD800 && unit <= 0xDBFF;
bool _isLowSurrogate(int unit) => unit >= 0xDC00 && unit <= 0xDFFF;

/// Finds the page that contains an anchor, tolerating anchors at block ends.
int findPageForAnchor(List<ReaderPage> pages, int blockIndex, int charOffset) {
  if (pages.length <= 1) return 0;
  for (var i = 0; i < pages.length; i++) {
    for (final f in pages[i].fragments) {
      if (f.isText && f.blockIndex == blockIndex) {
        if (charOffset >= f.start && charOffset < f.end) return i;
      }
    }
  }
  var closestAfter = -1;
  for (var i = 0; i < pages.length; i++) {
    for (final f in pages[i].fragments) {
      if (f.blockIndex != blockIndex) continue;
      if (f.isImage && charOffset == 0) return i;
      if (charOffset == f.end && charOffset >= f.start) return i;
    }
    if (closestAfter < 0 && pages[i].startBlockIndex >= blockIndex) {
      closestAfter = i;
    }
  }
  return closestAfter >= 0 ? closestAfter : pages.length - 1;
}
