// batch314: HSV custom colour picker + custom page background persistence.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/core/reader_settings.dart';
import 'package:moli_reader/features/reader/interface_panel.dart';
import 'package:moli_reader/widgets/moli_color_panel.dart';

void main() {
  test('batch314 custom palette colour persists and derives ink', () {
    const settings = ReaderSettings(customPaletteColorArgb: 0xFF91BDC0);
    expect(settings.palette.background, const Color(0xFF91BDC0));
    final restored = ReaderSettings.fromJson(settings.toJson());
    expect(restored.customPaletteColorArgb, 0xFF91BDC0);
    expect(restored.palette.background, const Color(0xFF91BDC0));
    // Old data without the field degrades to preset.
    final old = ReaderSettings.fromJson(const {'paletteId': 'paper'});
    expect(old.customPaletteColorArgb, isNull);
    expect(old.palette.background, readingPaletteById('paper').background);
    // Dark custom ground gets light ink.
    const dark = ReaderSettings(customPaletteColorArgb: 0xFF102030);
    expect(dark.palette.brightness, Brightness.dark);
    expect(dark.palette.text.computeLuminance(), greaterThan(0.7));
    // Clearing returns to preset.
    expect(
      settings.copyWith(clearCustomPaletteColor: true).customPaletteColorArgb,
      isNull,
    );
  });

  testWidgets('batch314 HSV picker drag, hex and confirm', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    Color? picked;
    await tester.pumpWidget(
      RepaintBoundary(
        key: const ValueKey('shot314'),
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: MoliTheme.light(),
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () async {
                    picked = await showMoliColorPicker(
                      context,
                      initialColor: const Color(0xFF91BDC0),
                      title: '自定义背景颜色',
                    );
                  },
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
    expect(find.byKey(const ValueKey('moli-hsv-square')), findsOneWidget);
    expect(find.byKey(const ValueKey('moli-hue-bar')), findsOneWidget);
    expect(find.text('#91BDC0'), findsWidgets);

    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot314')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      const dir = '/home/hatch/workspace/your_files/screenshots';
      await Directory(dir).create(recursive: true);
      await File('$dir/batch314-color-picker.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });

    // Drag inside the square changes the colour/hex.
    final square = tester.getRect(
      find.byKey(const ValueKey('moli-hsv-square')),
    );
    await tester.tapAt(Offset(square.left + 30, square.top + 30));
    await tester.pump();
    expect(find.text('#91BDC0'), findsNothing);
    await tester.enterText(
      find.byKey(const ValueKey('moli-color-hex')),
      '#1A2B3C',
    );
    await tester.pump();
    await tester.ensureVisible(
      find.byKey(const ValueKey('moli-color-confirm')),
    );
    await tester.tap(find.byKey(const ValueKey('moli-color-confirm')));
    await tester.pumpAndSettle();
    expect(picked, const Color(0xFF1A2B3C));
  });

  testWidgets('batch314 页面背景自定义入口', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    var current = const ReaderSettings();
    await tester.pumpWidget(
      RepaintBoundary(
        key: const ValueKey('shot314entry'),
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: MoliTheme.light(),
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) => ReaderInterfacePanel(
                settings: current,
                onChanged: (next) => setState(() => current = next),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('自定义'), findsWidgets);
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot314entry')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      const dir = '/home/hatch/workspace/your_files/screenshots';
      await Directory(dir).create(recursive: true);
      await File('$dir/batch314-background-entry.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });
  });
}
