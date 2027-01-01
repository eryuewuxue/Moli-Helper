// batch202：全局 Clear Liquid Glass 液态玻璃系统。
// 统一材质/参数/开关实时生效与持久化、共用组件继承、
// 多页面截图（设置页/宝藏/阅读器/音频/视频/抽屉弹窗，开/关对比）。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/core/liquid_glass.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/library/liquid_glass_settings.dart';
import 'package:moli_reader/widgets/floating_button.dart';
import 'package:moli_reader/widgets/moli_bottom_bar.dart';
import 'package:moli_reader/widgets/moli_group_row.dart';
import 'package:moli_reader/widgets/moli_sheet.dart';

const _outDir = '/home/hatch/workspace/your_files/screenshots';

Future<void> _shot(WidgetTester tester, String key, String file) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(ValueKey(key)),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    final dir = Directory(_outDir);
    await dir.create(recursive: true);
    await File('${dir.path}/$file').writeAsBytes(bytes!.buffer.asUint8List());
  });
}

void _view(WidgetTester tester) {
  tester.view.physicalSize = const Size(412 * 2, 915 * 2);
  tester.view.devicePixelRatio = 2;
  addTearDown(tester.view.reset);
}

Widget _app(Widget home, {bool dark = false}) {
  final glass = MoliLiquidGlass.config.value;
  return MaterialApp(
    theme: dark ? MoliTheme.dark(glass: glass) : MoliTheme.light(glass: glass),
    home: home,
  );
}

void main() {
  tearDown(() => MoliLiquidGlass.setConfig(const MoliGlassConfig()));

  test('参数编解码往返与范围钳制', () {
    const config = MoliGlassConfig(
      enabled: true,
      intensity: 0.8,
      gloss: 0.4,
      edgeHighlight: 0.9,
      blur: 0.3,
      dynamicLight: false,
    );
    expect(MoliGlassConfig.decode(config.encode()), config);
    expect(MoliGlassConfig.decode(null).enabled, isFalse);
    expect(MoliGlassConfig.decode('garbage').enabled, isFalse);
    expect(config.copyWith(intensity: 2).intensity, 1);
    expect(config.copyWith(blur: -1).blur, 0);
  });

  test('模糊上限：小面积封顶、抽屉更低、关/降级为零', () {
    const on = MoliGlassConfig(enabled: true, blur: 1);
    final glass = const MoliGlassTheme(
      config: on,
      brightness: Brightness.light,
    );
    expect(glass.blurSigmaFor(MoliGlassStrength.floating), 10);
    expect(glass.blurSigmaFor(MoliGlassStrength.overlay), 6);
    expect(glass.blurSigmaFor(MoliGlassStrength.floating, reduced: true), 0);
    const off = MoliGlassTheme(
      config: MoliGlassConfig(blur: 1),
      brightness: Brightness.light,
    );
    expect(off.blurSigmaFor(MoliGlassStrength.floating), 0);
    // 强度越高越不透明，抽屉始终比控件更实（可读性）。
    expect(
      glass.alphaFor(MoliGlassStrength.overlay),
      greaterThan(glass.alphaFor(MoliGlassStrength.control)),
    );
  });

  testWidgets('关=原实色无模糊层；开=渐变玻璃+小面积模糊；模糊0无模糊层', (tester) async {
    _view(tester);
    Widget scene() => _app(
      const Scaffold(
        body: Center(
          child: MoliGlassSurface(
            fallbackColor: Colors.white,
            fallbackBorder: Colors.grey,
            interactive: true,
            child: SizedBox(
              width: 200,
              height: 56,
              child: Center(child: Text('玻璃胶囊')),
            ),
          ),
        ),
      ),
    );
    MoliLiquidGlass.setConfig(const MoliGlassConfig());
    await tester.pumpWidget(scene());
    expect(find.byType(BackdropFilter), findsNothing);
    expect(
      find.descendant(
        of: find.byType(MoliGlassSurface),
        matching: find.byType(CustomPaint),
      ),
      findsNothing,
    );

    MoliLiquidGlass.setConfig(const MoliGlassConfig(enabled: true, blur: 0.5));
    await tester.pumpWidget(scene());
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(BackdropFilter), findsOneWidget);
    // batch204: press is Transform around cached child, no AnimatedScale rebuild.
    expect(find.byType(Transform), findsWidgets);

    // 模糊 0 = 纯清透；动态光效关 = 无按压动画层。
    MoliLiquidGlass.setConfig(
      const MoliGlassConfig(enabled: true, blur: 0, dynamicLight: false),
    );
    await tester.pumpWidget(scene());
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(BackdropFilter), findsNothing);
    expect(find.byType(AnimatedScale), findsNothing);
  });

  testWidgets('设置页：开关/四滑杆/动态光效实时生效并持久化 + 截图', (tester) async {
    _view(tester);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = LibraryRepository(db);
    MoliLiquidGlass.setConfig(const MoliGlassConfig(enabled: true));
    await tester.pumpWidget(
      _app(
        RepaintBoundary(
          key: const ValueKey('shot202-settings'),
          child: LiquidGlassSettingsPage(repository: repo),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('液态玻璃'), findsWidgets);
    expect(find.text('玻璃强度'), findsOneWidget);
    expect(find.text('光泽强度'), findsOneWidget);
    expect(find.text('边缘高光'), findsOneWidget);
    expect(find.text('模糊程度'), findsOneWidget);
    expect(find.text('动态光效'), findsOneWidget);
    expect(find.byKey(const ValueKey('liquid-glass-preview')), findsOneWidget);
    await _shot(tester, 'shot202-settings', 'batch202-glass-settings.png');

    // 拖玻璃强度滑杆：实时改 config。
    final slider = find.descendant(
      of: find.byKey(const ValueKey('liquid-glass-intensity')),
      matching: find.byType(Slider),
    );
    await tester.drag(slider, const Offset(60, 0));
    await tester.pump();
    expect(MoliLiquidGlass.config.value.intensity, greaterThan(0.65));

    // 关总开关：恢复原材质并持久化。
    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('liquid-glass-switch')),
        matching: find.byType(Switch),
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));
    expect(MoliLiquidGlass.config.value.enabled, isFalse);
    final stored = await repo.getSetting(MoliLiquidGlass.settingKey);
    expect(MoliGlassConfig.decode(stored).enabled, isFalse);
    expect(find.text('原材质'), findsOneWidget);
  });

  testWidgets('宝藏页开/关对比截图（共用组件继承）', (tester) async {
    _view(tester);
    Widget scene(String key, {bool dark = false}) => _app(
      RepaintBoundary(
        key: ValueKey(key),
        child: Scaffold(
          body: Stack(
            children: [
              ListView(
                padding: const EdgeInsets.fromLTRB(20, 84, 20, 120),
                children: [
                  const Text(
                    '我的宝藏',
                    style: TextStyle(fontSize: 31, fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 16),
                  MoliGroupRow(
                    entries: const [
                      MoliGroupEntry(
                        key: 'all',
                        label: '全部',
                        count: 12,
                        icon: Icons.grid_view_rounded,
                        fixed: true,
                      ),
                      MoliGroupEntry(
                        key: 'book',
                        label: '小说',
                        count: 8,
                        icon: Icons.menu_book_rounded,
                        fixed: true,
                      ),
                      MoliGroupEntry(
                        key: 'comic',
                        label: '漫画',
                        count: 4,
                        icon: Icons.photo_library_outlined,
                        fixed: true,
                      ),
                    ],
                    selectedKey: 'all',
                    onSelect: (_) {},
                    pillKeyOf: (e) => ValueKey('pill-${e.key}'),
                  ),
                  const SizedBox(height: 20),
                  GridView.count(
                    crossAxisCount: 3,
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    mainAxisSpacing: 16,
                    crossAxisSpacing: 16,
                    childAspectRatio: 0.62,
                    children: [
                      for (final (color, title) in [
                        (const Color(0xFF3E7CB1), '十日终焉'),
                        (const Color(0xFFE07A5F), '长夜余火'),
                        (const Color(0xFF81B29A), '山海经'),
                        (const Color(0xFF3D405B), '夜航船'),
                        (const Color(0xFFF2CC8F), '人间词话'),
                        (const Color(0xFF9B5DE5), '星尘集'),
                      ])
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              child: Container(
                                decoration: BoxDecoration(
                                  color: color,
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                alignment: Alignment.center,
                                child: Text(
                                  title.characters.first,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 30,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(title, maxLines: 1),
                          ],
                        ),
                    ],
                  ),
                ],
              ),
              Positioned(
                left: 14,
                right: 14,
                top: 14,
                child: Row(
                  children: [
                    const Expanded(
                      child: MoliFloatingCapsule(
                        alignment: Alignment.center,
                        child: Text(
                          '茉莉助手',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    MoliFloatingButton(
                      icon: Icons.search_rounded,
                      tooltip: '搜索',
                      onPressed: () {},
                    ),
                  ],
                ),
              ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 8,
                child: MoliBottomBar(
                  items: [
                    MoliBottomBarItem(
                      icon: Icons.auto_stories_rounded,
                      label: '宝藏',
                      selected: true,
                      onTap: () {},
                    ),
                    MoliBottomBarItem(
                      icon: Icons.extension_outlined,
                      label: '扩展',
                      onTap: () {},
                    ),
                    MoliBottomBarItem(
                      icon: Icons.bolt_rounded,
                      label: '扩展+',
                      onTap: () {},
                    ),
                    MoliBottomBarItem(
                      icon: Icons.bar_chart_rounded,
                      label: '统计',
                      onTap: () {},
                    ),
                    MoliBottomBarItem(
                      icon: Icons.settings_outlined,
                      label: '设置',
                      onTap: () {},
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
      dark: dark,
    );

    MoliLiquidGlass.setConfig(const MoliGlassConfig(enabled: true));
    await tester.pumpWidget(scene('shot202-treasure-on'));
    await tester.pump(const Duration(milliseconds: 400));
    await _shot(
      tester,
      'shot202-treasure-on',
      'batch202-glass-treasure-on.png',
    );

    MoliLiquidGlass.setConfig(const MoliGlassConfig());
    await tester.pumpWidget(scene('shot202-treasure-off'));
    await tester.pump(const Duration(milliseconds: 400));
    await _shot(
      tester,
      'shot202-treasure-off',
      'batch202-glass-treasure-off.png',
    );

    MoliLiquidGlass.setConfig(const MoliGlassConfig(enabled: true));
    await tester.pumpWidget(scene('shot202-treasure-dark', dark: true));
    await tester.pumpAndSettle();
    await _shot(
      tester,
      'shot202-treasure-dark',
      'batch202-glass-treasure-dark.png',
    );
  });

  testWidgets('阅读器/音频/视频/抽屉弹窗截图', (tester) async {
    _view(tester);
    MoliLiquidGlass.setConfig(const MoliGlassConfig(enabled: true));

    // 阅读器菜单：正文保持清晰，控件玻璃。
    await tester.pumpWidget(
      _app(
        RepaintBoundary(
          key: const ValueKey('shot202-reader'),
          child: Scaffold(
            backgroundColor: const Color(0xFFF7F3EA),
            body: Stack(
              children: [
                const Padding(
                  padding: EdgeInsets.fromLTRB(28, 120, 28, 160),
                  child: Text(
                    '第一章  天地玄黄\n\n'
                    '宇宙洪荒，日月盈昃，辰宿列张，寒来暑往，秋收冬藏。'
                    '闰余成岁，律吕调阳，云腾致雨，露结为霜。'
                    '金生丽水，玉出昆冈，剑号巨阙，珠称夜光。',
                    style: TextStyle(fontSize: 19, height: 1.9),
                  ),
                ),
                Positioned(
                  left: 14,
                  right: 14,
                  top: 14,
                  child: Row(
                    children: [
                      MoliFloatingButton(
                        icon: Icons.arrow_back_rounded,
                        tooltip: '返回',
                        onPressed: () {},
                        background: const Color(0xFFFFFCF4),
                      ),
                      const SizedBox(width: 8),
                      const Expanded(
                        child: MoliFloatingCapsule(
                          alignment: Alignment.center,
                          background: Color(0xFFFFFCF4),
                          child: Text(
                            '千字文 · 第一章',
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      MoliFloatingButton(
                        icon: Icons.more_vert_rounded,
                        tooltip: '更多',
                        onPressed: () {},
                        background: const Color(0xFFFFFCF4),
                      ),
                    ],
                  ),
                ),
                Positioned(
                  right: 16,
                  bottom: 190,
                  child: Column(
                    children: [
                      for (final (icon, label) in [
                        (Icons.search_rounded, '搜索'),
                        (Icons.record_voice_over_rounded, '朗读'),
                      ]) ...[
                        MoliGlassSurface(
                          strength: MoliGlassStrength.floating,
                          fallbackColor: const Color(0xFFFFFCF4),
                          baseColor: const Color(0xFFFFFCF4),
                          interactive: true,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 12,
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(icon, size: 19),
                                const SizedBox(width: 5),
                                Text(
                                  label,
                                  style: const TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(height: 8),
                      ],
                    ],
                  ),
                ),
                Positioned(
                  left: 16,
                  right: 16,
                  bottom: 16,
                  child: Column(
                    children: [
                      MoliGlassSurface(
                        strength: MoliGlassStrength.floating,
                        borderRadius: BorderRadius.circular(24),
                        fallbackColor: const Color(0xFFFFFCF4),
                        baseColor: const Color(0xFFFFFCF4),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 14),
                          child: Row(
                            children: [
                              const Text('上一章'),
                              Expanded(
                                child: Slider(value: 0.35, onChanged: (_) {}),
                              ),
                              const Text('下一章'),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: 6),
                      MoliBottomBar(
                        items: [
                          for (final (icon, label) in [
                            (Icons.format_list_bulleted_rounded, '目录'),
                            (Icons.text_fields_rounded, '界面'),
                            (Icons.swap_horiz_rounded, '换源'),
                            (Icons.dark_mode_outlined, '日夜'),
                            (Icons.settings_outlined, '设置'),
                          ])
                            MoliBottomBarItem(
                              icon: icon,
                              label: label,
                              onTap: () {},
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await _shot(tester, 'shot202-reader', 'batch202-glass-reader.png');

    // 音频播放器控制。
    await tester.pumpWidget(
      _app(
        RepaintBoundary(
          key: const ValueKey('shot202-audio'),
          child: Scaffold(
            body: Stack(
              children: [
                const Positioned.fill(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [Color(0xFFDCEEFF), Color(0xFFF4F8FF)],
                      ),
                    ),
                  ),
                ),
                Center(
                  child: Container(
                    width: 220,
                    height: 220,
                    decoration: BoxDecoration(
                      color: const Color(0xFF3E7CB1),
                      borderRadius: BorderRadius.circular(28),
                    ),
                    alignment: Alignment.center,
                    child: const Icon(
                      Icons.headphones_rounded,
                      color: Colors.white,
                      size: 84,
                    ),
                  ),
                ),
                Positioned(
                  left: 14,
                  right: 14,
                  top: 14,
                  child: Row(
                    children: [
                      MoliFloatingButton(
                        icon: Icons.arrow_back_rounded,
                        tooltip: '返回',
                        onPressed: () {},
                      ),
                      const SizedBox(width: 10),
                      const Expanded(
                        child: MoliFloatingCapsule(
                          alignment: Alignment.center,
                          child: Text(
                            '十日终焉 · 第1集',
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      MoliFloatingButton(
                        icon: Icons.more_vert_rounded,
                        tooltip: '更多',
                        onPressed: () {},
                      ),
                    ],
                  ),
                ),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 16,
                  child: MoliBottomBar(
                    items: [
                      for (final (icon, label) in [
                        (Icons.format_list_bulleted_rounded, '目录'),
                        (Icons.timer_outlined, '定时'),
                        (Icons.swap_horiz_rounded, '换源'),
                        (Icons.dark_mode_outlined, '日夜'),
                        (Icons.speed_rounded, '倍速'),
                      ])
                        MoliBottomBarItem(
                          icon: icon,
                          label: label,
                          onTap: () {},
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await _shot(tester, 'shot202-audio', 'batch202-glass-audio.png');

    // 视频：画面不玻璃化，提示胶囊 + 黑底抽屉玻璃。
    await tester.pumpWidget(
      _app(
        RepaintBoundary(
          key: const ValueKey('shot202-video'),
          child: Scaffold(
            backgroundColor: Colors.black,
            body: Stack(
              children: [
                const Positioned.fill(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [Color(0xFF1E3A5F), Color(0xFF0F766E)],
                      ),
                    ),
                  ),
                ),
                const Center(
                  child: Icon(
                    Icons.play_circle_fill_rounded,
                    color: Colors.white,
                    size: 84,
                  ),
                ),
                const Positioned(
                  top: 120,
                  left: 0,
                  right: 0,
                  child: Center(
                    child: MoliGlassSurface(
                      strength: MoliGlassStrength.floating,
                      fallbackColor: Colors.transparent,
                      baseColor: Colors.black,
                      darkOverride: true,
                      shadow: false,
                      child: Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 7,
                        ),
                        child: Text(
                          '2.0× 快进中',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                Positioned(
                  left: 10,
                  right: 10,
                  bottom: 10,
                  child: MoliGlassSurface(
                    strength: MoliGlassStrength.overlay,
                    borderRadius: BorderRadius.circular(30),
                    fallbackColor: Colors.black,
                    fallbackBorder: Colors.white24,
                    baseColor: Colors.black,
                    darkOverride: true,
                    child: const Padding(
                      padding: EdgeInsets.fromLTRB(24, 20, 24, 24),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            '倍速',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 18,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          SizedBox(height: 14),
                          Wrap(
                            spacing: 10,
                            children: [
                              Chip(label: Text('0.75×')),
                              Chip(label: Text('1.0×')),
                              Chip(label: Text('1.5×')),
                              Chip(label: Text('2.0×')),
                              Chip(label: Text('3.0×')),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        dark: true,
      ),
    );
    await tester.pumpAndSettle();
    await _shot(tester, 'shot202-video', 'batch202-glass-video.png');

    // 抽屉 + 弹窗（主题层继承）。
    await tester.pumpWidget(
      _app(
        RepaintBoundary(
          key: const ValueKey('shot202-sheet'),
          child: Scaffold(
            body: Stack(
              children: [
                const Positioned.fill(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [Color(0xFFB9D9FF), Color(0xFFF4F8FF)],
                      ),
                    ),
                  ),
                ),
                const Center(
                  child: AlertDialog(
                    title: Text('删除这本书？'),
                    content: Text('阅读进度、书签与划线会一并删除。'),
                    actions: [
                      TextButton(onPressed: null, child: Text('取消')),
                      FilledButton(onPressed: null, child: Text('删除')),
                    ],
                  ),
                ),
                Positioned(
                  left: 10,
                  right: 10,
                  bottom: 10,
                  child: MoliGlassSurface(
                    strength: MoliGlassStrength.overlay,
                    borderRadius: BorderRadius.circular(30),
                    fallbackColor: Colors.white,
                    child: MoliMenuSheet(
                      title: '更多功能',
                      items: [
                        MoliMenuItem(
                          icon: Icons.bookmark_border_rounded,
                          label: '加入书签',
                          onTap: () {},
                        ),
                        MoliMenuItem(
                          icon: Icons.share_outlined,
                          label: '分享',
                          selected: true,
                          onTap: () {},
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await _shot(tester, 'shot202-sheet', 'batch202-glass-sheet-dialog.png');
  });

  testWidgets('性能粗测：60 个玻璃胶囊构建+绘制耗时', (tester) async {
    _view(tester);
    MoliLiquidGlass.setConfig(const MoliGlassConfig(enabled: true));
    final watch = Stopwatch()..start();
    await tester.pumpWidget(
      _app(
        Scaffold(
          body: SingleChildScrollView(
            child: GridView.count(
              crossAxisCount: 4,
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              children: [
                for (var i = 0; i < 60; i++)
                  const Padding(
                    padding: EdgeInsets.all(6),
                    child: MoliGlassSurface(
                      strength: MoliGlassStrength.control,
                      fallbackColor: Colors.white,
                      child: Center(child: Text('玻璃')),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    watch.stop();
    // ignore: avoid_print
    print(
      'batch202 glass 60 surfaces build+paint: ${watch.elapsedMilliseconds}ms',
    );
    expect(watch.elapsedMilliseconds, lessThan(3000));
    expect(find.byType(MoliGlassSurface), findsNWidgets(60));
  });
}
