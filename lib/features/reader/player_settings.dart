import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/app_theme.dart';
import '../../data/library_repository.dart';
import '../../widgets/moli_floating_page.dart';
import '../../widgets/moli_sheet.dart';
import '../../widgets/moli_snackbar.dart';

/// 其它设置 · 播放器设置（batch180）：默认横/竖屏、长按倍速、
/// 双击动作（暂停 / 快退快进）与双击跳转秒数。
/// 选择类一律走抽屉滑动滚轮（上下滑选、中间选中、默认/取消/
/// 确认），秒数自填。视频容器进页读取并生效。
const playerSettingsKey = 'player_settings_v1';

enum DoubleTapAction { pause, seek }

class PlayerSettings {
  const PlayerSettings({
    this.defaultLandscape = false,
    this.longPressSpeed = 2.0,
    this.doubleTapAction = DoubleTapAction.pause,
    this.doubleTapSeekSeconds = 10,
    this.imageCacheMaxMb = 50,
    this.forwardPrecache = 1,
    this.backwardPrecache = 1,
    this.plusDefaultFullscreen = false,
  });

  /// 默认横屏（false = 竖屏，默认）。
  final bool defaultLandscape;

  /// 长按倍速，默认 2.0×。
  final double longPressSpeed;

  /// 双击：暂停/播放（默认）或左快退右快进。
  final DoubleTapAction doubleTapAction;

  /// 双击快退/快进跳转秒数（自填）。
  final int doubleTapSeekSeconds;

  /// 图片绘制缓存上限 MB，默认 50，每档 ±10。
  final int imageCacheMaxMb;

  /// 向前预缓存：按目录章节数（小说/漫画/音频/视频通用），
  /// 默认 1，可 0，最多 30。
  final int forwardPrecache;

  /// 向后预缓存：按目录章节数，默认 1，可 0，最多 30。
  final int backwardPrecache;

  /// 扩展+进入默认全屏（batch222），默认关闭。开启后进
  /// 扩展+页面直接全屏，返回直接退页不先退全屏。
  final bool plusDefaultFullscreen;

  PlayerSettings copyWith({
    bool? defaultLandscape,
    double? longPressSpeed,
    DoubleTapAction? doubleTapAction,
    int? doubleTapSeekSeconds,
    int? imageCacheMaxMb,
    int? forwardPrecache,
    int? backwardPrecache,
    bool? plusDefaultFullscreen,
  }) => PlayerSettings(
    defaultLandscape: defaultLandscape ?? this.defaultLandscape,
    longPressSpeed: longPressSpeed ?? this.longPressSpeed,
    doubleTapAction: doubleTapAction ?? this.doubleTapAction,
    doubleTapSeekSeconds: doubleTapSeekSeconds ?? this.doubleTapSeekSeconds,
    imageCacheMaxMb: imageCacheMaxMb ?? this.imageCacheMaxMb,
    forwardPrecache: forwardPrecache ?? this.forwardPrecache,
    backwardPrecache: backwardPrecache ?? this.backwardPrecache,
    plusDefaultFullscreen: plusDefaultFullscreen ?? this.plusDefaultFullscreen,
  );

  String encode() => jsonEncode({
    'landscape': defaultLandscape,
    'longPressSpeed': longPressSpeed,
    'doubleTap': doubleTapAction.name,
    'seekSeconds': doubleTapSeekSeconds,
    'imageCacheMaxMb': imageCacheMaxMb,
    'forwardPrecache': forwardPrecache,
    'backwardPrecache': backwardPrecache,
    'plusDefaultFullscreen': plusDefaultFullscreen,
  });

  static PlayerSettings decode(String? raw) {
    if (raw == null || raw.isEmpty) return const PlayerSettings();
    try {
      final map = jsonDecode(raw);
      if (map is! Map) return const PlayerSettings();
      final speed = (map['longPressSpeed'] as num?)?.toDouble() ?? 2.0;
      final seconds = (map['seekSeconds'] as num?)?.toInt() ?? 10;
      final cacheMb = (map['imageCacheMaxMb'] as num?)?.toInt() ?? 50;
      return PlayerSettings(
        defaultLandscape: map['landscape'] == true,
        longPressSpeed: speed.clamp(1.0, 4.0),
        doubleTapAction: map['doubleTap'] == 'seek'
            ? DoubleTapAction.seek
            : DoubleTapAction.pause,
        doubleTapSeekSeconds: seconds.clamp(1, 300),
        // 对齐到 10 的档位。
        imageCacheMaxMb: ((cacheMb / 10).round() * 10).clamp(10, 500),
        forwardPrecache: ((map['forwardPrecache'] as num?)?.toInt() ?? 1).clamp(
          0,
          30,
        ),
        backwardPrecache: ((map['backwardPrecache'] as num?)?.toInt() ?? 1)
            .clamp(0, 30),
        plusDefaultFullscreen: map['plusDefaultFullscreen'] == true,
      );
    } catch (_) {
      return const PlayerSettings();
    }
  }
}

/// 按目录算预缓存章节下标（batch182）：向前/向后各数
/// 非卷章节，卷行跳过不占数；顺序 +1,-1,+2,-2… 向前优先，
/// 四容器（小说/漫画/音频/视频）共用同一口径。
List<int> precacheChapterIndices({
  required List<bool> isVolume,
  required int current,
  required PlayerSettings settings,
}) {
  int? step(int from, int delta) {
    var i = from + delta;
    while (i >= 0 && i < isVolume.length) {
      if (!isVolume[i]) return i;
      i += delta;
    }
    return null;
  }

  final out = <int>[];
  var forward = current;
  var backward = current;
  final maxCount = settings.forwardPrecache > settings.backwardPrecache
      ? settings.forwardPrecache
      : settings.backwardPrecache;
  for (var n = 0; n < maxCount; n++) {
    if (n < settings.forwardPrecache) {
      final next = step(forward, 1);
      if (next != null) {
        out.add(next);
        forward = next;
      }
    }
    if (n < settings.backwardPrecache) {
      final prev = step(backward, -1);
      if (prev != null) {
        out.add(prev);
        backward = prev;
      }
    }
  }
  return out;
}

/// 会话缓存：设置页改完、视频页读过后都在此，视频进页
/// initState 直接用（默认横屏不晚一帧翻转）；冷启动首次
/// 进视频异步读库补上。
final playerSettingsCache = ValueNotifier<PlayerSettings>(
  const PlayerSettings(),
);
bool _playerSettingsLoaded = false;

/// 图片绘制缓存上限立即生效（解码位图 LRU 字节上限）。
void applyImageCacheLimit(int mb) {
  PaintingBinding.instance.imageCache.maximumSizeBytes = mb << 20;
}

Future<PlayerSettings> loadPlayerSettings(LibraryRepository repo) async {
  final settings = PlayerSettings.decode(
    await repo.getSetting(playerSettingsKey),
  );
  playerSettingsCache.value = settings;
  applyImageCacheLimit(settings.imageCacheMaxMb);
  _playerSettingsLoaded = true;
  return settings;
}

bool get playerSettingsLoaded => _playerSettingsLoaded;

Future<void> savePlayerSettings(
  LibraryRepository repo,
  PlayerSettings settings,
) async {
  playerSettingsCache.value = settings;
  _playerSettingsLoaded = true;
  applyImageCacheLimit(settings.imageCacheMaxMb);
  await repo.setSetting(playerSettingsKey, settings.encode());
}

/// 抽屉滑动滚轮选择：上下滑滚轮、中间行选中（两条线夹住，
/// 同用户截图），底部默认 / 取消 / 确认。返回选中下标，
/// 取消/点遮罩返回 null，点默认返回 [defaultIndex]。
Future<int?> showWheelPickerSheet(
  BuildContext context, {
  required String title,
  required List<String> options,
  required int initialIndex,
  required int defaultIndex,
}) {
  var selected = initialIndex.clamp(0, options.length - 1);
  return showMoliSheet<int>(
    context: context,
    builder: (ctx) {
      final scheme = Theme.of(ctx).colorScheme;
      final semantic = MoliSemanticColors.of(ctx);
      return SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                title,
                style: MoliType.serif(
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                  color: scheme.onSurface,
                ),
              ),
              const SizedBox(height: 8),
              SizedBox(
                height: 180,
                child: Stack(
                  children: [
                    ListWheelScrollView.useDelegate(
                      key: const ValueKey('wheel-picker'),
                      controller: FixedExtentScrollController(
                        initialItem: selected,
                      ),
                      itemExtent: 44,
                      diameterRatio: 1.6,
                      perspective: 0.004,
                      physics: const FixedExtentScrollPhysics(),
                      onSelectedItemChanged: (i) => selected = i,
                      childDelegate: ListWheelChildBuilderDelegate(
                        childCount: options.length,
                        builder: (context, i) => Center(
                          child: Text(
                            options[i],
                            style: MoliType.sans(
                              fontSize: 17,
                              fontWeight: FontWeight.w500,
                              color: scheme.onSurface,
                            ),
                          ),
                        ),
                      ),
                    ),
                    // 中间选中行上下两条线（同截图）。
                    Center(
                      child: IgnorePointer(
                        child: Container(
                          height: 44,
                          decoration: BoxDecoration(
                            border: Border.symmetric(
                              horizontal: BorderSide(color: semantic.hairline),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  TextButton(
                    key: const ValueKey('wheel-default'),
                    onPressed: () => Navigator.pop(ctx, defaultIndex),
                    child: const Text('默认'),
                  ),
                  const Spacer(),
                  TextButton(
                    key: const ValueKey('wheel-cancel'),
                    onPressed: () => Navigator.pop(ctx),
                    child: const Text('取消'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    key: const ValueKey('wheel-confirm'),
                    onPressed: () => Navigator.pop(ctx, selected),
                    child: const Text('确认'),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    },
  );
}

/// 自填秒数抽屉：输入框 + 默认 / 取消 / 确认。
Future<int?> showSecondsInputSheet(
  BuildContext context, {
  required String title,
  required int initial,
  required int defaultValue,
}) {
  final controller = TextEditingController(text: '$initial');
  return showMoliSheet<int>(
    context: context,
    builder: (ctx) {
      final scheme = Theme.of(ctx).colorScheme;
      void confirm() {
        final value = int.tryParse(controller.text.trim());
        if (value == null || value < 1 || value > 300) {
          showMoliSnackBar(ctx, '请输入 1 到 300 之间的秒数');
          return;
        }
        Navigator.pop(ctx, value);
      }

      return SafeArea(
        top: false,
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            20,
            4,
            20,
            16 + MediaQuery.viewInsetsOf(ctx).bottom,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                title,
                style: MoliType.serif(
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                  color: scheme.onSurface,
                ),
              ),
              const SizedBox(height: 16),
              TextField(
                key: const ValueKey('seconds-input'),
                controller: controller,
                autofocus: true,
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                decoration: const InputDecoration(
                  labelText: '跳转秒数',
                  suffixText: '秒',
                  border: OutlineInputBorder(),
                ),
                onSubmitted: (_) => confirm(),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  TextButton(
                    key: const ValueKey('seconds-default'),
                    onPressed: () => Navigator.pop(ctx, defaultValue),
                    child: const Text('默认'),
                  ),
                  const Spacer(),
                  TextButton(
                    onPressed: () => Navigator.pop(ctx),
                    child: const Text('取消'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    key: const ValueKey('seconds-confirm'),
                    onPressed: confirm,
                    child: const Text('确认'),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    },
  );
}

/// 设置 · 其它设置：内含播放器设置、扩展+设置两组板块。
class OtherSettingsPage extends StatefulWidget {
  const OtherSettingsPage({super.key, required this.repository});

  final LibraryRepository repository;

  @override
  State<OtherSettingsPage> createState() => _OtherSettingsPageState();
}

class _OtherSettingsPageState extends State<OtherSettingsPage> {
  PlayerSettings _settings = playerSettingsCache.value;

  @override
  void initState() {
    super.initState();
    loadPlayerSettings(widget.repository).then((settings) {
      if (mounted) setState(() => _settings = settings);
    });
  }

  Future<void> _update(PlayerSettings next) async {
    setState(() => _settings = next);
    try {
      await savePlayerSettings(widget.repository, next);
    } catch (_) {
      if (mounted) showMoliSnackBar(context, '保存失败，请重试。');
    }
  }

  Future<void> _pickOrientation() async {
    final picked = await showWheelPickerSheet(
      context,
      title: '默认方向',
      options: const ['竖屏', '横屏'],
      initialIndex: _settings.defaultLandscape ? 1 : 0,
      defaultIndex: 0,
    );
    if (picked == null || !mounted) return;
    await _update(_settings.copyWith(defaultLandscape: picked == 1));
  }

  Future<void> _pickLongPressSpeed() async {
    // 1.0–4.0，0.1 一档滚轮。
    final options = [
      for (var i = 10; i <= 40; i++) (i / 10).toStringAsFixed(1),
    ];
    final picked = await showWheelPickerSheet(
      context,
      title: '长按速度',
      options: options,
      initialIndex: ((_settings.longPressSpeed * 10).round() - 10).clamp(
        0,
        options.length - 1,
      ),
      defaultIndex: 10, // 2.0
    );
    if (picked == null || !mounted) return;
    await _update(_settings.copyWith(longPressSpeed: (picked + 10) / 10));
  }

  Future<void> _pickDoubleTap() async {
    final picked = await showWheelPickerSheet(
      context,
      title: '双击动作',
      options: const ['暂停 / 播放', '快退 / 快进'],
      initialIndex: _settings.doubleTapAction == DoubleTapAction.seek ? 1 : 0,
      defaultIndex: 0,
    );
    if (picked == null || !mounted) return;
    await _update(
      _settings.copyWith(
        doubleTapAction: picked == 1
            ? DoubleTapAction.seek
            : DoubleTapAction.pause,
      ),
    );
  }

  Future<void> _pickSeekSeconds() async {
    final picked = await showSecondsInputSheet(
      context,
      title: '双击跳转秒数',
      initial: _settings.doubleTapSeekSeconds,
      defaultValue: 10,
    );
    if (picked == null || !mounted) return;
    await _update(_settings.copyWith(doubleTapSeekSeconds: picked));
  }

  Future<void> _pickImageCache() async {
    // 10–500 MB，每档 ±10 滚轮。
    final options = [for (var mb = 10; mb <= 500; mb += 10) '$mb MB'];
    final picked = await showWheelPickerSheet(
      context,
      title: '图片绘制缓存',
      options: options,
      initialIndex: (_settings.imageCacheMaxMb ~/ 10 - 1).clamp(
        0,
        options.length - 1,
      ),
      defaultIndex: 4, // 50 MB
    );
    if (picked == null || !mounted) return;
    await _update(_settings.copyWith(imageCacheMaxMb: (picked + 1) * 10));
  }

  Future<void> _pickPrecache({required bool forward}) async {
    final options = [for (var i = 0; i <= 30; i++) '$i'];
    final current = forward
        ? _settings.forwardPrecache
        : _settings.backwardPrecache;
    final picked = await showWheelPickerSheet(
      context,
      title: forward ? '向前预缓存' : '向后预缓存',
      options: options,
      initialIndex: current.clamp(0, 30),
      defaultIndex: 1,
    );
    if (picked == null || !mounted) return;
    await _update(
      forward
          ? _settings.copyWith(forwardPrecache: picked)
          : _settings.copyWith(backwardPrecache: picked),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final semantic = MoliSemanticColors.of(context);
    final seekMode = _settings.doubleTapAction == DoubleTapAction.seek;
    return MoliFloatingScaffold(
      title: '其它设置',
      body: ListView(
        padding: EdgeInsets.fromLTRB(
          18,
          MoliFloatingScaffold.topPadding(context) + 6,
          18,
          MoliFloatingScaffold.bottomPadding(context),
        ),
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 4, bottom: 10),
            child: Text(
              '播放器设置',
              style: MoliType.serif(
                fontSize: 17,
                fontWeight: FontWeight.w700,
                color: scheme.onSurface,
              ),
            ),
          ),
          DecoratedBox(
            decoration: BoxDecoration(
              color: semantic.card,
              borderRadius: MoliRadius.mediumBorder,
              border: Border.all(color: semantic.hairline),
              boxShadow: MoliShadow.card(Theme.of(context).brightness),
            ),
            child: ClipRRect(
              borderRadius: MoliRadius.mediumBorder,
              child: Column(
                children: [
                  _row(
                    key: 'other-player-orientation',
                    icon: Icons.screen_rotation_outlined,
                    title: '默认方向',
                    value: _settings.defaultLandscape ? '横屏' : '竖屏',
                    onTap: _pickOrientation,
                  ),
                  _divider(semantic),
                  _row(
                    key: 'other-player-long-press-speed',
                    icon: Icons.speed_outlined,
                    title: '长按速度',
                    value: '${_settings.longPressSpeed.toStringAsFixed(1)}×',
                    onTap: _pickLongPressSpeed,
                  ),
                  _divider(semantic),
                  _row(
                    key: 'other-player-double-tap',
                    icon: Icons.touch_app_outlined,
                    title: '双击动作',
                    value: seekMode ? '快退 / 快进' : '暂停 / 播放',
                    onTap: _pickDoubleTap,
                  ),
                  if (seekMode) ...[
                    _divider(semantic),
                    _row(
                      key: 'other-player-seek-seconds',
                      icon: Icons.fast_forward_outlined,
                      title: '双击跳转秒数',
                      value: '${_settings.doubleTapSeekSeconds} 秒',
                      onTap: _pickSeekSeconds,
                    ),
                  ],
                  _divider(semantic),
                  _row(
                    key: 'other-image-cache',
                    icon: Icons.image_outlined,
                    title: '图片绘制缓存',
                    value: '最大 ${_settings.imageCacheMaxMb} MB',
                    onTap: _pickImageCache,
                  ),
                  _divider(semantic),
                  _row(
                    key: 'other-forward-precache',
                    icon: Icons.skip_next_outlined,
                    title: '向前预缓存',
                    value: '${_settings.forwardPrecache}',
                    onTap: () => _pickPrecache(forward: true),
                  ),
                  _divider(semantic),
                  _row(
                    key: 'other-backward-precache',
                    icon: Icons.skip_previous_outlined,
                    title: '向后预缓存',
                    value: '${_settings.backwardPrecache}',
                    onTap: () => _pickPrecache(forward: false),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: MoliSpace.xl),
          Padding(
            padding: const EdgeInsets.only(left: 4, bottom: 10),
            child: Text(
              '扩展+设置',
              style: MoliType.serif(
                fontSize: 17,
                fontWeight: FontWeight.w700,
                color: scheme.onSurface,
              ),
            ),
          ),
          DecoratedBox(
            decoration: BoxDecoration(
              color: semantic.card,
              borderRadius: MoliRadius.mediumBorder,
              border: Border.all(color: semantic.hairline),
              boxShadow: MoliShadow.card(Theme.of(context).brightness),
            ),
            child: ClipRRect(
              borderRadius: MoliRadius.mediumBorder,
              child: _switchRow(
                key: 'other-plus-default-fullscreen',
                icon: Icons.fullscreen_rounded,
                title: '扩展+进入默认全屏',
                value: _settings.plusDefaultFullscreen,
                onChanged: (v) =>
                    _update(_settings.copyWith(plusDefaultFullscreen: v)),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _divider(MoliSemanticColors semantic) => Divider(
    height: 1,
    indent: MoliSpace.lg,
    endIndent: MoliSpace.lg,
    color: semantic.hairline,
  );

  Widget _switchRow({
    required String key,
    required IconData icon,
    required String title,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 56),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: MoliSpace.lg,
          vertical: MoliSpace.md,
        ),
        child: Row(
          children: [
            Icon(icon, size: 22, color: scheme.onSurfaceVariant),
            const SizedBox(width: MoliSpace.md),
            Expanded(
              child: Text(
                title,
                style: MoliType.sans(
                  fontSize: 15,
                  fontWeight: FontWeight.w500,
                  color: scheme.onSurface,
                ),
              ),
            ),
            Switch(key: ValueKey(key), value: value, onChanged: onChanged),
          ],
        ),
      ),
    );
  }

  Widget _row({
    required String key,
    required IconData icon,
    required String title,
    required String value,
    required VoidCallback onTap,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        key: ValueKey(key),
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 56),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: MoliSpace.lg,
              vertical: MoliSpace.md,
            ),
            child: Row(
              children: [
                Icon(icon, size: 22, color: scheme.onSurfaceVariant),
                const SizedBox(width: MoliSpace.md),
                Expanded(
                  child: Text(
                    title,
                    style: MoliType.sans(
                      fontSize: 15,
                      fontWeight: FontWeight.w500,
                      color: scheme.onSurface,
                    ),
                  ),
                ),
                Text(
                  value,
                  style: MoliType.sans(
                    fontSize: 14,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(width: MoliSpace.sm),
                Icon(
                  Icons.chevron_right_rounded,
                  size: 20,
                  color: scheme.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
