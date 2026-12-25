import 'dart:math' as math;

import 'package:flutter/material.dart';

/// 仿真翻页 page-curl geometry + rendering (1.0.23, completed 1.0.24:
/// cross-chapter curls instead of sliding, discrete grab-zone slant,
/// long-press corner free drag).
///
/// Candidate audit (moli-reader-audit-ai/pagecurl-audit.md):
/// harism/android-pagecurl and eschao/android-PageFlip are both
/// Apache-2.0 but unmaintained GLSurfaceView widgets (2017/2016);
/// embedding either in Flutter means PlatformView + screenshot
/// texture upload per turn, which fights the 120Hz finger-follow
/// requirement. The curl is therefore rendered in Dart, borrowing
/// the classic fold geometry those libraries use: a fold line
/// travels across the page, the turned part reflects across the
/// fold as the paper back (mirrored text showing through), and
/// the next page is revealed right of the fold.
///
/// Rendering is widget-based, no screenshots: the turning page
/// widget is drawn twice — clipped to the still-flat region, and
/// reflected across the fold line clipped to the flap — so text
/// stays vector-sharp at any refresh rate and the header/footer
/// curl with the page (whole-page semantics, same as 滑动/覆盖）.
///
/// Coordinates are viewport coordinates. [progress] q in [0,1] is
/// the fractional travel from page n to n+1; the same rendering
/// serves both drag directions, so reversing mid-drag retraces
/// continuously with no snap (same contract as 覆盖 1.0.22).
class PageCurlGeometry {
  const PageCurlGeometry({
    required this.size,
    required this.progress,
    required this.slant,
  });

  final Size size;

  /// 0 = page n flat, 1 = page n fully turned away.
  final double progress;

  /// Fold slant in [-1, 1]: -1 top corner leads （上斜折）, 0
  /// straight vertical fold （近直折）, 1 bottom corner leads
  /// （下斜折）. Tap/drag turns pick one of the three discrete
  /// values by grab zone (see [curlSlantForTurn]); only the
  /// long-press corner free drag drives it continuously.
  final double slant;

  double get _w => size.width;
  double get _h => size.height;

  /// Horizontal travel of the fold's centre.
  double get _travel => progress.clamp(0.0, 1.0) * _w;

  /// Fold line x at vertical fraction [v] (0 top, 1 bottom).
  /// The leading corner side is further left (more turned).
  double foldXAt(double v) {
    final centre = _w - _travel;
    // Max slant offset: 26% of width between top and bottom
    // (1.0.24: the three grab zones must read as three clearly
    // different fold angles, not a continuous micro-difference),
    // fading out as the turn completes so the last sliver does
    // not skew off-screen.
    final fade = math.sin(progress.clamp(0.0, 1.0) * math.pi);
    final offset = slant * 0.13 * _w * fade;
    return centre + offset * (1 - 2 * v);
  }

  /// Corner line x at [v]: the flap's free edge — the page's
  /// right edge reflected across the fold line, so the mirrored
  /// back meets the paper edge exactly even when slanted.
  double cornerXAt(double v) {
    final top = _reflect(Offset(_w, 0));
    final bottom = _reflect(Offset(_w, _h));
    return top.dx + (bottom.dx - top.dx) * v;
  }

  Offset _reflect(Offset point) =>
      MatrixUtils.transformPoint(flapTransform, point);

  /// Flat front region of the turning page: the page rect
  /// clipped to the left of the corner line. Half-plane
  /// clipping, not a four-point polygon (1.0.24): at extreme
  /// slant mid-turn the corner line exits the left edge, and
  /// the naive polygon self-intersects into a bow-tie whose
  /// winding paints flap territory as front.
  Path get frontPath {
    final a = cornerXAt(0);
    final b = cornerXAt(1);
    // Signed distance-like value: <= 0 is left of the line.
    double side(Offset p) => p.dx - (a + (b - a) * (p.dy / _h));
    return _polygonPath(
      _clipPolygon(
        const [
          Offset.zero,
          Offset(1, 0),
          Offset(1, 1),
          Offset(0, 1),
        ].map((p) => Offset(p.dx * _w, p.dy * _h)).toList(),
        side,
      ),
    );
  }

  /// Paper-back flap: between corner line and fold line, with a
  /// slight convex bulge on the free edge so it reads as curved
  /// paper rather than a flat strip. Sampled and clipped to the
  /// page rect so a corner line outside the page (extreme
  /// slant) cannot paint past the edge.
  Path get flapPath {
    final bulge = math.min(_travel, _w - _travel) * 0.06;
    final start = Offset(cornerXAt(0), 0);
    final control = Offset(cornerXAt(0.5) - bulge, _h / 2);
    final end = Offset(cornerXAt(1), _h);
    final points = <Offset>[
      for (var i = 0; i <= 8; i++) _quadratic(start, control, end, i / 8),
      Offset(foldXAt(1), _h),
      Offset(foldXAt(0), 0),
    ];
    return _polygonPath(_clipToRect(points));
  }

  /// Revealed region of the next page: right of the fold line,
  /// clipped to the page rect.
  Path get revealedPath {
    return _polygonPath(
      _clipToRect([
        Offset(foldXAt(0), 0),
        Offset(_w, 0),
        Offset(_w, _h),
        Offset(foldXAt(1), _h),
      ]),
    );
  }

  Offset _quadratic(Offset a, Offset c, Offset b, double t) {
    final u = 1 - t;
    return Offset(
      u * u * a.dx + 2 * u * t * c.dx + t * t * b.dx,
      u * u * a.dy + 2 * u * t * c.dy + t * t * b.dy,
    );
  }

  Path _polygonPath(List<Offset> points) {
    final path = Path();
    if (points.isEmpty) return path;
    path.moveTo(points.first.dx, points.first.dy);
    for (final p in points.skip(1)) {
      path.lineTo(p.dx, p.dy);
    }
    return path..close();
  }

  /// Sutherland–Hodgman clip keeping the side where
  /// [side] <= 0.
  List<Offset> _clipPolygon(List<Offset> points, double Function(Offset) side) {
    var result = points;
    final clipped = <Offset>[];
    for (var i = 0; i < result.length; i++) {
      final current = result[i];
      final previous = result[(i + result.length - 1) % result.length];
      final currentSide = side(current);
      final previousSide = side(previous);
      if (currentSide <= 0) {
        if (previousSide > 0) {
          final t = previousSide / (previousSide - currentSide);
          clipped.add(Offset.lerp(previous, current, t)!);
        }
        clipped.add(current);
      } else if (previousSide <= 0) {
        final t = previousSide / (previousSide - currentSide);
        clipped.add(Offset.lerp(previous, current, t)!);
      }
    }
    result = clipped;
    return result;
  }

  List<Offset> _clipToRect(List<Offset> points) {
    var result = _clipPolygon(points, (p) => -p.dx);
    result = _clipPolygon(result, (p) => p.dx - _w);
    result = _clipPolygon(result, (p) => -p.dy);
    result = _clipPolygon(result, (p) => p.dy - _h);
    return result;
  }

  /// Reflection across the fold line, as a matrix mapping the
  /// turning page onto its paper back. The fold line passes
  /// through (foldXAt(0.5), h/2) with direction from the slant.
  Matrix4 get flapTransform {
    final top = Offset(foldXAt(0), 0);
    final bottom = Offset(foldXAt(1), _h);
    final dir = bottom - top;
    final len = dir.distance;
    final ux = dir.dx / len;
    final uy = dir.dy / len;
    // Reflection across a line with unit direction u through
    // point c: x' = R x + (c - R c), R = [[2ux²-1, 2uxuy],
    // [2uxuy, 2uy²-1]].
    final r00 = 2 * ux * ux - 1;
    final r01 = 2 * ux * uy;
    final r11 = 2 * uy * uy - 1;
    final cx = foldXAt(0.5);
    final cy = _h / 2;
    final tx = cx - (r00 * cx + r01 * cy);
    final ty = cy - (r01 * cx + r11 * cy);
    return Matrix4(
      r00,
      r01,
      0,
      0, //
      r01,
      r11,
      0,
      0, //
      0,
      0,
      1,
      0, //
      tx,
      ty,
      0,
      1,
    );
  }

  /// Shadow cast by the flap onto the revealed page, hugging the
  /// fold line on its right side. Width/alpha peak mid-turn.
  Path get foldShadowPath {
    final width = 0.05 * _w * math.sin(progress.clamp(0.0, 1.0) * math.pi);
    return Path()
      ..moveTo(foldXAt(0), 0)
      ..lineTo(foldXAt(0) + width, 0)
      ..lineTo(foldXAt(1) + width, _h)
      ..lineTo(foldXAt(1), _h)
      ..close();
  }

  double get foldShadowAlpha =>
      0.28 * math.sin(progress.clamp(0.0, 1.0) * math.pi);
}

/// Grab zone by pointer-down height (1.0.24): the page is split
/// in thirds — right-top / right-middle / right-bottom grabs fold
/// at three clearly different angles （上斜折 / 近直折 / 下斜折）.
/// Discrete on purpose: the old continuous (v-0.5)*2 made a grab
/// at 40% and one at 60% nearly indistinguishable.
enum CurlGrabZone { top, middle, bottom }

CurlGrabZone curlGrabZoneForY(double yFraction) {
  final v = yFraction.clamp(0.0, 1.0);
  if (v < 1 / 3) return CurlGrabZone.top;
  if (v > 2 / 3) return CurlGrabZone.bottom;
  return CurlGrabZone.middle;
}

/// Discrete slant for a forward turn grabbed at [yFraction].
double curlSlantForGrabY(double yFraction) =>
    switch (curlGrabZoneForY(yFraction)) {
      CurlGrabZone.top => -1.0,
      CurlGrabZone.middle => 0.0,
      CurlGrabZone.bottom => 1.0,
    };

/// Slant for a turn in [direction] grabbed at [yFraction]:
/// forward follows the grab zone; backward always unrolls from
/// the top-left corner （左上卷回）, whatever height the left-side
/// tap/drag started at.
double curlSlantForTurn({required int direction, required double yFraction}) =>
    direction < 0 ? -1.0 : curlSlantForGrabY(yFraction);

/// Whether re-aiming the slant at fractional page [page] cannot
/// snap the fold: only at (near) an integer landing, where the
/// slant fade sin(q*pi) is ~0. Mid-turn the slant is latched.
bool curlSlantMayChange(double page) {
  final frac = page - page.floor();
  return frac < 0.02 || frac > 0.98;
}

/// Which page curls and which is revealed in a cross-chapter
/// simulation turn, and the curl progress q for it (1.0.24).
/// Forward: the outgoing chapter's last page curls away
/// (q = transition fraction) revealing the incoming first page.
/// Backward: the incoming chapter's last page unrolls over the
/// outgoing first page — the same geometry run in reverse
/// (q = 1 - fraction), so the fold travels left-to-right and
/// the page lands flat at fraction 1.
class CurlCrossChapterPlan {
  const CurlCrossChapterPlan({
    required this.progress,
    required this.curlingIsOutgoing,
  });

  /// Curl geometry progress q in [0, 1].
  final double progress;

  /// True forward (outgoing page curls, incoming revealed);
  /// false backward (incoming page curls/unrolls, outgoing
  /// revealed beneath it).
  final bool curlingIsOutgoing;
}

/// Plan for the animated cross-chapter transition at eased
/// fraction [transition] (0 = outgoing flat, 1 = incoming flat).
CurlCrossChapterPlan curlChapterPlan({
  required int direction,
  required double transition,
}) {
  final t = transition.clamp(0.0, 1.0);
  return direction >= 0
      ? CurlCrossChapterPlan(progress: t, curlingIsOutgoing: true)
      : CurlCrossChapterPlan(progress: 1 - t, curlingIsOutgoing: false);
}

/// Plan for the boundary finger-follow drag at displacement
/// fraction [dispFraction] of the width. Identical mapping to
/// [curlChapterPlan], so a committing drag hands over to the
/// animated transition at the same q with no visual jump.
CurlCrossChapterPlan curlBoundaryPlan({
  required int direction,
  required double dispFraction,
}) => curlChapterPlan(direction: direction, transition: dispFraction);

/// Page corner that starts a long-press free drag (1.0.24):
/// right-top / right-bottom turn forward, left-top turns back.
/// Everywhere else long-press keeps meaning text selection.
enum CurlCorner {
  topRight(1),
  bottomRight(1),
  topLeft(-1);

  const CurlCorner(this.direction);

  /// Turn direction this corner drags towards.
  final int direction;
}

/// Corner zone hit-test, in viewport coordinates. Zones are
/// deliberately corner-limited (<=120dp wide, <=160dp tall, and
/// at most a third of the page each way) so long-press selection
/// keeps the rest of the page, including the left-bottom corner.
CurlCorner? curlCornerAt(Offset point, Size size) {
  if (size.width <= 0 || size.height <= 0) return null;
  final zoneW = math.min(120.0, size.width / 3);
  final zoneH = math.min(160.0, size.height / 3);
  final top = point.dy <= zoneH;
  final bottom = point.dy >= size.height - zoneH;
  if (point.dx >= size.width - zoneW) {
    if (top) return CurlCorner.topRight;
    if (bottom) return CurlCorner.bottomRight;
  }
  if (point.dx <= zoneW && top) return CurlCorner.topLeft;
  return null;
}

/// Free-drag mapping (1.0.24): finger position -> turn progress
/// + slant. Progress is the completion fraction of the turn:
/// the grabbed corner follows the finger, and the corner line
/// sits one travel-width left of the fold, so a finger travel
/// of dx moves q by dx / (2 * width) — dragging the corner to
/// the opposite edge reads q ~= 0.5, past which release
/// completes the turn. Slant follows finger height
/// continuously (top -1, middle 0, bottom 1, reaching the
/// extremes before the very edge so the fold visibly tilts
/// while the finger is still on the page).
({double progress, double slant}) curlCornerDragMapping({
  required CurlCorner corner,
  required Offset grab,
  required Offset finger,
  required Size size,
}) {
  final travel = corner.direction > 0
      ? grab.dx - finger.dx
      : finger.dx - grab.dx;
  final progress = size.width <= 0
      ? 0.0
      : (travel / (2 * size.width)).clamp(0.0, 0.65);
  final slant = size.height <= 0
      ? 0.0
      : ((finger.dy / size.height - 0.5) * 2.4).clamp(-1.0, 1.0);
  return (progress: progress, slant: slant);
}

/// Release judgement for a corner free drag: complete past
/// ~30% progress, or on a clear outward fling ([velocity] in
/// progress/second towards completion); a clear inward fling
/// springs back even from past the threshold.
bool curlReleaseCompletes({
  required double progress,
  required double velocity,
}) {
  if (velocity <= -1.4) return false;
  if (progress >= 0.30) return true;
  return progress >= 0.07 && velocity >= 0.85;
}

/// The turning page rendered mid-curl: flat front + mirrored
/// paper back with cylindrical shading. [page] is the complete
/// page widget (background + body + header/footer) laid out at
/// viewport size; it is drawn twice under clips.
class CurlingPage extends StatelessWidget {
  const CurlingPage({
    super.key,
    required this.page,
    required this.geometry,
    required this.paperColor,
  });

  final Widget page;
  final PageCurlGeometry geometry;

  /// Opaque paper colour for the back side base (the mirrored
  /// page shows through under a translucent wash of this).
  final Color paperColor;

  @override
  Widget build(BuildContext context) {
    final g = geometry;
    return Stack(
      fit: StackFit.expand,
      children: [
        // Flat front, left of the corner line.
        ClipPath(
          clipper: _PathClipper(g.frontPath),
          child: RepaintBoundary(child: page),
        ),
        // Paper back: the same page reflected across the fold,
        // clipped to the flap. A translucent paper wash + a
        // fold-darkening gradient sell the cylinder curvature;
        // mirrored text remains visible through it （背面透字）.
        ClipPath(
          clipper: _PathClipper(g.flapPath),
          child: Stack(
            fit: StackFit.expand,
            children: [
              Transform(
                transform: g.flapTransform,
                child: RepaintBoundary(child: page),
              ),
              ColoredBox(color: paperColor.withValues(alpha: 0.55)),
              DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.centerLeft,
                    end: Alignment.centerRight,
                    colors: [
                      Colors.black.withValues(alpha: 0.22),
                      Colors.white.withValues(alpha: 0.10),
                      Colors.black.withValues(alpha: 0.30),
                    ],
                    stops: const [0.0, 0.55, 1.0],
                  ),
                ),
              ),
            ],
          ),
        ),
        // Fold shadow on the revealed page + a soft shadow under
        // the flap's free edge onto the flat front.
        CustomPaint(painter: _CurlShadowPainter(g)),
      ],
    );
  }
}

class _CurlShadowPainter extends CustomPainter {
  const _CurlShadowPainter(this.g);

  final PageCurlGeometry g;

  @override
  void paint(Canvas canvas, Size size) {
    if (g.foldShadowAlpha <= 0.01) return;
    final paint = Paint()
      ..color = Colors.black.withValues(alpha: g.foldShadowAlpha)
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6);
    canvas.drawPath(g.foldShadowPath, paint);
    // Free-edge shadow: thin blurred line along the corner line.
    final edge = Paint()
      ..color = Colors.black.withValues(alpha: g.foldShadowAlpha * 0.7)
      ..strokeWidth = 5
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5);
    canvas.drawLine(
      Offset(g.cornerXAt(0), 0),
      Offset(g.cornerXAt(1), size.height),
      edge,
    );
  }

  @override
  bool shouldRepaint(_CurlShadowPainter old) =>
      old.g.progress != g.progress || old.g.slant != g.slant;
}

class _PathClipper extends CustomClipper<Path> {
  const _PathClipper(this.path);

  final Path path;

  @override
  Path getClip(Size size) => path;

  @override
  bool shouldReclip(_PathClipper old) => old.path != path;
}

/// Clips a widget to the revealed region right of the fold.
class CurlRevealedClip extends StatelessWidget {
  const CurlRevealedClip({
    super.key,
    required this.geometry,
    required this.child,
  });

  final PageCurlGeometry geometry;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ClipPath(clipper: _PathClipper(geometry.revealedPath), child: child);
  }
}
