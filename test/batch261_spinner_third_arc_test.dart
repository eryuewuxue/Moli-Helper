// batch261: loading spinner is a one-third (120°) round-capped arc
// turning once per 500ms, unified app-wide through MoliSpinner /
// MoliPageSpinner (pull-to-refresh shares MoliPageSpinner).
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/widgets/moli_spinner.dart';

void main() {
  test('三分之一圆弧 + 500ms 一圈', () {
    expect(moliSpinnerPeriod, const Duration(milliseconds: 500));
    expect(moliSpinnerSweepRadians, closeTo(math.pi * 2 / 3, 1e-12));
    final src = File('lib/widgets/moli_spinner.dart').readAsStringSync();
    expect(src, contains('moliSpinnerSweepRadians'));
    expect(src, contains('StrokeCap.round'));
    // 全软件统一：无系统光圈残留（注释除外）。
    for (final entity in Directory('lib').listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      for (final line in entity.readAsLinesSync()) {
        if (line.contains('CircularProgressIndicator') &&
            !line.trimLeft().startsWith('//')) {
          fail('系统光圈残留: ${entity.path}: $line');
        }
      }
    }
  });

  testWidgets('光圈特写截图', (tester) async {
    tester.view.physicalSize = const Size(412, 430);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    Widget card(Color bg, Widget child) => Expanded(
      child: Container(
        height: 280,
        color: bg,
        alignment: Alignment.center,
        child: child,
      ),
    );
    Widget chip(Color bg, Widget child) => Expanded(
      child: Container(
        height: 150,
        color: bg,
        alignment: Alignment.center,
        child: child,
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        home: Scaffold(
          body: RepaintBoundary(
            key: const ValueKey('shot'),
            child: Column(
              children: [
                Row(
                  children: [
                    card(
                      const Color(0xFFF7F5F0),
                      const MoliSpinner(
                        size: 180,
                        strokeWidth: 15.6,
                        color: Color(0xFF1565E8),
                      ),
                    ),
                    card(
                      const Color(0xFF14181F),
                      const MoliSpinner(
                        size: 180,
                        strokeWidth: 15.6,
                        color: Colors.white,
                      ),
                    ),
                  ],
                ),
                Row(
                  children: [
                    chip(
                      const Color(0xFFF7F5F0),
                      const MoliPageSpinner(color: Color(0xFF1565E8)),
                    ),
                    chip(
                      const Color(0xFF14181F),
                      const MoliPageSpinner(color: Color(0xFF6FA8FF)),
                    ),
                    chip(
                      const Color(0xFFF7F5F0),
                      const MoliSpinner(
                        size: 16,
                        strokeWidth: 2,
                        color: Color(0xFF1565E8),
                      ),
                    ),
                    chip(
                      const Color(0xFF14181F),
                      const MoliSpinner(
                        size: 16,
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
    // Freeze at a readable angle (arc starts at top, sweeps 120°).
    await tester.pump(const Duration(milliseconds: 62));

    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      const outDir = '/home/hatch/workspace/your_files/screenshots';
      await Directory(outDir).create(recursive: true);
      await File('$outDir/batch261-spinner.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });
    expect(
      File('/home/hatch/workspace/your_files/screenshots/batch261-spinner.png')
          .existsSync(),
      isTrue,
    );
  });
}
