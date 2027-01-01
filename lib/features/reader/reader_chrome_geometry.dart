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
  /// margin (1.0.34). The baseline-grid remainder is absorbed
  /// OUTSIDE the chrome, in [topPad]/[bottomPad] (the safe-area
  /// pads), never in a divider gap or a body margin — margin 0
  /// sits tight against the divider with no colour band.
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
    final topPadBase = math.max(24.0, topInset + 10);
    final bottomPadBase = math.max(24.0, bottomInset + 10);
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
    // Baseline grid (1.0.32, remainder relocated 1.0.34): the
    // content box holds a whole number of fixed-height lines,
    // so every full page's last line lands on the same bottom
    // edge. The sub-line remainder is split into the safe-area
    // pads OUTSIDE the chrome (topPad/bottomPad) — divider
    // gaps and body margins keep their declared values exactly
    // (0 = tight against the divider, no colour band), and
    // dragging line-height/font-size can only move the pads,
    // never a declared margin. No line-spacing stretch.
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
    final contentHeight = gridHeightFor(rawContentHeight, settings);
    final gridRemainder = rawContentHeight - contentHeight;
    final topPad = topPadBase + gridRemainder / 2;
    final bottomPad = bottomPadBase + gridRemainder / 2;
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
