// batch250：面板组件高度自定义。
// 新增 rating/stars、slider/range、chips、segmented（有值，
// 进 values/filters 持久化口径同现有字段）与 image、
// text-block/display、progress（展示无值，不进 values）；
// 通用样式 color/background/radius/align/fontSize/bold 作用于
// label/button/新组件，颜色容错解析（色名/#hex/rgb/rgba/整数）。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/extensions/extension_panels.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';

ExtensionPanelField field(Map<String, dynamic> json) =>
    ExtensionPanelField.tryFromJson(json)!;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('别名归一与无值口径：展示组件不进 values', () {
    expect(field({'id': 'a', 'type': 'stars'}).type, 'rating');
    expect(field({'id': 'a', 'type': 'range'}).type, 'slider');
    expect(field({'id': 'a', 'type': 'display'}).type, 'text-block');
    final fields = ExtensionPanelField.parseList([
      {'id': 'score', 'type': 'rating'},
      {'id': 'vol', 'type': 'slider'},
      {
        'id': 'tags',
        'type': 'chips',
        'options': ['玄幻', '都市'],
      },
      {
        'id': 'mode',
        'type': 'segmented',
        'options': ['全部', '连载'],
      },
      {'id': 'pic', 'type': 'image', 'url': 'https://x/y.png'},
      {'id': 'note', 'type': 'text-block', 'text': '说明'},
      {'id': 'bar', 'type': 'progress', 'percent': 40},
      {'id': 'btn', 'type': 'button', 'title': '按钮'},
      {'id': 'lab', 'type': 'label', 'title': '标题'},
    ]);
    final defaults = ExtensionPanelField.defaultValues(fields);
    expect(defaults.keys, {'score', 'vol', 'tags', 'mode'});
    expect(defaults['score'], 0);
    expect(defaults['vol'], 0);
    expect(defaults['tags'], <String>[]);
    expect(defaults['mode'], '全部');
    // reconcile 同口径：无值组件不回填。
    final reconciled = ExtensionPanelField.reconcile(fields, {
      'pic': 'x',
      'bar': 9,
      'score': 3,
    });
    expect(reconciled.keys, {'score', 'vol', 'tags', 'mode'});
    expect(reconciled['score'], 3);
  });

  test('rating/slider 默认值钳制吸附，字符串存值容错', () {
    expect(field({'id': 'r', 'type': 'rating', 'default': 9}).initialValue, 5);
    expect(
      field({'id': 'r', 'type': 'rating', 'default': '3.5', 'step': 0.5})
          .initialValue,
      3.5,
    );
    expect(
      field({'id': 'r', 'type': 'rating', 'max': 10, 'default': 8})
          .initialValue,
      8,
    );
    final slider = field({
      'id': 's',
      'type': 'slider',
      'min': 10,
      'max': 50,
      'step': 5,
    });
    expect(slider.initialValue, 10);
    expect(slider.normalizeNumber(37), 35);
    expect(slider.normalizeNumber(999), 50);
    expect(slider.normalizeNumber(10.4), 10);
    // max<=min 不崩：上限抬到 min+1。
    final broken = field({'id': 's', 'type': 'slider', 'min': 5, 'max': 5});
    expect(broken.maxValue, 6);
    // reconcile：数字字符串解析、坏值回默认、不留字符串。
    final fields = [
      field({'id': 'r', 'type': 'rating', 'default': 2}),
      field({'id': 's', 'type': 'slider', 'min': 0, 'max': 100, 'step': 10}),
    ];
    final out = ExtensionPanelField.reconcile(fields, {'r': '4', 's': '37'});
    expect(out, {'r': 4, 's': 40});
    expect(ExtensionPanelField.reconcile(fields, {'r': 'abc', 's': null}), {
      'r': 2,
      's': 0,
    });
  });

  test('chips/segmented 值口径同 multi/select', () {
    final chips = field({
      'id': 't',
      'type': 'chips',
      'options': ['a', 'b', 'c'],
      'default': ['b'],
    });
    expect(chips.initialValue, ['b']);
    final seg = field({
      'id': 'm',
      'type': 'segmented',
      'options': ['a', 'b'],
      'default': 'zzz',
    });
    expect(seg.initialValue, 'a');
    final out = ExtensionPanelField.reconcile(
      [chips, seg],
      {
        't': ['c', '不存在', 'a'],
        'm': 'b',
      },
    );
    expect(out['t'], ['c', 'a']);
    expect(out['m'], 'b');
    expect(ExtensionPanelField.reconcile([seg], {'m': '不存在'})['m'], 'a');
  });

  test('progress 比例：percent 优先，value 百分制容错', () {
    expect(
      field({'id': 'p', 'type': 'progress', 'percent': 40}).progressFraction,
      0.4,
    );
    expect(
      field({'id': 'p', 'type': 'progress', 'percent': 140}).progressFraction,
      1,
    );
    expect(
      field({'id': 'p', 'type': 'progress', 'value': 0.25}).progressFraction,
      0.25,
    );
    // 未声明 max 且 value>1 按百分制，不钳成满格。
    expect(
      field({'id': 'p', 'type': 'progress', 'value': 80}).progressFraction,
      0.8,
    );
    expect(
      field({'id': 'p', 'type': 'progress', 'value': 30, 'min': 10, 'max': 50})
          .progressFraction,
      0.5,
    );
  });

  test('颜色容错解析与通用样式字段', () {
    expect(extensionPanelColor('red'), const Color(0xFFE5484D));
    expect(extensionPanelColor('#1565E8'), const Color(0xFF1565E8));
    expect(extensionPanelColor('#f00'), const Color(0xFFFF0000));
    expect(extensionPanelColor('#801565E8'), const Color(0x801565E8));
    expect(extensionPanelColor('rgb(21, 101, 232)'), const Color(0xFF1565E8));
    expect(
      extensionPanelColor('rgba(21,101,232,0.5)'),
      Color.fromRGBO(21, 101, 232, 0.5),
    );
    expect(extensionPanelColor(0xFF1565E8), const Color(0xFF1565E8));
    expect(extensionPanelColor('不是颜色'), isNull);
    expect(extensionPanelColor('#xyz'), isNull);
    expect(extensionPanelColor(null), isNull);
    expect(extensionPanelColor(''), isNull);

    final style = extensionPanelStyleOf(
      field({
        'id': 'x',
        'type': 'label',
        'color': '#FF0000',
        'background': 'blue',
        'radius': 20,
        'align': 'left',
        'fontSize': 18,
        'bold': true,
      }),
    );
    expect(style.color, const Color(0xFFFF0000));
    expect(style.background, const Color(0xFF1565E8));
    expect(style.radius, 20);
    expect(style.align, TextAlign.left);
    expect(style.fontSize, 18);
    expect(style.bold, isTrue);
    // 别名 + 坏值容错。
    final alias = extensionPanelStyleOf(
      field({
        'id': 'x',
        'type': 'label',
        'bg': 'green',
        'borderRadius': '999',
        'textAlign': 'right',
        'fontWeight': 'bold',
        'fontSize': 'abc',
      }),
    );
    expect(alias.background, const Color(0xFF1F9D55));
    expect(alias.radius, 64);
    expect(alias.align, TextAlign.right);
    expect(alias.bold, isTrue);
    expect(alias.fontSize, isNull);
  });

  test('分行：slider/image/text-block/progress 默认整行，rating 可并排', () {
    final fields = ExtensionPanelField.parseList([
      {'id': 'r1', 'type': 'rating'},
      {'id': 'r2', 'type': 'rating'},
      {'id': 's', 'type': 'slider'},
      {'id': 'p', 'type': 'progress'},
      {
        'id': 'seg',
        'type': 'segmented',
        'options': ['a', 'b', 'c'],
      },
    ]);
    final rows = ExtensionPanelField.rows(fields);
    expect(rows.map((r) => [for (final f in r) f.id]).toList(), [
      ['r1', 'r2'],
      ['s'],
      ['p'],
      ['seg'],
    ]);
  });

  testWidgets('网格交互：星级/滑杆/chips/分段/图片点击/样式', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 1400 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final fields = ExtensionPanelField.parseList([
      {
        'id': 'score',
        'title': '最低评分',
        'type': 'rating',
        'default': 3,
        'color': '#F08C00',
      },
      {
        'id': 'vol',
        'title': '音量',
        'type': 'slider',
        'min': 0,
        'max': 100,
        'step': 5,
        'default': 40,
        'unit': '%',
      },
      {
        'id': 'tags',
        'title': '题材',
        'type': 'chips',
        'options': ['玄幻', '都市', '科幻'],
        'default': ['都市'],
      },
      {
        'id': 'mode',
        'title': '状态',
        'type': 'segmented',
        'options': ['全部', '连载', '完结'],
      },
      {
        'id': 'pic',
        'title': '活动图',
        'type': 'image',
        'url': 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAWgAAACWCAIAAAB8aIVfAAAER0lEQVR42u3UcbaVUxjH8T0iw5BcSZJ0k4TMwjREREREpCgRETEEk3gGwR/3rJzWle5+7znv2fvZn7U+A3jX7332tzz5dgBUKSYAhAOYIRznAqBKOXAuAKqUA+8EQBXhAIQDmCEcT70bAFWEA5gQjvMBUEU4gPpwHDwfAFXKwfcCoIpwAPXhePr9AKgiHIBwAHOE40IAy/7+a3vvxpyobF0IYKuyF7sNtVXZ+iBgcPtMxkP5GGMx4UAyVk84QDW0Y1c4nvkwYDRrTcayrAMKB6qhHRPCcTFgHDNXY9GOdDMKB6qhHfXhOHQxYAQbrMaOTGOWQx8FpLfxaizakWVP4UA4hKM+HM9+HJBbI9XYkWNS4UA1tEM4QDjmCMelgKwarMaiHZ0PWw5fCsiq2XD0Pmw5/ElASs1WY9GOnrcVDoRDOIQDhGOGcDz3aUA+jVdjR7/zCgfCIRwTwnE5IJ8+wtHtvMKBcAhHfTiOXA7Ip4tw9DtvOfJZQD59hKPbeYUD4RCO+nA8/3lAPl2Eo995hQPhEA7hAOGYIxxXAvLpIxzdzluOXgnIp4tw9DtvOfpFQD59hKPbeYUD4RAO4QDhmCEcL3wZkFLj1eh6W+FAOIRjQjiuBqTUejh63lY40A7VqA/HsasBWTUbjt6HLce+CkisxWr0v6pwIBzCUR+OF78OyK2pauSYVDjQDtUQDhCOOcJxLWAEm69GojHL8WsBg9hgNZItWY5/EzCOzVQj3YzCgXaohnBAS+3IOmB56XrAmNaajNzTCQfaoRoTwnEjYHCrTMYYiwkHrCYfQ21VTtwIYFlVL8acqJz4NgCqCAdQH47t7wKginAAwgHMEY6bAVClnLwZAFXKyVsBUEU4AOEAZgjHy98HQBXhACaE43YAVBEOoD4cp24HQJVy6oeAB554a3uF7JmVcMjErGyeJByv/BgMZf5YPIp/0S/hEAsRQTjoJxYi0nM47gSZ9NuL/yiIH9qqcvpOkECmXuzm/7amnP4p6FruZDyUD7+7GcKhFwqCcEiGfDBDOF79OeiCUjyK25ifcEiGfDAhHHeDNmnBxII4nvUTDsmQD+rDceZu0A4PfrVc1JqUM78ELfDI15gPB7ZqwqEXCkJ9OF77NdgIz3hT3N7+FWtKhnwwPRzWlAz5YGI4FmveC1bI++ygIA61RvmfKV+/F+yTB9kXF7tHZU9r/hbU8gg7zocDfpxiTcnAwa8xHNbUCwVhYjgeeOP3YIenNQJ3vnzwxZp6gZuvvfmysjXvxzg8HgY/+GJQvcDB1x58Wd+gZ+9HDt4GDn6+cPw76B/RIy8BB7/JcPQ1qLvHwbcVjmVv/hntcOI4+D7CsdlN3TFuvvtwzDCrS2Wojqz7g4t/BggHIByAcADCAQgHgHAAwgEIByAcgHAACAcgHIBwAMIBCAeAcADCAQgHIByAcADCASAcgHAAwgEIByAcAI/zDwyK3CVFfHG+AAAAAElFTkSuQmCC',
        'height': 120,
        'event': 'promo.tap',
      },
      {
        'id': 'note',
        'title': '说明',
        'type': 'text-block',
        'text': '第一行说明\n第二行说明',
        'background': '#FFF3E0',
        'color': '#6D4C00',
      },
      {'id': 'bar', 'title': '缓存进度', 'type': 'progress', 'percent': 65},
      {
        'id': 'lab',
        'title': '自定义标签',
        'type': 'label',
        'color': 'white',
        'background': '#1565E8',
        'radius': 24,
        'align': 'left',
        'fontSize': 18,
        'bold': false,
      },
      {
        'id': 'btn',
        'title': '自定义按钮',
        'type': 'button',
        'color': '#1565E8',
        'background': '#E3F0FF',
        'radius': 8,
      },
    ]);
    var values = ExtensionPanelField.defaultValues(fields);
    final tapped = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: MoliTheme.light(),
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: ExtensionPanelGrid(
                fields: fields,
                values: values,
                keyPrefix: 't250',
                onValueChanged: (f, v) =>
                    setState(() => values = {...values, f.id: v}),
                onButton: (f) => tapped.add(f.id),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    // 展示组件不进 values。
    expect(values.keys, {'score', 'vol', 'tags', 'mode'});

    // 星级：点第 5 星 -> 5；再点当前星清零。
    await tester.tap(find.byKey(const ValueKey('t250-rating-score-5')));
    await tester.pump();
    expect(values['score'], 5);
    await tester.tap(find.byKey(const ValueKey('t250-rating-score-5')));
    await tester.pump();
    expect(values['score'], 0);
    await tester.tap(find.byKey(const ValueKey('t250-rating-score-4')));
    await tester.pump();
    expect(values['score'], 4);

    // 滑杆：拖动后值吸附到 step 5 且为 number。
    await tester.drag(
      find.byKey(const ValueKey('t250-slider-vol')),
      const Offset(60, 0),
    );
    await tester.pump();
    expect(values['vol'], isA<num>());
    expect((values['vol'] as num) % 5, 0);
    expect(values['vol'], greaterThan(40));

    // chips 多选：按 options 顺序回传 string[]。
    await tester.tap(find.byKey(const ValueKey('t250-chips-tags-科幻')));
    await tester.pump();
    expect(values['tags'], ['都市', '科幻']);
    await tester.tap(find.byKey(const ValueKey('t250-chips-tags-都市')));
    await tester.pump();
    expect(values['tags'], ['科幻']);

    // 分段单选。
    await tester.tap(find.byKey(const ValueKey('t250-segmented-mode-完结')));
    await tester.pump();
    expect(values['mode'], '完结');

    // 图片声明 event 可点，走按钮事件；文本块/进度条渲染。
    await tester.tap(find.byKey(const ValueKey('t250-image-pic')));
    await tester.pump();
    expect(tapped, ['pic']);
    expect(find.textContaining('第二行说明'), findsOneWidget);
    final bar = tester.widget<LinearProgressIndicator>(
      find.byKey(const ValueKey('t250-progress-bar')),
    );
    expect(bar.value, 0.65);
    expect(find.text('65%'), findsOneWidget);

    // 通用样式落到 label/button 文字与块底。
    final labText = tester.widget<Text>(find.text('自定义标签'));
    expect(labText.style?.color, Colors.white);
    expect(labText.style?.fontSize, 18);
    expect(labText.style?.fontWeight, FontWeight.w400);
    expect(labText.textAlign, TextAlign.left);
    await tester.tap(find.byKey(const ValueKey('t250-button-btn')));
    await tester.pump();
    expect(tapped, ['pic', 'btn']);
  });

  testWidgets('半星：step 0.5 点星左半得半星', (tester) async {
    final fields = ExtensionPanelField.parseList([
      {'id': 'r', 'title': '评分', 'type': 'stars', 'step': 0.5},
    ]);
    var values = ExtensionPanelField.defaultValues(fields);
    await tester.pumpWidget(
      MaterialApp(
        theme: MoliTheme.light(),
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => ExtensionPanelGrid(
              fields: fields,
              values: values,
              keyPrefix: 't250h',
              onValueChanged: (f, v) =>
                  setState(() => values = {...values, f.id: v}),
              onButton: (_) {},
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    final star3 = find.byKey(const ValueKey('t250h-rating-r-3'));
    final rect = tester.getRect(star3);
    await tester.tapAt(Offset(rect.left + 4, rect.center.dy));
    await tester.pump();
    expect(values['r'], 2.5);
  });

  testWidgets('筛选抽屉集成：新组件渲染、确定回传、无值不进 values', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final store = ExtensionStore(LibraryRepository(db));
    late final InstalledExtension ext;
    await tester.runAsync(() async {
      ext = await store.importScript('''
var config = { id: "com.demo.panel250", name: "面板250", version: "1",
  type: "book",
  filters: [
    { id: "score", title: "最低评分", type: "rating", default: 3 },
    { id: "tags", title: "题材", type: "chips", options: ["玄幻", "都市"] },
    { id: "note", type: "text-block", text: "筛选说明文字" },
    { id: "bar", title: "进度", type: "progress", percent: 30 }
  ] };
async function search(k, p) { return []; }
async function explore(c, f, p) { return []; }
async function getChapters(i) { return []; }
async function getContent(c, i) { return ""; }
''');
    });
    final fields = ExtensionPanelField.parseList([
      {'id': 'score', 'title': '最低评分', 'type': 'rating', 'default': 3},
      {
        'id': 'tags',
        'title': '题材',
        'type': 'chips',
        'options': ['玄幻', '都市'],
      },
      {'id': 'note', 'type': 'text-block', 'text': '筛选说明文字'},
      {'id': 'bar', 'title': '进度', 'type': 'progress', 'percent': 30},
    ]);
    Object? result;
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: MoliTheme.light(),
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: FilledButton(
                onPressed: () async {
                  result = await showModalBottomSheet<Object?>(
                    context: context,
                    isScrollControlled: true,
                    builder: (_) => ExtensionFilterSheet(
                      store: store,
                      extension: ext,
                      categoryId: 'c0',
                      fields: fields,
                      values: const {},
                    ),
                  );
                },
                child: const Text('打开筛选'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开筛选'));
    // 进度条/抽屉动画下 pumpAndSettle 会超时，定步推进。
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull);
    expect(
      find.byKey(const ValueKey('extension-filter-rating-score')),
      findsOneWidget,
    );
    expect(find.text('筛选说明文字'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('extension-filter-rating-score-5')),
    );
    await tester.pump();
    // 星级联动 emit 走后台 isolate，轮询等 busy 解除（apply 恢复）。
    for (var i = 0; i < 60; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 50));
      final apply = tester.widget<FilledButton>(
        find.byKey(const ValueKey('extension-filter-apply')),
      );
      if (apply.onPressed != null) break;
    }
    await tester.tap(find.byKey(const ValueKey('extension-filter-apply')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    final popped =
        result
            as ({
              String categoryId,
              Map<String, dynamic> values,
              List<ExtensionPanelField> fields,
            })?;
    expect(popped, isNotNull);
    expect(popped!.values, {'score': 5, 'tags': <String>[]});
  });

  testWidgets('截图：新组件面板全家福', (tester) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final fields = ExtensionPanelField.parseList([
      {
        'id': 'lab',
        'title': '高度自定义面板',
        'type': 'label',
        'color': 'white',
        'background': '#1565E8',
        'radius': 24,
        'fontSize': 18,
        'weight': 1,
      },
      {
        'id': 'score',
        'title': '最低评分',
        'type': 'rating',
        'default': 4,
        'color': '#F08C00',
      },
      {
        'id': 'vol',
        'title': '更新频率',
        'type': 'slider',
        'min': 0,
        'max': 100,
        'step': 5,
        'default': 65,
        'unit': '%',
        'color': '#1F9D55',
      },
      {
        'id': 'tags',
        'title': '题材（多选）',
        'type': 'chips',
        'options': ['玄幻', '都市', '科幻', '历史', '悬疑'],
        'default': ['玄幻', '科幻'],
        'color': '#7C4DFF',
      },
      {
        'id': 'mode',
        'title': '连载状态',
        'type': 'segmented',
        'options': ['全部', '连载', '完结'],
        'default': '连载',
      },
      {
        'id': 'pic',
        'title': '活动图（可点）',
        'type': 'image',
        'url': 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAWgAAACWCAIAAAB8aIVfAAAER0lEQVR42u3UcbaVUxjH8T0iw5BcSZJ0k4TMwjREREREpCgRETEEk3gGwR/3rJzWle5+7znv2fvZn7U+A3jX7332tzz5dgBUKSYAhAOYIRznAqBKOXAuAKqUA+8EQBXhAIQDmCEcT70bAFWEA5gQjvMBUEU4gPpwHDwfAFXKwfcCoIpwAPXhePr9AKgiHIBwAHOE40IAy/7+a3vvxpyobF0IYKuyF7sNtVXZ+iBgcPtMxkP5GGMx4UAyVk84QDW0Y1c4nvkwYDRrTcayrAMKB6qhHRPCcTFgHDNXY9GOdDMKB6qhHfXhOHQxYAQbrMaOTGOWQx8FpLfxaizakWVP4UA4hKM+HM9+HJBbI9XYkWNS4UA1tEM4QDjmCMelgKwarMaiHZ0PWw5fCsiq2XD0Pmw5/ElASs1WY9GOnrcVDoRDOIQDhGOGcDz3aUA+jVdjR7/zCgfCIRwTwnE5IJ8+wtHtvMKBcAhHfTiOXA7Ip4tw9DtvOfJZQD59hKPbeYUD4RCO+nA8/3lAPl2Eo995hQPhEA7hAOGYIxxXAvLpIxzdzluOXgnIp4tw9DtvOfpFQD59hKPbeYUD4RAO4QDhmCEcL3wZkFLj1eh6W+FAOIRjQjiuBqTUejh63lY40A7VqA/HsasBWTUbjt6HLce+CkisxWr0v6pwIBzCUR+OF78OyK2pauSYVDjQDtUQDhCOOcJxLWAEm69GojHL8WsBg9hgNZItWY5/EzCOzVQj3YzCgXaohnBAS+3IOmB56XrAmNaajNzTCQfaoRoTwnEjYHCrTMYYiwkHrCYfQ21VTtwIYFlVL8acqJz4NgCqCAdQH47t7wKginAAwgHMEY6bAVClnLwZAFXKyVsBUEU4AOEAZgjHy98HQBXhACaE43YAVBEOoD4cp24HQJVy6oeAB554a3uF7JmVcMjErGyeJByv/BgMZf5YPIp/0S/hEAsRQTjoJxYi0nM47gSZ9NuL/yiIH9qqcvpOkECmXuzm/7amnP4p6FruZDyUD7+7GcKhFwqCcEiGfDBDOF79OeiCUjyK25ifcEiGfDAhHHeDNmnBxII4nvUTDsmQD+rDceZu0A4PfrVc1JqUM78ELfDI15gPB7ZqwqEXCkJ9OF77NdgIz3hT3N7+FWtKhnwwPRzWlAz5YGI4FmveC1bI++ygIA61RvmfKV+/F+yTB9kXF7tHZU9r/hbU8gg7zocDfpxiTcnAwa8xHNbUCwVhYjgeeOP3YIenNQJ3vnzwxZp6gZuvvfmysjXvxzg8HgY/+GJQvcDB1x58Wd+gZ+9HDt4GDn6+cPw76B/RIy8BB7/JcPQ1qLvHwbcVjmVv/hntcOI4+D7CsdlN3TFuvvtwzDCrS2Wojqz7g4t/BggHIByAcADCAQgHgHAAwgEIByAcgHAACAcgHIBwAMIBCAeAcADCAQgHIByAcADCASAcgHAAwgEIByAcAI/zDwyK3CVFfHG+AAAAAElFTkSuQmCC',
        'height': 130,
        'event': 'promo.tap',
        'radius': 20,
      },
      {
        'id': 'note',
        'title': '说明',
        'type': 'text-block',
        'text': '这是多行文本展示组件。\n扩展可声明背景、文字颜色、圆角与字号。',
        'background': '#FFF3E0',
        'color': '#6D4C00',
      },
      {
        'id': 'bar',
        'title': '缓存进度',
        'type': 'progress',
        'percent': 65,
        'color': '#EC407A',
      },
      {
        'id': 'btn',
        'title': '自定义按钮',
        'type': 'button',
        'color': '#1565E8',
        'background': '#E3F0FF',
        'radius': 24,
      },
    ]);
    final values = ExtensionPanelField.defaultValues(fields);
    await tester.pumpWidget(
      RepaintBoundary(
        key: const ValueKey('shot250-panel'),
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: MoliTheme.light(),
          home: Scaffold(
            backgroundColor: const Color(0xFFF6F7F9),
            body: SafeArea(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(24, 16, 24, 24),
                child: ExtensionPanelGrid(
                  fields: fields,
                  values: values,
                  keyPrefix: 'shot250',
                  onValueChanged: (_, _) {},
                  onButton: (_) {},
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    // data URI 图片解码完成再截图。
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot250-panel')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      const outDir = '/home/hatch/workspace/your_files/screenshots';
      Directory(outDir).createSync(recursive: true);
      File('$outDir/batch250-panel-components.png')
          .writeAsBytesSync(bytes!.buffer.asUint8List());
    });
  });
}
