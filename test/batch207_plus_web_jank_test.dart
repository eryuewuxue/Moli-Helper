// batch207：扩展+网页掉帧修复——换图只发增量分片、图片
// 攒批刷新+后台编码、WebView 上停边缘模糊带 backdrop。
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/features/browser/embedded_web_page.dart';
import 'package:moli_reader/features/extensions/extension_screens.dart'
    show encodePlusPageImages;
import 'package:moli_reader/widgets/moli_floating_page.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

void main() {
  test('换图增量：已应用 src 不再重发，脚本流量不再 O(n²)', () {
    final all = {
      for (var i = 0; i < 60; i++)
        'https://img.x.com/$i.jpg': 'data:image/jpeg;base64,${'A' * 100000}',
    };
    final applied = <String>{};
    var totalSent = 0;
    // 模拟逐张就绪：旧实现每张重发全部，新实现只发增量。
    for (var i = 0; i < 60; i++) {
      final ready = Map.fromEntries(all.entries.take(i + 1));
      final delta = embeddedImageSwapDelta(applied, ready);
      expect(delta.length, 1);
      totalSent += embeddedImageSwapScript(delta).length;
      applied.addAll(delta.keys);
    }
    // 增量总流量约等于全部图片发一遍（旧实现约 30 倍）。
    expect(totalSent, lessThan(60 * 100500));
    expect(embeddedImageSwapDelta(applied, all), isEmpty);
    final script = embeddedImageSwapScript({'https://img.x.com/a.jpg': 'd'});
    expect(script, contains('CSS.escape'));
    expect(script, contains('removeAttribute("onerror")'));
  });

  test('批量编码：mime 识别 + data URI', () {
    final out = encodePlusPageImages({
      'a': Uint8List.fromList([0xFF, 0xD8, 0xFF, 1, 2, 3]),
      'b': Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 0, 0, 0, 0]),
    });
    expect(out['a'], startsWith('data:image/jpeg;base64,'));
    expect(out['b'], startsWith('data:image/png;base64,'));
  });

  testWidgets('WebView 模式边缘模糊带无 BackdropFilter，普通页有', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    Widget wrap(bool edgeBlur) => MaterialApp(
      theme: MoliTheme.light(),
      builder: (context, child) =>
          RepaintBoundary(key: const ValueKey('shot207'), child: child),
      home: MoliFloatingScaffold(
        title: '一个APP',
        edgeBlurEnabled: edgeBlur,
        body: ListView(
          children: [
            for (var i = 0; i < 12; i++)
              Container(
                height: 120,
                margin: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.primaries[i % Colors.primaries.length]
                      .withValues(alpha: 0.55),
                  borderRadius: BorderRadius.circular(18),
                ),
                child: Center(child: Text('封面卡片 $i')),
              ),
          ],
        ),
      ),
    );
    await tester.pumpWidget(wrap(true));
    await tester.pump(const Duration(milliseconds: 800));
    expect(find.byType(BackdropFilter), findsWidgets);
    await tester.pumpWidget(wrap(false));
    await tester.pump(const Duration(milliseconds: 800));
    expect(find.byType(BackdropFilter), findsNothing);
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot207')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await Directory(_outDir).create(recursive: true);
      await File('$_outDir/batch207-plus-web-no-edge-blur.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });
  });
}
