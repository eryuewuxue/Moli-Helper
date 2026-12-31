import 'package:flutter/material.dart';

import 'moli_route_scrim.dart';
import 'moli_page_route.dart';

/// The one dialog entry (1.0.16): a dialog is a pushed
/// full-screen page route ([MoliDialogRoute], a [PageRoute]
/// with [MaterialRouteTransitionMixin] — the exact mixin
/// [MaterialPageRoute] itself is built from — and
/// `opaque == false`), exactly like a
/// sheet through `showMoliSheet`. Push, pop and Android
/// predictive back run the theme's one framework page
/// transition (PredictiveBackPageTransitionsBuilder and its
/// FadeForwards fallback) — the framework's own gesture
/// detector previews, rebounds on cancel and pops once on
/// commit, so no gesture forwarder or hand-written animation
/// exists here. Non-opaque keeps the page underneath visible
/// around the dialog; the full-screen semantic scrim dims it,
/// blocks its taps, and a tap on the scrim closes the dialog
/// with null, like the old modal barrier. The [builder]
/// receives the dialog page's own context and its content is
/// centred ([AlertDialog] centres itself inside that). Every
/// dialog in the app opens through here.
Future<T?> showMoliDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
}) {
  return Navigator.of(context).push<T>(MoliDialogRoute<T>(builder: builder));
}

/// The one dialog route (1.0.16): a [PageRoute] carrying
/// [MaterialRouteTransitionMixin] — the same mixin
/// [MaterialPageRoute] is `PageRoute with
/// MaterialRouteTransitionMixin` plus a builder field — but not
/// opaque, so the page underneath stays visible around the
/// dialog while every transition is the theme's framework page
/// transition, identical to a normal page push/pop. Subclassing
/// [MaterialPageRoute] instead is not an option: its constructor
/// asserts `opaque`, so a non-opaque dialog cannot be one
/// honestly; composing the framework's own mixin is the clean
/// route (no post-construction flag flip).
class MoliDialogRoute<T> extends PageRoute<T>
    with
        MaterialRouteTransitionMixin<T>,
        MoliRouteScrim<T>,
        MoliImmediatePredictiveBack<T> {
  MoliDialogRoute({required this.builder});

  /// Builds the dialog content inside [_MoliDialogPage].
  final WidgetBuilder builder;

  @override
  Widget buildContent(BuildContext context) =>
      _MoliDialogPage(builder: builder);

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

  // Scrim: route-level barrier via MoliRouteScrim (1.0.17).
}

class _MoliDialogPage extends StatelessWidget {
  const _MoliDialogPage({required this.builder});

  final WidgetBuilder builder;

  @override
  Widget build(BuildContext context) {
    // Scrim is the route barrier (MoliRouteScrim), not painted
    // here, so predictive back never scales it.
    return ScaffoldMessenger(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        resizeToAvoidBottomInset: false,
        body: Stack(
          children: [
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => Navigator.of(context).maybePop(),
              ),
            ),
            // RepaintBoundary (batch142): enter/exit composites
            // the dialog's cached raster instead of repainting
            // it every transition frame, same as sheet cards.
            SafeArea(
              child: Center(
                child: RepaintBoundary(child: Builder(builder: builder)),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The one confirmation dialog (1.0.14 dedup): [showMoliDialog]
/// + [AlertDialog] with the app's button sizing, behind
/// 删除划线 / 删除书签 / 移除这本书， which previously
/// hand-built the same dialog three times. Returns true only
/// when the confirm action is tapped; barrier/back dismissal
/// and cancel return false. One back closes it once.
Future<bool> showMoliConfirmDialog(
  BuildContext context, {
  required String title,
  required String content,
  String cancelLabel = '取消',
  String confirmLabel = '删除',
}) async {
  final confirmed = await showMoliDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text(title),
      content: Text(content),
      actionsPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(false),
          style: TextButton.styleFrom(minimumSize: const Size(0, 48)),
          child: Text(cancelLabel),
        ),
        FilledButton(
          onPressed: () => Navigator.of(dialogContext).pop(true),
          style: FilledButton.styleFrom(
            minimumSize: const Size(0, 48),
            padding: const EdgeInsets.symmetric(horizontal: 24),
          ),
          child: Text(confirmLabel),
        ),
      ],
    ),
  );
  return confirmed == true;
}
