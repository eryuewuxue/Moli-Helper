import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/widgets/export_text.dart';

/// batch225: 导出文件变成 .bin。根因 batch212 把 .js 导出 MIME
/// 改成 application/octet-stream，而它在安卓 MimeTypeMap 的
/// 标准后缀就是 bin，保存框按标准后缀改名。修：MIME 按文件
/// 后缀选标准类型，原生保存后把被改掉的后缀改回原名，
/// 全部导出（扩展/扩展+/合集/直链/字典/气泡/备份/排版包/
/// 文本/图片）后缀恒正确。
void main() {
  test('全部导出后缀对应标准 MIME，永不 octet-stream', () {
    const cases = <(String, String, String)>[
      // (文件名, 调用方 MIME, 交保存框 MIME)
      ('茉莉扩展-光遇聚合.js', 'text/javascript', 'application/javascript'),
      ('茉莉扩展+-一个APP.js', 'text/javascript', 'application/javascript'),
      ('茉莉扩展合集-2个.js', 'text/javascript', 'application/javascript'),
      ('茉莉扩展+合集-2个.js', 'text/javascript', 'application/javascript'),
      ('茉莉直链规则-知秋网盘.js', 'text/javascript', 'application/javascript'),
      ('茉莉字典规则-必应.js', 'text/javascript', 'application/javascript'),
      ('茉莉气泡规则-默认气泡.js', 'text/javascript', 'application/javascript'),
      ('茉莉-完整备份.zip', 'application/zip', 'application/zip'),
      ('茉莉-默认排版.zip', 'application/zip', 'application/zip'),
      ('笔记.txt', 'text/plain', 'text/plain'),
      ('茉莉-分享卡.png', 'image/png', 'image/png'),
      ('茉莉漫画-x-第1章-第1页.jpg', 'image/jpeg', 'image/jpeg'),
      ('茉莉-插图-1.gif', 'image/gif', 'image/gif'),
      ('茉莉-插图-1.webp', 'image/webp', 'image/webp'),
      ('茉莉-插图-1.svg', 'image/svg+xml', 'image/svg+xml'),
      ('茉莉-插图-1.avif', 'image/avif', 'image/avif'),
      ('茉莉-插图-1.heic', 'image/heic', 'image/heic'),
    ];
    for (final (name, caller, expected) in cases) {
      final mime = exportSaveMimeType(name, caller);
      expect(mime, expected, reason: name);
      expect(mime, isNot(contains('octet-stream')), reason: name);
    }
    // 调用方误传 octet-stream 也按后缀纠正。
    expect(
      exportSaveMimeType('茉莉扩展-x.js', 'application/octet-stream'),
      'application/javascript',
    );
    expect(
      exportSaveMimeType('茉莉-完整备份.zip', 'application/octet-stream'),
      'application/zip',
    );
  });

  test('原生保存后后缀改回原名（全部导出共用通道）', () {
    final native = File(
      'android/app/src/main/kotlin/com/moli/reader/moli_reader/MainActivity.kt',
    ).readAsStringSync();
    // 不再只认 .js -> .javascript，.bin 等任意后缀改写都改回。
    expect(native, contains('isSuffixRewrite(displayName, suggestedName)'));
    expect(native, contains('displayName.startsWith("\$suggestedName.")'));
    expect(native, isNot(contains('dropLast(3) + ".javascript"')));
  });

  test('扩展+存相册图片名后缀对齐真实格式', () {
    final screens = File('lib/features/extensions/extension_screens.dart')
        .readAsStringSync();
    expect(screens, contains("name = stem.isEmpty"));
    expect(screens, contains(r"'$stem.$ext'"));
  });
}
