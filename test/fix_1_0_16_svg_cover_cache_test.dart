import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/widgets/book_cover.dart';
import 'package:moli_reader/widgets/svg_raster_cache.dart';

Uint8List _svgBytes([String fill = '#336699']) => Uint8List.fromList(
  utf8.encode(
    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 150">'
    '<rect width="100" height="150" fill="$fill"/></svg>',
  ),
);

Widget _cover(Uint8List bytes) => MaterialApp(
  home: Scaffold(
    body: SizedBox(
      width: 120,
      height: 180,
      child: BookCover(
        title: 'SVG 封面书',
        author: '作者',
        seed: 'svg',
        imageBytes: bytes,
      ),
    ),
  ),
);

/// SVG compile runs in an isolate and rasterization is async; poll with
/// real async time until the cached raster is on screen.
Future<void> _waitForRaster(WidgetTester tester) async {
  for (var i = 0; i < 100; i++) {
    if (find.byType(RawImage).evaluate().isNotEmpty) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();
  }
  fail('SVG cover raster never appeared');
}

void main() {
  tearDown(() => SvgRasterCache.instance.debugReset());

  group('looksLikeSvgBytes sniff cache', () {
    test('repeat call with same instance does not rescan', () {
      final bytes = _svgBytes();
      final before = debugSvgSniffScanCount;
      expect(looksLikeSvgBytes(bytes), isTrue);
      expect(looksLikeSvgBytes(bytes), isTrue);
      expect(looksLikeSvgBytes(bytes), isTrue);
      expect(debugSvgSniffScanCount, before + 1);
    });

    test('distinct instance rescans; verdicts unchanged', () {
      final before = debugSvgSniffScanCount;
      expect(looksLikeSvgBytes(_svgBytes()), isTrue);
      expect(
        looksLikeSvgBytes(Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0])),
        isFalse,
      );
      expect(debugSvgSniffScanCount, before + 2);
    });
  });

  group('SvgRasterCache', () {
    testWidgets('entry cap evicts LRU unreferenced entries', (tester) async {
      final cache = SvgRasterCache.instance;
      cache.debugSetLimits(maxEntries: 3);
      final futures = <Future<Object?>>[];
      for (var i = 0; i < 5; i++) {
        final entry = cache.acquire(_svgBytes('#00000$i'), 64, 96);
        futures.add(entry.future);
        cache.release(entry);
      }
      expect(cache.debugEntryCount, lessThanOrEqualTo(3));
      await tester.runAsync(() => Future.wait(futures));
      expect(cache.debugEntryCount, lessThanOrEqualTo(3));
    });

    testWidgets('byte cap evicts completed rasters over budget', (
      tester,
    ) async {
      final cache = SvgRasterCache.instance;
      // One 64x96 RGBA raster is 24576 bytes; budget fits only one.
      cache.debugSetLimits(maxBytes: 30000);
      final first = cache.acquire(_svgBytes('#111111'), 64, 96);
      await tester.runAsync(() => first.future);
      cache.release(first);
      expect(cache.debugRetainedBytes, 64 * 96 * 4);

      final second = cache.acquire(_svgBytes('#222222'), 64, 96);
      await tester.runAsync(() => second.future);
      cache.release(second);
      expect(cache.debugRetainedBytes, lessThanOrEqualTo(30000));
      expect(cache.debugEntryCount, 1);
    });
  });

  group('BookCover SVG rendering', () {
    testWidgets('renders raster, recycle rebuild reuses it synchronously', (
      tester,
    ) async {
      final bytes = _svgBytes();
      final parsesBefore = SvgRasterCache.instance.debugParseCount;

      await tester.pumpWidget(_cover(bytes));
      await _waitForRaster(tester);
      expect(find.byType(RawImage), findsOneWidget);
      expect(find.byType(SvgPicture), findsNothing);
      expect(find.byType(Image), findsNothing);
      expect(tester.takeException(), isNull);
      expect(SvgRasterCache.instance.debugParseCount, parsesBefore + 1);

      // Shelf scroll recycling: unmount, then rebuild the same cover.
      // The raster must be back in the first frame (no placeholder
      // flash) with no second parse.
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
      await tester.pumpWidget(_cover(bytes));
      expect(find.byType(RawImage), findsOneWidget);
      expect(SvgRasterCache.instance.debugParseCount, parsesBefore + 1);
      expect(tester.takeException(), isNull);
    });

    testWidgets('broken svg falls back to generated cover', (tester) async {
      final broken = Uint8List.fromList(
        utf8.encode('<svg xmlns="http://www.w3.org/2000/svg"><rect'),
      );
      await tester.pumpWidget(_cover(broken));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 500)),
      );
      await tester.pump();
      expect(find.byType(RawImage), findsNothing);
      expect(find.text('SVG 封面书'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('non-svg artwork still uses Image.memory path', (tester) async {
      final png = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8Xw8AAwMCAO+ip1sAAAAASUVORK5CYII=',
      );
      final parsesBefore = SvgRasterCache.instance.debugParseCount;
      await tester.pumpWidget(_cover(png));
      await tester.pump();
      expect(find.byType(Image), findsOneWidget);
      expect(find.byType(SvgPicture), findsNothing);
      expect(SvgRasterCache.instance.debugParseCount, parsesBefore);
      expect(tester.takeException(), isNull);
    });
  });
}
