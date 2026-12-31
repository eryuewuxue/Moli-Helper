// batch167：导出直链 JSON 导入（summary/uploadUrl/
// downloadUrlRule 格式粘贴添加）。
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_export.dart';
import 'package:moli_reader/features/extensions/extension_screens.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

const _userJson = '''
{
  "compress": false,
  "createTime": 1787319830480,
  "downloadUrlRule": "\$.data@js:if (result == '') \\n '' \\n else \\n 'https://sy.vv9v.cn/download/' + result",
  "id": 3,
  "isDefault": true,
  "summary": "知秋网盘(永久有效)",
  "uploadUrl": "https://sy.vv9v.cn/upload,{\\"method\\":\\"POST\\",\\"body\\": {\\"file\\": \\"fileRequest\\"},\\"type\\": \\"multipart/form-data\\"}"
}
''';

void main() {
  late AppDatabase db;
  late ExtensionStore store;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    store = ExtensionStore(LibraryRepository(db));
  });
  tearDown(() => db.close());

  test('用户那种 JSON 解析：名称/上传地址/文件字段/下载拼接', () {
    final t = parseExportTargetImport(_userJson);
    expect(t.name, '知秋网盘(永久有效)');
    expect(t.uploadUrl, 'https://sy.vv9v.cn/upload');
    expect(t.fileField, 'file');
    expect(t.linkMode, 'jsonData');
    expect(t.downloadPrefix, 'https://sy.vv9v.cn/download/');
  });

  test('只填上传地址：名称取域名，其余自动', () {
    final t = parseExportTargetImport('https://sy.vv9v.cn/upload');
    expect(t.name, 'sy.vv9v.cn');
    expect(t.uploadUrl, 'https://sy.vv9v.cn/upload');
    expect(t.fileField, 'file');
    expect(t.downloadPrefix, '');
  });

  test('JS 配置：export default / const config 简单字段', () {
    final a = parseExportTargetImport("""
export default {
  name: '知秋网盘',
  uploadUrl: 'https://sy.vv9v.cn/upload',
  fileField: 'file',
  downloadPrefix: 'https://sy.vv9v.cn/download/',
};
""");
    expect(a.name, '知秋网盘');
    expect(a.downloadPrefix, 'https://sy.vv9v.cn/download/');
    final b = parseExportTargetImport(r"""
const config = {
  summary: "知秋网盘(永久有效)",
  uploadUrl: "https://sy.vv9v.cn/upload,{\"method\":\"POST\",\"body\":{\"file\":\"fileRequest\"}}",
  downloadUrlRule: "$.data@js:'https://sy.vv9v.cn/download/' + result",
};
""");
    expect(b.name, '知秋网盘(永久有效)');
    expect(b.fileField, 'file');
    expect(b.downloadPrefix, 'https://sy.vv9v.cn/download/');
    expect(
      () => parseExportTargetImport('[{"summary":"甲"}]'),
      throwsA(predicate((e) => '$e'.contains('单个对象'))),
    );
  });

  test('坏 JSON / 缺字段 / 非 POST 明确报错带原因', () {
    expect(
      () => parseExportTargetImport('不是json'),
      throwsA(predicate((e) => '$e'.contains('不是有效 JSON'))),
    );
    expect(
      () => parseExportTargetImport('{"summary":"甲"}'),
      throwsA(predicate((e) => '$e'.contains('uploadUrl'))),
    );
    expect(
      () => parseExportTargetImport(
        '{"summary":"甲","uploadUrl":"https://a.example/up,{\\"method\\":\\"GET\\"}","downloadUrlRule":"\$.data"}',
      ),
      throwsA(predicate((e) => '$e'.contains('只支持 POST'))),
    );
  });

  test('网络导入：下载 JS 规则解析', () async {
    HttpOverrides.global = null;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      request.response.write(
        "export default { name: '网络直链', "
        "uploadUrl: 'https://up.example/upload', "
        "downloadPrefix: 'https://up.example/d/' };",
      );
      await request.response.close();
    });
    final t = await fetchExportTargetImport(
      'http://127.0.0.1:${server.port}/rule.js',
      client: HttpClient(),
    );
    expect(t.name, '网络直链');
    expect(t.downloadPrefix, 'https://up.example/d/');
    expect(utf8.encode(t.name), isNotEmpty);
  });

  testWidgets('导出直链页粘贴 JSON 导入添加并落盘截图', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        builder: (context, navigator) =>
            RepaintBoundary(key: const ValueKey('shot167'), child: navigator),
        home: ExportTargetsPage(store: store),
      ),
    );
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      if (find.text('知秋网盘').evaluate().isNotEmpty) break;
    }
    expect(find.byKey(const ValueKey('export-target-more')), findsOneWidget);

    expect(
      find.byKey(const ValueKey('export-target-copy-zhiqiu')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('export-target-more')));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      if (find.text('新建导入').evaluate().isNotEmpty) break;
    }
    expect(find.text('网络导入'), findsOneWidget);
    expect(find.text('新建导入'), findsOneWidget);
    expect(find.text('本地导入'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('export-target-new-import')));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      if (find
          .byKey(const ValueKey('export-target-import-json-field'))
          .evaluate()
          .isNotEmpty) {
        break;
      }
    }
    await tester.tap(
      find.byKey(const ValueKey('export-target-import-json-field')),
    );
    await tester.pump(const Duration(milliseconds: 200));
    await tester.enterText(find.byType(EditableText).last, _userJson);
    await tester.pump(const Duration(milliseconds: 200));
    expect(
      find.byKey(const ValueKey('export-target-recognized')),
      findsOneWidget,
    );
    await tester.tap(
      find.byKey(const ValueKey('export-target-import-json-confirm')),
    );
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      if (find.text('知秋网盘(永久有效)').evaluate().isNotEmpty) break;
    }
    expect(find.text('知秋网盘(永久有效)'), findsOneWidget);
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot167')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await Directory(_outDir).create(recursive: true);
      await File('$_outDir/batch167-export-target-json-import.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });

    final saved = await tester.runAsync(() => store.exportTargets());
    expect(saved, hasLength(2));
    expect(saved!.last.uploadUrl, 'https://sy.vv9v.cn/upload');
    expect(saved.last.downloadPrefix, 'https://sy.vv9v.cn/download/');
  });
}
