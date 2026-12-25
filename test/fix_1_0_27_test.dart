// 1.0.27: ①切换翻页方式后第一次点击连翻两页——三路投递
// （页面探测器+转场覆盖层探测器+原始指针兜底）第二路探测器
// 被当未跟踪放行；②EPUB 边框断续/贴字/裁字——padding 未扣
// 边框宽、盒身份被背景/样式拆段、旧分页缓存跨版本复用。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/core/reader_settings.dart';
import 'package:moli_reader/features/reader/pagination.dart';
import 'package:moli_reader/features/reader/reader_screen.dart';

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

  group('点按三路投递只处理一次 (1.0.27)', () {
    const pos = Offset(360, 700);

    test('页面探测器+覆盖层探测器+兜底同击只放行一次', () {
      final dedup = ReaderTapDedup();
      dedup.pointerDown(7, const Duration(milliseconds: 1000), pos);
      expect(
        dedup.claimDetector(pos, stamp: const Duration(milliseconds: 1100)),
        isTrue,
      );
      final identity = dedup.pointerUp(
        7,
        pos,
        stamp: const Duration(milliseconds: 1100),
      )!;
      // Second detector copy (transition overlay) same frame.
      expect(
        dedup.claimDetector(pos, stamp: const Duration(milliseconds: 1116)),
        isFalse,
      );
      expect(dedup.claimFallback(identity), isFalse);
    });

    test('兜底先到、两路探测器后到都挡', () {
      final dedup = ReaderTapDedup();
      dedup.pointerDown(7, const Duration(milliseconds: 1000), pos);
      final identity = dedup.pointerUp(
        7,
        pos,
        stamp: const Duration(milliseconds: 1100),
      )!;
      expect(dedup.claimFallback(identity), isTrue);
      expect(
        dedup.claimDetector(pos, stamp: const Duration(milliseconds: 1116)),
        isFalse,
      );
      expect(
        dedup.claimDetector(pos, stamp: const Duration(milliseconds: 1132)),
        isFalse,
      );
    });

    test('连击/反向连击不误吃：新按下身份各放行一次', () {
      final dedup = ReaderTapDedup();
      const left = Offset(30, 700);
      for (var i = 0; i < 4; i++) {
        final at = i.isEven ? pos : left;
        final t = 1000 + i * 150;
        dedup.pointerDown(7, Duration(milliseconds: t), at);
        expect(
          dedup.claimDetector(at, stamp: Duration(milliseconds: t + 60)),
          isTrue,
          reason: 'tap $i',
        );
        final identity = dedup.pointerUp(
          7,
          at,
          stamp: Duration(milliseconds: t + 60),
        )!;
        expect(dedup.claimFallback(identity), isFalse, reason: 'dup $i');
      }
    });

    test('第二指按下不覆盖第一指身份', () {
      final dedup = ReaderTapDedup();
      dedup.pointerDown(7, const Duration(milliseconds: 1000), pos);
      dedup.pointerDown(
        8,
        const Duration(milliseconds: 1010),
        const Offset(30, 700),
      );
      final first = dedup.pointerUp(
        7,
        pos,
        stamp: const Duration(milliseconds: 1100),
      );
      expect(first, isNotNull);
      expect(dedup.claimFallback(first!), isTrue);
      expect(
        dedup.claimDetector(pos, stamp: const Duration(milliseconds: 1116)),
        isFalse,
      );
    });

    test('未跟踪同位置同帧两路探测器只放行一次，间隔后放行', () {
      final dedup = ReaderTapDedup();
      expect(
        dedup.claimDetector(pos, stamp: const Duration(milliseconds: 1000)),
        isTrue,
      );
      expect(
        dedup.claimDetector(pos, stamp: const Duration(milliseconds: 1016)),
        isFalse,
      );
      expect(
        dedup.claimDetector(pos, stamp: const Duration(milliseconds: 1200)),
        isTrue,
      );
    });

    test('cancel 的第二指不留僵尸身份双处理', () {
      final dedup = ReaderTapDedup();
      dedup.pointerDown(8, const Duration(milliseconds: 900), pos);
      dedup.pointerCancel(8);
      dedup.pointerDown(7, const Duration(milliseconds: 1000), pos);
      final identity = dedup.pointerUp(
        7,
        pos,
        stamp: const Duration(milliseconds: 1100),
      )!;
      expect(
        dedup.claimDetector(pos, stamp: const Duration(milliseconds: 1116)),
        isTrue,
      );
      expect(dedup.claimFallback(identity), isFalse);
    });

    test('模式切换 reset 后首击正常放行一次', () {
      final dedup = ReaderTapDedup();
      dedup.pointerDown(7, const Duration(milliseconds: 1000), pos);
      dedup.pointerUp(7, pos, stamp: const Duration(milliseconds: 1100));
      dedup.reset();
      dedup.pointerDown(7, const Duration(milliseconds: 2000), pos);
      expect(
        dedup.claimDetector(pos, stamp: const Duration(milliseconds: 2060)),
        isTrue,
      );
      final identity = dedup.pointerUp(
        7,
        pos,
        stamp: const Duration(milliseconds: 2060),
      )!;
      expect(dedup.claimFallback(identity), isFalse);
    });
  });

  group('EPUB 边框整框不贴字不裁字 (1.0.27)', () {
    test('粗边框 padding 含边框宽，文字间隙不被吃掉', () {
      const block = ContentBlock.paragraph(
        '尾巴、斯斯、嗷嗷芝麻糊',
        borderColorArgb: 0xFF2E6DA4,
        boxBorderWidthEm: 0.25,
        boxPaddingEm: 0,
        boxPaddingHorizontalEm: 0,
        boxRadiusEm: 2,
      );
      final styles = _styles();
      final em = styles.settings.fontSize;
      final border = styles.boxBorderWidth(block);
      expect(border, closeTo(4, 0.01));
      // Glyph-to-frame gap = padding - border >= 0.5em both axes.
      expect(
        styles.boxHorizontalPadding(block) - border,
        greaterThanOrEqualTo(em * 0.5 - 0.01),
      );
      expect(
        styles.boxVerticalPadding(block) - border,
        greaterThanOrEqualTo(em * 0.5 - 0.01),
      );
      // Radius clamped so the corner cannot eat the text area.
      expect(styles.boxRadius(block), lessThanOrEqualTo(em));
      // Content width reserves frame + clear gap on both sides.
      expect(
        styles.contentWidthFor(block, 360),
        closeTo(360 - 2 * styles.boxHorizontalPadding(block), 0.01),
      );
    });

    test('盒身份不被背景/样式/预格式拆段', () {
      const a = ContentBlock.heading(
        '团长',
        backgroundArgb: 0xFFDDE6FF,
        borderColorArgb: 0xFF2E6DA4,
        boxBorderWidthEm: 0.2,
        borderStyle: 'solid',
      );
      const b = ContentBlock.paragraph(
        '白熊，其他熊眼中的大美女',
        borderColorArgb: 0xFF2E6DA4,
        boxBorderWidthEm: 0.2,
        borderStyle: 'dashed',
        preformatted: true,
      );
      final styles = _styles();
      expect(styles.boxSignature(a), styles.boxSignature(b));
      final pages = paginateBlocks(
        blocks: const [a, b],
        styles: styles,
        maxWidth: 360,
        maxHeight: 700,
      );
      final fragments = pages.expand((p) => p.fragments).toList();
      expect(fragments.first.boxTop, isTrue);
      // 1.0.31: same frame signature (one border run), but the
      // background band changes, so the second fragment carries
      // its own top padding inside the frame (blue title strip
      // glyphs must not sit flush on the band edge).
      expect(fragments.last.boxTop, isTrue);
    });

    test('分页缓存跨版本失效（key v3 + 签名布局版本）', () {
      final source = File('lib/features/reader/reader_screen.dart')
          .readAsStringSync();
      expect(source, contains("'pagination_cache_v11'"));
      expect(source, contains("'layout-v12'"));
      expect(source, isNot(contains("'pagination_cache_v1'")));
    });
  });
}
