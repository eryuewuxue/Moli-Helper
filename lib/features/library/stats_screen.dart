import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/app_theme.dart';
import '../../core/duration_format.dart';
import '../../data/library_repository.dart';
import '../../data/reading_stats.dart';
import '../../widgets/edge_blur_band.dart';
import '../../widgets/moli_mark.dart';
import '../../widgets/moli_masthead.dart';

/// 阅读统计 as the middle root page (1.0.16): 0 = 书架，
/// 1 = 统计， 2 = 设置. Like the other roots it is never pushed,
/// carries no back button and no drawer — system back exits the
/// app from here exactly as from the shelf, and the shell's
/// bottom bar is the way between roots.
///
/// The page reads only what already exists (see
/// `LibraryRepository.readingStats`): the reader's per-day
/// second counters, the lifetime counters, and highlight /
/// bookmark row counts. Nothing new is tracked for it, and the
/// numbers never leave the device (the backup whitelist does
/// not carry the stats keys).
///
/// The information layout is the 1.0.35 one — a masthead, today's
/// focus, overview, trend, calendar, excerpts and the data note.
/// Its skin follows the 1.1 editorial statistics language: a flat
/// surface, serif figures, primary-blue accents and hairline rules
/// instead of boxed cards or shadows. [EdgeBlurBand] stays at the
/// shelf's heights, with blur suspended while scrolling and fading
/// back once the scroll settles. No entrance animation, no ticker
/// of its own — the root-page fade in the shell is the only motion,
/// and the charts are static [CustomPaint]s.
class StatsScreen extends StatefulWidget {
  const StatsScreen({
    super.key,
    required this.repository,
    this.active = true,
    this.blurEnabled = false,
    this.scrollController,
    this.onGoShelf,
  });

  final LibraryRepository repository;

  /// Whether this root page is the visible one. All roots stay
  /// mounted (state preservation), so becoming active re-reads
  /// the counters — a reading session since the last visit must
  /// show up without restarting the app.
  final bool active;

  /// The shell's half of the blur contract: false while another
  /// root is showing or the root fade is still running, mirroring
  /// the shelf's `tab == 0 && settled == 0`. Scrolling suspends
  /// blur locally on top of this.
  final bool blurEnabled;

  /// Owned by the shell so re-tapping the selected 统计 tab can
  /// scroll back to the top, the same pattern as the shelf.
  final ScrollController? scrollController;

  /// Empty-state escape hatch: switch the shell to tab 0.
  final VoidCallback? onGoShelf;

  @override
  State<StatsScreen> createState() => _StatsScreenState();
}

enum _TrendMode { week, month }

class _StatsScreenState extends State<StatsScreen> with WidgetsBindingObserver {
  ScrollController? _ownScrollController;
  ScrollController get _scrollController =>
      widget.scrollController ?? (_ownScrollController ??= ScrollController());

  /// Same scroll/blur suspension as the shelf (1.0.14): the
  /// bands drop their backdrop passes while content moves and
  /// fade back [_blurReturnDelay] after it settles. A notifier,
  /// so scroll start/end rebuilds only the two bands.
  final _scrolling = ValueNotifier<bool>(false);
  Timer? _blurReturnTimer;
  static const _blurReturnDelay = Duration(milliseconds: 140);

  bool _onScroll(ScrollNotification notification) {
    if (notification is ScrollStartNotification) {
      _blurReturnTimer?.cancel();
      _scrolling.value = true;
    } else if (notification is ScrollEndNotification) {
      _blurReturnTimer?.cancel();
      _blurReturnTimer = Timer(_blurReturnDelay, () {
        if (mounted) _scrolling.value = false;
      });
    }
    return false; // observe only; never consume the notification
  }

  ReadingStatsSnapshot? _snapshot;
  bool _loading = true;
  bool _failed = false;
  int _loadGeneration = 0;

  _TrendMode _trendMode = _TrendMode.week;

  /// Bar being scrubbed in the trend chart; null shows the
  /// window summary in the description line instead.
  int? _selectedBar;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  @override
  void didUpdateWidget(StatsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !oldWidget.active) _load();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Back in the foreground on the visible stats page: the day
    // may have rolled over, or another session banked time.
    if (state == AppLifecycleState.resumed && widget.active) _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _blurReturnTimer?.cancel();
    _scrolling.dispose();
    _ownScrollController?.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final generation = ++_loadGeneration;
    try {
      final snapshot = await widget.repository.readingStats();
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _snapshot = snapshot;
        _loading = false;
        _failed = false;
        _selectedBar = null;
      });
    } catch (_) {
      if (!mounted || generation != _loadGeneration) return;
      // A failed first read shows the retry card — never fake
      // zeros. A failed refresh keeps the last good numbers.
      if (_snapshot == null) {
        setState(() {
          _loading = false;
          _failed = true;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final insets = MediaQuery.paddingOf(context);
    final width = MediaQuery.sizeOf(context).width;
    final margin = MoliSpace.pageMarginFor(width);

    return Material(
      color: scheme.surface,
      child: Stack(
        children: [
          NotificationListener<ScrollNotification>(
            onNotification: _onScroll,
            child: SingleChildScrollView(
              controller: _scrollController,
              physics: const AlwaysScrollableScrollPhysics(),
              padding: EdgeInsets.fromLTRB(
                margin,
                insets.top + MoliSpace.xxl,
                margin,
                insets.bottom + MoliSpace.bottomBarClearance + MoliSpace.lg,
              ),
              child: Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 720),
                  child: _content(context, width),
                ),
              ),
            ),
          ),
          // Edge blur at the shelf's exact heights (top
          // insets+150, bottom insets+110); content melts under
          // both, blur suspends while scrolling.
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: insets.top + 150,
            child: ValueListenableBuilder<bool>(
              valueListenable: _scrolling,
              builder: (context, scrolling, _) => EdgeBlurBand(
                fromTop: true,
                tint: scheme.surface,
                isDark: isDark,
                blurEnabled: !scrolling && widget.blurEnabled,
              ),
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: insets.bottom + 110,
            child: ValueListenableBuilder<bool>(
              valueListenable: _scrolling,
              builder: (context, scrolling, _) => EdgeBlurBand(
                fromTop: false,
                tint: scheme.surface,
                isDark: isDark,
                blurEnabled: !scrolling && widget.blurEnabled,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _content(BuildContext context, double width) {
    final compact = width < 560;
    final snapshot = _snapshot;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        MoliMasthead(
          overline: 'READING STATS',
          title: '阅读统计',
          compact: compact,
          subtitle: '一分钟一页，都只记在这台设备上',
        ),
        const SizedBox(height: MoliSpace.xl),
        if (_loading && snapshot == null)
          const _LoadingPlaceholder()
        else if (_failed && snapshot == null)
          _ErrorCard(onRetry: _load)
        else if (snapshot != null && snapshot.isEmpty) ...[
          _EmptyCard(onGoShelf: widget.onGoShelf),
          const SizedBox(height: MoliSpace.xl),
          const _DataNoteSection(),
        ] else if (snapshot != null) ...[
          _FocusCard(snapshot: snapshot, wide: width >= 700),
          const SizedBox(height: MoliSpace.xl),
          _OverviewSection(snapshot: snapshot),
          const SizedBox(height: MoliSpace.xl),
          _trendSection(context, snapshot),
          const SizedBox(height: MoliSpace.xl),
          _HeatmapSection(snapshot: snapshot),
          const SizedBox(height: MoliSpace.xl),
          _ExcerptSection(snapshot: snapshot),
          const SizedBox(height: MoliSpace.xl),
          const _DataNoteSection(),
        ],
      ],
    );
  }

  // ---------------------------------------------------------------------
  // 阅读趋势 (the one interactive section, so it lives on the State)
  // ---------------------------------------------------------------------

  Widget _trendSection(BuildContext context, ReadingStatsSnapshot snapshot) {
    final scheme = Theme.of(context).colorScheme;
    final today = DateTime.now();
    final days = _trendMode == _TrendMode.week
        ? statsWeekDays(today)
        : statsLastDays(today, 30);
    final seconds = [
      for (final day in days) statsSecondsOn(snapshot.byDay, day),
    ];
    final total = seconds.fold(0, (sum, value) => sum + value);
    final average = total ~/ days.length;
    final scale = statsChartScaleMinutes(seconds.fold(0, math.max));
    final selected = _selectedBar;
    final windowLabel = _trendMode == _TrendMode.week ? '本周' : '近30天';

    final String description;
    final String semantics;
    if (selected != null && selected < days.length) {
      final day = days[selected];
      final value = seconds[selected];
      final dateLabel = '${day.month}月${day.day}日';
      final isToday = statsDay(day) == statsDay(today);
      description = value > 0
          ? '$dateLabel${isToday ? '（今天）' : ''} · ${formatReadingDuration(value)}'
          : '$dateLabel${isToday ? '（今天）' : ''} · 未阅读';
      semantics = '阅读趋势，$description';
    } else {
      description =
          '$windowLabel合计 ${formatReadingDuration(total)} · '
          '日均 ${formatReadingDuration(average)}';
      semantics =
          '阅读趋势，$windowLabel合计${formatReadingDuration(total)}，'
          '日均${formatReadingDuration(average)}，刻度$scale分钟。'
          '拖动柱图可查看每一天。';
    }

    return _Section(
      overline: 'TREND',
      title: '阅读趋势',
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: MoliSpace.sm),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: ExcludeSemantics(
                    child: Text(
                      '每根柱子是一天 · 刻度 $scale 分钟',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: MoliType.sans(
                        fontSize: 12.5,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: MoliSpace.md),
                _TrendChoice(
                  mode: _trendMode,
                  onChanged: (mode) => setState(() {
                    _trendMode = mode;
                    _selectedBar = null;
                  }),
                ),
              ],
            ),
            const SizedBox(height: MoliSpace.lg),
            Semantics(
              container: true,
              label: semantics,
              child: ExcludeSemantics(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _TrendChart(
                      days: days,
                      seconds: seconds,
                      today: today,
                      scaleMinutes: scale,
                      selectedIndex: selected,
                      onSelect: (index) => setState(() => _selectedBar = index),
                    ),
                    const SizedBox(height: MoliSpace.md),
                    Text(
                      description,
                      key: const ValueKey('stats-trend-description'),
                      style: MoliType.sans(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: scheme.onSurface,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Weekday labels, Monday first.
const _weekdayLabels = ['一', '二', '三', '四', '五', '六', '日'];

/// One grouped section: serif title with a small primary overline.
/// The content sits directly on the page surface — the editorial
/// section language used by the 1.1 statistics screen, without
/// a boxed backdrop, border or shadow.
class _Section extends StatelessWidget {
  const _Section({
    required this.overline,
    required this.title,
    required this.child,
  });

  final String overline;
  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            Semantics(
              header: true,
              child: Text(
                title,
                style: MoliType.serif(
                  fontSize: 19,
                  fontWeight: FontWeight.w700,
                  height: 1.25,
                  color: scheme.onSurface,
                ),
              ),
            ),
            const SizedBox(width: MoliSpace.md),
            Flexible(
              child: ExcludeSemantics(
                child: Text(
                  overline,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: MoliType.overline.copyWith(
                    fontSize: 10,
                    letterSpacing: 1.8,
                    fontWeight: FontWeight.w700,
                    color: scheme.primary,
                  ),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: MoliSpace.lg),
        child,
      ],
    );
  }
}

/// One figure in a three-cell row, restyled for the 1.1 editorial
/// look: a large serif value over a quiet, tracked label. Thin
/// rules between cells replace the old accent ticks and boxes.
class _StatCell extends StatelessWidget {
  const _StatCell({
    required this.label,
    required this.value,
    this.leftInset = 0,
  });

  final String label;
  final String value;
  final double leftInset;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Expanded(
      child: Padding(
        padding: EdgeInsets.only(left: leftInset),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(
                value,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: MoliType.serif(
                  fontSize: 27,
                  fontWeight: FontWeight.w700,
                  height: 1.18,
                  color: scheme.onSurface,
                ),
              ),
            ),
            const SizedBox(height: MoliSpace.xs),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: MoliType.sans(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.3,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A hairline separator between the cells of a metric row.
class _StatDivider extends StatelessWidget {
  const _StatDivider();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      height: 46,
      child: VerticalDivider(
        width: 1,
        thickness: 0.8,
        color: scheme.outlineVariant,
      ),
    );
  }
}

/// 今日焦点： today's minutes as the page's one oversized number.
/// The old gradient banner, watermark and shadow are replaced by
/// a flat editorial block: primary-blue serif figure, muted detail
/// and primary-tinted week dots. The dots remain display only.
class _FocusCard extends StatelessWidget {
  const _FocusCard({required this.snapshot, required this.wide});

  final ReadingStatsSnapshot snapshot;
  final bool wide;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final today = DateTime.now();
    final todaySeconds = statsSecondsOn(snapshot.byDay, today);
    final streak = statsCurrentStreak(snapshot.byDay, today);
    final weekDays = statsWeekDays(today);
    final weekSeconds = weekDays.fold(
      0,
      (sum, day) => sum + statsSecondsOn(snapshot.byDay, day),
    );
    final String detail;
    if (todaySeconds > 0) {
      detail = '连续阅读 $streak 天 · 本周已读 ${formatReadingDuration(weekSeconds)}';
    } else if (streak > 0) {
      detail =
          '今天还没开始 · 连续阅读 $streak 天 · '
          '本周已读 ${formatReadingDuration(weekSeconds)}';
    } else if (weekSeconds > 0) {
      detail = '今天还没开始 · 本周已读 ${formatReadingDuration(weekSeconds)}';
    } else {
      detail = '今天还没开始 · 打开一本书，读一会儿吧';
    }

    return Semantics(
      container: true,
      label: '今日阅读${formatReadingDuration(todaySeconds)}，$detail',
      child: ExcludeSemantics(
        child: Padding(
          padding: EdgeInsets.only(
            top: wide ? MoliSpace.xs : 0,
            bottom: MoliSpace.xs,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(
                      color: scheme.primary,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: MoliSpace.sm),
                  Flexible(
                    child: Text(
                      '今日阅读  ·  TODAY',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: MoliType.overline.copyWith(
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        color: scheme.primary,
                        letterSpacing: 1.9,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: MoliSpace.md),
              Text(
                formatReadingDuration(todaySeconds),
                style: MoliType.serif(
                  fontSize: wide ? 54 : 46,
                  fontWeight: FontWeight.w700,
                  color: scheme.primary,
                  height: 1.08,
                  letterSpacing: 0.2,
                ),
              ),
              const SizedBox(height: MoliSpace.sm),
              Text(
                detail,
                style: MoliType.sans(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w500,
                  color: scheme.onSurfaceVariant,
                  height: 1.55,
                ),
              ),
              const SizedBox(height: MoliSpace.xl),
              Wrap(
                spacing: MoliSpace.lg,
                runSpacing: MoliSpace.sm,
                children: [
                  for (final day in weekDays)
                    _WeekDot(
                      label: _weekdayLabels[day.weekday - 1],
                      read: statsSecondsOn(snapshot.byDay, day) > 0,
                      isToday: statsDay(day) == statsDay(today),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _WeekDot extends StatelessWidget {
  const _WeekDot({
    required this.label,
    required this.read,
    required this.isToday,
  });

  final String label;
  final bool read;
  final bool isToday;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: read
                ? scheme.primary
                : scheme.primary.withValues(alpha: isToday ? 0 : 0.12),
            border: isToday && !read
                ? Border.all(color: scheme.primary, width: 1.3)
                : null,
          ),
        ),
        const SizedBox(height: MoliSpace.xs),
        Text(
          label,
          style: MoliType.sans(
            fontSize: 11,
            fontWeight: isToday ? FontWeight.w700 : FontWeight.w500,
            color: isToday ? scheme.primary : scheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}

/// 阅读总览三格： lifetime minutes, finished books, reading days.
class _OverviewSection extends StatelessWidget {
  const _OverviewSection({required this.snapshot});

  final ReadingStatsSnapshot snapshot;

  @override
  Widget build(BuildContext context) {
    final readingDays = statsReadingDayCount(snapshot.byDay);
    return _Section(
      overline: 'OVERVIEW',
      title: '阅读总览',
      child: Semantics(
        container: true,
        label:
            '阅读总览：累计阅读${formatReadingDuration(snapshot.totalSeconds)}，'
            '累计读完${snapshot.finishedBooks}本，阅读天数$readingDays天',
        child: ExcludeSemantics(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: MoliSpace.sm),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _StatCell(
                  label: '累计阅读',
                  value: formatReadingDuration(snapshot.totalSeconds),
                ),
                const _StatDivider(),
                _StatCell(
                  label: '累计读完',
                  value: '${snapshot.finishedBooks} 本',
                  leftInset: MoliSpace.lg,
                ),
                const _StatDivider(),
                _StatCell(
                  label: '阅读天数',
                  value: '$readingDays 天',
                  leftInset: MoliSpace.lg,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 周 | 月 range choices in the 1.1 language: a quiet word with a
/// short primary underline, instead of the old bordered pills.
class _TrendChoice extends StatelessWidget {
  const _TrendChoice({required this.mode, required this.onChanged});

  final _TrendMode mode;
  final ValueChanged<_TrendMode> onChanged;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    Widget choice(_TrendMode value, String label, String semanticsLabel) {
      final selected = mode == value;
      return Semantics(
        button: true,
        selected: selected,
        label: semanticsLabel,
        child: ExcludeSemantics(
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              borderRadius: BorderRadius.zero,
              onTap: () => onChanged(value),
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  minWidth: 44,
                  minHeight: MoliSpace.touchTarget,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      label,
                      maxLines: 1,
                      style: MoliType.sans(
                        fontSize: 13,
                        fontWeight: selected
                            ? FontWeight.w700
                            : FontWeight.w500,
                        color: selected
                            ? scheme.primary
                            : scheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 3),
                    AnimatedContainer(
                      duration: const Duration(milliseconds: 160),
                      width: 14,
                      height: 2,
                      color: selected ? scheme.primary : Colors.transparent,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        choice(_TrendMode.week, '周', '按周查看'),
        const SizedBox(width: MoliSpace.xs),
        choice(_TrendMode.month, '月', '按月查看'),
      ],
    );
  }
}

/// The bar chart: 140dp of hand-painted bars plus day labels.
/// Scrubbing (tap or horizontal drag) reports the bar under the
/// finger; the description line above the fold does the talking,
/// no floating tooltip. Vertical drags still scroll the page.
class _TrendChart extends StatelessWidget {
  const _TrendChart({
    required this.days,
    required this.seconds,
    required this.today,
    required this.scaleMinutes,
    required this.selectedIndex,
    required this.onSelect,
  });

  final List<DateTime> days;
  final List<int> seconds;
  final DateTime today;
  final int scaleMinutes;
  final int? selectedIndex;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LayoutBuilder(
          builder: (context, constraints) {
            void selectAt(Offset local) {
              final slot = constraints.maxWidth / days.length;
              final index = (local.dx / slot).floor().clamp(0, days.length - 1);
              onSelect(index);
            }

            return GestureDetector(
              key: const ValueKey('stats-trend-chart'),
              behavior: HitTestBehavior.opaque,
              onTapDown: (details) => selectAt(details.localPosition),
              onHorizontalDragStart: (details) =>
                  selectAt(details.localPosition),
              onHorizontalDragUpdate: (details) =>
                  selectAt(details.localPosition),
              child: RepaintBoundary(
                child: CustomPaint(
                  size: Size(constraints.maxWidth, 140),
                  painter: _TrendBarsPainter(
                    seconds: seconds,
                    todayIndex: days.indexWhere(
                      (day) => statsDay(day) == statsDay(today),
                    ),
                    selectedIndex: selectedIndex,
                    scaleMinutes: scaleMinutes,
                    accent: scheme.primary,
                    isDark: isDark,
                    gridColor: scheme.outlineVariant,
                  ),
                ),
              ),
            );
          },
        ),
        const SizedBox(height: MoliSpace.sm),
        _TrendLabels(days: days, today: today),
      ],
    );
  }
}

class _TrendLabels extends StatelessWidget {
  const _TrendLabels({required this.days, required this.today});

  final List<DateTime> days;
  final DateTime today;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    TextStyle styleFor(DateTime day) {
      final isToday = statsDay(day) == statsDay(today);
      return MoliType.sans(
        fontSize: 11,
        fontWeight: isToday ? FontWeight.w700 : FontWeight.w500,
        color: isToday ? scheme.primary : scheme.onSurfaceVariant,
      );
    }

    if (days.length == 7) {
      return Row(
        children: [
          for (final day in days)
            Expanded(
              child: Text(
                _weekdayLabels[day.weekday - 1],
                textAlign: TextAlign.center,
                maxLines: 1,
                style: styleFor(day),
              ),
            ),
        ],
      );
    }
    // Thirty labels would collide; mark the window's start,
    // every tenth day, and today, positioned over their bars.
    final marked = <int>{0, 9, 19, days.length - 1};
    return LayoutBuilder(
      builder: (context, constraints) {
        final slot = constraints.maxWidth / days.length;
        const labelWidth = 52.0;
        return SizedBox(
          // Grows with the system font instead of clipping it.
          height: MediaQuery.textScalerOf(context).scale(14) + 4,
          child: Stack(
            children: [
              for (final index in marked)
                Positioned(
                  left: (slot * (index + 0.5) - labelWidth / 2).clamp(
                    0,
                    math.max(0, constraints.maxWidth - labelWidth),
                  ),
                  width: labelWidth,
                  child: Text(
                    statsDay(days[index]) == statsDay(today)
                        ? '今天'
                        : '${days[index].month}/${days[index].day}',
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: styleFor(days[index]),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

class _TrendBarsPainter extends CustomPainter {
  const _TrendBarsPainter({
    required this.seconds,
    required this.todayIndex,
    required this.selectedIndex,
    required this.scaleMinutes,
    required this.accent,
    required this.isDark,
    required this.gridColor,
  });

  final List<int> seconds;
  final int todayIndex;
  final int? selectedIndex;
  final int scaleMinutes;
  final Color accent;
  final bool isDark;
  final Color gridColor;

  @override
  void paint(Canvas canvas, Size size) {
    final grid = Paint()
      ..color = gridColor.withValues(alpha: 0.8)
      ..strokeWidth = 1;
    for (final fraction in const [0.0, 0.5, 1.0]) {
      final y = size.height * fraction;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), grid);
    }
    if (seconds.isEmpty) return;
    final slot = size.width / seconds.length;
    final barWidth = math.min(slot * 0.56, seconds.length == 7 ? 30.0 : 14.0);
    final scaleSeconds = scaleMinutes * 60;
    for (var i = 0; i < seconds.length; i++) {
      final value = seconds[i];
      final centerX = slot * (i + 0.5);
      if (i == selectedIndex) {
        canvas.drawLine(
          Offset(centerX, 0),
          Offset(centerX, size.height),
          Paint()
            ..color = accent.withValues(alpha: 0.18)
            ..strokeWidth = 1,
        );
      }
      final height = value <= 0
          ? 3.0
          : math.max(
              4.0,
              math.min(size.height, value / scaleSeconds * size.height),
            );
      final color = value <= 0
          ? accent.withValues(alpha: isDark ? 0.22 : 0.16)
          : (i == todayIndex || i == selectedIndex)
          ? accent
          : accent.withValues(alpha: isDark ? 0.45 : 0.38);
      final rect = Rect.fromLTWH(
        centerX - barWidth / 2,
        size.height - height,
        barWidth,
        height,
      );
      canvas.drawRect(rect, Paint()..color = color);
    }
  }

  @override
  bool shouldRepaint(_TrendBarsPainter oldDelegate) {
    if (oldDelegate.todayIndex != todayIndex ||
        oldDelegate.selectedIndex != selectedIndex ||
        oldDelegate.scaleMinutes != scaleMinutes ||
        oldDelegate.accent != accent ||
        oldDelegate.isDark != isDark ||
        oldDelegate.gridColor != gridColor ||
        oldDelegate.seconds.length != seconds.length) {
      return true;
    }
    for (var i = 0; i < seconds.length; i++) {
      if (oldDelegate.seconds[i] != seconds[i]) return true;
    }
    return false;
  }
}

/// 日历热力图： the last 26 weeks as a 7×26 blue grid, display
/// only. Days before the earliest record and future days are
/// left blank, so the grid never invents a past.
class _HeatmapSection extends StatelessWidget {
  const _HeatmapSection({required this.snapshot});

  final ReadingStatsSnapshot snapshot;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final today = DateTime.now();
    final weeks = statsHeatmapWeeks(today);
    final earliest = statsEarliestDay(snapshot.byDay);
    final longest = statsLongestStreak(snapshot.byDay);
    final best = statsBestDay(snapshot.byDay);
    final levelColors = <Color>[
      scheme.primary.withValues(alpha: isDark ? 0.14 : 0.08),
      scheme.primary.withValues(alpha: isDark ? 0.3 : 0.24),
      scheme.primary.withValues(alpha: isDark ? 0.52 : 0.44),
      scheme.primary.withValues(alpha: isDark ? 0.76 : 0.68),
      scheme.primary.withValues(alpha: 0.96),
    ];

    final semantics = best == null
        ? '阅读日历，近26周暂无阅读日记录'
        : '阅读日历，近26周。最长连续$longest天，'
              '最佳单日${best.day.month}月${best.day.day}日，'
              '读了${formatReadingDuration(best.seconds)}';

    return _Section(
      overline: 'CALENDAR · 26 WEEKS',
      title: '阅读日历',
      child: Semantics(
        container: true,
        label: semantics,
        child: ExcludeSemantics(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: MoliSpace.sm),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Align(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 464),
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        final slot = constraints.maxWidth / 26;
                        return RepaintBoundary(
                          child: CustomPaint(
                            size: Size(constraints.maxWidth, slot * 7),
                            painter: _HeatmapPainter(
                              weeks: weeks,
                              byDay: snapshot.byDay,
                              today: statsDay(today),
                              earliest: earliest,
                              levelColors: levelColors,
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ),
                const SizedBox(height: MoliSpace.md),
                Wrap(
                  spacing: MoliSpace.sm,
                  runSpacing: MoliSpace.sm,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      '少',
                      style: MoliType.sans(
                        fontSize: 11,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    for (final color in levelColors)
                      Container(
                        width: 10,
                        height: 10,
                        decoration: BoxDecoration(
                          color: color,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    Text(
                      '多',
                      style: MoliType.sans(
                        fontSize: 11,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    Text(
                      '近 26 周 · 每格一天',
                      style: MoliType.sans(
                        fontSize: 11,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: MoliSpace.lg),
                Divider(
                  height: 1,
                  thickness: 0.8,
                  color: scheme.outlineVariant,
                ),
                const SizedBox(height: MoliSpace.lg),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _StatCell(label: '最长连续', value: '$longest 天'),
                    const _StatDivider(),
                    _StatCell(
                      label: best == null
                          ? '最佳单日'
                          : '最佳单日 · ${best.day.month}月${best.day.day}日',
                      value: best == null
                          ? '—'
                          : formatReadingDuration(best.seconds),
                      leftInset: MoliSpace.lg,
                    ),
                    const Spacer(),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _HeatmapPainter extends CustomPainter {
  const _HeatmapPainter({
    required this.weeks,
    required this.byDay,
    required this.today,
    required this.earliest,
    required this.levelColors,
  });

  final List<List<DateTime>> weeks;
  final Map<DateTime, int> byDay;
  final DateTime today;
  final DateTime? earliest;
  final List<Color> levelColors;

  @override
  void paint(Canvas canvas, Size size) {
    if (weeks.isEmpty) return;
    final slot = size.width / weeks.length;
    final gap = (slot * 0.22).clamp(2.0, 4.0);
    final cell = slot - gap;
    final paint = Paint();
    for (var column = 0; column < weeks.length; column++) {
      for (var row = 0; row < weeks[column].length; row++) {
        final day = weeks[column][row];
        // Future days and days before the first record stay
        // blank — the grid only claims what was recorded.
        if (day.isAfter(today)) continue;
        if (earliest == null || day.isBefore(earliest!)) continue;
        paint.color = levelColors[statsHeatLevel(byDay[day] ?? 0)];
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(column * slot, row * slot, cell, cell),
            const Radius.circular(2),
          ),
          paint,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_HeatmapPainter oldDelegate) =>
      oldDelegate.weeks != weeks ||
      oldDelegate.byDay != byDay ||
      oldDelegate.today != today ||
      oldDelegate.earliest != earliest ||
      oldDelegate.levelColors != levelColors;
}

/// 摘录三格： counts only — the excerpts themselves live in
/// 设置 · 划线、笔记与书签.
class _ExcerptSection extends StatelessWidget {
  const _ExcerptSection({required this.snapshot});

  final ReadingStatsSnapshot snapshot;

  @override
  Widget build(BuildContext context) {
    return _Section(
      overline: 'EXCERPTS',
      title: '摘录',
      child: Semantics(
        container: true,
        label:
            '摘录：划线${snapshot.highlightCount}条，'
            '笔记${snapshot.noteCount}条，书签${snapshot.bookmarkCount}条',
        child: ExcludeSemantics(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: MoliSpace.sm),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _StatCell(label: '划线', value: '${snapshot.highlightCount} 条'),
                const _StatDivider(),
                _StatCell(
                  label: '笔记',
                  value: '${snapshot.noteCount} 条',
                  leftInset: MoliSpace.lg,
                ),
                const _StatDivider(),
                _StatCell(
                  label: '书签',
                  value: '${snapshot.bookmarkCount} 条',
                  leftInset: MoliSpace.lg,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 数据说明： where the numbers live and how they are banked.
class _DataNoteSection extends StatelessWidget {
  const _DataNoteSection();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return _Section(
      overline: 'ON THIS DEVICE',
      title: '数据说明',
      child: Padding(
        padding: const EdgeInsets.only(top: MoliSpace.xs),
        child: Text(
          '阅读统计只保存在这台设备上，不会随数据备份导出，'
          '换机或卸载后不会自动恢复。阅读时每 30 秒记账一次，'
          '切到后台的时间不计入。',
          style: MoliType.sans(
            fontSize: 13,
            fontWeight: FontWeight.w500,
            height: 1.65,
            color: scheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}

/// First read in flight: quiet, flat placeholder blocks in the
/// 1.1 language — no shimmer, no spinner, nothing ticking.
class _LoadingPlaceholder extends StatelessWidget {
  const _LoadingPlaceholder();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    Widget block(double height) => DecoratedBox(
      decoration: BoxDecoration(
        color: scheme.primary.withValues(alpha: 0.065),
        borderRadius: MoliRadius.mediumBorder,
      ),
      child: SizedBox(height: height),
    );
    return Semantics(
      container: true,
      label: '正在读取阅读统计',
      child: ExcludeSemantics(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            block(148),
            const SizedBox(height: MoliSpace.xl),
            block(96),
            const SizedBox(height: MoliSpace.xl),
            block(220),
          ],
        ),
      ),
    );
  }
}

/// No record of any kind yet: a flat editorial empty state in the
/// 1.1 language. The brand mark sits in a tinted floating badge
/// instead of the old boxed, bordered card.
class _EmptyCard extends StatelessWidget {
  const _EmptyCard({required this.onGoShelf});

  final VoidCallback? onGoShelf;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      children: [
        Divider(height: 1, thickness: 0.8, color: scheme.outlineVariant),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 36),
          child: Column(
            children: [
              Container(
                width: 76,
                height: 76,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: scheme.primary.withValues(alpha: 0.08),
                  shape: BoxShape.circle,
                  boxShadow: [
                    BoxShadow(
                      color: scheme.primary.withValues(alpha: 0.12),
                      blurRadius: 20,
                      offset: const Offset(0, 7),
                    ),
                  ],
                ),
                child: MoliMark(size: 44, foreground: scheme.primary),
              ),
              const SizedBox(height: MoliSpace.lg),
              Semantics(
                header: true,
                child: Text(
                  '还没有阅读记录',
                  style: MoliType.serif(
                    fontSize: 21,
                    fontWeight: FontWeight.w700,
                    color: scheme.onSurface,
                  ),
                ),
              ),
              const SizedBox(height: MoliSpace.sm),
              Text(
                '打开一本书读一会儿，这里会记下你的每一分钟。',
                textAlign: TextAlign.center,
                style: MoliType.sans(
                  fontSize: 13.5,
                  height: 1.6,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              if (onGoShelf != null) ...[
                const SizedBox(height: MoliSpace.lg),
                FilledButton(
                  onPressed: onGoShelf,
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(0, MoliSpace.touchTarget),
                  ),
                  child: const Text('去书架'),
                ),
              ],
            ],
          ),
        ),
        Divider(height: 1, thickness: 0.8, color: scheme.outlineVariant),
      ],
    );
  }
}

/// The first read failed: one editorial error state, one retry,
/// no fake zeros. The insights icon floats in a tinted badge with
/// a soft primary shadow, keeping the 1.1 flat language.
class _ErrorCard extends StatelessWidget {
  const _ErrorCard({required this.onRetry});

  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      children: [
        Divider(height: 1, thickness: 0.8, color: scheme.outlineVariant),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 36),
          child: Column(
            children: [
              Container(
                width: 72,
                height: 72,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: scheme.primary.withValues(alpha: 0.08),
                  shape: BoxShape.circle,
                  boxShadow: [
                    BoxShadow(
                      color: scheme.primary.withValues(alpha: 0.12),
                      blurRadius: 20,
                      offset: const Offset(0, 7),
                    ),
                  ],
                ),
                child: Icon(
                  Icons.insights_outlined,
                  size: 32,
                  color: scheme.primary,
                ),
              ),
              const SizedBox(height: MoliSpace.lg),
              Semantics(
                header: true,
                child: Text(
                  '统计读取失败',
                  style: MoliType.serif(
                    fontSize: 21,
                    fontWeight: FontWeight.w700,
                    color: scheme.onSurface,
                  ),
                ),
              ),
              const SizedBox(height: MoliSpace.sm),
              Text(
                '刚才没能读到本机记录，数据还在，稍后再试。',
                textAlign: TextAlign.center,
                style: MoliType.sans(
                  fontSize: 13.5,
                  height: 1.6,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: MoliSpace.lg),
              FilledButton(
                onPressed: onRetry,
                style: FilledButton.styleFrom(
                  minimumSize: const Size(0, MoliSpace.touchTarget),
                ),
                child: const Text('重试'),
              ),
            ],
          ),
        ),
        Divider(height: 1, thickness: 0.8, color: scheme.outlineVariant),
      ],
    );
  }
}
