// Batch95: 换源抽屉第三行「最新 …」显示错误修复。
// 根因：模型只认 latest 字符串，扩展返回的 latestChapter /
// lastChapter 等真实最新章节被丢弃（对象/数字形式强转抛错）；
// latest 被挪作评分等非章节文案时抽屉无条件拼「最新」。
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
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/features/reader/change_source.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

String _script(String id, String name, String latestFields) =>
    '''
var config = { id: "$id", name: "$name", version: "1.0.0", type: "book",
  categories: [{ id: "hot", title: "热门" }] };
async function search(key, page) {
  return [{ id: "b1", title: "斗破苍穹", author: "天蚕土豆", $latestFields }];
}
async function explore(categoryId, filters, page) { return search("", page); }
async function getDetail(item) { return item; }
async function getChapters(item) {
  return [1, 2, 3].map(i => ({ id: "c" + i, title: "第" + i + "章" }));
}
async function getContent(chapter, item) { return "正文。"; }
''';

ExtensionItem _item(String? latest) =>
    ExtensionItem(id: 'b1', title: '斗破苍穹', latest: latest);

void main() {
  group('ExtensionItem 最新章节别名归一化', () {
    String? latestOf(Map<String, dynamic> extra) =>
        ExtensionItem.tryFromJson({'id': '1', 'title': '书', ...extra})!.latest;

    test('latestChapter / lastChapter 等别名不再被丢弃', () {
      expect(latestOf({'latestChapter': '第604章 身世'}), '第604章 身世');
      expect(latestOf({'lastChapter': '第590章 决战'}), '第590章 决战');
      expect(latestOf({'latestChapterName': '第12章'}), '第12章');
      expect(latestOf({'last_chapter_title': '第13章'}), '第13章');
      expect(latestOf({'latest': '第3章'}), '第3章');
    });

    test('对象形式取章名，不强转抛错丢条目', () {
      expect(
        latestOf({
          'latest_chapter': {'cname': '第88章 归来'},
        }),
        '第88章 归来',
      );
      expect(
        latestOf({
          'lastChapter': {'title': '第89章'},
        }),
        '第89章',
      );
      expect(
        latestOf({
          'latest': {'chapterName': '第90章'},
        }),
        '第90章',
      );
    });

    test('章节别名优先于被挪作评分的 latest；空串归一为 null', () {
      expect(
        latestOf({'latest': '8.5分', 'lastChapter': '第590章 决战'}),
        '第590章 决战',
      );
      expect(latestOf({'latest': ''}), isNull);
      expect(latestOf({'latest': '  '}), isNull);
      expect(latestOf({}), isNull);
      // 别名是数字多半是章节 id，不当章名；latest 数字不抛错。
      expect(latestOf({'lastChapter': 123456}), isNull);
      expect(latestOf({'latest': 604}), '604');
    });
  });

  group('changeSourceLatestLabel 第三行文案', () {
    test('最新章节拼「最新」，自带前缀不重复', () {
      expect(changeSourceLatestLabel(_item('第604章 身世')), '最新 第604章 身世');
      expect(changeSourceLatestLabel(_item('最新：第588章 归来')), '最新 第588章 归来');
      expect(changeSourceLatestLabel(_item('更新至第588章')), '最新 第588章');
      expect(changeSourceLatestLabel(_item('最新章节 第588章')), '最新 第588章');
      expect(changeSourceLatestLabel(_item('身世之谜')), '最新 身世之谜');
    });

    test('评分/集数/下载量等非章节文案不冒充最新章节', () {
      expect(changeSourceLatestLabel(_item('8.5分')), '8.5分');
      expect(changeSourceLatestLabel(_item('全24集')), '全24集');
      expect(changeSourceLatestLabel(_item('下载量 12345')), '下载量 12345');
      expect(changeSourceLatestLabel(_item('604')), '604');
    });

    test('无最新章节不显示第三行', () {
      expect(changeSourceLatestLabel(_item(null)), isNull);
      expect(changeSourceLatestLabel(_item('')), isNull);
      expect(changeSourceLatestLabel(_item('最新：')), isNull);
    });
  });

  testWidgets('换源抽屉第三行：别名字段/评分混排/自带前缀各归其位', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    final store = ExtensionStore(repo);
    addTearDown(db.close);

    late Book book;
    await tester.runAsync(() async {
      final extA = await store.importScript(
        _script('com.b95.a', '甲源', 'latest: "第100章 当前"'),
      );
      await store.importScript(
        _script('com.b95.b', '乙源', 'latestChapter: "第604章 身世"'),
      );
      await store.importScript(
        _script('com.b95.c', '丙源', 'latest: "8.5分", lastChapter: "第590章 决战"'),
      );
      await store.importScript(
        _script('com.b95.d', '丁源', 'latest: "最新：第588章 归来"'),
      );
      await store.importScript(_script('com.b95.e', '戊源', 'latest: "9.1分"'));
      final item = (await store.search(extA, '斗破', 1)).single;
      final chapters = await store.getChapters(extA, item);
      final id = await store.addToShelf(extA, item, chapters);
      book = (await repo.getBook(id))!;
    });

    await tester.pumpWidget(
      RepaintBoundary(
        key: const ValueKey('shot95'),
        child: MaterialApp(
          theme: MoliTheme.light(),
          home: Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: ElevatedButton(
                  onPressed: () => showChangeSourceSheet(
                    context,
                    store: store,
                    repository: repo,
                    book: book,
                    currentChapterIndex: 0,
                    currentChapterTitle: '第1章',
                  ),
                  child: const Text('换源'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('换源'));
    for (var i = 0; i < 30; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      if (find.text('戊源').evaluate().isNotEmpty &&
          find.textContaining('正在各扩展搜索').evaluate().isEmpty) {
        break;
      }
    }
    await tester.pump(const Duration(milliseconds: 400));

    // 别名字段的真实最新章节、别名盖过评分、自带前缀不重复、
    // 纯评分不冒充最新章节、当前来源照常标记。
    expect(find.text('最新 第604章 身世'), findsOneWidget);
    expect(find.text('最新 第590章 决战'), findsOneWidget);
    expect(find.text('最新 第588章 归来'), findsOneWidget);
    expect(find.text('9.1分'), findsOneWidget);
    expect(find.text('最新 9.1分'), findsNothing);
    expect(find.text('最新 最新：第588章 归来'), findsNothing);
    expect(find.text('当前来源'), findsOneWidget);
    expect(tester.takeException(), isNull);

    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot95')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      final png = data!.buffer.asUint8List();
      await Directory(_outDir).create(recursive: true);
      await File('$_outDir/batch95-change-source-latest.png').writeAsBytes(png);
      expect(png.length, greaterThan(1000));
    });
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
