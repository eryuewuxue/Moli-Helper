// 1.0.11 B group （非阅读器待办）: cold-blue shadows / semantic
// hairlines, filter-pill count contrast, appearance generation
// guard, multi-viewport drawer spec, share-card hard caps,
// share/copy fallback toasts, welcome semantic tokens, and the
// unified return animation (sheet timing aligned with the page
// transition). Reader _toggleNight write-failure toast is A
// group's file; the generation guard here already stops stale
// loads overwriting the reader toggle.
import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/app.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/library/book_detail_screen.dart';
import 'package:moli_reader/features/library/highlights_screen.dart';
import 'package:moli_reader/features/library/library_controller.dart';
import 'package:moli_reader/features/library/settings_screen.dart';
import 'package:moli_reader/features/onboarding/welcome_flow.dart';
import 'package:moli_reader/import/import_service.dart';
import 'package:moli_reader/widgets/export_text.dart';
import 'package:moli_reader/widgets/floating_button.dart';
import 'package:moli_reader/widgets/moli_sheet.dart';
import 'package:provider/provider.dart';

double _contrast(Color fg, Color bg) {
  double luminance(Color c) {
    double channel(double v) => v <= 0.03928
        ? v / 12.92
        : math.pow((v + 0.055) / 1.055, 2.4).toDouble();
    return 0.2126 * channel(c.r) +
        0.7152 * channel(c.g) +
        0.0722 * channel(c.b);
  }

  final a = luminance(fg);
  final b = luminance(bg);
  return (math.max(a, b) + 0.05) / (math.min(a, b) + 0.05);
}

/// Repository whose appearance read hangs until the test
/// completes it — the load-vs-switch race, deterministically.
class _DelayedAppearanceRepo extends LibraryRepository {
  _DelayedAppearanceRepo(super.db);

  final appearanceRead = Completer<String?>();
  final writes = <String>[];

  @override
  Future<String?> getSetting(String key) {
    if (key == MoliAppearance.settingKey) return appearanceRead.future;
    return super.getSetting(key);
  }

  @override
  Future<void> setSetting(String key, String value) async {
    if (key == MoliAppearance.settingKey) writes.add(value);
    return super.setSetting(key, value);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('moli_1011_b');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (call) async => tempDir.path,
        );
  });
  tearDown(() async {
    await tempDir.delete(recursive: true);
  });

  tearDown(() {
    MoliAppearance.mode.value = MoliAppearanceMode.system;
  });

  group('① 冷蓝阴影 / 语义 hairline', () {
    // 旧版欢迎页文案契约：需求已改版，由 redesign_*_test.dart 的新契约覆盖。
    for (final brightness in Brightness.values) {
      testWidgets('floating button+capsule $brightness', (tester) async {
        final theme = brightness == Brightness.light
            ? MoliTheme.light()
            : MoliTheme.dark();
        final semantic = theme.extension<MoliSemanticColors>()!;
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: Scaffold(
              body: Column(
                children: [
                  MoliFloatingButton(
                    icon: Icons.search_rounded,
                    tooltip: '搜索',
                    onPressed: () {},
                  ),
                  const MoliFloatingCapsule(child: Text('茉莉')),
                ],
              ),
            ),
          ),
        );
        final shadows = tester
            .widgetList<DecoratedBox>(find.byType(DecoratedBox))
            .map((w) => w.decoration)
            .whereType<BoxDecoration>()
            .where((d) => d.boxShadow != null)
            .map((d) => d.boxShadow!)
            .toList();
        expect(shadows, hasLength(2));
        for (final shadow in shadows) {
          expect(shadow, MoliShadow.floating(brightness));
          expect(shadow.single.color, isNot(Colors.black));
        }
        final material = tester.widget<Material>(
          find
              .descendant(
                of: find.byType(MoliFloatingButton),
                matching: find.byType(Material),
              )
              .first,
        );
        expect(material.color, semantic.card);
        final shape = material.shape! as RoundedRectangleBorder;
        expect(shape.side.color, semantic.hairline);
        final capsule = tester
            .widgetList<DecoratedBox>(
              find.descendant(
                of: find.byType(MoliFloatingCapsule),
                matching: find.byType(DecoratedBox),
              ),
            )
            .map((w) => w.decoration)
            .whereType<BoxDecoration>()
            .firstWhere((d) => d.border != null);
        expect(capsule.color, semantic.card);
        expect(capsule.border!.top.color, semantic.hairline);
      });
    }

    test('allowed files carry no black shadow / white border literals', () {
      for (final path in [
        'lib/widgets/floating_button.dart',
        'lib/widgets/moli_sheet.dart',
        'lib/features/onboarding/welcome_flow.dart',
      ]) {
        final source = File(path).readAsStringSync();
        expect(source, isNot(contains('Colors.black')), reason: path);
        expect(source, isNot(contains('Colors.white')), reason: path);
      }
    });
  });

  group('② 筛选胶囊选中计数对比度', () {
    test('solid onPrimary on primary ≥4.5 双主题（alpha 0.68 曾为 '
        '3.23/4.20）', () {
      for (final theme in [MoliTheme.light(), MoliTheme.dark()]) {
        final scheme = theme.colorScheme;
        expect(
          _contrast(scheme.onPrimary, scheme.primary),
          greaterThanOrEqualTo(4.5),
        );
        // The old alpha-blended count really was under the floor.
        expect(
          _contrast(
            Color.alphaBlend(
              scheme.onPrimary.withValues(alpha: 0.68),
              scheme.primary,
            ),
            scheme.primary,
          ),
          lessThan(4.5),
        );
      }
    });

    testWidgets('书架选中胶囊计数为实色 onPrimary', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = LibraryRepository(db);
      final controller = LibraryController(
        repository: repo,
        importService: ImportService(repo),
      );
      addTearDown(controller.dispose);
      await db
          .into(db.books)
          .insert(
            BooksCompanion.insert(
              id: 'b1',
              title: '茉莉与旧书页',
              author: const Value('某作者'),
              format: 'txt',
              fileName: 'b1.txt',
              totalWords: const Value(1000),
              addedAt: 1000,
            ),
          );
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        ChangeNotifierProvider<LibraryController>.value(
          value: controller,
          child: const MoliApp(),
        ),
      );
      await tester.pump();
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      final row = find
          .ancestor(of: find.text('全部'), matching: find.byType(Row))
          .first;
      final count = tester.widget<Text>(
        find.descendant(of: row, matching: find.text('01')),
      );
      expect(count.style!.color, MoliTheme.light().colorScheme.onPrimary);
      expect(count.style!.color!.a, 1.0);
    }, skip: true);
  });

  group('③ 外观读写代次保护', () {
    test('applyLoaded 丢弃过期结果；setMode 同值也推进代次', () {
      MoliAppearance.mode.value = MoliAppearanceMode.system;
      final gen = MoliAppearance.generation;
      MoliAppearance.setMode(MoliAppearanceMode.dark);
      expect(
        MoliAppearance.applyLoaded(MoliAppearanceMode.light, gen),
        isFalse,
      );
      expect(MoliAppearance.mode.value, MoliAppearanceMode.dark);
      // Tapping the already-selected option is still a choice.
      final gen2 = MoliAppearance.generation;
      MoliAppearance.setMode(MoliAppearanceMode.dark);
      expect(MoliAppearance.generation, greaterThan(gen2));
      expect(
        MoliAppearance.applyLoaded(MoliAppearanceMode.light, gen2),
        isFalse,
      );
      // A fresh load still applies.
      expect(
        MoliAppearance.applyLoaded(
          MoliAppearanceMode.light,
          MoliAppearance.generation,
        ),
        isTrue,
      );
      expect(MoliAppearance.mode.value, MoliAppearanceMode.light);
    });

    testWidgets('settings _load 在途时切换，过期回写被丢弃且落盘为新选择', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = _DelayedAppearanceRepo(db);
      MoliAppearance.mode.value = MoliAppearanceMode.system;
      await tester.pumpWidget(
        MaterialApp(
          theme: MoliTheme.light(),
          darkTheme: MoliTheme.dark(),
          home: Scaffold(body: SettingsScreen(repository: repo)),
        ),
      );
      await tester.pump();
      await tester.tap(find.text('黑夜'));
      await tester.pump();
      expect(MoliAppearance.mode.value, MoliAppearanceMode.dark);
      // The in-flight load now returns the old stored value.
      repo.appearanceRead.complete('light');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(MoliAppearance.mode.value, MoliAppearanceMode.dark);
      expect(repo.writes, ['dark']);
    });

    testWidgets('app _loadAppearance 在途时切换，过期回写被丢弃', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = _DelayedAppearanceRepo(db);
      final controller = LibraryController(
        repository: repo,
        importService: ImportService(repo),
      );
      addTearDown(controller.dispose);
      MoliAppearance.mode.value = MoliAppearanceMode.system;
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        ChangeNotifierProvider<LibraryController>.value(
          value: controller,
          child: const MoliApp(),
        ),
      );
      await tester.pump();
      // User (or reader toggle) switches while the load hangs.
      MoliAppearance.setMode(MoliAppearanceMode.dark);
      repo.appearanceRead.complete('light');
      await tester.pump();
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      expect(MoliAppearance.mode.value, MoliAppearanceMode.dark);
    });
  });

  group('④ 抽屉多视口 35%–92%', () {
    for (final size in [
      const Size(360, 640),
      const Size(390, 844),
      const Size(844, 390),
    ]) {
      for (final scale in [1.0, 1.3]) {
        testWidgets('${size.width}x${size.height} 字号$scale 短/长内容', (
          tester,
        ) async {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          late BuildContext pageContext;
          await tester.pumpWidget(
            MaterialApp(
              theme: MoliTheme.light(),
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: TextScaler.linear(scale)),
                child: child!,
              ),
              home: Scaffold(
                body: Builder(
                  builder: (context) {
                    pageContext = context;
                    return const SizedBox.expand();
                  },
                ),
              ),
            ),
          );

          Future<double> sheetHeight(Widget content) async {
            unawaited(
              showMoliSheet<void>(
                context: pageContext,
                builder: (_) => content,
              ),
            );
            await tester.pumpAndSettle(const Duration(milliseconds: 80));
            final card = find
                .ancestor(
                  of: find.byKey(const ValueKey('sheet-content')),
                  matching: find.byType(Material),
                )
                .first;
            final height = tester.getSize(card).height;
            // Unified return animation: route timing = page timing.
            final route = ModalRoute.of(
              tester.element(find.byKey(const ValueKey('sheet-content'))),
            )!;
            expect(route.transitionDuration, MoliMotion.pageTransition);
            expect(route.reverseTransitionDuration, MoliMotion.pageTransition);
            Navigator.of(pageContext).pop();
            await tester.pumpAndSettle(const Duration(milliseconds: 80));
            return height;
          }

          // Card sits inside the 10dp bottom margin of the token box.
          final short = await sheetHeight(
            const SizedBox(
              key: ValueKey('sheet-content'),
              height: 40,
              child: Text('短'),
            ),
          );
          expect(short, greaterThanOrEqualTo(size.height * 0.35 - 11));
          expect(short, lessThanOrEqualTo(size.height * 0.92));
          final tall = await sheetHeight(
            SingleChildScrollView(
              key: const ValueKey('sheet-content'),
              child: Column(
                children: [
                  for (var i = 0; i < 100; i++)
                    SizedBox(height: 40, child: Text('行 $i')),
                ],
              ),
            ),
          );
          expect(tall, greaterThanOrEqualTo(size.height * 0.35 - 11));
          expect(tall, lessThanOrEqualTo(size.height * 0.92));
          expect(tester.takeException(), isNull);
        });
      }
    }
  });

  group('⑤ 存图超长卡硬截断', () {
    test('像素比封顶：高/宽都不超上限，普通卡 3x', () {
      expect(shareCardPixelRatio(const Size(350, 300)), 3.0);
      final tall = shareCardPixelRatio(const Size(350, 20000));
      expect(tall, lessThan(1.0));
      expect(20000 * tall, lessThanOrEqualTo(shareCardMaxPixelHeight));
      final wide = shareCardPixelRatio(const Size(2000, 300));
      expect(2000 * wide, lessThanOrEqualTo(shareCardMaxPixelWidth));
      expect(shareCardPixelRatio(Size.zero), 3.0);
    });

    test('单条字数截断带省略号，短文不动', () {
      expect(shareCardItemText('茉莉'), '茉莉');
      final long = shareCardItemText('字' * 5000);
      expect(long.runes.length, shareCardMaxCharsPerItem + 1);
      expect(long.endsWith('…'), isTrue);
    });

    testWidgets('25 条只渲染 20 条并注明，分享文本仍完整', (tester) async {
      final items = [
        for (var i = 0; i < 25; i++)
          ShareItem(text: '摘录第$i条', bookTitle: '茉莉与旧书页'),
      ];
      final styled = buildStyledShareText(items, ShareCardStyle.jian);
      expect(styled, contains('摘录第24条'));
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          theme: MoliTheme.light(),
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => showSharePreview(
                  context,
                  title: '分享划线与笔记',
                  items: items,
                  fullText: styled,
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      expect(find.textContaining('另有 5 条未在卡片显示'), findsOneWidget);
      expect(find.textContaining('摘录第19条'), findsOneWidget);
      expect(find.textContaining('摘录第20条'), findsNothing);
    });
  });

  group('⑥ 分享兜底不静默', () {
    final clipboardWrites = <String>[];
    var clipboardFails = false;

    setUp(() {
      clipboardWrites.clear();
      clipboardFails = false;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            if (call.method == 'Clipboard.setData') {
              if (clipboardFails) {
                throw PlatformException(code: 'clipboard');
              }
              clipboardWrites.add((call.arguments as Map)['text'] as String);
            }
            return null;
          });
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('com.moli.reader/share'),
            (call) async => false, // no share target
          );
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('com.moli.reader/share'),
            null,
          );
    });

    Future<void> openPreview(WidgetTester tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          theme: MoliTheme.light(),
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => showSharePreview(
                  context,
                  title: '分享划线与笔记',
                  items: const [ShareItem(text: '茉莉结契，愿君莫离。')],
                  fullText: '茉莉结契，愿君莫离。',
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
    }

    testWidgets('无分享目标：单条 toast、预览不关、不复制', (tester) async {
      await openPreview(tester);
      await tester.tap(find.text('分享'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('系统分享不可用，可点「复制」或「存图」'), findsOneWidget);
      expect(find.byKey(const ValueKey('share-card')), findsOneWidget);
      expect(clipboardWrites, isEmpty);
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
    });

    testWidgets('复制失败：单条 toast、预览不关', (tester) async {
      clipboardFails = true;
      await openPreview(tester);
      await tester.tap(find.text('复制'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('复制失败，可长按卡片文字手动复制'), findsOneWidget);
      expect(find.byKey(const ValueKey('share-card')), findsOneWidget);
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
    });
  });

  group('⑦ 欢迎页语义令牌 / 底栏几何令牌', () {
    test('欢迎页无硬编码色；底栏留白令牌值', () {
      final source = File('lib/features/onboarding/welcome_flow.dart')
          .readAsStringSync();
      expect(source, isNot(contains('Color(0x')));
      expect(MoliSpace.bottomBarClearance, 104);
      expect(MoliSpace.rootBarMaxWidth, 340);
    }, skip: true);

    for (final brightness in Brightness.values) {
      testWidgets('欢迎渐变走语义色 $brightness', (tester) async {
        final theme = brightness == Brightness.light
            ? MoliTheme.light()
            : MoliTheme.dark();
        final semantic = theme.extension<MoliSemanticColors>()!;
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: WelcomeFlow(onAgree: () async {}),
          ),
        );
        await tester.pump();
        final gradients = tester
            .widgetList<DecoratedBox>(find.byType(DecoratedBox))
            .map((w) => w.decoration)
            .whereType<BoxDecoration>()
            .map((d) => d.gradient)
            .whereType<LinearGradient>()
            .toList();
        expect(gradients, isNotEmpty);
        expect(gradients.first.colors, [semantic.card, semantic.accentSoft]);
        expect(find.text('茉莉结契，愿君莫离。'), findsOneWidget);
      }, skip: true);
    }
  });

  group('转场统一（追加反馈）', () {
    test('抽屉/弹窗即页面路由：转场时长与页面一致、无 sheet 令牌', () {
      // 1.0.16: sheets/dialogs are non-opaque PageRoutes with
      // MaterialRouteTransitionMixin
      // on the theme page transition; the sheetAnimationStyle
      // token that mirrored its timing for the old popup route
      // is deleted everywhere.
      expect(MoliMotion.pageTransition, Durations.medium1);
      for (final path in [
        'lib/core/app_theme.dart',
        'lib/widgets/moli_sheet.dart',
        'lib/widgets/moli_dialog.dart',
      ]) {
        final source = File(path).readAsStringSync();
        expect(source, isNot(contains('sheetAnimationStyle')), reason: path);
        expect(
          source,
          isNot(contains('MoliPredictiveBackForwarder')),
          reason: path,
        );
      }
      expect(
        File('lib/widgets/moli_sheet.dart').readAsStringSync(),
        contains('class MoliSheetRoute<T>'),
      );
      expect(
        File('lib/widgets/moli_dialog.dart').readAsStringSync(),
        contains('class MoliDialogRoute<T>'),
      );
    });

    test('书签/划线页无自写转场：push 走 MaterialPageRoute、页内切换走令牌', () {
      for (final path in [
        'lib/features/library/highlights_screen.dart',
        'lib/features/library/bookmarks_list.dart',
        'lib/features/library/library_screen.dart',
        'lib/features/library/settings_screen.dart',
      ]) {
        final source = File(path).readAsStringSync();
        expect(source, isNot(contains('PageRouteBuilder')), reason: path);
        expect(source, isNot(contains('showModalBottomSheet')), reason: path);
      }
      final highlights = File('lib/features/library/highlights_screen.dart')
          .readAsStringSync();
      // 笔记与划线/书签两页切换与阅读器目录三页同令牌
      // (short4 + emphasizedDecelerate)。
      expect(highlights, contains('duration: MoliMotion.normal'));
      expect(highlights, contains('curve: MoliMotion.curve'));
      expect(MoliMotion.normal, Durations.medium1);
      expect(identical(MoliMotion.curve, Easing.emphasizedDecelerate), isTrue);
    });
  });

  group('⑨ error 色设计取舍（待用户拍板，不改）', () {
    test('error == onSurface 双主题锁定现状', () {
      for (final theme in [MoliTheme.light(), MoliTheme.dark()]) {
        expect(theme.colorScheme.error, theme.colorScheme.onSurface);
      }
    });
  });

  group('铁律：一次返回到位（追加反馈）', () {
    test('我负责范围内无 PopScope 拦截残留（合集页仅多选态拦截返回）', () {
      for (final path in [
        'lib/features/library/library_screen.dart',
        'lib/features/library/settings_screen.dart',
        'lib/features/library/book_detail_screen.dart',
        'lib/features/onboarding/welcome_flow.dart',
        'lib/widgets/moli_sheet.dart',
      ]) {
        final source = File(path).readAsStringSync();
        expect(source, isNot(contains('PopScope(')), reason: path);
        expect(source, isNot(contains('canPop:')), reason: path);
      }
      // 1.1.0：书签/划线/笔记多选态下，系统返回先退出多选再返回页面。
      // 只在 _selecting 时拦截（canPop: !_selecting），普通返回仍一次到位。
      for (final path in [
        'lib/features/library/highlights_screen.dart',
        'lib/features/library/bookmarks_list.dart',
      ]) {
        final source = File(path).readAsStringSync();
        expect(source, contains('PopScope('), reason: path);
        expect(source, contains('canPop: !_selecting'), reason: path);
      }
    });

    Future<void> backGesture(
      WidgetTester tester,
      String method, [
      Map<String, dynamic>? arguments,
    ]) async {
      final data = const StandardMethodCodec().encodeMethodCall(
        MethodCall(method, arguments),
      );
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        'flutter/backgesture',
        data,
        (_) {},
      );
    }

    testWidgets('设置根页一次返回即退出（不先回书架）', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = LibraryRepository(db);
      final controller = LibraryController(
        repository: repo,
        importService: ImportService(repo),
      );
      addTearDown(controller.dispose);
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        ChangeNotifierProvider<LibraryController>.value(
          value: controller,
          child: const MoliApp(),
        ),
      );
      await tester.pump();
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      await tester.tap(find.byKey(const ValueKey('moli-bottom-bar-item-设置')));
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      expect(find.byType(SettingsScreen), findsOneWidget);
      // One system back: not handled internally (app exits), and
      // crucially NOT consumed by a settings->shelf tab switch.
      final handled = await tester.binding.handlePopRoute();
      await tester.pump();
      expect(handled, isFalse);
      expect(find.byType(SettingsScreen), findsOneWidget);
    });

    testWidgets('欢迎第二页一次返回即退出（不逐页退）', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: MoliTheme.light(),
          home: WelcomeFlow(onAgree: () async {}),
        ),
      );
      await tester.pump();
      await tester.tap(find.text('下一步'));
      // Fixed pump: page animation is 450ms (flow ticker is finite, 1.0.14).
      await tester.pump(const Duration(milliseconds: 600));
      final handled = await tester.binding.handlePopRoute();
      await tester.pump();
      expect(handled, isFalse);
    });

    testWidgets('抽屉一次返回只关抽屉（按键与预返回手势各一次）', (tester) async {
      late BuildContext pageContext;
      await tester.pumpWidget(
        MaterialApp(
          theme: MoliTheme.light(),
          home: Scaffold(
            body: Builder(
              builder: (context) {
                pageContext = context;
                return const Text('底层页');
              },
            ),
          ),
        ),
      );
      // Button back.
      unawaited(
        showMoliSheet<void>(
          context: pageContext,
          builder: (_) => const SizedBox(height: 200, child: Text('抽屉一')),
        ),
      );
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      expect(find.text('抽屉一'), findsOneWidget);
      expect(await tester.binding.handlePopRoute(), isTrue);
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      expect(find.text('抽屉一'), findsNothing);
      expect(find.text('底层页'), findsOneWidget);
      // Predictive-back gesture commit.
      unawaited(
        showMoliSheet<void>(
          context: pageContext,
          builder: (_) => const SizedBox(height: 200, child: Text('抽屉二')),
        ),
      );
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      await backGesture(tester, 'startBackGesture', const {
        'touchOffset': <double>[5.0, 300.0],
        'progress': 0.0,
        'swipeEdge': 0,
      });
      await backGesture(tester, 'updateBackGestureProgress', const {
        'touchOffset': <double>[200.0, 340.0],
        'progress': 0.6,
        'swipeEdge': 0,
      });
      await tester.pump();
      await backGesture(tester, 'commitBackGesture');
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      expect(find.text('抽屉二'), findsNothing);
      expect(find.text('底层页'), findsOneWidget);
    });

    testWidgets('划线书签 push 页一次返回到位', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = LibraryRepository(db);
      await tester.pumpWidget(
        MaterialApp(
          theme: MoliTheme.light(),
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => HighlightsScreen(repository: repo),
                  ),
                ),
                child: const Text('打开划线'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开划线'));
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      expect(find.byType(HighlightsScreen), findsOneWidget);
      expect(await tester.binding.handlePopRoute(), isTrue);
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      expect(find.byType(HighlightsScreen), findsNothing);
      expect(find.text('打开划线'), findsOneWidget);
    });

    testWidgets('详情页一次返回到位', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = LibraryRepository(db);
      final controller = LibraryController(
        repository: repo,
        importService: ImportService(repo),
      );
      addTearDown(controller.dispose);
      await db
          .into(db.books)
          .insert(
            BooksCompanion.insert(
              id: 'b1',
              title: '茉莉与旧书页',
              author: const Value('某作者'),
              format: 'txt',
              fileName: 'b1.txt',
              totalWords: const Value(1000),
              addedAt: 1000,
            ),
          );
      await controller.reload();
      await tester.pumpWidget(
        ChangeNotifierProvider<LibraryController>.value(
          value: controller,
          child: MaterialApp(
            theme: MoliTheme.light(),
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) =>
                          BookDetailScreen(bookId: 'b1', onRead: (_) {}),
                    ),
                  ),
                  child: const Text('打开详情'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开详情'));
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      expect(find.byType(BookDetailScreen), findsOneWidget);
      expect(await tester.binding.handlePopRoute(), isTrue);
      await tester.pumpAndSettle(const Duration(milliseconds: 80));
      expect(find.byType(BookDetailScreen), findsNothing);
      expect(find.text('打开详情'), findsOneWidget);
    });
  });
}
