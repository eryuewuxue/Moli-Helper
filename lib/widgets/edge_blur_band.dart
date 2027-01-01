import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart' show Easing;
import 'package:flutter/widgets.dart';

import '../core/liquid_glass.dart';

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

/// Settled single layer (batch115, performance phase 2). A static
/// snapshot of the blurred backdrop was probed and rejected: the band
/// is an overlay sibling and does not own the content underneath, and
/// capturing the band's own [RepaintBoundary] loses the backdrop
/// entirely (pixel probe: band-only capture is translucent grey,
/// alpha 195/68 at edge/mid-band, where the real scene is opaque
/// blue-tinted -- [BackdropFilter] reads what was painted *before*
/// it, outside the boundary). Capturing the whole page instead would
/// need every caller restructured around a content boundary plus an
/// invalidation signal for async cover loads / progress ticks under
/// the band, which does not exist; a stale snapshot would show old
/// content at the edge. Equivalent cost cut instead: after blur has
/// been continuously restored for [settleDelay], the two layers morph
/// over [morphDuration] into one full-height layer (sigma
/// [settledSigma], tint = the two layers' combined alpha), so a local
/// repaint under a resting band costs one backdrop pass per band (two
/// app-wide, 1.0 band-area) instead of two per band (four app-wide,
/// 1.5 band-area). The resident-tint solve generalises over the
/// morph, so total edge tint is constant at every solved stop
/// through resume *and* morph; band height, gradient stops and melt
/// shape are unchanged, and because it is still a live backdrop,
/// content changes underneath are reflected immediately -- there is
/// no snapshot to go stale. Suspending, or a
/// tint/brightness/direction/size change, drops back to the exact
/// two-layer form and re-arms the settle timer. Resume and morph
/// progress are quantised ([resumeSteps]/[morphSteps]) and every
/// [ui.ImageFilter]/gradient is served from a pre-generated cache, so
/// at 120Hz frames inside one step rebuild identical render objects
/// and do not re-run the backdrop pass, and no frame allocates a
/// fresh filter or gradient.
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

  /// How long blur must stay continuously restored before the two
  /// layers morph into the settled single layer (batch115). Long
  /// enough that scroll-stop/start cycles and menu summon/dismiss
  /// (reader/comic chrome) keep the exact two-layer look, short
  /// enough that an idle shelf/reader drops to one pass per band.
  static const settleDelay = Duration(milliseconds: 650);

  /// Two-layer -> settled-single-layer morph (batch115). Sigma and
  /// tint interpolate while the resident solve holds total tint
  /// constant, so the merge has no brightness step; only the blur
  /// profile itself eases from progressive to single-sigma.
  static const morphDuration = Duration(milliseconds: 240);

  /// Sigma of the settled single layer: between the wide layer's 16
  /// and the edge-effective ~43 of the stacked pair, weighted to the
  /// mid-band where the melt is visible (at the edge itself total
  /// tint is 0.79-0.86 opaque, so sigma there barely shows). Pinned
  /// by the batch115 pixel probe against the two-layer form.
  static const settledSigma = 28.0;

  /// Quantisation steps for resume/morph progress (batch115): one
  /// step per ~15.6ms / 20ms, so 60Hz sees the same cadence as
  /// before and 120Hz frames inside a step are render-identical.
  static const resumeSteps = 16;
  static const morphSteps = 12;

  @visibleForTesting
  static double quantizeResume(double t) => t <= 0
      ? 0
      : t >= 1
      ? 1
      : (t * resumeSteps).ceil() / resumeSteps;

  @visibleForTesting
  static double quantizeMorph(double m) =>
      (m.clamp(0.0, 1.0) * morphSteps).round() / morphSteps;

  /// Combined tint alpha of the two layers (source-over), dark-boost
  /// included: the settled layer carries exactly this, so the
  /// resident alpha at the edge is unchanged by the morph.
  @visibleForTesting
  static double settledTintAlpha({required bool isDark}) {
    final boost = isDark ? _darkTintBoost : 1.0;
    var unTinted = 1.0;
    for (final (_, _, tintAlpha) in _layers) {
      unTinted *= 1 - tintAlpha * boost;
    }
    return 1 - unTinted;
  }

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
    double morph = 0,
  }) {
    final t = progress.clamp(0.0, 1.0);
    final y = bandFraction.clamp(0.0, 1.0);
    final base =
        (isDark ? _residentAlphaDark : _residentAlphaLight) * _tintShape(y);
    // Resting total tint is defined by the original two-layer form;
    // the morph only redistributes it between layers and resident.
    final (restWide, restStrong) = _effectiveLayerAlphas(
      morph: 0,
      isDark: isDark,
      bandFraction: y,
    );
    final unTintedAtRest = (1 - base) * (1 - restWide) * (1 - restStrong);
    final (wide, strong) = _effectiveLayerAlphas(
      morph: morph,
      isDark: isDark,
      bandFraction: y,
    );
    final unTintedLayersNow = (1 - wide * t) * (1 - strong * t);
    return 1 - unTintedAtRest / unTintedLayersNow;
  }

  /// Effective tint alpha of each layer at band fraction [bandFraction]
  /// and morph [morph] (0 = original pair, 1 = settled single layer,
  /// where the strong layer's mask has faded to nothing). Model of a
  /// layer's composite alpha: tint x tint-gradient shape x mask shape,
  /// as in the 1.0.16 solve. The wide layer's tint interpolates to
  /// [settledTintAlpha]; the strong layer fades via its mask scale.
  static (double, double) _effectiveLayerAlphas({
    required double morph,
    required bool isDark,
    required double bandFraction,
  }) {
    final m = morph.clamp(0.0, 1.0);
    final y = bandFraction.clamp(0.0, 1.0);
    final boost = isDark ? _darkTintBoost : 1.0;
    final wideTint = ui.lerpDouble(
      _layers[0].$3 * boost,
      settledTintAlpha(isDark: isDark),
      m,
    )!;
    final wide = wideTint * _tintShape(y) * _maskShape(y);
    final strongY = y / _layers[1].$2;
    final strong = strongY >= 1
        ? 0.0
        : _layers[1].$3 *
              boost *
              (1 - m) *
              _tintShape(strongY) *
              _maskShape(strongY);
    return (wide, strong);
  }

  /// Total stacked tint alpha (resident + layers) at a band fraction:
  /// constant across resume progress and morph by construction of
  /// [residentTintAlpha]; pinned by batch115 tests.
  @visibleForTesting
  static double totalTintAlpha({
    required double progress,
    required bool isDark,
    double bandFraction = 0,
    double morph = 0,
  }) {
    final t = progress.clamp(0.0, 1.0);
    final resident = residentTintAlpha(
      progress: t,
      isDark: isDark,
      bandFraction: bandFraction,
      morph: morph,
    );
    final (wide, strong) = _effectiveLayerAlphas(
      morph: morph,
      isDark: isDark,
      bandFraction: bandFraction,
    );
    return 1 - (1 - resident) * (1 - wide * t) * (1 - strong * t);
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

  // --- Pre-generated filter / gradient caches (batch115) ---
  // Every sigma the quantised resume/morph can produce is generated
  // once up front; gradients are keyed by their quantised inputs.
  // Caches are bounded: tint colours vary by page/palette, so the
  // gradient caches clear wholesale past a small cap rather than
  // growing for the life of the process.
  static final _filterCache = <double, ui.ImageFilter>{
    for (var k = 1; k <= resumeSteps; k++)
      _layers[0].$1 * k / resumeSteps: ui.ImageFilter.blur(
        sigmaX: _layers[0].$1 * k / resumeSteps,
        sigmaY: _layers[0].$1 * k / resumeSteps,
      ),
    for (var k = 1; k <= resumeSteps; k++)
      _layers[1].$1 * k / resumeSteps: ui.ImageFilter.blur(
        sigmaX: _layers[1].$1 * k / resumeSteps,
        sigmaY: _layers[1].$1 * k / resumeSteps,
      ),
    for (var sigma = _layers[0].$1 + 1; sigma <= settledSigma; sigma += 1)
      sigma: ui.ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
  };

  @visibleForTesting
  static ui.ImageFilter debugFilterForSigma(double sigma) {
    final key = (sigma * 4).round() / 4;
    return _filterCache.putIfAbsent(
      key,
      () => ui.ImageFilter.blur(sigmaX: key, sigmaY: key),
    );
  }

  @visibleForTesting
  static int get debugFilterCacheSize => _filterCache.length;

  static final _maskGradients = <(bool, int), LinearGradient>{};
  static final _tintGradients = <(Color, int, bool), LinearGradient>{};
  static final _residentGradients =
      <(Color, bool, bool, int, int), LinearGradient>{};

  @visibleForTesting
  static int get debugGradientCacheSize =>
      _maskGradients.length + _tintGradients.length + _residentGradients.length;

  /// Mask gradient at alpha scale [alphaStep]/[morphSteps] (the
  /// strong layer's mask fades out over the morph; the wide layer
  /// always uses the full step).
  static LinearGradient _maskGradient(bool fromTop, int alphaStep) {
    return _maskGradients.putIfAbsent((fromTop, alphaStep), () {
      final full = Color.fromRGBO(255, 255, 255, alphaStep / morphSteps);
      const clear = Color(0x00000000);
      return LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: fromTop ? [full, full, clear] : [clear, full, full],
        stops: const [0, 0.45, 1],
      );
    });
  }

  /// Layer tint gradient; [edgeAlpha] is quantised to 1/4096 for the
  /// cache key and the colours alike (sub-perceptual, exact reuse).
  static LinearGradient _tintGradient(
    Color tint,
    double edgeAlpha,
    bool fromTop,
  ) {
    final alphaStep = (edgeAlpha.clamp(0.0, 1.0) * 4096).round();
    if (_tintGradients.length > 96) _tintGradients.clear();
    return _tintGradients.putIfAbsent((tint, alphaStep, fromTop), () {
      final alpha = alphaStep / 4096;
      final edge = tint.withValues(alpha: alpha);
      final mid = tint.withValues(alpha: alpha * 0.38);
      final clear = tint.withValues(alpha: 0);
      return LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: fromTop ? [edge, mid, clear] : [clear, mid, edge],
        stops: const [0, 0.5, 1],
      );
    });
  }

  /// Resident tint gradient at quantised resume/morph steps:
  /// profile-solved alphas at [_residentStops], flipped for the
  /// bottom band.
  static LinearGradient _residentGradient(
    Color tint,
    bool isDark,
    bool fromTop,
    int resumeStep,
    int morphStep,
  ) {
    if (_residentGradients.length > 96) _residentGradients.clear();
    return _residentGradients.putIfAbsent(
      (tint, isDark, fromTop, resumeStep, morphStep),
      () {
        final alphas = [
          for (final y in _residentStops)
            residentTintAlpha(
              progress: resumeStep / resumeSteps,
              isDark: isDark,
              bandFraction: y,
              morph: morphStep / morphSteps,
            ),
        ];
        final ordered = fromTop ? alphas : alphas.reversed.toList();
        return LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [for (final alpha in ordered) tint.withValues(alpha: alpha)],
          stops: _residentStops,
        );
      },
    );
  }

  @override
  State<EdgeBlurBand> createState() => _EdgeBlurBandState();
}

class _EdgeBlurBandState extends State<EdgeBlurBand>
    with TickerProviderStateMixin {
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

  // Note: no saturation lift -- Flutter's ImageFilter has no colour
  // matrix (matrix() is a spatial transform), and wrapping the filter in
  // a ColorFiltered disables the backdrop blur entirely (verified by a
  // pixel probe). The tint gradient below compensates for the washed-out
  // look instead; a true saturation pass would need an Impeller-only
  // fragment shader, which cannot be verified in this environment.
  // Filters/gradients come from the pre-generated caches on
  // EdgeBlurBand (batch115); no frame allocates either.

  late final AnimationController _restore = AnimationController(
    vsync: this,
    duration: EdgeBlurBand.restoreDuration,
    value: widget.blurEnabled ? 1 : 0,
  );

  /// Two-layer -> settled-single-layer morph (batch115).
  late final AnimationController _morph = AnimationController(
    vsync: this,
    duration: EdgeBlurBand.morphDuration,
  );

  Timer? _settleTimer;
  Size? _lastSize;
  bool _invalidateQueued = false;

  /// Route-transition self-gate (batch142): every page's bands
  /// suspend their backdrop passes while their own route is
  /// entering / exiting / predictive-back previewing, or while
  /// another opaque page covers them (secondary animation past
  /// rest). Before this only the root shell and the reader
  /// gated their bands, so a pushed page (detail, highlights,
  /// extension home, floating secondary pages, comic, audio)
  /// re-blurred up to eight backdrop passes on every transition
  /// frame, on both the entering and the leaving page. The
  /// resident tint compensation keeps edge brightness constant
  /// while suspended, and blur fades back in once the route
  /// rests — the same contract scrolling already used.
  Animation<double>? _routeAnimation;
  Animation<double>? _routeSecondaryAnimation;
  final ValueNotifier<bool> _routeResting = ValueNotifier<bool>(true);
  bool _lastEffectiveBlur = false;

  // Liquid Glass (batch202): clear material forbids large-area
  // blur, so while glass is on the bands paint tint only and
  // the small glass surfaces own the (capped) backdrop blur.
  bool get _effectiveBlurEnabled =>
      widget.blurEnabled && _routeResting.value && !MoliLiquidGlass.enabled;

  bool _computeRouteResting() {
    bool animating(Animation<double>? a) =>
        a != null &&
        (a.status == AnimationStatus.forward ||
            a.status == AnimationStatus.reverse);
    final primary = _routeAnimation;
    final secondary = _routeSecondaryAnimation;
    if (animating(primary) || animating(secondary)) return false;
    // Value checks catch the predictive-back gesture, which
    // drives the primary value below 1 without a reverse status,
    // and a settled opaque page above (secondary at 1: this page
    // is invisible, its backdrop passes are pure waste). A
    // settled sheet/dialog leaves secondary at 0
    // (canTransitionFrom == false), so bands visible around the
    // card keep their blur.
    if (primary != null && primary.value < 0.999) return false;
    if (secondary != null && secondary.value > 0.001) return false;
    return true;
  }

  void _onRouteAnimation() {
    final resting = _computeRouteResting();
    if (resting != _routeResting.value) {
      _routeResting.value = resting;
    }
    _syncEffectiveBlur();
  }

  /// Drive resume/suspend from the effective (caller gate AND
  /// route gate) value, exactly once per change.
  void _syncEffectiveBlur() {
    final effective = _effectiveBlurEnabled;
    if (effective == _lastEffectiveBlur) return;
    _lastEffectiveBlur = effective;
    if (effective) {
      // Resume: fade sigma in from nothing, then stop. The morph
      // re-earns its settle delay after every suspend.
      _morph.stop();
      _morph.value = 0;
      _restore.forward(from: 0);
    } else {
      // Suspend: drop instantly so motion pays zero backdrop
      // cost from the first frame (1.0.13 heat/frame fix). The
      // resident tint compensation keys off the same progress
      // value, so it is fully in effect on this very frame --
      // no brightness step at suspend either (1.0.16).
      _settleTimer?.cancel();
      _morph.stop();
      _morph.value = 0;
      _restore.stop();
      _restore.value = 0;
    }
  }

  /// Stable ShaderMask callbacks per (direction, mask alpha step):
  /// a fresh closure every build would mark the mask render object
  /// dirty and re-run the backdrop pass even when the quantised
  /// step did not change (batch115).
  final _maskCallbacks = <(bool, int), ShaderCallback>{};

  ShaderCallback _maskCallback(int alphaStep) {
    final fromTop = widget.fromTop;
    return _maskCallbacks.putIfAbsent(
      (fromTop, alphaStep),
      () =>
          (rect) =>
              EdgeBlurBand._maskGradient(fromTop, alphaStep).createShader(rect),
    );
  }

  @override
  void initState() {
    super.initState();
    _restore.addStatusListener(_onRestoreStatus);
    // Until didChangeDependencies reads the route, assume the
    // caller's gate alone; the sync there suspends instantly if
    // this page is still entering.
    _lastEffectiveBlur = widget.blurEnabled;
    if (widget.blurEnabled) _armSettleTimer();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    final animation = route?.animation;
    final secondary = route?.secondaryAnimation;
    if (!identical(animation, _routeAnimation) ||
        !identical(secondary, _routeSecondaryAnimation)) {
      _routeAnimation?.removeListener(_onRouteAnimation);
      _routeSecondaryAnimation?.removeListener(_onRouteAnimation);
      _routeAnimation = animation;
      _routeSecondaryAnimation = secondary;
      _routeAnimation?.addListener(_onRouteAnimation);
      _routeSecondaryAnimation?.addListener(_onRouteAnimation);
    }
    _onRouteAnimation();
  }

  void _onRestoreStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed && _effectiveBlurEnabled) {
      _armSettleTimer();
    }
  }

  void _armSettleTimer() {
    _settleTimer?.cancel();
    if (!_effectiveBlurEnabled || _morph.value != 0) return;
    _settleTimer = Timer(EdgeBlurBand.settleDelay, () {
      if (!mounted || !_effectiveBlurEnabled || !_restore.isCompleted) {
        return;
      }
      _morph.forward(from: 0);
    });
  }

  /// Back to the exact two-layer form and re-arm the settle timer:
  /// tint/brightness/direction/size changed, so the settled profile
  /// must be re-earned against the new look (batch115 invalidation).
  void _invalidateSettled() {
    _settleTimer?.cancel();
    if (_morph.value != 0) {
      _morph.stop();
      _morph.value = 0;
    }
    if (_effectiveBlurEnabled && _restore.isCompleted) _armSettleTimer();
  }

  @override
  void didUpdateWidget(EdgeBlurBand oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.blurEnabled != oldWidget.blurEnabled) {
      _syncEffectiveBlur();
      return;
    }
    if (widget.tint != oldWidget.tint ||
        widget.isDark != oldWidget.isDark ||
        widget.fromTop != oldWidget.fromTop) {
      _invalidateSettled();
    }
  }

  @override
  void dispose() {
    MoliLiquidGlass.config.removeListener(_syncEffectiveBlur);
    _settleTimer?.cancel();
    _routeAnimation?.removeListener(_onRouteAnimation);
    _routeSecondaryAnimation?.removeListener(_onRouteAnimation);
    _routeResting.dispose();
    _restore.removeStatusListener(_onRestoreStatus);
    _restore.dispose();
    _morph.dispose();
    super.dispose();
  }

  Widget _layer({
    required Alignment align,
    required double sigma,
    required double heightFactor,
    required double tintAlpha,
    required int maskAlphaStep,
  }) {
    return Align(
      alignment: align,
      child: FractionallySizedBox(
        heightFactor: heightFactor,
        widthFactor: 1,
        child: ShaderMask(
          blendMode: BlendMode.dstIn,
          shaderCallback: _maskCallback(maskAlphaStep),
          child: BackdropFilter(
            filter: EdgeBlurBand.debugFilterForSigma(sigma),
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: EdgeBlurBand._tintGradient(
                  widget.tint,
                  tintAlpha,
                  widget.fromTop,
                ),
              ),
              child: const SizedBox.expand(),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final align = widget.fromTop ? Alignment.topCenter : Alignment.bottomCenter;
    return ExcludeSemantics(
      child: IgnorePointer(
        child: RepaintBoundary(
          child: ClipRect(
            child: LayoutBuilder(
              builder: (context, constraints) {
                // Size change (rotation, inset, reader chrome height)
                // invalidates the settled profile like a tint change.
                final size = constraints.biggest;
                if (_lastSize == null) {
                  _lastSize = size;
                } else if (_lastSize != size) {
                  _lastSize = size;
                  if (!_invalidateQueued) {
                    _invalidateQueued = true;
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      _invalidateQueued = false;
                      if (mounted) _invalidateSettled();
                    });
                  }
                }
                return AnimatedBuilder(
                  animation: Listenable.merge([
                    _restore,
                    _morph,
                    _routeResting,
                  ]),
                  builder: (context, _) {
                    // Framework M3 standard easing (1.0.16, replacing
                    // easeOutCubic): zero initial slope, so sigma and
                    // layer tint start from rest instead of jumping.
                    // Quantised (batch115) so 120Hz frames inside a
                    // step rebuild render-identical objects.
                    final t = EdgeBlurBand.quantizeResume(
                      Easing.standard.transform(_restore.value),
                    );
                    final m = EdgeBlurBand.quantizeMorph(
                      Easing.standard.transform(_morph.value),
                    );
                    final boost = widget.isDark
                        ? EdgeBlurBand._darkTintBoost
                        : 1.0;
                    final wide = EdgeBlurBand._layers[0];
                    final strong = EdgeBlurBand._layers[1];
                    return Stack(
                      fit: StackFit.expand,
                      children: [
                        if (_effectiveBlurEnabled && t > 0) ...[
                          _layer(
                            align: align,
                            sigma:
                                ui.lerpDouble(
                                  wide.$1,
                                  EdgeBlurBand.settledSigma,
                                  m,
                                )! *
                                t,
                            heightFactor: wide.$2,
                            tintAlpha:
                                ui.lerpDouble(
                                  wide.$3 * boost,
                                  EdgeBlurBand.settledTintAlpha(
                                    isDark: widget.isDark,
                                  ),
                                  m,
                                )! *
                                t,
                            maskAlphaStep: EdgeBlurBand.morphSteps,
                          ),
                          // Strong layer: mask (hence blur contribution
                          // and tint) fades out over the morph; at
                          // m == 1 it leaves the tree entirely, which
                          // is the settled single-pass state.
                          if (m < 1)
                            _layer(
                              align: align,
                              sigma: strong.$1 * t,
                              heightFactor: strong.$2,
                              tintAlpha: strong.$3 * boost * t,
                              maskAlphaStep: ((1 - m) * EdgeBlurBand.morphSteps)
                                  .round(),
                            ),
                        ],
                        // Final background-colour fade over the whole
                        // band, so the edge itself melts into the page
                        // colour. Its alpha cross-fades against the
                        // layers' tint (1.0.16) and across the morph
                        // (batch115): compensated up while
                        // suspended/resuming, back to the resting
                        // 0.52/0.62 at full blur -- see
                        // EdgeBlurBand.residentTintAlpha.
                        DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: EdgeBlurBand._residentGradient(
                              widget.tint,
                              widget.isDark,
                              widget.fromTop,
                              (t * EdgeBlurBand.resumeSteps).round(),
                              (m * EdgeBlurBand.morphSteps).round(),
                            ),
                          ),
                          child: const SizedBox.expand(),
                        ),
                      ],
                    );
                  },
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
