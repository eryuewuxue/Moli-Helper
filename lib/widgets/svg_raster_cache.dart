import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

/// Pre-rasterized SVG cover cache (1.0.16).
///
/// `SvgPicture.memory` re-decodes the compiled picture and re-rasterizes
/// the vector drawing on every mount, so scrolling the shelf (which
/// recycles cover widgets) repeats parse + raster work for the same
/// artwork. This cache rasterizes each SVG once per display-size bucket
/// into a [ui.Image] and hands the same image back on rebuild, so a
/// recycled cover paints synchronously with no placeholder flash.
///
/// Keys are the *identity* of the bytes object plus the pixel bucket:
/// cover bytes are treated as immutable once imported (the same
/// assumption [looksLikeSvgBytes] makes), and the repository hands out
/// the same [Uint8List] instance for a book's cover. The SVG theme is
/// not part of the key — the app installs no `DefaultSvgTheme`, so every
/// cover parses with flutter_svg's default theme exactly as
/// `SvgPicture.memory` did.
///
/// Capacity is bounded (32 entries / 16 MiB of RGBA by default) with LRU
/// eviction. Entries still referenced by a mounted widget are never
/// evicted (disposing a [ui.Image] that is being painted would blank
/// the cover); the cache may exceed its caps only while that many
/// covers are simultaneously on screen, and trims on release.
class SvgRasterCache {
  SvgRasterCache._();

  static final SvgRasterCache instance = SvgRasterCache._();

  static const int defaultMaxEntries = 32;
  static const int defaultMaxBytes = 16 * 1024 * 1024;

  int _maxEntries = defaultMaxEntries;
  int _maxBytes = defaultMaxBytes;

  /// bytes identity -> (width, height) bucket -> entry. Expando keys do
  /// not keep the bytes alive.
  final Expando<Map<(int, int), SvgRasterEntry>> _byBytes =
      Expando<Map<(int, int), SvgRasterEntry>>('svgRasterCache');

  /// All live entries in LRU order (least recently used first).
  final List<SvgRasterEntry> _lru = <SvgRasterEntry>[];
  int _retainedBytes = 0;
  int _parseCount = 0;

  /// Number of entries currently retained (referenced or cached).
  int get debugEntryCount => _lru.length;

  /// RGBA bytes retained by completed entries.
  int get debugRetainedBytes => _retainedBytes;

  /// How many SVG parses/rasterizations have been started. A cache hit
  /// must not move this counter.
  int get debugParseCount => _parseCount;

  /// Acquires the entry for [bytes] at the [width]x[height] pixel
  /// bucket, starting the parse + rasterize on first use. Every acquire
  /// must be paired with [release]. [context] is only used for the
  /// first parse (SVG theme/locale), mirroring `SvgPicture.memory`.
  SvgRasterEntry acquire(
    Uint8List bytes,
    int width,
    int height, {
    BuildContext? context,
  }) {
    final buckets = _byBytes[bytes] ??= <(int, int), SvgRasterEntry>{};
    var entry = buckets[(width, height)];
    if (entry == null || entry._evicted) {
      entry = SvgRasterEntry._(bytes, width, height);
      buckets[(width, height)] = entry;
      _lru.add(entry);
      _startLoad(entry, bytes, context);
    } else {
      _lru.remove(entry);
      _lru.add(entry);
    }
    entry._refCount++;
    _trim();
    return entry;
  }

  /// Releases a reference taken by [acquire]. The entry stays cached
  /// (subject to the caps) so the next mount reuses the raster.
  void release(SvgRasterEntry entry) {
    assert(entry._refCount > 0, 'SvgRasterEntry released too many times');
    entry._refCount--;
    _trim();
  }

  void _startLoad(
    SvgRasterEntry entry,
    Uint8List bytes,
    BuildContext? context,
  ) {
    _parseCount++;
    entry._future = _rasterize(bytes, entry.width, entry.height, context)
        .then((image) {
          entry._image = image;
          entry._failed = image == null;
          if (image != null) {
            entry._byteSize = image.width * image.height * 4;
            if (!entry._evicted) _retainedBytes += entry._byteSize;
          }
          if (entry._evicted) {
            // Evicted while loading: nobody will paint this raster.
            image?.dispose();
            entry._image = null;
          } else {
            _trim();
          }
          return entry._image;
        })
        .catchError((Object _) {
          entry._failed = true;
          return null;
        });
  }

  Future<ui.Image?> _rasterize(
    Uint8List bytes,
    int width,
    int height,
    BuildContext? context,
  ) async {
    final info = await vg.loadPicture(SvgBytesLoader(bytes), context);
    try {
      final src = info.size;
      if (src.width <= 0 || src.height <= 0 || width <= 0 || height <= 0) {
        return null;
      }
      // BoxFit.cover, centred — identical framing to the previous
      // SvgPicture(fit: BoxFit.cover).
      final scale = math.max(width / src.width, height / src.height);
      final recorder = ui.PictureRecorder();
      Canvas(recorder)
        ..clipRect(Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()))
        ..translate(
          (width - src.width * scale) / 2,
          (height - src.height * scale) / 2,
        )
        ..scale(scale)
        ..drawPicture(info.picture);
      final picture = recorder.endRecording();
      try {
        return await picture.toImage(width, height);
      } finally {
        picture.dispose();
      }
    } finally {
      info.picture.dispose();
    }
  }

  void _trim() {
    while (_lru.length > _maxEntries || _retainedBytes > _maxBytes) {
      final victim = _lru.where((e) => e._refCount == 0).firstOrNull;
      if (victim == null) return; // everything on screen; trim on release
      _evict(victim);
    }
  }

  void _evict(SvgRasterEntry entry) {
    entry._evicted = true;
    _lru.remove(entry);
    final bytes = entry._bytesRef.target;
    if (bytes != null) {
      final buckets = _byBytes[bytes];
      if (buckets != null &&
          identical(buckets[(entry.width, entry.height)], entry)) {
        buckets.remove((entry.width, entry.height));
      }
    }
    if (entry._image != null) {
      _retainedBytes -= entry._byteSize;
      entry._image!.dispose();
      entry._image = null;
    }
  }

  /// Test hook: shrink the caps to exercise eviction without mounting
  /// dozens of covers. Restores via [debugReset].
  @visibleForTesting
  void debugSetLimits({int? maxEntries, int? maxBytes}) {
    if (maxEntries != null) _maxEntries = maxEntries;
    if (maxBytes != null) _maxBytes = maxBytes;
    _trim();
  }

  /// Test hook: drop every unreferenced entry and restore default caps.
  /// Referenced entries (mounted widgets) are left alone.
  @visibleForTesting
  void debugReset() {
    _maxEntries = defaultMaxEntries;
    _maxBytes = defaultMaxBytes;
    for (final entry in List<SvgRasterEntry>.of(_lru)) {
      if (entry._refCount == 0) _evict(entry);
    }
  }
}

/// One cached raster. Owned by [SvgRasterCache]; widgets hold it via
/// acquire/release and read [image] / [failed] / [future].
class SvgRasterEntry {
  SvgRasterEntry._(Uint8List bytes, this.width, this.height)
    : _bytesRef = WeakReference<Uint8List>(bytes);

  final int width;
  final int height;
  final WeakReference<Uint8List> _bytesRef;

  int _refCount = 0;
  int _byteSize = 0;
  bool _evicted = false;
  bool _failed = false;
  ui.Image? _image;
  Future<ui.Image?>? _future;

  /// The rasterized cover, once ready. Non-null on a cache hit, so a
  /// rebuilt widget can paint it in its first frame.
  ui.Image? get image => _image;

  /// True when parsing/rasterizing failed (broken SVG): show fallback.
  bool get failed => _failed;

  /// Completes with [image] (or null on failure) when loading finishes.
  Future<ui.Image?> get future => _future ?? Future<ui.Image?>.value(_image);
}

/// An SVG cover backed by [SvgRasterCache]: shows [placeholder] while
/// the first rasterization runs (or if it fails), then the cached
/// raster. Rebuilding with the same bytes + bucket reuses the raster
/// synchronously — no re-parse, no placeholder flash.
class SvgRasterCover extends StatefulWidget {
  const SvgRasterCover({
    super.key,
    required this.bytes,
    required this.widthPx,
    required this.heightPx,
    required this.placeholder,
  });

  final Uint8List bytes;

  /// Display-size bucket in physical pixels (already bucketed by the
  /// caller, same values used as raster decode limits).
  final int widthPx;
  final int heightPx;

  /// Shown while loading and on failure (the generated cover).
  final Widget placeholder;

  @override
  State<SvgRasterCover> createState() => _SvgRasterCoverState();
}

class _SvgRasterCoverState extends State<SvgRasterCover> {
  SvgRasterEntry? _entry;

  /// Previous bucket's entry, kept referenced (so it cannot be evicted
  /// and disposed) while a resized bucket rasterizes: the cover keeps
  /// painting the old raster instead of flashing the placeholder on
  /// window resize / rotation. Only for the same artwork.
  SvgRasterEntry? _previous;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Not initState: the first parse resolves the SVG theme/locale
    // from context (inherited-widget lookups), which is illegal before
    // initState completes. didChangeDependencies runs before the
    // first build, so a cache hit still paints in frame one.
    if (_entry == null && _previous == null) _acquire();
  }

  @override
  void didUpdateWidget(SvgRasterCover oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.bytes, widget.bytes) ||
        oldWidget.widthPx != widget.widthPx ||
        oldWidget.heightPx != widget.heightPx) {
      if (identical(oldWidget.bytes, widget.bytes) && _entry?.image != null) {
        _releasePrevious();
        _previous = _entry;
        _entry = null;
      } else {
        _release();
      }
      _acquire();
    }
  }

  void _acquire() {
    final entry = SvgRasterCache.instance.acquire(
      widget.bytes,
      widget.widthPx,
      widget.heightPx,
      context: context,
    );
    _entry = entry;
    if (entry.image != null || entry.failed) {
      _releasePrevious();
    } else {
      entry.future.then((_) {
        if (mounted && identical(_entry, entry)) {
          _releasePrevious();
          setState(() {});
        }
      });
    }
  }

  void _releasePrevious() {
    final previous = _previous;
    _previous = null;
    if (previous != null) SvgRasterCache.instance.release(previous);
  }

  void _release() {
    final entry = _entry;
    _entry = null;
    if (entry != null) SvgRasterCache.instance.release(entry);
    _releasePrevious();
  }

  @override
  void dispose() {
    _release();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final image = _entry?.image ?? _previous?.image;
    if (image == null) return widget.placeholder;
    return RawImage(
      image: image,
      fit: BoxFit.cover,
      width: double.infinity,
      height: double.infinity,
      filterQuality: FilterQuality.medium,
    );
  }
}
