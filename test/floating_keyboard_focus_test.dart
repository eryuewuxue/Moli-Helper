import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/widgets/moli_floating_page.dart';

void main() {
  testWidgets('键盘 inset 切换不重建 center 输入框（聚合搜索）', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final node = FocusNode();
    addTearDown(node.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: MoliFloatingScaffold(
          title: '搜索',
          center: TextField(focusNode: node),
          body: const SizedBox(),
        ),
      ),
    );
    node.requestFocus();
    await tester.pump();
    final before = tester.state<EditableTextState>(
      find.byType(EditableText),
    );
    expect(tester.testTextInput.isVisible, isTrue);
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pump();
    expect(
      identical(
        before,
        tester.state<EditableTextState>(find.byType(EditableText)),
      ),
      isTrue,
    );
    expect(node.hasFocus, isTrue);
    expect(tester.testTextInput.isVisible, isTrue);
    tester.view.viewInsets = FakeViewPadding.zero;
    await tester.pump();
    expect(
      identical(
        before,
        tester.state<EditableTextState>(find.byType(EditableText)),
      ),
      isTrue,
    );
  });

  testWidgets('autofocus 输入框关键盘后不自动重开（单扩展搜索）', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      const MaterialApp(
        home: MoliFloatingScaffold(
          title: '搜索',
          center: TextField(autofocus: true),
          body: SizedBox(),
        ),
      ),
    );
    await tester.pump();
    final before = tester.state<EditableTextState>(
      find.byType(EditableText),
    );
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pump();
    FocusManager.instance.primaryFocus?.unfocus();
    tester.view.viewInsets = FakeViewPadding.zero;
    await tester.pump();
    await tester.pump();
    expect(
      identical(
        before,
        tester.state<EditableTextState>(find.byType(EditableText)),
      ),
      isTrue,
    );
    expect(tester.testTextInput.isVisible, isFalse);
  });
}
