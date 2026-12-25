// UX 回归：表格操作藏在长按里，首次真正看到表格的那一页应提示一次。
// 提示必须持久化：离开/重开同一本或另一本书都不应再次打扰。
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/core/reader_settings.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/reader/reader_screen.dart';
import 'package:moli_reader/import/parsed_book.dart';

const _hintSeenKey = 'reader_table_long_press_hint_seen_v1';
const _hint = '长按表格可查看大图、保存为图片或复制文字';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('首次遇到表格提示一次，并在重新打开后记住', (tester) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    addTearDown(db.close);
    final table = ContentBlock.fromJson(
      jsonDecode(
        File('test/fixtures/jushi_table_block.json').readAsStringSync(),
      ) as Map<String, dynamic>,
    );

    await tester.runAsync(() async {
      await repo.setSetting(
        'reader_settings',
        const ReaderSettings(pageTurnMode: PageTurnMode.slide).encode(),
      );
      await repo.insertParsedBook(
        ParsedBook(
          id: 'table-hint-discovery-100',
          title: '表格提示验收',
          author: '测试',
          format: 'epub',
          fileName: 'table-hint.epub',
          chapters: [
            ParsedChapter(
              title: '普通正文',
              blocks: [ContentBlock.paragraph('这一页没有表格，先安静地读一段。')],
            ),
            ParsedChapter(title: '巨石城经济战纲要', blocks: [table]),
          ],
        ),
      );
    });
    final book = await repo.getBook('table-hint-discovery-100');
    expect(book, isNotNull);

    Future<void> openAt(int chapter) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: MoliTheme.light(),
          home: ReaderScreen(
            key: ValueKey<int>(chapter),
            book: book!,
            repository: repo,
            initialChapter: chapter,
          ),
        ),
      );
    }

    await openAt(0);
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(tester.takeException(), isNull);
    expect(find.text(_hint), findsNothing, reason: '普通页不应提前教育用户');
    expect(await repo.getSetting(_hintSeenKey), isNull);

    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    await openAt(1);
    var found = false;
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      if (find.text(_hint).evaluate().isNotEmpty) {
        found = true;
        break;
      }
    }
    expect(found, isTrue, reason: '首次出现表格要告诉用户可长按');
    expect(tester.takeException(), isNull);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 30)),
    );
    expect(await repo.getSetting(_hintSeenKey), '1');

    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    await openAt(1);
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(tester.takeException(), isNull);
    expect(find.text(_hint), findsNothing, reason: '同一本重开不应再次提示');
    expect(await repo.getSetting(_hintSeenKey), '1');
  });
}
