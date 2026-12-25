// 1.0.29 P0: ①切换翻页方式后点击连续跳页/跳好多页——根因是
// 同一物理点击三路投递（页面 GestureDetector onTapUp + 转场
// 覆盖层 onTapUp + 原始指针 fallback），untracked 路径绕过
// 身份去重；队列信用带提交时陈旧绝对目标，切章落地后逐个
// 动画到旧目标；积压信用不过期。修复：原始指针唯一投递源、
// 队列一页一信用（落地 settled±1）、过期积压只留最新、
// 动画时长按距离、键盘 repeat 不发 intent、切换释放转场层。
// ②边框上下裁字：上下 padding 地板 0.5em→0.8em，几何版本 v4。
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/core/reader_settings.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/reader/pagination.dart';
import 'package:moli_reader/features/reader/reader_screen.dart';
import 'package:moli_reader/import/parsed_book.dart';

void main() {
  test('版本升至 1.1.0+110 且标签/README 同步', () {
    expect(
      File('pubspec.yaml').readAsStringSync(),
      contains('version: 1.1.0+110'),
    );
    expect(MoliAppInfo.versionLabel, '1.1.0');
    expect(File('README.md').readAsStringSync(), contains('当前版本：1.1.0'));
  });

  test('源码结构：单一点击投递源、一页一信用、积压过期、切换释放', () {
    final src = File('lib/features/reader/reader_screen.dart')
        .readAsStringSync();
    // No detector tap delivery anywhere in the reader page or
    // the transition overlay: raw pointer is the only source.
    final pageStart = src.indexOf('class _ReaderPageView');
    final pageEnd = src.indexOf('class _PageContent');
    expect(
      src.substring(pageStart, pageEnd),
      isNot(contains('onTapUp:')),
      reason: '页面 GestureDetector 不得再投递点击',
    );
    expect(src, contains('forward RAW pointers'));
    // Queue credits save the gate absolute target (DS); no
    // relative -999 credit anywhere.
    expect(src, contains('target: intent.target'));
    expect(src, isNot(contains('-999')));
    expect(src, contains('_modeEpoch'));
    expect(src, contains('claimFallbackToken'));
    expect(src, contains('frameTop'));
    // Stale backlog pruning + per-page animation pace.
    expect(src, contains('900'));
    expect(src, contains('baseMs * 2'));
    // Held-key repeat sends no intent.
    expect(src, contains('Key repeat (held key)'));
    // Mode switch releases transition layers.
    expect(src, contains('_chapterSlideController.stop()'));
    // Border geometry cache bumped.
    expect(src, contains('layout-v12'));
    expect(src, contains('pagination_cache_v11'));
  });

  test('边框上下 padding 地板 0.8em，首末行不被框线裁', () {
    final styles = ReaderStyles(
      settings: const ReaderSettings(),
      palette: readingPalettes.first,
      fontFamilies: const {},
    );
    final em = styles.settings.fontSize;
    // Declared tiny padding (0.2em) must be floored vertically.
    const block = ContentBlock.paragraph(
      '贝塔。',
      borderColorArgb: 0xFF2E6DA4,
      boxBorderWidthEm: 0.08,
      boxPaddingTopEm: 0.2,
      boxPaddingBottomEm: 0.2,
    );
    final geo = styles.boxGeometry(block);
    expect(geo.padding.top, greaterThanOrEqualTo(em * 0.8));
    expect(geo.padding.bottom, greaterThanOrEqualTo(em * 0.8));
    expect(styles.boxPaddingTop(block), geo.padding.top);
    expect(styles.boxPaddingBottom(block), geo.padding.bottom);
    // Fragment height includes both pads: text never touches
    // the frame lines.
    final pages = paginateBlocks(
      blocks: const [block],
      styles: styles,
      maxWidth: 340,
      maxHeight: 560,
      chapterTitle: '第一章',
    );
    final frag = pages.first.fragments.firstWhere((f) => f.boxTop);
    expect(frag.boxBottom, isTrue);
    expect(frag.height, greaterThan(geo.padding.top + geo.padding.bottom));
  });

  test('图片盒分页高度含上下 pad，框不压图（验收 B1）', () {
    final styles = ReaderStyles(
      settings: const ReaderSettings(),
      palette: readingPalettes.first,
      fontFamilies: const {},
    );
    const block = ContentBlock.image(
      1,
      backgroundArgb: 0xFFDCE9F5,
      aspectRatio: 2,
    );
    final geo = styles.boxGeometry(block);
    final pages = paginateBlocks(
      blocks: const [block],
      styles: styles,
      maxWidth: 340,
      maxHeight: 560,
      chapterTitle: '第一章',
    );
    final frag = pages.first.fragments.firstWhere((f) => f.isImage);
    expect(frag.boxTop, isTrue);
    expect(frag.boxBottom, isTrue);
    final bare = styles.imageHeightFor(block, 340, 560);
    expect(
      frag.height,
      greaterThanOrEqualTo(bare + geo.padding.vertical - 0.01),
    );
  });

  group('阅读器集成：一次点击一次请求 (1.0.29 P0)', () {
    late AppDatabase db;
    late LibraryRepository repo;
    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      repo = LibraryRepository(db);
    });
    tearDown(() async => db.close());

    Future<void> openReader(
      WidgetTester tester,
      String id, {
      required String format,
      PageTurnMode mode = PageTurnMode.slide,
    }) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.runAsync(() async {
        await repo.setSetting(
          'reader_settings',
          ReaderSettings(pageTurnMode: mode).encode(),
        );
        await repo.insertParsedBook(
          ParsedBook(
            id: id,
            title: '茉莉测试书',
            author: '作者',
            format: format,
            fileName: 'test.$format',
            chapters: [
              for (var c = 0; c < 2; c++)
                ParsedChapter(
                  title: '第${c + 1}章',
                  blocks: [
                    for (var i = 0; i < 60; i++)
                      ContentBlock.paragraph(
                        '标记$c-$i。茉莉在窗边慢慢翻着旧书，纸页间有淡淡的香气，'
                        '窗外的雨声一阵一阵，像谁在远处轻轻敲着门。她把这一页读完，'
                        '又忍不住再读一遍，心里想着明天要去的地方和要见的人。',
                      ),
                  ],
                ),
            ],
          ),
        );
      });
      final book = await repo.getBook(id);
      await tester.pumpWidget(
        MaterialApp(
          theme: MoliTheme.light(),
          home: ReaderScreen(book: book!, repository: repo),
        ),
      );
      await tester.pump();
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.byType(ReaderScreen), findsOneWidget);
    }

    double page(WidgetTester tester) =>
        tester.widget<PageView>(find.byType(PageView)).controller!.page!;

    for (final format in ['txt', 'epub']) {
      testWidgets('$format 单击恰翻一页', (tester) async {
        await openReader(tester, 'single-$format', format: format);
        expect(page(tester), 0);
        await tester.tapAt(const Offset(360, 420));
        await tester.pumpAndSettle(const Duration(milliseconds: 40));
        expect(page(tester), 1, reason: '一次点击一次请求');
        expect(tester.takeException(), isNull);
      });

      testWidgets('$format 快速点击 5 次恰翻 5 页不积压', (tester) async {
        await openReader(tester, 'rapid-$format', format: format);
        for (var i = 0; i < 5; i++) {
          await tester.tapAt(const Offset(360, 420));
          await tester.pump(const Duration(milliseconds: 30));
        }
        await tester.pumpAndSettle(const Duration(milliseconds: 40));
        expect(page(tester), 5, reason: '5 次物理点击 = 5 页，停手不多翻');
        // No backlog keeps playing after settle.
        await tester.pump(const Duration(seconds: 2));
        expect(page(tester), 5);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('切换翻页方式 20 次后单击恰翻一页', (tester) async {
      await openReader(tester, 'switch-20', format: 'epub');
      // Tall viewport so the whole interface panel is built.
      tester.view.physicalSize = const Size(390, 1600);
      await tester.pumpAndSettle(const Duration(milliseconds: 40));
      Future<void> switchMode(String label) async {
        await tester.tapAt(const Offset(195, 800));
        await tester.pumpAndSettle(const Duration(milliseconds: 40));
        await tester.tap(find.text('界面'));
        for (var i = 0; i < 12; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        await tester.pumpAndSettle(const Duration(milliseconds: 40));
        for (final element in find.byType(Scrollable).evaluate()) {
          final state = (element as StatefulElement).state as ScrollableState;
          final position = state.position;
          if (position.axis == Axis.vertical &&
              position.maxScrollExtent > 0 &&
              position.viewportDimension < 1000) {
            position.jumpTo(position.maxScrollExtent);
          }
        }
        await tester.pumpAndSettle(const Duration(milliseconds: 40));
        await tester.tap(find.text(label).last);
        await tester.pumpAndSettle(const Duration(milliseconds: 40));
        await tester.tapAt(const Offset(195, 60));
        await tester.pumpAndSettle(const Duration(milliseconds: 40));
        if (find.byTooltip('界面与排版').evaluate().isNotEmpty) {
          await tester.tapAt(const Offset(195, 800));
          await tester.pumpAndSettle(const Duration(milliseconds: 40));
        }
      }

      const labels = ['覆盖', '滚动', '仿真', '无动画', '滑动'];
      for (var i = 0; i < 20; i++) {
        await switchMode(labels[i % labels.length]);
      }
      final before = page(tester);
      await tester.tapAt(const Offset(360, 800));
      await tester.pumpAndSettle(const Duration(milliseconds: 40));
      expect(page(tester), before + 1, reason: '切换 20 次后首击恰一页');
      await tester.pump(const Duration(seconds: 2));
      expect(page(tester), before + 1, reason: '无积压续翻');
      expect(tester.takeException(), isNull);
    });
  });
}
