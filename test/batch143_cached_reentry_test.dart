// Batch143: 宝藏四容器重进缓存直接打开，不重新加载。
import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/data/chapter_codec.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/features/reader/comic_reader_screen.dart';

void main() {
  setUp(ExtensionStore.debugClearVideoMemCache);

  test('目录/设置/正文会话缓存重进零查库解码', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    addTearDown(db.close);
    await db
        .into(db.books)
        .insert(
          BooksCompanion.insert(
            id: 'book1',
            title: '缓存小说',
            format: 'txt',
            fileName: 'book1.txt',
            addedAt: 1,
          ),
        );
    await db
        .into(db.chapters)
        .insert(
          ChaptersCompanion.insert(
            bookId: 'book1',
            idx: 0,
            title: '第1章',
            blocksJson: encodeStoredChapterBlocks([
              const ContentBlock.paragraph('已缓存正文，直接打开。'),
            ]),
          ),
        );
    final metas1 = await repo.getChapterMetas('book1');
    final metas2 = await repo.getChapterMetas('book1');
    expect(identical(metas1, metas2), isTrue);

    await repo.setSetting('reader_settings', '{"fontSize":18}');
    expect(await repo.getSetting('reader_settings'), '{"fontSize":18}');

    final book = (await repo.getBook('book1'))!;
    final row = (await repo.getChapter('book1', 0))!;
    final loaded1 = await repo.loadChapterContent(book, row);
    final loaded2 = await repo.loadChapterContent(book, row);
    expect(identical(loaded1, loaded2), isTrue);
    expect(loaded2.blocks.single.text, contains('已缓存正文'));

    // 写路径失效：编辑后不得顶旧正文。
    await repo.replaceChapterContent('book1', 0, [
      const ContentBlock.paragraph('新正文'),
    ]);
    final row2 = (await repo.getChapter('book1', 0))!;
    final loaded3 = await repo.loadChapterContent(book, row2);
    expect(loaded3.blocks.single.text, '新正文');
  });

  test('音频会话缓存与宝藏预热只读落盘缓存', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    addTearDown(db.close);
    await db
        .into(db.books)
        .insert(
          BooksCompanion.insert(
            id: 'ext:demo:audio1',
            title: '缓存音频',
            format: 'extension',
            fileName: 'demo',
            addedAt: 1,
          ),
        );
    final audio = AudioContent(url: 'https://x.com/ep1.mp3', format: 'mp3');
    await db
        .into(db.chapters)
        .insert(
          ChaptersCompanion.insert(
            bookId: 'ext:demo:audio1',
            idx: 0,
            title: '第1集',
            blocksJson: 'audio:${jsonEncode(audio.toCacheJson())}',
            locator: const Value('ep1'),
          ),
        );
    final store = ExtensionStore(repo);
    // 预热只读落盘缓存；无缓存章节返回 false 且不取扩展。
    expect(
      await store.prewarmCachedChapter('ext:demo:audio1', 'ep1', 'audio'),
      isTrue,
    );
    expect(
      await store.prewarmCachedChapter('ext:demo:audio1', 'nope', 'audio'),
      isFalse,
    );
    final hit1 = await store.fetchChapterAudio('ext:demo:audio1', 'ep1');
    // 落盘 payload 被清后会话内仍直接命中（返回重进不重拉）。
    await repo.storeExtensionChapterCache('ext:demo:audio1', 0, '', 0);
    final hit2 = await ExtensionStore(repo)
        .fetchChapterAudio('ext:demo:audio1', 'ep1');
    expect(identical(hit1, hit2), isTrue);
  });

  testWidgets('类型会话命中首帧直建容器不闪打开骨架', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    addTearDown(db.close);
    late Book book;
    await tester.runAsync(() async {
      await db
          .into(db.books)
          .insert(
            BooksCompanion.insert(
              id: 'ext:demo:comic1',
              title: '缓存漫画',
              format: 'extension',
              fileName: 'demo',
              addedAt: 1,
            ),
          );
      await repo.setSetting(ExtensionStore.typeKey('ext:demo:comic1'), 'comic');
      book = (await repo.getBook('ext:demo:comic1'))!;
      // 首次解析填充会话类型缓存（宝藏预热/上次打开同路径）。
      expect(await ExtensionStore(repo).bookType(book.id), 'comic');
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: ReaderContainer(book: book, repository: repo),
      ),
    );
    // 首帧即漫画容器，无「正在打开」骨架。
    expect(find.byType(ComicReaderScreen), findsOneWidget);
    expect(find.textContaining('正在打开'), findsNothing);
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });
}
