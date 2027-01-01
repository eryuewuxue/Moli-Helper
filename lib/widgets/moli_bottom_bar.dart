import 'package:flutter/material.dart';

import '../core/app_theme.dart';

/// Shared bottom floating-bar spec (1.0.4): shelf and reader use the
/// same width class (title-capsule scale, not the old narrow pill),
/// radius, shadow and height so both bars read as one system.
abstract final class MoliBottomBarSpec {
  static const double maxWidth = 520;
  static const double height = 58;
  static const double radius = 29;
  static const double sideMargin = MoliSpace.lg;
}

class MoliBottomBarItem {
  const MoliBottomBarItem({
    required this.icon,
    required this.label,
    required this.onTap,
    this.selected = false,
    this.iconColor,
    this.plusBadge = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool selected;

  final Color? iconColor;

  /// 扩展+：extension puzzle icon with a + inside it.
  final bool plusBadge;
}

/// Solid floating capsule bottom bar. [items] share the width evenly;
/// every target is at least 48dp tall. The selected item reads as an
/// accentSoft capsule with accent icon/label at w700; unselected
/// items are secondary at w500 on a transparent capsule.
/// Colours are the theme's semantic roles, read here (1.0.14):
/// card surface, ink / secondary labels, hairline border, accent
/// icon/label on an accentSoft capsule for the selected tab.
/// The old per-caller colour parameters had exactly one caller
/// passing exactly these tokens, so they are deleted — one
///基准, no way for a caller to drift from it.
class MoliBottomBar extends StatelessWidget {
  const MoliBottomBar({super.key, required this.items, this.maxWidth});

  final List<MoliBottomBarItem> items;

  /// Optional narrower cap than [MoliBottomBarSpec.maxWidth], for
  /// bars with fewer items (the 3-item root bar) so they stay a
  /// compact centred capsule instead of stretching full width.
  final double? maxWidth;

  @override
  Widget build(BuildContext context) {
    final semantic = MoliSemanticColors.of(context);
    final background = semantic.card;
    final muted = semantic.secondary;
    final accent = semantic.accent;
    final accentSoft = semantic.accentSoft;
    final borderColor = semantic.hairline;
    final screenWidth = MediaQuery.sizeOf(context).width;
    final cap = maxWidth ?? MoliBottomBarSpec.maxWidth;
    final width = (screenWidth - MoliBottomBarSpec.sideMargin * 2).clamp(
      0.0,
      cap,
    );
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.only(bottom: MoliSpace.md),
        child: Center(
          // minHeight, not height: at large system font scales the
          // icon+label column grows the bar instead of clipping.
          child: ConstrainedBox(
            key: const ValueKey('moli-bottom-bar'),
            constraints: BoxConstraints(
              minWidth: width,
              maxWidth: width,
              minHeight: MoliBottomBarSpec.height,
            ),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: background,
                borderRadius: BorderRadius.circular(MoliBottomBarSpec.radius),
                border: Border.all(color: borderColor, width: 0.8),
                boxShadow: MoliShadow.floating(Theme.of(context).brightness),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: MoliSpace.sm),
                child: Row(
                  children: [
                    for (final item in items)
                      Expanded(
                        child: Semantics(
                          button: true,
                          selected: item.selected,
                          label: item.label,
                          child: Tooltip(
                            message: item.label,
                            // Selected capsule (1.0.10): accentSoft pill
                            // behind the whole item, inset by xs so it
                            // floats inside the bar instead of touching
                            // its edges or the neighbouring item. The
                            // InkWell sits inside the capsule so the
                            // splash is clipped to the pill; the pill
                            // itself is the >=48dp touch target.
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: MoliSpace.xs,
                              ),
                              child: AnimatedContainer(
                                key: ValueKey(
                                  'moli-bottom-bar-item-${item.label}',
                                ),
                                duration: MoliMotion.fast,
                                curve: MoliMotion.curve,
                                constraints: const BoxConstraints(
                                  minHeight: MoliSpace.touchTarget,
                                ),
                                decoration: BoxDecoration(
                                  color: item.selected
                                      ? accentSoft
                                      : Colors.transparent,
                                  borderRadius: BorderRadius.circular(24),
                                ),
                                child: Material(
                                  type: MaterialType.transparency,
                                  child: InkWell(
                                    borderRadius: BorderRadius.circular(24),
                                    onTap: item.onTap,
                                    child: ConstrainedBox(
                                      constraints: const BoxConstraints(
                                        minHeight: MoliSpace.touchTarget,
                                      ),
                                      child: Column(
                                        mainAxisAlignment:
                                            MainAxisAlignment.center,
                                        crossAxisAlignment:
                                            CrossAxisAlignment.center,
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          // Framework implicit animations
                                          // for the selected state (1.0.7
                                          // audit: colour/weight used to
                                          // snap). The bar itself stays
                                          // custom — M3 NavigationBar is
                                          // a full-width bar, not this
                                          // floating capsule spec.
                                          AnimatedScale(
                                            scale: item.selected ? 1.08 : 1.0,
                                            duration: MoliMotion.fast,
                                            curve: MoliMotion.curve,
                                            child:
                                                TweenAnimationBuilder<Color?>(
                                                  tween: ColorTween(
                                                    end:
                                                        item.iconColor ??
                                                        (item.selected
                                                            ? accent
                                                            : muted),
                                                  ),
                                                  duration: MoliMotion.fast,
                                                  curve: MoliMotion.curve,
                                                  builder:
                                                      (
                                                        context,
                                                        color,
                                                        _,
                                                      ) => Stack(
                                                        alignment:
                                                            Alignment.center,
                                                        children: [
                                                          Icon(
                                                            item.icon,
                                                            size: 21,
                                                            color: color,
                                                          ),
                                                          if (item.plusBadge)
                                                            Icon(
                                                              Icons.add_rounded,
                                                              size: 11,
                                                              color: color,
                                                            ),
                                                        ],
                                                      ),
                                                ),
                                          ),
                                          const SizedBox(height: MoliSpace.xs),
                                          // Vertical padding scales
                                          // with the font so the bar
                                          // still grows at large
                                          // text scales (1.0.5)
                                          // without a tall line box
                                          // pushing the glyph high.
                                          Padding(
                                            padding: EdgeInsets.symmetric(
                                              vertical:
                                                  2 *
                                                  MediaQuery.textScalerOf(
                                                    context,
                                                  ).scale(1),
                                            ),
                                            child: AnimatedDefaultTextStyle(
                                              duration: MoliMotion.fast,
                                              curve: MoliMotion.curve,
                                              style: TextStyle(
                                                fontSize: 10.5,
                                                // Explicit line height: the
                                                // animated default style
                                                // replaces the inherited
                                                // one, and without it
                                                // large-font scaling no
                                                // longer grows the bar
                                                // (1.0.5 contract).
                                                // 1.1, not 1.45: the
                                                // tall line box left
                                                // the glyph sitting
                                                // high in the capsule
                                                // （字偏上）.
                                                height: 1.1,
                                                fontWeight: item.selected
                                                    ? FontWeight.w700
                                                    : FontWeight.w500,
                                                color: item.selected
                                                    ? accent
                                                    : muted,
                                              ),
                                              child: Text(
                                                item.label,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                              ),
                                            ),
                                          ),
                                        ],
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
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
