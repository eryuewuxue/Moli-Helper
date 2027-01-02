import 'dart:math' as math;

import '../../core/reader_settings.dart';

/// Page chrome geometry (1.0.10): the single calculation turning
/// [ReaderSettings] margins / header-footer switches / info font
/// sizes into the content box pagination measures and the chrome
/// rectangles the painter draws in. Integration (B group): replace
/// the reader's hand-rolled layout math with [ReaderChromeGeometry]
/// `.compute(...)` and paint header/footer inside these numbers —
/// header text row at (`topPad + headerMarginTop`, [headerLeft] …
/// [headerRight], height [headerHeight]), divider under it when
/// `settings.showHeaderDivider`, footer mirrored at the bottom —
/// so reserved space and painted space can never drift apart.
///
/// Defaults reproduce the pre-1.0.10 layout exactly (header row
/// 18/20dp, 6dp gap, 1dp rule, footer row 18dp), so upgrading does
/// not re-paginate anyone who never opens the interface panel.
class ReaderChromeGeometry {
  const ReaderChromeGeometry({
    required this.width,
    required this.height,
    required this.contentWidth,
    required this.contentHeight,
    required this.left,
    required this.right,
    required this.topPad,
    required this.bottomPad,
    required this.headerHeight,
    required this.footerHeight,
    required this.headerTotal,
    required this.footerTotal,
    required this.headerLeft,
    required this.headerRight,
    required this.footerLeft,
    required this.footerRight,
    required this.headerDividerGap,
    required this.footerDividerGap,
    required this.headerTopOffset,
    required this.footerBottomOffset,
    required this.compact,
  });

  final double width;
  final double height;

  /// Body content box: pagination measures at this size, the page
  /// painter draws body text in it.
  final double contentWidth;
  final double contentHeight;

  /// Body side margins actually used (scaled down together on very
  /// narrow screens so the content box keeps ≥120dp).
  final double left;
  final double right;

  /// Safe-area anchor pads above the header / below the footer.
  /// Independent of chrome visibility, so geometry never jumps when
  /// the floating bars show or hide.
  final double topPad;
  final double bottomPad;

  /// Header/footer text-row heights: the legacy row height, grown
  /// when the info font size needs more room (fontSize × 1.2).
  final double headerHeight;
  final double footerHeight;

  /// Header/footer block heights below [topPad] / above
  /// [bottomPad], including margins, divider and the body
  /// top/bottom margin. Content box top = topPad + headerTotal.
  final double headerTotal;
  final double footerTotal;

  /// Header/footer side margins: explicit values, or the body side
  /// margins while unset (one alignment line until separated).
  final double headerLeft;
  final double headerRight;
  final double footerLeft;
  final double footerRight;

  /// Gap between header text and its divider / footer divider
  /// and footer text: exactly the declared header/footer
  /// margin (1.0.34) — margin 0 sits tight against the divider
  /// with no colour band. The sub-line remainder stays inside
  /// [contentHeight] below the last full line (batch290), so
  /// every margin档 moves exactly its own edge by 1dp.
  final double headerDividerGap;
  final double footerDividerGap;

  /// Effective header-top / footer-bottom offsets from the
  /// safe-area pads (batch236): the declared margins, clamped
  /// so a negative margin can eat the whole pad and sit at
  /// the screen edge but never beyond it. Painted header top
  /// = topPad + headerTopOffset; footer bottom likewise.
  final double headerTopOffset;
  final double footerBottomOffset;

  final bool compact;

  /// Baseline-grid line unit (1.0.32): the fixed body line
  /// height. The text engine quantizes line boxes to whole dp,
  /// so the unit is the rounded product — measured line height
  /// and grid unit are the same number.
  static double lineUnitFor(ReaderSettings settings) =>
      math.max(1.0, (settings.fontSize * settings.lineHeight).roundToDouble());

  /// [height] snapped down to a whole number of grid lines.
  static double gridHeightFor(double height, ReaderSettings settings) {
    final unit = lineUnitFor(settings);
    // Deterministic even below one line (1.0.34): capacity is
    // exactly one grid line, never a fractional height that
    // would put the only line off-grid.
    if (height < unit) return unit;
    return (height / unit).floor() * unit;
  }

  /// Safe-area anchor pad for one edge (batch322): fixed 24dp
  /// floor, else inset + 10. Single source for [compute] and
  /// the margin sliders' real minimum, so the slider never
  /// offers a dead zone below what geometry can paint.
  static double edgePadFor(double inset) => math.max(24.0, inset + 10);

  /// Most negative 页眉上边距 that still moves the header on a
  /// device with this top inset: eats the whole pad, sits at
  /// the screen edge.
  static double minHeaderMarginTopFor(double topInset) =>
      -edgePadFor(topInset);

  /// Most negative 页脚下边距 likewise for the bottom inset.
  static double minFooterMarginBottomFor(double bottomInset) =>
      -edgePadFor(bottomInset);

  static ReaderChromeGeometry compute(
    double width,
    double height, {
    required ReaderSettings settings,
    double topInset = 0,
    double bottomInset = 0,
  }) {
    final compact = width < 600 || height < 620;
    var left = settings.effectiveMarginLeft(width);
    var right = settings.effectiveMarginRight(width);
    if (width - left - right < 120) {
      final scale = math.max(0.0, width - 120) / math.max(1.0, left + right);
      left *= scale;
      right *= scale;
    }
    // No implicit max(120) re-compression of the right margin
    // (1.0.34): the scale above already guarantees >=120dp
    // whenever the screen can hold it; on a sub-120dp screen
    // the margins scale to 0 and content takes the full width.
    final contentWidth = math.max(0.0, width - left - right);
    // Vertical pads use ONLY the vertical insets (1.0.34):
    // borrowing autoSideMargin(width) coupled the top/bottom
    // safe area to the side margins. Fixed 24dp anchor,
    // symmetric top/bottom, independent of every margin.
    final topPadBase = edgePadFor(topInset);
    final bottomPadBase = edgePadFor(bottomInset);
    // Negative edge margins (batch236) eat into the pads:
    // clamp at the pad size so the header/footer can reach
    // the screen edge (plus the grid remainder half added to
    // the pad below) but never slide off screen.
    final headerTopOffset = math.max(settings.headerMarginTop, -topPadBase);
    final footerBottomOffset = math.max(
      settings.footerMarginBottom,
      -bottomPadBase,
    );
    final headerHeight = math.max(
      compact ? 18.0 : 20.0,
      settings.headerFontSize * 1.2,
    );
    // Symmetric compact rule (1.0.34).
    final footerHeight = math.max(
      compact ? 18.0 : 20.0,
      settings.footerFontSize * 1.2,
    );
    // Exact margins (batch290): the content box takes the raw
    // remaining height, pads stay at their safe-area base.
    // The old baseline-grid snap split the sub-line remainder
    // into topPad/bottomPad, so dragging 页眉下边距/页脚上边距
    // by 1dp also drifted header/footer/body by half a档 and
    // jumped ~half a line at each line boundary — adjustment
    // looked broken. Line capacity is still whole lines
    // (pagination fits fixed-height lines into this height;
    // the remainder is slack below the last full line), and
    // every declared margin now moves exactly its own edge.
    final rawContentHeight = math.max(
      80.0,
      height -
          topPadBase -
          bottomPadBase -
          (settings.showHeader
              ? headerTopOffset +
                    headerHeight +
                    settings.headerMarginBottom +
                    (settings.showHeaderDivider ? 1.0 : 0.0) +
                    settings.effectiveMarginTop
              : settings.effectiveMarginTop) -
          (settings.showFooter
              ? settings.effectiveMarginBottom +
                    (settings.showFooterDivider ? 1.0 : 0.0) +
                    settings.footerMarginTop +
                    footerHeight +
                    footerBottomOffset
              : settings.effectiveMarginBottom),
    );
    final contentHeight = rawContentHeight;
    final topPad = topPadBase;
    final bottomPad = bottomPadBase;
    final headerDividerGap = settings.headerMarginBottom;
    final footerDividerGap = settings.footerMarginTop;
    final headerTotal = settings.showHeader
        ? headerTopOffset +
              headerHeight +
              headerDividerGap +
              (settings.showHeaderDivider ? 1.0 : 0.0) +
              settings.effectiveMarginTop
        : settings.effectiveMarginTop;
    final footerTotal = settings.showFooter
        ? settings.effectiveMarginBottom +
              (settings.showFooterDivider ? 1.0 : 0.0) +
              footerDividerGap +
              footerHeight +
              footerBottomOffset
        : settings.effectiveMarginBottom;
    return ReaderChromeGeometry(
      width: width,
      height: height,
      contentWidth: contentWidth,
      contentHeight: contentHeight,
      left: left,
      right: right,
      topPad: topPad,
      bottomPad: bottomPad,
      headerHeight: headerHeight,
      footerHeight: footerHeight,
      headerTotal: headerTotal,
      footerTotal: footerTotal,
      headerLeft: settings.headerMarginLeft ?? left,
      headerRight: settings.headerMarginRight ?? right,
      footerLeft: settings.footerMarginLeft ?? left,
      footerRight: settings.footerMarginRight ?? right,
      headerDividerGap: headerDividerGap,
      footerDividerGap: footerDividerGap,
      headerTopOffset: headerTopOffset,
      footerBottomOffset: footerBottomOffset,
      compact: compact,
    );
  }
}
