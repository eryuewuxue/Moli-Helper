import 'package:flutter/material.dart';

/// 茉莉阅读 brand mark — the hand-drawn cobalt “M” supplied as the brand logo.
///
/// The asset is an alpha-only silhouette extracted from the original artwork.
/// Passing [foreground] tints it (used for white-on-ink watermarks and dark
/// mode chrome) while the default keeps the signature brand blue.
class MoliMark extends StatelessWidget {
  const MoliMark({super.key, this.size = 36, this.foreground});

  /// Width of the square layout box. The wide M is contained inside it.
  final double size;
  final Color? foreground;

  static const assetPath = 'assets/brand/moli_mark.png';

  @override
  Widget build(BuildContext context) {
    Widget mark = Image.asset(
      assetPath,
      width: size,
      height: size,
      // Decode near display size (1.0.14 heat/memory audit): the
      // asset is 1200px wide and this mark is shown from 28dp
      // chrome to 520dp shelf watermarks; without a cap every
      // size pinned the full-resolution decode. Bucketed to
      // 64px steps so nearby sizes share one decode.
      cacheWidth:
          ((size * MediaQuery.devicePixelRatioOf(context)) / 64).ceil() * 64,
      fit: BoxFit.contain,
      filterQuality: FilterQuality.high,
      gaplessPlayback: true,
      excludeFromSemantics: true,
    );
    final tint = foreground;
    if (tint != null) {
      final opacity = tint.a;
      mark = ColorFiltered(
        colorFilter: ColorFilter.mode(
          tint.withValues(alpha: 1),
          BlendMode.srcIn,
        ),
        child: mark,
      );
      if (opacity < 0.999) {
        mark = Opacity(opacity: opacity.clamp(0.0, 1.0), child: mark);
      }
    }
    return SizedBox(
      width: size,
      height: size,
      child: Center(child: mark),
    );
  }
}
