import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../core/app_theme.dart';
import '../../core/image_format_support.dart';
import 'pagination.dart' show imageDecodeHeight, imageDecodeWidth;
import '../../widgets/moli_page_route.dart';

/// MIME type + file extension for saving an illustration's
/// original bytes (1.0.25): the EPUB-declared type wins, magic
/// bytes decide otherwise, PNG is the last resort.
(String, String) readerImageMime({
  String? mimeType,
  required bool isSvg,
  required Uint8List bytes,
}) {
  // AVIF/HEIC/HEIF: bytes decide the exact family, so a mislabeled gallery
  // image is saved with the extension its container really is.
  final modern = sniffModernImageFormat(bytes);
  if (modern != null) return (modern.mimeType, modern.extension);
  const known = {
    'image/png': 'png',
    'image/jpeg': 'jpg',
    'image/gif': 'gif',
    'image/webp': 'webp',
    'image/svg+xml': 'svg',
    'image/bmp': 'bmp',
    'image/avif': 'avif',
    'image/heic': 'heic',
    'image/heif': 'heif',
  };
  final declared = mimeType?.trim().toLowerCase();
  if (declared != null && known.containsKey(declared)) {
    return (declared, known[declared]!);
  }
  if (isSvg) return ('image/svg+xml', 'svg');
  bool startsWith(List<int> magic) =>
      bytes.length >= magic.length &&
      List.generate(magic.length, (i) => bytes[i] == magic[i]).every((e) => e);
  if (startsWith([0x89, 0x50, 0x4E, 0x47])) return ('image/png', 'png');
  if (startsWith([0xFF, 0xD8, 0xFF])) return ('image/jpeg', 'jpg');
  if (startsWith([0x47, 0x49, 0x46])) return ('image/gif', 'gif');
  if (bytes.length >= 12 &&
      startsWith([0x52, 0x49, 0x46, 0x46]) &&
      bytes[8] == 0x57 &&
      bytes[9] == 0x45 &&
      bytes[10] == 0x42 &&
      bytes[11] == 0x50) {
    return ('image/webp', 'webp');
  }
  if (startsWith([0x42, 0x4D])) return ('image/bmp', 'bmp');
  return ('image/png', 'png');
}

/// Full-screen image viewer (1.0.9; opened from the image
/// long-press menu since 1.0.25):
/// pinch / drag with the framework [InteractiveViewer], double-tap to
/// toggle a 2.5x zoom, tap the close button (or system back) to leave.
/// No custom gesture physics — pan/scale judgement is the framework's.
class ReaderImageViewer extends StatefulWidget {
  const ReaderImageViewer({
    super.key,
    this.bytes,
    this.svgText,
    this.isSvg = false,
    this.caption,
    this.onSaveToGallery,
    this.onSaveToFile,
  });

  /// Raster or SVG asset bytes; null when only [svgText] is available.
  final Uint8List? bytes;

  /// Inline SVG markup (EPUB), painted as vector so zoom stays crisp.
  final String? svgText;
  final bool isSvg;
  final String? caption;

  /// Batch52: bottom 保存到相册 / 保存到文件 actions, same as the
  /// comic preview. Null (table viewer / other callers) hides them.
  final Future<void> Function()? onSaveToGallery;
  final Future<void> Function()? onSaveToFile;

  @override
  State<ReaderImageViewer> createState() => _ReaderImageViewerState();
}

class _ReaderImageViewerState extends State<ReaderImageViewer> {
  Widget _image(BuildContext context, Size viewport) {
    final svgText = widget.svgText;
    if (svgText != null) {
      return SvgPicture.string(
        svgText,
        fit: BoxFit.contain,
        placeholderBuilder: (_) => const SizedBox.shrink(),
        errorBuilder: (_, _, _) => _fallback(),
      );
    }
    final bytes = widget.bytes;
    if (bytes == null) return _fallback();
    if (widget.isSvg) {
      return SvgPicture.memory(
        bytes,
        fit: BoxFit.contain,
        placeholderBuilder: (_) => const SizedBox.shrink(),
        errorBuilder: (_, _, _) => _fallback(),
      );
    }
    final dpr = MediaQuery.devicePixelRatioOf(context);
    // Decode above display size so pinch zoom stays sharp, but keep
    // both dimensions bounded (a 3200px cap per side): an unbounded
    // decode of a 200MB book's plate would spike memory on open.
    return Image(
      image: ResizeImage(
        MemoryImage(bytes),
        width: imageDecodeWidth(
          displayWidth: viewport.width * 2,
          devicePixelRatio: dpr,
        ).clamp(320, 3200),
        height: imageDecodeHeight(
          displayHeight: viewport.height * 2,
          devicePixelRatio: dpr,
        ).clamp(320, 3200),
        policy: ResizeImagePolicy.fit,
      ),
      fit: BoxFit.contain,
      filterQuality: FilterQuality.medium,
      gaplessPlayback: true,
      errorBuilder: (_, _, _) => _fallback(),
    );
  }

  Widget _fallback() => const Center(
    child: Text(
      '[ 图片未能载入 ]',
      style: TextStyle(color: Colors.white70, fontSize: 14),
    ),
  );

  @override
  Widget build(BuildContext context) {
    return _ZoomableScaffold(
      caption: widget.caption,
      onSaveToGallery: widget.onSaveToGallery,
      onSaveToFile: widget.onSaveToFile,
      closeTooltip: '关闭图片',
      // The image fills the viewport (contain); fit scale is 1.
      naturalSize: null,
      maxScale: 5,
      childBuilder: _image,
    );
  }
}

/// Full-screen table viewer (1.0.35): the whole table first fits
/// the viewport (however small that makes the type), then pinch
/// / drag / double-tap zoom into the vector text layer — the
/// table analogue of [ReaderImageViewer], opened from the table
/// long-press menu. [table] is built at its natural (unshrunk)
/// geometry; [naturalSize] is that geometry's size.
class ReaderTableViewer extends StatelessWidget {
  const ReaderTableViewer({
    super.key,
    required this.table,
    required this.naturalSize,
    this.caption,
  });

  final Widget table;
  final Size naturalSize;
  final String? caption;

  @override
  Widget build(BuildContext context) {
    return _ZoomableScaffold(
      caption: caption,
      closeTooltip: '关闭表格',
      naturalSize: naturalSize,
      maxScale: 6,
      childBuilder: (_, _) => table,
    );
  }
}

/// Shared zoom shell (1.0.35, extracted from the image viewer):
/// framework [InteractiveViewer] pan/pinch, double-tap toggles
/// between fit and 2.5x-fit zoom about the centre, close button
/// + caption. A null [naturalSize] means the child already fills
/// the viewport (image, fit = 1, constrained); a real size means
/// the child keeps its natural geometry (table, unconstrained)
/// and starts scaled to fit wholly inside the viewport.
class _ZoomableScaffold extends StatefulWidget {
  const _ZoomableScaffold({
    required this.childBuilder,
    required this.naturalSize,
    required this.maxScale,
    required this.closeTooltip,
    this.caption,
    this.onSaveToGallery,
    this.onSaveToFile,
  });

  final Widget Function(BuildContext context, Size viewport) childBuilder;
  final Size? naturalSize;
  final double maxScale;
  final String closeTooltip;
  final String? caption;
  final Future<void> Function()? onSaveToGallery;
  final Future<void> Function()? onSaveToFile;

  @override
  State<_ZoomableScaffold> createState() => _ZoomableScaffoldState();
}

class _ZoomableScaffoldState extends State<_ZoomableScaffold>
    with SingleTickerProviderStateMixin {
  final TransformationController _transform = TransformationController();
  late final AnimationController _zoomAnim;
  Animation<Matrix4>? _zoomTween;

  /// Viewport the current fit transform was computed for, and
  /// whether the user is still at fit (rotation re-fits only
  /// then; a zoomed-in view is never yanked away).
  Size? _fitViewport;
  bool _atFit = true;

  @override
  void initState() {
    super.initState();
    _zoomAnim = AnimationController(vsync: this, duration: MoliMotion.normal);
    _zoomAnim.addListener(() {
      final tween = _zoomTween;
      if (tween != null) _transform.value = tween.value;
    });
  }

  @override
  void dispose() {
    _zoomAnim.dispose();
    _transform.dispose();
    super.dispose();
  }

  double _fitScale(Size viewport) {
    final natural = widget.naturalSize;
    if (natural == null || natural.width <= 0 || natural.height <= 0) {
      return 1;
    }
    return math
        .min(viewport.width / natural.width, viewport.height / natural.height)
        .clamp(0.05, 1.0);
  }

  Matrix4 _centred(Size viewport, double scale) {
    final natural = widget.naturalSize ?? viewport;
    return Matrix4.identity()
      ..translateByDouble(
        (viewport.width - natural.width * scale) / 2,
        (viewport.height - natural.height * scale) / 2,
        0,
        1,
      )
      ..scaleByDouble(scale, scale, scale, 1);
  }

  void _toggleZoom(Size viewport) {
    final fit = _fitScale(viewport);
    final current = _transform.value.getMaxScaleOnAxis();
    final zoomed = current > fit * 1.05;
    final targetScale = zoomed ? fit : math.min(widget.maxScale, fit * 2.5);
    _atFit = zoomed;
    _zoomTween = Matrix4Tween(
      begin: _transform.value,
      end: _centred(viewport, targetScale),
    ).animate(CurvedAnimation(parent: _zoomAnim, curve: MoliMotion.curve));
    _zoomAnim.forward(from: 0);
  }

  @override
  Widget build(BuildContext context) {
    final caption = widget.caption?.trim();
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        fit: StackFit.expand,
        children: [
          LayoutBuilder(
            builder: (context, constraints) {
              final viewport = Size(
                constraints.maxWidth,
                constraints.maxHeight,
              );
              final fit = _fitScale(viewport);
              if (_fitViewport != viewport) {
                final first = _fitViewport == null;
                _fitViewport = viewport;
                if (first || _atFit) {
                  // Post-frame: mutating the controller during
                  // build would notify InteractiveViewer mid-layout.
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (mounted && _atFit) {
                      _transform.value = _centred(viewport, fit);
                    }
                  });
                }
              }
              final natural = widget.naturalSize;
              return GestureDetector(
                onDoubleTap: () => _toggleZoom(viewport),
                child: InteractiveViewer(
                  // A pinch/drag during the double-tap zoom tween
                  // wins immediately (1.0.14): without this the
                  // tween listener kept overwriting the transform
                  // under the user's fingers until it finished —
                  // two gesture owners fighting over one matrix.
                  onInteractionStart: (_) {
                    _zoomAnim.stop();
                    _atFit = false;
                  },
                  transformationController: _transform,
                  minScale: fit,
                  maxScale: widget.maxScale,
                  constrained: natural == null,
                  boundaryMargin: const EdgeInsets.all(48),
                  child: SizedBox(
                    width: natural?.width ?? viewport.width,
                    height: natural?.height ?? viewport.height,
                    child: widget.childBuilder(context, viewport),
                  ),
                ),
              );
            },
          ),
          SafeArea(
            child: Align(
              alignment: Alignment.topLeft,
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Material(
                  color: Colors.white.withValues(alpha: 0.14),
                  shape: const CircleBorder(),
                  clipBehavior: Clip.antiAlias,
                  child: IconButton(
                    tooltip: widget.closeTooltip,
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close_rounded, color: Colors.white),
                    constraints: const BoxConstraints(
                      minWidth: 48,
                      minHeight: 48,
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (widget.onSaveToGallery != null || widget.onSaveToFile != null)
            SafeArea(
              top: false,
              child: Align(
                alignment: Alignment.bottomCenter,
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 18),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      if (widget.onSaveToGallery != null)
                        FilledButton.tonalIcon(
                          onPressed: () => widget.onSaveToGallery!(),
                          icon: const Icon(
                            Icons.photo_library_outlined,
                            size: 18,
                          ),
                          label: const Text('保存到相册'),
                        ),
                      if (widget.onSaveToGallery != null &&
                          widget.onSaveToFile != null)
                        const SizedBox(width: 12),
                      if (widget.onSaveToFile != null)
                        FilledButton.tonalIcon(
                          onPressed: () => widget.onSaveToFile!(),
                          icon: const Icon(Icons.save_alt_rounded, size: 18),
                          label: const Text('保存到文件'),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          if (caption != null && caption.isNotEmpty)
            SafeArea(
              top: false,
              child: Align(
                alignment: Alignment.bottomCenter,
                child: Padding(
                  padding: EdgeInsets.fromLTRB(
                    24,
                    0,
                    24,
                    (widget.onSaveToGallery != null ||
                            widget.onSaveToFile != null)
                        ? 84
                        : 24,
                  ),
                  child: Text(
                    caption,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      color: Colors.white70,
                      fontSize: 13,
                      height: 1.5,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Opens [ReaderImageViewer] as a full-screen framework route.
Future<void> showReaderImageViewer(
  BuildContext context, {
  Uint8List? bytes,
  String? svgText,
  bool isSvg = false,
  String? caption,
  Future<void> Function()? onSaveToGallery,
  Future<void> Function()? onSaveToFile,
}) {
  return Navigator.of(context).push<void>(
    MoliPageRoute<void>(
      // No fullscreenDialog (1.0.11): it suppresses the previous
      // route's transition, so the reader stayed static under this
      // page while every other reader push （搜索/划线） runs the one
      // PageTransitionsTheme animation on both routes. Plain
      // MaterialPageRoute keeps enter/return/predictive-back
      // identical to the rest of the app.
      builder: (_) => ReaderImageViewer(
        bytes: bytes,
        svgText: svgText,
        isSvg: isSvg,
        caption: caption,
        onSaveToGallery: onSaveToGallery,
        onSaveToFile: onSaveToFile,
      ),
    ),
  );
}

/// Opens [ReaderTableViewer] as a full-screen framework route
/// (1.0.35), beside [showReaderImageViewer] with the same
/// enter/return/predictive-back behaviour.
Future<void> showReaderTableViewer(
  BuildContext context, {
  required Widget table,
  required Size naturalSize,
  String? caption,
}) {
  return Navigator.of(context).push<void>(
    MoliPageRoute<void>(
      builder: (_) => ReaderTableViewer(
        table: table,
        naturalSize: naturalSize,
        caption: caption,
      ),
    ),
  );
}
