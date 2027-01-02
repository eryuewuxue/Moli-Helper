import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../core/app_theme.dart';
import '../../core/duration_format.dart';
import '../../data/library_repository.dart';
import '../../data/reading_stats.dart';
import '../../widgets/book_cover.dart';
import '../extensions/extension_cover_image.dart';
import '../extensions/extension_models.dart' show ExtensionImageDecrypt;
import '../../widgets/moli_dialog.dart';
import '../../widgets/edge_blur_band.dart';
import '../../widgets/moli_sheet.dart';
import 'stats_profile.dart';

/// 阅读统计 as the middle root page: 0 = 书架， 1 = 统计，
/// 2 = 设置. Like the other roots it is never pushed, carries no
/// back button and no drawer — the shell's bottom bar is the way
/// between roots.
///
/// Layout (unified card design): serif title, a level card with
/// the reader profile (nickname + avatar, editable), then four
/// capsule tabs — 概览 / 趋势 / 时长 / 足迹 — switching only the
/// content below. Data is what already exists (see
/// `LibraryRepository.readingStats`): per-day and per-book second
/// counters, lifetime counters, highlight/bookmark counts. The
/// profile lives in settings keys (see stats_profile.dart).
/// Nothing leaves the device.
class StatsScreen extends StatefulWidget {
  const StatsScreen({
    super.key,
    required this.repository,
    this.active = true,
    this.blurEnabled = false,
    this.scrollController,
    this.onGoShelf,
    this.onOpenBook,
  });

  final LibraryRepository repository;

  /// Whether this root page is the visible one. All roots stay
  /// mounted (state preservation), so becoming active re-reads
  /// the counters.
  final bool active;

  /// The shell's half of the blur contract; scrolling suspends
  /// blur locally on top of this.
  final bool blurEnabled;

  /// Owned by the shell so re-tapping the selected 统计 tab can
  /// scroll back to the top.
  final ScrollController? scrollController;

  /// Empty-state escape hatch: switch the shell to tab 0.
  final VoidCallback? onGoShelf;

  /// 时长列表点书：传书籍 id，由 shell 走书架同路径打开阅读器。
  /// Null 时点击无操作（测试/预览兼容）。
  final ValueChanged<String>? onOpenBook;

  @override
  State<StatsScreen> createState() => _StatsScreenState();
}

enum _TrendMode { week, month }

enum _StatsTab { overview, trend, duration, footprint }

class _BookDuration {
  const _BookDuration({
    required this.book,
    required this.seconds,
    this.coverBytes,
  });

  final StatsBook book;
  final int seconds;
  final Uint8List? coverBytes;
}

/// Value equality for the silent re-check (batch215): a fresh
/// snapshot object with the same numbers must not repaint the
/// fixed page.
bool _statsSnapshotEquals(ReadingStatsSnapshot a, ReadingStatsSnapshot b) {
  if (identical(a, b)) return true;
  if (a.totalSeconds != b.totalSeconds ||
      a.finishedBooks != b.finishedBooks ||
      a.finishedComics != b.finishedComics ||
      a.finishedAudios != b.finishedAudios ||
      a.finishedVideos != b.finishedVideos ||
      a.highlightCount != b.highlightCount ||
      a.noteCount != b.noteCount ||
      a.bookmarkCount != b.bookmarkCount ||
      a.byDay.length != b.byDay.length ||
      a.byBook.length != b.byBook.length ||
      a.books.length != b.books.length) {
    return false;
  }
  for (final entry in a.byDay.entries) {
    if (b.byDay[entry.key] != entry.value) return false;
  }
  for (final entry in a.byBook.entries) {
    if (b.byBook[entry.key] != entry.value) return false;
  }
  for (final entry in a.books.entries) {
    final other = b.books[entry.key];
    final book = entry.value;
    if (other == null ||
        other.title != book.title ||
        other.author != book.author ||
        other.coverAssetId != book.coverAssetId ||
        other.coverUrl != book.coverUrl ||
        other.type != book.type ||
        other.finished != book.finished) {
      return false;
    }
  }
  return true;
}

bool _statsProfileEquals(StatsProfile a, StatsProfile b) =>
    a.name == b.name &&
    a.avatarId == b.avatarId &&
    a.avatarImageBase64 == b.avatarImageBase64;

bool _bookDurationsEqual(List<_BookDuration> a, List<_BookDuration> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i].book.id != b[i].book.id ||
        a[i].seconds != b[i].seconds ||
        !identical(a[i].coverBytes, b[i].coverBytes)) {
      return false;
    }
  }
  return true;
}

class _StatsScreenState extends State<StatsScreen> with WidgetsBindingObserver {
  ScrollController? _ownScrollController;
  ScrollController get _scrollController =>
      widget.scrollController ?? (_ownScrollController ??= ScrollController());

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
    return false;
  }

  ReadingStatsSnapshot? _snapshot;
  // Paint the last known profile on the first frame so
  // re-entering the page does not flash the default avatar.
  StatsProfile _profile = cachedStatsProfile ?? const StatsProfile();
  List<_BookDuration> _bookDurations = const [];
  final _coverBytesCache = <int, Uint8List>{};
  bool _loading = true;
  bool _failed = false;
  int _loadGeneration = 0;
  Future<void>? _inFlightLoad;
  Timer? _preloadTimer;

  // batch215: process-wide last-good stats, keyed by repository
  // identity (the app has one repository for the process; a
  // different instance -- tests, a rebound database -- must not
  // paint another database's numbers). Seeding from this cache
  // makes the first frame real content even if this State is
  // recreated, instead of the skeleton placeholder flashing
  // until the aggregate query lands.
  static LibraryRepository? _cacheRepository;
  static ReadingStatsSnapshot? _cachedSnapshot;
  static StatsProfile? _cachedProfile;
  static List<_BookDuration> _cachedDurations = const [];
  static Map<int, Uint8List> _cachedCovers = const {};
  static DateTime? _cachedAt;

  void _seedFromCache() {
    if (!identical(_cacheRepository, widget.repository)) return;
    final snapshot = _cachedSnapshot;
    if (snapshot == null) return;
    _snapshot = snapshot;
    _profile = _cachedProfile ?? _profile;
    _bookDurations = _cachedDurations;
    _coverBytesCache.addAll(_cachedCovers);
    _lastLoadedAt = _cachedAt;
    _loading = false;
  }

  void _storeCache() {
    _cacheRepository = widget.repository;
    _cachedSnapshot = _snapshot;
    _cachedProfile = _profile;
    _cachedDurations = _bookDurations;
    _cachedCovers = Map.of(_coverBytesCache);
    _cachedAt = _lastLoadedAt;
  }

  _StatsTab _tab = _StatsTab.overview;
  String? _durationType;
  _TrendMode _trendMode = _TrendMode.week;
  int? _selectedBar;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _seedFromCache();
    if (widget.active) {
      // Cache paints first; this only silently re-checks (see
      // _load: unchanged data never repaints).
      unawaited(_load());
    } else if (_snapshot == null) {
      // batch142 kept the aggregate query off the shelf's first
      // frames, but that made the first tap on 统计 always land
      // on the skeleton placeholder -- the "闪一下像加载" flash.
      // batch215: preload once the cold start has settled, while
      // still inactive/offstage, so the first entry already has
      // real content. Becoming active earlier cancels the timer
      // and loads immediately (didUpdateWidget below).
      _preloadTimer = Timer(const Duration(milliseconds: 700), () {
        if (mounted && _snapshot == null) unawaited(_load());
      });
    }
  }

  @override
  void didUpdateWidget(StatsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !oldWidget.active) {
      _preloadTimer?.cancel();
      // Entering paints the cached page as-is (no placeholder,
      // no spinner); the silent re-check only repaints if a
      // reading session actually changed the numbers.
      unawaited(_load());
    }
  }

  DateTime? _lastLoadedAt;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed || !widget.active) return;
    // batch211: a shade peek / quick switch back must not
    // reload and repaint the whole page (闪）. Data banked by
    // other pages only matters after a real absence; becoming
    // active again (didUpdateWidget) still loads immediately.
    final last = _lastLoadedAt;
    if (_snapshot != null &&
        last != null &&
        DateTime.now().difference(last) < const Duration(seconds: 60)) {
      return;
    }
    unawaited(_load());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _preloadTimer?.cancel();
    _blurReturnTimer?.cancel();
    _scrolling.dispose();
    _ownScrollController?.dispose();
    super.dispose();
  }

  /// Loads (or silently re-checks) the stats.
  ///
  /// batch215 root cause of the intermittent flash: every entry
  /// and every resume past 60s re-ran the aggregate query and
  /// unconditionally setState-swapped a fresh snapshot, so the
  /// whole fixed page repainted -- and on the first entry (or a
  /// recreated State) the skeleton placeholder showed until the
  /// sequential queries landed. Now: cached content paints
  /// first, concurrent callers share one in-flight load, the
  /// snapshot/profile queries run in parallel, and a re-check
  /// whose data is unchanged performs no setState at all (zero
  /// repaint, no placeholder, no spinner). Changed data swaps
  /// in with a single setState, keeping the tapped trend bar.
  /// [force] (retry / after deleting a duration row) bypasses
  /// the in-flight share so it never reuses a pre-change load.
  Future<void> _load({bool force = false}) {
    final inFlight = _inFlightLoad;
    if (inFlight != null && !force) return inFlight;
    final generation = ++_loadGeneration;
    final future = _loadOnce(generation);
    _inFlightLoad = future;
    unawaited(
      future.whenComplete(() {
        if (identical(_inFlightLoad, future)) _inFlightLoad = null;
      }),
    );
    return future;
  }

  Future<void> _loadOnce(int generation) async {
    try {
      final snapshotFuture = widget.repository.readingStats();
      final profileFuture = loadStatsProfile(widget.repository);
      final snapshot = await snapshotFuture;
      final profile = await profileFuture;
      final durations = await _loadBookDurations(snapshot);
      if (!mounted || generation != _loadGeneration) return;
      _lastLoadedAt = DateTime.now();
      final unchanged =
          _snapshot != null &&
          _statsSnapshotEquals(_snapshot!, snapshot) &&
          _statsProfileEquals(_profile, profile) &&
          _bookDurationsEqual(_bookDurations, durations);
      if (unchanged) {
        // Keep the exact widget inputs already on screen; only
        // the freshness timestamp moves.
        _storeCache();
        return;
      }
      setState(() {
        _snapshot = snapshot;
        _profile = profile;
        _bookDurations = durations;
        _loading = false;
        _failed = false;
      });
      _storeCache();
    } catch (_) {
      if (!mounted || generation != _loadGeneration) return;
      if (_snapshot == null) {
        setState(() {
          _loading = false;
          _failed = true;
        });
      }
    }
  }

  /// Per-book durations, longest first. Books deleted since the
  /// time was banked are skipped (their seconds stay in the
  /// lifetime total). Cover bytes load only for listed books.
  Future<List<_BookDuration>> _loadBookDurations(
    ReadingStatsSnapshot snapshot,
  ) async {
    if (snapshot.byBook.isEmpty) return const [];
    // batch144: every browsed record, not only 我的宝藏 members.
    final byId = snapshot.books;
    final entries =
        snapshot.byBook.entries
            .where((entry) => entry.value > 0 && byId.containsKey(entry.key))
            .toList()
          ..sort((a, b) => b.value.compareTo(a.value));
    final coverIds = [
      for (final entry in entries)
        if (byId[entry.key]!.coverAssetId != null)
          byId[entry.key]!.coverAssetId!,
    ];
    final fetched = coverIds.isEmpty
        ? const <int, Uint8List>{}
        : await widget.repository.getAssetBytesForIds(coverIds);
    // batch211: reuse the previous Uint8List instance per asset
    // so Image.memory sees the same bytes and does not
    // re-decode (cover flash) on a resume reload.
    final covers = <int, Uint8List>{
      for (final e in fetched.entries)
        e.key: _coverBytesCache[e.key] ?? e.value,
    };
    _coverBytesCache
      ..clear()
      ..addAll(covers);
    return [
      for (final entry in entries)
        _BookDuration(
          book: byId[entry.key]!,
          seconds: entry.value,
          coverBytes: covers[byId[entry.key]!.coverAssetId],
        ),
    ];
  }

  Future<void> _editProfile() async {
    final updated = await showMoliSheet<StatsProfile>(
      context: context,
      builder: (context) => _ProfileEditorSheet(profile: _profile),
    );
    if (updated == null || !mounted) return;
    setState(() => _profile = updated);
    _storeCache();
    try {
      await saveStatsProfile(widget.repository, updated);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('资料保存失败，请稍后再试。')));
      unawaited(_load(force: true));
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final pageColor = isDark ? scheme.surface : const Color(0xFFEDF2FA);
    final insets = MediaQuery.paddingOf(context);
    final width = MediaQuery.sizeOf(context).width;
    final margin = MoliSpace.pageMarginFor(width);

    return Material(
      color: pageColor,
      child: Stack(
        children: [
          NotificationListener<ScrollNotification>(
            onNotification: _onScroll,
            child: SingleChildScrollView(
              controller: _scrollController,
              physics: const AlwaysScrollableScrollPhysics(),
              padding: EdgeInsets.fromLTRB(
                margin,
                insets.top + 74,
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
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            // 与「我的」同高：内容滚入带内渐隐，标题静止时
            // 位于 insets.top+74+4，与书架标题同高。
            height: insets.top + 150,
            child: ValueListenableBuilder<bool>(
              valueListenable: _scrolling,
              builder: (context, scrolling, _) => EdgeBlurBand(
                fromTop: true,
                tint: pageColor,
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
                tint: pageColor,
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
    final scheme = Theme.of(context).colorScheme;
    final snapshot = _snapshot;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Title geometry matches the 「我的」 shelf title exactly
        // (insets.top+74 content padding, top:4, serif 31/36 w700
        // height 1.2 letterSpacing 1.2) so switching root pages
        // does not make the title jump.
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Semantics(
            header: true,
            child: Text(
              '我的统计',
              style: MoliType.serif(
                fontSize: width < 560 ? 31 : 36,
                fontWeight: FontWeight.w700,
                height: 1.2,
                letterSpacing: 1.2,
                color: scheme.onSurface,
              ),
            ),
          ),
        ),
        const SizedBox(height: MoliSpace.md),
        if (_loading && snapshot == null)
          const _LoadingPlaceholder()
        else if (_failed && snapshot == null)
          _ErrorCard(onRetry: () => unawaited(_load(force: true)))
        else if (snapshot != null) ...[
          _LevelCard(
            profile: _profile,
            totalSeconds: snapshot.totalSeconds,
            onEdit: _editProfile,
          ),
          const SizedBox(height: MoliSpace.md),
          _TabRow(tab: _tab, onChanged: (tab) => setState(() => _tab = tab)),
          const SizedBox(height: MoliSpace.md),
          switch (_tab) {
            _StatsTab.overview => _overviewTab(context, snapshot),
            _StatsTab.trend => _trendTab(context, snapshot),
            _StatsTab.duration => _durationTab(context, snapshot),
            _StatsTab.footprint => _footprintTab(context, snapshot),
          },
        ],
      ],
    );
  }

  Widget _overviewTab(BuildContext context, ReadingStatsSnapshot snapshot) {
    final readingDays = statsReadingDayCount(snapshot.byDay);
    final streak = statsCurrentStreak(snapshot.byDay, DateTime.now());
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: _OverviewCard(
                icon: Icons.menu_book_rounded,
                label: '读完书籍',
                value: '${snapshot.finishedBooks} 本',
              ),
            ),
            const SizedBox(width: MoliSpace.md),
            Expanded(
              child: _OverviewCard(
                icon: Icons.photo_library_rounded,
                label: '追完漫画',
                value: '${snapshot.finishedComics} 部',
              ),
            ),
          ],
        ),
        const SizedBox(height: MoliSpace.md),
        Row(
          children: [
            Expanded(
              child: _OverviewCard(
                icon: Icons.headphones_rounded,
                label: '听完音频',
                value: '${snapshot.finishedAudios} 部',
              ),
            ),
            const SizedBox(width: MoliSpace.md),
            Expanded(
              child: _OverviewCard(
                icon: Icons.play_circle_rounded,
                label: '看完视频',
                value: '${snapshot.finishedVideos} 部',
              ),
            ),
          ],
        ),
        const SizedBox(height: MoliSpace.md),
        Row(
          children: [
            Expanded(
              child: _OverviewCard(
                icon: Icons.calendar_month_rounded,
                label: '阅读天数',
                value: '$readingDays 天',
              ),
            ),
            const SizedBox(width: MoliSpace.md),
            Expanded(
              child: _OverviewCard(
                icon: Icons.local_fire_department_rounded,
                label: '连续阅读',
                value: '$streak 天',
              ),
            ),
          ],
        ),
        const SizedBox(height: MoliSpace.md),
        _ExcerptCard(snapshot: snapshot),
        if (snapshot.isEmpty) ...[
          const SizedBox(height: MoliSpace.lg),
          _EmptyHint(onGoShelf: widget.onGoShelf),
        ],
      ],
    );
  }

  Widget _trendTab(BuildContext context, ReadingStatsSnapshot snapshot) {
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

    return _Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: ExcludeSemantics(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(
                      '每根柱子是一天 · 刻度 $scale 分钟',
                      maxLines: 1,
                      softWrap: false,
                      style: MoliType.sans(
                        fontSize: 12.5,
                        color: scheme.onSurfaceVariant,
                      ),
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
    );
  }

  /// 长按隐藏单条时长（batch208 定版）：只是不显示在时长
  /// 列表，总时间不变（不扣累计时长），书籍/进度不动。
  Future<void> _deleteDuration(_BookDuration item) async {
    final ok = await showMoliConfirmDialog(
      context,
      title: '删除时长记录',
      content:
          '「${item.book.title}」不再显示在时长列表？'
          '总时长不变，书籍与阅读进度不受影响。',
      confirmLabel: '删除',
    );
    if (ok != true || !mounted) return;
    final repo = widget.repository;
    await repo.deleteSetting(statsBookSecondsKey(item.book.id));
    if (mounted) await _load(force: true);
  }

  Widget _durationTab(BuildContext context, ReadingStatsSnapshot snapshot) {
    final scheme = Theme.of(context).colorScheme;
    final items = [
      for (final item in _bookDurations)
        if (_durationType == null || item.book.type == _durationType) item,
    ];
    final categoryRow = _DurationCategoryRow(
      selected: _durationType,
      onChanged: (type) => setState(() => _durationType = type),
    );
    if (items.isEmpty) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          categoryRow,
          const SizedBox(height: MoliSpace.md),
          _Card(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: MoliSpace.lg),
              child: Column(
                children: [
                  Icon(
                    Icons.hourglass_empty_rounded,
                    size: 36,
                    color: scheme.primary,
                  ),
                  const SizedBox(height: MoliSpace.md),
                  Text(
                    '还没有浏览时长',
                    style: MoliType.serif(
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                      color: scheme.onSurface,
                    ),
                  ),
                  const SizedBox(height: MoliSpace.sm),
                  Text(
                    '打开小说、漫画，或播放音频、视频，这里会按时长列出。',
                    textAlign: TextAlign.center,
                    style: MoliType.sans(
                      fontSize: 13,
                      height: 1.6,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      );
    }
    final total = items.fold(0, (sum, item) => sum + item.seconds);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        categoryRow,
        const SizedBox(height: MoliSpace.md),
        _Card(
          padding: const EdgeInsets.symmetric(
            horizontal: MoliSpace.lg,
            vertical: MoliSpace.sm,
          ),
          child: Column(
            children: [
              for (var i = 0; i < items.length; i++) ...[
                if (i > 0)
                  Divider(
                    height: 1,
                    thickness: 0.8,
                    color: scheme.outlineVariant,
                  ),
                _BookDurationRow(
                  item: items[i],
                  totalSeconds: total,
                  onTap: widget.onOpenBook == null
                      ? null
                      : () => widget.onOpenBook!(items[i].book.id),
                  onLongPress: () => _deleteDuration(items[i]),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _footprintTab(BuildContext context, ReadingStatsSnapshot snapshot) {
    return _HeatmapCard(snapshot: snapshot);
  }
}

/// Weekday labels, Monday first.
const _weekdayLabels = ['一', '二', '三', '四', '五', '六', '日'];

/// Card surface: solid white / night card.
class _Card extends StatelessWidget {
  const _Card({required this.child, this.padding});

  final Widget child;
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: isDark ? scheme.surfaceContainerLow : Colors.white,
        borderRadius: BorderRadius.circular(24),
      ),
      child: Padding(
        padding: padding ?? const EdgeInsets.all(MoliSpace.lg),
        child: child,
      ),
    );
  }
}

class _LevelCard extends StatelessWidget {
  const _LevelCard({
    required this.profile,
    required this.totalSeconds,
    required this.onEdit,
  });

  final StatsProfile profile;
  final int totalSeconds;
  final VoidCallback onEdit;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final level = statsLevelFor(totalSeconds);
    final progress = statsLevelProgress(totalSeconds);
    final toNext = statsSecondsToNextLevel(totalSeconds);
    return _Card(
      padding: const EdgeInsets.all(MoliSpace.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Semantics(
                button: true,
                label: '编辑头像和昵称',
                child: InkWell(
                  customBorder: const CircleBorder(),
                  onTap: onEdit,
                  child: StatsAvatar(profile: profile, size: 56),
                ),
              ),
              const SizedBox(width: MoliSpace.lg),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      profile.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: MoliType.serif(
                        fontSize: 24,
                        fontWeight: FontWeight.w800,
                        color: scheme.onSurface,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Lv.$level · ${statsLevelTitle(level)}',
                      style: MoliType.sans(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: scheme.primary,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: '编辑资料',
                onPressed: onEdit,
                icon: const Icon(Icons.edit_rounded),
                style: IconButton.styleFrom(
                  backgroundColor: scheme.primary.withValues(alpha: 0.08),
                  foregroundColor: scheme.onSurface,
                ),
              ),
            ],
          ),
          const SizedBox(height: MoliSpace.md),
          Semantics(
            label:
                '等级进度，Lv.$level，'
                '${toNext <= 0 ? '已满级' : '距下一级${formatReadingDuration(toNext)}'}',
            child: ExcludeSemantics(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(999),
                child: LinearProgressIndicator(
                  value: progress,
                  minHeight: 8,
                  backgroundColor: scheme.primary.withValues(alpha: 0.12),
                  valueColor: AlwaysStoppedAnimation(scheme.primary),
                ),
              ),
            ),
          ),
          const SizedBox(height: MoliSpace.md),
          // 累计浏览完整显示不省略（batch149）：右侧距下一级按
          // 自然宽占位（上限封顶防大字号挤没左侧），左侧拿
          // 剩余宽度，长时长只等比缩小字号，永不出现省略号。
          Row(
            children: [
              Expanded(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    '累计浏览 ${formatReadingDuration(totalSeconds)}',
                    maxLines: 1,
                    softWrap: false,
                    style: MoliType.sans(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: MoliSpace.md),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 180),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerRight,
                  child: Text(
                    toNext <= 0
                        ? '已满级'
                        : '距下一级 ${formatReadingDuration(toNext)}',
                    maxLines: 1,
                    softWrap: false,
                    style: MoliType.sans(
                      fontSize: 14,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 时长页固定分类行（batch144）：全部 / 小说 / 漫画 / 音频 / 视频
/// 五等分，与页签同形。
class _DurationCategoryRow extends StatelessWidget {
  const _DurationCategoryRow({required this.selected, required this.onChanged});

  final String? selected;
  final ValueChanged<String?> onChanged;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    const categories = <(String?, String)>[
      (null, '全部'),
      ('book', '小说'),
      ('comic', '漫画'),
      ('audio', '音频'),
      ('video', '视频'),
    ];
    return Row(
      children: [
        for (final (index, category) in categories.indexed) ...[
          if (index > 0) const SizedBox(width: MoliSpace.sm),
          Expanded(
            child: Semantics(
              button: true,
              selected: selected == category.$1,
              label: category.$2,
              child: ExcludeSemantics(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: selected == category.$1
                        ? scheme.primary
                        : (isDark
                              ? scheme.surfaceContainerHigh
                              : const Color(0xFFDCE7F5)),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Material(
                    color: Colors.transparent,
                    borderRadius: BorderRadius.circular(999),
                    child: InkWell(
                      key: ValueKey('stats-duration-${category.$1 ?? 'all'}'),
                      borderRadius: BorderRadius.circular(999),
                      onTap: () => onChanged(category.$1),
                      child: Container(
                        constraints: const BoxConstraints(
                          minHeight: MoliSpace.touchTarget,
                        ),
                        alignment: Alignment.center,
                        child: Text(
                          category.$2,
                          style: MoliType.sans(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            color: selected == category.$1
                                ? scheme.onPrimary
                                : scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

class _TabRow extends StatelessWidget {
  const _TabRow({required this.tab, required this.onChanged});

  final _StatsTab tab;
  final ValueChanged<_StatsTab> onChanged;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    const labels = {
      _StatsTab.overview: '概览',
      _StatsTab.trend: '趋势',
      _StatsTab.duration: '时长',
      _StatsTab.footprint: '足迹',
    };
    return Row(
      children: [
        for (final entry in labels.entries) ...[
          if (entry.key != _StatsTab.overview)
            const SizedBox(width: MoliSpace.sm),
          Expanded(
            child: Semantics(
              button: true,
              selected: tab == entry.key,
              label: entry.value,
              child: ExcludeSemantics(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: tab == entry.key
                        ? scheme.primary
                        : (isDark
                              ? scheme.surfaceContainerHigh
                              : const Color(0xFFDCE7F5)),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Material(
                    color: Colors.transparent,
                    borderRadius: BorderRadius.circular(999),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(999),
                      onTap: () => onChanged(entry.key),
                      child: Container(
                        constraints: const BoxConstraints(
                          minHeight: MoliSpace.touchTarget,
                        ),
                        alignment: Alignment.center,
                        child: Text(
                          entry.value,
                          style: MoliType.sans(
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                            color: tab == entry.key
                                ? scheme.onPrimary
                                : scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

class _OverviewCard extends StatelessWidget {
  const _OverviewCard({
    required this.icon,
    required this.label,
    required this.value,
  });

  final IconData icon;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      container: true,
      label: '$label$value',
      child: ExcludeSemantics(
        child: _Card(
          padding: const EdgeInsets.all(MoliSpace.lg),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(icon, size: 20, color: scheme.primary),
                  const SizedBox(width: MoliSpace.sm),
                  Flexible(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: MoliType.sans(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: MoliSpace.md),
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(
                  value,
                  maxLines: 1,
                  style: MoliType.serif(
                    fontSize: 30,
                    fontWeight: FontWeight.w800,
                    height: 1.15,
                    color: scheme.onSurface,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ExcerptCard extends StatelessWidget {
  const _ExcerptCard({required this.snapshot});

  final ReadingStatsSnapshot snapshot;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    Widget cell(String label, int count) => Expanded(
      child: Column(
        children: [
          Text(
            '$count',
            style: MoliType.serif(
              fontSize: 26,
              fontWeight: FontWeight.w800,
              color: scheme.onSurface,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            label,
            style: MoliType.sans(fontSize: 13, color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
    return Semantics(
      container: true,
      label:
          '划线${snapshot.highlightCount}条，笔记${snapshot.noteCount}条，'
          '书签${snapshot.bookmarkCount}条',
      child: ExcludeSemantics(
        child: _Card(
          child: Row(
            children: [
              cell('划线', snapshot.highlightCount),
              SizedBox(
                height: 44,
                child: VerticalDivider(
                  width: 1,
                  thickness: 0.8,
                  color: scheme.outlineVariant,
                ),
              ),
              cell('笔记', snapshot.noteCount),
              SizedBox(
                height: 44,
                child: VerticalDivider(
                  width: 1,
                  thickness: 0.8,
                  color: scheme.outlineVariant,
                ),
              ),
              cell('书签', snapshot.bookmarkCount),
            ],
          ),
        ),
      ),
    );
  }
}

class _BookDurationRow extends StatelessWidget {
  const _BookDurationRow({
    required this.item,
    required this.totalSeconds,
    this.onTap,
    this.onLongPress,
  });

  final _BookDuration item;
  final int totalSeconds;

  /// 点整行进阅读页；null 时无操作。
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final fraction = totalSeconds > 0
        ? (item.seconds / totalSeconds).clamp(0.0, 1.0)
        : 0.0;
    final percent = (fraction * 100).toStringAsFixed(fraction < 0.1 ? 1 : 0);
    // 书名/作者限宽在中间列内，超长横向滑动看全名，不挤压右侧
    // 时长。横向拖动归滚动视图，轻点仍落到整行 InkWell 进阅读。
    Widget marquee(String text, TextStyle style, {Key? key}) {
      return SingleChildScrollView(
        key: key,
        scrollDirection: Axis.horizontal,
        child: Text(text, maxLines: 1, softWrap: false, style: style),
      );
    }

    return Semantics(
      container: true,
      button: onTap != null,
      label:
          '${item.book.title}，${item.book.author}，'
          '浏览${formatReadingDuration(item.seconds)}，占该分类时长$percent%'
          '${onTap != null ? '，点按打开阅读' : ''}',
      onTap: onTap,
      child: ExcludeSemantics(
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            key: ValueKey('stats-book-row-${item.book.id}'),
            onTap: onTap,
            onLongPress: onLongPress,
            borderRadius: BorderRadius.circular(12),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: MoliSpace.md),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 44,
                    height: 62,
                    // 落库封面优先；没有则按扩展封面 URL 现取
                    // （batch260，未入宝藏条目此前无图）。
                    child: item.coverBytes != null || item.book.coverUrl == null
                        ? BookCover(
                            title: item.book.title,
                            author: item.book.author,
                            seed: item.book.id,
                            imageBytes: item.coverBytes,
                            borderRadius: BorderRadius.circular(6),
                            shadows: const [],
                          )
                        : ClipRRect(
                            borderRadius: BorderRadius.circular(6),
                            child: ExtensionCoverImage(
                              url: item.book.coverUrl,
                              width: 44,
                              height: 62,
                              cacheWidth: 132,
                              decrypt: ExtensionImageDecrypt.tryParse(
                                item.book.coverDecrypt,
                              ),
                              fallback: BookCover(
                                title: item.book.title,
                                author: item.book.author,
                                seed: item.book.id,
                                borderRadius: BorderRadius.circular(6),
                                shadows: const [],
                              ),
                            ),
                          ),
                  ),
                  const SizedBox(width: MoliSpace.md),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        marquee(
                          item.book.title,
                          MoliType.sans(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            color: scheme.onSurface,
                          ),
                          key: ValueKey('stats-book-title-${item.book.id}'),
                        ),
                        const SizedBox(height: 2),
                        marquee(
                          item.book.author,
                          MoliType.sans(
                            fontSize: 12.5,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: MoliSpace.sm),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(999),
                          child: LinearProgressIndicator(
                            value: fraction,
                            minHeight: 4,
                            backgroundColor: scheme.primary.withValues(
                              alpha: 0.12,
                            ),
                            valueColor: AlwaysStoppedAnimation(scheme.primary),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: MoliSpace.md),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(
                        formatReadingDuration(item.seconds),
                        style: MoliType.serif(
                          fontSize: 16,
                          fontWeight: FontWeight.w800,
                          color: scheme.onSurface,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '$percent%',
                        style: MoliType.sans(
                          fontSize: 12,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 足迹热力图：近 15 周。不带月份标签（每月周数/天数不一，
/// 月份与周列对不齐看着乱），只按周列统计；左侧星期标签
/// （一三五日）、今天描边、点按某格在图下方读出日期与时长。
class _HeatmapCard extends StatefulWidget {
  const _HeatmapCard({required this.snapshot});

  final ReadingStatsSnapshot snapshot;

  @override
  State<_HeatmapCard> createState() => _HeatmapCardState();
}

class _HeatmapCardState extends State<_HeatmapCard> {
  DateTime? _selectedDay;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final snapshot = widget.snapshot;
    final today = DateTime.now();
    final todayDate = statsDay(today);
    final weeks = statsHeatmapWeeks(today, weeks: 15);
    final longest = statsLongestStreak(snapshot.byDay);
    final streak = statsCurrentStreak(snapshot.byDay, today);
    final best = statsBestDay(snapshot.byDay);
    final monthDays = snapshot.byDay.entries
        .where(
          (entry) =>
              entry.key.year == today.year &&
              entry.key.month == today.month &&
              entry.value > 0,
        )
        .length;
    // 未读是明确的浅灰蓝，和「无记录/未来」的空白区分开；
    // 读得越多蓝越深，共 5 档。色阶用显式色值拉开相邻档差距
    // （透明度叠白/叠深卡时相邻档太接近，肉眼难辨）：
    // 浅色从近白的浅蓝一路压到 accentDeep，深色从发丝色
    // 一路提到 nightHighlight，最高档最醒目。
    final levelColors = isDark
        ? const <Color>[
            Color(0xFF22314A),
            Color(0xFF2E4F86),
            Color(0xFF3D6FB8),
            Color(0xFF5B93E8),
            Color(0xFFA9C8FF),
          ]
        : const <Color>[
            Color(0xFFDCE8F7),
            Color(0xFFA9C8F5),
            Color(0xFF6FA3EE),
            Color(0xFF2E78E6),
            Color(0xFF0F4FB8),
          ];

    final selected = _selectedDay;
    final String selectedText;
    if (selected == null) {
      selectedText = '点按格子，查看某一天的浏览时长';
    } else {
      final seconds = snapshot.byDay[selected] ?? 0;
      final isToday = selected == todayDate;
      final dateLabel =
          '${selected.year}年${selected.month}月${selected.day}日'
          '${isToday ? '（今天）' : ''}';
      selectedText = seconds > 0
          ? '$dateLabel · ${formatReadingDuration(seconds)}'
          : '$dateLabel · 未阅读';
    }

    final semantics = best == null
        ? '阅读足迹，近15周暂无阅读日记录。$selectedText'
        : '阅读足迹，近15周。连续阅读$streak天，本月阅读$monthDays天，'
              '最长连续$longest天，最佳单日${best.day.month}月${best.day.day}日，'
              '读了${formatReadingDuration(best.seconds)}。$selectedText';

    // 2×2 小结：一行四列太挤、最佳单日会被截断，改两列两行，
    // 每格大数字+完整标签。
    Widget summary(String label, String value) => Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            value,
            maxLines: 1,
            style: MoliType.serif(
              fontSize: 24,
              fontWeight: FontWeight.w800,
              color: scheme.onSurface,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            label,
            maxLines: 1,
            style: MoliType.sans(
              fontSize: 12.5,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );

    return _Card(
      child: Semantics(
        container: true,
        label: semantics,
        child: ExcludeSemantics(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              LayoutBuilder(
                builder: (context, constraints) {
                  const weekdayWidth = 20.0;
                  final chartWidth = constraints.maxWidth - weekdayWidth;
                  final slot = chartWidth / weeks.length;
                  final chartHeight = slot * 7;
                  final labelStyle = MoliType.sans(
                    fontSize: 10.5,
                    color: scheme.onSurfaceVariant,
                  );
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        width: weekdayWidth,
                        child: Column(
                          children: [
                            for (var row = 0; row < 7; row++)
                              SizedBox(
                                height: slot,
                                child: Align(
                                  alignment: Alignment.centerLeft,
                                  child: Text(
                                    // 一三五日，避免七行标签挤在一起。
                                    const {0, 2, 4, 6}.contains(row)
                                        ? _weekdayLabels[row]
                                        : '',
                                    style: labelStyle,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                      Expanded(
                        child: GestureDetector(
                          key: const ValueKey('stats-heatmap-chart'),
                          behavior: HitTestBehavior.opaque,
                          onTapDown: (details) {
                            final column = (details.localPosition.dx / slot)
                                .floor()
                                .clamp(0, weeks.length - 1);
                            final row = (details.localPosition.dy / slot)
                                .floor()
                                .clamp(0, 6);
                            final day = weeks[column][row];
                            if (day.isAfter(todayDate)) return;
                            setState(() => _selectedDay = day);
                          },
                          child: RepaintBoundary(
                            child: CustomPaint(
                              size: Size(chartWidth, chartHeight),
                              painter: _HeatmapPainter(
                                weeks: weeks,
                                byDay: snapshot.byDay,
                                today: todayDate,
                                selectedDay: selected,
                                levelColors: levelColors,
                                outlineColor: scheme.onSurface,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),
              const SizedBox(height: MoliSpace.md),
              Text(
                selectedText,
                key: const ValueKey('stats-heatmap-selected'),
                style: MoliType.sans(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurface,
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
                      width: 11,
                      height: 11,
                      decoration: BoxDecoration(
                        color: color,
                        borderRadius: BorderRadius.circular(3),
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
                    '近 15 周 · 每格一天',
                    style: MoliType.sans(
                      fontSize: 11,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: MoliSpace.lg),
              Divider(height: 1, thickness: 0.8, color: scheme.outlineVariant),
              const SizedBox(height: MoliSpace.lg),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  summary('连续阅读', '$streak 天'),
                  const SizedBox(width: MoliSpace.lg),
                  summary('本月阅读', '$monthDays 天'),
                ],
              ),
              const SizedBox(height: MoliSpace.lg),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  summary('最长连续', '$longest 天'),
                  const SizedBox(width: MoliSpace.lg),
                  summary(
                    best == null
                        ? '最佳单日'
                        : '最佳单日 · ${best.day.month}月${best.day.day}日',
                    best == null ? '—' : formatReadingDuration(best.seconds),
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

class _EmptyHint extends StatelessWidget {
  const _EmptyHint({required this.onGoShelf});

  final VoidCallback? onGoShelf;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return _Card(
      child: Column(
        children: [
          Text(
            '还没有阅读记录',
            style: MoliType.serif(
              fontSize: 18,
              fontWeight: FontWeight.w700,
              color: scheme.onSurface,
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
    );
  }
}

/// Edit nickname + avatar: preset grid, gallery import, save.
class _ProfileEditorSheet extends StatefulWidget {
  const _ProfileEditorSheet({required this.profile});

  final StatsProfile profile;

  @override
  State<_ProfileEditorSheet> createState() => _ProfileEditorSheetState();
}

class _ProfileEditorSheetState extends State<_ProfileEditorSheet> {
  late final TextEditingController _nameController;
  late StatsProfile _draft;
  bool _picking = false;

  @override
  void initState() {
    super.initState();
    _draft = widget.profile;
    _nameController = TextEditingController(text: widget.profile.name);
  }

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  Future<void> _pickFromGallery() async {
    if (_picking) return;
    setState(() => _picking = true);
    try {
      final encoded = await pickAvatarImageBase64();
      if (!mounted) return;
      if (encoded != null) {
        setState(() => _draft = _draft.copyWith(avatarImageBase64: encoded));
      }
    } on AvatarPickException catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(error.message)));
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('图片导入失败，请稍后再试。')));
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  void _save() {
    final name = _nameController.text.trim();
    Navigator.of(
      context,
    ).pop(_draft.copyWith(name: name.isEmpty ? statsProfileDefaultName : name));
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        MoliSpace.xl,
        MoliSpace.sm,
        MoliSpace.xl,
        MoliSpace.xl,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '编辑资料',
              style: MoliType.serif(
                fontSize: 20,
                fontWeight: FontWeight.w800,
                color: scheme.onSurface,
              ),
            ),
            const SizedBox(height: MoliSpace.lg),
            Center(child: StatsAvatar(profile: _draft, size: 84)),
            const SizedBox(height: MoliSpace.lg),
            TextField(
              controller: _nameController,
              maxLength: 20,
              textInputAction: TextInputAction.done,
              decoration: const InputDecoration(
                labelText: '昵称',
                hintText: statsProfileDefaultName,
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: MoliSpace.md),
            Text(
              '默认头像',
              style: MoliType.sans(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: MoliSpace.md),
            Wrap(
              spacing: MoliSpace.md,
              runSpacing: MoliSpace.md,
              children: [
                for (final preset in statsAvatarPresets)
                  Semantics(
                    button: true,
                    selected:
                        !_draft.hasCustomImage && _draft.avatarId == preset.id,
                    label: '头像：${preset.label}',
                    child: InkWell(
                      customBorder: const CircleBorder(),
                      onTap: () => setState(
                        () => _draft = _draft.copyWith(
                          avatarId: preset.id,
                          clearImage: true,
                        ),
                      ),
                      child: Container(
                        padding: const EdgeInsets.all(3),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          border: Border.all(
                            color:
                                !_draft.hasCustomImage &&
                                    _draft.avatarId == preset.id
                                ? scheme.primary
                                : Colors.transparent,
                            width: 2.5,
                          ),
                        ),
                        child: StatsAvatar(
                          profile: StatsProfile(avatarId: preset.id),
                          size: 52,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: MoliSpace.lg),
            OutlinedButton.icon(
              onPressed: _picking ? null : _pickFromGallery,
              icon: const Icon(Icons.photo_library_rounded),
              label: Text(_picking ? '正在导入…' : '从相册导入头像'),
              style: OutlinedButton.styleFrom(
                minimumSize: const Size(0, MoliSpace.touchTarget),
              ),
            ),
            const SizedBox(height: MoliSpace.md),
            FilledButton(
              onPressed: _save,
              style: FilledButton.styleFrom(
                minimumSize: const Size(0, MoliSpace.touchTarget),
              ),
              child: const Text('保存'),
            ),
          ],
        ),
      ),
    );
  }
}

class _LoadingPlaceholder extends StatelessWidget {
  const _LoadingPlaceholder();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    Widget block(double height) => DecoratedBox(
      decoration: BoxDecoration(
        color: scheme.primary.withValues(alpha: 0.065),
        borderRadius: BorderRadius.circular(24),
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
            block(168),
            const SizedBox(height: MoliSpace.lg),
            block(48),
            const SizedBox(height: MoliSpace.lg),
            block(220),
          ],
        ),
      ),
    );
  }
}

class _ErrorCard extends StatelessWidget {
  const _ErrorCard({required this.onRetry});

  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return _Card(
      padding: const EdgeInsets.symmetric(
        horizontal: MoliSpace.lg,
        vertical: 36,
      ),
      child: Column(
        children: [
          Container(
            width: 72,
            height: 72,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: scheme.primary.withValues(alpha: 0.08),
              shape: BoxShape.circle,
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
    );
  }
}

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
          ? 4.0
          : math.max(
              12.0,
              math.min(size.height, value / scaleSeconds * size.height),
            );
      final color = value <= 0
          ? accent.withValues(alpha: isDark ? 0.3 : 0.25)
          : (i == todayIndex || i == selectedIndex)
          ? accent
          : accent.withValues(alpha: isDark ? 0.7 : 0.62);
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

/// left blank, so the grid never invents a past.

class _HeatmapPainter extends CustomPainter {
  const _HeatmapPainter({
    required this.weeks,
    required this.byDay,
    required this.today,
    required this.selectedDay,
    required this.levelColors,
    required this.outlineColor,
  });

  final List<List<DateTime>> weeks;
  final Map<DateTime, int> byDay;
  final DateTime today;
  final DateTime? selectedDay;
  final List<Color> levelColors;
  final Color outlineColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (weeks.isEmpty) return;
    final slot = size.width / weeks.length;
    const gap = 3.0;
    final cell = slot - gap;
    final radius = Radius.circular(math.min(5.0, cell * 0.3));
    final paint = Paint();
    for (var column = 0; column < weeks.length; column++) {
      for (var row = 0; row < weeks[column].length; row++) {
        final day = weeks[column][row];
        if (day.isAfter(today)) continue;
        final rect = Rect.fromLTWH(
          column * slot + gap / 2,
          row * slot + gap / 2,
          cell,
          cell,
        );
        final rrect = RRect.fromRectAndRadius(rect, radius);
        // Every past day gets a cell: unread days use the pale
        // level-0 fill so the grid is always visible against the
        // white card, even with almost no data.
        paint.color = levelColors[statsHeatLevel(byDay[day] ?? 0)];
        canvas.drawRRect(rrect, paint);
        if (day == today || day == selectedDay) {
          canvas.drawRRect(
            rrect.deflate(0.75),
            Paint()
              ..style = PaintingStyle.stroke
              ..strokeWidth = day == selectedDay ? 2 : 1.5
              ..color = outlineColor.withValues(
                alpha: day == selectedDay ? 0.9 : 0.55,
              ),
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(_HeatmapPainter oldDelegate) =>
      oldDelegate.weeks != weeks ||
      oldDelegate.byDay != byDay ||
      oldDelegate.today != today ||
      oldDelegate.selectedDay != selectedDay ||
      oldDelegate.levelColors != levelColors ||
      oldDelegate.outlineColor != outlineColor;
}
