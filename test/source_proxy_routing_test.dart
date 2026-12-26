import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/library/settings_screen.dart';
import 'package:moli_reader/features/sources/source_http.dart';
import 'package:moli_reader/features/sources/source_proxy.dart';

/// 代理路由回归（Clash 一直开着、半夏失败/愛下 403 的排查）：
/// TUN fake-ip 模式下 DNS 同时给 Fake-IP 与真实地址时必须选 Fake-IP，
/// 否则连接绕过隧道、Clash 只能按裸 IP 匹配规则（IPv6 还可能完全
/// 出隧道）。另外覆盖系统代理刷新与设置页代理状态行。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  SourceNetworkGuard guardFor(List<String> answers, List<String> targets) {
    return SourceNetworkGuard(
      resolver: (host) async =>
          answers.map(InternetAddress.new).toList(growable: false),
      connector: (address, port) async {
        targets.add('${address.address}:$port');
        // Never actually connect: a pending socket is enough to prove
        // which address was pinned.
        return ConnectionTask.fromSocket<Socket>(
          Completer<Socket>().future,
          () {},
        );
      },
    );
  }

  test('Fake-IP answer wins over real IPv4/IPv6 answers', () async {
    final targets = <String>[];
    final guard = guardFor(<String>[
      '2606:4700:4700::1111',
      '93.184.216.34',
      '198.18.0.7',
    ], targets);
    await guard.connect(Uri.parse('http://ixdzs.tw/'));
    expect(targets, <String>['198.18.0.7:80']);
    expect(guard.lastChosen?.address, '198.18.0.7');
  });

  test('public IPv4 wins over public IPv6 without Fake-IP', () async {
    final targets = <String>[];
    final guard = guardFor(<String>[
      '2606:4700:4700::1111',
      '93.184.216.34',
    ], targets);
    await guard.connect(Uri.parse('http://example.com/'));
    expect(targets, <String>['93.184.216.34:80']);
  });

  test('system proxy refresh updates status and routing', () async {
    var calls = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('com.moli.reader/system_proxy'),
          (call) async {
            calls++;
            return <String, Object?>{
              'host': '127.0.0.1',
              'port': 7890,
              'nonProxyHosts': '',
              'source': '系统网络代理',
              'type': 'http',
            };
          },
        );
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('com.moli.reader/system_proxy'),
            null,
          );
      SourceHttp.setProxy(null);
      SourceSystemProxy.reset();
    });
    SourceSystemProxy.reset();
    await SourceSystemProxy.ensureLoaded(force: true);
    expect(SourceHttp.proxyOverride, (host: '127.0.0.1', port: 7890));
    expect(SourceSystemProxy.status.value, contains('127.0.0.1:7890'));
    // Throttled: an immediate second refresh must not hit the channel.
    await SourceSystemProxy.refreshIfStale();
    expect(calls, 1);
    expect(SourceHttp.proxyRefresher, isNotNull);
  });

  testWidgets('settings shows proxy status row', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    addTearDown(db.close);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('com.moli.reader/import_dir'),
          (call) async => null,
        );
    SourceSystemProxy.status.value = '直连（无系统 HTTP 代理）';
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final boundaryKey = GlobalKey();
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: RepaintBoundary(
          key: boundaryKey,
          child: Scaffold(body: SettingsScreen(repository: repo)),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('settings-proxy-status')),
      200,
    );
    await tester.ensureVisible(
      find.byKey(const ValueKey('settings-proxy-status')),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('代理状态'), findsOneWidget);
    expect(find.text('直连（无系统 HTTP 代理）'), findsOneWidget);

    if (Platform.environment['MOLI_SCREENSHOT'] == '1') {
      final boundary =
          boundaryKey.currentContext!.findRenderObject()!
              as RenderRepaintBoundary;
      late ui.Image image;
      await tester.runAsync(() async {
        image = await boundary.toImage(pixelRatio: 2);
      });
      final data = await tester.runAsync(
        () => image.toByteData(format: ui.ImageByteFormat.png),
      );
      final out = File(
        '${Platform.environment['HOME']}/workspace/your_files/screenshots/'
        'settings-proxy-status.png',
      );
      await tester.runAsync(() async {
        await out.parent.create(recursive: true);
        await out.writeAsBytes(data!.buffer.asUint8List());
      });
    }
  });
}
