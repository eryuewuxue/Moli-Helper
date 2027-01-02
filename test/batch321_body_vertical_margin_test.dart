import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/reader_settings.dart';

void main() {
  group('batch321 正文上下边距最大值 128', () {
    test('上限常量与默认值不变', () {
      expect(ReaderSettings.maxBodyVerticalMargin, 128.0);
      expect(ReaderSettings.maxMargin, 64.0);
      const s = ReaderSettings();
      expect(s.effectiveMarginTop, 10);
      expect(s.effectiveMarginBottom, 10);
    });

    test('上下边距可设到 128，超限钳到 128', () {
      final s = const ReaderSettings().copyWith(
        marginTop: 128,
        marginBottom: 200,
      );
      expect(s.marginTop, 128);
      expect(s.marginBottom, 128);
    });

    test('旧值 64 以内原样兼容，JSON 往返保留 128', () {
      final old = ReaderSettings.fromJson({
        'marginTop': 64,
        'marginBottom': 10,
      });
      expect(old.marginTop, 64);
      expect(old.marginBottom, 10);
      final s = const ReaderSettings().copyWith(
        marginTop: 128,
        marginBottom: 96,
      );
      final back = ReaderSettings.fromJson(s.toJson());
      expect(back.marginTop, 128);
      expect(back.marginBottom, 96);
    });

    test('左右与页眉页脚边距上限仍 64', () {
      final s = const ReaderSettings().copyWith(
        marginLeft: 128,
        marginRight: 128,
        headerMarginBottom: 128,
        footerMarginTop: 128,
      );
      expect(s.marginLeft, 64);
      expect(s.marginRight, 64);
      expect(s.headerMarginBottom, 64);
      expect(s.footerMarginTop, 64);
    });
  });
}
