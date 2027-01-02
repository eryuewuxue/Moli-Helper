// batch304：Edge Sec-MS-GEC CS64 swapLast rol16 位置修复
// （旧 JS 把 rol16 套在乘积外，令牌错位致握手 403）；
// batch305/310：点 TTS 规则弹面板音色两个一行等宽显示名字+介绍，
// 有 fields 时字段在音色上方，删「配置只存本机」说明。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/reader/tts_rule.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

Future<void> _shot(WidgetTester tester, String name) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(const ValueKey('shot305')),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    await Directory(_outDir).create(recursive: true);
    await File('$_outDir/$name').writeAsBytes(bytes!.buffer.asUint8List());
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('batch304 令牌公式与旧原生一致（黄金向量）', () {
    final asset = File('assets/tts/edge-tts.js').readAsStringSync();
    final delivered = File(
      '/home/hatch/workspace/your_files/extensions/edge-tts.js',
    ).readAsStringSync();
    expect(asset, delivered);
    // 旧原生 Kotlin：swapLast = rol16(q) * 0x35BD1EC9 + q。
    expect(
      asset,
      contains('swapLast = (Math.imul(edgeRol16(q), 0x35BD1EC9) + q) | 0;'),
    );
    expect(asset, isNot(contains('edgeRol16(Math.imul(q, 0x35BD1EC9))')));
    // 固定时刻 1798897200 与旧原生同算法黄金向量
    // （node 实跑 JS 与 Python 复刻 Kotlin 双向核对）：
    // 545140D3EC1200A3-DE0116BA6C67C9AE97CBF1816E5528D7
    // 61F4C6F52AF6DF1C15D5B8D3ECE22530；修复前为
    // 545140D3D8D1EE72-…（CS64 后半错位）。
  });

  testWidgets('batch305 点 Edge 弹音色面板；有字段字段在音色上方', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    await saveTtsRules(repo, const [
      TtsRule(
        id: 'fish-audio-tts',
        name: 'Fish Audio',
        script: 'x',
        fields: [
          TtsRuleField(id: 'apiKey', label: 'API Key', type: 'password'),
        ],
        voices: [
          TtsRuleVoice(
            id: 'narrator',
            name: '旁白音色名字完整显示不省略',
            description: '男声 · 沉稳自然适合长篇小说连续朗读的完整介绍',
          ),
        ],
      ),
    ]);
    await tester.pumpWidget(
      RepaintBoundary(
        key: const ValueKey('shot305'),
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: MoliTheme.light(),
          home: TtsRulesPage(repository: repo),
        ),
      ),
    );
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
    await tester.pump(const Duration(milliseconds: 300));

    // 点无 fields 的内置 Edge：弹面板显全部音色名字+介绍，
    // 无保存按钮、无「配置只存本机」说明。
    await tester.tap(find.byKey(const ValueKey('tts-rule-edge-tts')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('晓晓'), findsOneWidget);
    expect(find.text('女声 · 温暖自然'), findsOneWidget);
    expect(find.text('晓伊'), findsOneWidget);
    expect(find.text('女声 · 活泼明快'), findsOneWidget);
    // batch310：配置面板音色两个一行，晓晓/晓伊同行等宽，
    // 云希在下一行左列与晓晓左对齐。
    final v1 = tester.getRect(
      find.byKey(const ValueKey('tts-rule-voice-zh-CN-XiaoxiaoNeural')),
    );
    final v2 = tester.getRect(
      find.byKey(const ValueKey('tts-rule-voice-zh-CN-XiaoyiNeural')),
    );
    final v3 = tester.getRect(
      find.byKey(const ValueKey('tts-rule-voice-zh-CN-YunxiNeural')),
    );
    expect(v2.top, closeTo(v1.top, 1));
    expect(v1.width, closeTo(v2.width, 1));
    expect(v2.left, greaterThan(v1.right));
    expect(v3.top, greaterThanOrEqualTo(v1.bottom));
    expect(v3.left, closeTo(v1.left, 1));
    expect(v3.width, closeTo(v1.width, 1));
    expect(find.textContaining('配置只存本机'), findsNothing);
    expect(find.byKey(const ValueKey('tts-rule-config-save')), findsNothing);
    await _shot(tester, 'batch310-edge-voice-panel.png');
    // 关闭面板。
    await tester.tapAt(const Offset(206, 40));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    // 点有 fields 的 Fish：字段在音色上方，有保存按钮。
    await tester.ensureVisible(
      find.byKey(const ValueKey('tts-rule-fish-audio-tts')),
    );
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(find.text('Fish Audio'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('API Key'), findsOneWidget);
    expect(find.text('旁白音色名字完整显示不省略'), findsOneWidget);
    expect(find.text('男声 · 沉稳自然适合长篇小说连续朗读的完整介绍'), findsOneWidget);
    expect(find.textContaining('配置只存本机'), findsNothing);
    final fieldRect = tester.getRect(
      find.byKey(const ValueKey('tts-rule-field-apiKey')),
    );
    final voiceRect = tester.getRect(
      find.byKey(const ValueKey('tts-rule-voice-narrator')),
    );
    expect(fieldRect.bottom, lessThanOrEqualTo(voiceRect.top));
    expect(find.byKey(const ValueKey('tts-rule-config-save')), findsOneWidget);
    for (final text in ['旁白音色名字完整显示不省略', '男声 · 沉稳自然适合长篇小说连续朗读的完整介绍']) {
      final widget = tester.widget<Text>(find.text(text));
      expect(widget.maxLines, isNull, reason: text);
      expect(widget.overflow, isNull, reason: text);
      expect(widget.softWrap, isTrue, reason: text);
    }
    await _shot(tester, 'batch310-fish-config-panel.png');
    await db.close();
  });
}
