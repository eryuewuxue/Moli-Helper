// batch319: hex code beside old→new swatches is itself editable;
// no separate bottom input field.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/widgets/moli_color_panel.dart';

void main() {
  testWidgets('batch319 色号本身可点输入无底部输入框', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    Color? picked;
    await tester.pumpWidget(
      RepaintBoundary(
        key: const ValueKey('shot319'),
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: MoliTheme.light(),
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () async => picked = await showMoliColorPicker(
                    context,
                    initialColor: const Color(0xFF26241F),
                    title: '自定义文字颜色',
                  ),
                  child: const Text('打开取色'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开取色'));
    await tester.pumpAndSettle();
    // Exactly one text field in the whole panel: the inline hex code.
    expect(find.byType(TextField), findsOneWidget);
    final hexFinder = find.byKey(const ValueKey('moli-color-hex'));
    expect(hexFinder, findsOneWidget);
    final field = tester.widget<TextField>(hexFinder);
    expect(field.controller?.text, '#26241F');
    expect(field.decoration?.labelText, isNull);
    // Inline field sits in the swatch row: its top is near the arrow icon.
    final hexRect = tester.getRect(hexFinder);
    final arrowRect = tester.getRect(find.byIcon(Icons.arrow_forward));
    expect((hexRect.center.dy - arrowRect.center.dy).abs(), lessThan(24));
    expect(hexRect.left, greaterThan(arrowRect.right));
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot319')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      const dir = '/home/hatch/workspace/your_files/screenshots';
      await Directory(dir).create(recursive: true);
      await File('$dir/batch319-color-picker.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });
    // Tap the hex code itself and type a new value.
    await tester.tap(hexFinder);
    await tester.enterText(hexFinder, '#91BDC0');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('moli-color-confirm')));
    await tester.pumpAndSettle();
    expect(picked, const Color(0xFF91BDC0));
  });
}
