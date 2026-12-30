// 终端页作者注释区滑动：手指落在注释文字上上下滑，整页跟随滚动
// （旧 SelectableText 拖选手势抢走竞技场，页面滑不动）；
// 长按注释复制全文。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/features/extensions/extension_terminal_page.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

void main() {
  testWidgets('注释区拖动整页滚动、长按复制全文', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    String? clipboard;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          clipboard = (call.arguments as Map)['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );

    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final store = ExtensionStore(LibraryRepository(db));
    final note = List.generate(40, (i) => '注释第${i + 1}行：使用说明文字。').join('\n');
    final ext = InstalledExtension(
      config: ExtensionConfig(
        id: 'com.demo.notescroll',
        name: '演示书城',
        version: '1.0.0',
        type: 'book',
        note: note,
      ),
      script: '',
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        builder: (context, navigator) =>
            RepaintBoundary(key: const ValueKey('shot'), child: navigator),
        home: ExtensionTerminalPage(extension: ext, store: store),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));

    final noteFinder = find.byKey(const ValueKey('extension-terminal-note'));
    expect(noteFinder, findsOneWidget);
    // 注释不再是 SelectableText（其拖选手势会抢整页滚动）。
    expect(find.byType(SelectableText), findsNothing);

    final scrollable = find.byType(Scrollable).first;
    final state = tester.state<ScrollableState>(scrollable);
    expect(state.position.pixels, 0);
    expect(state.position.maxScrollExtent, greaterThan(300));

    // 手指落在注释文字上上滑：整页跟随。
    final noteCenter = tester.getCenter(noteFinder);
    await tester.dragFrom(Offset(noteCenter.dx, 700), const Offset(0, -320));
    await tester.pumpAndSettle();
    expect(state.position.pixels, greaterThan(150));

    // 再从注释区下滑回顶，同样跟随。
    await tester.dragFrom(Offset(noteCenter.dx, 500), const Offset(0, 600));
    await tester.pumpAndSettle();
    expect(state.position.pixels, lessThan(50));

    // 斜滑（带横向漂移，真机手指常态）同样整页跟随，不被抢走。
    await tester.dragFrom(Offset(noteCenter.dx, 700), const Offset(70, -320));
    await tester.pumpAndSettle();
    expect(state.position.pixels, greaterThan(150));
    await tester.dragFrom(Offset(noteCenter.dx, 500), const Offset(-70, 600));
    await tester.pumpAndSettle();
    expect(state.position.pixels, lessThan(50));

    // 长按注释复制全文。
    await tester.longPress(noteFinder);
    await tester.pump(const Duration(milliseconds: 300));
    expect(clipboard, note);

    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await Directory(_outDir).create(recursive: true);
      await File('$_outDir/batch100-terminal-note-scroll.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });
  });
}
