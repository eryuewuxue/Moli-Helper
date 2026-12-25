import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/reader_settings.dart';
import 'package:moli_reader/features/reader/page_curl.dart';

void main() {
  group('仿真 page curl geometry (1.0.23)', () {
    const size = Size(400, 800);

    test('mode persists by id and degrades safely', () {
      expect(PageTurnMode.simulation.label, '仿真');
      expect(PageTurnMode.fromId('simulation'), PageTurnMode.simulation);
      final settings = const ReaderSettings().copyWith(
        pageTurnMode: PageTurnMode.simulation,
      );
      expect(
        ReaderSettings.decode(settings.encode()).pageTurnMode,
        PageTurnMode.simulation,
      );
    });

    test('fold travels right edge to left edge with progress', () {
      double fold(double q) =>
          PageCurlGeometry(size: size, progress: q, slant: 0).foldXAt(0.5);
      expect(fold(0), 400);
      expect(fold(0.25), 300);
      expect(fold(0.5), 200);
      expect(fold(1), 0);
    });

    test('corner line is one travel-width left of the fold', () {
      final g = PageCurlGeometry(size: size, progress: 0.25, slant: 0);
      expect(g.foldXAt(0.5), 300);
      expect(g.cornerXAt(0.5), 200);
      // Front flat region ends at the corner line, flap spans
      // corner..fold, next page revealed right of the fold.
      expect(g.frontPath.contains(const Offset(150, 400)), isTrue);
      expect(g.frontPath.contains(const Offset(250, 400)), isFalse);
      expect(g.flapPath.contains(const Offset(250, 400)), isTrue);
      expect(g.revealedPath.contains(const Offset(350, 400)), isTrue);
      expect(g.revealedPath.contains(const Offset(250, 400)), isFalse);
    });

    test('regions stay disjoint and ordered across progress', () {
      for (final q in [0.1, 0.3, 0.5, 0.7, 0.9]) {
        final g = PageCurlGeometry(size: size, progress: q, slant: 0.6);
        for (var x = 5.0; x < 400; x += 10) {
          final point = Offset(x, 400);
          final hits = [
            g.frontPath.contains(point),
            g.flapPath.contains(point),
            g.revealedPath.contains(point),
          ].where((h) => h).length;
          expect(hits, lessThanOrEqualTo(1), reason: 'q=$q x=$x');
        }
      }
    });

    test('slant makes the grabbed corner lead', () {
      final bottom = PageCurlGeometry(size: size, progress: 0.3, slant: 1);
      // Bottom drag: fold bottom is further left (more turned).
      expect(bottom.foldXAt(1), lessThan(bottom.foldXAt(0)));
      final top = PageCurlGeometry(size: size, progress: 0.3, slant: -1);
      expect(top.foldXAt(0), lessThan(top.foldXAt(1)));
    });

    test('flap transform reflects the right edge onto corner line', () {
      final g = PageCurlGeometry(size: size, progress: 0.25, slant: 0);
      final reflected = MatrixUtils.transformPoint(
        g.flapTransform,
        const Offset(400, 400),
      );
      expect(reflected.dx, closeTo(g.cornerXAt(0.5), 0.01));
      expect(reflected.dy, closeTo(400, 0.01));
      // Fold line points are fixed under the reflection.
      final onFold = MatrixUtils.transformPoint(
        g.flapTransform,
        Offset(g.foldXAt(0.5), 400),
      );
      expect(onFold.dx, closeTo(g.foldXAt(0.5), 0.01));
    });

    testWidgets('CurlingPage renders front and mirrored back', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: SizedBox(
            width: 400,
            height: 800,
            child: CurlingPage(
              page: const ColoredBox(color: Colors.white, child: Text('正文内容')),
              geometry: const PageCurlGeometry(
                size: Size(400, 800),
                progress: 0.3,
                slant: 1,
              ),
              paperColor: Colors.white,
            ),
          ),
        ),
      );
      // Page drawn twice: flat front + reflected back.
      expect(find.text('正文内容'), findsNWidgets(2));
      expect(tester.takeException(), isNull);
    });
  });
}
