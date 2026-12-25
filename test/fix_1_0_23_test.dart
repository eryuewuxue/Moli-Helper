import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/library/highlights_screen.dart';
import 'package:moli_reader/widgets/export_text.dart';

void main() {
  testWidgets('settings highlights split: 划线/笔记/书签 tabs', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = LibraryRepository(db);
    // Highlights reference a real book row (FK); without it the
    // insert throws before the split is even exercised.
    await db
        .into(db.books)
        .insert(
          BooksCompanion.insert(
            id: 'b1',
            title: '样本书',
            author: const Value('作者'),
            format: 'txt',
            fileName: 'b1.txt',
            addedAt: 1000,
          ),
        );
    await repo.addHighlight(
      bookId: 'b1',
      chapterIndex: 0,
      blockIndex: 0,
      startOffset: 0,
      endOffset: 2,
      excerpt: '只有划线',
      colorArgb: 0xFFFFF59D,
    );
    await repo.addHighlight(
      bookId: 'b1',
      chapterIndex: 0,
      blockIndex: 1,
      startOffset: 0,
      endOffset: 2,
      excerpt: '带笔记的',
      colorArgb: 0xFFFFF59D,
      note: '我的想法',
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: HighlightsScreen(repository: repo),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.widgetWithText(ChoiceChip, '划线'), findsOneWidget);
    expect(find.widgetWithText(ChoiceChip, '笔记'), findsOneWidget);
    expect(find.widgetWithText(ChoiceChip, '书签'), findsOneWidget);
    // Disjoint pages (1.0.23): the noted highlight must NOT also
    // appear on the 划线 page (that overlap was 分不开）.
    expect(find.text('只有划线'), findsOneWidget);
    expect(find.text('带笔记的'), findsNothing);
    expect(find.text('我的想法'), findsNothing);

    await tester.tap(find.widgetWithText(ChoiceChip, '笔记'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('只有划线'), findsNothing);
    expect(find.text('带笔记的'), findsOneWidget);
    expect(find.text('我的想法'), findsOneWidget);

    // Back to 划线： same disjoint contents, multi-select kept.
    await tester.tap(find.widgetWithText(ChoiceChip, '划线'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('只有划线'), findsOneWidget);
    expect(find.text('带笔记的'), findsNothing);
    await tester.longPress(find.text('只有划线'));
    await tester.pump();
    expect(find.textContaining('已选'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('share sheet bottom buttons fully show text at 1.6x font', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(1.6)),
          child: child!,
        ),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: FilledButton(
                onPressed: () => showSharePreview(
                  context,
                  title: '分享划线',
                  items: const [ShareItem(text: '摘录文字')],
                  fullText: '摘录文字',
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    for (final label in ['分享', '复制']) {
      final textRect = tester.getRect(find.text(label));
      final buttonRect = tester.getRect(
        find.ancestor(
          of: find.text(label),
          matching: find.byWidgetPredicate(
            (w) => w is FilledButton || w is OutlinedButton,
          ),
        ),
      );
      expect(buttonRect.height, greaterThanOrEqualTo(56), reason: label);
      // Line height must leave room for the glyphs: height 1.0
      // gave exactly 24dp at 1.6x and clipped CJK to half a glyph.
      expect(textRect.height, greaterThan(24), reason: label);
      expect(textRect.top, greaterThanOrEqualTo(buttonRect.top), reason: label);
      expect(
        textRect.bottom,
        lessThanOrEqualTo(buttonRect.bottom),
        reason: label,
      );
    }
    expect(tester.takeException(), isNull);
  });
}
