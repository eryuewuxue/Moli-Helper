// batch178：气泡规则（默认开启压过扩展、关闭用扩展、
// SVG 默认规则 JS 往返、规则页同其它规则布局）。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/core/reader_settings.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/paragraph_comments.dart';
import 'package:moli_reader/features/reader/bubble_rule.dart';
import 'package:moli_reader/features/reader/pagination.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

int _widgetSpans(InlineSpan span) {
  var n = span is WidgetSpan ? 1 : 0;
  if (span is TextSpan) {
    for (final child in span.children ?? const <InlineSpan>[]) {
      n += _widgetSpans(child);
    }
  }
  return n;
}

void main() {
  late AppDatabase db;
  late LibraryRepository repo;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db);
    bubbleRuleConfig.value = const BubbleRuleConfig();
  });
  tearDown(() => db.close());

  test('默认开启 + 默认 SVG 规则，JS 往返与裸 SVG 导入', () async {
    final config = await loadBubbleRuleConfig(repo);
    expect(config.enabled, isTrue);
    expect(config.active.name, '默认气泡');
    expect(config.active.svg, contains('viewBox="5 14 45 36"'));
    expect(parseSvgBubble(config.active.svg), isNotNull);

    final js = config.active.toJsRule();
    expect(js, contains('export default'));
    expect(js, contains('enabled: true'));
    final again = parseBubbleRuleImport(js);
    expect(again.svg, config.active.svg);
    expect(again.stroke, '#666666');
    expect(again.textX, 0.6);

    final bare = parseBubbleRuleImport(BubbleRule.defaultSvg);
    expect(bare.svg, BubbleRule.defaultSvg);
    expect(
      () => parseBubbleRuleImport('export default { name: "x" }'),
      throwsFormatException,
    );
  });

  test('开启强制软件气泡压过扩展 style，关闭用扩展样式', () {
    final blocks = extensionBlocksWithParagraphComments('大家好，又见面了。', [
      const ParagraphCommentRef(
        index: 0,
        count: 18000,
        style: ParagraphCommentStyle.pill,
      ),
    ]);
    final block = blocks.single;
    expect(block.text, contains('〔1.8万条〕'));
    final styles = ReaderStyles(
      settings: const ReaderSettings(),
      palette: readingPalettes.first,
    );
    BuiltSpan build() => styles.buildInlineSpan(
      text: block.text,
      start: 0,
      end: block.text.length,
      spans: block.spans,
      baseStyle: const TextStyle(fontSize: 19),
      effectiveBackground: 0xFFFFFFFF,
    );

    bubbleRuleConfig.value = const BubbleRuleConfig(enabled: true);
    expect(_widgetSpans(build().span), 1, reason: '开启：pill 也变软件气泡');

    bubbleRuleConfig.value = const BubbleRuleConfig(enabled: false);
    final off = build();
    expect(_widgetSpans(off.span), 0, reason: '关闭：扩展 pill 文字原样');
    expect(off.plainText, contains('〔1.8万条〕'));
  });

  testWidgets('气泡规则页：开关默认开、默认规则、复制与三导入', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: RepaintBoundary(
          key: const ValueKey('shot'),
          child: BubbleRulesPage(repository: repo),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('气泡规则'), findsOneWidget);
    expect(find.text('默认气泡'), findsOneWidget);
    expect(find.text('当前使用'), findsOneWidget);
    final toggle = tester.widget<Switch>(
      find.byKey(const ValueKey('bubble-rule-enabled')),
    );
    expect(toggle.value, isTrue);
    expect(
      find.byKey(const ValueKey('bubble-copy-default-bubble')),
      findsOneWidget,
    );

    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      final dir = Directory(_outDir);
      await dir.create(recursive: true);
      await File(
        '${dir.path}/batch178-bubble-rules.png',
      ).writeAsBytes(bytes!.buffer.asUint8List());
    });

    // 关掉开关落盘，重新加载仍是关。
    await tester.tap(find.byKey(const ValueKey('bubble-rule-enabled')));
    await tester.pumpAndSettle();
    expect((await loadBubbleRuleConfig(repo)).enabled, isFalse);

    // 竖三点三导入。
    await tester.tap(find.byKey(const ValueKey('bubble-more')));
    await tester.pumpAndSettle();
    expect(find.text('网络导入'), findsOneWidget);
    expect(find.text('新建导入'), findsOneWidget);
    expect(find.text('本地导入'), findsOneWidget);
  });
}
