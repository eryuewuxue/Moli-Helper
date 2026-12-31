// batch117：v0.0.70 扩展打不开/搜不到一直加载回归修复。
// 根因三层（均实测复现）：
// 1. 多个 QuickJS runtime 在不同线程同时执行互相污染，并发
//    evaluate 抛异常/挂死；且 channel 回调 Pointer.fromFunction
//    跨 isolate 共享绑定首个 isolate，宿主回调进错 isolate。
// 2. worker 上限 3 且槽位等待者只在 worker 销毁时唤醒，聚合
//    搜索前 3 个跑完其余排队到 3 分钟闲置回收，界面无限转圈。
// 修复：单 worker isolate 多 session 串行 JS（await 网络不占线程）、channel
// 回调改 NativeCallable.isolateLocal、上限提到 8、空闲唤醒
// 等待者、排队日志+有界超时、worker 传递依赖去 foundation。
import 'dart:async';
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
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/extensions/extension_runtime.dart';
import 'package:moli_reader/features/extensions/extension_screens.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';
import 'package:moli_reader/features/extensions/system_proxy.dart';
import 'package:provider/provider.dart';

void main() {
  final runtimes = <ExtensionRuntime>[];

  tearDown(() {
    for (final runtime in runtimes) {
      runtime.dispose();
    }
    runtimes.clear();
    ExtensionRuntime.maxActiveWorkers = 8;
    ExtensionRuntime.slotWaitTimeout = const Duration(seconds: 120);
  });

  ExtensionRuntime makeRuntime(String id, String script) {
    final runtime = ExtensionRuntime(
      InstalledExtension(
        config: ExtensionConfig(
          id: id,
          name: id,
          version: '1.0.0',
          type: 'book',
        ),
        script: script,
      ),
      loadStorage: () async => {},
      saveStorage: (_) async {},
    );
    runtimes.add(runtime);
    return runtime;
  }

  String slowScript(String id, int ms) =>
      '''
var config = {id:"$id",name:"$id",version:"1",type:"book"};
async function search(k, p) {
  await new Promise(function (r) { setTimeout(r, $ms); });
  return [{ id: "1", title: "$id 之书", author: "甲" }];
}
async function explore(c, f, p) { return search("", p); }
async function getChapters(i) { return [{ id: "c1", title: "第1章" }]; }
async function getContent(c, i) { return "正文。"; }
''';

  test('6 个慢扩展并发搜索不被槽位串行化（聚合搜索形状）', () async {
    final list = [
      for (var i = 0; i < 6; i++)
        makeRuntime('com.test.slow$i', slowScript('com.test.slow$i', 1200)),
    ];
    final sw = Stopwatch()..start();
    final results = await Future.wait([
      for (final runtime in list) runtime.call('search', ['测试', 1]),
    ]);
    sw.stop();
    for (final r in results) {
      expect((r as List).length, 1);
    }
    // 上限 3 时 6 个 1.2s 慢源被串成两波 ≥2.4s；上限 8 一波完成。
    expect(
      sw.elapsedMilliseconds,
      lessThan(2100),
      reason: '并发搜索耗时 ${sw.elapsedMilliseconds}ms，应一波并行完成',
    );
  });

  test('6 个扩展并发 fetch 搜索：网络等待并行不占 worker 线程', () async {
    HttpOverrides.global = null;
    SystemProxy.debugSetInfo(const SystemProxyInfo());
    addTearDown(SystemProxy.resetForTest);
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((req) async {
      await Future<void>.delayed(const Duration(milliseconds: 800));
      req.response.headers.contentType = ContentType.json;
      req.response.write(
        jsonEncode({
          'data': [
            {'id': 'b1', 'title': '并发之书'},
          ],
        }),
      );
      await req.response.close();
    });
    final base = 'http://${server.address.host}:${server.port}';
    final list = [
      for (var i = 0; i < 6; i++)
        makeRuntime('com.test.fetch$i', '''
var config = {id:"com.test.fetch$i",name:"fetch$i",version:"1",type:"book"};
async function search(k, p) {
  var json = await (await fetch("$base/search")).json();
  return json.data;
}
async function explore(c, f, p) { return search("", p); }
async function getChapters(i) { return []; }
async function getContent(c, i) { return ""; }
'''),
    ];
    final sw = Stopwatch()..start();
    final results = await Future.wait([
      for (final runtime in list) runtime.call('search', ['测试', 1]),
    ]);
    sw.stop();
    for (final r in results) {
      expect(((r as List).single as Map)['title'], '并发之书');
    }
    expect(
      sw.elapsedMilliseconds,
      lessThan(1700),
      reason: '6×800ms 网络等待应并行，实际 ${sw.elapsedMilliseconds}ms',
    );
  });

  test('槽位全忙排队有界超时明确报错，不无限转圈', () async {
    ExtensionRuntime.maxActiveWorkers = 1;
    ExtensionRuntime.slotWaitTimeout = const Duration(milliseconds: 800);
    final busy = makeRuntime(
      'com.test.busy',
      slowScript('com.test.busy', 4000),
    );
    final queued = makeRuntime(
      'com.test.queued',
      slowScript('com.test.queued', 10),
    );
    final busyCall = busy.call('search', ['测试', 1]);
    // 等 busy 真正占住唯一槽位再让 queued 排队。
    await Future<void>.delayed(const Duration(milliseconds: 400));
    final sw = Stopwatch()..start();
    await expectLater(
      queued.call('search', ['测试', 1]),
      throwsA(
        isA<ExtensionException>().having(
          (e) => e.message,
          'message',
          contains('槽位'),
        ),
      ),
    );
    expect(sw.elapsedMilliseconds, lessThan(2500));
    expect(
      queued.logs.map((e) => e.message).join('\n'),
      contains('等待后台 worker 槽位'),
      reason: '排队原因必须进诊断日志，不静默转圈',
    );
    // 槽位释放后 queued 可正常加载（超时不毒化运行时）。
    await busyCall;
    final found = await queued.call('search', ['测试', 1]) as List;
    expect(found.length, 1);
  });

  testWidgets('扩展首页加载完成截图（槽位修复后供数）', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final store = ExtensionStore(LibraryRepository(db));
    late InstalledExtension ext;
    await tester.runAsync(() async {
      ext = await store.importScript('''
var config = { id: "com.demo.slots", name: "槽位修复示例", version: "1",
  type: "book", categories: [{ id: "hot", title: "热门" }] };
async function search(k, p) {
  return [{ id: "1", title: "槽位之书", author: "甲" }];
}
async function explore(c, f, p) { return search("", p); }
async function getDetail(i) { return { id: i.id, title: i.title }; }
async function getChapters(i) { return [{ id: "c1", title: "第1章" }]; }
async function getContent(c, i) { return "正文。"; }
''');
    });
    await tester.pumpWidget(
      Provider<ExtensionStore>.value(
        value: store,
        child: RepaintBoundary(
          key: const ValueKey('shot117'),
          child: MaterialApp(
            theme: MoliTheme.light(),
            home: ExtensionHomePage(extension: ext),
          ),
        ),
      ),
    );
    for (var i = 0; i < 24; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 80)),
      );
      await tester.pump(const Duration(milliseconds: 80));
      if (find.text('槽位之书').evaluate().isNotEmpty) break;
    }
    expect(find.text('槽位之书'), findsWidgets);
    expect(tester.takeException(), isNull);
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot117')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      const outDir = '/home/hatch/workspace/your_files/screenshots';
      Directory(outDir).createSync(recursive: true);
      File('$outDir/batch117-extension-worker-slots.png')
          .writeAsBytesSync(bytes!.buffer.asUint8List());
    });
    // ignore: avoid_print
    print(jsonEncode({'screenshot': 'batch117-extension-worker-slots.png'}));
  });
}
