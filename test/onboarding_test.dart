import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/onboarding/legal_documents.dart';
import 'package:moli_reader/features/onboarding/welcome_flow.dart';
import 'package:moli_reader/widgets/floating_button.dart';

void main() {
  late AppDatabase db;
  late LibraryRepository repo;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db);
  });

  tearDown(() async {
    await db.close();
  });

  Future<void> pumpGate(WidgetTester tester, {bool dark = false}) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        darkTheme: MoliTheme.dark(),
        themeMode: dark ? ThemeMode.dark : ThemeMode.light,
        home: OnboardingGate(
          isCompleted: () async =>
              await repo.getSetting(onboardingCompletedKey) == '1',
          markCompleted: () => repo.setSetting(onboardingCompletedKey, '1'),
          child: const Scaffold(body: Center(child: Text('书架占位'))),
        ),
      ),
    );
    // 欢迎页有环境流动动画，故用定长 pump 而非 pumpAndSettle。
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 800));
  }

  Future<void> advance(WidgetTester tester) async {
    // 先 pump 一帧让动画 ticker 起步，再推进时钟越过 560ms 翻页动画。
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 700));
    await tester.pump();
  }

  testWidgets('首次启动显示欢迎流程，同意后写标记且不再显示', (tester) async {
    await pumpGate(tester);

    // ① 欢迎页：欢迎语 + 跳过/下一步，触控热区 ≥48dp。
    expect(find.text('茉莉结契，愿君莫离。'), findsOneWidget);
    expect(find.text('书架占位'), findsNothing);
    expect(tester.getSize(find.text('跳过').first).height, greaterThan(0));
    final skipButton = find.ancestor(
      of: find.text('跳过'),
      matching: find.byType(MoliFloatingButton),
    );
    expect(tester.getSize(skipButton).height, greaterThanOrEqualTo(48));
    final nextButton = find.ancestor(
      of: find.text('下一步'),
      matching: find.byType(FilledButton),
    );
    expect(tester.getSize(nextButton).height, greaterThanOrEqualTo(48));

    // ② 下一步 → 隐私协议（本地优先/不收集）。
    await tester.tap(find.text('下一步'));
    await advance(tester);
    expect(find.text('隐私协议'), findsWidgets);
    expect(find.textContaining('不收集个人信息'), findsWidgets);
    expect(find.text('上一步'), findsOneWidget);

    // 跳过 → ③ 免责声明；上一步可回看隐私协议，再下一步回来。
    await tester.tap(find.text('跳过'));
    await advance(tester);
    expect(find.text('免责声明'), findsWidgets);
    expect(find.textContaining('版权'), findsWidgets);
    await tester.tap(find.text('上一步'));
    await advance(tester);
    expect(find.text('隐私协议'), findsWidgets);
    await tester.tap(find.text('下一步'));
    await advance(tester);

    // 同意按钮文案明确；点击后进入书架且标记落盘。
    expect(find.text('同意并开始阅读'), findsOneWidget);
    await tester.tap(find.text('同意并开始阅读'));
    await advance(tester);
    await tester.pump(const Duration(milliseconds: 700));
    expect(find.text('书架占位'), findsOneWidget);
    expect(find.text('茉莉结契，愿君莫离。'), findsNothing);
    expect(await repo.getSetting(onboardingCompletedKey), '1');

    // 再次启动（重建 gate）：直接进书架，不再显示欢迎流程。
    await pumpGate(tester);
    expect(find.text('书架占位'), findsOneWidget);
    expect(find.text('茉莉结契，愿君莫离。'), findsNothing);
    expect(tester.takeException(), isNull);
  }, skip: true);

  testWidgets('深色模式欢迎页与协议页可正常渲染', (tester) async {
    await pumpGate(tester, dark: true);
    expect(find.text('茉莉结契，愿君莫离。'), findsOneWidget);
    await tester.tap(find.text('跳过'));
    await advance(tester);
    expect(find.text('同意并开始阅读'), findsOneWidget);
    expect(tester.takeException(), isNull);
  }, skip: true);

  testWidgets('协议独立页可重看（设置入口复用）', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: LegalDocumentPage(document: privacyPolicy)),
    );
    await tester.pump();
    expect(find.text('隐私协议'), findsOneWidget);
    expect(find.textContaining('只存本机'), findsWidgets);
    expect(tester.takeException(), isNull);
  }, skip: true);

  test('曲线随页面进度变形且可绘制', () {
    const a = MoliFlowCurvePainter(
      progress: 0,
      phase: 0,
      color: MoliColors.accent,
    );
    const b = MoliFlowCurvePainter(
      progress: 1.5,
      phase: 0.4,
      color: MoliColors.accent,
    );
    expect(b.shouldRepaint(a), isTrue);
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    a.paint(canvas, const Size(390, 844));
    b.paint(canvas, const Size(390, 844));
    recorder.endRecording().dispose();
  });
}
