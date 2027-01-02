// batch322: negative-margin slider real limit, letter-spacing grid,
// colour-panel sheet inset.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/core/reader_settings.dart';
import 'package:moli_reader/features/reader/reader_chrome_geometry.dart';
import 'package:moli_reader/widgets/moli_color_panel.dart';

void main() {
  group('batch322 负边距真实极限', () {
    test('下限按安全垫：inset 28 → -38，inset 0 → -24', () {
      expect(ReaderChromeGeometry.minHeaderMarginTopFor(28), -38);
      expect(ReaderChromeGeometry.minFooterMarginBottomFor(0), -24);
      expect(ReaderChromeGeometry.minHeaderMarginTopFor(38), -48);
    });

    test('滑杆下限处几何正好到屏边，再负也不动（死区在滑杆外）', () {
      final atMin = ReaderChromeGeometry.compute(
        412,
        915,
        settings: const ReaderSettings().copyWith(headerMarginTop: -38),
        topInset: 28,
      );
      expect(atMin.topPad + atMin.headerTopOffset, 0);
      final beyond = ReaderChromeGeometry.compute(
        412,
        915,
        settings: const ReaderSettings().copyWith(headerMarginTop: -48),
        topInset: 28,
      );
      expect(beyond.headerTopOffset, atMin.headerTopOffset);
    });
  });

  group('batch322 字距对齐步进', () {
    test('默认 0.3 在 0.1 格上，显示存储一致', () {
      const s = ReaderSettings();
      expect(s.letterSpacing, 0.3);
      expect(s.letterSpacing.toStringAsFixed(1), '0.3');
    });

    test('旧存储 0.25 载入吸附 0.3，copyWith 同口径', () {
      expect(
        ReaderSettings.fromJson({'letterSpacing': 0.25}).letterSpacing,
        0.3,
      );
      expect(
        const ReaderSettings().copyWith(letterSpacing: 0.25).letterSpacing,
        0.3,
      );
      expect(
        const ReaderSettings().copyWith(letterSpacing: 0.24).letterSpacing,
        0.2,
      );
    });
  });

  testWidgets('batch322 取色器内边距与通用抽屉一致', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: const Scaffold(
          body: MoliColorPanel(
            initialColor: Color(0xFF26241F),
            title: '自定义文字颜色',
          ),
        ),
      ),
    );
    final scroll = tester.widget<SingleChildScrollView>(
      find.byType(SingleChildScrollView),
    );
    expect(
      scroll.padding,
      const EdgeInsets.fromLTRB(
        MoliSpace.sheetInset,
        MoliSpace.sm,
        MoliSpace.sheetInset,
        MoliSpace.xl,
      ),
    );
  });
}
