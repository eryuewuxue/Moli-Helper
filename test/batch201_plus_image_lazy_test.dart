// batch201：扩展+网页图懒加载——页面先渲染，图片逐张
// 取图+解密（config.imageDecrypt）后 JS 换 src，不整页
// 等图、不整页重载；one 扩展改声明式懒加载。
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/browser/embedded_web_page.dart';
import 'package:moli_reader/features/extensions/extension_cover_image.dart';
import 'package:moli_reader/features/extensions/extension_crypto.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/extensions/extension_screens.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:provider/provider.dart';

const _key = '0123456789abcdef';
const _iv = 'abcdef0123456789';

final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAFgAAAB4CAIAAAD5W6JVAAAAsUlEQVR4nO3QQQ0AIBDAMOScfxXIAgV82aPJBCxde0a39f0gEggQIECAAAECBAgQIECAAAECBAgQIBKBAAECBAgQIECAAAECBAgQIECAAAEiEQgQIECAAAECBAgQIECAAAECBAgQIBKBAAECBAgQIECAAAECBAgQIECAAAEiEQgQIECAAAECBAgQIECAAAECBAgQIBKBAAECBAgQIECAAAECBAgQIECAAAEiEQgQIECAAAECBAgQIECAAAECBAgQIBKBAAECBAgQIECAAAECBAgQIECAAAEiEQgQIECAAAECBAgQIECAAAECBAgQIBKBAAECBAgQIECAAAECBAgQIECAAAEiEQgQIEC8OshXIKSK7RGiAAAAAElFTkSuQmCC',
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

  test('换图脚本：按原 src 换 data URI 并恢复显示', () {
    final script = embeddedImageSwapScript({
      'https://img.x.com/a_thumbnail.jpg': 'data:image/png;base64,AAA',
    });
    expect(script, contains('https://img.x.com/a_thumbnail.jpg'));
    expect(script, contains('data:image/png;base64,AAA'));
    expect(script, contains('removeAttribute("onerror")'));
    expect(script, contains('im.style.opacity="1"'));
  });

  test('one 扩展懒加载：只声明不预解密', () {
    final one = File(
      '/home/hatch/workspace/your_files/extensions/one-app-plus.js',
    ).readAsStringSync();
    expect(one, contains('version: "1.6.0"'));
    expect(one, contains('imageDecrypt: { scheme: "aes-cbc"'));
    expect(one, contains('images: imgs, imageDecrypt: imgDecryptDecl()'));
    expect(one, contains('loading=\\"lazy\\"'));
    expect(one, isNot(contains('decryptImage')));
    expect(one, isNot(contains('withDecryptedCovers')));
    expect(one, isNot(contains('data:image')));
    // 登录面板保留：自己的身份自己填，不内置账号凭据。
    expect(one, contains('login.submit'));
    expect(one, contains('ownUuid'));
  });

  testWidgets('扩展+页面先出，图片未就绪不挡页面', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    addTearDown(db.close);
    final store = ExtensionStore(repo);
    final controller = LibraryController(
      repository: repo,
      importService: ImportService(repo),
    );
    addTearDown(controller.dispose);

    // 图片取图挂起：页面必须先渲染出来。
    final gate = Completer<Uint8List>();
    final fetched = <String>[];
    ExtensionCoverImage.debugFetcher = (url) {
      fetched.add(url);
      return gate.future;
    };

    const script =
        '''
var config = { id: "t.pluslazy", name: "懒加载站", version: "1.0.0",
  type: "aggregate", plus: true,
  imageDecrypt: { scheme: "aes-cbc", key: "$_key", iv: "$_iv" } };
async function search(k,p){return []}
async function explore(c,f,p){return []}
async function getDetail(item){return item}
async function getChapters(item){return [{id:item.id,title:"正文"}]}
async function getContent(ch,item){return {text:"x"}}
async function getPlusPage(ctx){
  return { title: "懒加载页", html: "<html><body><h1>每日精选</h1>" +
    "<img loading=\\"lazy\\" src=\\"https://img.x.com/a_thumbnail.jpg\\" " +
    "onerror=\\"this.style.opacity=0\\"></body></html>" };
}
''';
    late InstalledExtension ext;
    await tester.runAsync(() async {
      ext = await store.importScript(script);
    });
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<LibraryController>.value(value: controller),
          Provider<ExtensionStore>.value(value: store),
        ],
        child: MaterialApp(
          theme: MoliTheme.light(),
          home: ExtensionPlusPage(store: store, extension: ext),
        ),
      ),
    );
    for (var i = 0; i < 30; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      if (find.text('懒加载页').evaluate().isNotEmpty) break;
    }
    // 图片还没回来，页面标题已出、光圈已消失。
    expect(find.text('懒加载页'), findsOneWidget);
    expect(fetched, contains('https://img.x.com/a_thumbnail.jpg'));
    expect(gate.isCompleted, isFalse);

    // 图片就绪（密文，软件按声明解密）后换 src 不报错。
    gate.complete(_cipher());
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('懒加载页'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
  });
}
