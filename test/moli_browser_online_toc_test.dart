import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/browser/moli_browser_screen.dart';
import 'package:moli_reader/features/library/book_detail_screen.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/features/sources/book_source.dart';
import 'package:moli_reader/features/sources/legado_engine.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:provider/provider.dart';

void main() {
  group('normalizeBrowserInput', () {
    test('bare domain gets https', () {
      expect(normalizeBrowserInput('ixdzs.tw')?.toString(), 'https://ixdzs.tw');
    });
    test('words become search', () {
      expect(normalizeBrowserInput('斗破苍穹')?.host, 'www.bing.com');
    });
    test('non-http schemes rejected', () {
      expect(normalizeBrowserInput('javascript:alert(1)'), isNull);
      expect(normalizeBrowserInput(''), isNull);
    });
  });

  testWidgets('online detail: 目录 capsule opens toc drawer', (tester) async {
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
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final source = BookSource({
      'bookSourceName': '愛下電子書',
      'bookSourceUrl': 'https://ixdzs.tw',
      'bookSourceType': 0,
      'enabled': true,
    });
    const seed = SourceBookItem(
      sourceUrl: 'https://ixdzs.tw',
      title: '测试小说',
      author: '作者',
      intro: '简介',
      bookUrl: 'https://ixdzs.tw/read/1/',
    );
    await tester.pumpWidget(
      ChangeNotifierProvider<LibraryController>.value(
        value: controller,
        child: MaterialApp(
          theme: MoliTheme.light(),
          home: BookDetailScreen.online(
            source: source,
            item: seed,
            onlineInfoLoader: (_, _) async => const SourceBookInfo(
              bookUrl: 'https://ixdzs.tw/read/1/',
              tocUrl: 'https://ixdzs.tw/read/1/',
              name: '测试小说',
              author: '作者',
              intro: '简介',
            ),
            onlineCoverLoader: (_, _) async => null,
            onlineTocLoader: (_, _) async => const [
              SourceChapterItem(title: '第一章 开始', locator: 'https://x/1'),
              SourceChapterItem(title: '第二章 继续', locator: 'https://x/2'),
            ],
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.byKey(const ValueKey('detail-toc-button')), findsOneWidget);
    expect(find.text('目录'), findsOneWidget);
    expect(find.text('开始阅读'), findsOneWidget);
    expect(find.text('加入书架'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('detail-toc-button')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.byKey(const ValueKey('online-toc-sheet')), findsOneWidget);
    expect(find.text('共 2 章'), findsOneWidget);
    expect(find.text('第一章 开始'), findsOneWidget);
    expect(find.text('第二章 继续'), findsOneWidget);
  });
}
