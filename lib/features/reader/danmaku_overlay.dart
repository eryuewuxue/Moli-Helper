import 'dart:collection';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../extensions/extension_models.dart';

/// 竖屏顶部菜单预留高（batch214）：顶栏距安全区顶 10 +
/// 按钮行高 48 + 与弹幕间隔 8。竖屏弹幕区从菜单下方起，
/// 不再压在返回/书名/更多那一行上。
const danmakuTopMenuReserve = 10.0 + 48.0 + 8.0;

/// 稳定安全区（batch214）：Android 隐藏状态栏时
/// viewPadding.top 本身也会跟着变小（batch129 只避开了
/// padding，没避开这一层），横屏呼出菜单状态栏回来、
/// viewPadding.top 变大，整片弹幕仍整体下移、轨道数
/// 变化还会重排。现按方向缓存见过的最大值只增不减：
/// 菜单/系统栏显隐只会让当前值变小，区域纹丝不动。
EdgeInsets danmakuStableViewPadding(EdgeInsets? cached, EdgeInsets current) {
  if (cached == null) return current;
  double maxOf(double a, double b) => a > b ? a : b;
  return EdgeInsets.fromLTRB(
    maxOf(cached.left, current.left),
    maxOf(cached.top, current.top),
    maxOf(cached.right, current.right),
    maxOf(cached.bottom, current.bottom),
  );
}

/// 弹幕区域矩形（batch129，batch214 修订）：只按稳定的
/// 物理安全区 [viewPadding]（调用方传
/// [danmakuStableViewPadding] 冻结后的值）与整屏可用
/// 高度算，绝不读随系统栏显隐变化的 padding/viewPadding
/// 原始值，呼出/隐藏菜单弹幕不挪动、不重排；左右避开
/// 横屏刘海。[topReserve] 为顶部菜单预留（竖屏传
/// [danmakuTopMenuReserve]，横屏传 0 保持原样）：区域
/// 从菜单下方起。前两档（batch223）按固定条数规划：
/// 四分之一档显示三条、三分之一档显示五条，区域高 =
/// 条数×行高+上下边距，不随屏高比例漂移；半屏、全屏
/// 形式不变，仍为菜单下方可用高度的对应比例，全屏
/// 正好到手势条上方为止。
Rect danmakuAreaRect({
  required Size screenSize,
  required EdgeInsets viewPadding,
  required double areaFraction,
  double topReserve = 0,
  double fontSize = 16,
}) {
  final fraction = areaFraction.clamp(0.0, 1.0);
  final usableHeight =
      (screenSize.height - viewPadding.top - viewPadding.bottom - topReserve)
          .clamp(0.0, double.infinity);
  final usableWidth = (screenSize.width - viewPadding.left - viewPadding.right)
      .clamp(0.0, double.infinity);
  // batch223：前两档固定条数（三条/五条），行高与绘制层
  // 一致（fontSize*1.4，上下各留 6），区域正好容下该条数；
  // 半屏/全屏仍按比例。存量设置值 0.25、1/3 不变。
  final fixedLanes = fraction <= 0.26
      ? 3
      : fraction <= 0.34
      ? 5
      : null;
  final height = fixedLanes == null
      ? usableHeight * fraction
      : (fixedLanes * fontSize * 1.4 + 12).clamp(0.0, usableHeight);
  return Rect.fromLTWH(
    viewPadding.left,
    viewPadding.top + topReserve,
    usableWidth,
    height,
  );
}

/// 区域高能容下的轨道数（batch224）：区域高按
/// 条数×行高+12 规划时，(高-12)/行高 在浮点下可能
/// 是 2.9999999999999996（字号 16 三行档实测），直接
/// floor 就少一行——三行显示只有两行。加微小容差
/// 吸收浮点误差，不改变真实不足一行的判定。
@visibleForTesting
int danmakuMaxLanes(double areaHeight, double fontSize) =>
    ((areaHeight - 12) / (fontSize * 1.4) + 1e-6).floor().clamp(1, 24);

/// 视频弹幕层：滚动弹幕右→左、顶部/底部固定弹幕居中停留。
/// 自带 Ticker 按播放位置推算帧间位置（轮询只有 500ms，
/// 直接用会一跳一跳）；只画当前时间窗内的弹幕。滚动弹幕
/// 全体同速（px/s 恒定，长弹幕不会追尾短弹幕），轨道按
/// 入场顺序分配：同轨前条尾部完全入场并留间隙后下一条才
/// 能进，全轨忙时短暂延迟入场、延迟超限直接丢弃（同主流
/// 播放器防挡），绝不叠在同一轨道同一位置。黑描边保证亮
/// 画面可读，默认白字，扩展给的颜色尊重原色。
///
/// batch114 性能：Ticker 每帧只推进一个帧计数 notifier，
/// CustomPainter 以它为 repaint 直驱重绘，不再每帧
/// setState 整层重建；轨道分配按时间窗缓存（见
/// [DanmakuPlacementCache]），TextPainter 走有界 LRU
/// （见 [DanmakuTextCache]）；暂停即停 Ticker。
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

  /// 帧计数：Ticker 每帧 +1，painter 以它为 repaint 监听，
  /// 只重绘不重建 widget 层。
  final ValueNotifier<int> _frame = ValueNotifier<int>(0);
  final DanmakuPlacementCache _laneCache = DanmakuPlacementCache();
  Duration _anchorPos = Duration.zero;
  Duration _anchorTick = Duration.zero;
  Duration _tick = Duration.zero;

  bool get _shouldTick => widget.playing && widget.items.isNotEmpty;

  @override
  void initState() {
    super.initState();
    _anchorPos = widget.position;
    _ticker = createTicker((elapsed) {
      _tick = elapsed;
      _frame.value++;
    });
    _syncTicker();
  }

  /// 播放且有弹幕才跑 Ticker；暂停/无弹幕立即停，
  /// 不再每帧唤醒。重启时 Ticker 的 elapsed 从零计，
  /// 锚点一并归零，避免推算位置跳回。
  void _syncTicker() {
    if (_shouldTick && !_ticker.isActive) {
      _tick = Duration.zero;
      _anchorTick = Duration.zero;
      _anchorPos = widget.position;
      _ticker.start();
    } else if (!_shouldTick && _ticker.isActive) {
      _ticker.stop();
    }
  }

  @override
  void didUpdateWidget(DanmakuOverlay old) {
    super.didUpdateWidget(old);
    // 轮询位置与推算位置差太多（快进/缓冲/切集）就重新锚定；
    // 小误差不锚，避免弹幕跟着轮询一顿一顿。暂停时位置
    // 直接以轮询值为准（暂停拖进度立即反映到画面）。
    final estimated = _displayPos;
    final diff = (widget.position - estimated).abs();
    if (diff > const Duration(milliseconds: 1200) ||
        old.playing != widget.playing ||
        old.speed != widget.speed ||
        !widget.playing) {
      _anchorPos = widget.position;
      _anchorTick = _tick;
    }
    _syncTicker();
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
    _frame.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.items.isEmpty) return const SizedBox.shrink();
    return IgnorePointer(
      child: RepaintBoundary(
        child: CustomPaint(
          size: Size.infinite,
          painter: DanmakuPainter(
            items: widget.items,
            position: _displayPos,
            positionOf: () => _displayPos,
            frameListenable: _frame,
            laneCache: _laneCache,
            opacity: widget.opacity,
            fontSize: widget.fontSize,
          ),
        ),
      ),
    );
  }
}

/// 一条弹幕的轨道分配结果。[lane] 为轨道号（固定弹幕为槽位号），
/// [startMs] 为实际入场时刻（可能因全轨忙被短暂延迟），
/// [width] 为分配时已测的文本宽（滚动弹幕）：绘制时凭它
/// 先判是否已离场，屏外条目不再逐帧查文本缓存（batch214）。
@visibleForTesting
class DanmakuPlacement {
  const DanmakuPlacement(this.item, this.lane, this.startMs, [this.width = 0]);
  final DanmakuItem item;
  final int lane;
  final int startMs;
  final double width;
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

/// 轨道缓存一次预分配覆盖的未来时长：窗口内每帧直接复用
/// 分配结果，越过窗口（或 seek/参数变化）才重算。
/// batch214 由 1s 拉长到 4s：分配只依赖前任、预分配未来
/// 条目不改变已入场条目的轨道（绘制按时刻过滤未入场），
/// 重算频率降为四分之一，防叠结果与逐帧分配一致。
@visibleForTesting
const danmakuLaneCacheHorizonMs = 4000;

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
  return _allocateRange(
    items: items,
    startIndex: 0,
    untilMs: posMs,
    screenWidth: screenWidth,
    maxLanes: maxLanes,
    widthOf: widthOf,
    includeExpiredFixed: false,
  );
}

/// 索引区间版分配：只遍历 [startIndex] 起、出现时刻
/// <= [untilMs] 的条目，不复制子列表。[includeExpiredFixed]
/// 为真时固定弹幕即使在 [untilMs] 前已过期也返回（缓存
/// 预分配用，绘制时再按当前时刻过滤显隐）。
List<DanmakuPlacement> _allocateRange({
  required List<DanmakuItem> items,
  required int startIndex,
  required int untilMs,
  required double screenWidth,
  required int maxLanes,
  required double Function(DanmakuItem item) widthOf,
  required bool includeExpiredFixed,
}) {
  final speed = screenWidth / danmakuScrollMs; // px/ms，全体一致
  final laneFreeAt = List<int>.filled(maxLanes, 0);
  final topFreeAt = List<int>.filled(maxLanes, 0);
  final bottomFreeAt = List<int>.filled(maxLanes, 0);
  final result = <DanmakuPlacement>[];
  for (var i = startIndex; i < items.length; i++) {
    final item = items[i];
    final startMs = item.time.inMilliseconds;
    if (startMs > untilMs) break;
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
      if (includeExpiredFixed || untilMs - startMs <= danmakuFixedMs) {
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
    final width = widthOf(item);
    final entryDurationMs = ((width + danmakuLaneGapPx) / speed).ceil();
    laneFreeAt[lane] = entryMs + entryDurationMs;
    result.add(DanmakuPlacement(item, lane, entryMs, width));
  }
  return result;
}

/// 轨道分配缓存（batch114）：一次分配覆盖
/// [posMs, posMs + danmakuLaneCacheHorizonMs) 的播放区间，
/// 区间内每帧复用同一分配列表，不再每帧 O(窗内条数)
/// 重算与 sublist 复制。缓存键 = items 身份 + 时间窗 +
/// 区域（屏宽/轨道数）+ 字号 + 不透明度，任一变化或
/// seek 出窗口即重算。预分配包含窗口内将出现的条目与
/// 尚未过期的固定弹幕，绘制侧按当前时刻过滤显隐，
/// 分配语义与逐帧 [allocateDanmakuLanes] 一致（分配只
/// 依赖前任，未来条目不影响已入场条目的轨道）。
@visibleForTesting
class DanmakuPlacementCache {
  List<DanmakuPlacement>? _placements;
  List<DanmakuItem>? _items;
  int _windowStartMs = 0;
  double _screenWidth = 0;
  int _maxLanes = 0;
  double _fontSize = 0;
  double _opacity = 0;

  /// 实际重算次数（测试断言缓存命中）。
  int computeCount = 0;

  List<DanmakuPlacement> placementsFor({
    required List<DanmakuItem> items,
    required int posMs,
    required double screenWidth,
    required int maxLanes,
    required double fontSize,
    required double opacity,
    required double Function(DanmakuItem item) widthOf,
  }) {
    final cached = _placements;
    if (cached != null &&
        identical(_items, items) &&
        _screenWidth == screenWidth &&
        _maxLanes == maxLanes &&
        _fontSize == fontSize &&
        _opacity == opacity &&
        posMs >= _windowStartMs &&
        posMs < _windowStartMs + danmakuLaneCacheHorizonMs) {
      return cached;
    }
    computeCount++;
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
    final placements = _allocateRange(
      items: items,
      startIndex: lo,
      untilMs: posMs + danmakuLaneCacheHorizonMs,
      screenWidth: screenWidth,
      maxLanes: maxLanes,
      widthOf: widthOf,
      includeExpiredFixed: true,
    );
    _placements = placements;
    _items = items;
    _windowStartMs = posMs;
    _screenWidth = screenWidth;
    _maxLanes = maxLanes;
    _fontSize = fontSize;
    _opacity = opacity;
    return placements;
  }
}

/// TextPainter 有界 LRU 缓存（batch114）：同文同字号同色
/// 同不透明度档复用排版结果；满 [capacity] 时只淘汰
/// 最久未用的一条，禁止旧实现超 600 条整表 clear 导致
/// 下一帧全部重新排版。淘汰不 dispose：已分配轨道的
/// 绘制可能仍引用该 painter，交给 GC 回收。
@visibleForTesting
class DanmakuTextCache {
  DanmakuTextCache({this.capacity = 256});

  final int capacity;

  /// 全局共享一份：重开视频页不重新排版。
  static final DanmakuTextCache shared = DanmakuTextCache();

  final LinkedHashMap<(String, double, int, int), TextPainter> _entries =
      LinkedHashMap();

  int get length => _entries.length;

  (String, double, int, int) _keyFor(
    DanmakuItem item,
    double fontSize,
    double opacity,
  ) => (item.text, fontSize, item.color, (opacity * 20).round());

  bool contains(DanmakuItem item, double fontSize, double opacity) =>
      _entries.containsKey(_keyFor(item, fontSize, opacity));

  TextPainter painterFor(DanmakuItem item, double fontSize, double opacity) {
    final key = _keyFor(item, fontSize, opacity);
    final cached = _entries.remove(key);
    if (cached != null) {
      _entries[key] = cached; // 命中刷新为最近使用
      return cached;
    }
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
    _entries[key] = tp;
    while (_entries.length > capacity) {
      _entries.remove(_entries.keys.first);
    }
    return tp;
  }
}

@visibleForTesting
class DanmakuPainter extends CustomPainter {
  DanmakuPainter({
    required this.items,
    required this.position,
    required this.positionOf,
    required this.frameListenable,
    required this.laneCache,
    required this.opacity,
    required this.fontSize,
  }) : super(repaint: frameListenable);

  final List<DanmakuItem> items;

  /// build 时刻的位置快照：暂停 seek 等位置变化靠它
  /// 触发 shouldRepaint；播放中每帧位置由 [positionOf]
  /// 现取、[frameListenable] 直驱重绘，不重建 widget。
  final Duration position;
  final Duration Function() positionOf;
  final ValueListenable<int> frameListenable;
  final DanmakuPlacementCache laneCache;
  final double opacity;
  final double fontSize;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final posMs = positionOf().inMilliseconds;
    final laneHeight = fontSize * 1.4;
    // 区域高度已由用户所选比例（1/4、1/3、1/2、全屏）决定，
    // 轨道用满整个区域，不再二次压缩——旧实现再乘 0.6，
    // 四分之一区域只剩一两条轨，弹幕全叠在一起。
    final maxLanes = danmakuMaxLanes(size.height, fontSize);
    final placements = laneCache.placementsFor(
      items: items,
      posMs: posMs,
      screenWidth: size.width,
      maxLanes: maxLanes,
      fontSize: fontSize,
      opacity: opacity,
      widthOf: (item) =>
          DanmakuTextCache.shared.painterFor(item, fontSize, opacity).width,
    );
    final speed = size.width / danmakuScrollMs;
    final windowStart = posMs - danmakuScrollMs * 3;
    for (final p in placements) {
      if (p.item.mode == 'top' || p.item.mode == 'bottom') {
        // 缓存预分配含未到点/已过期的固定弹幕，绘制时过滤。
        if (p.startMs > posMs || posMs - p.startMs > danmakuFixedMs) {
          continue;
        }
        final tp = DanmakuTextCache.shared.painterFor(
          p.item,
          fontSize,
          opacity,
        );
        final x = (size.width - tp.width) / 2;
        final y = p.item.mode == 'top'
            ? 6 + p.lane * laneHeight
            : size.height - 6 - (p.lane + 1) * laneHeight;
        tp.paint(canvas, Offset(x, y));
        continue;
      }
      if (p.item.time.inMilliseconds < windowStart) continue;
      final elapsed = posMs - p.startMs;
      if (elapsed < 0) continue; // 被延迟入场/未到点，还没入场
      final x = size.width - speed * elapsed;
      // 已完全离场先凭分配时存的宽度跳过（batch214），
      // 不再为屏外条目逐帧查/刷新文本 LRU 缓存。
      if (x + p.width < 0) continue;
      final tp = DanmakuTextCache.shared.painterFor(p.item, fontSize, opacity);
      tp.paint(canvas, Offset(x, 6 + p.lane * laneHeight));
    }
  }

  @override
  bool shouldRepaint(DanmakuPainter old) =>
      old.position != position ||
      old.items != items ||
      old.opacity != opacity ||
      old.fontSize != fontSize;
}
