import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../core/app_theme.dart';
import 'svg_raster_cache.dart';

class CoverPalette {
  const CoverPalette({
    required this.start,
    required this.end,
    required this.ink,
    required this.soft,
  });

  final Color start;
  final Color end;
  final Color ink;
  final Color soft;
}

/// Generated-cover palettes (1.0.9): every variant lives in the
/// 黛蓝 (dai-blue) family — deep indigo/slate blues with cream ink —
/// so a book without artwork still looks like a designed clothbound
/// edition, never a grey/white placeholder. The seed only picks
/// which shade of dai-blue a book wears.
const _coverPalettes = <CoverPalette>[
  // 黛蓝
  CoverPalette(
    start: Color(0xFF33506B),
    end: Color(0xFF16283C),
    ink: Color(0xFFF4EFE2),
    soft: Color(0xFFB9C9D8),
  ),
  // 藏青
  CoverPalette(
    start: Color(0xFF2B3A5E),
    end: Color(0xFF121C33),
    ink: Color(0xFFF2EDDE),
    soft: Color(0xFFAEBBD6),
  ),
  // 青黛
  CoverPalette(
    start: Color(0xFF2E5560),
    end: Color(0xFF122A31),
    ink: Color(0xFFEFF2E4),
    soft: Color(0xFFACC6C4),
  ),
  // 黛紫蓝
  CoverPalette(
    start: Color(0xFF3D4468),
    end: Color(0xFF1B1F38),
    ink: Color(0xFFF3EDF2),
    soft: Color(0xFFBCC0D8),
  ),
  // 海军蓝
  CoverPalette(
    start: Color(0xFF274B73),
    end: Color(0xFF0F2742),
    ink: Color(0xFFF5F0E1),
    soft: Color(0xFFB4CBE2),
  ),
  // 石青黛
  CoverPalette(
    start: Color(0xFF3A5A74),
    end: Color(0xFF1A3045),
    ink: Color(0xFFF6F1E3),
    soft: Color(0xFFBFD2DE),
  ),
  // 墨蓝
  CoverPalette(
    start: Color(0xFF232F45),
    end: Color(0xFF0B1120),
    ink: Color(0xFFF1EBDB),
    soft: Color(0xFFA9B6CC),
  ),
  // 黛青
  CoverPalette(
    start: Color(0xFF2F5D5A),
    end: Color(0xFF132E2C),
    ink: Color(0xFFEFF3E2),
    soft: Color(0xFFABC9BE),
  ),
];

/// Rounds a physical-pixel decode size up to a multiple of 64.
///
/// BookCover is shown at many sizes (28x38 in the reader chrome, ~82x123
/// in the action sheet, grid/continue cards on the shelf); bucketing keeps
/// the number of distinct decodes small instead of re-decoding at every
/// window-resize step, at the cost of decoding slightly larger.
int _decodeBucket(double physicalPixels) =>
    math.max(64, (physicalPixels / 64).ceil() * 64);

/// Sniff results by bytes identity (1.0.16): covers/backgrounds rebuild
/// on every shelf scroll step, and re-scanning 1 KB + allocating a
/// lower-cased string per build was pure waste. Cover bytes are
/// immutable once imported, so the first verdict stays valid for the
/// lifetime of the [Uint8List] instance; the Expando does not keep
/// evicted bytes alive.
final Expando<bool> _svgSniffCache = Expando<bool>('looksLikeSvgBytes');

/// How many times the sniff actually scanned bytes (cache misses).
/// A repeat call with the same instance must not move this counter.
@visibleForTesting
int debugSvgSniffScanCount = 0;

/// Whether [bytes] look like SVG markup (EPUB covers/backgrounds are
/// sometimes `.svg` entries; `Image.memory` cannot decode those).
bool looksLikeSvgBytes(Uint8List bytes) {
  final cached = _svgSniffCache[bytes];
  if (cached != null) return cached;
  debugSvgSniffScanCount++;
  final head = String.fromCharCodes(bytes.take(1024).where((b) => b < 128))
      .toLowerCase();
  final result = head.contains('<svg');
  _svgSniffCache[bytes] = result;
  return result;
}

/// First visible character of a title for the generated cover's
/// large initial / watermark. Punctuation-only or empty titles fall
/// back to 书 so the cover never renders blank.
String generatedCoverInitial(String title) {
  for (final char in title.characters) {
    if (char.trim().isEmpty) continue;
    if ('《》〈〉「」『』【】()（）[]·・-—_'.contains(char)) continue;
    return char;
  }
  return '书';
}

CoverPalette coverPaletteFor(String seed) {
  var hash = 0;
  for (final unit in seed.codeUnits) {
    hash = (hash * 31 + unit) & 0x7fffffff;
  }
  return _coverPalettes[hash % _coverPalettes.length];
}

/// A book cover that prefers the actual imported artwork and falls back to a
/// designed typographic cover (never a grey placeholder). There is no
/// shared-element flight between shelf and reader: opening a book is a plain
/// page transition (predictive back on Android).
class BookCover extends StatelessWidget {
  const BookCover({
    super.key,
    required this.title,
    required this.author,
    required this.seed,
    this.imageBytes,
    this.borderRadius = const BorderRadius.all(Radius.circular(14)),
    this.shadows,
    this.generatedEditionLabel,
  });

  final String title;
  final String author;
  final String seed;
  final Uint8List? imageBytes;
  final BorderRadius borderRadius;
  final List<BoxShadow>? shadows;
  final String? generatedEditionLabel;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final editionLabel =
        generatedEditionLabel ??
        (seed.startsWith('online_')
            ? '在线书源 · ONLINE EDITION'
            : '本地藏书 · LOCAL EDITION');
    final shadow =
        shadows ??
        [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.45 : 0.17),
            blurRadius: 26,
            offset: const Offset(0, 14),
            spreadRadius: -8,
          ),
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.28 : 0.06),
            blurRadius: 5,
            offset: const Offset(0, 2),
          ),
        ];

    Widget content = ClipRRect(
      borderRadius: borderRadius,
      // No artwork (none imported, still loading, or evicted from the
      // cover cache) falls back to the generated typographic cover.
      child: imageBytes != null
          ? LayoutBuilder(
              builder: (context, constraints) {
                // Decode near the displayed size instead of pinning the
                // full-resolution original in the image cache. Height is
                // derived from the box aspect ratio so the decoded image
                // is not stretched. ResizeImage never upscales past the
                // intrinsic size, so small covers are not blown up.
                final dpr = MediaQuery.devicePixelRatioOf(context);
                int? cacheWidth;
                int? cacheHeight;
                if (constraints.maxWidth.isFinite && constraints.maxWidth > 0) {
                  cacheWidth = _decodeBucket(constraints.maxWidth * dpr);
                  if (constraints.maxHeight.isFinite &&
                      constraints.maxHeight > 0) {
                    cacheHeight =
                        (cacheWidth *
                                constraints.maxHeight /
                                constraints.maxWidth)
                            .ceil();
                  }
                } else if (constraints.maxHeight.isFinite &&
                    constraints.maxHeight > 0) {
                  cacheHeight = _decodeBucket(constraints.maxHeight * dpr);
                }
                if (looksLikeSvgBytes(imageBytes!)) {
                  final fallback = _GeneratedCover(
                    title: title,
                    author: author,
                    seed: seed,
                    editionLabel: editionLabel,
                  );
                  // Pre-rasterized at the same decode bucket the raster
                  // path uses (cacheWidth/cacheHeight dual limits), so
                  // shelf scroll recycling reuses the ui.Image instead
                  // of re-parsing + re-rasterizing the vector drawing.
                  // Unbounded boxes (no bucket) keep the plain
                  // SvgPicture path and its intrinsic sizing.
                  if (cacheWidth != null && cacheHeight != null) {
                    return SvgRasterCover(
                      bytes: imageBytes!,
                      widthPx: cacheWidth,
                      heightPx: cacheHeight,
                      placeholder: fallback,
                    );
                  }
                  return SvgPicture.memory(
                    imageBytes!,
                    fit: BoxFit.cover,
                    width: double.infinity,
                    height: double.infinity,
                    placeholderBuilder: (_) => fallback,
                    errorBuilder: (_, _, _) => fallback,
                  );
                }
                return Image.memory(
                  imageBytes!,
                  fit: BoxFit.cover,
                  width: double.infinity,
                  height: double.infinity,
                  cacheWidth: cacheWidth,
                  cacheHeight: cacheHeight,
                  filterQuality: FilterQuality.medium,
                  gaplessPlayback: true,
                  errorBuilder: (_, _, _) => _GeneratedCover(
                    title: title,
                    author: author,
                    seed: seed,
                    editionLabel: editionLabel,
                  ),
                );
              },
            )
          : _GeneratedCover(
              title: title,
              author: author,
              seed: seed,
              editionLabel: editionLabel,
            ),
    );

    content = DecoratedBox(
      decoration: BoxDecoration(borderRadius: borderRadius, boxShadow: shadow),
      child: content,
    );

    // Decorative: the generated cover repeats title/author as artwork;
    // surrounding cards/labels announce the book, so keep the cover
    // (and its typographic fallback) out of the semantics tree.
    return ExcludeSemantics(child: content);
  }
}

class _GeneratedCover extends StatelessWidget {
  const _GeneratedCover({
    required this.title,
    required this.author,
    required this.seed,
    required this.editionLabel,
    this.forceFull = false,
  });

  final String title;
  final String author;
  final String seed;
  final String editionLabel;
  final bool forceFull;

  @override
  Widget build(BuildContext context) {
    final palette = coverPaletteFor(seed);
    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth.isFinite ? constraints.maxWidth : 180.0;
        final h = constraints.maxHeight.isFinite
            ? constraints.maxHeight
            : 260.0;
        if (w < 92 && !forceFull) {
          // Small layouts (list rows, continue card) show the very same
          // full cover as grid tiles, uniformly scaled down. The old
          // compact variant dropped the title/author, so switching
          // layouts changed the book's cover artwork itself.
          return FittedBox(
            fit: BoxFit.contain,
            child: SizedBox(
              width: 180,
              height: 270,
              child: _GeneratedCover(
                title: title,
                author: author,
                seed: seed,
                editionLabel: editionLabel,
                forceFull: true,
              ),
            ),
          );
        }
        return DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [palette.start, palette.end],
            ),
          ),
          child: Stack(
            fit: StackFit.expand,
            children: [
              // Fine concentric-arc pattern in the top corner and a
              // large ghost initial behind the title block: the
              // 纹样 + 首字 identity of the generated cover.
              Positioned.fill(
                child: CustomPaint(
                  painter: _CoverPatternPainter(
                    color: palette.ink.withValues(alpha: 0.07),
                  ),
                ),
              ),
              Positioned(
                right: -w * 0.08,
                bottom: -h * 0.04,
                child: Text(
                  generatedCoverInitial(title),
                  style: MoliType.serif(
                    fontSize: w * 0.92,
                    fontWeight: FontWeight.w700,
                    color: palette.ink.withValues(alpha: 0.10),
                    height: 1.0,
                  ),
                ),
              ),
              Positioned(
                right: -w * 0.24,
                bottom: -h * 0.12,
                child: _GhostPetal(color: palette.ink.withValues(alpha: 0.09)),
              ),
              // A fine vertical spine rule, like a clothbound hardback.
              Positioned(
                left: w * 0.105,
                top: 0,
                bottom: 0,
                child: Container(
                  width: 1,
                  color: palette.ink.withValues(alpha: 0.16),
                ),
              ),
              Padding(
                padding: EdgeInsets.fromLTRB(
                  w * 0.19,
                  h * 0.105,
                  w * 0.11,
                  h * 0.09,
                ),
                child: _buildFull(palette, w, h),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildFull(CoverPalette palette, double w, double h) {
    final titleSize = title.length <= 4
        ? 25.0
        : title.length <= 7
        ? 21.0
        : title.length <= 11
        ? 18.0
        : title.length <= 18
        ? 15.5
        : 13.0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Container(width: w * 0.16, height: 1.6, color: palette.ink),
            SizedBox(width: w * 0.045),
            Flexible(
              child: Text(
                'MOLI LIBRARY',
                maxLines: 1,
                overflow: TextOverflow.clip,
                style: MoliType.sans(
                  fontSize: math.max(6.0, w * 0.048),
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1.4,
                  color: palette.soft,
                ),
              ),
            ),
          ],
        ),
        SizedBox(height: math.max(8, h * 0.055)),
        Expanded(
          child: Align(
            alignment: Alignment.topLeft,
            child: Text(
              title,
              maxLines: 4,
              overflow: TextOverflow.ellipsis,
              style: MoliType.serif(
                fontSize: titleSize,
                fontWeight: FontWeight.w700,
                color: palette.ink,
                height: 1.34,
                letterSpacing: 0.8,
              ),
            ),
          ),
        ),
        Container(
          width: w * 0.22,
          height: 1,
          color: palette.ink.withValues(alpha: 0.28),
        ),
        SizedBox(height: h * 0.045),
        Text(
          author,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: MoliType.sans(
            fontSize: math.max(8.5, w * 0.067),
            fontWeight: FontWeight.w500,
            color: palette.soft,
            letterSpacing: 0.5,
          ),
        ),
        SizedBox(height: h * 0.012),
        Text(
          editionLabel,
          maxLines: 1,
          overflow: TextOverflow.clip,
          style: MoliType.sans(
            fontSize: math.max(5.5, w * 0.042),
            fontWeight: FontWeight.w600,
            letterSpacing: 1.1,
            color: palette.soft.withValues(alpha: 0.72),
          ),
        ),
      ],
    );
  }
}

/// Concentric arcs radiating from the top-right corner — a quiet
/// clothbound endpaper pattern, drawn once per cover size.
class _CoverPatternPainter extends CustomPainter {
  _CoverPatternPainter({required this.color});
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    final centre = Offset(size.width * 1.02, -size.height * 0.04);
    final step = size.width * 0.16;
    for (var i = 1; i <= 6; i++) {
      canvas.drawCircle(centre, step * i, paint);
    }
    // A short double rule near the bottom, like a colophon mark.
    final y = size.height * 0.94;
    canvas.drawLine(
      Offset(size.width * 0.19, y),
      Offset(size.width * 0.42, y),
      paint,
    );
    canvas.drawLine(
      Offset(size.width * 0.19, y + 4),
      Offset(size.width * 0.34, y + 4),
      paint,
    );
  }

  @override
  bool shouldRepaint(covariant _CoverPatternPainter oldDelegate) =>
      oldDelegate.color != color;
}

class _GhostPetal extends StatelessWidget {
  const _GhostPetal({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      size: const Size(170, 170),
      painter: _GhostPetalPainter(color),
    );
  }
}

class _GhostPetalPainter extends CustomPainter {
  _GhostPetalPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final c = Offset(size.width / 2, size.height / 2);
    final paint = Paint()..color = color;
    for (var i = 0; i < 5; i++) {
      canvas.save();
      canvas.translate(c.dx, c.dy);
      canvas.rotate(i * 2 * math.pi / 5);
      final path = Path()
        ..moveTo(0, -size.height * 0.03)
        ..cubicTo(
          -size.width * 0.26,
          -size.height * 0.16,
          -size.width * 0.24,
          -size.height * 0.44,
          0,
          -size.height * 0.45,
        )
        ..cubicTo(
          size.width * 0.24,
          -size.height * 0.44,
          size.width * 0.26,
          -size.height * 0.16,
          0,
          -size.height * 0.03,
        )
        ..close();
      canvas.drawPath(path, paint);
      canvas.restore();
    }
    canvas.drawCircle(c, size.width * 0.06, Paint()..color = color);
  }

  @override
  bool shouldRepaint(covariant _GhostPetalPainter oldDelegate) =>
      oldDelegate.color != color;
}
