import 'package:flutter_test/flutter_test.dart';

import 'source_security_test_cases.dart';

/// Regression coverage for book-source network policy and QuickJS-adjacent
/// hardening. Set `M_TIME_DILATION=2` to make the real-time deadline cases more
/// forgiving on a heavily loaded desktop.
void main() {
  for (final securityCase in sourceSecurityCases) {
    test(securityCase.name, () async {
      await securityCase.body((condition, message) {
        expect(condition, isTrue, reason: message);
      });
    });
  }
}
