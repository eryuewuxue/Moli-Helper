// batch251：登录面板接通 batch250 新组件。
// rating/slider/chips/segmented 路由 ExtensionPanelGrid，
// 值按 number/string[]/string 进 _values 与持久化、恢复
// reconcile 归一（旧文本框数字字符串迁移）；image/text-block/
// progress 展示无值不进 values/持久化、不落文本框；动态
// fields（按钮返回 {fields}）同口径存取。
import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_login_sheet.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';

String _script(String id) =>
    '''
var config = {
  id: "$id", name: "登录组件", version: "1", type: "book",
  login: { title: "账号登录", submitText: "提交登录", fields: [
    { id: "username", label: "账号", type: "text" },
    { id: "score", title: "评分", type: "rating", default: 2 },
    { id: "vol", title: "音量", type: "slider", min: 0, max: 100,
      step: 5, default: 40 },
    { id: "tags", title: "题材", type: "chips", required: true,
      options: ["玄幻", "都市", "科幻"] },
    { id: "mode", title: "状态", type: "segmented",
      options: ["全部", "连载", "完结"] },
    { id: "pic", title: "活动图", type: "image", height: 80,
      event: "promo.tap" },
    { id: "note", type: "text-block", text: "登录说明文字" },
    { id: "bar", title: "进度", type: "progress", percent: 30 },
    { id: "swap", title: "换一组", type: "button" }
  ] }
};
moli.event.on("login.submit", async function (ctx) {
  localStorage.setItem("submitted", JSON.stringify(ctx.fields));
  return { success: true, message: "已提交" };
});
moli.event.on("promo.tap", async function (ctx) {
  localStorage.setItem("promo", JSON.stringify(ctx.fields));
  return { message: "图片已点" };
});
moli.event.on("button.tap", async function (ctx) {
  if (ctx.buttonId === "swap") {
    localStorage.setItem("swapFields", JSON.stringify(ctx.fields));
    return { fields: [
      { id: "score", title: "评分", type: "rating", default: 1 },
      { id: "level", title: "等级", type: "range", min: 0, max: 60,
        step: 10, default: 30 },
      { id: "prefs", title: "偏好", type: "chips",
        options: ["a", "b", "c"], default: ["a"] },
      { id: "kind", title: "种类", type: "segmented",
        options: ["x", "y"], default: "y" },
      { id: "stars2", title: "星级", type: "stars", default: 1 },
      { id: "banner", title: "横幅", type: "image", height: 60 },
      { id: "tip", type: "display", text: "动态说明" },
      { id: "meter", title: "用量", type: "progress", percent: 50 }
    ] };
  }
  return { message: "点了" };
});
moli.event.on("test.read", async function (ctx) {
  return localStorage.getItem(ctx.key);
});
async function search(k, p) { return []; }
async function explore(c, f, p) { return []; }
async function getChapters(i) { return []; }
async function getContent(c, i) { return ""; }
''';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late LibraryRepository repo;
  late ExtensionStore store;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repo = LibraryRepository(db);
    store = ExtensionStore(repo);
  });
  tearDown(() => db.close());

  Future<void> openLogin(WidgetTester tester, InstalledExtension ext) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: MoliTheme.light(),
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: FilledButton(
                onPressed: () => showExtensionLoginSheet(
                  context,
                  store: store,
                  extension: ext,
                ),
                child: const Text('打开登录'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开登录'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    // 恢复持久化 + loginStatus 走异步，轮询等账号回填/稳定。
    for (var i = 0; i < 40; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await tester.pump(const Duration(milliseconds: 25));
      if (find
          .byKey(const ValueKey('extension-login-rating-score'))
          .evaluate()
          .isNotEmpty) {
        break;
      }
    }
    await tester.pump(const Duration(milliseconds: 200));
    expect(tester.takeException(), isNull);
  }

  Future<Map<String, dynamic>> persisted(String extId) async {
    final raw = await repo.getSetting(ExtensionStore.loginValuesKey(extId));
    return raw == null ? {} : (jsonDecode(raw) as Map).cast<String, dynamic>();
  }

  Future<Map<String, dynamic>> waitPersisted(
    WidgetTester tester,
    String extId,
    bool Function(Map<String, dynamic>) ready,
  ) async {
    var values = <String, dynamic>{};
    for (var i = 0; i < 60; i++) {
      await tester.runAsync(() async {
        values = await persisted(extId);
        await Future<void>.delayed(const Duration(milliseconds: 25));
      });
      await tester.pump(const Duration(milliseconds: 25));
      if (ready(values)) return values;
    }
    return values;
  }

  Future<Map<String, dynamic>?> recorded(
    WidgetTester tester,
    InstalledExtension ext,
    String key,
  ) async {
    Map<String, dynamic>? out;
    await tester.runAsync(() async {
      final raw = await store.runtimeFor(ext).emit('test.read', {'key': key});
      if (raw is String && raw.isNotEmpty) {
        out = (jsonDecode(raw) as Map).cast<String, dynamic>();
      }
    });
    return out;
  }

  /// 登录字段 ListView 懒构建：屏外行先滚动建出再断言/点击。
  Future<void> reveal(WidgetTester tester, Finder finder) async {
    if (finder.evaluate().isEmpty) {
      final scrollable = find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first;
      try {
        await tester.scrollUntilVisible(finder, 150, scrollable: scrollable);
      } catch (_) {
        await tester.scrollUntilVisible(finder, -150, scrollable: scrollable);
      }
    }
    await tester.ensureVisible(finder);
    await tester.pump(const Duration(milliseconds: 100));
  }

  Future<void> tapKey(WidgetTester tester, String key) async {
    final finder = find.byKey(ValueKey(key));
    await reveal(tester, finder);
    await tester.tap(finder);
    await tester.pump(const Duration(milliseconds: 100));
  }

  testWidgets('新组件路由网格：恢复归一、交互持久化、展示无值、图片事件', (tester) async {
    late InstalledExtension ext;
    await tester.runAsync(() async {
      ext = await store.importScript(_script('com.demo.login251'));
      // 预置旧持久化：rating 数字字符串（文本框时期）、chips
      // 含失效项、展示型脏值，恢复应归一且不回写脏键。
      await repo.setSetting(
        ExtensionStore.loginValuesKey('com.demo.login251'),
        jsonEncode({
          'username': 'saved@example.com',
          'score': '4',
          'vol': 65,
          'tags': ['都市', '不存在'],
          'mode': '完结',
          'pic': '脏值',
          'note': '脏值',
          'bar': 9,
        }),
      );
    });
    await openLogin(tester, ext);
    final username = tester.widget<TextField>(
      find.byKey(const ValueKey('extension-login-field-username')),
    );
    expect(username.controller?.text, 'saved@example.com');

    // 交互自上而下（滚到底再回顶星级行会被标题区挡点击）：
    // 星级 5、滑杆拖动、chips 加科幻、segmented 连载。
    await tapKey(tester, 'extension-login-rating-score-5');
    final slider = find.byKey(const ValueKey('extension-login-slider-vol'));
    await reveal(tester, slider);
    // 从恢复值 65 的拇指位置起拖（中心起拖会先跳到 50）。
    final rect = tester.getRect(slider);
    await tester.dragFrom(
      Offset(rect.left + rect.width * 0.65, rect.center.dy),
      const Offset(40, 0),
    );
    await tester.pump(const Duration(milliseconds: 100));
    await tapKey(tester, 'extension-login-chips-tags-科幻');
    await tapKey(tester, 'extension-login-segmented-mode-连载');

    final values = await waitPersisted(
      tester,
      'com.demo.login251',
      (v) => v['score'] == 5 && v['mode'] == '连载',
    );
    expect(values['score'], 5);
    expect(values['score'], isA<num>());
    expect(values['vol'], isA<num>());
    expect((values['vol'] as num) % 5, 0);
    expect(values['vol'], greaterThan(65));
    // 恢复过滤失效项后按 options 顺序：都市 + 科幻。
    expect(values['tags'], ['都市', '科幻']);
    expect(values['mode'], '连载');
    expect(values['username'], 'saved@example.com');
    // 展示无值不进持久化，旧脏键清掉。
    expect(values.containsKey('pic'), isFalse);
    expect(values.containsKey('note'), isFalse);
    expect(values.containsKey('bar'), isFalse);

    // 网格控件在场，新组件不落文本框。
    for (final key in [
      'extension-login-rating-score',
      'extension-login-slider-vol',
      'extension-login-chips-tags',
      'extension-login-segmented-mode',
      'extension-login-image-pic',
      'extension-login-text-block-note',
      'extension-login-progress-bar',
    ]) {
      await reveal(tester, find.byKey(ValueKey(key)));
      expect(find.byKey(ValueKey(key)), findsOneWidget, reason: key);
    }
    for (final id in ['score', 'vol', 'tags', 'mode', 'pic', 'note', 'bar']) {
      expect(
        find.byKey(ValueKey('extension-login-field-$id')),
        findsNothing,
        reason: id,
      );
    }
    await reveal(tester, find.text('登录说明文字'));
    expect(find.text('登录说明文字'), findsOneWidget);

    // 图片声明 event 可点，ctx.fields 同口径且无展示键。
    await tapKey(tester, 'extension-login-image-pic');
    Map<String, dynamic>? promo;
    for (var i = 0; i < 40 && promo == null; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      promo = await recorded(tester, ext, 'promo');
    }
    expect(promo, isNotNull);
    expect(promo!['score'], 5);
    expect(promo['tags'], ['都市', '科幻']);
    expect(promo.containsKey('pic'), isFalse);
    expect(promo.containsKey('bar'), isFalse);
  });

  testWidgets('动态 fields：同键保留、新键默认、别名路由、提交类型', (tester) async {
    late InstalledExtension ext;
    await tester.runAsync(() async {
      ext = await store.importScript(_script('com.demo.login251dyn'));
      await repo.setSetting(
        ExtensionStore.loginValuesKey('com.demo.login251dyn'),
        jsonEncode({
          'username': 'dyn@example.com',
          'score': 3,
          'vol': 20,
          'tags': ['玄幻'],
          'mode': '全部',
        }),
      );
    });
    await openLogin(tester, ext);
    await tapKey(tester, 'extension-login-rating-score-4');

    // 按钮返回新字段表（含 range/stars/display 别名）。
    await tapKey(tester, 'extension-login-button-swap');
    for (var i = 0; i < 60; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await tester.pump(const Duration(milliseconds: 50));
      if (find
          .byKey(const ValueKey('extension-login-slider-level'))
          .evaluate()
          .isNotEmpty) {
        break;
      }
    }
    expect(tester.takeException(), isNull);
    for (final key in [
      'extension-login-rating-score',
      'extension-login-slider-level',
      'extension-login-chips-prefs',
      'extension-login-segmented-kind',
      'extension-login-rating-stars2',
      'extension-login-image-banner',
      'extension-login-text-block-tip',
      'extension-login-progress-meter',
    ]) {
      await reveal(tester, find.byKey(ValueKey(key)));
      expect(find.byKey(ValueKey(key)), findsOneWidget, reason: key);
    }
    for (final id in ['level', 'prefs', 'kind', 'stars2', 'banner', 'tip']) {
      expect(
        find.byKey(ValueKey('extension-login-field-$id')),
        findsNothing,
        reason: id,
      );
    }

    // prefs 默认 ['a'] 再点 b；持久化应含动态值、同键 score
    // 保留用户已选 4（不被新表 default 1 覆盖）、无展示键。
    await tapKey(tester, 'extension-login-chips-prefs-b');
    final values = await waitPersisted(
      tester,
      'com.demo.login251dyn',
      (v) => (v['prefs'] as List?)?.length == 2,
    );
    expect(values['score'], 4);
    expect(values['level'], 30);
    expect(values['level'], isA<num>());
    expect(values['prefs'], ['a', 'b']);
    expect(values['kind'], 'y');
    expect(values['stars2'], 1);
    expect(values.containsKey('banner'), isFalse);
    expect(values.containsKey('tip'), isFalse);
    expect(values.containsKey('meter'), isFalse);
    // 旧字段表键随动态表落盘清掉。
    expect(values.containsKey('username'), isFalse);
    expect(values.containsKey('tags'), isFalse);

    // 提交：login.submit 的 fields 只有动态有值字段且类型正确。
    await tapKey(tester, 'extension-login-submit');
    Map<String, dynamic>? submitted;
    for (var i = 0; i < 60 && submitted == null; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      submitted = await recorded(tester, ext, 'submitted');
    }
    expect(submitted, isNotNull);
    expect(submitted!.keys.toSet(), {
      'score',
      'level',
      'prefs',
      'kind',
      'stars2',
    });
    expect(submitted['score'], 4);
    expect(submitted['level'], 30);
    expect(submitted['prefs'], ['a', 'b']);
    expect(submitted['kind'], 'y');
    expect(submitted['stars2'], 1);
  });

  testWidgets('恢复直达提交 + chips 必填空数组拦截', (tester) async {
    late InstalledExtension ext;
    await tester.runAsync(() async {
      ext = await store.importScript(_script('com.demo.login251req'));
      await repo.setSetting(
        ExtensionStore.loginValuesKey('com.demo.login251req'),
        jsonEncode({
          'username': 'req@example.com',
          'score': 3,
          'vol': 50,
          'tags': <String>[],
          'mode': '不存在的状态',
        }),
      );
    });
    await openLogin(tester, ext);

    // tags required 且恢复为空数组：提交拦截不 emit。
    await tapKey(tester, 'extension-login-submit');
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('请填写题材'), findsOneWidget);
    expect(await recorded(tester, ext, 'submitted'), isNull);

    // 选上后提交：恢复值原样到达（segmented 失效回首项）。
    await tapKey(tester, 'extension-login-chips-tags-玄幻');
    await tapKey(tester, 'extension-login-submit');
    Map<String, dynamic>? submitted;
    for (var i = 0; i < 60 && submitted == null; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      submitted = await recorded(tester, ext, 'submitted');
    }
    expect(submitted, isNotNull);
    expect(submitted!['username'], 'req@example.com');
    expect(submitted['score'], 3);
    expect(submitted['vol'], 50);
    expect(submitted['tags'], ['玄幻']);
    expect(submitted['mode'], '全部');
    expect(submitted.containsKey('pic'), isFalse);
    expect(submitted.containsKey('note'), isFalse);
    expect(submitted.containsKey('bar'), isFalse);
  });
}
