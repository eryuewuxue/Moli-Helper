import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/library/settings_screen.dart';

/// 设置页外观三段切换边框闪色回归：切换时选中/未选中边框必须
/// 第一帧就落到终点色并保持稳定，不随全局 250ms AnimatedTheme
/// 淡入淡出漂移中间色，也不被 Material 自带 200ms 形状动画
/// 把边框色在 accent/hairline 之间补间。
void main() {
  late AppDatabase db;
  late LibraryRepository repo;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db);
    MoliAppearance.mode.value = MoliAppearanceMode.system;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('com.moli.reader/import_dir'),
          (call) async => null,
        );
  });

  tearDown(() async {
    MoliAppearance.mode.value = MoliAppearanceMode.system;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('com.moli.reader/import_dir'),
          null,
        );
    await db.close();
  });

  Future<void> pumpSettings(WidgetTester tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    // Mirror MoliApp wiring: mode drives themeMode and the whole
    // app cross-fades over 250ms.
    await tester.pumpWidget(
      ValueListenableBuilder<MoliAppearanceMode>(
        valueListenable: MoliAppearance.mode,
        builder: (context, mode, _) => MaterialApp(
          theme: MoliTheme.light(),
          darkTheme: MoliTheme.dark(),
          themeMode: mode.themeMode,
          themeAnimationDuration: const Duration(milliseconds: 250),
          home: Scaffold(body: SettingsScreen(repository: repo)),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  Material pill(WidgetTester tester, String label) {
    final finder = find.ancestor(
      of: find.text(label),
      matching: find.byType(Material),
    );
    return tester.widget<Material>(finder.first);
  }

  Color borderOf(WidgetTester tester, String label) =>
      (pill(tester, label).shape! as StadiumBorder).side.color;

  void expectBorders(
    WidgetTester tester, {
    required MoliSemanticColors semantic,
    required String selected,
  }) {
    for (final label in ['跟随系统', '白天', '黑夜']) {
      expect(
        borderOf(tester, label),
        label == selected ? semantic.accent : semantic.hairline,
        reason: '$label 边框应为终点色',
      );
      expect(
        pill(tester, label).animationDuration,
        Duration.zero,
        reason: '$label 不应有 Material 形状补间动画',
      );
    }
    expect(pill(tester, selected).color, semantic.accentSoft);
  }

  testWidgets('切换外观边框第一帧落终点色且淡入期间稳定', (tester) async {
    await pumpSettings(tester);
    // System resolves to light on the test platform.
    expectBorders(tester, semantic: MoliSemanticColors.light, selected: '跟随系统');

    await tester.tap(find.text('黑夜'));
    await tester.pump();
    expectBorders(tester, semantic: MoliSemanticColors.dark, selected: '黑夜');
    // Mid cross-fade frames: borders must not drift.
    await tester.pump(const Duration(milliseconds: 60));
    expectBorders(tester, semantic: MoliSemanticColors.dark, selected: '黑夜');
    await tester.pump(const Duration(milliseconds: 120));
    expectBorders(tester, semantic: MoliSemanticColors.dark, selected: '黑夜');
    await tester.pumpAndSettle();

    await tester.tap(find.text('白天'));
    await tester.pump();
    expectBorders(tester, semantic: MoliSemanticColors.light, selected: '白天');
    await tester.pump(const Duration(milliseconds: 100));
    expectBorders(tester, semantic: MoliSemanticColors.light, selected: '白天');
    await tester.pumpAndSettle();

    // Same-brightness switch （白天 -> 跟随系统）: no theme change,
    // borders still snap with no intermediate morph.
    await tester.tap(find.text('跟随系统'));
    await tester.pump();
    expectBorders(tester, semantic: MoliSemanticColors.light, selected: '跟随系统');
    await tester.pump(const Duration(milliseconds: 100));
    expectBorders(tester, semantic: MoliSemanticColors.light, selected: '跟随系统');
    expect(tester.takeException(), isNull);
  });
}
