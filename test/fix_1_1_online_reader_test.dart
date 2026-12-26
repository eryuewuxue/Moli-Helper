import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/reader/reader_screen.dart';
import 'package:moli_reader/features/sources/source_http.dart';
import 'package:moli_reader/import/parsed_book.dart';

/// 1.1.0 在线书源阅读: reader loads the chapter through the online loader,
/// shows the source URL under the top bar (horizontally scrollable and
/// copyable), and offers an in-place retry when the network fails.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late LibraryRepository repo;
  final clipboardWrites = <String>[];

  const onlineId = 'online_demo';
  const bookUrl = 'https://read.example.com/v3/book/detail/123';

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db);
    clipboardWrites.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.setData') {
            clipboardWrites.add((call.arguments as Map)['text'] as String);
          }
          return null;
        });
  });

  tearDown(() async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel(readerNativeChannelName),
      null,
    );
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    MoliAppearance.mode.value = MoliAppearanceMode.system;
    await db.close();
  });

  Future<void> insertOnlineBook() async {
    await db
        .into(db.books)
        .insert(
          BooksCompanion.insert(
            id: onlineId,
            title: '在线测试书',
            author: const Value('作者甲'),
            format: 'online',
            fileName: '测试书源',
            addedAt: 1,
            sourcePath: const Value(bookUrl),
            sourceBytes: const Value(0),
          ),
        );
    for (var i = 0; i < 2; i++) {
      await db
          .into(db.chapters)
          .insert(
            ChaptersCompanion.insert(
              bookId: onlineId,
              idx: i,
              title: '第${i + 1}章',
              blocksJson: '',
              locator: Value('https://read.example.com/api/read?chapter=$i'),
            ),
          );
    }
  }

  LoadedChapterContent chapterContent(int index) {
    return LoadedChapterContent(
      blocks: [
        ContentBlock.paragraph(
          '在线正文第${index + 1}章。窗外的雨声一阵一阵，她把这一页读完，'
          '又忍不住再读一遍，心里想着明天要去的地方和要见的人。',
        ),
      ],
      assets: const {},
    );
  }

  Future<void> settle(WidgetTester tester, [int ms = 600]) async {
    var remaining = ms;
    while (remaining > 0) {
      final step = remaining > 50 ? 50 : remaining;
      await tester.pump(Duration(milliseconds: step));
      remaining -= step;
    }
    await tester.pump(const Duration(milliseconds: 60));
  }

  Future<void> openReader(
    WidgetTester tester, {
    String bookId = onlineId,
  }) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final book = await repo.getBook(bookId);
    await tester.pumpWidget(
      MaterialApp(
        home: ReaderScreen(key: UniqueKey(), book: book!, repository: repo),
      ),
    );
    await tester.pump();
    await settle(tester, 400);
  }

  Future<void> openMenu(WidgetTester tester) async {
    await tester.tapAt(const Offset(195, 420));
    await settle(tester);
  }

  testWidgets('online chapter loads through the loader and the source URL '
      'bar scrolls and copies', (tester) async {
    await tester.runAsync(insertOnlineBook);
    var calls = 0;
    repo.onlineChapterLoader = (book, chapter) async {
      calls++;
      return chapterContent(chapter.idx);
    };

    await openReader(tester);
    expect(calls, greaterThanOrEqualTo(1));
    expect(find.textContaining('在线正文第1章'), findsWidgets);

    await openMenu(tester);
    expect(find.text('原文网址'), findsOneWidget);
    final scroll = tester.widget<SingleChildScrollView>(
      find.byKey(const ValueKey('reader-source-url-scroll')),
    );
    expect(scroll.scrollDirection, Axis.horizontal);
    expect(find.text(bookUrl), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('reader-source-url-copy')));
    await tester.pump();
    expect(clipboardWrites, contains(bookUrl));
    await settle(tester, 200);
    expect(find.text('已复制原文网址'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('local books do not show the source URL bar', (tester) async {
    await tester.runAsync(() async {
      await repo.insertParsedBook(
        ParsedBook(
          id: 'local_demo',
          title: '本地测试书',
          author: '作者',
          format: 'txt',
          fileName: 'local.txt',
          chapters: [
            ParsedChapter(
              title: '第1章',
              blocks: [
                ContentBlock.paragraph('本地正文。窗外的雨声一阵一阵，她把这一页读完，又忍不住再读一遍。'),
              ],
            ),
          ],
        ),
      );
    });
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final book = await repo.getBook('local_demo');
    await tester.pumpWidget(
      MaterialApp(
        home: ReaderScreen(key: UniqueKey(), book: book!, repository: repo),
      ),
    );
    await tester.pump();
    await settle(tester, 400);
    expect(find.textContaining('本地正文'), findsWidgets);
    await openMenu(tester);
    expect(find.text('原文网址'), findsNothing);
    expect(find.byKey(const ValueKey('reader-source-url-copy')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('online book opening skips a leading volume heading row', (
    tester,
  ) async {
    await tester.runAsync(() async {
      // Source TOCs such as 次元姬 open with a volume divider that carries no
      // chapter URL; 0.0.14 also persisted a placeholder locator on it.
      const volId = 'online_with_volume';
      await db
          .into(db.books)
          .insert(
            BooksCompanion.insert(
              id: volId,
              title: '分卷测试书',
              author: const Value('作者甲'),
              format: 'online',
              fileName: '测试书源',
              addedAt: 1,
              sourcePath: const Value(bookUrl),
              sourceBytes: const Value(0),
            ),
          );
      await db
          .into(db.chapters)
          .insert(
            ChaptersCompanion.insert(
              bookId: volId,
              idx: 0,
              title: '第一卷',
              blocksJson: '',
              locator: const Value('data:url'),
              kind: const Value('volume'),
            ),
          );
      for (var i = 1; i <= 2; i++) {
        await db
            .into(db.chapters)
            .insert(
              ChaptersCompanion.insert(
                bookId: volId,
                idx: i,
                title: '第$i章',
                blocksJson: '',
                locator: Value('data:;base64,MTAw$i==,{"type":"novel"}'),
              ),
            );
      }
    });
    final loaded = <int>[];
    repo.onlineChapterLoader = (book, chapter) async {
      loaded.add(chapter.idx);
      return chapterContent(chapter.idx);
    };
    await openReader(tester, bookId: 'online_with_volume');
    expect(loaded, isNot(contains(0)));
    expect(loaded, contains(1));
    expect(find.textContaining('在线正文第2章'), findsWidgets);
    expect(find.text('第一卷'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('online network failure shows the reason and retries in place', (
    tester,
  ) async {
    await tester.runAsync(insertOnlineBook);
    var fail = true;
    var calls = 0;
    repo.onlineChapterLoader = (book, chapter) async {
      calls++;
      if (fail) {
        throw SourceHttpException('网络请求超时，请检查网络后重试');
      }
      return chapterContent(chapter.idx);
    };
    await openReader(tester);
    expect(find.text('这一页没能打开'), findsOneWidget);
    expect(find.text('网络请求超时，请检查网络后重试'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);

    fail = false;
    final before = calls;
    await tester.tap(find.text('重试'));
    await tester.pump();
    await settle(tester, 500);
    expect(calls, greaterThan(before));
    expect(find.textContaining('在线正文第1章'), findsWidgets);
    expect(find.text('这一页没能打开'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
