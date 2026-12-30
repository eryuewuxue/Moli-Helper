// Batch58: 音频容器——type audio 放行、getContent 契约
// （多格式/自定义解密 dataBase64/歌词）、播放页胶囊体系、迷你条。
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
import 'package:moli_reader/features/reader/audio_player_screen.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

void main() {
  test('audio 契约归一化：多格式/解密字节/歌词/相对地址', () {
    for (final ext in ['mp3', 'm4a', 'aac', 'ogg', 'opus', 'flac', 'wav', 'm3u8']) {
      final a = parseAudioContent('https://x.com/a.$ext?sign=1');
      expect(a?.format, ext, reason: ext);
    }
    final decrypted = parseAudioContent({
      'dataBase64': 'aGVsbG8=',
      'format': 'flac',
      'duration': 120,
      'lyric': '[00:01.00]第一行\n[00:05.50]第二行',
    });
    expect(decrypted?.dataBase64, 'aGVsbG8=');
    expect(decrypted?.format, 'flac');
    expect(decrypted?.lyrics.length, 2);
    expect(decrypted?.lyrics[1].time, const Duration(milliseconds: 5500));
    final rel = parseAudioContent(
      {'audio': '/ep1.m4a', 'headers': {'Referer': 'https://x.com'}},
      base: Uri.parse('https://x.com/base/'),
    );
    expect(rel?.url, 'https://x.com/ep1.m4a');
    expect(rel?.headers['Referer'], 'https://x.com');
    expect(parseAudioContent({'foo': 1}), isNull);
    expect(formatAudioTime(const Duration(seconds: 3725)), '1:02:05');
  });

  testWidgets('audio 扩展可导入 + 播放页截图 + 迷你条', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    addTearDown(db.close);
    final store = ExtensionStore(repo);
    late Book book;
    await tester.runAsync(() async {
      final ext = await store.importScript('''
var config = {name:"示例音频", version:"1.0.0", type:"audio",
  homepage:"https://x.com", permissions:["network"],
  categories:[{id:"hot", title:"热门"}]};
async function search(k,p){return [{id:"a1",title:"星尘电台",author:"主播甲"}];}
async function explore(c,f,p){return search("",1);}
async function getChapters(item){return [
  {id:"ep1",title:"第1集 星尘之旅",duration:372},
  {id:"ep2",title:"第2集 海边小镇",duration:300}];}
async function getContent(ch,item){return {
  url:"https://x.com/"+ch.id+".mp3", format:"mp3", duration:372,
  lyric:"[00:01.00]星尘亮起的地方\\n[00:08.00]我们一起出发"};}
''');
      expect(ext.config.type, 'audio');
      final items = await store.search(ext, '星尘', 1);
      final chapters = await store.getChapters(ext, items.first);
      final audio = await store.getAudioContent(ext, chapters.first, items.first);
      expect(audio.url, 'https://x.com/ep1.mp3');
      expect(audio.lyrics.length, 2);
      final bookId = await store.addToShelf(ext, items.first, chapters);
      book = (await repo.getBook(bookId))!;
      expect(await store.bookType(bookId), 'audio');
    });

    final controller = AudioPlayerController.testing();
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: RepaintBoundary(
          key: const ValueKey('shot'),
          child: AudioPlayerScreen(
            book: book,
            repository: repo,
            controller: controller,
            debugContent: parseAudioContent({
              'url': 'https://x.com/ep1.mp3',
              'duration': 372,
              'lyric': '[00:01.00]星尘亮起的地方\n[00:08.00]我们一起出发',
            }),
            debugMetas: const [
              ChapterMeta(index: 0, title: '第1集 星尘之旅', wordCount: 0, locator: 'ep1'),
              ChapterMeta(index: 1, title: '第2集 海边小镇', wordCount: 0, locator: 'ep2'),
            ],
          ),
        ),
      ),
    );
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 60)),
      );
      await tester.pump(const Duration(milliseconds: 60));
    }
    expect(find.text('星尘电台'), findsWidgets);
    expect(find.text('第1集 星尘之旅'), findsOneWidget);
    expect(find.text('https://x.com/ep1.mp3'), findsOneWidget);
    // 底部四项：目录/日夜/定时图标 + 倍速文字。
    expect(find.byIcon(Icons.format_list_bulleted_rounded), findsOneWidget);
    expect(find.byIcon(Icons.dark_mode_outlined), findsOneWidget);
    expect(find.byIcon(Icons.schedule_rounded), findsOneWidget);

    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      final dir = Directory(_outDir);
      await dir.create(recursive: true);
      await File('${dir.path}/batch58-audio-player.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });

    // 迷你条：播放中离开页面后显示。
    controller.state = 'playing';
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: Scaffold(
          body: Stack(children: [AudioMiniPlayer(controller: controller)]),
        ),
      ),
    );
    await tester.pump();
    // 迷你悬浮窗与 TTS 一致：无文字、圆形封面+圆角图标。
    // 生成封面内含书名文字，只断言迷你窗无独立标题行。
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('audio-mini-player')),
        matching: find.text('第1集'),
      ),
      findsNothing,
    );
    expect(find.byKey(const ValueKey('audio-mini-player')), findsOneWidget);
    expect(find.byIcon(Icons.pause_rounded), findsOneWidget);
    expect(find.byIcon(Icons.skip_next_rounded), findsOneWidget);
  });
}
