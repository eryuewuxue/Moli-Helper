// batch177：段评/短评抽屉打开（open:"drawer"），
// 气泡左尖角轮廓数量在里面灰描边（用户 SVG 定版）。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/features/browser/embedded_web_page.dart';
import 'package:moli_reader/features/extensions/paragraph_comments.dart';
import 'package:moli_reader/features/reader/pagination.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

Future<void> _shot(WidgetTester tester, String name) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(const ValueKey('shot')),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    final dir = Directory(_outDir);
    await dir.create(recursive: true);
    await File('${dir.path}/$name').writeAsBytes(bytes!.buffer.asUint8List());
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('open drawer 解析：条目声明与点击返回都进抽屉', () {
    final refs = parseParagraphCommentRefs([
      {
        'index': 0,
        'count': 18000,
        'url': 'https://example.com/get_para_review?a=1',
        'open': 'drawer',
        'openUrl': 'https://example.com/get_para_review?a=1',
        'cookies': 'qttoken=x; deviceId=y',
        'style': 'bubble',
      },
    ]);
    expect(refs, hasLength(1));
    expect(refs.single.openMode, ParagraphCommentOpenMode.drawer);
    final declared = paragraphCommentDeclaredResult(refs.single);
    expect(declared, isNotNull);
    expect(declared!.openInDrawer, isTrue);
    expect(declared.openUrl, 'https://example.com/get_para_review?a=1');
    expect(declared.cookies, 'qttoken=x; deviceId=y');

    // 气泡链接往返不丢 drawer。
    final back = paragraphCommentRefFromHref(paragraphCommentHref(refs.single));
    expect(back!.openMode, ParagraphCommentOpenMode.drawer);
    expect(back.cookies, 'qttoken=x; deviceId=y');

    final fromTap = parseParagraphCommentResult({
      'open': {
        'mode': 'drawer',
        'url': 'https://example.com/r',
        'cookies': 'a=1',
      },
    });
    expect(fromTap!.openInDrawer, isTrue);
    expect(fromTap.openUrl, 'https://example.com/r');

    // 抽屉内容由扩展控制：返回 HTML 进抽屉容器渲染。
    final html = parseParagraphCommentResult({
      'open': {'mode': 'drawer', 'html': '<p>短评内容</p>'},
    });
    expect(html!.openInDrawer, isTrue);
    expect(html.drawerHtml, '<p>短评内容</p>');
    final html2 = parseParagraphCommentResult({'drawerHtml': '<p>x</p>'});
    expect(html2!.openInDrawer, isTrue);
    expect(html2.drawerHtml, '<p>x</p>');

    // browser 仍是整页，不误入抽屉。
    final browser = parseParagraphCommentResult({
      'open': 'browser',
      'openUrl': 'https://example.com/r',
    });
    expect(browser!.openInDrawer, isFalse);
  });

  testWidgets('气泡轮廓数量在里面 + 抽屉网页占位', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    const bubbleStyle = TextStyle(fontSize: 15, color: Color(0xFF6B7280));
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: RepaintBoundary(
          key: const ValueKey('shot'),
          child: Scaffold(
            body: Padding(
              padding: const EdgeInsets.fromLTRB(24, 80, 24, 24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text.rich(
                    TextSpan(
                      style: const TextStyle(fontSize: 19, height: 1.7),
                      children: [
                        const TextSpan(text: '大家好，又见面了。 '),
                        WidgetSpan(
                          alignment: PlaceholderAlignment.middle,
                          child: ParagraphCommentBubble(
                            count: '1.8万',
                            style: bubbleStyle,
                            size: const Size(62, 22),
                          ),
                        ),
                        const TextSpan(text: '\n休息了几个月，对大家甚是想念。 '),
                        WidgetSpan(
                          alignment: PlaceholderAlignment.middle,
                          child: ParagraphCommentBubble(
                            count: '2843',
                            style: bubbleStyle,
                            size: const Size(58, 22),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 40),
                  Container(
                    height: 320,
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(24),
                      boxShadow: const [
                        BoxShadow(color: Colors.black12, blurRadius: 16),
                      ],
                    ),
                    child: const EmbeddedWebPage(
                      url: 'https://example.com/get_para_review?a=1',
                      cookies: 'qttoken=x',
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.byType(ParagraphCommentBubble), findsNWidgets(2));
    // 云端无平台 WebView 时占位显示地址，真机加载段评网页。
    expect(
      find.byKey(const ValueKey('embedded-web-placeholder')),
      findsOneWidget,
    );
    await _shot(tester, 'batch177-para-drawer-bubble.png');
  });
}
