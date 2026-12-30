import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../extensions/extension_models.dart';

/// 视频弹幕层：滚动弹幕右→左、顶部/底部固定弹幕居中停留。
/// 自带 Ticker 按播放位置推算帧间位置（轮询只有 500ms，
/// 直接用会一跳一跳）；只画当前时间窗内的弹幕。滚动弹幕
/// 全体同速（px/s 恒定，长弹幕不会追尾短弹幕），轨道按
/// 入场顺序分配：同轨前条尾部完全入场并留间隙后下一条才
/// 能进，全轨忙时短暂延迟入场、延迟超限直接丢弃（同主流
/// 播放器防挡），绝不叠在同一轨道同一位置。黑描边保证亮
/// 画面可读，默认白字，扩展给的颜色尊重原色。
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

/// 一条弹幕的轨道分配结果。[lane] 为轨道号（固定弹幕为槽位号），
/// [startMs] 为实际入场时刻（可能因全轨忙被短暂延迟）。
@visibleForTesting
class DanmakuPlacement {
  const DanmakuPlacement(this.item, this.lane, this.startMs);
  final DanmakuItem item;
  final int lane;
  final int startMs;
}

/// 滚动弹幕头部横穿屏幕宽度用时；全体同速 = 屏宽 / 该时长。
@visibleForTesting
const danmakuScrollMs = 8000;

/// 固定弹幕停留用时。
@visibleForTesting
const danmakuFixedMs = 4000;

/// 全轨忙时最多延迟入场多久，超限丢弃不叠字。
@visibleForTesting
const danmakuMaxDelayMs = 1200;

/// 同轨前后两条之间至少留的像素间隙。
@visibleForTesting
const danmakuLaneGapPx = 28.0;

/// 按出现顺序给时间窗内弹幕分轨。[items] 须按时间升序，
/// 只处理 startMs <= [posMs] 的条目；[widthOf] 给文本像素宽。
/// 返回的分配只依赖条目自身与数秒内的前任，时间窗滑动时
/// 已入场弹幕不会跳轨：选轨只看轨道是否已空闲（空闲取最
/// 上面一条），延迟量只由同轨前任决定，前任必然在窗内。
@visibleForTesting
List<DanmakuPlacement> allocateDanmakuLanes({
  required List<DanmakuItem> items,
  required int posMs,
  required double screenWidth,
  required int maxLanes,
  required double Function(DanmakuItem item) widthOf,
}) {
  final speed = screenWidth / danmakuScrollMs; // px/ms，全体一致
  final laneFreeAt = List<int>.filled(maxLanes, 0);
  final topFreeAt = List<int>.filled(maxLanes, 0);
  final bottomFreeAt = List<int>.filled(maxLanes, 0);
  final result = <DanmakuPlacement>[];
  for (final item in items) {
    final startMs = item.time.inMilliseconds;
    if (startMs > posMs) break;
    if (item.mode == 'top' || item.mode == 'bottom') {
      final slots = item.mode == 'top' ? topFreeAt : bottomFreeAt;
      var slot = -1;
      for (var s = 0; s < maxLanes; s++) {
        if (slots[s] <= startMs) {
          slot = s;
          break;
        }
      }
      if (slot < 0) continue; // 槽位全占：丢弃，不叠字
      slots[slot] = startMs + danmakuFixedMs;
      if (posMs - startMs <= danmakuFixedMs) {
        result.add(DanmakuPlacement(item, slot, startMs));
      }
      continue;
    }
    // 优先最上面已空闲的轨；全忙则等最早空出来的轨，
    // 延迟超限丢弃。旧实现全忙时硬叠到最空轨，同刻爆发
    // 的弹幕会在同一位置字叠字。
    var lane = -1;
    var entryMs = startMs;
    for (var l = 0; l < maxLanes; l++) {
      if (laneFreeAt[l] <= startMs) {
        lane = l;
        break;
      }
    }
    if (lane < 0) {
      var earliest = 0;
      for (var l = 1; l < maxLanes; l++) {
        if (laneFreeAt[l] < laneFreeAt[earliest]) earliest = l;
      }
      if (laneFreeAt[earliest] - startMs > danmakuMaxDelayMs) continue;
      lane = earliest;
      entryMs = laneFreeAt[earliest];
    }
    // 同速下只需保证尾部完全入场并留间隙，之后永不追尾。
    final entryDurationMs = ((widthOf(item) + danmakuLaneGapPx) / speed).ceil();
    laneFreeAt[lane] = entryMs + entryDurationMs;
    result.add(DanmakuPlacement(item, lane, entryMs));
  }
  return result;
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
    final laneHeight = fontSize * 1.4;
    // 区域高度已由用户所选比例（1/4、1/3、1/2、全屏）决定，
    // 轨道用满整个区域，不再二次压缩——旧实现再乘 0.6，
    // 四分之一区域只剩一两条轨，弹幕全叠在一起。
    final maxLanes = ((size.height - 12) / laneHeight).floor().clamp(1, 24);

    // 二分找时间窗起点。窗口取 24s：长弹幕同速下在场可达
    // 8s*(1+文宽/屏宽)，且已离场弹幕参与选轨计算，
    // 否则它们一出窗，后面弹幕的轨道会整体跳一格。
    var lo = 0;
    var hi = items.length;
    final windowStart = posMs - danmakuScrollMs * 3;
    while (lo < hi) {
      final mid = (lo + hi) ~/ 2;
      if (items[mid].time.inMilliseconds < windowStart) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }

    final placements = allocateDanmakuLanes(
      items: items.sublist(lo),
      posMs: posMs,
      screenWidth: size.width,
      maxLanes: maxLanes,
      widthOf: (item) => _painterFor(item).width,
    );
    final speed = size.width / danmakuScrollMs;
    for (final p in placements) {
      final tp = _painterFor(p.item);
      if (p.item.mode == 'top' || p.item.mode == 'bottom') {
        final x = (size.width - tp.width) / 2;
        final y = p.item.mode == 'top'
            ? 6 + p.lane * laneHeight
            : size.height - 6 - (p.lane + 1) * laneHeight;
        tp.paint(canvas, Offset(x, y));
        continue;
      }
      final elapsed = posMs - p.startMs;
      if (elapsed < 0) continue; // 被延迟入场，还没到点
      final x = size.width - speed * elapsed;
      if (x + tp.width < 0) continue; // 已完全离场
      tp.paint(canvas, Offset(x, 6 + p.lane * laneHeight));
    }
  }

  @override
  bool shouldRepaint(_DanmakuPainter old) =>
      old.position != position ||
      old.items != items ||
      old.opacity != opacity ||
      old.fontSize != fontSize;
}
