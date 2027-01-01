import 'package:flutter/material.dart';

import '../core/app_theme.dart';

/// One action row (1.0.14 dedup): the single implementation
/// behind the settings group rows and the book-actions sheet
/// rows, which previously hand-built the same icon + title
/// (+ subtitle / chevron) row with drifting padding and icon
/// sizes. One基准: 56dp minimum, lg/md padding, 22dp icon,
/// title 15 w500, subtitle 12.5 secondary; [destructive] speaks
/// in the error role, [showChevron] marks rows that navigate.
class MoliActionRow extends StatelessWidget {
  const MoliActionRow({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    required this.onTap,
    this.destructive = false,
    this.showChevron = false,
    this.iconColor,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final VoidCallback? onTap;
  final bool destructive;
  final bool showChevron;
  final Color? iconColor;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final titleColor = destructive ? scheme.error : scheme.onSurface;
    return Material(
      color: Colors.transparent,
      borderRadius: MoliRadius.smallBorder,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 56),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: MoliSpace.lg,
              vertical: MoliSpace.md,
            ),
            child: Row(
              // Name sits left, vertically centred in the row
              // (高低居中, not length-centred).
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Icon(
                  icon,
                  size: 22,
                  color:
                      iconColor ??
                      (destructive ? scheme.error : scheme.onSurfaceVariant),
                ),
                const SizedBox(width: MoliSpace.md),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: subtitle == null ? 1 : null,
                        overflow: subtitle == null
                            ? TextOverflow.ellipsis
                            : null,
                        style: MoliType.sans(
                          fontSize: 15,
                          fontWeight: FontWeight.w500,
                          color: titleColor,
                        ),
                      ),
                      if (subtitle != null) ...[
                        const SizedBox(height: MoliSpace.xs),
                        Text(
                          subtitle!,
                          style: MoliType.sans(
                            fontSize: 12.5,
                            height: 1.45,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                if (showChevron && onTap != null) ...[
                  const SizedBox(width: MoliSpace.md),
                  Icon(
                    Icons.chevron_right_rounded,
                    size: 20,
                    color: scheme.onSurfaceVariant,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
