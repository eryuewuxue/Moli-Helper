import 'dart:math' as math;

import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/material.dart';

import '../core/app_theme.dart';
import '../core/liquid_glass.dart';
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
Future<T?> showMoliSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,

  /// 黑底抽屉（视频播放器体系：黑底白字，不用白卡）。
  bool dark = false,
}) {
  return Navigator.of(context)
      .push<T>(MoliSheetRoute<T>(builder: builder, dark: dark));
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
  MoliSheetRoute({required this.builder, this.dark = false});

  final bool dark;

  /// Builds the sheet content inside [_MoliSheetPage].
  final WidgetBuilder builder;

  @override
  Widget buildContent(BuildContext context) =>
      _MoliSheetPage(builder: builder, dark: dark);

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
  const _MoliSheetPage({required this.builder, this.dark = false});

  final WidgetBuilder builder;
  final bool dark;

  @override
  State<_MoliSheetPage> createState() => _MoliSheetPageState();
}

class _MoliSheetPageState extends State<_MoliSheetPage>
    with SingleTickerProviderStateMixin {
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

  @override
  void dispose() {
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
    _release.stop();
  }

  void _onDragUpdate(DragUpdateDetails details) {
    if (_dismissing) return;
    // 1:1 with the finger, no damping; upward past rest clamps,
    // and travel caps just past the card's own height so the
    // dismiss slide never has to travel back up.
    final cap = _cardHeight > 0 ? _cardHeight + 10 : double.infinity;
    _dragDy.value = (_dragDy.value + details.delta.dy).clamp(0.0, cap);
    _syncScrim();
  }

  void _onDragEnd(DragEndDetails details) {
    if (_dismissing) return;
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
                  onTap: () => Navigator.of(context).maybePop(),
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
                          child: MoliGlassSurface(
                            key: _cardKey,
                            strength: MoliGlassStrength.overlay,
                            borderRadius: const BorderRadius.vertical(
                              top: Radius.circular(MoliRadius.large),
                              bottom: Radius.circular(MoliRadius.large),
                            ),
                            fallbackColor: widget.dark
                                ? Colors.black
                                : scheme.surfaceContainerLowest,
                            fallbackBorder: widget.dark
                                ? Colors.white24
                                : MoliSemanticColors.of(context).hairline,
                            baseColor: widget.dark ? Colors.black : null,
                            darkOverride: widget.dark ? true : null,
                            child: Material(
                              color: Colors.transparent,
                              elevation: 0,
                              borderRadius: const BorderRadius.vertical(
                                top: Radius.circular(MoliRadius.large),
                                bottom: Radius.circular(MoliRadius.large),
                              ),
                              clipBehavior: Clip.antiAlias,
                              child: DecoratedBox(
                                decoration: const BoxDecoration(),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    // 48dp grab zone owning the drag-to-
                                    // dismiss gesture; the content below
                                    // keeps its own scrolling, so the two
                                    // never fight in the gesture arena.
                                    Semantics(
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
                                          child: Center(child: _SheetHandle()),
                                        ),
                                      ),
                                    ),
                                    Flexible(child: widget.builder(context)),
                                  ],
                                ),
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
    return MoliGlassSurface(
      key: item.key,
      strength: selected ? MoliGlassStrength.accent : MoliGlassStrength.control,
      borderRadius: BorderRadius.circular(18),
      fallbackColor: selected
          ? scheme.primaryContainer
          : scheme.surfaceContainerLow.withValues(alpha: 0.9),
      baseColor: selected ? scheme.primaryContainer : null,
      shadow: false,
      child: Material(
        color: Colors.transparent,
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
      ),
    );
  }
}
