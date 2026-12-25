// 1.0.35 新版 EPUB 验收回归：表格长按菜单不只保留“查看/复制”，
// 还应像图片一样真正把整张表导出为可解码的 PNG 并走相册保存通道。
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/core/reader_settings.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/reader/reader_screen.dart';
import 'package:moli_reader/import/parsed_book.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('长按整页表可保存：生成完整可解码 PNG 并发送相册保存请求', (tester) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    addTearDown(db.close);

    final raw = File('test/fixtures/jushi_table_block.json').readAsStringSync();
    final table = ContentBlock.fromJson(
      jsonDecode(raw) as Map<String, dynamic>,
    );
    expect(table.tableRows.length, 11);

    await tester.runAsync(() async {
      await repo.setSetting(
        'reader_settings',
        const ReaderSettings(pageTurnMode: PageTurnMode.slide).encode(),
      );
      await repo.insertParsedBook(
        ParsedBook(
          id: 'table-save-export-1035',
          title: '巨石城经济战纲要',
          author: '测试',
          format: 'epub',
          fileName: 'table-save.epub',
          chapters: [
            ParsedChapter(title: '巨石城经济战纲要', blocks: [table]),
          ],
        ),
      );
    });
    final book = await repo.getBook('table-save-export-1035');
    expect(book, isNotNull);

    // 真机有项目内置宋体与系统字体；widget 测试必须先显式 FontLoader，
    // 否则 toImage 里的中文只会画成 tofu 方框，无法验收导出图。
    await tester.runAsync(() async {
      final fontBytes = File('assets/fonts/NotoSerifSC-VF.ttf')
          .readAsBytesSync();
      for (final family in ['Noto Serif SC', 'ht']) {
        final loader = FontLoader(family)
          ..addFont(Future.value(ByteData.sublistView(fontBytes)));
        await loader.load();
      }
    });

    final calls = <MethodCall>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('com.moli.reader/share'),
      (call) async {
        calls.add(call);
        return 'saved';
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('com.moli.reader/share'),
        null,
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: ReaderScreen(book: book!, repository: repo),
      ),
    );
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(tester.takeException(), isNull);

    final semantics = tester.ensureSemantics();
    // 表格内各单元格的文本会合并进同一语义节点的 label，所以用前缀匹配，
    // 不能拿无障碍标签做整串相等。
    final tableFinder = find.bySemanticsLabel(RegExp(r'^表格，长按查看大图'));
    expect(tableFinder, findsOneWidget);
    await tester.longPressAt(tester.getCenter(tableFinder));
    await tester.pumpAndSettle(const Duration(milliseconds: 40));
    expect(find.text('查看大图'), findsOneWidget);
    expect(find.text('保存表格图片'), findsOneWidget);
    expect(find.text('复制表格文本'), findsOneWidget);

    await tester.tap(find.text('保存表格图片'));
    // 导出要等一帧绘制完成才能 toImage；纯 FakeAsync 不会推进真实
    // GPU/编解码回调，交替让真实事件循环运行再 pump。
    for (var i = 0; i < 80 && calls.isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }

    expect(tester.takeException(), isNull);
    expect(calls, hasLength(1), reason: '只保存一次，不因重建重复写入相册');
    expect(calls.single.method, 'saveImageToGallery');
    final args = calls.single.arguments as Map;
    expect(args['mimeType'], 'image/png');
    expect(args['name'], startsWith('茉莉-表格-'));
    expect(args['name'], endsWith('.png'));
    final pngBytes = Uint8List.fromList((args['bytes'] as List).cast<int>());
    expect(pngBytes.length, greaterThan(10000));
    expect(pngBytes.sublist(0, 8), [
      0x89,
      0x50,
      0x4E,
      0x47,
      0x0D,
      0x0A,
      0x1A,
      0x0A,
    ]);

    final dimensions = await tester.runAsync(() async {
      final codec = await ui.instantiateImageCodec(pngBytes);
      final frame = await codec.getNextFrame();
      final image = frame.image;
      final size = '${image.width}x${image.height}';
      image.dispose();
      codec.dispose();
      return size;
    });
    expect(dimensions, isNotNull);
    final parts = dimensions!.split('x').map(int.parse).toList();
    expect(parts[0], greaterThan(600), reason: '应是自然未压缩宽表，长按放大可用');
    expect(parts[1], greaterThan(parts[0]), reason: '11 行长表导出应为纵向长图');
    expect(find.text('表格图片已保存到相册'), findsWidgets);
    semantics.dispose();
  });
}
