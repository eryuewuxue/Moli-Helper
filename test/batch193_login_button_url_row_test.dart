// Batch193: 带登录的扩展，网址复制/刷新行右边显示登录按钮
// （阅读器/漫画/音频三容器一致），点击打开登录抽屉；
// 无登录扩展不显示、行对齐不变。
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/features/reader/audio_player_screen.dart';
import 'package:moli_reader/features/reader/comic_reader_screen.dart';
import 'package:moli_reader/features/reader/reader_screen.dart';
import 'package:moli_reader/import/parsed_book.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

const _loginScript = '''
var config = {
  id: "com.demo.login", name: "登录书城", version: "1.0.0", type: "book",
  login: { title: "账号登录", fields: [
    { id: "username", label: "用户名", type: "text" },
    { id: "password", label: "密码", type: "password" }
  ] }
};
moli.event.on("login.submit", async function (ctx) {
  return { success: true, message: "欢迎 " + ctx.fields.username };
});
async function search(key, page) { return [{ id: "1", title: "十日终焉" }]; }
async function getChapters(item) { return [{ id: "c1", title: "第1章 空屋" }]; }
async function getContent(chapter, item) { return "正文。"; }
''';

const _plainScript = '''
var config = {
  id: "com.demo.plain", name: "无登录书城", version: "1.0.0", type: "book"
};
async function search(key, page) { return [{ id: "1", title: "十日终焉" }]; }
async function getChapters(item) { return [{ id: "c1", title: "第1章 空屋" }]; }
async function getContent(chapter, item) { return "正文。"; }
''';

Future<void> _shot(WidgetTester tester, String name) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(const ValueKey('shot')),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    final dir = Directory(_outDir);
    await dir.create(recursive: true);
    await File('${dir.path}/$name').writeAsBytes(bytes!.buffer.asUint8List());
  });
}

Future<void> _settle(WidgetTester tester, [int rounds = 12]) async {
  for (var i = 0; i < rounds; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 80)),
    );
    await tester.pump(const Duration(milliseconds: 80));
  }
}

void main() {
  testWidgets('网址行右边登录按钮：阅读器/漫画/音频', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    addTearDown(db.close);
    final store = ExtensionStore(repo);
    late Book loginBook;
    late Book plainBook;
    await tester.runAsync(() async {
      await store.importScript(_loginScript);
      await store.importScript(_plainScript);
      for (final (id, title) in [
        ('ext:com.demo.login:1', '十日终焉'),
        ('ext:com.demo.plain:1', '十日终焉'),
      ]) {
        await repo.insertParsedBook(
          ParsedBook(
            id: id,
            title: title,
            author: '杀虫队队员',
            format: 'extension',
            fileName: 'extension',
            chapters: [
              ParsedChapter(
                title: '第1章 空屋',
                blocks: [
                  for (var i = 0; i < 30; i++)
                    ContentBlock.paragraph('第${i + 1}段正文，房间中央放着一张大圆桌。'),
                ],
                locator: 'https://example.com/chapter/c1',
              ),
            ],
          ),
        );
      }
      loginBook = (await repo.getBook('ext:com.demo.login:1'))!;
      plainBook = (await repo.getBook('ext:com.demo.plain:1'))!;
    });

    Widget wrap(Widget child) => MaterialApp(
      theme: MoliTheme.light(),
      builder: (context, c) =>
          RepaintBoundary(key: const ValueKey('shot'), child: c),
      home: child,
    );

    // 阅读器：点中间呼出菜单，登录按钮在网址胶囊右边同高。
    await tester.pumpWidget(
      wrap(ReaderScreen(book: loginBook, repository: repo)),
    );
    await _settle(tester);
    await tester.tapAt(const Offset(206, 457));
    await _settle(tester, 8);
    final loginBtn = find.byKey(const ValueKey('extension-login-button'));
    expect(loginBtn, findsOneWidget);
    expect(find.text('登录'), findsOneWidget);
    final urlRect = tester.getRect(
      find.byKey(const ValueKey('reader-chapter-url')),
    );
    final btnRect = tester.getRect(loginBtn);
    expect(btnRect.left, greaterThan(urlRect.right));
    expect(btnRect.center.dy, closeTo(urlRect.center.dy, 2));
    expect(btnRect.size, const Size(48, 36));
    expect(
      tester.getCenter(find.byKey(const ValueKey('reader-refresh'))).dx,
      lessThan(btnRect.center.dx),
    );
    await _shot(tester, 'batch193-reader-login-button.png');

    // 点击打开登录抽屉。
    await tester.tap(loginBtn);
    await _settle(tester, 8);
    expect(find.text('账号登录'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('extension-login-field-username')),
      findsOneWidget,
    );
    await tester.tapAt(const Offset(206, 120));
    await _settle(tester, 6);
    expect(find.text('账号登录'), findsNothing);

    // 无登录扩展：阅读器不显示登录按钮。
    await tester.pumpWidget(
      wrap(ReaderScreen(book: plainBook, repository: repo)),
    );
    await _settle(tester);
    await tester.tapAt(const Offset(206, 457));
    await _settle(tester, 8);
    expect(find.byKey(const ValueKey('reader-chapter-url')), findsOneWidget);
    expect(loginBtn, findsNothing);

    // 漫画：同行右边登录按钮。
    final png = await tester.runAsync<Uint8List>(() async {
      final recorder = ui.PictureRecorder();
      Canvas(recorder).drawRect(
        const Rect.fromLTWH(0, 0, 800, 1200),
        Paint()..color = const Color(0xFF33587F),
      );
      final image = await recorder.endRecording().toImage(800, 1200);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      return bytes!.buffer.asUint8List();
    });
    await tester.pumpWidget(
      wrap(
        ComicReaderScreen(
          book: loginBook,
          repository: repo,
          debugImages: const [ComicImage(url: 'https://example.com/p1.jpg')],
          debugImageBytes: png,
        ),
      ),
    );
    await _settle(tester);
    await tester.tapAt(const Offset(206, 457));
    await _settle(tester, 8);
    expect(loginBtn, findsOneWidget);
    final comicUrlRect = tester.getRect(
      find.byKey(const ValueKey('comic-chapter-url')),
    );
    final comicBtnRect = tester.getRect(loginBtn);
    expect(comicBtnRect.left, greaterThan(comicUrlRect.right));
    expect(comicBtnRect.center.dy, closeTo(comicUrlRect.center.dy, 2));
    await _shot(tester, 'batch193-comic-login-button.png');

    // 音频：网址行右边登录按钮（宽 56）。
    final controller = AudioPlayerController.testing();
    await tester.pumpWidget(
      wrap(
        AudioPlayerScreen(
          book: loginBook,
          repository: repo,
          controller: controller,
          debugContent: parseAudioContent({
            'url': 'https://x.com/ep1.mp3',
            'duration': 372,
          }),
          debugMetas: const [
            ChapterMeta(
              index: 0,
              title: '第1集',
              wordCount: 0,
              locator: 'ep1',
            ),
          ],
        ),
      ),
    );
    await _settle(tester);
    expect(loginBtn, findsOneWidget);
    expect(tester.getSize(loginBtn), const Size(56, 36));
    expect(find.text('登录'), findsOneWidget);
    await _shot(tester, 'batch193-audio-login-button.png');
    expect(tester.takeException(), isNull);
  });
}
