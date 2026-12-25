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

enum _StatsTab { overview, trend, books, trail }

enum _TrendRange { week, month }

/// Reading profile and statistics. The long page is split into four
/// selectable sections, while the profile and level progress stay visible.
class StatsScreen extends StatefulWidget {
  const StatsScreen({
    super.key,
    this.active = true,
    required this.repository,
    this.scrollController,
    this.onGoShelf,
    this.blurEnabled = false,
  });

  final bool active;
  final LibraryRepository repository;
  final ScrollController? scrollController;
  final VoidCallback? onGoShelf;
  final bool blurEnabled;

  @override
  State<StatsScreen> createState() => _StatsScreenState();
}

class _StatsScreenState extends State<StatsScreen> {
  ReadingStatsSnapshot? _snapshot;
  List<BookShelfItem> _items = const [];
  Object? _error;
  bool _loading = true;
  String _nickname = '读友';
  int _avatar = 0;
  Uint8List? _avatarBytes;
  Map<int, Uint8List> _covers = const {};
  _StatsTab _tab = _StatsTab.overview;
  _TrendRange _trendRange = _TrendRange.week;
  ScrollController? _fallbackScrollController;
  final ValueNotifier<bool> _scrolling = ValueNotifier<bool>(false);
  Timer? _blurReturnTimer;
  static const _blurReturnDelay = Duration(milliseconds: 140);

  ScrollController get _scrollController =>
      widget.scrollController ??
      (_fallbackScrollController ??= ScrollController());

  @override
  void initState() {
    super.initState();
    _loadStats();
  }

  @override
  void dispose() {
    _blurReturnTimer?.cancel();
    _scrolling.dispose();
    _fallbackScrollController?.dispose();
    super.dispose();
  }

  bool _onStatsScroll(ScrollNotification notification) {
    // Inner horizontal lists (heatmap, tabs) send notifications with a
    // depth above zero; only the page scroll drives the edge bands.
    if (notification.depth != 0) return false;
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

  @override
  void didUpdateWidget(covariant StatsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !oldWidget.active) _loadStats(silent: true);
  }

  Future<void> _loadStats({bool silent = false}) async {
    if (!silent && mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final values = await Future.wait<Object?>([
        widget.repository.readingStats(),
        widget.repository.listShelf(),
        widget.repository.getSetting(statsNicknameSettingKey),
        widget.repository.getSetting(statsAvatarSettingKey),
        widget.repository.getSetting(statsAvatarImageSettingKey),
      ]);
      if (!mounted) return;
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
      if (!mounted) return;
      setState(() {
        _snapshot = values[0] as ReadingStatsSnapshot;
        _items = shelfItems;
        _nickname = savedName != null && savedName.trim().isNotEmpty
            ? savedName.trim()
            : '读友';
        _avatar = savedAvatar.clamp(0, _avatarStyles.length - 1);
        _avatarBytes = _decodeAvatarImage(values[4] as String?);
        _covers = covers;
        _error = null;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error;
        _loading = false;
      });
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
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final insets = MediaQuery.paddingOf(context);
    return Stack(
      children: [
        Positioned.fill(child: ColoredBox(color: scheme.surface)),
        NotificationListener<ScrollNotification>(
          onNotification: _onStatsScroll,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final side = constraints.maxWidth >= 700 ? 30.0 : 20.0;
              final contentWidth = math.min(
                constraints.maxWidth - side * 2,
                820.0,
              );
              final horizontal = (constraints.maxWidth - contentWidth) / 2;
              return SingleChildScrollView(
                controller: _scrollController,
                physics: const AlwaysScrollableScrollPhysics(),
                padding: EdgeInsets.fromLTRB(
                  horizontal,
                  insets.top + 150 + 8,
                  horizontal,
                  insets.bottom + 110 + 24,
                ),
                child: _body(context),
              );
            },
          ),
        ),
        // Edge-to-edge blur at both screen edges, matching the shelf: the
        // page scrolls underneath the bands, which melt content into the
        // surface colour. Blur pauses while the page scrolls and only runs
        // once the shell reports the root page is settled.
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
              blurEnabled: widget.blurEnabled && !scrolling,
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
              blurEnabled: widget.blurEnabled && !scrolling,
            ),
          ),
        ),
      ],
    );
  }

  Widget _body(BuildContext context) {
    final snapshot = _snapshot;
    if (_loading && snapshot == null) {
      return const Padding(
        padding: EdgeInsets.only(top: 180),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    if (_error != null && snapshot == null) {
      return Padding(
        padding: const EdgeInsets.only(top: 140),
        child: _ErrorStats(onRetry: _loadStats),
      );
    }
    if (snapshot == null) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    final today = DateTime.now();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('阅读档案', style: MoliType.overline.copyWith(color: scheme.primary)),
        const SizedBox(height: 8),
        Text(
          '阅读统计',
          style: MoliType.serif(
            fontSize: 34,
            fontWeight: FontWeight.w700,
            height: 1.2,
            letterSpacing: 0.8,
            color: scheme.onSurface,
          ),
        ),
        const SizedBox(height: 24),
        _ProfileCard(
          nickname: _nickname,
          avatar: _avatar,
          avatarBytes: _avatarBytes,
          snapshot: snapshot,
          onEdit: _editProfile,
        ),
        const SizedBox(height: 16),
        _TabStrip(
          selected: _tab,
          onSelected: (tab) => setState(() => _tab = tab),
        ),
        const SizedBox(height: 16),
        // Page switches swap in place. The former default AnimatedSwitcher
        // ran a vertical SizeTransition, which briefly pushed the incoming
        // tab up from below when its height differed.
        KeyedSubtree(
          key: ValueKey('${_tab.name}-${_trendRange.name}'),
          child: switch (_tab) {
            _StatsTab.overview => _OverviewStats(snapshot: snapshot),
            _StatsTab.trend => _TrendSection(
              snapshot: snapshot,
              today: today,
              range: _trendRange,
              onRangeChanged: (range) => setState(() => _trendRange = range),
            ),
            _StatsTab.books => _BookTimes(
              snapshot: snapshot,
              items: _items,
              covers: _covers,
              onGoShelf: widget.onGoShelf,
            ),
            _StatsTab.trail => _TrailStats(snapshot: snapshot, today: today),
          },
        ),
      ],
    );
  }
}

class _ProfileCard extends StatelessWidget {
  const _ProfileCard({
    required this.nickname,
    required this.avatar,
    required this.avatarBytes,
    required this.snapshot,
    required this.onEdit,
  });

  final String nickname;
  final int avatar;
  final Uint8List? avatarBytes;
  final ReadingStatsSnapshot snapshot;
  final VoidCallback onEdit;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final style = _avatarStyles[avatar];
    final imageBytes = avatarBytes;
    final level = statsLevelFor(snapshot.totalSeconds);
    final progress = statsLevelProgress(snapshot.totalSeconds);
    final remaining = statsSecondsToNextLevel(snapshot.totalSeconds);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Container(
              width: 56,
              height: 56,
              alignment: Alignment.center,
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(
                color: style.background,
                shape: BoxShape.circle,
              ),
              child: imageBytes == null
                  ? Icon(style.icon, size: 27, color: style.foreground)
                  : Image.memory(
                      imageBytes,
                      width: 56,
                      height: 56,
                      fit: BoxFit.cover,
                      gaplessPlayback: true,
                      errorBuilder: (_, _, _) =>
                          Icon(style.icon, size: 27, color: style.foreground),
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
                      fontSize: 23,
                      fontWeight: FontWeight.w700,
                      color: scheme.onSurface,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    'Lv.$level · ${statsLevelTitle(level)}',
                    style: MoliType.sans(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: scheme.primary,
                    ),
                  ),
                ],
              ),
            ),
            IconButton(
              key: const ValueKey('stats-profile-edit'),
              tooltip: '编辑头像和昵称',
              onPressed: onEdit,
              icon: const Icon(Icons.edit_outlined, size: 20),
              color: scheme.onSurfaceVariant,
            ),
          ],
        ),
        const SizedBox(height: 18),
        LinearProgressIndicator(
          value: progress,
          minHeight: 3,
          borderRadius: BorderRadius.zero,
          backgroundColor: scheme.primary.withValues(alpha: 0.12),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: Text(
                'Lv.$level / $statsMaxLevel',
                style: MoliType.sans(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
            Text(
              remaining == 0
                  ? '已满级'
                  : '距下一级 ${formatReadingDuration(remaining)}',
              style: MoliType.sans(
                fontSize: 12.5,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _TabStrip extends StatelessWidget {
  const _TabStrip({required this.selected, required this.onSelected});

  final _StatsTab selected;
  final ValueChanged<_StatsTab> onSelected;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    const labels = <_StatsTab, String>{
      _StatsTab.overview: '概览',
      _StatsTab.trend: '趋势',
      _StatsTab.books: '时长',
      _StatsTab.trail: '足迹',
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              for (final entry in labels.entries)
                Padding(
                  padding: const EdgeInsets.only(right: 22),
                  child: Material(
                    color: Colors.transparent,
                    child: InkWell(
                      key: ValueKey('stats-tab-${entry.key.name}'),
                      borderRadius: BorderRadius.zero,
                      onTap: () => onSelected(entry.key),
                      child: Padding(
                        padding: const EdgeInsets.only(top: 4, bottom: 2),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              entry.value,
                              style: MoliType.sans(
                                fontSize: 15,
                                fontWeight: selected == entry.key
                                    ? FontWeight.w700
                                    : FontWeight.w500,
                                color: selected == entry.key
                                    ? scheme.primary
                                    : scheme.onSurfaceVariant,
                              ),
                            ),
                            const SizedBox(height: 7),
                            AnimatedContainer(
                              duration: const Duration(milliseconds: 160),
                              height: 2,
                              width: selected == entry.key ? 20 : 0,
                              color: selected == entry.key
                                  ? scheme.primary
                                  : Colors.transparent,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
        Divider(height: 1, thickness: 0.8, color: scheme.outlineVariant),
      ],
    );
  }
}

class _OverviewStats extends StatelessWidget {
  const _OverviewStats({required this.snapshot});

  final ReadingStatsSnapshot snapshot;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final readingDays = statsReadingDayCount(snapshot.byDay);
    final streak = statsCurrentStreak(snapshot.byDay, DateTime.now());
    final metrics = <({IconData icon, String label, String value})>[
      (
        icon: Icons.schedule_rounded,
        label: '累计阅读',
        value: formatReadingDuration(snapshot.totalSeconds),
      ),
      (
        icon: Icons.menu_book_rounded,
        label: '读完书籍',
        value: '${snapshot.finishedBooks} 本',
      ),
      (
        icon: Icons.calendar_month_rounded,
        label: '阅读天数',
        value: '$readingDays 天',
      ),
      (
        icon: Icons.local_fire_department_rounded,
        label: '连续阅读',
        value: '$streak 天',
      ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var row = 0; row < metrics.length; row += 2) ...[
          if (row > 0)
            Divider(height: 1, thickness: 0.8, color: scheme.outlineVariant),
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: _MetricCard(
                    icon: metrics[row].icon,
                    label: metrics[row].label,
                    value: metrics[row].value,
                  ),
                ),
                Container(width: 0.8, color: scheme.outlineVariant),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.only(left: 16),
                    child: _MetricCard(
                      icon: metrics[row + 1].icon,
                      label: metrics[row + 1].label,
                      value: metrics[row + 1].value,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
        Divider(height: 1, thickness: 0.8, color: scheme.outlineVariant),
        const SizedBox(height: 18),
        Row(
          children: [
            Expanded(
              child: _MiniMetric(
                value: '${snapshot.highlightCount}',
                label: '划线',
              ),
            ),
            SizedBox(
              height: 30,
              child: VerticalDivider(
                width: 1,
                thickness: 0.8,
                color: scheme.outlineVariant,
              ),
            ),
            Expanded(
              child: _MiniMetric(value: '${snapshot.noteCount}', label: '笔记'),
            ),
            SizedBox(
              height: 30,
              child: VerticalDivider(
                width: 1,
                thickness: 0.8,
                color: scheme.outlineVariant,
              ),
            ),
            Expanded(
              child: _MiniMetric(
                value: '${snapshot.bookmarkCount}',
                label: '书签',
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
      ],
    );
  }
}

class _MetricCard extends StatelessWidget {
  const _MetricCard({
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
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 16, color: scheme.primary),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  label,
                  style: MoliType.sans(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.3,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              value,
              style: MoliType.serif(
                fontSize: 27,
                fontWeight: FontWeight.w700,
                height: 1.18,
                color: scheme.onSurface,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _MiniMetric extends StatelessWidget {
  const _MiniMetric({required this.value, required this.label});

  final String value;
  final String label;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      children: [
        Text(
          value,
          style: MoliType.serif(
            fontSize: 23,
            fontWeight: FontWeight.w700,
            color: scheme.onSurface,
          ),
        ),
        const SizedBox(height: 3),
        Text(
          label,
          style: MoliType.sans(fontSize: 12.5, color: scheme.onSurfaceVariant),
        ),
      ],
    );
  }
}

class _TrendSection extends StatelessWidget {
  const _TrendSection({
    required this.snapshot,
    required this.today,
    required this.range,
    required this.onRangeChanged,
  });

  final ReadingStatsSnapshot snapshot;
  final DateTime today;
  final _TrendRange range;
  final ValueChanged<_TrendRange> onRangeChanged;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final days = range == _TrendRange.week
        ? statsWeekDays(today)
        : statsLastDays(today, 30);
    final values = [
      for (final day in days) statsSecondsOn(snapshot.byDay, day),
    ];
    final total = values.fold<int>(0, (sum, value) => sum + value);
    final peak = values.fold<int>(0, math.max);
    final todayKey = statsDay(today);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    range == _TrendRange.week ? '最近 7 天' : '最近 30 天',
                    style: MoliType.serif(
                      fontSize: 19,
                      fontWeight: FontWeight.w700,
                      color: scheme.onSurface,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    formatReadingDuration(total),
                    style: MoliType.sans(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: scheme.primary,
                    ),
                  ),
                ],
              ),
            ),
            _RangeChoice(
              label: '周',
              selected: range == _TrendRange.week,
              onTap: () => onRangeChanged(_TrendRange.week),
            ),
            const SizedBox(width: 4),
            _RangeChoice(
              label: '月',
              selected: range == _TrendRange.month,
              onTap: () => onRangeChanged(_TrendRange.month),
            ),
          ],
        ),
        const SizedBox(height: 22),
        if (peak <= 0)
          SizedBox(
            height: 166,
            child: Center(
              child: Text(
                '暂无趋势数据',
                style: MoliType.sans(
                  fontSize: 14,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
          )
        else ...[
          SizedBox(
            height: 160,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                for (var i = 0; i < days.length; i++)
                  Expanded(
                    child: Tooltip(
                      message:
                          '${days[i].month}/${days[i].day} ${formatReadingDuration(values[i])}',
                      child: Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: range == _TrendRange.week ? 7 : 2,
                        ),
                        child: Align(
                          alignment: Alignment.bottomCenter,
                          child: FractionallySizedBox(
                            heightFactor: values[i] <= 0
                                ? 0.025
                                : math.max(0.06, values[i] / peak),
                            widthFactor: 1,
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                color: statsDay(days[i]) == todayKey
                                    ? scheme.primary
                                    : scheme.primary.withValues(alpha: 0.38),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 9),
          Row(
            children: [
              for (var i = 0; i < days.length; i++)
                Expanded(
                  child: Center(
                    child: Text(
                      range == _TrendRange.week
                          ? (<String>[
                              '一',
                              '二',
                              '三',
                              '四',
                              '五',
                              '六',
                              '日',
                            ])[(days[i].weekday - 1) % 7]
                          : (i == 0 || i == 29 || i % 7 == 0)
                          ? '${days[i].day}'
                          : '',
                      style: MoliType.sans(
                        fontSize: 11,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ],
      ],
    );
  }
}

class _RangeChoice extends StatelessWidget {
  const _RangeChoice({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.zero,
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 38, minHeight: 36),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(
                label,
                style: MoliType.sans(
                  fontSize: 13,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: selected ? scheme.primary : scheme.onSurfaceVariant,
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
    );
  }
}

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
    final byId = {for (final item in items) item.book.id: item};
    final rows = <({BookShelfItem item, int seconds})>[];
    for (final entry in snapshot.byBook.entries) {
      final item = byId[entry.key];
      if (item != null && entry.value > 0) {
        rows.add((item: item, seconds: entry.value));
      }
    }
    rows.sort((a, b) => b.seconds.compareTo(a.seconds));
    if (rows.isEmpty) {
      return _EmptyStats(label: '还没有阅读时长', onGoShelf: onGoShelf);
    }
    final maxSeconds = rows.first.seconds;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '阅读时长',
          style: MoliType.serif(
            fontSize: 19,
            fontWeight: FontWeight.w700,
            color: scheme.onSurface,
          ),
        ),
        const SizedBox(height: 4),
        for (final (index, row) in rows.indexed) ...[
          if (index > 0)
            Divider(height: 1, thickness: 0.8, color: scheme.outlineVariant),
          Material(
            key: ValueKey('stats-book-time-${row.item.book.id}'),
            color: Colors.transparent,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 14),
              child: LayoutBuilder(
                builder: (context, constraints) => Row(
                  children: [
                    SizedBox(
                      key: ValueKey('stats-book-cover-${row.item.book.id}'),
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
                            backgroundColor: scheme.primary.withValues(
                              alpha: 0.1,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    // Durations grow faster than titles: keep the value right
                    // aligned inside a bounded slot and scale it down instead
                    // of letting it overflow or squeeze the title to zero.
                    ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: math.min(132, constraints.maxWidth * 0.34),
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
                            color: scheme.primary,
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
    );
  }
}

class _TrailStats extends StatelessWidget {
  const _TrailStats({required this.snapshot, required this.today});

  final ReadingStatsSnapshot snapshot;
  final DateTime today;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final weeks = statsHeatmapWeeks(today, weeks: 20);
    final longest = statsLongestStreak(snapshot.byDay);
    final best = statsBestDay(snapshot.byDay);
    const cell = 12.0;
    const gap = 3.5;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '最近 20 周',
          style: MoliType.serif(
            fontSize: 19,
            fontWeight: FontWeight.w700,
            color: scheme.onSurface,
          ),
        ),
        const SizedBox(height: 18),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          reverse: true,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final week in weeks)
                Padding(
                  padding: EdgeInsets.only(right: gap),
                  child: Column(
                    children: [
                      for (final day in week)
                        Padding(
                          padding: EdgeInsets.only(bottom: gap),
                          child: Tooltip(
                            message:
                                '${day.month}/${day.day} ${formatReadingDuration(statsSecondsOn(snapshot.byDay, day))}',
                            child: Container(
                              width: cell,
                              height: cell,
                              decoration: BoxDecoration(
                                color: day.isAfter(statsDay(today))
                                    ? Colors.transparent
                                    : _heatColor(
                                        scheme,
                                        statsHeatLevel(
                                          statsSecondsOn(snapshot.byDay, day),
                                        ),
                                      ),
                                borderRadius: BorderRadius.circular(2),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            Text(
              '少',
              style: MoliType.sans(
                fontSize: 11,
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(width: 6),
            for (var level = 0; level <= 4; level++) ...[
              Container(
                width: 10,
                height: 10,
                decoration: BoxDecoration(
                  color: _heatColor(scheme, level),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(width: 4),
            ],
            const SizedBox(width: 2),
            Text(
              '多',
              style: MoliType.sans(
                fontSize: 11,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
        const SizedBox(height: 20),
        Divider(height: 1, thickness: 0.8, color: scheme.outlineVariant),
        const SizedBox(height: 16),
        Row(
          children: [
            Expanded(
              child: _MiniMetric(value: '$longest 天', label: '最长连续'),
            ),
            SizedBox(
              height: 30,
              child: VerticalDivider(
                width: 1,
                thickness: 0.8,
                color: scheme.outlineVariant,
              ),
            ),
            Expanded(
              child: _MiniMetric(
                value: best == null
                    ? '0分钟'
                    : formatReadingDuration(best.seconds),
                label: best == null
                    ? '单日最长'
                    : '单日最长 · ${best.day.month}/${best.day.day}',
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
      ],
    );
  }

  Color _heatColor(ColorScheme scheme, int level) {
    final alpha = switch (level) {
      0 => 0.08,
      1 => 0.24,
      2 => 0.44,
      3 => 0.68,
      _ => 0.96,
    };
    return scheme.primary.withValues(alpha: alpha);
  }
}

class _EmptyStats extends StatelessWidget {
  const _EmptyStats({required this.label, required this.onGoShelf});

  final String label;
  final VoidCallback? onGoShelf;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      children: [
        Divider(height: 1, thickness: 0.8, color: scheme.outlineVariant),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 40),
          child: Center(
            child: Column(
              children: [
                Icon(
                  Icons.menu_book_rounded,
                  size: 30,
                  color: scheme.primary.withValues(alpha: 0.7),
                ),
                const SizedBox(height: 10),
                Text(
                  label,
                  style: MoliType.sans(
                    fontSize: 14,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 12),
                TextButton(onPressed: onGoShelf, child: const Text('去书架')),
              ],
            ),
          ),
        ),
        Divider(height: 1, thickness: 0.8, color: scheme.outlineVariant),
      ],
    );
  }
}

class _ErrorStats extends StatelessWidget {
  const _ErrorStats({required this.onRetry});

  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.error_outline_rounded, size: 32),
          const SizedBox(height: 12),
          const Text('统计暂时不可用'),
          const SizedBox(height: 12),
          FilledButton(onPressed: onRetry, child: const Text('重试')),
        ],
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
