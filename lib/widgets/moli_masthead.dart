import 'package:flutter/material.dart';

import '../core/app_theme.dart';

/// Root-page masthead (1.0.14 dedup): the one rule + overline +
/// serif title block both root pages （书架/设置） open with.
/// Previously each page hand-built its own copy with drifting
/// gaps (10/15dp on the shelf, 12/16dp in settings); spacing is
/// now the token values everywhere. [subtitle] and [trailing]
/// are the shelf's stats line / stats row; settings passes
/// neither.
class MoliMasthead extends StatelessWidget {
  const MoliMasthead({
    super.key,
    this.overline,
    required this.title,
    required this.compact,
    this.subtitle,
    this.trailing,
  });

  final String? overline;
  final String title;
  final bool compact;
  final String? subtitle;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (overline != null) ...[
                Row(
                  children: [
                    Container(
                      width: 24,
                      height: 1.3,
                      color: scheme.onSurface.withValues(alpha: 0.7),
                    ),
                    const SizedBox(width: MoliSpace.md),
                    Flexible(
                      child: ExcludeSemantics(
                        child: Text(
                          overline!,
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
                const SizedBox(height: MoliSpace.lg),
              ],
              Semantics(
                header: true,
                child: Text(
                  title,
                  style: MoliType.serif(
                    fontSize: compact ? 36 : 48,
                    fontWeight: FontWeight.w700,
                    color: scheme.onSurface,
                    height: 1.12,
                    letterSpacing: compact ? 1.4 : 2.2,
                  ),
                ),
              ),
              if (subtitle != null) ...[
                const SizedBox(height: MoliSpace.sm),
                Text(
                  subtitle!,
                  style: MoliType.sans(
                    fontSize: compact ? 12.5 : 13.5,
                    color: scheme.onSurfaceVariant,
                    height: 1.5,
                    letterSpacing: 0.3,
                  ),
                ),
              ],
            ],
          ),
        ),
        ?trailing,
      ],
    );
  }
}
