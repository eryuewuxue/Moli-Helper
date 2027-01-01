// batch187: 版本号移到「茉莉助手」下面、删括号数字、点击检测更新。
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/features/library/about_screen.dart';

void main() {
  test('删括号数字与新版判断', () {
    expect(stripVersionCode('0.0.87 (114)'), '0.0.87');
    expect(stripVersionCode('v0.0.87'), 'v0.0.87');
    expect(isNewerVersion('v0.0.88', 'v0.0.87'), isTrue);
    expect(isNewerVersion('v0.0.87', '0.0.87 (114)'), isFalse);
    expect(isNewerVersion('v0.1.0', 'v0.0.99'), isTrue);
  });
}
