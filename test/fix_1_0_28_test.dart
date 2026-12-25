// 1.0.28 豆包治本：①连翻单一入口 intent/绝对目标幂等/gen
// 代次/settle 改页；②边框一 run 一盒整 rect/几何单一真相源/
// 四边 CSS padding/无 ClipRRect 套字/缓存键全几何输入。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/core/reader_settings.dart';
import 'package:moli_reader/features/reader/page_turn_intent.dart';
import 'package:moli_reader/features/reader/pagination.dart';

ReaderStyles _styles() => ReaderStyles(
  settings: const ReaderSettings(),
  palette: readingPalettes.first,
  fontFamilies: const {},
);

void main() {
  test('版本升至 1.1.0+110 且标签/README 同步', () {
    expect(
      File('pubspec.yaml').readAsStringSync(),
      contains('version: 1.1.0+110'),
    );
    expect(MoliAppInfo.versionLabel, '1.1.0');
    expect(File('README.md').readAsStringSync(), contains('当前版本：1.1.0'));
  });

  group('单一入口 intent 绝对目标幂等', () {
    test('同 intent 重复投递只接受一次，目标绝对不变', () {
      final gate = PageTurnIntentGate();
      final first = gate.submit(
        intentId: 1,
        direction: 1,
        settledPage: 5,
        pendingTarget: null,
        totalPages: 20,
      );
      expect(first.accepted, isTrue);
      expect(first.target, 6);
      // Duplicate delivery while animation pending at 6: old
      // relative retarget would aim at 7 (连翻两页).
      final dup = gate.submit(
        intentId: 1,
        direction: 1,
        settledPage: 5,
        pendingTarget: 6,
        totalPages: 20,
      );
      expect(dup.accepted, isFalse);
      expect(dup.target, 6);
    });

    test('连击新 intent 逐个绝对递增，反向同理', () {
      final gate = PageTurnIntentGate();
      var pending = gate
          .submit(
            intentId: 1,
            direction: 1,
            settledPage: 5,
            pendingTarget: null,
            totalPages: 20,
          )
          .target;
      for (var id = 2; id <= 4; id++) {
        pending = gate
            .submit(
              intentId: id,
              direction: 1,
              settledPage: 5,
              pendingTarget: pending,
              totalPages: 20,
            )
            .target;
      }
      expect(pending, 9);
      final back = gate.submit(
        intentId: 5,
        direction: -1,
        settledPage: 5,
        pendingTarget: pending,
        totalPages: 20,
      );
      expect(back.target, 8);
    });

    test('gen 代次：bump 后旧续体过期，desired 清空', () {
      final gate = PageTurnIntentGate();
      gate.submit(
        intentId: 1,
        direction: 1,
        settledPage: 0,
        pendingTarget: null,
        totalPages: 10,
      );
      final gen = gate.generation;
      gate.bumpGeneration();
      expect(gate.isCurrent(gen), isFalse);
      expect(gate.desiredTarget, isNull);
    });

    test('settle/bump 后同 intent 不复活', () {
      final gate = PageTurnIntentGate();
      gate.submit(
        intentId: 7,
        direction: 1,
        settledPage: 5,
        pendingTarget: null,
        totalPages: 20,
      );
      gate.settled(6);
      expect(
        gate
            .submit(
              intentId: 7,
              direction: 1,
              settledPage: 6,
              pendingTarget: null,
              totalPages: 20,
            )
            .accepted,
        isFalse,
      );
      gate.bumpGeneration();
      expect(
        gate
            .submit(
              intentId: 7,
              direction: 1,
              settledPage: 6,
              pendingTarget: null,
              totalPages: 20,
            )
            .accepted,
        isFalse,
      );
    });

    test('跨章 crossing 标记', () {
      final gate = PageTurnIntentGate();
      final r = gate.submit(
        intentId: 1,
        direction: 1,
        settledPage: 9,
        pendingTarget: null,
        totalPages: 10,
      );
      expect(r.crossing, isTrue);
      expect(r.target, 10);
    });
  });

  group('边框几何单一真相源', () {
    test('四边 CSS padding 各自生效', () {
      const block = ContentBlock.paragraph(
        '尾巴、斯斯',
        borderColorArgb: 0xFF2E6DA4,
        boxBorderWidthEm: 0.1,
        boxPaddingTopEm: 1.0,
        boxPaddingRightEm: 0.6,
        boxPaddingBottomEm: 1.4,
        boxPaddingLeftEm: 0.8,
      );
      final styles = _styles();
      final em = styles.settings.fontSize;
      final geo = styles.boxGeometry(block);
      final border = geo.borderWidth;
      expect(geo.padding.top, closeTo(em * 1.0 + border, 0.01));
      expect(geo.padding.bottom, closeTo(em * 1.4 + border, 0.01));
      expect(geo.padding.left, closeTo(em * 0.8 + border, 0.01));
      expect(geo.padding.right, closeTo(em * 0.6 + border, 0.01));
      expect(styles.boxPaddingTop(block), geo.padding.top);
      expect(styles.boxPaddingBottom(block), geo.padding.bottom);
      // Content width reserves exact left+right.
      expect(
        styles.contentWidthFor(block, 360),
        closeTo(360 - geo.padding.horizontal, 0.01),
      );
    });

    test('四边 padding JSON 往返', () {
      const block = ContentBlock.paragraph(
        'x',
        boxPaddingTopEm: 1,
        boxPaddingRightEm: 2,
        boxPaddingBottomEm: 3,
        boxPaddingLeftEm: 4,
      );
      final back = ContentBlock.fromJson(block.toJson());
      expect(back.boxPaddingTopEm, 1);
      expect(back.boxPaddingRightEm, 2);
      expect(back.boxPaddingBottomEm, 3);
      expect(back.boxPaddingLeftEm, 4);
    });

    test('标题块高度含行盒 advance', () {
      final styles = _styles();
      final h = styles.chapterTitleHeight('这游戏也太真实了', 360);
      final advance =
          styles.chapterTitleStyle.fontSize! * styles.chapterTitleStyle.height!;
      expect(
        h,
        greaterThanOrEqualTo(
          styles.settings.effectiveTitleMarginTop +
              advance +
              styles.settings.effectiveTitleMarginBottom -
              0.01,
        ),
      );
    });

    test('源码结构：无逐片段边框/虚线补/ClipRRect 套字', () {
      final src = File('lib/features/reader/reader_screen.dart')
          .readAsStringSync();
      // Whole-run rect overlay exists.
      expect(src, contains('boxRunPainters'));
      // _BoxGap paints background only.
      final gapStart = src.indexOf('class _BoxGap');
      final gapEnd = src.indexOf('class _BoxBorderPainter');
      expect(src.substring(gapStart, gapEnd), isNot(contains('Border(')));
      expect(
        src.substring(gapStart, gapEnd),
        isNot(contains('_BoxBorderPainter')),
      );
      // Only artwork ClipRRect remains.
      expect('ClipRRect('.allMatches(src).length, 1);
      // onPageChanged syncs only; settle applies.
      expect(src, contains('_applyObservedPageOnSettle'));
      expect(src, contains('_submitTurnIntent'));
      expect(src, isNot(contains('_turnPage(')));
      // Cache key: geometry version + fingerprint.
      expect(src, contains('layout-v12'));
      expect(src, contains('pagination_cache_v11'));
      expect(src, contains('_blocksGeometryFingerprint'));
    });
  });
}
