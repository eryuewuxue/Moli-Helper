// batch173：关于茉莉——图标+简短介绍、实时版本兜底、作者/邮箱/QQ、
// 免责声明/用户隐私与协议/开源声明入口。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/features/library/about_screen.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

Future<void> _shot(WidgetTester tester, String name) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(const ValueKey('shot')),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    final dir = Directory(_outDir);
    await dir.create(recursive: true);
    await File('${dir.path}/$name').writeAsBytes(bytes!.buffer.asUint8List());
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('about page shows icon, intro, author and statements', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: const RepaintBoundary(
          key: ValueKey('shot'),
          child: AboutMoliPage(),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));
    // 图标资产是真异步解码，假时钟推进不了，等真实 IO 完成再截图。
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 600)),
    );
    await tester.pump();

    expect(find.byKey(const ValueKey('about-intro')), findsOneWidget);
    expect(find.text('茉莉助手'), findsWidgets);
    expect(find.textContaining('本地优先阅读器'), findsOneWidget);
    expect(find.byKey(const ValueKey('about-version')), findsOneWidget);
    expect(find.textContaining('检测更新'), findsNothing);
    expect(find.byKey(const ValueKey('about-project')), findsOneWidget);
    expect(find.text('项目地址'), findsOneWidget);
    expect(find.text('版本号'), findsNothing);
    expect(find.byKey(const ValueKey('about-author')), findsOneWidget);
    expect(find.text('Ey'), findsOneWidget);
    expect(find.byKey(const ValueKey('about-contact')), findsOneWidget);
    expect(find.byKey(const ValueKey('about-feedback')), findsOneWidget);
    expect(find.textContaining('本地优先离线阅读'), findsNothing);
    expect(find.textContaining('换机或卸载后不会自动恢复'), findsNothing);
    expect(find.textContaining('eryuewuxue@gmail.com'), findsOneWidget);
    expect(find.textContaining('QQ 1820480783'), findsOneWidget);
    expect(find.byKey(const ValueKey('settings-disclaimer')), findsOneWidget);
    expect(find.byKey(const ValueKey('settings-privacy')), findsOneWidget);
    expect(find.byKey(const ValueKey('settings-open-source')), findsOneWidget);

    await _shot(tester, 'batch187-about-version-below-name.png');

    await tester.ensureVisible(
      find.byKey(const ValueKey('settings-disclaimer')),
    );
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.byKey(const ValueKey('settings-disclaimer')));
    await tester.pumpAndSettle();
    expect(find.textContaining('不提供、不存储'), findsOneWidget);
  });
}
