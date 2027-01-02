// batch245：目录抽屉正倒序左边固定刷新按钮；扩展 button.tap
// 返回 {refresh:true} 机制删除（软件/规则均无）。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/reader/contents_sheet.dart';
import 'package:moli_reader/widgets/moli_spinner.dart';

void main() {
  testWidgets('刷新按钮固定在正序左边，点击触发，刷新中转圈禁用', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    var refreshes = 0;
    var refreshing = false;
    late StateSetter setOuter;
    const metas = [
      ChapterMeta(index: 0, title: '第1章 空屋', wordCount: 2345),
      ChapterMeta(index: 1, title: '第2章 说谎的人', wordCount: 3000),
      ChapterMeta(index: 2, title: '第3章 夜归', wordCount: 2800),
    ];
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) {
              setOuter = setState;
              return RepaintBoundary(
                key: const ValueKey('shot245'),
                child: TocChaptersView(
                  metas: metas,
                  currentIndex: 0,
                  fallbackTitle: '示例书',
                  onSelect: (_) {},
                  onToggleOrder: () {},
                  refreshing: refreshing,
                  onRefresh: () async {
                    refreshes++;
                    setOuter(() => refreshing = true);
                  },
                ),
              );
            },
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.byKey(const ValueKey('toc-refresh')), findsOneWidget);
    expect(find.text('刷新'), findsOneWidget);
    expect(find.text('正序'), findsOneWidget);
    final refreshX = tester
        .getCenter(find.byKey(const ValueKey('toc-refresh')))
        .dx;
    final orderX = tester
        .getCenter(find.byKey(const ValueKey('toc-order-toggle')))
        .dx;
    expect(refreshX, lessThan(orderX), reason: '刷新在正倒序左边');

    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot245')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      const outDir = '/home/hatch/workspace/your_files/screenshots';
      Directory(outDir).createSync(recursive: true);
      File('$outDir/batch245-toc-refresh.png')
          .writeAsBytesSync(bytes!.buffer.asUint8List());
    });

    await tester.tap(find.byKey(const ValueKey('toc-refresh')));
    await tester.pump();
    expect(refreshes, 1);
    expect(find.byType(MoliSpinner), findsOneWidget);
    final button = tester.widget<OutlinedButton>(
      find.byKey(const ValueKey('toc-refresh')),
    );
    expect(button.onPressed, isNull, reason: '刷新中不可重复点');
    expect(tester.takeException(), isNull);
  });

  test('refresh 返回机制已删：软件与规则无 {refresh:true}', () {
    for (final path in [
      'lib/features/extensions/extension_buttons.dart',
      'lib/features/extensions/extension_screens.dart',
      'lib/features/library/book_detail_screen.dart',
      'docs/茉莉规则.md',
    ]) {
      final src = File(path).readAsStringSync();
      expect(src.contains("result['refresh']"), isFalse, reason: path);
      expect(src.contains('{ refresh: true }'), isFalse, reason: path);
      expect(src.contains('{refresh:true}'), isFalse, reason: path);
    }
    final buttons = File('lib/features/extensions/extension_buttons.dart')
        .readAsStringSync();
    expect(buttons.contains('onRefresh'), isFalse);
  });
}
