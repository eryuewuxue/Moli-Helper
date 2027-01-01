// batch189：扩展封面不显示——别名字段归一、空串/协议相对
// 地址处理、封面走扩展通道（OkHttp+代理+UA）而非直连。
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/features/extensions/extension_cover_image.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/extensions/extension_screens.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

// 88×120 红色 PNG。
final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAFgAAAB4CAIAAAD5W6JVAAAAsUlEQVR4nO3QQQ0AIBDAMOScfxXIAgV82aPJBCxde0a39f0gEggQIECAAAECBAgQIECAAAECBAgQIBKBAAECBAgQIECAAAECBAgQIECAAAEiEQgQIECAAAECBAgQIECAAAECBAgQIBKBAAECBAgQIECAAAECBAgQIECAAAEiEQgQIECAAAECBAgQIECAAAECBAgQIBKBAAECBAgQIECAAAECBAgQIECAAAEiEQgQIEC8OshXIKSK7RGiAAAAAElFTkSuQmCC',
);

void main() {
  tearDown(() {
    ExtensionCoverImage.debugFetcher = null;
    ExtensionCoverImage.debugClearCache();
  });

  test('封面别名字段/空串/协议相对地址归一', () {
    expect(
      ExtensionItem.tryFromJson({
        'id': '1',
        'title': '甲',
        'coverUrl': 'https://img.x.com/a.jpg',
      })!.cover,
      'https://img.x.com/a.jpg',
    );
    expect(
      ExtensionItem.tryFromJson({
        'id': '2',
        'title': '乙',
        'cover': '',
        'poster': '//img.x.com/b.jpg',
      })!.cover,
      'https://img.x.com/b.jpg',
    );
    expect(
      ExtensionItem.tryFromJson({
        'id': '3',
        'title': '丙',
        'image': {'url': ' https://img.x.com/c.jpg '},
      })!.cover,
      'https://img.x.com/c.jpg',
    );
    expect(
      ExtensionItem.tryFromJson({'id': '4', 'title': '丁', 'cover': '  '})!
          .cover,
      isNull,
    );
    expect(normalizeExtensionCoverUrl(''), isNull);
    expect(normalizeExtensionCoverUrl('/relative.jpg'), isNull);
    expect(
      normalizeExtensionCoverUrl('//img.x.com/a.jpg'),
      'https://img.x.com/a.jpg',
    );
    // 详情补全返回空封面不冲掉列表已有封面。
    final base = ExtensionItem.tryFromJson({
      'id': '5',
      'title': '戊',
      'cover': 'https://img.x.com/e.jpg',
    })!;
    final merged = base.merge(
      const ExtensionItem(id: '5', title: '戊', cover: ''),
    );
    expect(merged.cover, 'https://img.x.com/e.jpg');
  });

  testWidgets('扩展列表封面真显示（走取图通道+缓存）', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    var fetches = 0;
    ExtensionCoverImage.debugFetcher = (url) async {
      fetches++;
      return _png;
    };
    final items = [
      ExtensionItem.tryFromJson({
        'id': '1',
        'title': '有封面的书',
        'author': '作者甲',
        'coverUrl': 'https://img.x.com/a.jpg',
      })!,
      ExtensionItem.tryFromJson({
        'id': '2',
        'title': '协议相对封面',
        'author': '作者乙',
        'poster': '//img.x.com/b.jpg',
      })!,
      ExtensionItem.tryFromJson({
        'id': '3',
        'title': '无封面占位',
        'author': '作者丙',
      })!,
    ];
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: RepaintBoundary(
          key: const ValueKey('shot189'),
          child: Scaffold(
            body: ListView(
              padding: const EdgeInsets.fromLTRB(18, 80, 18, 18),
              children: [
                for (final item in items)
                  ExtensionItemTile(item: item, onTap: () {}),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pump();
    // 两张封面都取到并渲染为 Image（占位图标只剩无封面那条）。
    expect(find.byType(Image), findsNWidgets(2));
    expect(fetches, 2);
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot189')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      await Directory(_outDir).create(recursive: true);
      await File('$_outDir/batch189-extension-cover.png')
          .writeAsBytes(data!.buffer.asUint8List());
    });
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
