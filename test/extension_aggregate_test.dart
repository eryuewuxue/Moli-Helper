import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_aggregate.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/extensions/extension_screens.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';

InstalledExtension _ext(String id, String name) => InstalledExtension(
  config: ExtensionConfig(id: id, name: name, version: '1', type: 'book'),
  script: '',
);

ExtensionItem _item(String id, String title, [String? author]) =>
    ExtensionItem(id: id, title: title, author: author);

void main() {
  group('聚合合并', () {
    test('同书去重合并来源，匹配档排序，同档先到靠前', () {
      final merger = AggregateMerger('斗破苍穹');
      final a = _ext('a', '甲源');
      final b = _ext('b', '乙源');
      // 乙源先到：包含匹配的书先出现。
      merger.addAll(b, [_item('b1', '斗破苍穹外传', '天蚕土豆')]);
      merger.addAll(a, [
        _item('a1', '斗破苍穹', '天蚕土豆'),
        _item('a2', '无关的书', '别人'),
      ]);
      merger.addAll(b, [_item('b2', '斗破 苍穹', '天蚕土豆')]);
      final entries = merger.entries;
      expect(entries.length, 3);
      // 全等档第一，且合并了甲乙两来源。
      expect(entries.first.item.title, '斗破苍穹');
      expect(entries.first.sources.length, 2);
      expect(entries.first.sources.map((s) => s.extension.config.name), [
        '甲源',
        '乙源',
      ]);
      // 前缀档第二，其他档最后。
      expect(entries[1].item.title, '斗破苍穹外传');
      expect(entries[2].item.title, '无关的书');
    });

    test('同扩展重复条目不重复加来源', () {
      final merger = AggregateMerger('x');
      final a = _ext('a', '甲源');
      merger.addAll(a, [_item('1', '书', '者')]);
      merger.addAll(a, [_item('1', '书', '者')]);
      expect(merger.entries.single.sources.length, 1);
    });

    test('谁快谁先出：快源结果先进快照，慢源后合并', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final store = ExtensionStore(LibraryRepository(db));
      // 直接种入两个扩展（绕过脚本校验，searchFn 注入）。
      final repo = LibraryRepository(db);
      await repo.setSetting(
        'extensions_v1',
        '[${_extJson('fast', '快源')},${_extJson('slow', '慢源')}]',
      );
      final snapshots = <int>[];
      final entries = await store.aggregateSearch(
        '斗破',
        1,
        onUpdate: (e, pending) => snapshots.add(e.length),
        searchFn: (ext) async {
          if (ext.config.id == 'slow') {
            await Future<void>.delayed(const Duration(milliseconds: 60));
            return [_item('s1', '斗破苍穹', '天蚕土豆')];
          }
          return [_item('f1', '斗破苍穹', '天蚕土豆')];
        },
      );
      // 快源先出一条，慢源同书合并后仍一条两来源。
      expect(snapshots, contains(1));
      expect(entries.length, 1);
      expect(entries.single.sources.length, 2);
      expect(entries.single.sources.first.extension.config.id, 'fast');
    });

    test('单扩展失败不拖垮整体，错误回传', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = LibraryRepository(db);
      await repo.setSetting(
        'extensions_v1',
        '[${_extJson('ok', '好源')},${_extJson('bad', '坏源')}]',
      );
      final store = ExtensionStore(repo);
      final errors = <String>[];
      final entries = await store.aggregateSearch(
        '书',
        1,
        onError: (name, e) => errors.add(name),
        searchFn: (ext) async {
          if (ext.config.id == 'bad') throw StateError('boom');
          return [_item('1', '书', '者')];
        },
      );
      expect(entries.length, 1);
      expect(errors, ['坏源']);
    });
  });

  test('布局/分组偏好持久化', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final store = ExtensionStore(LibraryRepository(db));
    expect(await store.layout(), 'list');
    expect(await store.groupByType(), isFalse);
    await store.setLayout('grid');
    await store.setGroupByType(true);
    // 新实例读同一库，偏好仍在。
    final store2 = ExtensionStore(LibraryRepository(db));
    expect(await store2.layout(), 'grid');
    expect(await store2.groupByType(), isTrue);
    await store2.setLayout('bogus');
    expect(await store2.layout(), 'list');
  });

  testWidgets('自动加载页脚无手动按钮，nearScrollBottom 判定', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: AutoLoadFooter(loading: false, hasMore: false)),
      ),
    );
    expect(find.text('没有更多了'), findsOneWidget);
    expect(find.text('加载更多'), findsNothing);
    expect(find.byType(FilledButton), findsNothing);

    final controller = ScrollController();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListView.builder(
            controller: controller,
            itemCount: 50,
            itemBuilder: (_, i) => SizedBox(height: 60, child: Text('$i')),
          ),
        ),
      ),
    );
    expect(nearScrollBottom(controller), isFalse);
    controller.jumpTo(controller.position.maxScrollExtent);
    expect(nearScrollBottom(controller), isTrue);
  });
}

String _extJson(String id, String name) =>
    '{"config":{"id":"$id","name":"$name","version":"1","type":"book"},'
    '"script":"","enabled":true,"installedAt":0}';
