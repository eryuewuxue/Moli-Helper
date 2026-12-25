import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/onboarding/welcome_flow.dart';

/// 欢迎页去门：同意直接进书架，不申请通知权限、不设文件夹门。
/// 旧通道 startup_permissions / folder_access 已删除——这里给
/// 它们装上计数 mock，断言全程零调用。
void main() {
  late AppDatabase db;
  late LibraryRepository repo;
  late List<String> legacyCalls;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db);
    legacyCalls = [];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    for (final name in [
      'com.moli.reader/startup_permissions',
      'com.moli.reader/folder_access',
    ]) {
      messenger.setMockMethodCallHandler(MethodChannel(name), (call) async {
        legacyCalls.add('$name/${call.method}');
        return null;
      });
    }
  });

  tearDown(() async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    for (final name in [
      'com.moli.reader/startup_permissions',
      'com.moli.reader/folder_access',
    ]) {
      messenger.setMockMethodCallHandler(MethodChannel(name), null);
    }
    await db.close();
  });

  Future<void> advance(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 700));
    await tester.pump();
  }

  Future<void> pumpGate(WidgetTester tester) async {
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
          child: const Scaffold(body: Center(child: Text('书架占位'))),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 800));
  }

  testWidgets('同意直接进入书架，全程不申请任何权限', (tester) async {
    await pumpGate(tester);
    expect(find.text('书架占位'), findsNothing);

    await tester.tap(find.text('跳过'));
    await advance(tester);
    expect(find.text('同意并进入茉莉'), findsOneWidget);
    expect(await repo.getSetting(onboardingCompletedKey), isNull);

    await tester.tap(find.text('同意并进入茉莉'));
    await advance(tester);
    expect(find.text('书架占位'), findsOneWidget);
    expect(await repo.getSetting(onboardingCompletedKey), '1');
    expect(legacyCalls, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('已同意的后续启动直接进书架，不复查文件夹授权', (tester) async {
    await repo.setSetting(onboardingCompletedKey, '1');
    await pumpGate(tester);
    expect(find.text('书架占位'), findsOneWidget);
    expect(legacyCalls, isEmpty);
    expect(tester.takeException(), isNull);
  });
}
