// batch235: dragging a reader layout slider fades the whole
// drawer (card, border, handle, scrim, every other control)
// leaving only the dragged row over the body text; release or
// cancel restores it. Covers the interface panel plus the
// nested 边距 / 信息 sub-sheets sharing one controller.
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/core/reader_settings.dart';
import 'package:moli_reader/features/reader/interface_panel.dart';
import 'package:moli_reader/widgets/moli_sheet.dart';

const _bodyText =
    '茉莉初开的时候，窗外的雨还没有停。她把书摊在膝上，一页一页慢慢地读，'
    '字里行间都是远山与归人。风从廊下过，带着一点潮气，把书页吹得轻轻发颤。'
    '她伸手按住页角，心里想着，若是排版再疏朗些，读起来便更安稳了。'
    '于是她调大了字号，又放宽了行距，满页的文字像退潮后露出的沙滩，'
    '一步一步，都走得从容。夜色渐深，灯影落在纸上，暖暖的一圈。'
    '她继续读下去，故事里的人走过长街，穿过市集，最后停在一株茉莉树下。'
    '花香淡淡的，不催人，也不留人，只陪着读完这一章。';

Future<void> _loadCjkFont() async {
  // Test hosts render CJK as tofu; load the system Noto CJK so
  // the drag-state screenshot is readable. Absent on CI: skip.
  final file = File('/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc');
  if (!file.existsSync()) return;
  final loader = FontLoader('NotoSansCJK');
  loader.addFont(file.readAsBytes().then((b) => ByteData.sublistView(b)));
  await loader.load();
  final icons = File(
    '/home/hatch/workspace/tools/flutter/bin/cache/artifacts/'
    'material_fonts/MaterialIcons-Regular.otf',
  );
  if (icons.existsSync()) {
    final iconLoader = FontLoader('MaterialIcons');
    iconLoader.addFont(
      icons.readAsBytes().then((b) => ByteData.sublistView(b)),
    );
    await iconLoader.load();
  }
}

class _Harness {
  late BuildContext context;
  ReaderSettings latest = const ReaderSettings();
  final immersive = MoliSheetImmersiveController();

  Widget app() {
    return RepaintBoundary(
      key: const ValueKey('shot'),
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: () {
          final base = MoliTheme.light();
          return base.copyWith(
            textTheme: base.textTheme.apply(fontFamily: 'NotoSansCJK'),
          );
        }(),
        home: Builder(
          builder: (context) {
            this.context = context;
            return Scaffold(
              backgroundColor: const Color(0xFFF7F3EA),
              body: SafeArea(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(24, 28, 24, 24),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        '第一章 茉莉初开',
                        style: TextStyle(
                          fontSize: 24,
                          fontWeight: FontWeight.w700,
                          color: Color(0xFF26241F),
                        ),
                      ),
                      const SizedBox(height: 20),
                      Expanded(
                        child: Text(
                          List.filled(6, _bodyText).join('\n\n'),
                          style: const TextStyle(
                            fontSize: 19,
                            height: 1.9,
                            color: Color(0xFF26241F),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  void openInterface() {
    showMoliSheet<void>(
      context: context,
      immersiveController: immersive,
      builder: (sheetContext) => ReaderInterfacePanel(
        immersiveController: immersive,
        settings: latest,
        onChanged: (next) => latest = next,
        onChangedDebounced: (next) => latest = next,
      ),
    );
  }
}

double _animatedOpacityOf(WidgetTester tester, Finder finder) {
  final widget = tester.widget<AnimatedOpacity>(
    find.ancestor(of: finder, matching: find.byType(AnimatedOpacity)).first,
  );
  return widget.opacity;
}

double _cardAlphaOf(WidgetTester tester, Finder finder) {
  final material = tester.widget<Material>(
    find.ancestor(of: finder, matching: find.byType(Material)).first,
  );
  return material.color!.a;
}

List<double> _barrierAlphas(WidgetTester tester) {
  return tester
      .widgetList<ModalBarrier>(find.byType(ModalBarrier))
      .map((b) => b.color?.a ?? 0)
      .toList();
}

double _handleOpacity(WidgetTester tester) {
  final opacities = tester.widgetList<Opacity>(
    find.ancestor(
      of: find.byKey(const ValueKey('moli-sheet-handle')),
      matching: find.byType(Opacity),
    ),
  );
  return opacities.first.opacity;
}

Future<TestGesture> _dragSlider(
  WidgetTester tester,
  Finder slider, {
  double dx = 70,
}) async {
  final gesture = await tester.startGesture(tester.getCenter(slider));
  await gesture.moveBy(Offset(dx, 0));
  await tester.pump();
  // Let the 200ms immersive fade finish while still holding.
  await tester.pump(const Duration(milliseconds: 300));
  return gesture;
}

void main() {
  setUpAll(_loadCjkFont);

  Future<_Harness> pumpPanel(WidgetTester tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final harness = _Harness();
    await tester.pumpWidget(harness.app());
    harness.openInterface();
    await tester.pumpAndSettle();
    expect(find.text('界面'), findsOneWidget);
    return harness;
  }

  testWidgets('界面面板拖字号：只剩当前行，正文可见，松手恢复', (tester) async {
    final harness = await pumpPanel(tester);
    final before = harness.latest.fontSize;

    final gesture = await _dragSlider(tester, find.byType(Slider).first);

    // Dragged row stays, everything else fades out.
    expect(_animatedOpacityOf(tester, find.text('字号')), 1);
    expect(_animatedOpacityOf(tester, find.text('字距')), 0);
    expect(_animatedOpacityOf(tester, find.text('行距')), 0);
    expect(_animatedOpacityOf(tester, find.text('界面')), 0);
    expect(_animatedOpacityOf(tester, find.text('翻页动画')), 0);
    // Card, handle and scrim fully transparent: body undimmed.
    expect(_cardAlphaOf(tester, find.text('界面')), 0);
    expect(_handleOpacity(tester), 0);
    expect(_barrierAlphas(tester), everyElement(0));
    expect(find.textContaining('茉莉初开的时候'), findsOneWidget);

    // Value updates in real time while still holding.
    final mid = harness.latest.fontSize;
    expect(mid, isNot(before));
    await gesture.moveBy(const Offset(-50, 0));
    await tester.pump();
    expect(harness.latest.fontSize, isNot(mid));
    expect(find.text(harness.latest.fontSize.round().toString()), findsWidgets);

    // Screenshot of the dragging state.
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      const outDir = '/home/hatch/workspace/your_files/screenshots';
      await Directory(outDir).create(recursive: true);
      await File('$outDir/batch235-layout-slider-immersive.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });

    await gesture.up();
    await tester.pumpAndSettle();
    expect(_animatedOpacityOf(tester, find.text('字距')), 1);
    expect(_animatedOpacityOf(tester, find.text('界面')), 1);
    expect(_cardAlphaOf(tester, find.text('界面')), 1);
    expect(_handleOpacity(tester), 1);
    expect(_barrierAlphas(tester).last, greaterThan(0));
  });

  testWidgets('拖动取消同样恢复', (tester) async {
    await pumpPanel(tester);
    final gesture = await _dragSlider(tester, find.byType(Slider).at(1));
    expect(_animatedOpacityOf(tester, find.text('字号')), 0);
    expect(_cardAlphaOf(tester, find.text('界面')), 0);

    await gesture.cancel();
    await tester.pumpAndSettle();
    expect(_animatedOpacityOf(tester, find.text('字号')), 1);
    expect(_cardAlphaOf(tester, find.text('界面')), 1);
    expect(_barrierAlphas(tester).last, greaterThan(0));
  });

  testWidgets('边距子抽屉拖动：两层抽屉一起淡出，松手恢复', (tester) async {
    await pumpPanel(tester);
    await tester.tap(find.text('更多排版'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('边距').first);
    await tester.pumpAndSettle();
    expect(find.text('页眉'), findsOneWidget);

    // Panel sliders come first in the overlay, then margin's.
    final gesture = await _dragSlider(tester, find.byType(Slider).at(4));

    // Active margin row visible; margin title/headers, the
    // whole panel underneath and both cards/scrims fade.
    expect(_animatedOpacityOf(tester, find.text('上边距').first), 1);
    expect(_animatedOpacityOf(tester, find.text('下边距').first), 0);
    expect(_animatedOpacityOf(tester, find.text('页眉')), 0);
    expect(_animatedOpacityOf(tester, find.text('边距').last), 0);
    expect(_animatedOpacityOf(tester, find.text('界面')), 0);
    expect(_animatedOpacityOf(tester, find.text('字号')), 0);
    expect(_cardAlphaOf(tester, find.text('边距').last), 0);
    expect(_cardAlphaOf(tester, find.text('界面')), 0);
    expect(_barrierAlphas(tester), everyElement(0));

    await gesture.up();
    await tester.pumpAndSettle();
    expect(_animatedOpacityOf(tester, find.text('页眉')), 1);
    expect(_animatedOpacityOf(tester, find.text('界面')), 1);
    expect(_cardAlphaOf(tester, find.text('边距').last), 1);
    expect(_cardAlphaOf(tester, find.text('界面')), 1);
    expect(_barrierAlphas(tester).last, greaterThan(0));
  });

  testWidgets('信息子抽屉拖动：两层抽屉一起淡出，松手恢复', (tester) async {
    await pumpPanel(tester);
    await tester.tap(find.text('更多排版'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('信息').first);
    await tester.pumpAndSettle();
    expect(find.text('正文标题'), findsOneWidget);

    final gesture = await _dragSlider(tester, find.byType(Slider).at(4));

    expect(_animatedOpacityOf(tester, find.text('字号').at(1)), 1);
    expect(_animatedOpacityOf(tester, find.text('上边距').first), 0);
    expect(_animatedOpacityOf(tester, find.text('正文标题')), 0);
    expect(_animatedOpacityOf(tester, find.text('信息').last), 0);
    expect(_animatedOpacityOf(tester, find.text('界面')), 0);
    expect(_cardAlphaOf(tester, find.text('信息').last), 0);
    expect(_cardAlphaOf(tester, find.text('界面')), 0);
    expect(_barrierAlphas(tester), everyElement(0));

    await gesture.up();
    await tester.pumpAndSettle();
    expect(_animatedOpacityOf(tester, find.text('正文标题')), 1);
    expect(_cardAlphaOf(tester, find.text('信息').last), 1);
    expect(_barrierAlphas(tester).last, greaterThan(0));
  });

  testWidgets('未 opt-in 的普通抽屉不受影响', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    late BuildContext pageContext;
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: Builder(
          builder: (context) {
            pageContext = context;
            return const Scaffold(body: Text('正文'));
          },
        ),
      ),
    );
    MoliSheetImmersiveController? scope;
    unawaited(
      showMoliSheet<void>(
        context: pageContext,
        builder: (context) {
          scope = MoliSheetImmersiveScope.maybeOf(context);
          return const Padding(
            padding: EdgeInsets.all(20),
            child: Text('普通抽屉'),
          );
        },
      ),
    );
    await tester.pumpAndSettle();
    expect(scope, isNull);
    expect(_cardAlphaOf(tester, find.text('普通抽屉')), 1);
    expect(_handleOpacity(tester), 1);
    expect(_barrierAlphas(tester).last, greaterThan(0));
  });
}
