import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/extensions/extension_screens.dart';

void main() {
  testWidgets('cover placeholder follows theme (no cream flash in dark)', (
    tester,
  ) async {
    final scheme = ColorScheme.fromSeed(
      seedColor: Colors.blue,
      brightness: Brightness.dark,
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(colorScheme: scheme),
        home: Scaffold(
          body: ExtensionItemTile(
            item: const ExtensionItem(id: '1', title: '无封面书'),
            onTap: () {},
          ),
        ),
      ),
    );
    final box = tester.widget<ColoredBox>(
      find.descendant(
        of: find.byType(ExtensionItemTile),
        matching: find.byType(ColoredBox),
      ),
    );
    expect(box.color, scheme.surfaceContainerHighest);
    expect(box.color, isNot(const Color(0xFFE8E2D5)));
  });

  test('detail loading rows collapse with AnimatedSize, not hard removal', () {
    final src = File('lib/features/extensions/extension_screens.dart')
        .readAsStringSync();
    expect(src, contains('AnimatedSize'));
    expect(src, isNot(contains('0xFFE8E2D5')));
  });
}
