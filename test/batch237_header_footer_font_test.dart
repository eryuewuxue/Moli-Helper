// batch237: header looked smaller than footer. Two causes:
// the old defaults differed (11/10) and were persisted, and a
// long chapter title shrank to fit its slot (FittedBox
// scaleDown) while short footer text stayed full size.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/reader_settings.dart';

void main() {
  test('页眉页脚默认字号统一12，旧默认11/10迁移，手动值保留', () {
    const base = ReaderSettings();
    expect(base.headerFontSize, 12);
    expect(base.footerFontSize, 12);

    final migrated = ReaderSettings.fromJson({
      'headerFontSize': 11,
      'footerFontSize': 10,
    });
    expect(migrated.headerFontSize, 12);
    expect(migrated.footerFontSize, 12);

    final manual = ReaderSettings.fromJson({
      'headerFontSize': 14,
      'footerFontSize': 13,
    });
    expect(manual.headerFontSize, 14);
    expect(manual.footerFontSize, 13);
  });

  test('页眉槽位不再缩放字号，长名向右延伸不重叠', () {
    final src = File('lib/features/reader/reader_screen.dart')
        .readAsStringSync();
    final slot = src.substring(
      src.indexOf('Widget _slot('),
      src.indexOf('Widget _row('),
    );
    expect(slot, isNot(contains('FittedBox')));
    expect(slot, isNot(contains('BoxFit.scaleDown')));
    // Left title extends into empty space; centre/right keep
    // their intrinsic width reserved so nothing overlaps.
    expect(src, contains('leftPriority: true'));
    expect(src, contains('width - reserved'));
    expect(src, contains('never overlapping'));
  });
}
