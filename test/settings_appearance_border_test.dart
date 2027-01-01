import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/core/liquid_glass.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/library/settings_screen.dart';

/// 设置页外观三段切换边框闪色回归。
///
/// 两次真机反馈、两个脱节源：
/// 1. Material 自带 200ms 形状动画把边框色在 accent/hairline
///    之间补间，与全局 250ms AnimatedTheme 淡入淡出不同步，
///    失去选中的药丸边框一瞬变色。
/// 2. 把药丸颜色钉死终点色后，跟随系统 <-> 黑夜 时中间的
///    「白天」边框第一帧就跳到终点 hairline，而它所在的卡片
///    还在淡入淡出：深边框压白卡（或浅边框压深卡）闪一下。
///
/// 正确做法：药丸读环境插值语义色，与卡片边框同为一条
/// hairline、同步漂移，对比度不尖峰；Material 形状补间保持
/// 关闭。下面逐帧采样跟随 -> 黑夜 -> 跟随（平台为白天），
/// 断言每个采样帧三药丸边框/填充与环境语义色、卡片边框
/// 严格同步。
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
    // Platform is in daytime, so 跟随系统 resolves to light —
    // the exact setup of the device report.
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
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

  // batch202: pill material moved to MoliGlassSurface
  // (fallback = original solid colours when glass is off);
  // the inner Material stays transparent with no shape tween.
  MoliGlassSurface pill(WidgetTester tester, String label) {
    final finder = find.ancestor(
      of: find.text(label),
      matching: find.byType(MoliGlassSurface),
    );
    return tester.widget<MoliGlassSurface>(finder.first);
  }

  Material pillMaterial(WidgetTester tester, String label) {
    final finder = find.ancestor(
      of: find.text(label),
      matching: find.byType(Material),
    );
    return tester.widget<Material>(finder.first);
  }

  Color borderOf(WidgetTester tester, String label) =>
      pill(tester, label).fallbackBorder!;

  /// The appearance group card's border colour — the surface the
  /// pills sit on, itself riding the AnimatedTheme cross-fade.
  Color cardBorderOf(WidgetTester tester) {
    // Ancestor glass surfaces: pill first, group card second.
    final finder = find.ancestor(
      of: find.text('白天'),
      matching: find.byType(MoliGlassSurface),
    );
    final surfaces = finder
        .evaluate()
        .map((e) => e.widget as MoliGlassSurface)
        .toList();
    if (surfaces.length >= 2) return surfaces[1].fallbackBorder!;
    fail('appearance group card not found');
  }

  /// Every pill colour must equal the ambient interpolated
  /// semantic colour at this frame, and the unselected border
  /// must equal the card border it sits on — no frame where the
  /// middle pill's border is at an endpoint the card has not
  /// reached yet.
  void expectSynced(WidgetTester tester, {required String selected}) {
    final semantic = MoliSemanticColors.of(tester.element(find.text('白天')));
    for (final label in ['跟随系统', '白天', '黑夜']) {
      expect(
        borderOf(tester, label),
        label == selected ? semantic.accent : semantic.hairline,
        reason: '$label 边框应与环境语义色同步',
      );
      expect(
        pillMaterial(tester, label).animationDuration,
        Duration.zero,
        reason: '$label 不应有 Material 形状补间动画',
      );
    }
    expect(pill(tester, selected).fallbackColor, semantic.accentSoft);
    if (selected != '白天') {
      expect(
        borderOf(tester, '白天'),
        cardBorderOf(tester),
        reason: '白天边框应与卡片边框同色同步，不抢跑终点色',
      );
    }
  }

  testWidgets('跟随<->黑夜逐帧边框与卡片同步不闪', (tester) async {
    await pumpSettings(tester);
    expectSynced(tester, selected: '跟随系统');
    expect(borderOf(tester, '白天'), MoliSemanticColors.light.hairline);

    // 跟随系统 (light) -> 黑夜： the reported flash. Sample the
    // first frame and through the 250ms cross-fade.
    await tester.tap(find.text('黑夜'));
    await tester.pump();
    expectSynced(tester, selected: '黑夜');
    for (final step in [16, 50, 60, 60, 60]) {
      await tester.pump(Duration(milliseconds: step));
      expectSynced(tester, selected: '黑夜');
    }
    await tester.pumpAndSettle();
    expectSynced(tester, selected: '黑夜');
    expect(borderOf(tester, '白天'), MoliSemanticColors.dark.hairline);

    // 黑夜 -> 跟随系统 (light): reverse flash, same sampling.
    await tester.tap(find.text('跟随系统'));
    await tester.pump();
    expectSynced(tester, selected: '跟随系统');
    for (final step in [16, 50, 60, 60, 60]) {
      await tester.pump(Duration(milliseconds: step));
      expectSynced(tester, selected: '跟随系统');
    }
    await tester.pumpAndSettle();
    expectSynced(tester, selected: '跟随系统');
    expect(borderOf(tester, '白天'), MoliSemanticColors.light.hairline);
    expect(tester.takeException(), isNull);
  });

  testWidgets('白天<->黑夜与同亮度切换边框同步', (tester) async {
    await pumpSettings(tester);

    await tester.tap(find.text('白天'));
    await tester.pump();
    expectSynced(tester, selected: '白天');
    await tester.pump(const Duration(milliseconds: 100));
    expectSynced(tester, selected: '白天');
    await tester.pumpAndSettle();

    await tester.tap(find.text('黑夜'));
    await tester.pump();
    expectSynced(tester, selected: '黑夜');
    await tester.pump(const Duration(milliseconds: 60));
    expectSynced(tester, selected: '黑夜');
    await tester.pump(const Duration(milliseconds: 120));
    expectSynced(tester, selected: '黑夜');
    await tester.pumpAndSettle();
    expect(borderOf(tester, '跟随系统'), MoliSemanticColors.dark.hairline);
    expect(tester.takeException(), isNull);
  });
}
