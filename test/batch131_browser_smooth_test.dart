import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/features/browser/browser_screen.dart';
import 'package:moli_reader/widgets/edge_blur_band.dart';
import 'package:moli_reader/widgets/moli_spinner.dart';

/// batch131 内置浏览器流畅：平台视图转场后挂载、地址聚焦只
/// 重建顶栏、导航同步去抖、进度量化。整页含平台视图泵不了，
/// 结构断言读源码，截图泵同布局骨架（顶栏+模糊带+光圈占位）。
const _outDir = '/home/hatch/workspace/your_files/screenshots';

void main() {
  test('batch131 浏览器延后挂载与局部刷新结构', () {
    final src = File('lib/features/browser/browser_screen.dart')
        .readAsStringSync();
    expect(src.contains('_webViewReady'), isTrue);
    expect(src.contains('waitForRouteTransition(context)'), isTrue);
    expect(src.contains('_scheduleNavRefresh'), isTrue);
    expect(src.contains('Listenable.merge'), isTrue);
    expect(src.contains('(progress ~/ 5) * 5'), isTrue);
    // 地址聚焦不再整页 setState。
    expect(src.contains('if (mounted) setState(() {});'), isFalse);
  });

  testWidgets('batch131 浏览器骨架截图', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final controller = TextEditingController(text: 'https://www.bing.com/');
    final focus = FocusNode();
    addTearDown(controller.dispose);
    addTearDown(focus.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        builder: (context, navigator) => RepaintBoundary(
          key: const ValueKey('batch131-shot'),
          child: navigator,
        ),
        home: Builder(
          builder: (context) {
            final scheme = Theme.of(context).colorScheme;
            return Scaffold(
              backgroundColor: scheme.surface,
              body: Stack(
                children: [
                  Positioned.fill(
                    child: Column(
                      children: [
                        const SizedBox(height: 8 + BrowserTopBar.height + 10),
                        Expanded(
                          child: ColoredBox(
                            color: scheme.surface,
                            child: const Center(
                              child: MoliSpinner(size: 28, strokeWidth: 2.5),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    height: 150,
                    child: IgnorePointer(
                      child: EdgeBlurBand(
                        fromTop: true,
                        tint: scheme.surface,
                        blurEnabled: false,
                      ),
                    ),
                  ),
                  Positioned(
                    top: 8,
                    left: 14,
                    right: 14,
                    child: BrowserTopBar(
                      addressController: controller,
                      addressFocus: focus,
                      isSecure: true,
                      progress: 40,
                      canGoBack: false,
                      canGoForward: false,
                      title: '必应',
                      onExit: () {},
                      onRefresh: () {},
                      onWebBack: () {},
                      onWebForward: () {},
                      onHome: () {},
                      onCopyLink: () {},
                      onSubmitAddress: (_) {},
                      onClearAddress: controller.clear,
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 120));
    expect(find.byType(MoliSpinner), findsOneWidget);
    expect(find.byKey(const ValueKey('browser-top-bar')), findsOneWidget);

    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('batch131-shot')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      final dir = Directory(_outDir);
      await dir.create(recursive: true);
      await File('${dir.path}/batch131-browser-smooth.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });
  });
}
