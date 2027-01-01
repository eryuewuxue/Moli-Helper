import 'dart:io';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('软件不再填入 extensionVersion，规则同步', () {
    for (final f in [
      'lib/features/extensions/extension_prelude.dart',
      'lib/features/extensions/extension_worker.dart',
      'lib/features/extensions/extension_runtime.dart',
      'docs/茉莉规则.md',
    ]) {
      expect(File(f).readAsStringSync(), isNot(contains('extensionVersion')), reason: f);
    }
  });
}
