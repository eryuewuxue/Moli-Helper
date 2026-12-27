import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/features/library/shelf_search_screen.dart';
import 'package:moli_reader/features/sources/source_store.dart';
import 'package:moli_reader/features/sources/legado_engine.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:provider/provider.dart';

/// 聚合搜索单一合并列表截图：412×915 Golden 画布（无状态栏/
/// 底部导航，一屏比真机多；截图字体缺字形会显方块，真机正常）。
const _outDir = '/home/hatch/workspace/your_files/screenshots';

void main() {
  testWidgets('aggregate merged best-match list screenshot', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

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
    await tester.runAsync(() => BookSourceStore.instance.bind(repo));
    Map<String, dynamic> src(String name, String host, int weight) =>
        <String, dynamic>{
          'bookSourceName': name,
          'bookSourceUrl': 'https://$host',
          'enabled': true,
          'weight': weight,
          'searchUrl': 'https://$host/search?q={{key}}&page={{page}}',
        };
    await tester.runAsync(
      () => BookSourceStore.instance.importText(
        jsonEncode([
          src('快源书城', 'fast.example.com', 0),
          src('慢源书库', 'slow.example.com', 99),
          src('坏源', 'bad.example.com', 50),
        ]),
      ),
    );

    SourceBookItem item(
      String host,
      String title,
      String author,
      String path,
    ) => SourceBookItem(
      sourceUrl: 'https://$host',
      title: title,
      author: author,
      bookUrl: 'https://$host$path',
      lastChapter: '第一千六百四十八章 大结局',
      kind: '玄幻',
    );

    await tester.pumpWidget(
      ChangeNotifierProvider<LibraryController>.value(
        value: controller,
        child: MaterialApp(
          theme: MoliTheme.light(),
          home: RepaintBoundary(
            key: const ValueKey('agg-shot'),
            child: ShelfSearchScreen(
              searchLoader: (source, keyword, page) async {
                if (page > 1) return const <SourceBookItem>[];
                switch (source.bookSourceName) {
                  case '快源书城':
                    await Future<void>.delayed(
                      const Duration(milliseconds: 30),
                    );
                    return [
                      item('fast.example.com', '斗破苍穹', '天蚕土豆', '/b/1'),
                      item('fast.example.com', '斗破苍穹外传', '别人', '/b/2'),
                    ];
                  case '慢源书库':
                    await Future<void>.delayed(
                      const Duration(milliseconds: 200),
                    );
                    return [
                      item('slow.example.com', '斗破苍穹', '天蚕土豆', '/b/9'),
                      item('slow.example.com', '武动乾坤', '天蚕土豆', '/b/10'),
                    ];
                  default:
                    await Future<void>.delayed(
                      const Duration(milliseconds: 60),
                    );
                    throw Exception('HTTP 403 code=40301 blocked by waf');
                }
              },
            ),
          ),
        ),
      ),
    );
    await tester.enterText(find.byType(TextField), '斗破苍穹');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    // 流式到达：快源先出，慢源随后合并（同书 2 个来源）。
    await tester.pump(const Duration(milliseconds: 80));
    expect(find.textContaining('快源书城'), findsWidgets);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    expect(find.textContaining('2 个来源'), findsOneWidget);
    expect(find.textContaining('最佳匹配'), findsOneWidget);
    expect(find.textContaining('坏源'), findsWidgets);

    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('agg-shot')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      final dir = Directory(_outDir);
      await dir.create(recursive: true);
      await File('${dir.path}/aggregate-merged-list.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });
  });
}
