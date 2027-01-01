import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Corner-radius tokens (1.0.5): three tiers for surfaces, plus [pill]
/// for capsules whose radius must always exceed half their height.
/// Adopted incrementally — micro radii (progress tracks, feature tags,
/// cover art) stay literal where they are tuned to the artwork.
class MoliRadius {
  const MoliRadius._();

  /// Small surfaces: tooltips, chips, thumbnails.
  static const small = 12.0;

  /// Cards, inputs, snack bars.
  static const medium = 18.0;

  /// Dialogs, sheets, hero cards.
  static const large = 30.0;

  /// Fully rounded capsule ends (floating buttons, filter pills).
  static const pill = 999.0;

  static const smallBorder = BorderRadius.all(Radius.circular(small));
  static const mediumBorder = BorderRadius.all(Radius.circular(medium));
  static const largeBorder = BorderRadius.all(Radius.circular(large));
  static const pillBorder = BorderRadius.all(Radius.circular(pill));
}

/// Spacing tokens (1.0.9): every gap is a multiple of 4 — 4/8/12/16/
/// 24/32/48 — per the design brief. Related elements sit [sm]/[md]
/// apart, groups [xl]; page side margins come from [pageMarginFor]
/// so shelf, settings and sheets share one alignment line. Optical
/// micro-adjustments (icon-to-label nudges, badge offsets) may stay
/// literal where commented as exceptions.
class MoliSpace {
  const MoliSpace._();

  static const xs = 4.0;
  static const sm = 8.0;
  static const md = 12.0;
  static const lg = 16.0;
  static const xl = 24.0;
  static const xxl = 32.0;
  static const xxxl = 48.0;

  /// Minimum touch target (design brief red line).
  static const touchTarget = 48.0;

  /// Unified page side margin by width class. The shelf still uses
  /// its pre-token 18/30/36 values; adopting this token there is the
  /// integration step that makes the alignment line exact.
  static double pageMarginFor(double width) => width >= 1100
      ? 40.0
      : width >= 700
      ? 32.0
      : 20.0;

  /// Sheet content inset: heading and body share this left edge
  /// (1.0.9 fix for the 48-vs-24 double-padding accident).
  static const sheetInset = 24.0;

  /// Bottom clearance a root page's scroll content needs so its
  /// last row scrolls clear of the floating bottom bar
  /// (MoliBottomBarSpec: 58 tall + 12 bottom inset, plus breathing
  /// room). Shelf content pads by exactly this (plus the system
  /// bottom inset); settings/stats pad by this + [lg]. One token
  /// so the root pages cannot drift apart (1.0.11).
  static const bottomBarClearance = 104.0;

  /// Width cap for the three-item root bar （书架/统计/设置）: narrower
  /// than MoliBottomBarSpec.maxWidth so it stays a compact
  /// centred capsule (1.0.11 token, was a call-site literal).
  static const rootBarMaxWidth = 340.0;
}

/// Drawer spec (1.0.10, whole-app): every bottom drawer / panel
/// is the same sheet page route (showMoliSheet, 1.0.16),
/// differing only in length — at least
/// [minHeightFactor] of the screen height, at most
/// [maxHeightFactor] (the top 8% always reveals the page
/// underneath), content-adaptive between the two, and content
/// taller than the cap scrolls inside the drawer. New pages /
/// panels must open through showMoliSheet so this token applies;
/// do not hand-roll a drawer or set a per-sheet height.
abstract final class MoliDrawerSpec {
  static const minHeightFactor = 0.35;
  static const maxHeightFactor = 0.92;

  /// Floating-card width cap on large screens.
  static const maxWidth = 680.0;

  static BoxConstraints constraintsFor(Size screenSize) => BoxConstraints(
    maxWidth: maxWidth,
    minHeight: screenSize.height * minHeightFactor,
    maxHeight: screenSize.height * maxHeightFactor,
  );
}

/// Shadow tokens (1.0.9, recoloured 1.0.10): two tiers, cold blue-grey
/// in daylight (never pure black on white) and deep neutral at night. Floating solid
/// surfaces (top buttons, bottom capsule, toast) use [floating];
/// resting cards use [card]. Cover art keeps its tuned literal.
class MoliShadow {
  const MoliShadow._();

  static List<BoxShadow> floating(Brightness brightness) => [
    BoxShadow(
      color: brightness == Brightness.light
          ? const Color(0xFF1565E8).withValues(alpha: 0.14)
          : const Color(0xFF02060F).withValues(alpha: 0.5),
      blurRadius: 20,
      spreadRadius: -4,
      offset: const Offset(0, 6),
    ),
  ];

  static List<BoxShadow> card(Brightness brightness) => [
    BoxShadow(
      color: brightness == Brightness.light
          ? const Color(0xFF1565E8).withValues(alpha: 0.08)
          : const Color(0xFF02060F).withValues(alpha: 0.4),
      blurRadius: 24,
      spreadRadius: -6,
      offset: const Offset(0, 8),
    ),
  ];
}

/// 茉莉阅读 · 1.0.10 白蓝双主题语义色 (tokens verified with the
/// 豆包参谋 review, 2026-12-23)
///
/// 白天：paper #F4F8FF, card #FFFFFF, ink #101828,
/// secondary #5A6B82, accent #1565E8, accentSoft #E6F0FF,
/// hairline #DCE6F2. 黑夜：paper #0B1220, card #141D2E,
/// ink #E8EEF7, secondary #9AA9BD, accent #6FA8FF.
/// No warm colour anywhere (the old warm sand is deleted);
/// shadows are cold blue. Shelf, settings, detail and reader
/// chrome all read these roles (via [MoliSemanticColors] /
/// [ColorScheme]), so 白天/黑夜/跟随系统 switches the whole app
/// at once; the reader's page colour stays a separate reading
/// preference. M3 seed colours are overridden everywhere they
/// would leak in (splash, cursor, switch, slider, chip, …).
class MoliColors {
  const MoliColors._();

  // 白天 (light)
  static const paper = Color(0xFFF4F8FF);
  static const card = Color(0xFFFFFFFF);
  static const ink = Color(0xFF101828);

  /// Secondary text; 5.11:1 on [paper], 4.73:1 on [accentSoft].
  static const secondary = Color(0xFF5A6B82);

  /// The one accent; 4.86:1 on [paper], 4.50:1 on [accentSoft].
  static const accent = Color(0xFF1565E8);
  static const accentSoft = Color(0xFFE6F0FF);

  /// Derived deep end of the accent gradient (continue card).
  static const accentDeep = Color(0xFF0F4FB8);
  static const hairline = Color(0xFFDCE6F2);

  // 黑夜 (dark): same blue family, deepened.
  static const night = Color(0xFF0B1220);
  static const nightCard = Color(0xFF141D2E);
  static const nightText = Color(0xFFE8EEF7);
  static const nightSecondary = Color(0xFF9AA9BD);
  static const nightAccent = Color(0xFF6FA8FF);

  /// Derived night companions (not in the verified token list):
  /// soft accent surface and pale highlight, contrast-checked
  /// against the night tokens above.
  static const nightAccentSoft = Color(0xFF16263F);
  static const nightHighlight = Color(0xFFA9C8FF);
  static const nightHairline = Color(0xFF22314A);
}

/// Semantic colour variables shared by both themes (1.0.9): widgets
/// read roles, never raw hex, so switching themes only swaps the
/// variable set. Exposed as a [ThemeExtension] so [AnimatedTheme]
/// cross-fades them with the rest of the theme.
class MoliSemanticColors extends ThemeExtension<MoliSemanticColors> {
  const MoliSemanticColors({
    required this.paper,
    required this.card,
    required this.ink,
    required this.secondary,
    required this.accent,
    required this.accentSoft,
    required this.highlight,
    required this.hairline,
  });

  /// Page background (#F4F8FF by day, #0B1220 by night).
  final Color paper;

  /// Raised card / floating surface.
  final Color card;

  /// Primary text.
  final Color ink;

  /// Secondary text (≥4.5:1 on [paper] and [card]).
  final Color secondary;

  /// The one chromatic accent: #1565E8 by day, #6FA8FF by night.
  final Color accent;

  /// Soft companion surface: pale blue by day, deep blue by night.
  final Color accentSoft;

  /// Tiny-area highlight: accentSoft by day, pale blue by night.
  final Color highlight;

  /// Hairline divider / border.
  final Color hairline;

  static const light = MoliSemanticColors(
    paper: MoliColors.paper,
    card: MoliColors.card,
    ink: MoliColors.ink,
    secondary: MoliColors.secondary,
    accent: MoliColors.accent,
    accentSoft: MoliColors.accentSoft,
    highlight: MoliColors.accentSoft,
    hairline: MoliColors.hairline,
  );

  static const dark = MoliSemanticColors(
    paper: MoliColors.night,
    card: MoliColors.nightCard,
    ink: MoliColors.nightText,
    secondary: MoliColors.nightSecondary,
    accent: MoliColors.nightAccent,
    accentSoft: MoliColors.nightAccentSoft,
    highlight: MoliColors.nightHighlight,
    hairline: MoliColors.nightHairline,
  );

  static MoliSemanticColors of(BuildContext context) =>
      Theme.of(context).extension<MoliSemanticColors>() ?? light;

  @override
  MoliSemanticColors copyWith({
    Color? paper,
    Color? card,
    Color? ink,
    Color? secondary,
    Color? accent,
    Color? accentSoft,
    Color? highlight,
    Color? hairline,
  }) {
    return MoliSemanticColors(
      paper: paper ?? this.paper,
      card: card ?? this.card,
      ink: ink ?? this.ink,
      secondary: secondary ?? this.secondary,
      accent: accent ?? this.accent,
      accentSoft: accentSoft ?? this.accentSoft,
      highlight: highlight ?? this.highlight,
      hairline: hairline ?? this.hairline,
    );
  }

  @override
  MoliSemanticColors lerp(MoliSemanticColors? other, double t) {
    if (other == null) return this;
    return MoliSemanticColors(
      paper: Color.lerp(paper, other.paper, t)!,
      card: Color.lerp(card, other.card, t)!,
      ink: Color.lerp(ink, other.ink, t)!,
      secondary: Color.lerp(secondary, other.secondary, t)!,
      accent: Color.lerp(accent, other.accent, t)!,
      accentSoft: Color.lerp(accentSoft, other.accentSoft, t)!,
      highlight: Color.lerp(highlight, other.highlight, t)!,
      hairline: Color.lerp(hairline, other.hairline, t)!,
    );
  }
}

/// Appearance choice (1.0.9, relabelled 1.0.10): 跟随系统 / 白天 /
/// 黑夜. Persisted in app_settings under [MoliAppearance.key];
/// unknown stored values degrade to [system].
enum MoliAppearanceMode {
  system('system', '跟随系统', ThemeMode.system),
  light('light', '白天', ThemeMode.light),
  dark('dark', '黑夜', ThemeMode.dark);

  const MoliAppearanceMode(this.id, this.label, this.themeMode);

  final String id;
  final String label;
  final ThemeMode themeMode;

  static MoliAppearanceMode fromId(String? id) {
    for (final mode in MoliAppearanceMode.values) {
      if (mode.id == id) return mode;
    }
    return MoliAppearanceMode.system;
  }
}

/// The live appearance choice, shared between the settings root page
/// (which changes it) and MoliApp (which feeds it to MaterialApp).
/// A plain [ValueNotifier] keeps the wiring free of any new state
/// framework; persistence is the callers' repository read/write.
abstract final class MoliAppearance {
  /// app_settings key holding [MoliAppearanceMode.id].
  static const settingKey = 'appearance_mode';

  /// Monotonic generation (1.0.11): bumped on every change of
  /// [mode], however it was made — settings tap, reader day/night
  /// toggle writing [mode] directly, or a load applying its
  /// result. Async readers (app.dart / settings _load) capture
  /// [generation] before awaiting the stored value and apply via
  /// [applyLoaded]; if the user switched appearance while the
  /// read was in flight, the stale result is discarded instead
  /// of overwriting the user's newer choice.
  static int _generation = 0;
  static int get generation => _generation;

  static final ValueNotifier<MoliAppearanceMode> mode = ValueNotifier(
    MoliAppearanceMode.system,
  )..addListener(() => _generation++);

  /// A deliberate user choice. Bumps [generation] even when [next]
  /// equals the current value (tapping the already-selected
  /// option is still a choice a pending load must not undo —
  /// ValueNotifier alone would not notify for an equal value).
  static void setMode(MoliAppearanceMode next) {
    _generation++;
    mode.value = next;
  }

  /// Applies a value read asynchronously, unless [generationAtStart]
  /// is stale. Returns whether it was applied.
  static bool applyLoaded(MoliAppearanceMode loaded, int generationAtStart) {
    if (generationAtStart != _generation) return false;
    mode.value = loaded;
    return true;
  }
}

/// App identity strings shown in 设置 · 关于. The version label is a
/// deliberate literal (1.0.16) so the about page never drifts
/// from the release it shipped in. Keep in step with pubspec
/// version at integration time.
abstract final class MoliAppInfo {
  static const versionLabel = '0.2.0';
}

class MoliType {
  const MoliType._();

  static const serifFamily = 'Noto Serif SC';
  static const serifFallback = [
    'Noto Serif CJK SC',
    'Source Han Serif SC',
    'Songti SC',
    'STSong',
    'SimSun',
    'FangSong',
    'serif',
  ];

  /// UI sans is each platform's system font, not a bundled family: a null
  /// family lets Flutter's Typography pick the platform default sans
  /// (Android Roboto, iOS/macOS SF, Windows Segoe UI), and [sansFallback]
  /// only names the CJK face each platform already ships. No dart:io or
  /// TargetPlatform branching is needed, so this stays portable to
  /// Windows/iOS. Only the serif reading face is bundled (see pubspec).
  static const String? sansFamily = null;
  static const sansFallback = [
    'Noto Sans CJK SC',
    'PingFang SC',
    'Microsoft YaHei',
    'Helvetica Neue',
    'sans-serif',
  ];

  /// Editorial display face used for large Chinese headlines.
  static TextStyle serif({
    double? fontSize,
    FontWeight? fontWeight,
    Color? color,
    double? height,
    double? letterSpacing,
  }) {
    return TextStyle(
      fontFamily: serifFamily,
      fontFamilyFallback: serifFallback,
      fontSize: fontSize,
      fontWeight: fontWeight,
      color: color,
      height: height,
      letterSpacing: letterSpacing,
    );
  }

  static TextStyle sans({
    double? fontSize,
    FontWeight? fontWeight,
    Color? color,
    double? height,
    double? letterSpacing,
  }) {
    return TextStyle(
      fontFamily: sansFamily,
      fontFamilyFallback: sansFallback,
      fontSize: fontSize,
      fontWeight: fontWeight,
      color: color,
      height: height,
      letterSpacing: letterSpacing,
    );
  }

  /// Tiny uppercase label with wide tracking, a recurring editorial accent.
  static TextStyle get overline => sans(
    fontSize: 10.5,
    fontWeight: FontWeight.w600,
    letterSpacing: 2.2,
    height: 1.2,
  );
}

/// Predictive-back builder with the unified duration token.
///
/// batch233: the framework [PredictiveBackPageTransitionsBuilder]
/// is the *shared-element* variant — the outgoing page only
/// scales to 0.90 and shifts by about screenWidth/20, so the
/// previous page showed as a ~5% sliver and the preview was
/// almost invisible on device (all pages). Our pages are
/// full-screen surfaces with no shared element, so the gesture
/// preview follows the framework's full-screen variant
/// (PredictiveBackFullscreenPageTransitionsBuilder constants:
/// outgoing scales 1.0 -> 0.95 up to the commit point at
/// animation 0.65, then fades out revealing the previous page
/// in full; the previous page scales 0.95 -> 1.0 and settles
/// from a screenWidth/20 offset). It is spelled out here
/// instead of delegating to that builder because its
/// non-gesture fallback is Zoom, which would change every
/// push / programmatic pop; those keep the FadeForwards
/// fallback exactly as before.
class MoliPredictiveBackTransitionsBuilder
    extends PredictiveBackPageTransitionsBuilder {
  const MoliPredictiveBackTransitionsBuilder();

  @override
  Duration get transitionDuration => MoliMotion.pageTransition;

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    return _MoliPredictiveBackTransition<T>(
      route: route,
      animation: animation,
      secondaryAnimation: secondaryAnimation,
      child: child,
    );
  }
}

enum _MoliBackPhase { idle, start, update, commit, cancel }

/// Gesture detector + full-screen preview for
/// [MoliPredictiveBackTransitionsBuilder]. Mirrors the
/// framework detector: only the current route claims the
/// gesture (button events and routes whose entrance has not
/// completed are refused, as stock), progress drives the route
/// animation, cancel rebounds and commit pops once — all via
/// the route's own handlers.
class _MoliPredictiveBackTransition<T> extends StatefulWidget {
  const _MoliPredictiveBackTransition({
    required this.route,
    required this.animation,
    required this.secondaryAnimation,
    required this.child,
  });

  final PageRoute<T> route;
  final Animation<double> animation;
  final Animation<double> secondaryAnimation;
  final Widget child;

  @override
  State<_MoliPredictiveBackTransition<T>> createState() =>
      _MoliPredictiveBackTransitionState<T>();
}

class _MoliPredictiveBackTransitionState<T>
    extends State<_MoliPredictiveBackTransition<T>>
    with WidgetsBindingObserver {
  _MoliBackPhase _phase = _MoliBackPhase.idle;
  bool _claimed = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  bool handleStartBackGesture(PredictiveBackEvent backEvent) {
    final route = widget.route;
    if (backEvent.isButtonEvent ||
        !route.isCurrent ||
        !route.popGestureEnabled) {
      return false;
    }
    _claimed = true;
    route.handleStartBackGesture(progress: 1 - backEvent.progress);
    if (mounted) setState(() => _phase = _MoliBackPhase.start);
    return true;
  }

  @override
  void handleUpdateBackGestureProgress(PredictiveBackEvent backEvent) {
    if (!_claimed) return;
    _phase = _MoliBackPhase.update;
    widget.route.handleUpdateBackGestureProgress(
      progress: 1 - backEvent.progress,
    );
  }

  @override
  void handleCancelBackGesture() {
    if (!_claimed) return;
    _claimed = false;
    if (mounted) setState(() => _phase = _MoliBackPhase.cancel);
    widget.route.handleCancelBackGesture();
  }

  @override
  void handleCommitBackGesture() {
    if (!_claimed) return;
    _claimed = false;
    if (mounted) setState(() => _phase = _MoliBackPhase.commit);
    widget.route.handleCommitBackGesture();
  }

  @override
  Widget build(BuildContext context) {
    final route = widget.route;
    if (!route.popGestureInProgress) {
      // Push / programmatic pop: FadeForwards, unchanged.
      return FadeForwardsPageTransitionsBuilder().buildTransitions(
        route,
        context,
        widget.animation,
        widget.secondaryAnimation,
        widget.child,
      );
    }
    // Full-screen preview (framework constants): the commit
    // point is animation 0.65 (gesture progress 0.35).
    const commitAt = 0.65;
    final width = MediaQuery.widthOf(context);
    final xShift = width / 20.0 - 8.0;
    return AnimatedBuilder(
      animation: Listenable.merge(<Listenable>[
        widget.animation,
        widget.secondaryAnimation,
      ]),
      builder: (context, child) {
        final animation = widget.animation.value.clamp(0.0, 1.0);
        final secondary = widget.secondaryAnimation.value.clamp(0.0, 1.0);
        Widget result = child!;
        if (route.isCurrent) {
          // Outgoing page: scale 1.0 -> 0.95 by the commit
          // point, then fade out so the previous page is
          // fully revealed.
          final t = ((1 - animation) / (1 - commitAt)).clamp(0.0, 1.0);
          final scale = 1.0 - 0.05 * t;
          final faded = _phase == _MoliBackPhase.commit || animation < commitAt;
          result = Transform.scale(
            scale: scale,
            child: AnimatedOpacity(
              opacity: faded ? 0.0 : 1.0,
              duration: const Duration(milliseconds: 100),
              child: result,
            ),
          );
        } else {
          // Previous page: settle from a slight offset/scale
          // to full size as the gesture progresses.
          final t = (secondary / (1 - commitAt)).clamp(0.0, 1.0);
          result = Transform.translate(
            offset: Offset(xShift * (1 - t), 0),
            child: Transform.scale(
              scale: 0.95 + 0.05 * t,
              child: Opacity(opacity: 0.95 + 0.05 * t, child: result),
            ),
          );
        }
        return ClipRRect(
          borderRadius:
              MediaQuery.displayCornerRadiiOf(context) ??
              const BorderRadius.all(Radius.circular(32)),
          child: result,
        );
      },
      child: widget.child,
    );
  }
}

/// Framework FadeForwards builder at the same unified duration
/// token, so desktop enter/reverse match Android exactly.
class MoliFadeForwardsTransitionsBuilder
    extends FadeForwardsPageTransitionsBuilder {
  const MoliFadeForwardsTransitionsBuilder();

  @override
  Duration get transitionDuration => MoliMotion.pageTransition;
}

class MoliMotion {
  const MoliMotion._();

  // 1.0.7 animation audit: no hand-written curves or durations —
  // these are aliases for the framework's Material 3 motion tokens
  // (Durations / Easing in package:flutter/material.dart), picked
  // at the short end of the scale to keep the 1.0.3 anti-damping
  // feel (fast 140 / normal 220 / slow 360 hand-tuned values map
  // to short3 150 / short4 200 / medium3 350; the old strong
  // hand-written ease-out maps to emphasizedDecelerate, and the
  // old emphasized curve to the M3 standard curve).
  // Finger-following gestures never use these — they are 1:1.
  static const fast = Durations.medium1;
  static const normal = Durations.medium1;
  static const slow = Durations.medium1;
  static const curve = Easing.emphasizedDecelerate;
  static const emphasized = Easing.standard;

  /// Theme switch cross-fade (1.0.9): 250ms framework AnimatedTheme,
  /// opaque surfaces throughout so there is never a white flash.
  static const themeSwitch = Durations.medium1;

  /// Unified page transition (1.0.10; sheets/dialogs joined
  /// 1.0.16): every pushed route in the app — pages, sheets and
  /// dialogs alike — is a framework page route carrying
  /// [MaterialRouteTransitionMixin] (pages via
  /// [MaterialPageRoute]; sheets and dialogs via the same mixin
  /// on a non-opaque [PageRoute], so the page underneath shows
  /// around them), so push and pop / predictive-back all run
  /// the one [PageTransitionsTheme] builder below (Android
  /// PredictiveBack → FadeForwards fallback, iOS Cupertino,
  /// desktop FadeForwards) — reader, detail, highlights,
  /// bookmarks, search, drawers, dialogs, no exceptions and no
  /// hand-written route transition anywhere.
  // 1.0.19 unifies every in-app animation at Durations.medium1
  // (250ms) at the user's call (1.0.18 was 200ms): the framework claims a
  // predictive-back gesture only once the entrance animation
  // completes, so a shorter entrance shrinks the window where
  // an immediate edge swipe gets no preview. The builders below
  // override only this duration; the transition itself stays
  // the framework's, enter and reverse share the one token
  // (reverseTransitionDuration follows transitionDuration in
  // both builders, so return matches enter exactly), and
  // system-run motion (predictive-back finger tracking,
  // status bar, keyboard) is untouched.
  static const pageTransition = Durations.medium1;

  /// Shelf ↔ settings root-page switch (1.0.10): the two root pages
  /// are siblings, not routes, so they cannot run the route
  /// transition; instead they mirror its FadeForwards timing —
  /// the outgoing page fades out over the first quarter
  /// ([rootSwitchOut]) while the incoming page fades in over the
  /// full [pageTransition] ([rootSwitchIn]) on the same framework
  /// curve, over an opaque surface backing. The old simultaneous
  /// 250ms cross-fade let the shelf's continue card / toolbar ghost
  /// through the settings page; with the outgoing page gone in the
  /// first quarter there is nothing left to ghost.
  // batch188：新页立即不透明，不再淡入露底色闪屏。
  static const rootSwitchIn = Duration.zero;
  // A quarter of pageTransition (250ms / 4), as FadeForwards
  // fades the outgoing page over its first quarter.
  static const rootSwitchOut = Duration(milliseconds: 62);
  static const rootSwitchCurve = Curves.easeInOutCubicEmphasized;
}

class MoliTheme {
  const MoliTheme._();

  /// 白天 — #F4F8FF paper, white card, #1565E8 accent.
  static ThemeData light() => _build(
    const ColorScheme(
      brightness: Brightness.light,
      primary: MoliColors.accent,
      onPrimary: MoliColors.card,
      primaryContainer: MoliColors.accentSoft,
      onPrimaryContainer: MoliColors.ink,
      secondary: Color(0xFF405A7D),
      onSecondary: MoliColors.card,
      secondaryContainer: MoliColors.accentSoft,
      onSecondaryContainer: MoliColors.ink,
      tertiary: MoliColors.accent,
      onTertiary: MoliColors.card,
      tertiaryContainer: MoliColors.accentSoft,
      onTertiaryContainer: MoliColors.ink,
      // No third chromatic colour: errors speak in blue ink,
      // distinguished by wording and toast duration, not by a red
      // the palette does not own. error == onSurface is a
      // deliberate design trade-off, pending the user's call
      // (keep, or move to a blue container accent) — do not
      // change without that decision (1.0.11 note).
      error: MoliColors.ink,
      onError: MoliColors.card,
      errorContainer: MoliColors.accentSoft,
      onErrorContainer: MoliColors.ink,
      surface: MoliColors.paper,
      onSurface: MoliColors.ink,
      onSurfaceVariant: MoliColors.secondary,
      surfaceContainerLowest: MoliColors.card,
      surfaceContainerLow: Color(0xFFF8FBFF),
      surfaceContainer: Color(0xFFEAF2FF),
      surfaceContainerHigh: Color(0xFFE0EBFC),
      surfaceContainerHighest: Color(0xFFD6E5FA),
      outline: Color(0xFFA8BCD4),
      outlineVariant: MoliColors.hairline,
      inverseSurface: MoliColors.ink,
      onInverseSurface: MoliColors.card,
      inversePrimary: MoliColors.nightAccent,
      surfaceTint: Colors.transparent,
      shadow: MoliColors.accent,
      scrim: MoliColors.ink,
    ),
    MoliSemanticColors.light,
  );

  /// 黑夜 — #0B1220 night, #141D2E card, #6FA8FF accent.
  static ThemeData dark() => _build(
    const ColorScheme(
      brightness: Brightness.dark,
      primary: MoliColors.nightAccent,
      onPrimary: MoliColors.night,
      primaryContainer: MoliColors.nightAccentSoft,
      onPrimaryContainer: MoliColors.nightText,
      secondary: MoliColors.nightHighlight,
      onSecondary: MoliColors.night,
      secondaryContainer: MoliColors.nightAccentSoft,
      onSecondaryContainer: MoliColors.nightText,
      tertiary: MoliColors.nightAccent,
      onTertiary: MoliColors.night,
      tertiaryContainer: MoliColors.nightAccentSoft,
      onTertiaryContainer: MoliColors.nightText,
      error: MoliColors.nightText,
      onError: MoliColors.night,
      errorContainer: MoliColors.nightAccentSoft,
      onErrorContainer: MoliColors.nightText,
      surface: MoliColors.night,
      onSurface: MoliColors.nightText,
      onSurfaceVariant: MoliColors.nightSecondary,
      // 1.0.13 黑夜统一面色: cards/drawers/dialogs all sit on
      // nightCard above the night ground — never darker than the
      // page (the old M3 ladder made drawers darker than the page
      // they covered, four card colours app-wide).
      surfaceContainerLowest: MoliColors.nightCard,
      surfaceContainerLow: MoliColors.nightCard,
      surfaceContainer: MoliColors.nightCard,
      surfaceContainerHigh: Color(0xFF1B2942),
      surfaceContainerHighest: Color(0xFF24365A),
      outline: Color(0xFF3D5173),
      outlineVariant: MoliColors.nightHairline,
      // Toast/tooltip/slider bubble: deep blue-grey, not a white
      // flash block at night (1.0.13).
      inverseSurface: Color(0xFF24365A),
      onInverseSurface: MoliColors.nightText,
      inversePrimary: MoliColors.nightAccent,
      surfaceTint: Colors.transparent,
      shadow: Color(0xFF02060F),
      scrim: Color(0xFF02060F),
    ),
    MoliSemanticColors.dark,
  );

  static ThemeData _build(ColorScheme scheme, MoliSemanticColors semantic) {
    final brightness = scheme.brightness;
    final isLight = brightness == Brightness.light;
    final accent = semantic.accent;
    final base = ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: scheme,
      scaffoldBackgroundColor: scheme.surface,
      fontFamily: MoliType.sansFamily,
      fontFamilyFallback: MoliType.sansFallback,
      // Splash/hover/focus speak the accent, never the M3 seed.
      splashColor: accent.withValues(alpha: 0.12),
      highlightColor: accent.withValues(alpha: 0.06),
      hoverColor: accent.withValues(alpha: 0.05),
      focusColor: accent.withValues(alpha: 0.10),
      splashFactory: InkSparkle.splashFactory,
      visualDensity: VisualDensity.standard,
      extensions: [semantic],
      // 1.0.7: framework transitions only — no hand-written page
      // transition. The 1.0.6 custom builder faded the outgoing
      // page to transparent over a still-legible page underneath
      // (double-exposure ghosting on device), so it was deleted
      // outright rather than patched.
      pageTransitionsTheme: const PageTransitionsTheme(
        builders: {
          // Android: full-screen predictive-back preview
          // (batch233; the shared-element variant only revealed
          // a sliver of the previous page) — outgoing page
          // shrinks slightly then fades past the commit point,
          // previous page fully revealed, settle home on
          // cancel; push and programmatic pop fall back to
          // FadeForwards over an opaque surface backing. The
          // manifest's enableOnBackInvokedCallback="true" is what
          // makes Android 14+ deliver the gesture events it eats.
          // Iron rule (1.0.11): one back, done, from every page
          // and drawer, layers or not — no route in the shell
          // vetoes popping (the old settings-root and welcome
          // PopScope two-steps are deleted). Every route claims
          // the gesture through this builder: since 1.0.16
          // sheets and dialogs are non-opaque page routes with
          // MaterialRouteTransitionMixin too, so the framework
          // detector previews, rebounds
          // on cancel and pops once on commit for them exactly
          // as for a full page — no forwarder, no second
          // animation system. Menus claim nothing and a commit
          // falls through to handlePopRoute, popping the top
          // route once.
          // Root pages have nothing to pop, so back there
          // is the system's (exit), never a tab switch.
          TargetPlatform.android: MoliPredictiveBackTransitionsBuilder(),
          // iOS / macOS: the platform edge-swipe transition. (The
          // iOS platform folder is currently removed; this branch
          // is inert until it returns.)
          TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
          TargetPlatform.macOS: CupertinoPageTransitionsBuilder(),
          // Desktop: framework FadeForwards, no gesture events.
          TargetPlatform.windows: MoliFadeForwardsTransitionsBuilder(),
          TargetPlatform.linux: MoliFadeForwardsTransitionsBuilder(),
        },
      ),
    );

    return base.copyWith(
      textTheme: base.textTheme.apply(
        fontFamily: MoliType.sansFamily,
        fontFamilyFallback: MoliType.sansFallback,
        bodyColor: scheme.onSurface,
        displayColor: scheme.onSurface,
      ),
      iconTheme: IconThemeData(color: scheme.onSurface, size: 22),
      dividerTheme: DividerThemeData(
        color: scheme.outlineVariant,
        thickness: 1,
        space: 1,
      ),
      // Status-bar / gesture-bar icons follow the theme (1.0.9);
      // app.dart also annotates the root so pages without an
      // AppBar (the whole shell) get the same treatment.
      appBarTheme: AppBarThemeData(
        backgroundColor: scheme.surface,
        foregroundColor: scheme.onSurface,
        elevation: 0,
        scrolledUnderElevation: 0,
        surfaceTintColor: Colors.transparent,
        systemOverlayStyle: systemOverlayStyle(brightness),
      ),
      cardTheme: CardThemeData(
        color: semantic.card,
        elevation: 0,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: MoliRadius.mediumBorder,
          side: BorderSide(color: scheme.outlineVariant),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: scheme.primary,
          foregroundColor: scheme.onPrimary,
          disabledBackgroundColor: scheme.primary.withValues(alpha: 0.35),
          disabledForegroundColor: scheme.onPrimary.withValues(alpha: 0.7),
          minimumSize: const Size(0, 48),
          padding: const EdgeInsets.symmetric(
            horizontal: MoliSpace.xl,
            vertical: MoliSpace.md,
          ),
          elevation: 0,
          shadowColor: Colors.transparent,
          shape: const StadiumBorder(),
          textStyle: MoliType.sans(
            fontSize: 14,
            fontWeight: FontWeight.w600,
            letterSpacing: 0.6,
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: scheme.onSurface,
          minimumSize: const Size(0, 48),
          padding: const EdgeInsets.symmetric(
            horizontal: MoliSpace.xl,
            vertical: MoliSpace.md,
          ),
          elevation: 0,
          side: BorderSide(color: scheme.outlineVariant),
          shape: const StadiumBorder(),
          textStyle: MoliType.sans(
            fontSize: 13.5,
            fontWeight: FontWeight.w600,
            letterSpacing: 0.5,
          ),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: accent,
          minimumSize: const Size(0, 48),
          padding: const EdgeInsets.symmetric(
            horizontal: MoliSpace.lg,
            vertical: MoliSpace.md,
          ),
          shape: const StadiumBorder(),
          textStyle: MoliType.sans(fontSize: 13, fontWeight: FontWeight.w600),
        ),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(
          foregroundColor: scheme.onSurface,
          highlightColor: accent.withValues(alpha: 0.08),
          hoverColor: accent.withValues(alpha: 0.05),
          shape: const CircleBorder(),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: semantic.card,
        isDense: true,
        hintStyle: MoliType.sans(
          fontSize: 13.5,
          color: scheme.onSurfaceVariant,
        ),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: MoliSpace.lg,
          vertical: MoliSpace.md,
        ),
        border: OutlineInputBorder(
          borderRadius: MoliRadius.mediumBorder,
          borderSide: BorderSide(color: scheme.outlineVariant),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: MoliRadius.mediumBorder,
          borderSide: BorderSide(color: scheme.outlineVariant),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: MoliRadius.mediumBorder,
          borderSide: BorderSide(color: accent, width: 1.2),
        ),
      ),
      // Cursor / selection / handles in the accent, not M3 seed blue.
      textSelectionTheme: TextSelectionThemeData(
        cursorColor: accent,
        selectionColor: accent.withValues(alpha: 0.25),
        selectionHandleColor: accent,
      ),
      // SnackBarThemeData (1.0.18): the one short-message surface
      // (moli_snackbar) follows the day/night palette — inverse
      // surface ground (day ink / night deep blue-grey, never a
      // white flash block at night), onInverse text, floating
      // rounded card. Contrast: day white on ink and night
      // nightText on #24365A both clear 4.5:1 (asserted in tests).
      snackBarTheme: SnackBarThemeData(
        backgroundColor: isLight ? semantic.card : scheme.inverseSurface,
        contentTextStyle: MoliType.sans(
          fontSize: 14,
          fontWeight: FontWeight.w600,
          color: isLight ? scheme.onSurface : scheme.onInverseSurface,
        ),
        actionTextColor: isLight ? accent : scheme.inversePrimary,
        behavior: SnackBarBehavior.floating,
        elevation: isLight ? 12 : 6,
        shape: RoundedRectangleBorder(
          borderRadius: MoliRadius.largeBorder,
          side: isLight
              ? BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.8))
              : BorderSide.none,
        ),
        // Raised clear of the floating bottom bar / reader main
        // menu (user call, 1.0.18): ~96dp above the safe area —
        // bar height plus breathing room — so it never covers
        // the last body line or the menu controls.
        insetPadding: const EdgeInsets.fromLTRB(
          MoliSpace.lg,
          0,
          MoliSpace.lg,
          96,
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: semantic.card,
        elevation: 0,
        surfaceTintColor: Colors.transparent,
        shape: const RoundedRectangleBorder(
          borderRadius: MoliRadius.largeBorder,
        ),
        titleTextStyle: MoliType.serif(
          fontSize: 22,
          fontWeight: FontWeight.w700,
          color: scheme.onSurface,
        ),
        contentTextStyle: MoliType.sans(
          fontSize: 14,
          color: scheme.onSurfaceVariant,
          height: 1.65,
        ),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: semantic.card,
        surfaceTintColor: Colors.transparent,
        textStyle: MoliType.sans(color: scheme.onSurface, fontSize: 14),
        shape: const RoundedRectangleBorder(
          borderRadius: MoliRadius.mediumBorder,
        ),
      ),
      tooltipTheme: TooltipThemeData(
        waitDuration: const Duration(milliseconds: 500),
        decoration: BoxDecoration(
          color: scheme.inverseSurface,
          borderRadius: MoliRadius.smallBorder,
        ),
        textStyle: MoliType.sans(color: scheme.onInverseSurface, fontSize: 12),
        padding: const EdgeInsets.symmetric(
          horizontal: MoliSpace.md,
          vertical: MoliSpace.sm,
        ),
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: accent,
        linearTrackColor: scheme.outlineVariant,
        circularTrackColor: scheme.outlineVariant,
      ),
      scrollbarTheme: ScrollbarThemeData(
        thickness: WidgetStateProperty.all(4),
        radius: const Radius.circular(4),
        thumbColor: WidgetStateProperty.all(
          scheme.onSurfaceVariant.withValues(alpha: 0.45),
        ),
      ),
      // --- M3 sub-themes that used to leak seed colours (1.0.9) ---
      chipTheme: ChipThemeData(
        backgroundColor: semantic.card,
        selectedColor: semantic.accentSoft,
        checkmarkColor: accent,
        disabledColor: scheme.surfaceContainer,
        side: BorderSide(color: scheme.outlineVariant),
        shape: const StadiumBorder(),
        labelStyle: MoliType.sans(
          fontSize: 13,
          fontWeight: FontWeight.w500,
          color: scheme.onSurface,
        ),
        secondaryLabelStyle: MoliType.sans(
          fontSize: 13,
          fontWeight: FontWeight.w600,
          color: scheme.onSurface,
        ),
        padding: const EdgeInsets.symmetric(
          horizontal: MoliSpace.md,
          vertical: MoliSpace.sm,
        ),
      ),
      sliderTheme: SliderThemeData(
        activeTrackColor: accent,
        inactiveTrackColor: scheme.outlineVariant,
        thumbColor: accent,
        overlayColor: accent.withValues(alpha: 0.12),
        valueIndicatorColor: scheme.inverseSurface,
        valueIndicatorTextStyle: MoliType.sans(
          fontSize: 12,
          color: scheme.onInverseSurface,
        ),
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? (isLight ? semantic.card : scheme.onPrimary)
              : semantic.card,
        ),
        trackColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? accent
              : scheme.surfaceContainerHighest,
        ),
        trackOutlineColor: WidgetStateProperty.resolveWith(
          (states) =>
              states.contains(WidgetState.selected) ? accent : scheme.outline,
        ),
      ),
      checkboxTheme: CheckboxThemeData(
        fillColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? accent
              : Colors.transparent,
        ),
        checkColor: WidgetStateProperty.all(
          isLight ? semantic.card : scheme.onPrimary,
        ),
        side: BorderSide(color: scheme.outline, width: 1.5),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
      ),
      radioTheme: RadioThemeData(
        fillColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? accent
              : scheme.onSurfaceVariant,
        ),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: SegmentedButton.styleFrom(
          backgroundColor: semantic.card,
          foregroundColor: scheme.onSurfaceVariant,
          selectedBackgroundColor: semantic.accentSoft,
          selectedForegroundColor: scheme.onSurface,
          side: BorderSide(color: scheme.outlineVariant),
          minimumSize: const Size(0, 48),
          textStyle: MoliType.sans(fontSize: 13, fontWeight: FontWeight.w600),
        ),
      ),
      listTileTheme: ListTileThemeData(
        iconColor: scheme.onSurfaceVariant,
        textColor: scheme.onSurface,
        selectedColor: accent,
        selectedTileColor: semantic.accentSoft,
        minTileHeight: 56,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: MoliSpace.lg,
          vertical: MoliSpace.sm,
        ),
        titleTextStyle: MoliType.sans(
          fontSize: 15,
          fontWeight: FontWeight.w500,
          color: scheme.onSurface,
        ),
        subtitleTextStyle: MoliType.sans(
          fontSize: 12.5,
          height: 1.45,
          color: scheme.onSurfaceVariant,
        ),
        shape: const RoundedRectangleBorder(
          borderRadius: MoliRadius.mediumBorder,
        ),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: semantic.card,
        indicatorColor: semantic.accentSoft,
        iconTheme: WidgetStateProperty.resolveWith(
          (states) => IconThemeData(
            color: states.contains(WidgetState.selected)
                ? accent
                : scheme.onSurfaceVariant,
          ),
        ),
        labelTextStyle: WidgetStateProperty.resolveWith(
          (states) => MoliType.sans(
            fontSize: 12,
            fontWeight: states.contains(WidgetState.selected)
                ? FontWeight.w600
                : FontWeight.w500,
            color: states.contains(WidgetState.selected)
                ? scheme.onSurface
                : scheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }

  /// Edge-to-edge system bars: transparent, icons dark on 白天
  /// and light on 黑夜.
  static SystemUiOverlayStyle systemOverlayStyle(Brightness brightness) {
    final isLight = brightness == Brightness.light;
    return SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: isLight ? Brightness.dark : Brightness.light,
      statusBarBrightness: isLight ? Brightness.light : Brightness.dark,
      systemNavigationBarColor: Colors.transparent,
      systemNavigationBarDividerColor: Colors.transparent,
      systemNavigationBarContrastEnforced: false,
      systemNavigationBarIconBrightness: isLight
          ? Brightness.dark
          : Brightness.light,
    );
  }
}
