// batch196：图片解密懒加载——扩展只声明 imageDecrypt，
// 软件在封面进入可见范围时逐张取图+解密，不整页预解密。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/features/extensions/extension_cover_image.dart';
import 'package:moli_reader/features/extensions/extension_crypto.dart';
import 'package:moli_reader/features/extensions/extension_image_decrypt.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/extensions/extension_screens.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';
const _key = '0123456789abcdef';
const _iv = 'abcdef0123456789';

final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAFgAAAB4CAIAAAD5W6JVAAAAsUlEQVR4nO3QQQ0AIBDAMOScfxXIAgV82aPJBCxde0a39f0gEggQIECAAAECBAgQIECAAAECBAgQIBKBAAECBAgQIECAAAECBAgQIECAAAEiEQgQIECAAAECBAgQIECAAAECBAgQIBKBAAECBAgQIECAAAECBAgQIECAAAEiEQgQIECAAAECBAgQIECAAAECBAgQIBKBAAECBAgQIECAAAECBAgQIECAAAEiEQgQIECAAAECBAgQIECAAAECBAgQIBKBAAECBAgQIECAAAECBAgQIECAAAEiEQgQIEC8OshXIKSK7RGiAAAAAElFTkSuQmCC',
);

Uint8List _cipher() => MoliCrypto.aesBytes(
  Uint8List.fromList(_png),
  Uint8List.fromList(utf8.encode(_key)),
  true,
  mode: 'CBC',
  iv: Uint8List.fromList(utf8.encode(_iv)),
);

void main() {
  tearDown(() {
    ExtensionCoverImage.debugFetcher = null;
    ExtensionCoverImage.debugClearCache();
  });

  test('解密声明解析：config 默认/条目覆盖/漫画逐张/整章共享', () {
    final config = ExtensionConfig.fromJson({
      'id': 'x',
      'name': 'X',
      'version': '1',
      'type': 'aggregate',
      'imageDecrypt': {'scheme': 'aes-cbc', 'key': _key, 'iv': _iv},
    });
    expect(config.imageDecrypt?.scheme, 'aes-cbc');
    final item = ExtensionItem.tryFromJson({
      'id': '1',
      'title': '甲',
      'cover': {
        'url': 'https://img.x.com/a.jpg',
        'decrypt': {'key': _key, 'iv': _iv},
      },
    })!;
    expect(item.cover, 'https://img.x.com/a.jpg');
    expect(item.coverDecrypt?.key, _key);
    // 条目没声明时注入 config 默认，声明了不被覆盖。
    final plain = ExtensionItem.tryFromJson({
      'id': '2',
      'title': '乙',
      'cover': 'https://img.x.com/b.jpg',
    })!.withCoverDecrypt(config.imageDecrypt);
    expect(plain.coverDecrypt?.key, _key);
    expect(item.withCoverDecrypt(null).coverDecrypt?.key, _key);
    // toJson 往返保留声明（入架/浏览记录重进仍能解密）。
    expect(ExtensionItem.decode(item.encode()).coverDecrypt?.iv, _iv);

    final images = parseComicImages({
      'imageDecrypt': {'key': _key, 'iv': _iv},
      'images': [
        'https://img.x.com/1.jpg',
        {
          'url': 'https://img.x.com/2.jpg',
          'decrypt': {'scheme': 'xor', 'key': 'k'},
        },
      ],
    })!;
    expect(images[0].decrypt?.scheme, 'aes-cbc');
    expect(images[1].decrypt?.scheme, 'xor');
  });

  test('逐张解密还原明文，明文不误伤', () async {
    const decl = ExtensionImageDecrypt(scheme: 'aes-cbc', key: _key, iv: _iv);
    expect(await decryptExtensionImageBytes(_cipher(), decl), _png);
    expect(
      await decryptExtensionImageBytes(Uint8List.fromList(_png), decl),
      _png,
    );
    expect(await decryptExtensionImageBytes(_cipher(), null), _cipher());
  });

  testWidgets('封面懒加载：屏外不取图，滚动进入才取图解密', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final fetched = <String>[];
    ExtensionCoverImage.debugFetcher = (url) async {
      fetched.add(url);
      return _cipher();
    };
    const decl = ExtensionImageDecrypt(scheme: 'aes-cbc', key: _key, iv: _iv);
    final items = [
      for (var i = 0; i < 30; i++)
        ExtensionItem(
          id: '$i',
          title: '加密封面 $i',
          author: '作者',
          cover: 'https://img.x.com/$i.jpg',
          coverDecrypt: decl,
        ),
    ];
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: RepaintBoundary(
          key: const ValueKey('shot196'),
          child: Scaffold(
            body: ListView.builder(
              padding: const EdgeInsets.fromLTRB(18, 80, 18, 18),
              itemCount: items.length,
              itemBuilder: (_, i) =>
                  ExtensionItemTile(item: items[i], onTap: () {}),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 200)),
      );
      await tester.pump();
    }
    // 只取可见+预取带内的封面，30 张没有整页预取/预解密。
    expect(fetched.length, lessThan(15), reason: 'fetched=$fetched');
    expect(find.byType(Image), findsWidgets);
    final beforeScroll = fetched.length;
    await tester.drag(find.byType(ListView), const Offset(0, -1600));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pump();
    expect(fetched.length, greaterThan(beforeScroll));
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot196')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      await Directory(_outDir).create(recursive: true);
      await File('$_outDir/batch196-image-decrypt-lazy.png')
          .writeAsBytes(data!.buffer.asUint8List());
    });
  });
}
