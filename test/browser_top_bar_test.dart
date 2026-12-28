import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/features/browser/browser_screen.dart';
import 'package:moli_reader/widgets/edge_blur_band.dart';

/// 内置浏览器顶部单悬浮块：全部操作（返回/地址/刷新/后退/前进/
/// 主页/标题/复制）都在同一块内，不再有顶部多块与底部胶囊。
///
/// WebView 是平台视图，widget test 里没有平台实现、泵不了整页
/// BrowserScreen，故这里泵顶部块组件本身；截图把组件按整页的
/// 真实位置（top 8、左右 14）放在模拟网页与真实顶部模糊带之上，
/// 412×915 Golden 画布。网页本体与整页留白未在截图中验证。
const _outDir = '/home/hatch/workspace/your_files/screenshots';

class _Harness extends StatefulWidget {
  const _Harness({required this.taps, this.canGoForward = false});

  final List<String> taps;
  final bool canGoForward;

  @override
  State<_Harness> createState() => _HarnessState();
}

class _HarnessState extends State<_Harness> {
  final _controller = TextEditingController(text: 'https://www.bing.com/');
  final _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    _focus.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      theme: MoliTheme.light(),
      home: Scaffold(
        body: Padding(
          padding: const EdgeInsets.fromLTRB(14, 8, 14, 0),
          child: BrowserTopBar(
            addressController: _controller,
            addressFocus: _focus,
            isSecure: true,
            progress: 0,
            canGoBack: true,
            canGoForward: widget.canGoForward,
            title: '必应',
            onExit: () => widget.taps.add('exit'),
            onRefresh: () => widget.taps.add('refresh'),
            onWebBack: () => widget.taps.add('webBack'),
            onWebForward: () => widget.taps.add('webForward'),
            onHome: () => widget.taps.add('home'),
            onCopyLink: () => widget.taps.add('copy'),
            onSubmitAddress: (input) => widget.taps.add('submit:$input'),
            onClearAddress: () => setState(_controller.clear),
          ),
        ),
      ),
    );
  }
}

/// widget test 不加载图标/系统字体，字形全是豆腐块；截图前显式加载
/// SDK 的 MaterialIcons、项目内置宋体与系统黑体（缺哪个跳过哪个，
/// 截图退化为豆腐块但测试不失败）。做法同 fix_1_0_20_test。
Future<void> _loadScreenshotFonts() async {
  Future<void> load(String family, String path) async {
    final file = File(path);
    if (!file.existsSync()) return;
    final loader = FontLoader(family)
      ..addFont(Future.value(ByteData.view(file.readAsBytesSync().buffer)));
    await loader.load();
  }

  var dir = File(Platform.resolvedExecutable).parent;
  for (var i = 0; i < 8; i++) {
    final candidate =
        '${dir.path}/bin/cache/artifacts/material_fonts/'
        'MaterialIcons-Regular.otf';
    if (File(candidate).existsSync()) {
      await load('MaterialIcons', candidate);
      // 地址栏拉丁字母走平台默认 sans（Roboto），不加载是豆腐块。
      final fontsDir = File(candidate).parent.path;
      await load('Roboto', '$fontsDir/Roboto-Regular.ttf');
      await load('Roboto', '$fontsDir/Roboto-Medium.ttf');
      await load('Roboto', '$fontsDir/Roboto-Bold.ttf');
      break;
    }
    if (dir.parent.path == dir.path) break;
    dir = dir.parent;
  }
  await load('Noto Serif SC', 'assets/fonts/NotoSerifSC-VF.ttf');
  await load(
    'Noto Sans CJK SC',
    '/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc',
  );
  await load(
    'Noto Sans CJK SC',
    '/usr/share/fonts/opentype/noto/NotoSansCJK-Bold.ttc',
  );
}

void main() {
  testWidgets('全部操作都在同一个顶部悬浮块内且可点', (tester) async {
    final taps = <String>[];
    await tester.pumpWidget(_Harness(taps: taps));

    final block = find.byKey(const ValueKey('browser-top-bar'));
    expect(block, findsOneWidget);
    expect(tester.getSize(block).height, BrowserTopBar.height);

    for (final tooltip in ['返回', '刷新', '后退', '前进', '必应主页', '复制链接']) {
      expect(
        find.descendant(of: block, matching: find.byTooltip(tooltip)),
        findsOneWidget,
        reason: tooltip,
      );
    }
    expect(
      find.descendant(of: block, matching: find.byType(TextField)),
      findsOneWidget,
    );
    expect(
      find.descendant(of: block, matching: find.text('必应')),
      findsOneWidget,
    );

    for (final tooltip in ['返回', '刷新', '后退', '必应主页', '复制链接']) {
      await tester.tap(find.byTooltip(tooltip));
      await tester.pump();
    }
    // 前进在无前进历史时禁用，点了不触发。
    await tester.tap(find.byTooltip('前进'), warnIfMissed: false);
    await tester.pump();
    expect(taps, ['exit', 'refresh', 'webBack', 'home', 'copy']);
  });

  testWidgets('地址栏聚焦出清除键，提交回传输入', (tester) async {
    final taps = <String>[];
    await tester.pumpWidget(_Harness(taps: taps, canGoForward: true));

    expect(find.byTooltip('清除'), findsNothing);
    await tester.tap(find.byType(TextField));
    await tester.pump();
    expect(find.byTooltip('清除'), findsOneWidget);

    await tester.tap(find.byTooltip('清除'));
    await tester.pump();
    expect(find.byTooltip('清除'), findsNothing);

    await tester.enterText(find.byType(TextField), '茉莉阅读');
    await tester.testTextInput.receiveAction(TextInputAction.go);
    await tester.pump();
    expect(taps, ['submit:茉莉阅读']);
  });

  testWidgets('batch6 顶部单块截图', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await _loadScreenshotFonts();
    final controller = TextEditingController(text: 'https://www.bing.com/');
    final focus = FocusNode();
    addTearDown(controller.dispose);
    addTearDown(focus.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        builder: (context, navigator) => RepaintBoundary(
          key: const ValueKey('browser-top-shot'),
          child: navigator,
        ),
        home: Builder(
          builder: (context) {
            final scheme = Theme.of(context).colorScheme;
            final semantic = MoliSemanticColors.of(context);
            return Scaffold(
              backgroundColor: scheme.surface,
              body: Stack(
                children: [
                  // 模拟网页本体：整页中位于悬浮块下方、底部铺满
                  // 到屏幕底边（无底部留白/底模糊带）。
                  Positioned(
                    top: 8 + BrowserTopBar.height + 10,
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: ColoredBox(
                      key: const ValueKey('browser-page-body'),
                      color: Colors.white,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(28, 36, 28, 0),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '必应',
                              style: MoliType.serif(
                                fontSize: 34,
                                fontWeight: FontWeight.w700,
                                color: scheme.onSurface,
                              ),
                            ),
                            const SizedBox(height: 18),
                            DecoratedBox(
                              decoration: BoxDecoration(
                                borderRadius: MoliRadius.pillBorder,
                                border: Border.all(
                                  color: semantic.hairline,
                                  width: 1.2,
                                ),
                              ),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 18,
                                  vertical: 14,
                                ),
                                child: Row(
                                  children: [
                                    Icon(
                                      Icons.search_rounded,
                                      size: 20,
                                      color: semantic.secondary,
                                    ),
                                    const SizedBox(width: 10),
                                    Text(
                                      '搜索网页',
                                      style: MoliType.sans(
                                        fontSize: 15,
                                        color: semantic.secondary,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            const SizedBox(height: 28),
                            for (final line in [
                              '茉莉阅读，阅读器示例',
                              '示例搜索结果标题',
                              '更多示例结果',
                            ]) ...[
                              Text(
                                line,
                                style: MoliType.sans(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w600,
                                  color: semantic.accent,
                                ),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                '模拟网页内容，仅衬托顶部悬浮块。',
                                style: MoliType.sans(
                                  fontSize: 13,
                                  color: semantic.secondary,
                                ),
                              ),
                              const SizedBox(height: 22),
                            ],
                            const Spacer(),
                            Text(
                              '网页底部内容铺满到底边',
                              style: MoliType.sans(
                                fontSize: 14,
                                color: semantic.secondary,
                              ),
                            ),
                            const SizedBox(height: 18),
                          ],
                        ),
                      ),
                    ),
                  ),
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    height: 150,
                    child: IgnorePointer(
                      child: EdgeBlurBand(fromTop: true, tint: scheme.surface),
                    ),
                  ),
                  Positioned(
                    top: 8,
                    left: 14,
                    right: 14,
                    child: BrowserTopBar(
                      addressController: controller,
                      addressFocus: focus,
                      isSecure: true,
                      progress: 0,
                      canGoBack: true,
                      canGoForward: false,
                      title: '必应',
                      onExit: () {},
                      onRefresh: () {},
                      onWebBack: () {},
                      onWebForward: () {},
                      onHome: () {},
                      onCopyLink: () {},
                      onSubmitAddress: (_) {},
                      onClearAddress: () {},
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));

    // 网页本体底边与画布底边齐平：底部无留白、无遮挡。
    final pageRect = tester.getRect(
      find.byKey(const ValueKey('browser-page-body')),
    );
    expect(pageRect.bottom, 915);

    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('browser-top-shot')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      final dir = Directory(_outDir);
      await dir.create(recursive: true);
      await File('${dir.path}/browser-bottom-fill.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });
  });
}
