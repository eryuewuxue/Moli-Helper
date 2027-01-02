// batch318: title fully visible, hex field clear, no common/recent sections.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/widgets/moli_color_panel.dart';

void main() {
  testWidgets('batch318 取色器标题完整无常用色值可输入', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    Color? picked;
    await tester.pumpWidget(
      RepaintBoundary(
        key: const ValueKey('shot318'),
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
    expect(find.text('常用'), findsNothing);
    expect(find.text('最近'), findsNothing);
    // batch319: no bottom input; hex code beside swatches is editable.
    expect(find.text('色值（点这里输入）'), findsNothing);
    // Title fully inside viewport, not half-clipped.
    final titleRect = tester.getRect(find.text('自定义文字颜色'));
    expect(titleRect.top, greaterThan(48));
    expect(titleRect.height, greaterThan(20));
    // Hex field has no prefix dot/icon.
    final field = tester.widget<TextField>(
      find.byKey(const ValueKey('moli-color-hex')),
    );
    expect(field.decoration?.prefixIcon, isNull);
    expect(field.controller?.text, '#26241F');
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot318')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      const dir = '/home/hatch/workspace/your_files/screenshots';
      await Directory(dir).create(recursive: true);
      await File('$dir/batch318-color-picker.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });
    await tester.enterText(
      find.byKey(const ValueKey('moli-color-hex')),
      '#91BDC0',
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('moli-color-confirm')));
    await tester.pumpAndSettle();
    expect(picked, const Color(0xFF91BDC0));
  });
}
