import 'dart:async';

import 'package:flutter/material.dart';

import 'moli_spinner.dart';

/// 下拉刷新：与页面加载同一套 [MoliPageSpinner]
/// （大小/线宽/颜色/动画一致）。框架 RefreshIndicator
/// 内置的是系统 CircularProgressIndicator，规格与转速
/// 都与全软件光圈不一致，故自绘：顶部下拉跟随位移，
/// 越过阈值松手触发，刷新中停靠显示，完成后收起。
class MoliRefreshIndicator extends StatefulWidget {
  const MoliRefreshIndicator({
    super.key,
    required this.onRefresh,
    required this.child,
    this.displacement = 40,
  });

  final Future<void> Function() onRefresh;
  final Widget child;

  /// 停靠位置距顶距离（避开悬浮层时由调用方传入）。
  final double displacement;

  @override
  State<MoliRefreshIndicator> createState() => _MoliRefreshIndicatorState();
}

class _MoliRefreshIndicatorState extends State<MoliRefreshIndicator> {
  static const _triggerDistance = 64.0;
  double _pull = 0;
  bool _refreshing = false;

  bool _onNotification(ScrollNotification n) {
    if (_refreshing) return false;
    if (n is OverscrollNotification &&
        n.metrics.pixels <= n.metrics.minScrollExtent &&
        n.overscroll < 0) {
      setState(() {
        _pull = (_pull - n.overscroll * 0.55).clamp(0, _triggerDistance * 1.4);
      });
    } else if (n is ScrollUpdateNotification &&
        n.metrics.pixels > n.metrics.minScrollExtent + 1 &&
        _pull != 0) {
      setState(() => _pull = 0);
    } else if (n is ScrollEndNotification && _pull > 0) {
      if (_pull >= _triggerDistance) {
        unawaited(_refresh());
      } else {
        setState(() => _pull = 0);
      }
    }
    return false;
  }

  Future<void> _refresh() async {
    setState(() {
      _refreshing = true;
      _pull = _triggerDistance;
    });
    try {
      await widget.onRefresh();
    } finally {
      if (mounted) {
        setState(() {
          _refreshing = false;
          _pull = 0;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final progress = (_pull / _triggerDistance).clamp(0.0, 1.0);
    return NotificationListener<ScrollNotification>(
      onNotification: _onNotification,
      child: Stack(
        children: [
          widget.child,
          if (_pull > 0 || _refreshing)
            Positioned(
              top: widget.displacement,
              left: 0,
              right: 0,
              child: IgnorePointer(
                child: Center(
                  child: Transform.translate(
                    offset: Offset(0, _pull - _triggerDistance),
                    child: Opacity(
                      opacity: progress,
                      child: const MoliPageSpinner(
                        key: ValueKey('moli-pull-refresh-spinner'),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
