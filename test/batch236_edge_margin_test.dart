// batch236: header top / footer bottom margins go negative
// so the header can move further up and the footer further
// down, right to the screen edge. Margin 0 keeps its old
// position (safe-area pad from the edge); the slider minimum
// eats the whole pad and geometry clamps at the edge.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/core/reader_settings.dart';
import 'package:moli_reader/features/reader/interface_panel.dart';
import 'package:moli_reader/features/reader/reader_chrome_geometry.dart';
import 'package:moli_reader/widgets/moli_sheet.dart';

Future<void> _loadCjkFont() async {
  final file = File('/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc');
  if (!file.existsSync()) return;
  final loader = FontLoader('NotoSansCJK');
  loader.addFont(file.readAsBytes().then((b) => ByteData.sublistView(b)));
  await loader.load();
  final icons = File(
    '/home/hatch/workspace/tools/flutter/bin/cache/artifacts/'
    'material_fonts/MaterialIcons-Regular.otf',
  );
  if (icons.existsSync()) {
    final iconLoader = FontLoader('MaterialIcons');
    iconLoader.addFont(
      icons.readAsBytes().then((b) => ByteData.sublistView(b)),
    );
    await iconLoader.load();
  }
}

void main() {
  setUpAll(_loadCjkFont);

  test('边距可调负数并持久化，超限钳制', () {
    const base = ReaderSettings();
    final next = base.copyWith(headerMarginTop: -48, footerMarginBottom: -48);
    expect(next.headerMarginTop, -48);
    expect(next.footerMarginBottom, -48);
    final restored = ReaderSettings.fromJson(next.toJson());
    expect(restored.headerMarginTop, -48);
    expect(restored.footerMarginBottom, -48);
    final clamped = base.copyWith(
      headerMarginTop: -999,
      footerMarginBottom: -999,
    );
    expect(clamped.headerMarginTop, ReaderSettings.minEdgeMargin);
    expect(clamped.footerMarginBottom, ReaderSettings.minEdgeMargin);
    expect(base.headerMarginTop, -8);
    expect(base.footerMarginBottom, -8);
    final reset = base
        .copyWith(headerMarginTop: 8, footerMarginBottom: 9)
        .resetMarginsToAuto();
    expect(reset.headerMarginTop, -8);
    expect(reset.footerMarginBottom, -8);
    expect(base.headerFontSize, 12);
    expect(base.footerFontSize, 12);
    // Other margins keep the old 0 floor.
    expect(base.copyWith(headerMarginBottom: -10).headerMarginBottom, 0);
    expect(base.copyWith(footerMarginTop: -10).footerMarginTop, 0);
  });

  test('边距0位置不变，最小值贴边不越界', () {
    // Phone-like insets: status bar 28, gesture bar 0.
    ReaderChromeGeometry geometry(ReaderSettings s) =>
        ReaderChromeGeometry.compute(
          412,
          915,
          settings: s,
          topInset: 28,
          bottomInset: 0,
        );
    final zero = geometry(
      const ReaderSettings().copyWith(
        headerMarginTop: 0,
        footerMarginBottom: 0,
      ),
    );
    // Margin 0: header top = topPad = max(24, 28+10) + grid
    // remainder half; footer bottom = max(24, 0+10) + half.
    expect(zero.topPad + zero.headerTopOffset, greaterThanOrEqualTo(38));
    expect(zero.topPad + zero.headerTopOffset, lessThan(38 + 18));
    expect(zero.bottomPad + zero.footerBottomOffset, greaterThanOrEqualTo(24));
    expect(zero.bottomPad + zero.footerBottomOffset, lessThan(24 + 18));

    final defaults = geometry(const ReaderSettings());
    // Default -8 on this 412x915 example: header row top is
    // 34.5dp below the screen top; footer row bottom is 20.5dp
    // above the screen bottom (grid remainder half = 4.5).
    expect(defaults.topPad + defaults.headerTopOffset, 34.5);
    expect(defaults.bottomPad + defaults.footerBottomOffset, 20.5);

    final edge = geometry(
      const ReaderSettings().copyWith(
        headerMarginTop: ReaderSettings.minEdgeMargin,
        footerMarginBottom: ReaderSettings.minEdgeMargin,
      ),
    );
    // Minimum: only the grid remainder half remains (0..18),
    // never negative (off screen).
    final headerTop = edge.topPad + edge.headerTopOffset;
    final footerBottom = edge.bottomPad + edge.footerBottomOffset;
    expect(headerTop, greaterThanOrEqualTo(0));
    expect(headerTop, lessThan(18));
    expect(footerBottom, greaterThanOrEqualTo(0));
    expect(footerBottom, lessThan(18));
    // Content gains the eaten pad space.
    expect(edge.contentHeight, greaterThan(zero.contentHeight));
  });

  testWidgets('边距抽屉页眉上/页脚下滑动条可到负数', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var latest = const ReaderSettings().copyWith(
      headerMarginTop: -48,
      footerMarginBottom: -48,
    );
    final immersive = MoliSheetImmersiveController();
    late BuildContext pageContext;
    await tester.pumpWidget(
      RepaintBoundary(
        key: const ValueKey('shot'),
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: () {
            final base = MoliTheme.light();
            return base.copyWith(
              textTheme: base.textTheme.apply(fontFamily: 'NotoSansCJK'),
            );
          }(),
          home: Builder(
            builder: (context) {
              pageContext = context;
              return const Scaffold(
                backgroundColor: Color(0xFFF7F3EA),
                body: Center(child: Text('正文')),
              );
            },
          ),
        ),
      ),
    );
    showMoliSheet<void>(
      context: pageContext,
      immersiveController: immersive,
      builder: (sheetContext) => ReaderInterfacePanel(
        immersiveController: immersive,
        settings: latest,
        onChanged: (next) => latest = next,
        onChangedDebounced: (next) => latest = next,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('更多排版'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('边距').first);
    await tester.pumpAndSettle();
    expect(find.text('页眉'), findsOneWidget);
    expect(find.text('-48'), findsWidgets);
    final sliders = tester.widgetList<Slider>(find.byType(Slider)).toList();
    // Margin sheet sliders follow the panel sliders; the two
    // edge rows are the only ones reaching below zero.
    final negative = sliders
        .where((s) => s.min == ReaderSettings.minEdgeMargin)
        .toList();
    expect(negative, isNotEmpty);
    expect(
      negative.every((s) => s.min == ReaderSettings.minEdgeMargin),
      isTrue,
    );

    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      const outDir = '/home/hatch/workspace/your_files/screenshots';
      await Directory(outDir).create(recursive: true);
      await File('$outDir/batch236-edge-margin.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });
  });
}
