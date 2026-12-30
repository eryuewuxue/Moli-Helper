import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../extensions/extension_models.dart';

/// 视频弹幕层：滚动弹幕右→左、顶部/底部固定弹幕居中停留。
/// 自带 Ticker 按播放位置推算帧间位置（轮询只有 500ms，
/// 直接用会一跳一跳）；只画当前时间窗内的弹幕，轨道贪心
/// 分配避免同轨重叠。黑描边保证亮画面可读，默认白字，
/// 扩展给的颜色尊重原色。
class DanmakuOverlay extends StatefulWidget {
  const DanmakuOverlay({
    super.key,
    required this.items,
    required this.position,
    required this.playing,
    required this.speed,
    required this.opacity,
    required this.fontSize,
  });

  final List<DanmakuItem> items;

  /// 播放器轮询位置（约 500ms 更新一次）。
  final Duration position;
  final bool playing;
  final double speed;

  /// 0.1–1。
  final double opacity;

  /// 12–28。
  final double fontSize;

  @override
  State<DanmakuOverlay> createState() => _DanmakuOverlayState();
}

class _DanmakuOverlayState extends State<DanmakuOverlay>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker;
  Duration _anchorPos = Duration.zero;
  Duration _anchorTick = Duration.zero;
  Duration _tick = Duration.zero;

  @override
  void initState() {
    super.initState();
    _anchorPos = widget.position;
    _ticker = createTicker((elapsed) {
      _tick = elapsed;
      if (widget.playing && mounted) setState(() {});
    })..start();
  }

  @override
  void didUpdateWidget(DanmakuOverlay old) {
    super.didUpdateWidget(old);
    // 轮询位置与推算位置差太多（快进/缓冲/切集）就重新锚定；
    // 小误差不锚，避免弹幕跟着轮询一顿一顿。
    final estimated = _displayPos;
    final diff = (widget.position - estimated).abs();
    if (diff > const Duration(milliseconds: 1200) ||
        old.playing != widget.playing ||
        old.speed != widget.speed) {
      _anchorPos = widget.position;
      _anchorTick = _tick;
    }
  }

  Duration get _displayPos {
    if (!widget.playing) return _anchorPos;
    final elapsedMs = (_tick - _anchorTick).inMilliseconds;
    return _anchorPos +
        Duration(milliseconds: (elapsedMs * widget.speed).round());
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.items.isEmpty) return const SizedBox.shrink();
    return IgnorePointer(
      child: RepaintBoundary(
        child: CustomPaint(
          size: Size.infinite,
          painter: _DanmakuPainter(
            items: widget.items,
            position: _displayPos,
            opacity: widget.opacity,
            fontSize: widget.fontSize,
          ),
        ),
      ),
    );
  }
}

class _DanmakuPainter extends CustomPainter {
  _DanmakuPainter({
    required this.items,
    required this.position,
    required this.opacity,
    required this.fontSize,
  });

  final List<DanmakuItem> items;
  final Duration position;
  final double opacity;
  final double fontSize;

  /// 滚动弹幕横穿全屏用时；固定弹幕停留用时。
  static const _scrollMs = 8000;
  static const _fixedMs = 4000;

  /// TextPainter 缓存：同文同字号同色复用，避免每帧重新排版。
  static final _cache = <String, TextPainter>{};

  TextPainter _painterFor(DanmakuItem item) {
    final key =
        '${item.text}|$fontSize|${item.color}|${(opacity * 20).round()}';
    final cached = _cache[key];
    if (cached != null) return cached;
    if (_cache.length > 600) _cache.clear();
    final tp = TextPainter(
      text: TextSpan(
        text: item.text,
        style: TextStyle(
          fontSize: fontSize,
          color: Color(item.color).withValues(alpha: opacity),
          fontWeight: FontWeight.w600,
          shadows: [
            Shadow(
              color: Colors.black.withValues(alpha: opacity * 0.9),
              blurRadius: 2,
              offset: const Offset(0.8, 0.8),
            ),
            Shadow(
              color: Colors.black.withValues(alpha: opacity * 0.9),
              blurRadius: 2,
              offset: const Offset(-0.8, -0.8),
            ),
          ],
        ),
      ),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout();
    _cache[key] = tp;
    return tp;
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final posMs = position.inMilliseconds;
    final laneHeight = fontSize * 1.45;
    final maxLanes = (size.height * 0.6 / laneHeight).floor().clamp(1, 14);

    // 二分找时间窗起点：只处理 [pos-8s, pos] 内的弹幕。
    var lo = 0;
    var hi = items.length;
    // 窗口取两倍滚动时长：已离场弹幕也参与选轨计算，
    // 否则它们一出窗，后面弹幕的轨道会整体跳一格。
    final windowStart = posMs - _scrollMs * 2;
    while (lo < hi) {
      final mid = (lo + hi) ~/ 2;
      if (items[mid].time.inMilliseconds < windowStart) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }

    // 轨道占用：记录每轨最后一条弹幕的尾部离开入场区的时间，
    // 新弹幕选最早空闲的轨；全忙则叠到最空的轨（宁叠不丢）。
    final laneFreeAt = List<int>.filled(maxLanes, 0);
    var topSlot = 0;
    var bottomSlot = 0;
    for (var i = lo; i < items.length; i++) {
      final item = items[i];
      final startMs = item.time.inMilliseconds;
      if (startMs > posMs) break;
      final tp = _painterFor(item);
      if (item.mode == 'top' || item.mode == 'bottom') {
        if (posMs - startMs > _fixedMs) continue;
        final slot = item.mode == 'top' ? topSlot++ : bottomSlot++;
        if (slot >= maxLanes) continue;
        final x = (size.width - tp.width) / 2;
        final y = item.mode == 'top'
            ? 6 + slot * laneHeight
            : size.height - 6 - (slot + 1) * laneHeight;
        tp.paint(canvas, Offset(x, y));
        continue;
      }
      final elapsed = posMs - startMs;
      // 选轨：按出现顺序贪心（同窗内顺序稳定，帧间不跳轨）。
      var lane = 0;
      for (var l = 1; l < maxLanes; l++) {
        if (laneFreeAt[l] < laneFreeAt[lane]) lane = l;
      }
      // 尾部完全进入屏幕的时刻作为该轨下条可入场时间。
      final travel = size.width + tp.width;
      final tailInMs = (tp.width / travel * _scrollMs).round();
      laneFreeAt[lane] = startMs + tailInMs + 300;
      if (elapsed > _scrollMs) continue;
      final x = size.width - travel * (elapsed / _scrollMs);
      final y = 6 + lane * laneHeight;
      tp.paint(canvas, Offset(x, y));
    }
  }

  @override
  bool shouldRepaint(_DanmakuPainter old) =>
      old.position != position ||
      old.items != items ||
      old.opacity != opacity ||
      old.fontSize != fontSize;
}
