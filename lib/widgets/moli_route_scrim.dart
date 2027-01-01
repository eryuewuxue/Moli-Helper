import 'package:flutter/material.dart';

/// Route-level scrim for the sheet/dialog page routes (1.0.17).
///
/// The scrim used to be painted inside the route content, so the
/// framework page transition transformed it together with the
/// panel: during the predictive-back preview the whole screen —
/// scrim included — shrank toward the edge and left bare strips
/// around it (user device feedback on 1.0.16). A [ModalRoute]'s
/// barrier, however, lives in its own overlay entry
/// (`ModalRoute.createOverlayEntries`), outside the subtree
/// `buildTransitions` transforms, so moving the scrim there is
/// the framework's own separation — the same extension point
/// `ModalBottomSheetRoute` overrides for its barrier. Only the
/// panel now participates in the preview; the scrim stays
/// full-screen and merely fades: its alpha follows the route
/// [animation] through the framework [barrierCurve] (entrance,
/// exit and the predictive-back gesture all drive that one
/// animation), times `(1 - scrimDragFraction)` so the sheet's
/// handle drag keeps fading it exactly as before. No
/// hand-written transition, transform or curve anywhere: the
/// fade is the route animation the framework already runs.
///
/// Tap semantics are the old in-page scrim's: dismissible,
/// labelled 关闭, and [ModalBarrier]'s default dismissal pops
/// the top route with null; nested sheets stack barrier over
/// barrier, so a tap still closes exactly one layer.
mixin MoliRouteScrim<T> on PageRoute<T> {
  /// How far the sheet card has been dragged toward dismissal,
  /// 0 at rest to 1 at a full card height. The sheet page syncs
  /// this on every drag/release frame; dialogs never touch it.
  final ValueNotifier<double> scrimDragFraction = ValueNotifier<double>(0);

  /// Immersive fade (batch235): 0 at rest to 1 while a layout
  /// slider inside the sheet is being dragged, so the page
  /// underneath shows through undimmed. Only sheets opened with
  /// an immersive controller ever move it; every other sheet and
  /// dialog keeps it at 0 and renders exactly as before.
  final ValueNotifier<double> scrimImmersiveFraction = ValueNotifier<double>(0);

  @override
  bool get barrierDismissible => true;

  @override
  String? get barrierLabel => '关闭';

  @override
  Widget buildModalBarrier() {
    // Builder so the scrim colour follows the live theme (day /
    // night palette switches rebuild it), which a barrierColor
    // captured at route construction could not.
    return Builder(
      builder: (context) {
        final scheme = Theme.of(context).colorScheme;
        return AnimatedBuilder(
          animation: Listenable.merge(<Listenable>[
            animation!,
            scrimDragFraction,
            scrimImmersiveFraction,
          ]),
          builder: (context, child) {
            final t = barrierCurve.transform(animation!.value.clamp(0.0, 1.0));
            // Offstage guard (1.0.18, mirroring the framework's
            // own barrier): on the entrance's first frame the
            // HeroController builds this route offstage for
            // measurement and ModalRoute.offstage swaps the
            // animation proxy parent to kAlwaysCompleteAnimation,
            // so animation.value reads 1.0 while the controller
            // is still 0 — without this guard the scrim painted
            // full alpha for one frame, then dropped to the
            // curve start: the visible drawer-enter flash.
            final alpha = offstage
                ? 0.0
                : 0.34 *
                      t *
                      (1 - scrimDragFraction.value) *
                      (1 - scrimImmersiveFraction.value);
            return ModalBarrier(
              color: scheme.scrim.withValues(alpha: alpha),
              dismissible: true,
              semanticsLabel: barrierLabel,
              onDismiss: () => navigator?.maybePop(),
            );
          },
        );
      },
    );
  }

  @override
  void dispose() {
    scrimDragFraction.dispose();
    scrimImmersiveFraction.dispose();
    super.dispose();
  }
}
