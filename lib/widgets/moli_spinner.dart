import 'dart:math' as math;

import 'package:flutter/material.dart';

/// One full turn of every in-app loading spinner (batch261).
///
/// 500ms per turn at constant speed, per the user's latest call
/// (supersedes the batch235 200ms period).
const Duration moliSpinnerPeriod = Duration(milliseconds: 500);

/// Arc length of every in-app loading spinner: exactly one third of
/// the circle (120°), round caps at both ends (batch261).
const double moliSpinnerSweepRadians = math.pi * 2 / 3;

/// A lightweight circular loading spinner painting one rotating arc.
///
/// The whole app shares this single ring: one solid, fully opaque
/// colour, round caps, anti-aliased, no track ring, no gradient, no
/// second colour mixed in. Sizing: an explicit [size] (or 36dp
/// default) bounded by any tight parent constraints (e.g. a
/// `SizedBox(width: 16, height: 16)` wraps it).
class MoliSpinner extends StatefulWidget {
  const MoliSpinner({
    super.key,
    this.size,
    this.strokeWidth = 4,
    this.color,
    this.semanticsLabel,
  });

  /// Diameter used when the parent does not impose a tight size; defaults to
  /// the framework indicator's 36dp footprint.
  final double? size;
  final double strokeWidth;
  final Color? color;
  final String? semanticsLabel;

  @override
  State<MoliSpinner> createState() => _MoliSpinnerState();
}

class _MoliSpinnerState extends State<MoliSpinner>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: moliSpinnerPeriod,
  )..repeat();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // 纯色不透明：调用方传半透明色也强制拉满，避免光圈与底色
    // 掺杂发灰、不干净。下拉刷新跟手淡入走外层 Opacity，不受影响。
    final color = (widget.color ?? Theme.of(context).colorScheme.primary)
        .withValues(alpha: 1);
    final diameter = widget.size ?? 36.0;
    return Semantics(
      label: widget.semanticsLabel ?? '加载中',
      child: SizedBox(
        width: diameter,
        height: diameter,
        // The ticking rotation stays in its own layer so surrounding pages
        // are never re-recorded once per spinner frame.
        child: RepaintBoundary(
          child: RotationTransition(
            turns: _controller,
            child: CustomPaint(
              painter: _MoliSpinnerPainter(
                color: color,
                strokeWidth: widget.strokeWidth,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _MoliSpinnerPainter extends CustomPainter {
  _MoliSpinnerPainter({required this.color, required this.strokeWidth});

  final Color color;
  final double strokeWidth;

  @override
  void paint(Canvas canvas, Size size) {
    final side = math.min(size.width, size.height);
    if (side <= 0) return;
    final stroke = math.min(strokeWidth, side / 3);
    final extent = (side - stroke) / 2;
    if (extent <= 0) return;
    final rect = Rect.fromCircle(
      center: Offset(size.width / 2, size.height / 2),
      radius: extent,
    );
    // 单色圆头弧：只有这一笔。无轨道圈、无渐变、无第二色，
    // 两端圆头 + 抗锯齿，边缘干净圆润。
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..isAntiAlias = true;
    // 三分之一圆弧（120°），其余三分之二留空，转动一目了然。
    canvas.drawArc(rect, -math.pi / 2, moliSpinnerSweepRadians, false, paint);
  }

  @override
  bool shouldRepaint(covariant _MoliSpinnerPainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.strokeWidth != strokeWidth;
}

/// 页面级加载光圈统一规格：页面加载、刷新、下拉刷新、
/// 章节/漫画占位全部同一套大小/线宽/颜色/动画。
/// 按钮内小光圈因尺寸约束可缩小，但同组件同动画。
const double moliPageSpinnerSize = 30;
const double moliPageSpinnerStrokeWidth = 2.6;

class MoliPageSpinner extends StatelessWidget {
  const MoliPageSpinner({super.key, this.color, this.semanticsLabel});

  final Color? color;
  final String? semanticsLabel;

  @override
  Widget build(BuildContext context) => MoliSpinner(
    size: moliPageSpinnerSize,
    strokeWidth: moliPageSpinnerStrokeWidth,
    color: color ?? Theme.of(context).colorScheme.primary,
    semanticsLabel: semanticsLabel,
  );
}
