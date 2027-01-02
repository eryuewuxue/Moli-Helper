// 1.0.32 基线网格矩阵（supersede 1.0.15 拉伸凑底边）：
// 固定行高、页容量/标题占整行，段距=0 时满页末行同底边由
// 构造保证；batch284 起段距>0 精确生效（字号×段距，不再
// 整行取整），满页末行底边随段距落点、只保证不溢出且
// 装不下再一行+一段距。拉伸/shrink-pull/justification
// 逻辑已删净。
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
                  if (paragraphSpacing == 0) {
                    expect(
                      _pageUsed(page),
                      closeTo(grid, 0.01),
                      reason: '$where 末行同底边',
                    );
                  } else {
                    // batch284 精确段距：不溢出，且剩余装不下
                    // 再一行+一段距（单段语料无段距仍同底边）。
                    expect(
                      _pageUsed(page),
                      lessThanOrEqualTo(grid + 0.01),
                      reason: '$where 不溢出',
                    );
                    expect(
                      _pageUsed(page),
                      greaterThan(
                        grid -
                            styles.lineUnit -
                            fontSize * paragraphSpacing -
                            styles.lineUnit,
                      ),
                      reason: '$where 满页',
                    );
                    for (final f in page.fragments.skip(1)) {
                      if (f.start == 0) {
                        expect(
                          f.leadingGap,
                          closeTo(fontSize * paragraphSpacing, 0.01),
                          reason: '$where 段距精确',
                        );
                      }
                    }
                  }
                }
              }
            }
          });
        }
      }
    }
  });
}
