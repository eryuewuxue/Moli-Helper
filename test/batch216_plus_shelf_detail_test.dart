// batch216：扩展+的东西加入宝藏后打开详情页是扩展+自己的
// 详情页；扩展+没有详情页（未设计 plusPage/getPlusPage）
// 才是软件默认详情页。batch223 起未入架预览同样走
// 扩展+自己的详情页（加入宝藏走 moli://shelf）。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/extensions/extension_screens.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/features/library/book_detail_opener.dart';
import 'package:moli_reader/features/library/book_detail_screen.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:provider/provider.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

String _script(String id, {required bool plus, required bool plusPage}) =>
    '''
var config = { id: "$id", name: "扩展$id", version: "1.0.0", type: "video"${plus ? ', plus: true' : ''} };
async function search(k, p) { return []; }
async function explore(c, f, p) { return []; }
async function getDetail(item) { return item; }
async function getChapters(item) { return [{id: "c1", title: "第一集"}]; }
async function getContent(ch, item) { return {url: "https://example.com/v.mp4"}; }
${plusPage ? '''
async function getPlusPage(ctx) {
  if (ctx.action === "detail") {
    return { title: ctx.item.title,
      fields: [{id: "play", title: "扩展+自己的详情页", type: "button"}],
      items: [{id: "c1", title: "第一集", type: "video"}] };
  }
  return { title: "首页", items: [] };
}
''' : ''}
''';

const _item = ExtensionItem(
  id: 'item1',
  title: '宝藏里的剧',
  author: '作者甲',
  type: 'video',
);
const _chapters = [ExtensionChapter(id: 'c1', title: '第一集')];

void main() {
  late AppDatabase db;
  late LibraryRepository repo;
  late ExtensionStore store;
  late LibraryController controller;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db);
    store = ExtensionStore(repo);
    controller = LibraryController(
      repository: repo,
      importService: ImportService(repo),
    );
  });
  tearDown(() async {
    controller.dispose();
    await db.close();
  });

  Widget app(Book book) => MultiProvider(
    providers: [
      ChangeNotifierProvider<LibraryController>.value(value: controller),
      Provider<ExtensionStore>.value(value: store),
    ],
    child: MaterialApp(
      theme: MoliTheme.light(),
      builder: (context, navigator) =>
          RepaintBoundary(key: const ValueKey('shot'), child: navigator),
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: FilledButton(
              key: const ValueKey('open-detail'),
              onPressed: () =>
                  openBookDetailPage(context, book: book, repository: repo),
              child: const Text('打开详情'),
            ),
          ),
        ),
      ),
    ),
  );

  Future<void> pumpUntil(WidgetTester tester, Finder finder) async {
    for (var i = 0; i < 40; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      if (finder.evaluate().isNotEmpty) return;
    }
  }

  Future<Book> shelve(
    WidgetTester tester,
    String id, {
    required bool plus,
    required bool plusPage,
    bool onShelf = true,
  }) async {
    late Book book;
    await tester.runAsync(() async {
      final ext = await store.importScript(
        _script(id, plus: plus, plusPage: plusPage),
      );
      final bookId = onShelf
          ? await store.addToShelf(ext, _item, _chapters)
          : await store.ensurePreviewBook(ext, _item, _chapters);
      book = (await repo.getBook(bookId))!;
      await controller.reload();
    });
    return book;
  }

  testWidgets('扩展+有自有页：入宝藏后详情进扩展+自己的详情页（截图）', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final book = await shelve(tester, 't.pluspage', plus: true, plusPage: true);
    await tester.pumpWidget(app(book));
    await tester.tap(find.byKey(const ValueKey('open-detail')));
    await pumpUntil(tester, find.text('扩展+自己的详情页'));
    expect(find.byType(ExtensionPlusPage), findsOneWidget);
    expect(find.byType(BookDetailScreen), findsNothing);
    expect(find.text('宝藏里的剧'), findsWidgets);
    expect(find.text('扩展+自己的详情页'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 300));
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await Directory(_outDir).create(recursive: true);
      await File('$_outDir/batch216-plus-shelf-detail.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('扩展+没设计页面：入宝藏后详情走软件默认详情页', (tester) async {
    final book = await shelve(
      tester,
      't.plusnopage',
      plus: true,
      plusPage: false,
    );
    await tester.pumpWidget(app(book));
    await tester.tap(find.byKey(const ValueKey('open-detail')));
    await pumpUntil(tester, find.byType(BookDetailScreen));
    expect(find.byType(BookDetailScreen), findsOneWidget);
    expect(find.byType(ExtensionPlusPage), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('普通扩展有 getPlusPage 不算扩展+；手动移入扩展+后才走自有页', (tester) async {
    final book = await shelve(tester, 't.manual', plus: false, plusPage: true);
    late BuildContext ctx;
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<LibraryController>.value(value: controller),
          Provider<ExtensionStore>.value(value: store),
        ],
        child: MaterialApp(
          home: Builder(
            builder: (context) {
              ctx = context;
              return const SizedBox();
            },
          ),
        ),
      ),
    );
    final before = await tester.runAsync(
      () => resolvePlusShelfDetailPage(ctx, book: book, repository: repo),
    );
    expect(before, isNull);
    await tester.runAsync(() => store.setPlus('t.manual', true));
    final after = await tester.runAsync(
      () => resolvePlusShelfDetailPage(ctx, book: book, repository: repo),
    );
    expect(after, isA<ExtensionPlusPage>());
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('未入架预览也走扩展+自己的详情页（batch223）', (tester) async {
    final book = await shelve(
      tester,
      't.preview',
      plus: true,
      plusPage: true,
      onShelf: false,
    );
    await tester.pumpWidget(app(book));
    await tester.tap(find.byKey(const ValueKey('open-detail')));
    await pumpUntil(tester, find.byType(ExtensionPlusPage));
    expect(find.byType(ExtensionPlusPage), findsOneWidget);
    expect(find.byType(ExtensionDetailPage), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
  });

  test('宝藏长按详情入口接同一路由（library_screen 源码）', () {
    final src = File('lib/features/library/library_screen.dart')
        .readAsStringSync();
    final openDetail = src.substring(src.indexOf('Future<void> _openDetail'));
    expect(openDetail, contains('resolvePlusShelfDetailPage'));
    expect(
      openDetail.indexOf('resolvePlusShelfDetailPage'),
      lessThan(openDetail.indexOf('BookDetailScreen(')),
    );
  });
}
