import 'package:flutter/material.dart';

import '../core/app_theme.dart';

/// One standalone floating button: the 1.0.3 top-bar rule.
///
/// Every top-of-screen function gets its own solid circular/capsule
/// button with its own shadow and a >=48dp touch target, instead of
/// sharing one long pill bar. Bottom bars stay long capsule bars.
/// Solid fill only — backdrop blur lives in the edge bands, never here.
class MoliFloatingButton extends StatelessWidget {
  const MoliFloatingButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.background,
    this.foreground,
    this.borderColor,
    this.label,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final Color? background;
  final Color? foreground;
  final Color? borderColor;

  /// Optional text next to the icon, turning the circle into a capsule.
  final String? label;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final semantic = MoliSemanticColors.of(context);
    // Semantic roles only (1.0.11): card surface, hairline border,
    // cold-blue MoliShadow — no black shadow / white border.
    final bg = background ?? semantic.card;
    final fg = foreground ?? scheme.onSurface;
    final border = borderColor ?? semantic.hairline;
    final content = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 21, color: fg),
        if (label != null) ...[
          const SizedBox(width: 7),
          Text(
            label!,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w600,
              color: fg,
              height: 1.1,
            ),
          ),
        ],
      ],
    );
    return Semantics(
      button: true,
      enabled: onPressed != null,
      label: tooltip,
      child: Tooltip(
        message: tooltip,
        child: DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: MoliRadius.pillBorder,
            boxShadow: MoliShadow.floating(Theme.of(context).brightness),
          ),
          child: Material(
            color: bg,
            shape: RoundedRectangleBorder(
              borderRadius: MoliRadius.pillBorder,
              side: BorderSide(color: border, width: 0.8),
            ),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onPressed,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                child: Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: label == null ? 0 : 16,
                  ),
                  child: Center(child: content),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Non-interactive floating capsule used for titles next to standalone
/// buttons (book title in the reader, app name on the shelf). It is its
/// own floating surface, not a shared bar.
class MoliFloatingCapsule extends StatelessWidget {
  const MoliFloatingCapsule({
    super.key,
    required this.child,
    this.background,
    this.borderColor,
    this.padding = const EdgeInsets.symmetric(horizontal: 16),
    this.height = 48,
    this.hugWidth = false,
    this.alignment = Alignment.centerLeft,
  });

  final Widget child;
  final Color? background;
  final Color? borderColor;
  final EdgeInsets padding;
  final double height;

  /// Hug the content width instead of expanding to the bounded width
  /// offered by the parent (shelf header capsule next to a Spacer).
  /// Default expands, for Expanded title capsules.
  final bool hugWidth;

  /// Where the child sits inside the capsule (titles default to the
  /// left edge; centred titles pass [Alignment.center]).
  final Alignment alignment;

  @override
  Widget build(BuildContext context) {
    final semantic = MoliSemanticColors.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: MoliRadius.pillBorder,
        boxShadow: MoliShadow.floating(Theme.of(context).brightness),
      ),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: background ?? semantic.card,
          borderRadius: MoliRadius.pillBorder,
          border: Border.all(
            color: borderColor ?? semantic.hairline,
            width: 0.8,
          ),
        ),
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: height),
          child: Padding(
            padding: padding,
            // heightFactor: hug the content height (growing past
            // [height] at large font scales) instead of expanding to
            // whatever height the parent offers, which stretched the
            // capsule and overflowed its inner flex in the reader
            // chrome. Width still expands when bounded (Expanded
            // title capsules) and hugs when unbounded (shelf header).
            child: Align(
              alignment: alignment,
              heightFactor: 1,
              widthFactor: hugWidth ? 1 : null,
              child: child,
            ),
          ),
        ),
      ),
    );
  }
}
