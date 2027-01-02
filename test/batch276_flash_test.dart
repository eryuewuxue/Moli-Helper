// batch276：闪屏排查修复——黑底容器占位同黑底首帧、
// 本地漫画容器首帧黑底，不出现浅色异色帧。
import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/reader/comic_reader_screen.dart';
import 'package:moli_reader/widgets/moli_loading.dart';

void main() {
  testWidgets('黑底占位页逐帧背景恒黑', (tester) async {
    final completer = Completer<Widget>();
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: MoliPendingLoaderPage(
          title: '漫画书',
          darkBackground: true,
          load: () => completer.future,
        ),
      ),
    );
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      final scaffold = tester.widget<Scaffold>(find.byType(Scaffold));
      expect(scaffold.backgroundColor, Colors.black);
    }
    completer.complete(
      const Scaffold(
        backgroundColor: Colors.black,
        body: SizedBox.expand(),
      ),
    );
    await tester.pump();
    final scaffold = tester.widget<Scaffold>(find.byType(Scaffold));
    expect(scaffold.backgroundColor, Colors.black);
  });

  testWidgets('浅色占位页不黑底（小说/音频口径不变）', (tester) async {
    final completer = Completer<Widget>();
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: MoliPendingLoaderPage(
          title: '小说',
          load: () => completer.future,
        ),
      ),
    );
    await tester.pump();
    final scaffold = tester.widget<Scaffold>(find.byType(Scaffold));
    expect(scaffold.backgroundColor, isNot(Colors.black));
    completer.complete(const Scaffold(body: SizedBox.expand()));
    await tester.pump();
  });

  testWidgets('本地漫画容器首帧黑底', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    const book = Book(
      id: 'local-comic-1',
      title: '本地漫画',
      author: '',
      format: 'comic',
      fileName: 'a.cbz',
      totalWords: 0,
      addedAt: 0,
      sourcePath: '/tmp/a.cbz',
      sourceBytes: 0,
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: ReaderContainer(
          book: book,
          repository: LibraryRepository(db),
        ),
      ),
    );
    await tester.pump();
    final scaffolds = tester
        .widgetList<Scaffold>(find.byType(Scaffold))
        .toList();
    expect(scaffolds, isNotEmpty);
    expect(
      scaffolds.any((s) => s.backgroundColor == Colors.black),
      isTrue,
      reason: '漫画容器首帧黑底无浅色帧',
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 5));
  });
}
