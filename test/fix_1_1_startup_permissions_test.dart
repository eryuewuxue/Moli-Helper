import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/onboarding/welcome_flow.dart';

void main() {
  late AppDatabase db;
  late LibraryRepository repo;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db);
  });

  tearDown(() => db.close());

  Future<void> advance(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 700));
    await tester.pump();
  }

  Future<void> pumpGate(
    WidgetTester tester, {
    required Future<void> Function() requestPermissions,
  }) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: OnboardingGate(
          isCompleted: () async =>
              await repo.getSetting(onboardingCompletedKey) == '1',
          markCompleted: () => repo.setSetting(onboardingCompletedKey, '1'),
          requestPermissions: requestPermissions,
          child: const Scaffold(body: Center(child: Text('书架占位'))),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 800));
  }

  testWidgets('入口按钮点击后才申请权限，等系统回答后进入书架', (tester) async {
    final answer = Completer<void>();
    var requests = 0;
    await pumpGate(
      tester,
      requestPermissions: () {
        requests++;
        return answer.future;
      },
    );

    expect(find.text('书架占位'), findsNothing);
    expect(requests, 0);
    await tester.tap(find.text('跳过'));
    await advance(tester);
    expect(find.text('同意并进入茉莉'), findsOneWidget);
    expect(requests, 0);
    expect(await repo.getSetting(onboardingCompletedKey), isNull);

    await tester.tap(find.text('同意并进入茉莉'));
    await tester.pump();
    expect(requests, 1);
    // The system dialog is still waiting: the shelf and completed marker
    // must not appear ahead of its answer.
    expect(find.text('书架占位'), findsNothing);
    expect(await repo.getSetting(onboardingCompletedKey), isNull);

    answer.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 700));
    expect(find.text('书架占位'), findsOneWidget);
    expect(await repo.getSetting(onboardingCompletedKey), '1');
    expect(tester.takeException(), isNull);
  });

  testWidgets('拒绝权限也不阻断进入，后续启动不再重复申请', (tester) async {
    var requests = 0;
    Future<void> answerDenied() async {
      requests++;
      // The native bridge returns normally for both allow and deny.
    }

    await pumpGate(tester, requestPermissions: answerDenied);
    await tester.tap(find.text('跳过'));
    await advance(tester);
    await tester.tap(find.text('同意并进入茉莉'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 700));

    expect(requests, 1);
    expect(find.text('书架占位'), findsOneWidget);
    expect(await repo.getSetting(onboardingCompletedKey), '1');

    // Rebuilding the gate reads the completed marker and never asks again.
    await pumpGate(tester, requestPermissions: answerDenied);
    expect(find.text('书架占位'), findsOneWidget);
    expect(requests, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('权限桥接异常不会把用户困在欢迎页', (tester) async {
    var requests = 0;
    await pumpGate(
      tester,
      requestPermissions: () async {
        requests++;
        throw StateError('permission bridge unavailable');
      },
    );
    await tester.tap(find.text('跳过'));
    await advance(tester);
    await tester.tap(find.text('同意并进入茉莉'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 700));

    expect(requests, 1);
    expect(find.text('书架占位'), findsOneWidget);
    expect(await repo.getSetting(onboardingCompletedKey), '1');
    expect(tester.takeException(), isNull);
  });
}
