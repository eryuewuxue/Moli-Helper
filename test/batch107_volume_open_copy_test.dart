// batch107：十日终焉打开报「暂时打不开」修复 + 登录 QQ 点击复制。
// 根因：目录首行是卷行（volume:第一卷…），打开时拿卷 id 去扩展
// 现取正文必然失败，整本书进错误页。卷行只出卷扉页、不取正文。
// 复制：按钮 handler 返回 {copyText} 写剪贴板（番茄 QQ 群号）。
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/extensions/extension_open_url.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/features/browser/browser_screen.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('卷行打开只取卷首图：失败回退卷名扉页不报错', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = LibraryRepository(db);
    var fetchCalls = 0;
    LibraryRepository.extensionChapterFetcher = (bookId, chapterId) async {
      fetchCalls++;
      throw StateError('卷 id 不是章节 id');
    };
    LibraryRepository.extensionChapterBlocksFetcher =
        (bookId, chapterId) async {
          fetchCalls++;
          throw StateError('卷 id 不是章节 id');
        };
    addTearDown(() {
      LibraryRepository.extensionChapterFetcher = null;
      LibraryRepository.extensionChapterBlocksFetcher = null;
    });
    const book = Book(
      id: 'ext:fanqie:1',
      title: '十日终焉',
      author: '杀虫队队员',
      format: 'extension',
      fileName: '番茄 · 十日终焉',
      totalWords: 0,
      addedAt: 0,
      sourceBytes: 0,
    );
    const volume = Chapter(
      id: 1,
      bookId: 'ext:fanqie:1',
      idx: 0,
      title: '第一卷：我听到了你们',
      blocksJson: '',
      wordCount: 0,
      locator: 'volume:第一卷：我听到了你们',
      kind: 'volume',
    );
    // batch108：卷行允许取卷首图，fetcher 抛错被吞、回空出
    // 卷名扉页，绝不整本书报错。
    final loaded = await repo.loadChapterContent(book, volume);
    expect(loaded.blocks, isEmpty);
    expect(fetchCalls, 1);
    // 刷新卷行重取卷首图，失败明确报错保留旧扉页。
    await expectLater(
      repo.refreshExtensionChapterContent(book, volume),
      throwsA(isA<StateError>()),
    );
    expect(fetchCalls, 2);
  });

  testWidgets('真跑扩展：卷行 fetchChapterBlocks 返回空、首章正常', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = LibraryRepository(db);
    final store = ExtensionStore(repo);
    await tester.runAsync(() async {
      final ext = await store.importScript('''
var config = { id: "com.demo.vol", name: "分卷示例", version: "1", type: "book" };
async function search(k) { return [{ id: "1", title: "十日终焉", author: "甲" }]; }
async function getChapters(i) { return [
  { id: "volume:第一卷：我听到了你们", title: "第一卷：我听到了你们", isVolume: true, volumeName: "第一卷：我听到了你们" },
  { id: "c1", title: "第1章 空屋", volumeName: "第一卷：我听到了你们" }
]; }
async function getContent(c, i) {
  if (String(c.id).indexOf("volume:") === 0) throw new Error("卷 id 不是章节 id");
  return "一个老旧的钨丝灯被黑色的电线悬在屋子中央。";
}
''');
      const item = ExtensionItem(id: '1', title: '十日终焉');
      final chapters = await store.getChapters(ext, item);
      expect(chapters.first.isVolume, isTrue);
      final bookId = await store.ensurePreviewBook(ext, item, chapters);
      // 打开落在卷行：不抛错、空 blocks（阅读器出卷扉页）。
      final volumeBlocks = await store.fetchChapterBlocks(
        bookId,
        'volume:第一卷：我听到了你们',
      );
      expect(volumeBlocks, isEmpty);
      expect(await store.fetchChapterText(bookId, 'volume:第一卷：我听到了你们'), '');
      // 首章正文照常。
      final blocks = await store.fetchChapterBlocks(bookId, 'c1');
      expect(blocks.single.text, contains('钨丝灯'));
      // repository 全链：卷行行记录打开不报错。
      final book = await repo.getBook(bookId);
      final metas = await repo.getChapterMetas(bookId);
      expect(metas.first.isVolume, isTrue);
      final row = await repo.getChapter(bookId, 0);
      LibraryRepository.extensionChapterBlocksFetcher =
          store.fetchChapterBlocks;
      LibraryRepository.extensionChapterFetcher = store.fetchChapterText;
      addTearDown(() {
        LibraryRepository.extensionChapterFetcher = null;
        LibraryRepository.extensionChapterBlocksFetcher = null;
      });
      final loaded = await repo.loadChapterContent(book!, row!);
      expect(loaded.blocks, isEmpty);
    });
  });

  test('copyText 动作解析与剪贴板写入', () async {
    expect(extensionCopyTextOf({'copyText': '1097919737'}), '1097919737');
    expect(extensionCopyTextOf({'copy': 'abc'}), 'abc');
    expect(extensionCopyTextOf({'action': 'copy', 'text': 'xyz'}), 'xyz');
    expect(extensionCopyTextOf({'message': 'hi'}), isNull);
    expect(extensionCopyTextOf({'copyText': ''}), isNull);
    expect(extensionCopyTextOf(null), isNull);

    String? clipboard;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.setData') {
            clipboard = (call.arguments as Map)['text'] as String?;
          }
          return null;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null),
    );
    final copied = await applyExtensionCopyAction({
      'copyText': '1097919737',
      'message': 'QQ交流群号 1097919737 已复制',
    });
    expect(copied, '1097919737');
    expect(clipboard, '1097919737');
    expect(await applyExtensionCopyAction({'message': 'hi'}), isNull);
  });

  testWidgets('浏览器进度 notifier 只更新进度细线', (tester) async {
    final progress = ValueNotifier<int>(0);
    addTearDown(progress.dispose);
    final address = TextEditingController(text: 'https://www.bing.com/');
    final focus = FocusNode();
    addTearDown(address.dispose);
    addTearDown(focus.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: Scaffold(
          body: BrowserTopBar(
            addressController: address,
            addressFocus: focus,
            isSecure: true,
            progress: 0,
            progressListenable: progress,
            canGoBack: false,
            canGoForward: false,
            title: '必应',
            onExit: () {},
            onRefresh: () {},
            onWebBack: () {},
            onWebForward: () {},
            onHome: () {},
            onCopyLink: () {},
            onSubmitAddress: (_) {},
            onClearAddress: () {},
          ),
        ),
      ),
    );
    progress.value = 40;
    await tester.pump();
    final bar = tester.widget<LinearProgressIndicator>(
      find.byType(LinearProgressIndicator),
    );
    expect(bar.value, 0.4);
    progress.value = 100;
    await tester.pump(const Duration(milliseconds: 250));
    final opacity = tester.widget<AnimatedOpacity>(
      find
          .descendant(
            of: find.byType(BrowserTopBar),
            matching: find.byType(AnimatedOpacity),
          )
          .first,
    );
    expect(opacity.opacity, 0);
  });
}
