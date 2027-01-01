// batch219: 欢迎页整体删除，冷启动直达首屏。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/app.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:provider/provider.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('欢迎页代码已删', () {
    expect(Directory('lib/features/onboarding').existsSync(), isFalse);
    final app = File('lib/app.dart').readAsStringSync();
    final main = File('lib/main.dart').readAsStringSync();
    expect(app, isNot(contains('OnboardingGate')));
    expect(main, isNot(contains('onboardingCompleted')));
  });

  testWidgets('冷启动直达首屏无欢迎页', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = LibraryRepository(db);
    final controller = LibraryController(
      repository: repo,
      importService: ImportService(repo),
    );
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<LibraryController>.value(value: controller),
          Provider<ExtensionStore>.value(value: ExtensionStore(repo)),
        ],
        child: const RepaintBoundary(key: ValueKey('shot'), child: MoliApp()),
      ),
    );
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('下一步'), findsNothing);
    expect(find.text('同意并继续'), findsNothing);
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      const dir = '/home/hatch/workspace/your_files/screenshots';
      await Directory(dir).create(recursive: true);
      await File('$dir/batch219-cold-start.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });
  });
}
