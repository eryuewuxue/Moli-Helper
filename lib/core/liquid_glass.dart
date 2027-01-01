import 'dart:ui' as ui;

import 'package:flutter/material.dart';

/// Jasmine Liquid Glass Design System (batch202).
///
/// One global material language for the whole app: clear liquid
/// glass on interactive / floating / overlay surfaces only.
/// Content (book lists, reading text, video picture, audio
/// artwork) stays clear and is never glassified.
///
/// Material recipe (no frosted glass, no full-screen blur):
/// translucent tint gradient (high transparency, background
/// stays legible) + soft pale-blue gloss band + bright top edge
/// highlight with a faint bottom refraction line (CustomPainter,
/// static raster) + optional small-area BackdropFilter whose
/// sigma is capped per strength (overlay surfaces cap lower)
/// + cold floating shadow. Every page inherits through the
/// shared components (floating button/capsule, bottom bar,
/// sheet, dialog/menu/snackbar themes, group pills, reader /
/// audio / video chrome) — pages must not hand-roll their own
/// glass; new surfaces wrap [MoliGlassSurface] or read
/// [MoliGlassTheme] tokens.
///
/// Global switch + parameters live in 设置 → 外观 → 液态玻璃,
/// persisted under [MoliLiquidGlass.settingKey], applied live
/// through [MoliLiquidGlass.config]; default off keeps the
/// original solid material everywhere.

/// Which role a glass surface plays; drives alpha, blur cap
/// and shadow so controls, floating bars and overlays read as
/// one system at three depths.
enum MoliGlassStrength {
  /// Chips, pills, menu rows, selected capsules.
  control,

  /// Floating buttons, title capsules, bottom bars, player
  /// control bars.
  floating,

  /// Sheets, dialogs, menus — stronger tint for legibility,
  /// lower blur cap because the area is larger.
  overlay,

  /// Accent-tinted glass (selected tab / choice).
  accent,
}

/// Performance degradation tier. [reduced] drops the backdrop
/// blur and gloss painter entirely (tint + edge only) for
/// low-end devices; also auto-applied when the platform asks
/// to disable animations.
enum MoliGlassQuality { full, reduced }

/// User-tunable glass parameters (设置 → 外观 → 液态玻璃).
/// All ranges 0..1 except [enabled]/[dynamicLight]; defaults
/// keep the Clear look (low blur).
class MoliGlassConfig {
  const MoliGlassConfig({
    this.enabled = false,
    this.intensity = 0.65,
    this.gloss = 0.7,
    this.edgeHighlight = 0.8,
    this.blur = 0.18,
    this.dynamicLight = true,
    this.quality = MoliGlassQuality.full,
  });

  /// Master switch. Off = original solid material everywhere.
  final bool enabled;

  /// 玻璃强度： tint opacity / material presence.
  final double intensity;

  /// 光泽强度： gloss band + pale-blue sheen.
  final double gloss;

  /// 边缘高光： top edge highlight + bottom refraction line.
  final double edgeHighlight;

  /// 模糊程度： small-area BackdropFilter sigma factor.
  /// 0 = no blur at all (pure clear), 1 = capped maximum
  /// (see [MoliGlassTheme.blurSigmaFor]); never full-screen.
  final double blur;

  /// 动态光效： press scale + gloss shift on interactive
  /// surfaces. Off = static optics, zero extra repaint.
  final bool dynamicLight;

  final MoliGlassQuality quality;

  MoliGlassConfig copyWith({
    bool? enabled,
    double? intensity,
    double? gloss,
    double? edgeHighlight,
    double? blur,
    bool? dynamicLight,
    MoliGlassQuality? quality,
  }) {
    return MoliGlassConfig(
      enabled: enabled ?? this.enabled,
      intensity: (intensity ?? this.intensity).clamp(0.0, 1.0),
      gloss: (gloss ?? this.gloss).clamp(0.0, 1.0),
      edgeHighlight: (edgeHighlight ?? this.edgeHighlight).clamp(0.0, 1.0),
      blur: (blur ?? this.blur).clamp(0.0, 1.0),
      dynamicLight: dynamicLight ?? this.dynamicLight,
      quality: quality ?? this.quality,
    );
  }

  /// Compact persisted form: `enabled|intensity|gloss|edge|blur|dynamic`.
  String encode() => [
    enabled ? '1' : '0',
    intensity.toStringAsFixed(3),
    gloss.toStringAsFixed(3),
    edgeHighlight.toStringAsFixed(3),
    blur.toStringAsFixed(3),
    dynamicLight ? '1' : '0',
  ].join('|');

  static MoliGlassConfig decode(String? raw) {
    const fallback = MoliGlassConfig();
    if (raw == null || raw.isEmpty) return fallback;
    final parts = raw.split('|');
    double num(int i, double d) =>
        i < parts.length ? (double.tryParse(parts[i]) ?? d) : d;
    return MoliGlassConfig(
      enabled: parts.isNotEmpty && parts[0] == '1',
      intensity: num(1, fallback.intensity).clamp(0.0, 1.0),
      gloss: num(2, fallback.gloss).clamp(0.0, 1.0),
      edgeHighlight: num(3, fallback.edgeHighlight).clamp(0.0, 1.0),
      blur: num(4, fallback.blur).clamp(0.0, 1.0),
      dynamicLight: parts.length < 6 || parts[5] != '0',
    );
  }

  @override
  bool operator ==(Object other) =>
      other is MoliGlassConfig &&
      other.enabled == enabled &&
      other.intensity == intensity &&
      other.gloss == gloss &&
      other.edgeHighlight == edgeHighlight &&
      other.blur == blur &&
      other.dynamicLight == dynamicLight &&
      other.quality == quality;

  @override
  int get hashCode => Object.hash(
    enabled,
    intensity,
    gloss,
    edgeHighlight,
    blur,
    dynamicLight,
    quality,
  );
}

/// Live global glass state, same pattern as MoliAppearance:
/// a plain ValueNotifier, persistence is the callers'
/// repository read/write under [settingKey]. Generation guard
/// keeps a slow async load from overwriting a newer choice.
abstract final class MoliLiquidGlass {
  static const settingKey = 'liquid_glass_v1';

  static int _generation = 0;
  static int get generation => _generation;

  static final ValueNotifier<MoliGlassConfig> config = ValueNotifier(
    const MoliGlassConfig(),
  )..addListener(() => _generation++);

  static bool get enabled => config.value.enabled;

  static void setConfig(MoliGlassConfig next) {
    _generation++;
    config.value = next;
  }

  static bool applyLoaded(MoliGlassConfig loaded, int generationAtStart) {
    if (generationAtStart != _generation) return false;
    config.value = loaded;
    return true;
  }
}

/// Resolved glass tokens for one brightness + config, exposed
/// as a ThemeExtension so AnimatedTheme cross-fades material
/// changes with the rest of the theme. Widgets that live under
/// custom themes (reader palette, video black chrome) resolve
/// directly via [MoliGlassTheme.resolve].
class MoliGlassTheme extends ThemeExtension<MoliGlassTheme> {
  const MoliGlassTheme({required this.config, required this.brightness});

  final MoliGlassConfig config;
  final Brightness brightness;

  bool get enabled => config.enabled;
  bool get isDark => brightness == Brightness.dark;

  static MoliGlassTheme resolve(
    BuildContext context, {
    bool? darkOverride,
    MoliGlassConfig? configOverride,
  }) {
    final dark =
        darkOverride ?? Theme.of(context).brightness == Brightness.dark;
    return MoliGlassTheme(
      config: configOverride ?? MoliLiquidGlass.config.value,
      brightness: dark ? Brightness.dark : Brightness.light,
    );
  }

  static MoliGlassTheme of(BuildContext context) =>
      Theme.of(context).extension<MoliGlassTheme>() ?? resolve(context);

  /// Effective quality: platform disable-animations degrades
  /// to static tint+edge (no blur, no gloss animation).
  MoliGlassQuality qualityFor(BuildContext context) =>
      MediaQuery.disableAnimationsOf(context)
      ? MoliGlassQuality.reduced
      : config.quality;

  /// Tint alpha per strength. Intensity scales presence;
  /// overlay stays legible, control stays clearest.
  double alphaFor(MoliGlassStrength strength) {
    final i = config.intensity;
    final base = switch (strength) {
      // batch204: markedly clearer than batch202 (user: 不够通透).
      // Reference calibrations (cupertino_liquid_glass tintOpacity
      // ~0.12, liquid_glass_widgets clear tier) keep tint low and
      // let rim/gloss/vibrancy carry the material.
      MoliGlassStrength.control => 0.13 + 0.24 * i,
      MoliGlassStrength.floating => 0.18 + 0.28 * i,
      MoliGlassStrength.overlay => 0.50 + 0.30 * i,
      MoliGlassStrength.accent => 0.24 + 0.34 * i,
    };
    return (isDark ? base + 0.06 : base).clamp(0.0, 0.97);
  }

  /// Backdrop blur sigma for a surface: user blur factor
  /// mapped to a capped sigma. Small controls may blur a
  /// little more; large overlays cap lower so cost stays
  /// bounded and the page behind stays recognisable.
  double blurSigmaFor(MoliGlassStrength strength, {bool reduced = false}) {
    if (!enabled || reduced || config.blur <= 0.01) return 0;
    final cap = switch (strength) {
      MoliGlassStrength.control => 8.0,
      MoliGlassStrength.floating => 10.0,
      MoliGlassStrength.overlay => 6.0,
      MoliGlassStrength.accent => 8.0,
    };
    return cap * config.blur;
  }

  /// Two-stop tint gradient: brighter top-left (light entry),
  /// pale-blue sheen towards bottom-right. [base] lets reader
  /// palette / video black chrome keep their own hue.
  LinearGradient gradientFor(MoliGlassStrength strength, {Color? base}) {
    final alpha = alphaFor(strength);
    final Color top;
    final Color bottom;
    if (base != null) {
      top = Color.lerp(base, Colors.white, isDark ? 0.10 : 0.35)!;
      bottom = Color.lerp(base, const Color(0xFFB9D9FF), isDark ? 0.08 : 0.28)!;
    } else if (isDark) {
      top = const Color(0xFF33486B);
      bottom = const Color(0xFF16233A);
    } else {
      top = Colors.white;
      bottom = const Color(0xFFDCEEFF);
    }
    return LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [
        top.withValues(alpha: alpha),
        Color.lerp(
          top,
          bottom,
          0.55,
        )!.withValues(alpha: (alpha * 0.55).clamp(0.0, 1.0)),
        bottom.withValues(alpha: (alpha * 0.78).clamp(0.0, 1.0)),
      ],
      stops: const [0, 0.52, 1],
    );
  }

  Color edgeColor({Color? fallback}) {
    if (!enabled) return fallback ?? Colors.transparent;
    final a = 0.18 + 0.55 * config.edgeHighlight;
    return (isDark ? Colors.white : const Color(0xFF9FC6F5)).withValues(
      alpha: a.clamp(0.0, 0.85),
    );
  }

  List<BoxShadow> shadowFor(MoliGlassStrength strength) {
    if (strength == MoliGlassStrength.control ||
        strength == MoliGlassStrength.accent) {
      return const [];
    }
    return [
      BoxShadow(
        color: isDark
            ? const Color(0xFF02060F).withValues(alpha: 0.45)
            : const Color(0xFF1565E8).withValues(alpha: 0.13),
        blurRadius: 20,
        spreadRadius: -4,
        offset: const Offset(0, 6),
      ),
    ];
  }

  /// Full decoration for surfaces that only need the material
  /// (theme-level dialog/menu/chip colours use [tintColor]).
  BoxDecoration decorationFor(
    MoliGlassStrength strength, {
    required BorderRadius borderRadius,
    Color? base,
    Color? fallbackColor,
    Color? fallbackBorder,
    bool shadow = true,
  }) {
    if (!enabled) {
      return BoxDecoration(
        color: fallbackColor,
        borderRadius: borderRadius,
        border: fallbackBorder == null
            ? null
            : Border.all(color: fallbackBorder, width: 0.8),
        boxShadow: shadow ? shadowFor(strength) : const [],
      );
    }
    return BoxDecoration(
      gradient: gradientFor(strength, base: base),
      borderRadius: borderRadius,
      border: Border.all(
        color: edgeColor(fallback: fallbackBorder),
        width: 0.8,
      ),
      boxShadow: shadow ? shadowFor(strength) : const [],
    );
  }

  /// Flat translucent tint for ThemeData component colours
  /// (dialog, popup menu, chip, input, snackbar, navigation).
  Color tintColor(MoliGlassStrength strength, Color fallback) {
    if (!enabled) return fallback;
    final g = gradientFor(strength, base: fallback);
    return g.colors.first;
  }

  @override
  MoliGlassTheme copyWith({MoliGlassConfig? config, Brightness? brightness}) {
    return MoliGlassTheme(
      config: config ?? this.config,
      brightness: brightness ?? this.brightness,
    );
  }

  @override
  MoliGlassTheme lerp(MoliGlassTheme? other, double t) {
    if (other == null) return this;
    // Material parameters interpolate; the master switch flips
    // at the midpoint so AnimatedTheme never paints a
    // half-enabled material.
    final a = config;
    final b = other.config;
    double mix(double x, double y) => x + (y - x) * t;
    return MoliGlassTheme(
      brightness: t < 0.5 ? brightness : other.brightness,
      config: MoliGlassConfig(
        enabled: t < 0.5 ? a.enabled : b.enabled,
        intensity: mix(a.intensity, b.intensity),
        gloss: mix(a.gloss, b.gloss),
        edgeHighlight: mix(a.edgeHighlight, b.edgeHighlight),
        blur: mix(a.blur, b.blur),
        dynamicLight: t < 0.5 ? a.dynamicLight : b.dynamicLight,
        quality: t < 0.5 ? a.quality : b.quality,
      ),
    );
  }
}

/// The one glass surface. Wraps any interactive / floating /
/// overlay content; when the global switch is off it paints
/// exactly the caller's original solid material
/// ([fallbackColor]/[fallbackBorder]), so disabling restores
/// the previous look pixel-for-pixel in structure.
///
/// [interactive] adds press feedback (scale 0.97 + gloss
/// shift) only when 动态光效 is on; the Listener is passive
/// and never competes with inner InkWells/gestures.
class MoliGlassSurface extends StatefulWidget {
  const MoliGlassSurface({
    super.key,
    required this.child,
    this.strength = MoliGlassStrength.floating,
    this.borderRadius = const BorderRadius.all(Radius.circular(999)),
    this.fallbackColor,
    this.fallbackBorder,
    this.baseColor,
    this.darkOverride,
    this.shadow = true,
    this.interactive = false,
    this.glassEnabled,
    this.backdrop = true,
  });

  final Widget child;
  final MoliGlassStrength strength;
  final BorderRadius borderRadius;

  /// Original solid material, painted when glass is off.
  final Color? fallbackColor;
  final Color? fallbackBorder;

  /// Hue base for the glass tint (reader palette surface,
  /// video black chrome); null = theme white/blue family.
  final Color? baseColor;
  final bool? darkOverride;
  final bool shadow;
  final bool interactive;

  /// Per-surface opt-out (e.g. unselected bottom-bar items
  /// paint only their fallback, no pill). Null = global switch.
  final bool? glassEnabled;

  /// False for large content cards (stats, history): tint +
  /// optics only, no BackdropFilter layer per card — resting
  /// surfaces hold zero backdrop layers (liquid_glass_widgets
  /// budget), so lists never pay or flicker for glass.
  final bool backdrop;

  @override
  State<MoliGlassSurface> createState() => _MoliGlassSurfaceState();
}

class _MoliGlassSurfaceState extends State<MoliGlassSurface>
    with SingleTickerProviderStateMixin {
  // batch204 flicker fix: press feedback is an animation value
  // read only by the optics painter (repaint listenable) and a
  // Transform around a cached child. It never setState-rebuilds
  // the surface, so the BackdropFilter layer identity and its
  // filter object stay stable across press/release — batch202
  // rebuilt the whole surface with a fresh ImageFilter and an
  // instant gloss jump, which re-rasterised the backdrop and
  // flashed on every tap.
  late final AnimationController _press = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 260),
  );

  // Route-transition guard: mounting a BackdropFilter while the
  // route is still transforming/ fading makes Impeller sample a
  // half-composited backdrop for a frame (换页闪). Tint+optics
  // paint from frame one; blur joins once the route rests —
  // same resting rule the edge blur bands already use.
  bool _routeResting = true;
  Animation<double>? _routeAnimation;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final animation = ModalRoute.of(context)?.animation;
    if (animation != _routeAnimation) {
      _routeAnimation?.removeStatusListener(_onRouteStatus);
      _routeAnimation = animation;
      _routeResting =
          animation == null || animation.status == AnimationStatus.completed;
      animation?.addStatusListener(_onRouteStatus);
    }
  }

  void _onRouteStatus(AnimationStatus status) {
    final resting = status == AnimationStatus.completed;
    if (resting != _routeResting && mounted) {
      setState(() => _routeResting = resting);
    }
  }

  @override
  void dispose() {
    _routeAnimation?.removeStatusListener(_onRouteStatus);
    _press.dispose();
    super.dispose();
  }

  void _setPressed(bool down) {
    if (down) {
      _press.animateTo(1, curve: Curves.easeOutCubic);
    } else {
      _press.animateBack(0, curve: Curves.easeOutBack);
    }
  }

  // Cached filter objects: a new ImageFilter instance per build
  // marks the backdrop layer dirty. Blur + saturation vibrancy
  // compose (cupertino_liquid_glass / liquid_glass_widgets use a
  // Rec.709 saturation lift so colour behind clear glass stays
  // vivid instead of washing grey).
  static final _filterCache = <int, ui.ImageFilter>{};
  static ui.ImageFilter _filterFor(double sigma) {
    final key = (sigma * 20).round();
    return _filterCache.putIfAbsent(key, () {
      const sat = 1.28;
      const lr = 0.2126, lg = 0.7152, lb = 0.0722;
      final matrix = <double>[
        lr + (1 - lr) * sat,
        lg - lg * sat,
        lb - lb * sat,
        0,
        0,
        lr - lr * sat,
        lg + (1 - lg) * sat,
        lb - lb * sat,
        0,
        0,
        lr - lr * sat,
        lg - lg * sat,
        lb + (1 - lb) * sat,
        0,
        0,
        0,
        0,
        0,
        1,
        0,
      ];
      return ui.ImageFilter.compose(
        outer: ui.ColorFilter.matrix(matrix),
        inner: ui.ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<MoliGlassConfig>(
      valueListenable: MoliLiquidGlass.config,
      builder: (context, config, _) {
        final effective = widget.glassEnabled == null
            ? config
            : config.copyWith(enabled: config.enabled && widget.glassEnabled!);
        final glass = MoliGlassTheme.resolve(
          context,
          darkOverride: widget.darkOverride,
          configOverride: effective,
        );
        final reduced = glass.qualityFor(context) == MoliGlassQuality.reduced;
        final dynamic = effective.enabled && config.dynamicLight && !reduced;
        final sigma =
            widget.backdrop &&
                (_routeResting || (_routeAnimation?.isCompleted ?? true))
            ? glass.blurSigmaFor(widget.strength, reduced: reduced)
            : 0.0;

        Widget surface = DecoratedBox(
          decoration: glass.decorationFor(
            widget.strength,
            borderRadius: widget.borderRadius,
            base: widget.baseColor,
            fallbackColor: widget.fallbackColor,
            fallbackBorder: widget.fallbackBorder,
            shadow: widget.shadow,
          ),
          child: ClipRRect(
            borderRadius: widget.borderRadius,
            child: LayoutBuilder(
              builder: (context, constraints) => Stack(
                alignment: Alignment.center,
                children: [
                  if (sigma > 0)
                    Positioned.fill(
                      child: BackdropFilter(
                        filter: _filterFor(sigma),
                        child: const SizedBox.expand(),
                      ),
                    ),
                  if (effective.enabled && !reduced)
                    Positioned.fill(
                      child: IgnorePointer(
                        child: CustomPaint(
                          painter: _GlassOpticsPainter(
                            gloss: config.gloss,
                            edge: config.edgeHighlight,
                            dark: glass.isDark,
                            radius: widget.borderRadius,
                            press: _press,
                          ),
                        ),
                      ),
                    ),
                  if (constraints.hasBoundedWidth &&
                      (constraints.minWidth >= constraints.maxWidth - 0.5 ||
                          widget.strength == MoliGlassStrength.overlay))
                    SizedBox(width: constraints.maxWidth, child: widget.child)
                  else
                    widget.child,
                ],
              ),
            ),
          ),
        );

        // No RepaintBoundary around a BackdropFilter (batch202
        // had one): the boundary forces an offscreen pass whose
        // backdrop snapshot goes stale under transitions/drag,
        // a direct flash source.

        if (!widget.interactive || !dynamic) return surface;
        return Listener(
          onPointerDown: (_) => _setPressed(true),
          onPointerUp: (_) => _setPressed(false),
          onPointerCancel: (_) => _setPressed(false),
          child: AnimatedBuilder(
            animation: _press,
            // Cached child: only the Transform updates per frame.
            child: surface,
            builder: (context, child) {
              final t = _press.value.clamp(0.0, 1.0);
              return Transform.scale(scale: 1 - 0.018 * t, child: child);
            },
          ),
        );
      },
    );
  }
}

/// Optics: diagonal gloss sweep (flows with press), full
/// rounded-rect rim — bright top-left, pale-blue bottom-right —
/// plus a faint chromatic fringe and inner refraction line, so
/// the edge reads as a bevel bending light, not a flat border.
/// Repaints via [press] listenable without rebuilding widgets.
class _GlassOpticsPainter extends CustomPainter {
  _GlassOpticsPainter({
    required this.gloss,
    required this.edge,
    required this.dark,
    required this.radius,
    required this.press,
  }) : super(repaint: press);

  final double gloss;
  final double edge;
  final bool dark;
  final BorderRadius radius;
  final Animation<double> press;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final rect = Offset.zero & size;
    final t = press.value.clamp(0.0, 1.0);
    if (gloss > 0.01) {
      // Sweep travels across the surface as press deepens.
      final shift = -0.25 + 0.85 * t;
      final glossPaint = Paint()
        ..shader = LinearGradient(
          begin: Alignment(-1 + shift, -1),
          end: Alignment(0.45 + shift, 1),
          colors: [
            Colors.white.withValues(
              alpha: (dark ? 0.20 : 0.50) * gloss * (1 + 0.35 * t),
            ),
            const Color(0xFFB9D9FF).withValues(alpha: 0.14 * gloss),
            Colors.white.withValues(alpha: 0),
          ],
          stops: const [0, 0.42, 0.8],
        ).createShader(rect);
      canvas.drawRect(rect, glossPaint);
      // Specular streak along the top, strongest top-left.
      final streak = Paint()
        ..shader = LinearGradient(
          colors: [
            Colors.white.withValues(alpha: (dark ? 0.28 : 0.55) * gloss),
            Colors.white.withValues(alpha: 0),
          ],
        ).createShader(rect);
      canvas.drawRect(
        Rect.fromLTWH(0, 0, size.width, size.height * 0.38),
        streak,
      );
    }
    if (edge > 0.01) {
      final rrect = radius
          .resolve(TextDirection.ltr)
          .toRRect(rect.deflate(0.6));
      // Chromatic fringe: offset cyan/magenta hairlines.
      for (final (dx, color) in [
        (-0.7, const Color(0xFF7FD4FF)),
        (0.7, const Color(0xFFFFB3E2)),
      ]) {
        canvas.drawRRect(
          rrect.shift(Offset(dx, 0)),
          Paint()
            ..color = color.withValues(alpha: 0.10 * edge)
            ..strokeWidth = 0.8
            ..style = PaintingStyle.stroke,
        );
      }
      // Rim: directional gradient stroke around the whole bevel.
      final rim = Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Colors.white.withValues(alpha: (dark ? 0.75 : 0.95) * edge),
            Colors.white.withValues(alpha: 0.18 * edge),
            (dark ? const Color(0xFF8FB8FF) : const Color(0xFF6FA8F0))
                .withValues(alpha: 0.55 * edge),
          ],
          stops: const [0, 0.5, 1],
        ).createShader(rect)
        ..strokeWidth = 1.1
        ..style = PaintingStyle.stroke;
      canvas.drawRRect(rrect, rim);
      // Inner refraction line just inside the bottom edge.
      final inner = radius
          .resolve(TextDirection.ltr)
          .toRRect(rect.deflate(2.2));
      canvas.drawRRect(
        inner,
        Paint()
          ..color = (dark ? Colors.white : const Color(0xFF7FB2F0)).withValues(
            alpha: 0.16 * edge,
          )
          ..strokeWidth = 0.8
          ..style = PaintingStyle.stroke,
      );
    }
  }

  @override
  bool shouldRepaint(_GlassOpticsPainter old) =>
      old.gloss != gloss ||
      old.edge != edge ||
      old.dark != dark ||
      old.radius != radius;
}
