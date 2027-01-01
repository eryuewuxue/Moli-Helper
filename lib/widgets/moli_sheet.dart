import 'dart:math' as math;

import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/material.dart';

import '../core/app_theme.dart';
import 'moli_route_scrim.dart';
import 'moli_page_route.dart';

/// Shared floating bottom sheet (typography, chapters, bookmarks,
/// book actions, backup, highlight editing).
///
/// Transition contract (1.0.16, true unification): a sheet is a
/// pushed full-screen page route ([MoliSheetRoute], a [PageRoute]
/// with [MaterialRouteTransitionMixin] — the exact mixin
/// [MaterialPageRoute] itself is built from — and
/// `opaque == false`), not a modal
/// bottom-sheet popup route. Push, pop and Android predictive
/// back therefore run the exact same framework transition as
/// every other page — `MoliTheme.pageTransitionsTheme`
/// (PredictiveBackPageTransitionsBuilder on Android, its
/// FadeForwards fallback for push/button/programmatic pop) —
/// with the framework's own gesture detector claiming the
/// finger, rebounding on cancel and popping once on commit.
/// The 1.0.15 gesture forwarder that relayed the gesture into a
/// popup route's controller is deleted: there is no second
/// animation system left to keep in sync, and no hand-written
/// transform/scale/curve anywhere here. Non-opaque keeps the
/// page underneath visible around the floating card (and the
/// FadeForwards delegated transition adds no opaque backing
/// for a non-opaque route), while the full-screen scrim below
/// blocks taps from reaching that page. Dialogs do the same
/// through `showMoliDialog` (moli_dialog.dart).
///
/// The drawer look is unchanged: semantic scrim (tap to close,
/// pops with null), bottom-anchored floating card (10dp side /
/// bottom margins, hairline border, 48dp handle zone) sized by
/// [MoliDrawerSpec] (35%–92% of screen height), lifted above
/// the keyboard by the bottom view inset with both height
/// bounds capped to the height actually available, so the
/// card can never overflow under the status bar or keyboard.
/// Return-value semantics are the route's: whatever the content
/// pops with is the future's value; scrim tap and back pop
/// null. Nested sheets are nested routes, so one back closes
/// exactly the top layer. The [builder] receives the sheet
/// page's own context. Do not add a per-sheet animation
/// override — change the unified page-transition config.
///
/// Handle drag-to-dismiss (1.0.16 follow-up): the page route
/// has no framework sheet drag, so the 48dp handle zone owns a
/// vertical drag — the card follows the finger 1:1 (gesture
/// displacement, no damping), the scrim fades with it, and on
/// release past 25% of the card height (or a fast downward
/// fling) the sheet pops with null, otherwise it rebounds.
/// Only the release motion is animated, on a framework
/// [AnimationController] with [Easing.standard]; the content
/// area keeps its own scrolling untouched, and dialogs
/// (moli_dialog.dart) deliberately get no drag.
/// Immersive slider drag (batch235): while a layout slider
/// inside the sheet is being dragged, the drawer card, border,
/// handle and scrim fade out so only the dragged slider row
/// floats over the page underneath; releasing (or cancelling)
/// restores everything. One controller is shared by the reader
/// interface sheet and its nested sub-sheets （边距/信息/…), so
/// every layer fades together and the body text stays visible
/// through all of them. Sheets opened without a controller —
/// every other drawer in the app — never fade.
///
/// Ownership is reference-counted: each sheet page (and the
/// interface panel) retains on mount and releases on dispose,
/// and the notifier is disposed when the last holder goes away,
/// so callers never dispose it themselves and a sheet still
/// running its exit animation can never touch a dead notifier.
class MoliSheetImmersiveController {
  /// Token of the slider row currently being dragged, null at
  /// rest. Rows compare by identity, so duplicate labels
  /// （上边距 in three sections) never light up together.
  final ValueNotifier<Object?> activeToken = ValueNotifier<Object?>(null);

  int _refs = 0;
  bool _disposed = false;

  bool get isActive => activeToken.value != null;

  void retain() => _refs++;

  void release() {
    if (--_refs <= 0 && !_disposed) {
      _disposed = true;
      activeToken.dispose();
    }
  }

  void begin(Object token) {
    if (_disposed) return;
    activeToken.value = token;
  }

  /// Only the row that began the drag may end it, so a stray
  /// pointer-up from a second finger cannot restore the drawer
  /// mid-drag.
  void end(Object token) {
    if (_disposed) return;
    if (activeToken.value == token) activeToken.value = null;
  }
}

/// Exposes the sheet's [MoliSheetImmersiveController] to its
/// content. Lookup does not register a dependency: the
/// controller identity is fixed for the sheet's lifetime, and
/// callers look it up from event handlers as well as build.
class MoliSheetImmersiveScope extends InheritedWidget {
  const MoliSheetImmersiveScope({
    super.key,
    required this.controller,
    required super.child,
  });

  final MoliSheetImmersiveController controller;

  static MoliSheetImmersiveController? maybeOf(BuildContext context) => context
      .getInheritedWidgetOfExactType<MoliSheetImmersiveScope>()
      ?.controller;

  @override
  bool updateShouldNotify(MoliSheetImmersiveScope oldWidget) =>
      controller != oldWidget.controller;
}

Future<T?> showMoliSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,

  /// 黑底抽屉（视频播放器体系：黑底白字，不用白卡）。
  bool dark = false,

  /// Opt-in immersive slider drag (batch235); null (the
  /// default) leaves the sheet exactly as before.
  MoliSheetImmersiveController? immersiveController,
}) {
  // Drawer pages keep the app theme on purpose (user定版,
  // batch235): the reader menu bar and blur bands follow the
  // custom-background tone, drawers do not — so the caller's
  // local Theme is deliberately NOT captured here, and a sheet
  // opened from the tinted reader renders exactly as before.
  return Navigator.of(context).push<T>(
    MoliSheetRoute<T>(
      builder: builder,
      dark: dark,
      immersiveController: immersiveController,
    ),
  );
}

/// The one sheet route (1.0.16): a [PageRoute] carrying
/// [MaterialRouteTransitionMixin] — the same mixin
/// [MaterialPageRoute] is `PageRoute with
/// MaterialRouteTransitionMixin` plus a builder field — but not
/// opaque, so the page underneath stays visible around the
/// floating card while every transition — entrance, exit,
/// predictive-back preview — is the theme's framework page
/// transition, identical to a normal page push/pop. Subclassing
/// [MaterialPageRoute] instead is not an option: its constructor
/// asserts `opaque`, so a non-opaque sheet cannot be one
/// honestly; composing the framework's own mixin is the clean
/// route (no post-construction flag flip).
class MoliSheetRoute<T> extends PageRoute<T>
    with
        MaterialRouteTransitionMixin<T>,
        MoliRouteScrim<T>,
        MoliImmediatePredictiveBack<T> {
  MoliSheetRoute({
    required this.builder,
    this.dark = false,
    this.immersiveController,
  });

  final bool dark;

  /// Shared immersive-drag controller (batch235), null for
  /// every sheet that does not opt in.
  final MoliSheetImmersiveController? immersiveController;

  /// Builds the sheet content inside [_MoliSheetPage].
  final WidgetBuilder builder;

  @override
  Widget buildContent(BuildContext context) => _MoliSheetPage(
    builder: builder,
    dark: dark,
    immersiveController: immersiveController,
  );

  @override
  bool get opaque => false;

  @override
  bool get maintainState => true;

  // The page underneath must not run a secondary transition:
  // without this, its FadeForwards secondary animation binds
  // to this route's animation and fades/shifts it fully away
  // behind the scrim (and the predictive-back preview shows
  // blank). Returning false keeps it on
  // kAlwaysDismissedAnimation — visible, unshifted, dimmed
  // only by the route-barrier scrim.
  @override
  bool canTransitionFrom(TransitionRoute<dynamic> previousRoute) => false;

  // Scrim: route-level barrier via MoliRouteScrim (1.0.17) —
  // outside the transition subtree, so predictive back shrinks
  // only the card, never the scrim.
}

class _MoliSheetPage extends StatefulWidget {
  const _MoliSheetPage({
    required this.builder,
    this.dark = false,
    this.immersiveController,
  });

  final WidgetBuilder builder;
  final bool dark;
  final MoliSheetImmersiveController? immersiveController;

  @override
  State<_MoliSheetPage> createState() => _MoliSheetPageState();
}

class _MoliSheetPageState extends State<_MoliSheetPage>
    with TickerProviderStateMixin {
  /// Release motion only (rebound / dismiss slide): framework
  /// controller + Easing.standard, never a hand-written curve.
  late final AnimationController _release = AnimationController(
    vsync: this,
    duration: Durations.medium1,
  )..addListener(_onReleaseTick);

  final GlobalKey _cardKey = GlobalKey();

  /// Current downward displacement of the card in dp. Driven
  /// 1:1 by the handle drag, then by [_release] on release.
  /// A notifier, not setState (batch142): dragging used to
  /// rebuild the whole sheet -- builder(context) re-ran the
  /// drawer content (lists, panels) on every drag frame. Now
  /// only the Transform around the cached card rebuilds.
  final ValueNotifier<double> _dragDy = ValueNotifier<double>(0);
  double _releaseFrom = 0;
  double _releaseTo = 0;
  bool _dismissing = false;

  /// Immersive fade (batch235): 0 at rest, 1 while a slider
  /// inside is dragged. Drives the card/border/handle alpha in
  /// build and the route scrim fraction on every tick, so all
  /// layers fade in step. The content itself is untouched —
  /// rows fade individually in the panel, the dragged row stays
  /// mounted and keeps its gesture.
  late final AnimationController _immersive = AnimationController(
    vsync: this,
    duration: Durations.short4,
  )..addListener(_onImmersiveTick);

  @override
  void initState() {
    super.initState();
    final controller = widget.immersiveController;
    if (controller != null) {
      controller.retain();
      controller.activeToken.addListener(_onImmersiveChanged);
    }
  }

  void _onImmersiveChanged() {
    final active = widget.immersiveController?.isActive ?? false;
    if (active) {
      _immersive.forward();
    } else {
      _immersive.reverse();
    }
  }

  void _onImmersiveTick() {
    final route = ModalRoute.of(context);
    if (route is MoliSheetRoute) {
      route.scrimImmersiveFraction.value = Easing.emphasizedDecelerate
          .transform(_immersive.value);
    }
  }

  @override
  void dispose() {
    final controller = widget.immersiveController;
    if (controller != null) {
      controller.activeToken.removeListener(_onImmersiveChanged);
      controller.release();
    }
    _immersive.dispose();
    _dragDy.dispose();
    _release.dispose();
    super.dispose();
  }

  double get _cardHeight {
    final box = _cardKey.currentContext?.findRenderObject() as RenderBox?;
    return box?.size.height ?? 0;
  }

  void _syncScrim() {
    final route = ModalRoute.of(context);
    if (route is MoliSheetRoute) {
      final height = _cardHeight;
      route.scrimDragFraction.value = height > 0
          ? (_dragDy.value / height).clamp(0.0, 1.0)
          : 0.0;
    }
  }

  void _onReleaseTick() {
    final t = Easing.standard.transform(_release.value);
    _dragDy.value = _releaseFrom + (_releaseTo - _releaseFrom) * t;
    _syncScrim();
    if (_release.isCompleted && _dismissing && mounted) {
      // One layer only, and never resurrect: if this route is
      // still current, pop it. If something already popped it
      // (scrim / content button / predictive-back commit), it
      // is inactive and there is nothing to do — popping again
      // would close the page underneath. If it is still active
      // but covered (an in-flight tap or keyboard activation
      // pushed a new page during the slide-out, which
      // AbsorbPointer cannot cancel), remove this route from
      // under the new page instead of swallowing the dismiss
      // and resurrecting an off-screen sheet with an invisible
      // scrim.
      final route = ModalRoute.of(context);
      if (route == null) return;
      if (route.isCurrent) {
        Navigator.of(context).pop();
      } else if (route.isActive) {
        Navigator.of(context).removeRoute(route);
      }
    }
  }

  void _animateTo(double target, {required bool dismiss}) {
    _releaseFrom = _dragDy.value;
    _releaseTo = target;
    if (dismiss && !_dismissing) {
      // AbsorbPointer flips once for the dismiss slide; the
      // slide itself runs on the notifier, no per-frame rebuild.
      setState(() => _dismissing = true);
    } else {
      _dismissing = dismiss;
    }
    _release.forward(from: 0);
  }

  void _onDragStart(DragStartDetails _) {
    if (_dismissing) return;
    // Immersive slider drag (batch235): the invisible handle
    // must not dismiss the sheet under a second finger.
    if (widget.immersiveController?.isActive ?? false) return;
    _release.stop();
  }

  void _onDragUpdate(DragUpdateDetails details) {
    if (_dismissing) return;
    if (widget.immersiveController?.isActive ?? false) return;
    // 1:1 with the finger, no damping; upward past rest clamps,
    // and travel caps just past the card's own height so the
    // dismiss slide never has to travel back up.
    final cap = _cardHeight > 0 ? _cardHeight + 10 : double.infinity;
    _dragDy.value = (_dragDy.value + details.delta.dy).clamp(0.0, cap);
    _syncScrim();
  }

  void _onDragEnd(DragEndDetails details) {
    if (_dismissing) return;
    if (widget.immersiveController?.isActive ?? false) {
      // Handle drag that began before the slider drag: rebound
      // instead of dismissing or leaving the card displaced.
      _animateTo(0, dismiss: false);
      return;
    }
    final height = _cardHeight;
    final velocity = details.primaryVelocity ?? 0;
    // Framework bottom-sheet fling threshold is 700dp/s; the
    // distance threshold is a quarter of the card.
    if (height > 0 &&
        velocity > -700 &&
        (_dragDy.value > height * 0.25 || velocity > 700)) {
      _animateTo(height + 10, dismiss: true);
    } else {
      _animateTo(0, dismiss: false);
    }
  }

  void _onDragCancel() {
    if (_dismissing) return;
    _animateTo(0, dismiss: false);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final media = MediaQuery.of(context);
    // Height the card may actually occupy: screen minus the
    // keyboard inset it floats above and the top system inset
    // it must not slide under. Both drawer bounds cap to it,
    // so a tall keyboard can neither push the card off the top
    // nor leave the 35% floor taller than the space left.
    final availableHeight = math.max(
      0.0,
      media.size.height - media.viewInsets.bottom - media.padding.top,
    );
    final spec = MoliDrawerSpec.constraintsFor(media.size);
    final constraints = BoxConstraints(
      maxWidth: spec.maxWidth,
      minHeight: math.min(spec.minHeight, availableHeight),
      maxHeight: math.min(spec.maxHeight, availableHeight),
    );
    // While the dismiss slide runs, absorb all pointer input:
    // a fast tap on a push-type content button would otherwise
    // cover this route, the isCurrent guard would swallow the
    // pending pop, and the sheet would resurrect off-screen
    // with an invisible scrim blocking the page underneath.
    // Transparent Scaffold (1.0.17): SnackBar messages raised
    // inside the drawer render in this top route, not under it.
    // resizeToAvoidBottomInset stays off — the keyboard lift is
    // the manual viewInsets padding below.
    // Own ScaffoldMessenger: without it the root messenger
    // renders the same SnackBar in every registered Scaffold
    // (root + this drawer) — duplicate bars.
    return ScaffoldMessenger(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        resizeToAvoidBottomInset: false,
        body: AbsorbPointer(
          absorbing: _dismissing,
          child: Stack(
            children: [
              // The full-screen Scaffold absorbs taps above the
              // card before they can reach the route barrier,
              // so forward them as the scrim dismissal here
              // (painting stays on the barrier, untransformed).
              Positioned.fill(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () {
                    // Invisible scrim must not close the sheet
                    // under a second finger mid slider-drag.
                    if (widget.immersiveController?.isActive ?? false) {
                      return;
                    }
                    Navigator.of(context).maybePop();
                  },
                ),
              ),
              Align(
                alignment: Alignment.bottomCenter,
                child: Padding(
                  padding: EdgeInsets.only(bottom: media.viewInsets.bottom),
                  child: ValueListenableBuilder<double>(
                    valueListenable: _dragDy,
                    builder: (context, dy, child) => Transform.translate(
                      offset: Offset(0, dy),
                      child: child,
                    ),
                    child: ConstrainedBox(
                      // Unified drawer spec (1.0.10): 35%–92% of screen
                      // height, content-adaptive between, internal scroll
                      // past the cap — one token for every sheet in the
                      // app, capped to the available height above.
                      constraints: constraints,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
                        // RepaintBoundary (1.0.11 frame audit): the
                        // entrance/exit transition then moves a cached
                        // layer instead of repainting the whole drawer
                        // (shadow/border/content) every frame. The
                        // handle drag translates the same cached layer.
                        child: RepaintBoundary(
                          // Immersive fade (batch235): only the card
                          // paint (fill, border, handle) follows the
                          // fade; the content is passed as the
                          // AnimatedBuilder child so it is neither
                          // rebuilt nor remounted per fade frame —
                          // the dragged slider keeps its gesture.
                          // Without a controller the fade stays at
                          // 0 and every alpha below is the original.
                          child: AnimatedBuilder(
                            animation: _immersive,
                            builder: (context, child) {
                              final t = Easing.emphasizedDecelerate.transform(
                                _immersive.value,
                              );
                              final keep = 1 - t;
                              final cardColor = widget.dark
                                  ? Colors.black
                                  : scheme.surfaceContainerLowest;
                              final borderColor = widget.dark
                                  ? Colors.white24
                                  : MoliSemanticColors.of(context).hairline;
                              return Material(
                                key: _cardKey,
                                color: cardColor.withValues(
                                  alpha: cardColor.a * keep,
                                ),
                                elevation: 0,
                                borderRadius: const BorderRadius.vertical(
                                  top: Radius.circular(MoliRadius.large),
                                  bottom: Radius.circular(MoliRadius.large),
                                ),
                                clipBehavior: Clip.antiAlias,
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    border: Border.all(
                                      color: borderColor.withValues(
                                        alpha: borderColor.a * keep,
                                      ),
                                    ),
                                    borderRadius: const BorderRadius.vertical(
                                      top: Radius.circular(MoliRadius.large),
                                      bottom: Radius.circular(MoliRadius.large),
                                    ),
                                  ),
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      // 48dp grab zone owning the drag-to-
                                      // dismiss gesture; the content below
                                      // keeps its own scrolling, so the two
                                      // never fight in the gesture arena.
                                      Opacity(
                                        opacity: keep,
                                        child: Semantics(
                                          label: '下拉关闭',
                                          child: GestureDetector(
                                            key: const ValueKey(
                                              'moli-sheet-handle',
                                            ),
                                            behavior: HitTestBehavior.opaque,
                                            // Replay the pre-acceptance travel
                                            // as the first update, so the card
                                            // tracks 1:1 from touch-down even
                                            // if the arena ever delays winning
                                            // (no touch-slop dead zone).
                                            dragStartBehavior:
                                                DragStartBehavior.down,
                                            onVerticalDragStart: _onDragStart,
                                            onVerticalDragUpdate: _onDragUpdate,
                                            onVerticalDragEnd: _onDragEnd,
                                            onVerticalDragCancel: _onDragCancel,
                                            child: const SizedBox(
                                              height: 48,
                                              child: Center(
                                                child: _SheetHandle(),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                      child!,
                                    ],
                                  ),
                                ),
                              );
                            },
                            child: Flexible(
                              child: widget.immersiveController == null
                                  ? widget.builder(context)
                                  : MoliSheetImmersiveScope(
                                      controller: widget.immersiveController!,
                                      child: widget.builder(context),
                                    ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Owns dialog/sheet controllers for exactly the route's lifetime.
///
/// A route's future completes the moment it is popped, but its
/// widget stays in the tree for the whole exit animation (the
/// 250ms page transition) and can rebuild then — e.g. when the
/// keyboard inset collapses. Disposing a
/// [TextEditingController]/[PageController]
/// right after `await showMoliSheet(...)` therefore risks
/// "used after being disposed" during that animation. Wrapping the
/// sheet/dialog content in this widget defers disposal to
/// [State.dispose], which runs only once the route's element is
/// actually removed. Ownership transfers: callers must not dispose
/// [controllers] themselves, nor read them after the route closes
/// (capture the value before popping instead).
class ControllerOwner extends StatefulWidget {
  const ControllerOwner({
    super.key,
    required this.controllers,
    required this.child,
  });

  final List<ChangeNotifier> controllers;
  final Widget child;

  @override
  State<ControllerOwner> createState() => _ControllerOwnerState();
}

class _ControllerOwnerState extends State<ControllerOwner> {
  @override
  void dispose() {
    for (final controller in widget.controllers) {
      controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class _SheetHandle extends StatelessWidget {
  const _SheetHandle();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ExcludeSemantics(
      child: Container(
        width: 38,
        height: 4,
        decoration: BoxDecoration(
          color: scheme.onSurface.withValues(alpha: 0.16),
          borderRadius: MoliRadius.pillBorder,
        ),
      ),
    );
  }
}

/// Sheet title block. Alignment contract (1.0.9, audit D5): the
/// heading owns the sheet's left inset ([MoliSpace.sheetInset]) —
/// callers must NOT wrap it in horizontal padding. Three callers
/// used to add their own 22–24dp on top, pushing the title to a
/// 46–48dp left edge while the body sat at 24; those wrappers are
/// the integration fix, this widget's inset is the single source.
class SheetHeading extends StatelessWidget {
  const SheetHeading({
    super.key,
    this.overline,
    required this.title,
    this.trailing,
  });

  /// Optional English overline. Menu sheets omit it (the user asked
  /// for no English small print there); existing callers that pass
  /// one render exactly as before.
  final String? overline;
  final String title;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        MoliSpace.sheetInset,
        MoliSpace.sm,
        MoliSpace.lg,
        MoliSpace.lg,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (overline != null && overline!.isNotEmpty) ...[
                  Text(
                    overline!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: MoliType.overline.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: MoliSpace.sm),
                ],
                Text(
                  title,
                  style: MoliType.serif(
                    fontSize: 25,
                    fontWeight: FontWeight.w700,
                    color: scheme.onSurface,
                    height: 1.25,
                  ),
                ),
              ],
            ),
          ),
          ?trailing,
        ],
      ),
    );
  }
}

/// One row of a [MoliMenuSheet]: icon + label, nothing else.
///
/// Deliberately has no subtitle field — menu drawers show the big
/// title and the actions only, no small-print explanations under
/// each item (user decision, unified with the backup sheet).
class MoliMenuItem {
  const MoliMenuItem({
    this.key,
    this.icon,
    required this.label,
    this.trailing,
    this.onTap,
    this.selected = false,
  });

  /// Optional key for the row (tests / finders).
  final Key? key;

  /// Leading icon; omit for a text-only row.
  final IconData? icon;

  final String label;

  /// Trailing widget. When null the row shows a check when
  /// [selected], otherwise a chevron; pass [SizedBox.shrink] to
  /// show nothing (e.g. unselected rows of a picker).
  final Widget? trailing;

  /// Null disables the row.
  final VoidCallback? onTap;

  /// Highlights the row (primary container, bold label, check).
  final bool selected;
}

/// The one menu-drawer shape: a [SheetHeading] big title (25pt
/// serif, no English overline) over a stack of [MoliMenuItem]
/// cards. Used by the shelf import / sort / tools drawers; the
/// backup sheet keeps its filled/outlined buttons under the same
/// heading. Scrolls internally when the items overflow the card.
class MoliMenuSheet extends StatelessWidget {
  const MoliMenuSheet({
    super.key,
    required this.title,
    required this.items,
    this.trailing,
  });

  final String title;
  final List<MoliMenuItem> items;

  /// Optional widget at the heading's right edge.
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    // 内容多时懒构建：旧实现 SingleChildScrollView+Column 在
    // 抽屉转场首帧把全部行（几百项）一次构建完，打开掉帧。
    // 项少时保持原样整表构建（高度贴合内容）；项多时
    // ListView.builder 只建可见行，高度按行高估算封顶。
    if (items.length > 8) {
      final maxBody = MediaQuery.sizeOf(context).height * 0.85 - 72;
      final estimated = items.length * 66.0 + MoliSpace.xl;
      return SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SheetHeading(title: title, trailing: trailing),
            SizedBox(
              height: math.min(estimated, maxBody),
              child: ListView.builder(
                padding: const EdgeInsets.fromLTRB(
                  MoliSpace.sheetInset,
                  0,
                  MoliSpace.sheetInset,
                  MoliSpace.xl,
                ),
                scrollCacheExtent: const ScrollCacheExtent.pixels(240),
                itemCount: items.length,
                itemBuilder: (context, i) => Padding(
                  padding: EdgeInsets.only(top: i == 0 ? 0 : 8),
                  child: _MoliMenuRow(item: items[i]),
                ),
              ),
            ),
          ],
        ),
      );
    }
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.only(bottom: MoliSpace.xl),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SheetHeading(title: title, trailing: trailing),
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: MoliSpace.sheetInset,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (var i = 0; i < items.length; i++) ...[
                      if (i > 0) const SizedBox(height: 8),
                      _MoliMenuRow(item: items[i]),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MoliMenuRow extends StatelessWidget {
  const _MoliMenuRow({required this.item});

  final MoliMenuItem item;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final selected = item.selected;
    final foreground = selected ? scheme.onPrimaryContainer : scheme.onSurface;
    return Material(
      key: item.key,
      color: selected
          ? scheme.primaryContainer
          : scheme.surfaceContainerLow.withValues(alpha: 0.9),
      borderRadius: BorderRadius.circular(18),
      clipBehavior: Clip.antiAlias,
      child: ListTile(
        minTileHeight: 58,
        leading: item.icon == null
            ? null
            : Icon(
                item.icon,
                color: selected ? scheme.onPrimaryContainer : scheme.primary,
              ),
        title: Text(
          item.label,
          style: MoliType.sans(
            fontSize: 16,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
            color: foreground,
          ),
        ),
        trailing:
            item.trailing ??
            (selected
                ? Icon(Icons.check_rounded, color: foreground)
                : Icon(
                    Icons.chevron_right_rounded,
                    color: scheme.onSurfaceVariant,
                  )),
        onTap: item.onTap,
      ),
    );
  }
}
