// batch295：Fish 配置面板只留 API Key + 模型 + 保存，无音色 ID、无音色 chips。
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Fish 沙盒提取：面板字段只剩两项', () async {
    final script = File(
      '/home/hatch/workspace/your_files/extensions/fish-audio-tts.js',
    ).readAsStringSync();
    final rule = await parseTtsRuleImport(script);
    expect(rule.fields.map((f) => f.id), ['apiKey', 'model']);
    expect(rule.fields.last.defaultValue, 's3-pro-free');
    expect(rule.fields.last.options, [
      's3-pro-free',
      's3-pro',
      's2.1-pro',
      's2-pro',
      'drama-3',
    ]);
    expect(rule.voices.map((v) => v.name), ['旁白', '男声', '女声', '御姐']);
  });

  testWidgets('配置面板无音色 ID 无音色列表', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    const rule = TtsRule(
      id: 'fish-audio-tts',
      name: 'Fish Audio',
      script: 'x',
      fields: [
        TtsRuleField(id: 'apiKey', label: 'API Key', type: 'password'),
        TtsRuleField(
          id: 'model',
          label: '模型',
          type: 'select',
          defaultValue: 's3-pro-free',
          options: ['s3-pro-free', 's3-pro'],
        ),
      ],
      voices: [TtsRuleVoice(id: 'v1', name: '旁白', role: 'narrator')],
    );
    await saveTtsRules(repo, [rule]);

    await tester.pumpWidget(
      RepaintBoundary(
        key: const ValueKey('shot'),
        child: MaterialApp(
          theme: MoliTheme.light(),
          home: TtsRulesPage(repository: repo),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('Fish Audio'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));

    expect(find.byKey(const ValueKey('tts-rule-field-apiKey')), findsOneWidget);
    expect(find.byKey(const ValueKey('tts-rule-field-model')), findsOneWidget);
    expect(find.text('保存配置'), findsOneWidget);
    expect(find.textContaining('音色 ID'), findsNothing);
    expect(find.text('音色'), findsNothing);
    expect(find.byType(Chip), findsNothing);

    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      const dir = '/home/hatch/workspace/your_files/screenshots';
      await Directory(dir).create(recursive: true);
      await File('$dir/batch295-fish-config.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });
    await db.close();
  });
}
