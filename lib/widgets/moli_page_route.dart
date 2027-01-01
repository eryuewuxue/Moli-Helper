import 'dart:async';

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
///
/// The page body sits in its own [RepaintBoundary] (batch142):
/// the framework transition moves/fades the whole page every
/// frame, and without a boundary that repaints shadows, covers
/// and text layers each frame; with one, the transition
/// composites the page's cached raster -- the page looks exactly
/// as it did at rest for the whole enter/exit, and the
/// predictive-back preview of the page underneath reuses its
/// raster instead of repainting it under the finger.
class MoliPageRoute<T> extends MaterialPageRoute<T>
    with MoliImmediatePredictiveBack<T> {
  MoliPageRoute({required WidgetBuilder builder, super.settings})
    : super(
        builder: (context) => RepaintBoundary(child: Builder(builder: builder)),
      );
}

/// 等本页入场转场播完再做重活（解析大扩展 JS、建平台
/// 视图、取播放地址）：这些同步/半同步工作压在转场期会
/// 冻住动画（点进详情没动画、进播放器卡顿的根因）。
/// 页面先以已有数据/骨架/黑底入场，转场完成（或超时
/// 兜底）后才启动加载，动画全程不抢帧。
Future<void> waitForRouteTransition(BuildContext context) async {
  final animation = ModalRoute.of(context)?.animation;
  if (animation == null || animation.isCompleted) return;
  final done = Completer<void>();
  void listener(AnimationStatus status) {
    if (status == AnimationStatus.completed && !done.isCompleted) {
      done.complete();
    }
  }

  animation.addStatusListener(listener);
  try {
    await done.future.timeout(const Duration(milliseconds: 600));
  } on TimeoutException {
    // 转场异常未完成也不无限等加载。
  } finally {
    animation.removeStatusListener(listener);
  }
}

/// 入场重建门控（batch243，同 batch242 视频套路推广）：
/// 数据照常与转场并行加载，晚到只存字段不重建——转场期
/// 每次整页 setState 都让转场帧重绘整页抢帧。转场落定后
/// 统一重建一次，晚到数据一帧全上；落定后的重建照常立即。
/// 无转场（底栏根页/已落定）arm 时立即放行，不白等。
/// 用法：didChangeDependencies 里 arm(context, rebuild)，
/// 异步数据到达先赋值再 request(rebuild)。
class EntranceRebuildGate {
  bool _armed = false;
  bool _settled = false;
  bool _dirty = false;

  bool get settled => _settled;

  void arm(BuildContext context, VoidCallback rebuild) {
    armWithAnimation(ModalRoute.of(context)?.animation, rebuild);
  }

  @visibleForTesting
  void armWithAnimation(Animation<double>? animation, VoidCallback rebuild) {
    if (_armed) return;
    _armed = true;
    if (animation == null || animation.isCompleted) {
      _settled = true;
      _flush(rebuild);
      return;
    }
    void listener(AnimationStatus status) {
      if (status == AnimationStatus.completed) {
        animation.removeStatusListener(listener);
        _settled = true;
        _flush(rebuild);
      }
    }

    animation.addStatusListener(listener);
    // 转场异常未完成也不无限拦重建（同 waitForRouteTransition）。
    unawaited(
      Future<void>.delayed(const Duration(milliseconds: 600), () {
        if (_settled) return;
        animation.removeStatusListener(listener);
        _settled = true;
        _flush(rebuild);
      }),
    );
  }

  void _flush(VoidCallback rebuild) {
    if (!_dirty) return;
    _dirty = false;
    // arm 可能在 didChangeDependencies（build 前）调用，
    // 攒下的重建延到帧后，避免 build 期 setState。
    WidgetsBinding.instance.addPostFrameCallback((_) => rebuild());
  }

  /// 转场期只记脏不重建，落定统一刷一次；已落定立即重建。
  void request(VoidCallback rebuild) {
    if (_settled) {
      rebuild();
    } else {
      _dirty = true;
    }
  }
}

/// 等盖在本页上面的页面退场转场播完再做返回后的刷新
/// （batch142）：push 的 future 在 pop 一开始就完成，立刻
/// reload 会在退场动画中途重建底下整页，和退场帧抢帧、
/// 还让底下页面在动画里突然变样。先让退场原样播完，
/// 再刷新，刷新结果在落定后的第一帧出现。
Future<void> waitForRouteReturn(BuildContext context) async {
  final animation = ModalRoute.of(context)?.secondaryAnimation;
  if (animation == null) return;
  if (animation.value <= 0.001) {
    // Predictive-back commit can complete the push future with
    // the exit already at 0 but its last frame not yet painted;
    // refreshing then still lands mid-exit. One frame of grace.
    await WidgetsBinding.instance.endOfFrame;
    return;
  }
  final done = Completer<void>();
  void listener() {
    if (animation.value <= 0.001 && !done.isCompleted) {
      done.complete();
    }
  }

  animation.addListener(listener);
  try {
    await done.future.timeout(const Duration(milliseconds: 600));
  } on TimeoutException {
    // 转场异常未完成也不无限等刷新。
  } finally {
    animation.removeListener(listener);
  }
  await WidgetsBinding.instance.endOfFrame;
}
