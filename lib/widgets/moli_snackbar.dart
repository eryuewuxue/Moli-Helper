import 'package:flutter/material.dart';

import '../core/liquid_glass.dart';

/// The one short-message surface for the whole app (1.0.17):
/// the framework [SnackBar] through [ScaffoldMessenger],
/// floating, themed by SnackBarThemeData (day/night palette,
/// 1.0.18) and shown for 1.2s (user call, 1.0.18 — the old
/// capsule's duration).
/// The 1.0.6 hand-written top capsule is deleted — no custom
/// overlay, timers or tap interception left.
///
/// A new message replaces the current one instead of queueing
/// ([ScaffoldMessengerState.hideCurrentSnackBar] first), the
/// one behaviour carried over from the capsule contract.
///
/// Context: [ScaffoldMessenger] lives at the MaterialApp root,
/// and every surface that can raise a message sits under a
/// [Scaffold] — shelf/reader/detail pages have their own, and
/// the sheet/dialog page routes wrap their content in a
/// transparent Scaffold precisely so a message raised inside a
/// drawer renders in that top route instead of underneath it.
/// [isError] is accepted for call-site compatibility; styling
/// stays the framework default either way.
void showMoliSnackBar(BuildContext context, String message, {bool? isError}) {
  if (message.isEmpty) return;
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (messenger == null) return;
  messenger.hideCurrentSnackBar();
  messenger.showSnackBar(
    // No entrance animation (1.0.19 device report): the framework
    // M3 floating entry fades in while a heightFactor clip reveals
    // the bar; with the 96dp inset inside the clipped subtree the
    // fade completes before the clip grows, so the bar flashes as
    // an opaque slice above its final position. Direct appearance
    // at the target position instead.
    snackBarAnimationStyle: AnimationStyle.noAnimation,
    SnackBar(
      content: Text(message),
      behavior: SnackBarBehavior.floating,
      duration: const Duration(milliseconds: 1200),
      shape: MoliLiquidGlass.enabled
          ? RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(30),
              side: BorderSide(
                color: MoliGlassTheme.resolve(context).edgeColor(),
                width: 0.8,
              ),
            )
          : null,
    ),
  );
}

/// Removes the visible message, if any (e.g. before opening the
/// reader, so an import message does not linger over the first
/// page).
void hideMoliSnackBar(BuildContext context) {
  ScaffoldMessenger.maybeOf(context)?.hideCurrentSnackBar();
}
