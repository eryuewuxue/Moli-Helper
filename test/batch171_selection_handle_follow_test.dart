// batch171：选区手柄跟手——手柄改原始指针事件，按下即出
// 放大镜，小距离移动（小于旧 Pan 启动距离）选区立即跟随。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/app.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/features/reader/reader_screen.dart';
import 'package:moli_reader/features/reader/text_selection.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:moli_reader/widgets/book_cover.dart';
import 'package:provider/provider.dart';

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

  test('SelectionSpan value equality', () {
    final a = SelectionSpan(
      const SelectionAnchor(0, 2),
      const SelectionAnchor(0, 5),
    );
    final b = SelectionSpan(
      const SelectionAnchor(0, 5),
      const SelectionAnchor(0, 2),
    );
    expect(a, b);
    expect(a.hashCode, b.hashCode);
  });

  testWidgets('handle follows from first pixel, magnifier on touch', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);

    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    final controller = LibraryController(
      repository: repo,
      importService: ImportService(repo),
    );
    addTearDown(() async {
      controller.dispose();
      await db.close();
    });

    final text = StringBuffer('第一章 风从海上来\n');
    for (var i = 0; i < 60; i++) {
      text.writeln(
        '第${i + 1}段。茉莉在窗边慢慢翻着旧书，纸页间有淡淡的香气，'
        '窗外的雨声一阵一阵，像谁在远处轻轻敲着门。她把这一页读完，'
        '又忍不住再读一遍，心里十分安静。',
      );
      text.writeln();
    }
    await tester.runAsync(() async {
      await controller.importData([
        ImportFileData(
          name: '手柄跟手.txt',
          bytes: Uint8List.fromList(utf8.encode(text.toString())),
        ),
      ]);
    });
    await tester.pumpWidget(
      ChangeNotifierProvider<LibraryController>.value(
        value: controller,
        child: const RepaintBoundary(key: ValueKey('shot'), child: MoliApp()),
      ),
    );
    await tester.pump();
    await tester.pumpAndSettle(const Duration(milliseconds: 80));
    await tester.tap(find.byType(BookCover).first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    await tester.pumpAndSettle(const Duration(milliseconds: 80));
    expect(find.byType(ReaderScreen), findsOneWidget);

    await tester.longPressAt(const Offset(160, 340));
    await tester.pumpAndSettle(const Duration(milliseconds: 80));
    final endHandle = find.byKey(const ValueKey('selection-handle-end'));
    expect(endHandle, findsOneWidget);
    final before = tester.getTopLeft(endHandle);

    // 按下手柄不移动：放大镜立即出现（旧 Pan 要先滑过启动距离）。
    final gesture = await tester.startGesture(tester.getCenter(endHandle));
    await tester.pump();
    expect(find.byKey(const ValueKey('selection-magnifier')), findsOneWidget);

    // 小距离移动 10dp（小于旧 Pan 启动距离）：手柄立即跟随下移。
    await gesture.moveBy(const Offset(72, 0));
    await tester.pump();
    final after = tester.getTopLeft(endHandle);
    expect(
      after.dx,
      greaterThan(before.dx),
      reason: 'handle endpoint follows small drag immediately',
    );
    await _shot(tester, 'batch171-selection-handle-follow.png');

    await gesture.up();
    await tester.pumpAndSettle(const Duration(milliseconds: 80));
    expect(find.byKey(const ValueKey('selection-magnifier')), findsNothing);
    await tester.pump(const Duration(milliseconds: 1400));
  });
}
