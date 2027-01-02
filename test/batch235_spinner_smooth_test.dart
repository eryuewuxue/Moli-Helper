// batch235: loading rings round and smooth. The old 100ms/turn
// period aliased against the display refresh (60° per 60Hz frame)
// and read as segmented flicker; colours could also mix with the
// background when a caller passed a translucent colour. Now every
// ring is MoliSpinner: 500ms constant speed (batch261,
// user-final; was 200ms in batch235), one solid opaque
// round-capped arc, no track/gradient/second colour. The last
// framework CircularProgressIndicator (browse history) is replaced;
// pull-to-refresh already shares MoliPageSpinner and benefits too.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/widgets/moli_spinner.dart';

void main() {
  test('周期 500ms 匀速（batch261）', () {
    expect(moliSpinnerPeriod, const Duration(milliseconds: 500));
  });

  testWidgets('纯色不透明：半透明入参也被拉满，色相不变', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Center(child: MoliSpinner(color: Color(0x801565E8))),
        ),
      ),
    );
    final paint = tester.widget<CustomPaint>(
      find.descendant(
        of: find.byType(MoliSpinner),
        matching: find.byType(CustomPaint),
      ),
    );
    // Painter is private; read its colour dynamically.
    final Color color = (paint.painter as dynamic).color as Color;
    expect(color.a, 1.0);
    expect(color, const Color(0xFF1565E8));
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  test('全 lib 无系统光圈残留（仅注释提及），浏览记录已统一', () {
    final offenders = <String>[];
    for (final entity in Directory('lib').listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final lines = entity.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        final line = lines[i];
        if (!line.contains('CircularProgressIndicator')) continue;
        if (line.trimLeft().startsWith('//')) continue; // comment only
        offenders.add('${entity.path}:${i + 1}: ${line.trim()}');
      }
    }
    expect(offenders, isEmpty, reason: offenders.join('\n'));

    final history = File('lib/features/library/browse_history_screen.dart')
        .readAsStringSync();
    expect(history, contains('MoliPageSpinner()'));

    // 下拉刷新与页面加载同一组件，自动受益于新周期/纯色。
    final refresh = File('lib/widgets/moli_refresh_indicator.dart')
        .readAsStringSync();
    expect(refresh, contains('MoliPageSpinner'));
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
                    // 页面规格 30dp/2.6 放大 6 倍看圆头与纯色。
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
    // Freeze mid-turn at a readable angle for the still.
    await tester.pump(const Duration(milliseconds: 25));

    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      const outDir = '/home/hatch/workspace/your_files/screenshots';
      await Directory(outDir).create(recursive: true);
      await File('$outDir/batch235-spinner.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });
    expect(
      File('/home/hatch/workspace/your_files/screenshots/batch235-spinner.png')
          .existsSync(),
      isTrue,
    );
  });
}
