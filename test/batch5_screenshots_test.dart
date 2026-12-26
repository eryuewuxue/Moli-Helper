import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/features/sources/book_source.dart';
import 'package:moli_reader/features/sources/legado_engine.dart';
import 'package:moli_reader/features/sources/manual_proxy.dart';
import 'package:moli_reader/features/sources/manual_proxy_screen.dart';
import 'package:moli_reader/features/sources/replace_rule.dart';
import 'package:moli_reader/features/sources/replace_rule_screen.dart';
import 'package:moli_reader/features/sources/source_check.dart';
import 'package:moli_reader/features/sources/source_check_screen.dart';
import 'package:moli_reader/features/sources/source_debug.dart';
import 'package:moli_reader/features/sources/source_http.dart';

/// 批次5 UI 截图：412×915 Golden 画布，输出到
/// ~/workspace/your_files/screenshots/（无状态栏/底部导航，
/// 一屏内容比真机多，布局可核对、手感以真机为准）。
const _outDir = '/home/hatch/workspace/your_files/screenshots';

Future<void> _capture(WidgetTester tester, String name) async {
  await tester.pump(const Duration(milliseconds: 350));
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(const ValueKey('batch5-shot')),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    final dir = Directory(_outDir);
    await dir.create(recursive: true);
    await File('${dir.path}/$name').writeAsBytes(bytes!.buffer.asUint8List());
  });
}

Widget _app(Widget home) {
  return MaterialApp(
    theme: MoliTheme.light(),
    home: RepaintBoundary(key: const ValueKey('batch5-shot'), child: home),
  );
}

class _Probe implements SourceCheckProbe {
  SourceBookItem get _item => const SourceBookItem(
    sourceUrl: 'https://demo.example.com',
    title: '斗破苍穹',
    author: '天蚕土豆',
    bookUrl: 'https://demo.example.com/book/1',
  );

  @override
  Future<List<SourceBookItem>> search(BookSource s, String k) async =>
      List.filled(12, _item);
  @override
  Future<List<SourceCategory>> exploreCategories(BookSource s) async =>
      const <SourceCategory>[
        SourceCategory(title: '玄幻', url: 'https://demo.example.com/list'),
        SourceCategory(title: '都市', url: 'https://demo.example.com/list2'),
      ];
  @override
  Future<List<SourceBookItem>> exploreList(
    BookSource s,
    SourceCategory c,
  ) async => List.filled(20, _item);
  @override
  Future<SourceBookInfo> bookInfo(BookSource s, String u) async =>
      const SourceBookInfo(
        bookUrl: 'https://demo.example.com/book/1',
        tocUrl: 'https://demo.example.com/book/1/toc',
        name: '斗破苍穹',
        author: '天蚕土豆',
        lastChapter: '第一千六百四十八章 大结局',
      );
  @override
  Future<List<SourceChapterItem>> chapters(
    BookSource s,
    SourceBookInfo i,
  ) async => const <SourceChapterItem>[
    SourceChapterItem(
      title: '第一章 陨落的天才',
      locator: 'https://demo.example.com/1',
    ),
  ];
  @override
  Future<String> chapterText(
    BookSource s, {
    required String bookUrl,
    required String locator,
    String? bookName,
    String? chapterTitle,
  }) async => '少年站在山巅，望着远方的云海。' * 40;
}

void main() {
  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
  });

  Future<void> pumpPhone(WidgetTester tester, Widget home) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(_app(home));
    await tester.pump(const Duration(milliseconds: 100));
  }

  testWidgets('校验与调试页截图', (tester) async {
    final source = BookSource(<String, dynamic>{
      'bookSourceName': '示例书源',
      'bookSourceUrl': 'https://demo.example.com',
      'searchUrl': 'https://demo.example.com/s?k={{key}}',
      'exploreUrl': '玄幻::https://demo.example.com/list',
    });
    SourceDebugLog.instance.clear();
    SourceDebugLog.instance.add(
      sourceKey: source.key,
      sourceName: source.bookSourceName,
      stage: 'java.log',
      message: 'token refreshed, retry=1',
    );
    await pumpPhone(tester, SourceCheckScreen(source: source, probe: _Probe()));
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('正文'), findsWidgets);
    expect(find.textContaining('通过'), findsWidgets);
    await _capture(tester, 'batch5-01-书源校验与调试.png');
  });

  testWidgets('替换净化页截图', (tester) async {
    ReplaceRuleStore.instance.debugSetRules(const <ReplaceRule>[
      ReplaceRule(
        id: '1',
        name: '去广告网址',
        pattern: r'www\.\S+\.com',
        replacement: '',
        isRegex: true,
        order: 0,
      ),
      ReplaceRule(id: '2', name: '去水印', pattern: '本书首发于示例站', order: 1),
      ReplaceRule(
        id: '3',
        name: '主角改名',
        pattern: '萧炎',
        replacement: '萧焱',
        bookId: 'online_demo',
        bookTitle: '斗破苍穹',
        enabled: false,
        order: 2,
      ),
    ]);
    await pumpPhone(tester, const ReplaceRuleScreen());
    expect(find.text('去广告网址'), findsOneWidget);
    await _capture(tester, 'batch5-02-替换净化.png');
    ReplaceRuleStore.instance.debugSetRules(const <ReplaceRule>[]);
  });

  testWidgets('手动代理页截图', (tester) async {
    ManualProxyStore.instance.debugSetConfig(
      const ManualProxyConfig(
        mode: ManualProxyMode.manual,
        type: ManualProxyType.socks5,
        host: '127.0.0.1',
        port: 7890,
        username: 'moli',
        nonProxyHosts: '*.example.com',
      ),
    );
    await pumpPhone(tester, const ManualProxyScreen());
    expect(find.textContaining('SOCKS5'), findsWidgets);
    await _capture(tester, 'batch5-03-手动代理.png');
    ManualProxyStore.instance.debugSetConfig(const ManualProxyConfig());
    SourceHttp.setManualProxy(const ManualProxyConfig());
  });
}
