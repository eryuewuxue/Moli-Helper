// batch246：导入扩展确认框只留头像与扩展名，
// 不显类型/版本/作者/注释/文件地址/底部说明。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/extensions/extension_screens.dart';

void main() {
  testWidgets('导入确认框只留头像和扩展名', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late BuildContext ctx;
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: Builder(
          builder: (context) {
            ctx = context;
            return const Scaffold(body: Center(child: Text('扩展')));
          },
        ),
      ),
    );
    final result = showExtensionImportSelectDialog(
      ctx,
      configs: const [
        ExtensionConfig(
          id: 'fanqie',
          name: '番茄小说',
          type: 'book',
          icon: '📖',
          author: '某作者',
          note: '注释文字',
        ),
      ],
    );
    await tester.pumpAndSettle();
    expect(find.text('导入扩展？'), findsOneWidget);
    expect(find.textContaining('番茄小说'), findsOneWidget);
    expect(find.textContaining('类型'), findsNothing);
    expect(find.textContaining('版本'), findsNothing);
    expect(find.textContaining('未标版本'), findsNothing);
    expect(find.textContaining('某作者'), findsNothing);
    expect(find.textContaining('注释文字'), findsNothing);
    expect(find.textContaining('文件：'), findsNothing);
    expect(find.textContaining('只导入你信任'), findsNothing);
    await expectLater(
      find.byType(AlertDialog),
      matchesGoldenFile(
        '../../your_files/screenshots/batch246-import-dialog.png',
      ),
    );
    await tester.tap(find.text('确认导入'));
    await tester.pumpAndSettle();
    expect(await result, [0]);
  });
}
