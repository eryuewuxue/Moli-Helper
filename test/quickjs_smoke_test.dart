import 'dart:ffi';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/third_party/quickjs/quickjs_runtime2.dart';

bool _hasBridge() {
  if (!Platform.isWindows) return true;
  try {
    DynamicLibrary.open('quickjs_c_bridge.dll');
    return true;
  } catch (_) {
    return false;
  }
}

void main() {
  test('quickjs smoke', () {
    final rt = QuickJsRuntime2(timeout: 5000);
    final r = rt.evaluate('1+2');
    // ignore: avoid_print
    print('RESULT=${r.stringResult} err=${r.isError}');
    expect(r.isError, false);
    expect(r.stringResult, '3');
    final fn = rt.evaluate('(name, f) => { globalThis[name] = f; }').rawResult as JSInvokable;
    fn.invoke(['__hostAdd', (int a, int b) => a + b + 10]);
    final r2 = rt.evaluate('__hostAdd(1, 2)');
    // ignore: avoid_print
    print('HOST=${r2.stringResult} err=${r2.isError}');
    expect(r2.stringResult, '13');
    rt.dispose();
  }, skip: _hasBridge() ? null : '需要 Windows quickjs_c_bridge.dll（在 PATH 中提供，例如 D:\\FlClash）');
}