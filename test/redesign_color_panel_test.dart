import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/widgets/moli_color_panel.dart';

void main() {
  testWidgets('v2 共享取色面板：常用/最近/十六进制输入并回传颜色', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    Color? picked;
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () async {
                  picked = await showMoliColorPicker(
                    context,
                    initialColor: Colors.white,
                  );
                },
                child: const Text('打开取色'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开取色'));
    await tester.pumpAndSettle();
    expect(find.text('常用'), findsOneWidget);
    // 没有最近使用的颜色时，不显示空的“最近”分组。
    expect(find.text('最近'), findsNothing);
    expect(find.byKey(const ValueKey('moli-color-墨黑')), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey('moli-color-hex')),
      '#1A2B3C',
    );
    await tester.pump();
    await tester.ensureVisible(find.byKey(const ValueKey('moli-color-confirm')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('moli-color-confirm')));
    await tester.pumpAndSettle();
    expect(picked, const Color(0xFF1A2B3C));
    expect(MoliColorStore.instance.recent.first, const Color(0xFF1A2B3C));
    // 再次打开同一共享面板应出现最近使用的颜色。
    await tester.tap(find.text('打开取色'));
    await tester.pumpAndSettle();
    expect(find.text('最近'), findsOneWidget);
    expect(find.byKey(const ValueKey('moli-recent-#1A2B3C')), findsOneWidget);
  });
}
