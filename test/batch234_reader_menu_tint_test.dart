// batch234, narrowed batch235 (user定版): only the reader menu
// bar and the top/bottom blur bands follow the custom background
// tone; drawer pages stay exactly as before. Beige image + white
// capsules looked pasted on; only the ink followed the image.
// Now background/surface/divider derive from the image mean
// colour and menu ink flips deep/light for contrast, while
// showMoliSheet captures no caller theme and the reader-local
// Theme carries no palette colours, so drawers keep the app
// theme.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/core/reader_settings.dart';
import 'package:moli_reader/features/reader/reader_screen.dart';
import 'package:moli_reader/widgets/moli_sheet.dart';

double _contrast(Color a, Color b) {
  final la = a.computeLuminance();
  final lb = b.computeLuminance();
  final hi = la > lb ? la : lb;
  final lo = la > lb ? lb : la;
  return (hi + 0.05) / (lo + 0.05);
}

ReaderSettings _settings(int argb, {int? textArgb}) => ReaderSettings(
  customBackgrounds: [
    CustomReaderBackground(
      id: 'bg',
      name: '背景',
      fileName: 'bg.png',
      textColorArgb: textArgb,
      averageColorArgb: argb,
      averageLuminance: Color(argb).computeLuminance(),
    ),
  ],
  customBackgroundId: 'bg',
);

ReadingPalette _palette(int argb, {int? textArgb}) => readerPaletteFor(
  settings: _settings(argb, textArgb: textArgb),
  brightness: Brightness.light,
  semantic: MoliSemanticColors.light,
);

Future<void> _loadCjkFont() async {
  // Test hosts render CJK as tofu; load the system Noto CJK so
  // the screenshot is readable. Absent on CI: skip.
  final file = File('/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc');
  if (!file.existsSync()) return;
  final loader = FontLoader('NotoSansCJK');
  loader.addFont(file.readAsBytes().then((b) => ByteData.sublistView(b)));
  await loader.load();
}

void main() {
  setUpAll(_loadCjkFont);
  test('米色背景菜单底板带米色调不是纯白', () {
    final p = _palette(0xFFE3D7BC);
    expect(p.background, const Color(0xFFE3D7BC));
    expect(p.surface, isNot(Colors.white));
    // Warm hue kept: red channel stays above blue.
    expect(p.surface.r, greaterThan(p.surface.b));
    expect(p.divider.r, greaterThan(p.divider.b));
    expect(p.brightness, Brightness.light);
    expect(_contrast(p.text, p.surface), greaterThanOrEqualTo(4.5));
  });

  test('深色背景菜单变深字色翻浅', () {
    final p = _palette(0xFF243028);
    expect(p.brightness, Brightness.dark);
    expect(p.surface.computeLuminance(), lessThan(0.1));
    expect(p.text.computeLuminance(), greaterThan(0.7));
    expect(_contrast(p.text, p.surface), greaterThanOrEqualTo(4.5));
  });

  test('字色与底板撞色时自动翻深浅保证可读', () {
    // Pale ink chosen for a dark image, now on a beige surface.
    final p = _palette(0xFFE3D7BC, textArgb: 0xFFF2EFE6);
    expect(_contrast(p.text, p.surface), greaterThanOrEqualTo(4.5));
    expect(p.text.computeLuminance(), lessThan(0.1));
  });

  testWidgets('菜单跟随背景色调抽屉保持原样', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final palette = _palette(0xFFE3D7BC);
    final appTheme = MoliTheme.light();
    final themedApp = appTheme.copyWith(
      textTheme: appTheme.textTheme.apply(fontFamily: 'NotoSansCJK'),
    );
    late BuildContext pageContext;
    // Caller sits under a palette-tinted local Theme (the strongest
    // case): the drawer must still come up in the app theme.
    final tintedCallerTheme = themedApp.copyWith(
      colorScheme: appTheme.colorScheme.copyWith(
        surface: palette.surface,
        surfaceContainerLowest: palette.surface,
        onSurface: palette.text,
      ),
    );
    await tester.pumpWidget(
      RepaintBoundary(
        key: const ValueKey('shot'),
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: themedApp,
          home: Theme(
            data: tintedCallerTheme,
            child: Scaffold(
              backgroundColor: palette.background,
              body: Builder(
                builder: (context) {
                  pageContext = context;
                  Widget capsule(String label, {Key? key}) => Container(
                    key: key,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 22,
                      vertical: 14,
                    ),
                    decoration: BoxDecoration(
                      color: palette.surface,
                      borderRadius: BorderRadius.circular(28),
                      border: Border.all(color: palette.divider),
                    ),
                    child: Text(
                      label,
                      style: TextStyle(color: palette.text, fontSize: 17),
                    ),
                  );
                  return Stack(
                    children: [
                      ColoredBox(
                        color: palette.background,
                        child: Padding(
                          padding: const EdgeInsets.all(18),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              capsule(
                                '无敌天命 · 第一章',
                                key: const ValueKey('menu-capsule'),
                              ),
                              const SizedBox(height: 14),
                              capsule('com.qimao.books · 章节'),
                              const SizedBox(height: 28),
                              Text(
                                '正文内容，菜单胶囊与上下模糊带跟随背景色调，'
                                '抽屉页面保持原样不跟随。',
                                style: TextStyle(
                                  color: palette.text,
                                  fontSize: 18,
                                  height: 1.7,
                                ),
                              ),
                              const Spacer(),
                              capsule('目录   界面   换源   夜间   设置'),
                            ],
                          ),
                        ),
                      ),
                      // Top/bottom blur bands tinted by the palette
                      // background, as in the reader.
                      Positioned(
                        top: 0,
                        left: 0,
                        right: 0,
                        height: 28,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [
                                palette.background,
                                palette.background.withValues(alpha: 0),
                              ],
                            ),
                          ),
                        ),
                      ),
                      Positioned(
                        bottom: 0,
                        left: 0,
                        right: 0,
                        height: 90,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.bottomCenter,
                              end: Alignment.topCenter,
                              colors: [
                                palette.background,
                                palette.background.withValues(alpha: 0),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    ThemeData? drawerTheme;
    showMoliSheet<void>(
      context: pageContext,
      builder: (context) {
        drawerTheme = Theme.of(context);
        final scheme = Theme.of(context).colorScheme;
        Widget row(String label) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Text(
            label,
            style: TextStyle(color: scheme.onSurface, fontSize: 17),
          ),
        );
        return Padding(
          padding: const EdgeInsets.fromLTRB(24, 4, 24, 28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '目录',
                style: TextStyle(
                  color: scheme.onSurface,
                  fontSize: 22,
                  fontWeight: FontWeight.w600,
                ),
              ),
              row('第一章  无敌天命'),
              row('第二章  风起青萍'),
              row('第三章  夜雨江湖'),
              row('第四章  剑指苍穹'),
            ],
          ),
        );
      },
    );
    await tester.pumpAndSettle();

    // Menu capsule keeps the warm tint.
    final capsule = tester.widget<Container>(
      find.byKey(const ValueKey('menu-capsule')),
    );
    expect((capsule.decoration! as BoxDecoration).color, palette.surface);
    expect(palette.surface, isNot(Colors.white));

    // Drawer card and content keep the app theme, untinted.
    final material = tester.widget<Material>(
      find.ancestor(of: find.text('目录'), matching: find.byType(Material)).first,
    );
    expect(material.color, appTheme.colorScheme.surfaceContainerLowest);
    expect(material.color, isNot(palette.surface));
    expect(drawerTheme!.colorScheme.onSurface, appTheme.colorScheme.onSurface);
    expect(
      drawerTheme!.colorScheme.surfaceContainerLowest,
      appTheme.colorScheme.surfaceContainerLowest,
    );

    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      const outDir = '/home/hatch/workspace/your_files/screenshots';
      await Directory(outDir).create(recursive: true);
      await File('$outDir/batch235-drawer-untinted.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });
  });
}
