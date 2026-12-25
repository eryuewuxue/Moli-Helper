import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';

import '../../core/app_theme.dart';
import '../../core/duration_format.dart';
import '../../data/library_repository.dart';
import '../../data/reading_stats.dart';
import '../../widgets/book_cover.dart';
import '../../widgets/edge_blur_band.dart';
import '../../widgets/moli_dialog.dart';
import '../../widgets/moli_mark.dart';
import '../../widgets/moli_masthead.dart';
import '../../widgets/moli_snackbar.dart';

const statsNicknameSettingKey = 'stats_profile_nickname_v1';
const statsAvatarSettingKey = 'stats_profile_avatar_v1';
const statsAvatarImageSettingKey = 'stats_profile_avatar_image_v1';

Uint8List? _decodeAvatarImage(String? encoded) {
  if (encoded == null || encoded.isEmpty) return null;
  try {
    final bytes = base64Decode(encoded);
    return bytes.isEmpty ? null : bytes;
  } catch (_) {
    return null;
  }
}

const _avatarStyles = <({IconData icon, Color background, Color foreground})>[
  (
    icon: Icons.auto_stories_rounded,
    background: Color(0xFF1565E8),
    foreground: Colors.white,
  ),
  (
    icon: Icons.local_florist_rounded,
    background: Color(0xFFE8C6D1),
    foreground: Color(0xFF713A4B),
  ),
  (
    icon: Icons.nightlight_round,
    background: Color(0xFF334155),
    foreground: Color(0xFFFFE3A3),
  ),
  (
    icon: Icons.eco_rounded,
    background: Color(0xFFD5E8D4),
    foreground: Color(0xFF2F6F55),
  ),
  (
    icon: Icons.water_drop_rounded,
    background: Color(0xFFD6E8F7),
    foreground: Color(0xFF225D8A),
  ),
  (
    icon: Icons.wb_sunny_rounded,
    background: Color(0xFFFFE8B8),
    foreground: Color(0xFF9A6512),
  ),
];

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
/// Shell language matches the shelf: paper backdrop, solid
/// cards, [EdgeBlurBand] top/bottom at the shelf's heights with
/// blur suspended while scrolling and fading back once the
/// scroll settles. No entrance animation, no ticker of its own —
/// the root-page fade in the shell is the only motion, and the
/// charts are static [CustomPaint]s.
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
  List<BookShelfItem> _items = const [];
  bool _loading = true;
  bool _failed = false;
  int _loadGeneration = 0;
  String _nickname = '读友';
  int _avatar = 0;
  Uint8List? _avatarBytes;
  Map<int, Uint8List> _covers = const {};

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
      final values = await Future.wait<Object?>([
        widget.repository.readingStats(),
        widget.repository.listShelf(),
        widget.repository.getSetting(statsNicknameSettingKey),
        widget.repository.getSetting(statsAvatarSettingKey),
        widget.repository.getSetting(statsAvatarImageSettingKey),
      ]);
      if (!mounted || generation != _loadGeneration) return;
      final savedName = values[2] as String?;
      final savedAvatar = int.tryParse((values[3] as String?) ?? '') ?? 0;
      final shelfItems = values[1] as List<BookShelfItem>;
      final coverIds = <int>{
        for (final item in shelfItems)
          if (item.book.coverAssetId != null) item.book.coverAssetId!,
      }.toList();
      var covers = const <int, Uint8List>{};
      if (coverIds.isNotEmpty) {
        try {
          covers = await widget.repository.getAssetBytesForIds(coverIds);
        } catch (_) {
          // Covers are optional artwork; generated covers remain available.
        }
      }
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _snapshot = values[0] as ReadingStatsSnapshot;
        _items = shelfItems;
        _covers = covers;
        _nickname = savedName != null && savedName.trim().isNotEmpty
            ? savedName.trim()
            : '读友';
        _avatar = savedAvatar.clamp(0, _avatarStyles.length - 1);
        _avatarBytes = _decodeAvatarImage(values[4] as String?);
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

  Future<Uint8List?> _pickAvatarImage() async {
    try {
      final file = await openFile(
        acceptedTypeGroups: const [
          XTypeGroup(
            label: '图片',
            mimeTypes: [
              'image/png',
              'image/jpeg',
              'image/webp',
              'image/gif',
              'image/bmp',
            ],
          ),
        ],
      );
      if (file == null) return null;
      final bytes = await file.readAsBytes();
      if (bytes.isEmpty || bytes.length > 4 * 1024 * 1024) {
        if (mounted) showMoliSnackBar(context, '请选择 4MB 以内的图片');
        return null;
      }
      final codec = await ui.instantiateImageCodec(bytes);
      try {
        final frame = await codec.getNextFrame();
        final valid = frame.image.width > 0 && frame.image.height > 0;
        frame.image.dispose();
        if (!valid) return null;
      } finally {
        codec.dispose();
      }
      return bytes;
    } catch (_) {
      if (mounted) showMoliSnackBar(context, '无法读取这张图片，请换一张');
      return null;
    }
  }

  Future<void> _editProfile() async {
    final controller = TextEditingController(text: _nickname);
    var chosen = _avatar;
    Uint8List? chosenBytes = _avatarBytes;
    final draft =
        await showMoliDialog<
          ({String name, int avatar, Uint8List? avatarBytes})
        >(
          context: context,
          builder: (dialogContext) {
            final scheme = Theme.of(dialogContext).colorScheme;
            return StatefulBuilder(
              builder: (context, setDialogState) => AlertDialog(
                title: const Text('编辑阅读名片'),
                content: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      TextField(
                        controller: controller,
                        autofocus: true,
                        maxLength: 12,
                        textInputAction: TextInputAction.done,
                        decoration: const InputDecoration(
                          labelText: '昵称',
                          counterText: '',
                        ),
                      ),
                      const SizedBox(height: 18),
                      Text(
                        '头像',
                        style: TextStyle(color: scheme.onSurfaceVariant),
                      ),
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 12,
                        runSpacing: 12,
                        children: [
                          _GalleryAvatarChoice(
                            key: const ValueKey('stats-avatar-gallery'),
                            imageBytes: chosenBytes,
                            selected: chosenBytes != null,
                            onTap: () async {
                              final picked = await _pickAvatarImage();
                              if (picked == null ||
                                  !mounted ||
                                  !dialogContext.mounted) {
                                return;
                              }
                              setDialogState(() {
                                chosenBytes = picked;
                                chosen = 0;
                              });
                            },
                          ),
                          for (var i = 0; i < _avatarStyles.length; i++)
                            _AvatarChoice(
                              key: ValueKey('stats-avatar-$i'),
                              style: _avatarStyles[i],
                              selected: chosenBytes == null && i == chosen,
                              onTap: () => setDialogState(() {
                                chosen = i;
                                chosenBytes = null;
                              }),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(dialogContext),
                    child: const Text('取消'),
                  ),
                  FilledButton(
                    key: const ValueKey('stats-profile-save'),
                    onPressed: () => Navigator.pop(dialogContext, (
                      name: controller.text.trim(),
                      avatar: chosen,
                      avatarBytes: chosenBytes,
                    )),
                    child: const Text('保存'),
                  ),
                ],
              ),
            );
          },
        );
    controller.dispose();
    if (draft == null || !mounted) return;
    final name = draft.name.isEmpty ? '读友' : draft.name;
    setState(() {
      _nickname = name;
      _avatar = draft.avatar;
      _avatarBytes = draft.avatarBytes;
    });
    try {
      final image = draft.avatarBytes;
      await Future.wait([
        widget.repository.setSetting(statsNicknameSettingKey, name),
        widget.repository.setSetting(
          statsAvatarSettingKey,
          draft.avatar.toString(),
        ),
        widget.repository.setSetting(
          statsAvatarImageSettingKey,
          image == null ? '' : base64Encode(image),
        ),
      ]);
    } catch (_) {
      // The name is already updated on screen; the next save can retry.
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final semantic = MoliSemanticColors.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final insets = MediaQuery.paddingOf(context);
    final width = MediaQuery.sizeOf(context).width;
    final margin = MoliSpace.pageMarginFor(width);

    return Material(
      color: scheme.surface,
      child: Stack(
        children: [
          // The shelf's backdrop: paper melting into the
          // container tint, so the root fade has no colour seam.
          Positioned.fill(
            child: ExcludeSemantics(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [semantic.paper, scheme.surfaceContainer],
                  ),
                ),
              ),
            ),
          ),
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
          _FocusCard(
            snapshot: snapshot,
            wide: width >= 700,
            nickname: _nickname,
            avatar: _avatar,
            avatarBytes: _avatarBytes,
            onEdit: _editProfile,
          ),
          const SizedBox(height: MoliSpace.xl),
          _OverviewSection(snapshot: snapshot),
          const SizedBox(height: MoliSpace.xl),
          _BookTimes(
            snapshot: snapshot,
            items: _items,
            covers: _covers,
            onGoShelf: widget.onGoShelf,
          ),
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
        padding: const EdgeInsets.all(MoliSpace.lg),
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

/// One grouped section: serif title + overline above a solid
/// card — the settings page's group language, shared by every
/// block on this page.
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
    final semantic = MoliSemanticColors.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: MoliSpace.xs),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Semantics(
                header: true,
                child: Text(
                  title,
                  style: MoliType.serif(
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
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
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: MoliSpace.md),
        DecoratedBox(
          decoration: BoxDecoration(
            color: semantic.card,
            borderRadius: MoliRadius.mediumBorder,
            border: Border.all(color: semantic.hairline),
            boxShadow: MoliShadow.card(Theme.of(context).brightness),
          ),
          child: ClipRRect(borderRadius: MoliRadius.mediumBorder, child: child),
        ),
      ],
    );
  }
}

/// One figure in a three-cell row: accent tick, serif value,
/// quiet label — the settings page's old _StatCell language,
/// moved here with the statistics themselves.
class _StatCell extends StatelessWidget {
  const _StatCell({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final semantic = MoliSemanticColors.of(context);
    return Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(width: 16, height: 2, color: semantic.accent),
          const SizedBox(height: MoliSpace.sm),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: MoliType.serif(
              fontSize: 19,
              fontWeight: FontWeight.w700,
              color: scheme.onSurface,
            ),
          ),
          const SizedBox(height: MoliSpace.xs),
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: MoliType.sans(fontSize: 12, color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}

/// 今日焦点卡： the shelf continue card's blue gradient, radius
/// and watermark. It also carries the reader's editable profile
/// and level progress, while today's minutes remain the one big
/// number. The week dots are display only.
class _FocusCard extends StatelessWidget {
  const _FocusCard({
    required this.snapshot,
    required this.wide,
    required this.nickname,
    required this.avatar,
    required this.avatarBytes,
    required this.onEdit,
  });

  final ReadingStatsSnapshot snapshot;
  final bool wide;
  final String nickname;
  final int avatar;
  final Uint8List? avatarBytes;
  final VoidCallback onEdit;

  @override
  Widget build(BuildContext context) {
    final semantic = MoliSemanticColors.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final today = DateTime.now();
    final todaySeconds = statsSecondsOn(snapshot.byDay, today);
    final streak = statsCurrentStreak(snapshot.byDay, today);
    final weekDays = statsWeekDays(today);
    final weekSeconds = weekDays.fold(
      0,
      (sum, day) => sum + statsSecondsOn(snapshot.byDay, day),
    );
    final radius = BorderRadius.circular(wide ? MoliRadius.large : 26);
    const ink = MoliColors.card;
    final soft = isDark ? semantic.highlight : MoliColors.accentSoft;
    final level = statsLevelFor(snapshot.totalSeconds);
    final progress = statsLevelProgress(snapshot.totalSeconds);
    final remaining = statsSecondsToNextLevel(snapshot.totalSeconds);
    final avatarStyle = _avatarStyles[avatar];
    final imageBytes = avatarBytes;
    Widget fallbackAvatar() => ColoredBox(
      color: avatarStyle.background,
      child: Icon(avatarStyle.icon, size: 23, color: avatarStyle.foreground),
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
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: radius,
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: isDark
                ? const [MoliColors.nightAccentSoft, MoliColors.nightCard]
                : const [MoliColors.accent, MoliColors.accentDeep],
          ),
          boxShadow: [
            BoxShadow(
              color: MoliColors.accent.withValues(alpha: 0.22),
              blurRadius: 28,
              offset: const Offset(0, 15),
              spreadRadius: -10,
            ),
          ],
        ),
        child: ClipRRect(
          borderRadius: radius,
          child: Stack(
            children: [
              Positioned(
                right: -34,
                top: -58,
                child: IgnorePointer(
                  child: MoliMark(
                    size: wide ? 250 : 180,
                    foreground: MoliColors.card.withValues(alpha: 0.07),
                  ),
                ),
              ),
              ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 148),
                child: Padding(
                  padding: EdgeInsets.all(wide ? 26 : MoliSpace.lg),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Row(
                        children: [
                          Container(
                            width: 52,
                            height: 52,
                            padding: const EdgeInsets.all(2),
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: MoliColors.card.withValues(alpha: 0.55),
                              ),
                            ),
                            child: ClipOval(
                              child: SizedBox(
                                width: 46,
                                height: 46,
                                child: imageBytes == null
                                    ? fallbackAvatar()
                                    : Image.memory(
                                        imageBytes,
                                        width: 46,
                                        height: 46,
                                        fit: BoxFit.cover,
                                        gaplessPlayback: true,
                                        errorBuilder: (_, _, _) =>
                                            fallbackAvatar(),
                                      ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  nickname,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: MoliType.serif(
                                    fontSize: 22,
                                    fontWeight: FontWeight.w700,
                                    height: 1.2,
                                    color: ink,
                                  ),
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  'Lv.$level · ${statsLevelTitle(level)}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: MoliType.sans(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                    color: soft,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 4),
                          IconButton(
                            key: const ValueKey('stats-profile-edit'),
                            tooltip: '编辑头像和昵称',
                            onPressed: onEdit,
                            icon: const Icon(Icons.edit_outlined, size: 20),
                            color: ink,
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(4),
                        child: LinearProgressIndicator(
                          value: progress,
                          minHeight: 4,
                          color: ink,
                          backgroundColor: MoliColors.card.withValues(
                            alpha: 0.2,
                          ),
                        ),
                      ),
                      const SizedBox(height: 7),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: Text(
                              'Lv.$level / $statsMaxLevel',
                              style: MoliType.sans(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                                color: soft,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              remaining == 0
                                  ? '已满级'
                                  : '距下一级 ${formatReadingDuration(remaining)}',
                              textAlign: TextAlign.right,
                              style: MoliType.sans(fontSize: 12.5, color: soft),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: MoliSpace.lg),
                      Container(
                        height: 1,
                        color: MoliColors.card.withValues(alpha: 0.16),
                      ),
                      const SizedBox(height: MoliSpace.lg),
                      Row(
                        children: [
                          Container(
                            width: 5,
                            height: 5,
                            decoration: const BoxDecoration(
                              color: MoliColors.nightHighlight,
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
                                fontSize: 9.5,
                                color: soft,
                                letterSpacing: 1.9,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: MoliSpace.sm),
                      Text(
                        formatReadingDuration(todaySeconds),
                        style: MoliType.serif(
                          fontSize: 40,
                          fontWeight: FontWeight.w700,
                          color: ink,
                          height: 1.15,
                          letterSpacing: 0.8,
                        ),
                      ),
                      const SizedBox(height: MoliSpace.sm),
                      Text(
                        detail,
                        style: MoliType.sans(
                          fontSize: 13,
                          color: soft,
                          height: 1.5,
                        ),
                      ),
                      const SizedBox(height: MoliSpace.lg),
                      Wrap(
                        spacing: MoliSpace.lg,
                        runSpacing: MoliSpace.sm,
                        children: [
                          for (final day in weekDays)
                            _WeekDot(
                              label: _weekdayLabels[day.weekday - 1],
                              read: statsSecondsOn(snapshot.byDay, day) > 0,
                              isToday: statsDay(day) == statsDay(today),
                              soft: soft,
                            ),
                        ],
                      ),
                    ],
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

class _WeekDot extends StatelessWidget {
  const _WeekDot({
    required this.label,
    required this.read,
    required this.isToday,
    required this.soft,
  });

  final String label;
  final bool read;
  final bool isToday;
  final Color soft;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: read
                ? MoliColors.card
                : MoliColors.card.withValues(alpha: isToday ? 0 : 0.3),
            border: isToday && !read
                ? Border.all(color: MoliColors.card, width: 1.5)
                : null,
          ),
        ),
        const SizedBox(height: MoliSpace.xs),
        Text(
          label,
          style: MoliType.sans(
            fontSize: 11,
            fontWeight: isToday ? FontWeight.w700 : FontWeight.w500,
            color: isToday ? MoliColors.card : soft,
          ),
        ),
      ],
    );
  }
}

/// 阅读时长： every book with recorded reading time, kept in the
/// same paper cards as the rest of the restored statistics page.
class _BookTimes extends StatelessWidget {
  const _BookTimes({
    required this.snapshot,
    required this.items,
    required this.covers,
    required this.onGoShelf,
  });

  final ReadingStatsSnapshot snapshot;
  final List<BookShelfItem> items;
  final Map<int, Uint8List> covers;
  final VoidCallback? onGoShelf;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final semantic = MoliSemanticColors.of(context);
    final byId = {for (final item in items) item.book.id: item};
    final rows = <({BookShelfItem item, int seconds})>[];
    for (final entry in snapshot.byBook.entries) {
      final item = byId[entry.key];
      if (item != null && entry.value > 0) {
        rows.add((item: item, seconds: entry.value));
      }
    }
    rows.sort((a, b) => b.seconds.compareTo(a.seconds));
    if (rows.isEmpty) return const SizedBox.shrink();
    final maxSeconds = rows.first.seconds;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Section(
          overline: 'BY BOOK',
          title: '阅读时长',
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: MoliSpace.lg),
            child: Column(
              children: [
                for (final (index, row) in rows.indexed) ...[
                  if (index > 0)
                    Divider(
                      height: 1,
                      thickness: 0.8,
                      color: semantic.hairline,
                    ),
                  Material(
                    key: ValueKey('stats-book-time-${row.item.book.id}'),
                    color: Colors.transparent,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      child: LayoutBuilder(
                        builder: (context, constraints) => Row(
                          children: [
                            SizedBox(
                              key: ValueKey(
                                'stats-book-cover-${row.item.book.id}',
                              ),
                              width: 42,
                              height: 63,
                              child: BookCover(
                                title: row.item.book.title,
                                author: row.item.book.author,
                                seed: row.item.book.id,
                                imageBytes: covers[row.item.book.coverAssetId],
                                borderRadius: MoliRadius.smallBorder,
                              ),
                            ),
                            const SizedBox(width: 13),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    row.item.book.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: MoliType.serif(
                                      fontSize: 16,
                                      fontWeight: FontWeight.w700,
                                      color: scheme.onSurface,
                                    ),
                                  ),
                                  const SizedBox(height: 8),
                                  LinearProgressIndicator(
                                    value: row.seconds / maxSeconds,
                                    minHeight: 4,
                                    borderRadius: BorderRadius.zero,
                                    color: semantic.accent,
                                    backgroundColor: semantic.accent.withValues(
                                      alpha: 0.12,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 8),
                            // Durations grow faster than titles: keep the value
                            // in a bounded slot and scale it down instead of
                            // letting it squeeze the title to zero.
                            ConstrainedBox(
                              constraints: BoxConstraints(
                                maxWidth: math.min(
                                  132,
                                  constraints.maxWidth * 0.34,
                                ),
                              ),
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                alignment: Alignment.centerRight,
                                child: Text(
                                  formatReadingDuration(row.seconds),
                                  maxLines: 1,
                                  softWrap: false,
                                  style: MoliType.sans(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                    color: semantic.accent,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: MoliSpace.xl),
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
            padding: const EdgeInsets.all(MoliSpace.lg),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _StatCell(
                  label: '累计阅读',
                  value: formatReadingDuration(snapshot.totalSeconds),
                ),
                _StatCell(label: '累计读完', value: '${snapshot.finishedBooks} 本'),
                _StatCell(label: '阅读天数', value: '$readingDays 天'),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 周 | 月 pills, 48dp tall, in the settings choice-row language.
class _TrendChoice extends StatelessWidget {
  const _TrendChoice({required this.mode, required this.onChanged});

  final _TrendMode mode;
  final ValueChanged<_TrendMode> onChanged;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final semantic = MoliSemanticColors.of(context);
    Widget pill(_TrendMode value, String label, String semanticsLabel) {
      final selected = mode == value;
      return Semantics(
        button: true,
        selected: selected,
        label: semanticsLabel,
        child: ExcludeSemantics(
          child: Material(
            color: selected ? semantic.accentSoft : Colors.transparent,
            shape: StadiumBorder(
              side: BorderSide(
                color: selected ? semantic.accent : semantic.hairline,
                width: selected ? 1.2 : 1,
              ),
            ),
            child: InkWell(
              customBorder: const StadiumBorder(),
              onTap: () => onChanged(value),
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  minWidth: 56,
                  minHeight: MoliSpace.touchTarget,
                ),
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: MoliSpace.md,
                      vertical: MoliSpace.sm,
                    ),
                    child: Text(
                      label,
                      maxLines: 1,
                      style: MoliType.sans(
                        fontSize: 13.5,
                        fontWeight: selected
                            ? FontWeight.w700
                            : FontWeight.w500,
                        color: selected
                            ? scheme.onSurface
                            : scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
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
        pill(_TrendMode.week, '周', '按周查看'),
        const SizedBox(width: MoliSpace.sm),
        pill(_TrendMode.month, '月', '按月查看'),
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
    final semantic = MoliSemanticColors.of(context);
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
                    accent: semantic.accent,
                    isDark: isDark,
                    gridColor: semantic.hairline,
                    stubColor: scheme.onSurfaceVariant,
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
    final semantic = MoliSemanticColors.of(context);
    TextStyle styleFor(DateTime day) {
      final isToday = statsDay(day) == statsDay(today);
      return MoliType.sans(
        fontSize: 11,
        fontWeight: isToday ? FontWeight.w700 : FontWeight.w500,
        color: isToday ? semantic.accent : scheme.onSurfaceVariant,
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
    required this.stubColor,
  });

  final List<int> seconds;
  final int todayIndex;
  final int? selectedIndex;
  final int scaleMinutes;
  final Color accent;
  final bool isDark;
  final Color gridColor;
  final Color stubColor;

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
          ? stubColor.withValues(alpha: 0.38)
          : (i == todayIndex || i == selectedIndex)
          ? accent
          : accent.withValues(alpha: isDark ? 0.55 : 0.42);
      final rect = Rect.fromLTWH(
        centerX - barWidth / 2,
        size.height - height,
        barWidth,
        height,
      );
      canvas.drawRRect(
        RRect.fromRectAndCorners(
          rect,
          topLeft: Radius.circular(math.min(4, barWidth / 2)),
          topRight: Radius.circular(math.min(4, barWidth / 2)),
          bottomLeft: const Radius.circular(1),
          bottomRight: const Radius.circular(1),
        ),
        Paint()..color = color,
      );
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
        oldDelegate.stubColor != stubColor ||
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
    final semantic = MoliSemanticColors.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final today = DateTime.now();
    final weeks = statsHeatmapWeeks(today);
    final earliest = statsEarliestDay(snapshot.byDay);
    final longest = statsLongestStreak(snapshot.byDay);
    final best = statsBestDay(snapshot.byDay);
    final levelColors = <Color>[
      semantic.hairline,
      semantic.accent.withValues(alpha: isDark ? 0.35 : 0.28),
      semantic.accent.withValues(alpha: isDark ? 0.55 : 0.5),
      semantic.accent.withValues(alpha: isDark ? 0.8 : 0.75),
      semantic.accent,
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
            padding: const EdgeInsets.all(MoliSpace.lg),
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
                        width: 12,
                        height: 12,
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
                      '近 26 周 · 每格一天',
                      style: MoliType.sans(
                        fontSize: 11,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: MoliSpace.lg),
                Divider(height: 1, color: semantic.hairline),
                const SizedBox(height: MoliSpace.lg),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _StatCell(label: '最长连续', value: '$longest 天'),
                    _StatCell(
                      label: best == null
                          ? '最佳单日'
                          : '最佳单日 · ${best.day.month}月${best.day.day}日',
                      value: best == null
                          ? '—'
                          : formatReadingDuration(best.seconds),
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
            Radius.circular(cell * 0.3),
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
            padding: const EdgeInsets.all(MoliSpace.lg),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _StatCell(label: '划线', value: '${snapshot.highlightCount} 条'),
                _StatCell(label: '笔记', value: '${snapshot.noteCount} 条'),
                _StatCell(label: '书签', value: '${snapshot.bookmarkCount} 条'),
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
        padding: const EdgeInsets.all(MoliSpace.lg),
        child: Text(
          '阅读统计只保存在这台设备上，不会随数据备份导出，'
          '换机或卸载后不会自动恢复。阅读时每 30 秒记账一次，'
          '切到后台的时间不计入。',
          style: MoliType.sans(
            fontSize: 13,
            height: 1.65,
            color: scheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}

/// First read in flight: still placeholder blocks in the card
/// language — no shimmer, no spinner, nothing ticking.
class _LoadingPlaceholder extends StatelessWidget {
  const _LoadingPlaceholder();

  @override
  Widget build(BuildContext context) {
    final semantic = MoliSemanticColors.of(context);
    Widget block(double height) => DecoratedBox(
      decoration: BoxDecoration(
        color: semantic.card,
        borderRadius: MoliRadius.mediumBorder,
        border: Border.all(color: semantic.hairline),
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

/// No record of any kind yet.
class _EmptyCard extends StatelessWidget {
  const _EmptyCard({required this.onGoShelf});

  final VoidCallback? onGoShelf;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final semantic = MoliSemanticColors.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: semantic.card,
        borderRadius: MoliRadius.mediumBorder,
        border: Border.all(color: semantic.hairline),
        boxShadow: MoliShadow.card(Theme.of(context).brightness),
      ),
      child: Padding(
        padding: const EdgeInsets.all(MoliSpace.xl),
        child: Column(
          children: [
            const MoliMark(size: 64),
            const SizedBox(height: MoliSpace.lg),
            Semantics(
              header: true,
              child: Text(
                '还没有阅读记录',
                style: MoliType.serif(
                  fontSize: 20,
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
    );
  }
}

/// The first read failed: one card, one retry, no fake zeros.
class _ErrorCard extends StatelessWidget {
  const _ErrorCard({required this.onRetry});

  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final semantic = MoliSemanticColors.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: semantic.card,
        borderRadius: MoliRadius.mediumBorder,
        border: Border.all(color: semantic.hairline),
        boxShadow: MoliShadow.card(Theme.of(context).brightness),
      ),
      child: Padding(
        padding: const EdgeInsets.all(MoliSpace.xl),
        child: Column(
          children: [
            Icon(
              Icons.insights_outlined,
              size: 36,
              color: scheme.onSurfaceVariant,
            ),
            const SizedBox(height: MoliSpace.lg),
            Semantics(
              header: true,
              child: Text(
                '统计读取失败',
                style: MoliType.serif(
                  fontSize: 20,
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
    );
  }
}

class _AvatarChoice extends StatelessWidget {
  const _AvatarChoice({
    super.key,
    required this.style,
    required this.selected,
    required this.onTap,
  });

  final ({IconData icon, Color background, Color foreground}) style;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      button: true,
      selected: selected,
      label: '头像',
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(3),
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(
              color: selected ? scheme.primary : Colors.transparent,
              width: 2.5,
            ),
          ),
          child: Container(
            width: 40,
            height: 40,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: style.background,
              shape: BoxShape.circle,
            ),
            child: Icon(style.icon, size: 21, color: style.foreground),
          ),
        ),
      ),
    );
  }
}

class _GalleryAvatarChoice extends StatelessWidget {
  const _GalleryAvatarChoice({
    super.key,
    required this.imageBytes,
    required this.selected,
    required this.onTap,
  });

  final Uint8List? imageBytes;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final bytes = imageBytes;
    return Semantics(
      button: true,
      selected: selected,
      label: '从相册选择头像',
      child: InkWell(
        key: const ValueKey('stats-avatar-gallery-pick'),
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(3),
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(
              color: selected ? scheme.primary : Colors.transparent,
              width: 2.5,
            ),
          ),
          child: Container(
            width: 40,
            height: 40,
            alignment: Alignment.center,
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
              color: scheme.primaryContainer,
              shape: BoxShape.circle,
            ),
            child: bytes == null
                ? Icon(
                    Icons.add_photo_alternate_outlined,
                    size: 21,
                    color: scheme.onPrimaryContainer,
                  )
                : Image.memory(
                    bytes,
                    width: 40,
                    height: 40,
                    fit: BoxFit.cover,
                    gaplessPlayback: true,
                  ),
          ),
        ),
      ),
    );
  }
}
