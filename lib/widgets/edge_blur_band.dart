import 'dart:ui' as ui;

import 'package:flutter/material.dart' show Easing;
import 'package:flutter/widgets.dart';

/// Full-width progressive background blur at a screen edge (behind the
/// status bar at the top, behind the gesture/navigation bar at the
/// bottom), in the style of the Muse / Apple / Google edge fades.
///
/// This is deliberately *not* a control surface: floating controls in this
/// app are solid, and page headers/footers are layered above the band so
/// they stay crisp. The band is always on — it does not wait for any menu
/// to be summoned — and content scrolling or paging underneath it melts
/// gradually instead of hitting a hard boundary.
///
/// How the progressive blur is built: two stacked [BackdropFilter]
/// layers. The widest layer covers the whole band with a gentle sigma;
/// the layer above it is shorter (closer to the edge) and stronger, so
/// blur increases towards the edge in a step that is then smoothed by a
/// [ShaderMask] gradient on every layer (fully present at the edge,
/// fading to nothing at the layer's inner end), and a background-tint
/// gradient on top fades the whole band into
/// the page colour. The band sits in its own [RepaintBoundary] so the
/// filters do not force the content underneath to repaint.
///
/// Suspend/resume (1.0.15, retuned 1.0.16): while content scrolls/pages
/// underneath, [blurEnabled] is false and the band paints only the tint
/// gradient (zero backdrop passes — the heat/frame fix, unchanged).
/// When blur returns it must not hard-cut back in: over a saturated
/// blue cover the two sigma layers switching on in one frame read as a
/// flash. 1.0.15 faded sigma in over 220ms easeOutCubic and still
/// flashed on device: that curve spends 58% of the fade in its first
/// quarter (55ms), and the layers' tint stacked *on top of* the
/// resident tint, so total edge brightness moved one way for the whole
/// resume. 1.0.16 therefore (a) stretches the resume to
/// [restoreDuration] on the framework [Easing.standard] token (zero
/// initial slope, so no first-frame jump), and (b) cross-fades the
/// resident tint against the layers' tint ([residentTintAlpha]) so
/// total edge tint — hence edge brightness over a flat cover — is
/// constant at every progress value, including the suspended state.
/// Suspending drops the layers instantly so scrolling never pays for
/// the animation, and the resident tint compensates in the same frame,
/// so the scrolling edge already looks like the resting edge. Shared
/// by the shelf and the reader, so both edges resume the same way.
class EdgeBlurBand extends StatefulWidget {
  const EdgeBlurBand({
    super.key,
    required this.fromTop,
    required this.tint,
    this.isDark = false,
    this.blurEnabled = true,
  });

  /// True for the top (status bar) band, false for the bottom band.
  final bool fromTop;

  /// Base colour the edge fades into (usually the page/scaffold background).
  final Color tint;
  final bool isDark;

  /// False while pages are sliding underneath (1.0.13): the band
  /// drops both [BackdropFilter] layers and paints only the tint
  /// gradient, so a page turn costs zero backdrop re-blur per
  /// frame (the 1.0.12 three-party blocking opinion: four resident
  /// backdrop passes re-blurring every frame of a turn). The
  /// gradient alone keeps the edge melt; blur returns ~200-400ms
  /// after the page settles (1.0.14: 140ms re-armed the backdrop
  /// passes between consecutive turns), fading in over
  /// [restoreDuration] instead of hard-cutting (1.0.15), with the
  /// resident tint cross-fading against it (1.0.16).
  final bool blurEnabled;

  /// Blur resume fade (1.0.19 unified 250ms): long enough that the
  /// per-frame sigma step stays small on [Easing.standard] (max
  /// Δt≈0.16/frame at 60fps, vs easeOutCubic's 58%-in-55ms front
  /// load), short enough that the edge is fully blurred before
  /// the eye settles on it. Runs only on the false→true edge.
  static const restoreDuration = Duration(
    milliseconds: 250,
  ); // unified 250ms (1.0.19)

  /// (sigma, heightFactor, tintAlpha) per blur layer, widest/weakest
  /// first. See the layer-count history on [_EdgeBlurBandState].
  static const _layers = <(double, double, double)>[
    (16, 1.00, 0.26),
    (40, 0.50, 0.42),
  ];

  /// Resident tint edge alpha at rest (full blur), by brightness.
  static const _residentAlphaLight = 0.52;
  static const _residentAlphaDark = 0.62;

  /// Layer tint boost in dark mode (the tint is dark there, so the
  /// layers need slightly more of it for the same melt).
  static const _darkTintBoost = 1.12;

  /// Edge alpha of the resident tint gradient at resume [progress]
  /// `t` (already eased, 0 = suspended / resume start, 1 = rest).
  ///
  /// Cross-fade formula (1.0.16). At the edge itself every gradient
  /// is at full strength and both layers are present, so the layers'
  /// tint alphas `aᵢ` (dark-boosted) and the resident alpha `R`
  /// stack as ordinary source-over:
  ///
  ///     total(t) = 1 − (1 − R(t)) · Πᵢ (1 − aᵢ·t)
  ///
  /// (each layer's tint scales with `t` in build). Holding the
  /// resting total `total(1) = 1 − (1 − R₀) · Πᵢ (1 − aᵢ)` constant
  /// and solving for `R`:
  ///
  ///     R(t) = 1 − (1 − R₀) · Πᵢ (1 − aᵢ) / Πᵢ (1 − aᵢ·t)
  ///
  /// Endpoints: `R(1) = R₀` (0.52 light / 0.62 dark, the pre-1.0.16
  /// resident alpha) and `R(0) = 1 − (1 − R₀)(1 − a₁)(1 − a₂)`, the
  /// equivalent stacked alpha of resident + both layers (0.794 light
  /// / 0.857 dark). So the suspended band — resident gradient only —
  /// carries exactly the resting edge tint: the scrolling edge is no
  /// darker/paler than the resting edge, it just isn't blurred, and
  /// resume only trades resident tint for layer tint + sigma.
  ///
  /// Away from the edge the same solve runs per gradient position:
  /// at band fraction `y` (from the edge) the resident rest alpha
  /// is `R₀·g(y)` and each layer's effective tint is
  /// `aᵢ·g(y/hᵢ)·m(y/hᵢ)` (tint shape `g`, mask shape `m`, layer
  /// height `hᵢ`), so `R(y, t)` holds `total(y, t)` at its resting
  /// value at every solved stop. The resident gradient carries
  /// stops at y = 0/.25/.5/.75/1 ([_residentStops]); at t=1 they
  /// reproduce the original three-stop gradient exactly (the extra
  /// stops lie on its linear segments), so the resting look is
  /// unchanged. Residual approximation: linear interpolation
  /// between stops, and the mask×tint product model of a layer's
  /// effective alpha (the real composite also involves the backdrop
  /// pass). A single edge-alpha cross-fade measured 6.1/255
  /// first-to-last luma drift mid-band over saturated blue; the
  /// profile solve is pinned by pixel probe to ≤6/255 both per
  /// frame and first-to-last (fix_1_0_16_blur_test). Per-frame
  /// resident step at 60fps peaks at |ΔR|≈0.031 (light, at the
  /// edge) early in the ease, but total tint alpha does not move —
  /// only its split between layers changes.
  @visibleForTesting
  static double residentTintAlpha({
    required double progress,
    required bool isDark,
    double bandFraction = 0,
  }) {
    final t = progress.clamp(0.0, 1.0);
    final y = bandFraction.clamp(0.0, 1.0);
    final boost = isDark ? _darkTintBoost : 1.0;
    final base =
        (isDark ? _residentAlphaDark : _residentAlphaLight) * _tintShape(y);
    var unTintedAtRest = 1 - base;
    var unTintedLayersNow = 1.0;
    for (final (_, heightFactor, tintAlpha) in _layers) {
      final layerY = y / heightFactor;
      final effective = layerY >= 1
          ? 0.0
          : tintAlpha * boost * _tintShape(layerY) * _maskShape(layerY);
      unTintedAtRest *= 1 - effective;
      unTintedLayersNow *= 1 - effective * t;
    }
    return 1 - unTintedAtRest / unTintedLayersNow;
  }

  /// Band fractions (from the edge) at which the resident tint
  /// profile is solved exactly; the gradient interpolates linearly
  /// between them.
  static const _residentStops = <double>[0, 0.25, 0.5, 0.75, 1];

  /// Tint-gradient shape: 1 at the edge, 0.38 at mid-band, 0 at the
  /// inner end — the stops the tint gradient has always used — as a
  /// function of fraction-from-edge.
  static double _tintShape(double y) =>
      y <= 0.5 ? 1 - 1.24 * y : 0.76 * (1 - y);

  /// ShaderMask shape: fully present to 0.45, then linear to 0 at
  /// the layer's inner end.
  static double _maskShape(double y) =>
      y <= 0.45 ? 1 : (1 - (y - 0.45) / 0.55).clamp(0.0, 1.0);

  @override
  State<EdgeBlurBand> createState() => _EdgeBlurBandState();
}

class _EdgeBlurBandState extends State<EdgeBlurBand>
    with SingleTickerProviderStateMixin {
  // Layer count history for EdgeBlurBand._layers:
  // 1.0.4: three stronger layers instead of four weaker ones.
  // 1.0.5 audit rejected cutting to two without device frame data.
  // 1.0.11: the user reports severe in-reader frame drops on device;
  // the two bands are the only always-on backdrop filters and they
  // re-blur on every frame a page slides underneath (six backdrop
  // passes over ~40% of the screen height at sigma up to 52). That
  // is the device evidence the 1.0.5 audit was waiting for, so the
  // band drops to two layers (four passes app-wide, max sigma 40)
  // and the reader shrinks the melt extension 72→48dp. The
  // ShaderMask gradient on each layer already smooths the sigma
  // step, and tint alphas rise slightly so the edge melt keeps its
  // strength. BackdropGroup sharing was checked and rejected: the
  // framework docs say overlapping backdrop filters must not share
  // a backdrop key (only one would apply in the overlap), and these
  // layers overlap by design.

  // Note: no saturation lift — Flutter's ImageFilter has no colour
  // matrix (matrix() is a spatial transform), and wrapping the filter in
  // a ColorFiltered disables the backdrop blur entirely (verified by a
  // pixel probe). The tint gradient below compensates for the washed-out
  // look instead; a true saturation pass would need an Impeller-only
  // fragment shader, which cannot be verified in this environment.
  // Full-strength filters are created once (1.0.14); only the
  // 400ms resume fade allocates intermediate sigmas.
  static final _filters = <double, ui.ImageFilter>{
    for (final (sigma, _, _) in EdgeBlurBand._layers)
      sigma: ui.ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
  };

  late final AnimationController _restore = AnimationController(
    vsync: this,
    duration: EdgeBlurBand.restoreDuration,
    value: widget.blurEnabled ? 1 : 0,
  );

  @override
  void didUpdateWidget(EdgeBlurBand oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.blurEnabled == oldWidget.blurEnabled) return;
    if (widget.blurEnabled) {
      // Resume: fade sigma in from nothing, then stop.
      _restore.forward(from: 0);
    } else {
      // Suspend: drop instantly so scrolling pays zero backdrop
      // cost from the first frame (1.0.13 heat/frame fix). The
      // resident tint compensation keys off the same progress
      // value, so it is fully in effect on this very frame —
      // no brightness step at suspend either (1.0.16).
      _restore.stop();
      _restore.value = 0;
    }
  }

  @override
  void dispose() {
    _restore.dispose();
    super.dispose();
  }

  LinearGradient _maskGradient() => LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: widget.fromTop
        ? const [Color(0xFFFFFFFF), Color(0xFFFFFFFF), Color(0x00000000)]
        : const [Color(0x00000000), Color(0xFFFFFFFF), Color(0xFFFFFFFF)],
    stops: const [0, 0.45, 1],
  );

  LinearGradient _tintGradient(double edgeAlpha) {
    final edge = widget.tint.withValues(alpha: edgeAlpha);
    final mid = widget.tint.withValues(alpha: edgeAlpha * 0.38);
    final clear = widget.tint.withValues(alpha: 0);
    return LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: widget.fromTop ? [edge, mid, clear] : [clear, mid, edge],
      stops: const [0, 0.5, 1],
    );
  }

  /// Resident tint gradient at resume progress [t]: profile-solved
  /// alphas at [EdgeBlurBand._residentStops] (see
  /// [EdgeBlurBand.residentTintAlpha]), flipped for the bottom band.
  LinearGradient _residentGradient(double t) {
    final alphas = [
      for (final y in EdgeBlurBand._residentStops)
        EdgeBlurBand.residentTintAlpha(
          progress: t,
          isDark: widget.isDark,
          bandFraction: y,
        ),
    ];
    final ordered = widget.fromTop ? alphas : alphas.reversed.toList();
    return LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [
        for (final alpha in ordered) widget.tint.withValues(alpha: alpha),
      ],
      stops: EdgeBlurBand._residentStops,
    );
  }

  @override
  Widget build(BuildContext context) {
    final align = widget.fromTop ? Alignment.topCenter : Alignment.bottomCenter;
    return ExcludeSemantics(
      child: IgnorePointer(
        child: RepaintBoundary(
          child: ClipRect(
            child: AnimatedBuilder(
              animation: _restore,
              builder: (context, _) {
                // Framework M3 standard easing (1.0.16, replacing
                // easeOutCubic): zero initial slope, so sigma and
                // layer tint start from rest instead of jumping.
                final t = Easing.standard.transform(_restore.value);
                return Stack(
                  fit: StackFit.expand,
                  children: [
                    if (widget.blurEnabled && t > 0)
                      for (final (sigma, heightFactor, tintAlpha)
                          in EdgeBlurBand._layers)
                        Align(
                          alignment: align,
                          child: FractionallySizedBox(
                            heightFactor: heightFactor,
                            widthFactor: 1,
                            child: ShaderMask(
                              blendMode: BlendMode.dstIn,
                              shaderCallback: (rect) =>
                                  _maskGradient().createShader(rect),
                              child: BackdropFilter(
                                filter: t >= 1
                                    ? _filters[sigma]!
                                    : ui.ImageFilter.blur(
                                        sigmaX: sigma * t,
                                        sigmaY: sigma * t,
                                      ),
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    gradient: _tintGradient(
                                      tintAlpha *
                                          (widget.isDark
                                              ? EdgeBlurBand._darkTintBoost
                                              : 1.0) *
                                          t,
                                    ),
                                  ),
                                  child: const SizedBox.expand(),
                                ),
                              ),
                            ),
                          ),
                        ),
                    // Final background-colour fade over the whole band, so the
                    // edge itself melts into the page colour. Its alpha
                    // cross-fades against the layers' tint (1.0.16):
                    // compensated up while suspended/resuming, back to
                    // the resting 0.52/0.62 at full blur — see
                    // EdgeBlurBand.residentTintAlpha.
                    DecoratedBox(
                      decoration: BoxDecoration(gradient: _residentGradient(t)),
                      child: const SizedBox.expand(),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
