// batch187: 版本号移到「茉莉助手」下面、删括号数字。
// batch211: 检测更新已删，只保留版本号显示。
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/features/library/about_screen.dart';

void main() {
  test('删括号数字', () {
    expect(stripVersionCode('0.0.87 (114)'), '0.0.87');
    expect(stripVersionCode('v0.0.87'), 'v0.0.87');
  });
}
