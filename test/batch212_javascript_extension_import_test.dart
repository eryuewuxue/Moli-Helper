import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/picker_filters.dart';
import 'package:flutter/services.dart';
import 'package:moli_reader/features/extensions/extension_export.dart';
import 'package:moli_reader/widgets/export_text.dart';

/// batch212: 第三方打开「茉莉扩展+-一个APP.javascript」被拒，
/// 根因 .javascript 不在白名单。第三方打开与应用内导入都认
/// .javascript（同 js/mjs 确认导入），导出文件名仍 .js。
void main() {
  test('应用内导入认 .javascript', () {
    expect(extensionPickerGroup.extensions, contains('javascript'));
    final screens = File('lib/features/extensions/extension_screens.dart')
        .readAsStringSync();
    expect(screens, contains("lower.endsWith('.javascript')"));
  });

  test('第三方打开认 .javascript 且走扩展确认', () {
    final manifest = File('android/app/src/main/AndroidManifest.xml')
        .readAsStringSync();
    expect(manifest, contains(r'.*\\.javascript'));
    expect(manifest, contains(r'.*\\.JAVASCRIPT'));
    final native = File(
      'android/app/src/main/kotlin/com/moli/reader/moli_reader/MainActivity.kt',
    ).readAsStringSync();
    expect(native, contains('lower.endsWith(".javascript")'));
    // MIME 反推：无后缀但 MIME 是 javascript 时补 .js 进扩展确认。
    expect(native, contains('mime.contains("javascript") -> ".js"'));
  });

  test('导出文件名仍 .js', () {
    expect(moliRuleExportFileName('茉莉扩展+', '一个APP'), '茉莉扩展+-一个APP.js');
  });

  test('导出 .js 不以 text/javascript 交保存选择器', () {
    // 根因：SAF 按 text/javascript 把后缀改成 .javascript；
    // batch225：octet-stream 的标准后缀是 .bin，也不能用。
    for (final name in [
      '茉莉扩展-光遇聚合.js',
      '茉莉扩展+-一个APP.js',
      '茉莉扩展合集-2个.js',
      '茉莉扩展+合集-2个.js',
      '茉莉直链规则-知秋网盘.js',
      '茉莉字典规则-必应.js',
      '茉莉气泡规则-默认气泡.js',
    ]) {
      expect(
        exportSaveMimeType(name, 'text/javascript'),
        'application/javascript',
        reason: name,
      );
    }
    expect(
      exportSaveMimeType('茉莉-完整备份.zip', 'application/zip'),
      'application/zip',
    );
    expect(exportSaveMimeType('笔记.txt', 'text/plain'), 'text/plain');
  });

  test('保存通道收到 .js 名 + application/javascript', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final calls = <MethodCall>[];
    const channel = MethodChannel('test/export-save');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          return call.method == 'createDocument' ? 'content://doc/1' : null;
        });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });
    final saved = await saveBytesViaNativeSavePicker(
      bytes: Uint8List.fromList([1, 2, 3]),
      fileName: '茉莉扩展+-一个APP.js',
      mimeType: 'text/javascript',
      channel: channel,
    );
    expect(saved, isTrue);
    final create = calls.firstWhere((c) => c.method == 'createDocument');
    expect(create.arguments['suggestedName'], '茉莉扩展+-一个APP.js');
    expect(create.arguments['mimeType'], 'application/javascript');
  });
}
