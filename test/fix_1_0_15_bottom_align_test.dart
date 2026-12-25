// 1.0.32 基线网格矩阵（supersede 1.0.15 拉伸凑底边）：
// 固定行高、页容量/段距/标题占整行，满页末行同底边由构造
// 保证；拉伸/shrink-pull/justification 逻辑已删净，本文件
// 原硬上限断言随之退役，矩阵组合保留。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/core/reader_settings.dart';
import 'package:moli_reader/features/reader/pagination.dart';

double _pageUsed(ReaderPage page) {
  var used = page.chapterTitleHeight;
  for (final f in page.fragments) {
    used += f.leadingGap + f.height + f.trailingGap;
  }
  return used;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final corpora = <String, List<ContentBlock>>{
    'single': [
      ContentBlock.paragraph('春日读书，字句在纸页上安静地铺开，清晨的风从窗缝里进来，远山如黛。' * 400),
    ],
    'multi': List.generate(
      80,
      (i) =>
          ContentBlock.paragraph('这是第$i段。${'春日读书，字句在纸页上安静地铺开。' * (3 + i % 5)}'),
    ),
    'short': List.generate(
      120,
      (i) => ContentBlock.paragraph('第$i句对话，短短一行半。${'他说。' * (2 + i % 3)}'),
    ),
    'uniform': List.generate(
      80,
      (i) => ContentBlock.paragraph('段落$i。${'春日读书字句铺开清晨的风进来。' * 4}'),
    ),
  };

  test('拉伸常量与字段已删净', () {
    final pagination = File('lib/features/reader/pagination.dart')
        .readAsStringSync();
    final reader = File('lib/features/reader/reader_screen.dart')
        .readAsStringSync();
    for (final token in [
      'lineStretch',
      'maxLineStretch',
      'maxGapShare',
      'justificationInfo',
    ]) {
      expect(pagination, isNot(contains(token)), reason: token);
      expect(reader, isNot(contains(token)), reason: token);
    }
  });

  group('满页末行同底边矩阵（基线网格）', () {
    for (final fontSize in [14.0, 18.0, 19.0, 24.0, 28.0, 32.0]) {
      for (final lineHeight in [1.4, 1.7, 1.9, 2.0, 2.4]) {
        for (final paragraphSpacing in [0.0, 0.5, 1.0, 1.5]) {
          test('fs=$fontSize lh=$lineHeight ps=$paragraphSpacing '
              'full pages end on the grid bottom', () {
            final settings = ReaderSettings(
              fontSize: fontSize,
              lineHeight: lineHeight,
              paragraphSpacing: paragraphSpacing,
            );
            final styles = ReaderStyles(
              settings: settings,
              palette: readingPalettes.first,
            );
            for (final entry in corpora.entries) {
              for (final maxHeight in [640.0, 760.0]) {
                final pages = paginateBlocks(
                  blocks: entry.value,
                  styles: styles,
                  maxWidth: 350,
                  maxHeight: maxHeight,
                );
                expect(pages.length, greaterThan(3));
                final grid = ReaderChromeGeometry.gridHeightFor(
                  maxHeight,
                  settings,
                );
                for (var i = 0; i < pages.length - 1; i++) {
                  final page = pages[i];
                  final where =
                      '${entry.key} h=$maxHeight page $i '
                      'fs=$fontSize lh=$lineHeight ps=$paragraphSpacing';
                  expect(page.fragments.first.leadingGap, 0, reason: where);
                  expect(
                    _pageUsed(page),
                    closeTo(grid, 0.01),
                    reason: '$where 末行同底边',
                  );
                }
              }
            }
          });
        }
      }
    }
  });
}
