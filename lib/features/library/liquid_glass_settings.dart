import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/app_theme.dart';
import '../../core/liquid_glass.dart';
import '../../data/library_repository.dart';
import '../../widgets/floating_button.dart';
import '../../widgets/moli_bottom_bar.dart';
import '../../widgets/moli_floating_page.dart';
import '../../widgets/moli_snackbar.dart';

/// 设置 → 外观 → 液态玻璃 (batch202): the one place for the
/// global glass switch and its parameters （玻璃强度 / 光泽强度 /
/// 边缘高光 / 模糊程度 / 动态光效）. Everything applies live
/// through [MoliLiquidGlass.config] and persists under
/// [MoliLiquidGlass.settingKey]; the preview at the top uses
/// the real shared components over colourful cover-like
/// blocks so tuning is visible in-page immediately.
class LiquidGlassSettingsPage extends StatefulWidget {
  const LiquidGlassSettingsPage({super.key, required this.repository});

  final LibraryRepository repository;

  @override
  State<LiquidGlassSettingsPage> createState() =>
      _LiquidGlassSettingsPageState();
}

class _LiquidGlassSettingsPageState extends State<LiquidGlassSettingsPage> {
  Future<void> _writes = Future<void>.value();

  void _apply(MoliGlassConfig next, {bool persist = true}) {
    MoliLiquidGlass.setConfig(next);
    if (!persist) return;
    final generation = MoliLiquidGlass.generation;
    _writes = _writes.then((_) async {
      if (generation != MoliLiquidGlass.generation) return;
      try {
        await widget.repository.setSetting(
          MoliLiquidGlass.settingKey,
          next.encode(),
        );
      } catch (_) {
        if (mounted && generation == MoliLiquidGlass.generation) {
          showMoliSnackBar(context, '液态玻璃保存失败，请重试。');
        }
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final margin = MoliSpace.pageMarginFor(MediaQuery.sizeOf(context).width);
    return MoliFloatingScaffold(
      title: '液态玻璃',
      body: ValueListenableBuilder<MoliGlassConfig>(
        valueListenable: MoliLiquidGlass.config,
        builder: (context, config, _) {
          return ListView(
            padding: EdgeInsets.fromLTRB(
              margin,
              MoliFloatingScaffold.topPadding(context) + MoliSpace.lg,
              margin,
              MoliFloatingScaffold.bottomPadding(context) + MoliSpace.xl,
            ),
            children: [
              _GlassPreview(config: config),
              const SizedBox(height: MoliSpace.xl),
              _SettingsCard(
                children: [
                  _SwitchRow(
                    key: const ValueKey('liquid-glass-switch'),
                    icon: Icons.blur_on_rounded,
                    title: '液态玻璃',
                    subtitle: config.enabled ? '已开启，全软件适用组件统一启用' : '已关闭，恢复原材质',
                    value: config.enabled,
                    onChanged: (v) => _apply(config.copyWith(enabled: v)),
                  ),
                ],
              ),
              const SizedBox(height: MoliSpace.xl),
              _SettingsCard(
                children: [
                  _SliderRow(
                    key: const ValueKey('liquid-glass-intensity'),
                    title: '玻璃强度',
                    value: config.intensity,
                    enabled: config.enabled,
                    onChanged: (v) =>
                        _apply(config.copyWith(intensity: v), persist: false),
                    onChangeEnd: (v) => _apply(config.copyWith(intensity: v)),
                  ),
                  _SliderRow(
                    key: const ValueKey('liquid-glass-gloss'),
                    title: '光泽强度',
                    value: config.gloss,
                    enabled: config.enabled,
                    onChanged: (v) =>
                        _apply(config.copyWith(gloss: v), persist: false),
                    onChangeEnd: (v) => _apply(config.copyWith(gloss: v)),
                  ),
                  _SliderRow(
                    key: const ValueKey('liquid-glass-edge'),
                    title: '边缘高光',
                    value: config.edgeHighlight,
                    enabled: config.enabled,
                    onChanged: (v) => _apply(
                      config.copyWith(edgeHighlight: v),
                      persist: false,
                    ),
                    onChangeEnd: (v) =>
                        _apply(config.copyWith(edgeHighlight: v)),
                  ),
                  _SliderRow(
                    key: const ValueKey('liquid-glass-blur'),
                    title: '模糊程度',
                    value: config.blur,
                    enabled: config.enabled,
                    onChanged: (v) =>
                        _apply(config.copyWith(blur: v), persist: false),
                    onChangeEnd: (v) => _apply(config.copyWith(blur: v)),
                  ),
                ],
              ),
              const SizedBox(height: MoliSpace.xl),
              _SettingsCard(
                children: [
                  _SwitchRow(
                    key: const ValueKey('liquid-glass-dynamic'),
                    icon: Icons.auto_awesome_outlined,
                    title: '动态光效',
                    subtitle: '点按时光泽移动；关闭后静态光学效果',
                    value: config.dynamicLight,
                    enabled: config.enabled,
                    onChanged: (v) => _apply(config.copyWith(dynamicLight: v)),
                  ),
                ],
              ),
              const SizedBox(height: MoliSpace.lg),
              Text(
                '玻璃只用于按钮、底栏、抽屉、弹窗与播放器控制等悬浮组件；'
                '正文、书单与视频画面保持清晰。模糊只作用于玻璃组件本身，'
                '不做全屏模糊。',
                style: MoliType.sans(
                  fontSize: 12.5,
                  height: 1.6,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// Live preview: real floating button / title capsule / bottom
/// bar / selected pill over saturated cover-like blocks, so
/// transparency, gloss, edge and blur read at a glance while
/// dragging the sliders below.
class _GlassPreview extends StatefulWidget {
  const _GlassPreview({required this.config});

  final MoliGlassConfig config;

  @override
  State<_GlassPreview> createState() => _GlassPreviewState();
}

class _GlassPreviewState extends State<_GlassPreview>
    with SingleTickerProviderStateMixin {
  late final AnimationController _sweep = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 2600),
  );

  bool get _animate => widget.config.enabled && widget.config.dynamicLight;

  @override
  void initState() {
    super.initState();
    if (_animate) _sweep.repeat(reverse: true);
  }

  @override
  void didUpdateWidget(_GlassPreview old) {
    super.didUpdateWidget(old);
    if (_animate && !_sweep.isAnimating) {
      _sweep.repeat(reverse: true);
    } else if (!_animate && _sweep.isAnimating) {
      _sweep.stop();
      _sweep.value = 0;
    }
  }

  @override
  void dispose() {
    _sweep.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ClipRRect(
      key: const ValueKey('liquid-glass-preview'),
      borderRadius: MoliRadius.largeBorder,
      child: SizedBox(
        height: 248,
        child: Stack(
          children: [
            // Cover-like colour field behind the glass.
            const Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      Color(0xFF7FB2F0),
                      Color(0xFF3E7CB1),
                      Color(0xFF81B29A),
                      Color(0xFFF2CC8F),
                    ],
                    stops: [0, 0.45, 0.75, 1],
                  ),
                ),
              ),
            ),
            Positioned(
              left: 24,
              top: 72,
              child: _coverBlock(const Color(0xFFE07A5F), '茉'),
            ),
            Positioned(
              right: 28,
              top: 84,
              child: _coverBlock(const Color(0xFF3D405B), '莉'),
            ),
            Positioned(
              left: 14,
              right: 14,
              top: 14,
              child: Row(
                children: [
                  MoliFloatingButton(
                    icon: Icons.arrow_back_rounded,
                    tooltip: '返回',
                    onPressed: () {},
                  ),
                  const SizedBox(width: 10),
                  const Expanded(
                    child: MoliFloatingCapsule(
                      alignment: Alignment.center,
                      child: Text(
                        '十日终焉',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  MoliFloatingButton(
                    icon: Icons.more_vert_rounded,
                    tooltip: '更多',
                    onPressed: () {},
                  ),
                ],
              ),
            ),
            // Dynamic light sweep, preview only; static when
            // 动态光效 is off (controller stopped, value 0).
            if (widget.config.enabled)
              Positioned.fill(
                child: IgnorePointer(
                  child: AnimatedBuilder(
                    animation: _sweep,
                    builder: (context, _) {
                      final t = Easing.standard.transform(_sweep.value);
                      return DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment(-1.4 + 2.4 * t, -1),
                            end: Alignment(-0.4 + 2.4 * t, 1),
                            colors: [
                              Colors.white.withValues(alpha: 0),
                              Colors.white.withValues(
                                alpha: 0.16 * widget.config.gloss,
                              ),
                              Colors.white.withValues(alpha: 0),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 6,
              child: MoliBottomBar(
                maxWidth: 340,
                items: [
                  MoliBottomBarItem(
                    icon: Icons.auto_stories_rounded,
                    label: '宝藏',
                    selected: true,
                    onTap: () {},
                  ),
                  MoliBottomBarItem(
                    icon: Icons.extension_outlined,
                    label: '扩展',
                    onTap: () {},
                  ),
                  MoliBottomBarItem(
                    icon: Icons.settings_outlined,
                    label: '设置',
                    onTap: () {},
                  ),
                ],
              ),
            ),
            if (!widget.config.enabled)
              Positioned(
                left: 0,
                right: 0,
                bottom: 92,
                child: Center(
                  child: Text(
                    '原材质',
                    style: MoliType.sans(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: scheme.onSurface.withValues(alpha: 0.75),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _coverBlock(Color color, String glyph) {
    return Container(
      width: 74,
      height: 104,
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(10),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.25),
            blurRadius: 16,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      alignment: Alignment.center,
      child: Text(
        glyph,
        style: MoliType.serif(
          fontSize: 34,
          fontWeight: FontWeight.w700,
          color: Colors.white,
        ),
      ),
    );
  }
}

class _SettingsCard extends StatelessWidget {
  const _SettingsCard({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final semantic = MoliSemanticColors.of(context);
    return MoliGlassSurface(
      strength: MoliGlassStrength.overlay,
      borderRadius: MoliRadius.largeBorder,
      fallbackColor: semantic.card,
      fallbackBorder: semantic.hairline,
      shadow: false,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: MoliSpace.sm),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: children,
        ),
      ),
    );
  }
}

class _SwitchRow extends StatelessWidget {
  const _SwitchRow({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.value,
    required this.onChanged,
    this.enabled = true,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Opacity(
      opacity: enabled ? 1 : 0.45,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: MoliSpace.lg,
          vertical: MoliSpace.sm,
        ),
        child: Row(
          children: [
            Icon(icon, size: 22, color: scheme.onSurfaceVariant),
            const SizedBox(width: MoliSpace.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: MoliType.sans(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: scheme.onSurface,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: MoliType.sans(
                      fontSize: 12.5,
                      height: 1.45,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            Switch(value: value, onChanged: enabled ? onChanged : null),
          ],
        ),
      ),
    );
  }
}

class _SliderRow extends StatelessWidget {
  const _SliderRow({
    super.key,
    required this.title,
    required this.value,
    required this.enabled,
    required this.onChanged,
    required this.onChangeEnd,
  });

  final String title;
  final double value;
  final bool enabled;
  final ValueChanged<double> onChanged;
  final ValueChanged<double> onChangeEnd;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Opacity(
      opacity: enabled ? 1 : 0.45,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          MoliSpace.lg,
          MoliSpace.sm,
          MoliSpace.lg,
          0,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    title,
                    style: MoliType.sans(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: scheme.onSurface,
                    ),
                  ),
                ),
                Text(
                  '${(value * 100).round()}%',
                  style: MoliType.sans(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
            Slider(
              value: value.clamp(0.0, 1.0),
              divisions: 20,
              label: '${(value * 100).round()}%',
              onChanged: enabled ? onChanged : null,
              onChangeEnd: enabled ? onChangeEnd : null,
            ),
          ],
        ),
      ),
    );
  }
}
