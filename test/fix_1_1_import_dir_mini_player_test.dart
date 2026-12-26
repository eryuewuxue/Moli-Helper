import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/widgets/moli_spinner.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/library/settings_screen.dart';
import 'package:moli_reader/features/reader/tts_engine.dart';
import 'package:moli_reader/features/reader/tts_mini_player.dart';

const _book = Book(
  id: 'b1',
  title: '茉莉花开',
  author: '佚名',
  format: 'txt',
  fileName: 'moli.txt',
  totalWords: 1000,
  addedAt: 0,
  sourceBytes: 100,
);

void main() {
  late AppDatabase db;
  late LibraryRepository repo;
  late List<String> ttsCalls;
  Object? importDirResult;
  Object? pickResult;

  void mockChannel(String name, Future<Object?> Function(MethodCall) handler) {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(MethodChannel(name), handler);
  }

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db);
    ttsCalls = [];
    importDirResult = null;
    pickResult = null;
    mockChannel('com.moli.reader/import_dir', (call) async {
      return switch (call.method) {
        'getImportDir' => importDirResult,
        'pickImportDir' => pickResult,
        _ => null,
      };
    });
    mockChannel('com.moli.reader/tts', (call) async {
      ttsCalls.add(call.method);
      return null;
    });
  });

  tearDown(() async {
    mockChannel('com.moli.reader/import_dir', (call) async => null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('com.moli.reader/import_dir'),
          null,
        );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('com.moli.reader/tts'),
          null,
        );
    await db.close();
  });

  Future<void> pumpSettings(WidgetTester tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: Scaffold(body: SettingsScreen(repository: repo)),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  group('设置页第三方导入目录行', () {
    testWidgets('显示当前目录名，点击更换后刷新副标题并提示', (tester) async {
      importDirResult = {
        'uri': 'content://tree/a',
        'name': '茉莉导入',
        'valid': true,
      };
      pickResult = {'uri': 'content://tree/b', 'name': '我的书库', 'valid': true};
      await pumpSettings(tester);

      expect(find.text('第三方导入目录'), findsOneWidget);
      expect(find.text('茉莉导入'), findsOneWidget);

      await tester.ensureVisible(
        find.byKey(const ValueKey('settings-import-dir')),
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('settings-import-dir')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('我的书库'), findsOneWidget);
      expect(find.textContaining('第三方导入目录已设为'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('未设置时副标题提示首次导入时选择，取消选择不打扰', (tester) async {
      importDirResult = null;
      pickResult = null; // 用户取消
      await pumpSettings(tester);

      expect(find.text('第三方导入目录'), findsOneWidget);
      expect(find.text('未设置，首次导入时选择'), findsOneWidget);

      await tester.ensureVisible(
        find.byKey(const ValueKey('settings-import-dir')),
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('settings-import-dir')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('未设置，首次导入时选择'), findsOneWidget);
      expect(find.byType(SnackBar), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('TTS 迷你播放条', () {
    Future<TtsReadingController> pumpMini(
      WidgetTester tester, {
      String state = 'speaking',
      VoidCallback? onOpen,
    }) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final controller = TtsReadingController.testing(book: _book);
      controller.debugSeedMiniPlayer(
        book: _book,
        chapterTitle: '第一章 初见',
        state: state,
        hasNextChapter: true,
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: MoliTheme.light(),
          home: Scaffold(
            body: Stack(
              children: [
                const SizedBox.expand(),
                TtsMiniPlayer(
                  controller: controller,
                  repository: repo,
                  onOpen: onOpen,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      return controller;
    }

    testWidgets('紧凑条无文字，暂停/继续/下一章/关闭回调到 controller', (tester) async {
      await pumpMini(tester);
      expect(find.byKey(const ValueKey('tts-mini-player')), findsOneWidget);
      expect(find.text('第一章 初见'), findsNothing);
      final next = tester.widget<IconButton>(
        find.byKey(const ValueKey('tts-mini-player-next')),
      );
      expect(next.onPressed, isNotNull);

      await tester.tap(find.byKey(const ValueKey('tts-mini-player-toggle')));
      await tester.pump();
      expect(ttsCalls, ['pause']);
      expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('tts-mini-player-toggle')));
      await tester.pump();
      expect(ttsCalls, ['pause', 'resume']);
      expect(find.byIcon(Icons.pause_rounded), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('tts-mini-player-close')));
      await tester.pump();
      expect(ttsCalls, ['pause', 'resume', 'stop']);
      expect(find.byKey(const ValueKey('tts-mini-player')), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('idle/completed/error 隐藏，preparing 显示且按钮禁用', (tester) async {
      for (final state in ['idle', 'completed', 'error']) {
        await pumpMini(tester, state: state);
        expect(
          find.byKey(const ValueKey('tts-mini-player')),
          findsNothing,
          reason: state,
        );
      }
      await pumpMini(tester, state: 'preparing');
      expect(find.byKey(const ValueKey('tts-mini-player')), findsOneWidget);
      expect(find.byType(MoliSpinner), findsOneWidget);
      final toggle = tester.widget<IconButton>(
        find.byKey(const ValueKey('tts-mini-player-toggle')),
      );
      expect(toggle.onPressed, isNull);
    });

    testWidgets('点主体回调 onOpen 且不移位', (tester) async {
      var opened = 0;
      await pumpMini(tester, onOpen: () => opened++);
      final before = tester
          .widget<AnimatedPositioned>(find.byType(AnimatedPositioned))
          .left;
      await tester.tap(find.byKey(const ValueKey('tts-mini-player')));
      await tester.pump();
      expect(opened, 1);
      final after = tester
          .widget<AnimatedPositioned>(find.byType(AnimatedPositioned))
          .left;
      expect(after, before);
      expect(await repo.getSetting(ttsMiniPlayerPosKey), isNull);
    });

    testWidgets('拖动松手吸附左边缘并持久化，按钮区拖动不移位', (tester) async {
      await pumpMini(tester);
      // 先在暂停按钮上拖：不触发拖动，位置不变、无持久化。
      await tester.drag(
        find.byKey(const ValueKey('tts-mini-player-toggle')),
        const Offset(-200, -200),
      );
      await tester.pump(const Duration(milliseconds: 400));
      expect(await repo.getSetting(ttsMiniPlayerPosKey), isNull);

      // 拖封面到左上：吸附左边缘（left = 18），位置落盘。
      await tester.drag(
        find.byKey(const ValueKey('tts-mini-player')),
        const Offset(-300, -300),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      final positioned = tester.widget<AnimatedPositioned>(
        find.byType(AnimatedPositioned),
      );
      expect(positioned.left, 18);
      final saved = await repo.getSetting(ttsMiniPlayerPosKey);
      expect(saved, startsWith('left:'));
      expect(tester.takeException(), isNull);
    });

    testWidgets('默认位在搜索按钮上方右贴边', (tester) async {
      await pumpMini(tester);
      final positioned = tester.widget<AnimatedPositioned>(
        find.byType(AnimatedPositioned),
      );
      expect(positioned.left, 412 - 18 - 190);
      // 915 高 - 240（搜索按钮顶+12）- 58 条高。
      expect(positioned.top, 915 - 240 - 58);
    });

    testWidgets('恢复持久化的贴边位置', (tester) async {
      await repo.setSetting(ttsMiniPlayerPosKey, 'right:0.5');
      await pumpMini(tester);
      final positioned = tester.widget<AnimatedPositioned>(
        find.byType(AnimatedPositioned),
      );
      // 412 宽 - 18 边距 - 190 紧凑条宽 = 右贴边。
      expect(positioned.left, 412 - 18 - 190);
    });
  });
}
