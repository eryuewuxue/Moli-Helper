import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

/// Predictive-back timeline logging (1.0.19).
///
/// Root cause of the B-class report (swipe right after entering
/// a page gives no preview), read in the framework source: the
/// stock [ModalRoute.popGestureEnabled] returns false while
/// `!animation.isCompleted`, so the framework detector refuses
/// to claim the gesture during the 250ms entrance and the
/// system falls back to commit-on-release. The user decided
/// (2026-12-23) to accept this framework behaviour and NOT
/// drop the gate. This mixin therefore only logs the timeline
/// (didPush / entranceCompleted / started / progressed /
/// cancelled / invoked, debug builds only) so device reports
/// can be matched against the framework behaviour.
mixin MoliImmediatePredictiveBack<T> on PageRoute<T> {

  void _log(String event, [double? progress]) {
    if (kDebugMode) {
      debugPrint(
        '[predictive-back] ${DateTime.now().toIso8601String()} '
        '$runtimeType $event'
        '${progress == null ? '' : ' progress=${progress.toStringAsFixed(3)}'}'
        ' animation=${animation?.value.toStringAsFixed(3)} '
        'status=${animation?.status}',
      );
    }
  }

  @override
  TickerFuture didPush() {
    _log('didPush(registered)');
    final future = super.didPush();
    // Entrance-completed timestamp for the B-class timeline
    // (enter -> gesture start -> progress -> cancel/commit).
    animation?.addStatusListener(_logEntranceStatus);
    return future;
  }

  void _logEntranceStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed) {
      _log('entranceCompleted');
      animation?.removeStatusListener(_logEntranceStatus);
    }
  }

  @override
  void handleStartBackGesture({double progress = 0.0}) {
    _log('onBackStarted', progress);
    super.handleStartBackGesture(progress: progress);
  }

  @override
  void handleUpdateBackGestureProgress({required double progress}) {
    _log('onBackProgressed', progress);
    super.handleUpdateBackGestureProgress(progress: progress);
  }

  @override
  void handleCancelBackGesture() {
    _log('onBackCancelled');
    super.handleCancelBackGesture();
  }

  @override
  void handleCommitBackGesture() {
    _log('onBackInvoked(commit)');
    super.handleCommitBackGesture();
  }
}

/// The one page route for every pushed page in the app:
/// framework [MaterialPageRoute] + predictive-back logging.
class MoliPageRoute<T> extends MaterialPageRoute<T>
    with MoliImmediatePredictiveBack<T> {
  MoliPageRoute({required super.builder, super.settings});
}
