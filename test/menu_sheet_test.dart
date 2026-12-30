import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/widgets/moli_sheet.dart';

void main() {
  group('MoliMenuSheet 菜单抽屉统一形态', () {
    testWidgets('大标题 25 号 serif、无英文小字、功能项无副标题', (tester) async {
      var tapped = '';
      await tester.pumpWidget(
        MaterialApp(
          theme: MoliTheme.light(),
          home: Scaffold(
            body: MoliMenuSheet(
              title: '导入',
              items: [
                MoliMenuItem(
                  key: const ValueKey('menu-book'),
                  icon: Icons.menu_book_outlined,
                  label: '导入本地文件',
                  onTap: () => tapped = 'book',
                ),
                MoliMenuItem(
                  icon: Icons.extension_outlined,
                  label: '导入 JS 扩展',
                  onTap: () => tapped = 'extension',
                ),
              ],
            ),
          ),
        ),
      );

      final title = tester.widget<Text>(find.text('导入'));
      expect(title.style?.fontSize, 25);
      expect(title.style?.fontWeight, FontWeight.w700);
      // No overline / subtitle small print anywhere in the sheet.
      expect(find.text('IMPORT'), findsNothing);
      expect(find.textContaining('TXT / EPUB'), findsNothing);
      expect(find.textContaining('文件 / 链接'), findsNothing);
      // Unselected rows carry the chevron.
      expect(find.byIcon(Icons.chevron_right_rounded), findsNWidgets(2));

      await tester.tap(find.byKey(const ValueKey('menu-book')));
      expect(tapped, 'book');
      expect(tester.takeException(), isNull);
    });

    testWidgets('selected 行显示对勾且可抑制 chevron', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: MoliTheme.light(),
          home: Scaffold(
            body: MoliMenuSheet(
              title: '排序方式',
              items: [
                MoliMenuItem(
                  icon: Icons.history_rounded,
                  label: '最近阅读',
                  selected: true,
                  onTap: () {},
                ),
                MoliMenuItem(
                  icon: Icons.sort_by_alpha_rounded,
                  label: '按书名',
                  trailing: const SizedBox.shrink(),
                  onTap: () {},
                ),
              ],
            ),
          ),
        ),
      );

      expect(find.byIcon(Icons.check_rounded), findsOneWidget);
      expect(find.byIcon(Icons.chevron_right_rounded), findsNothing);
      final selectedLabel = tester.widget<Text>(find.text('最近阅读'));
      expect(selectedLabel.style?.fontWeight, FontWeight.w700);
      expect(tester.takeException(), isNull);
    });

    testWidgets('SheetHeading 带 overline 的旧调用方行为不变', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: MoliTheme.light(),
          home: const Scaffold(
            body: SheetHeading(overline: 'CONTENTS', title: '目录'),
          ),
        ),
      );
      expect(find.text('CONTENTS'), findsOneWidget);
      expect(find.text('目录'), findsOneWidget);
      expect(tester.getRect(find.text('目录')).left, MoliSpace.sheetInset);
    });
  });
}
