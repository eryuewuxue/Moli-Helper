import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/app_theme.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/extensions/extension_runtime.dart';

/// batch254：规则去重合并、名存实亡项处理、补漏事件函数。
/// 外部对照的是旧版（v0.2.1）规则，逐项实查当前源码后处理：
/// 重复返回表合并、postMessage/shelf/next 压行、config.author
/// 无展示删规则行、required 注明仅 login 校验、moli.env.appVersion
/// 由恒空串改为真实注入、事件/函数清单补 chapterComment 等。
void main() {
  final rules = File('docs/茉莉规则.md').readAsStringSync();

  int count(String needle) => needle.allMatches(rules).length;

  test('规则两处一致', () {
    final copy = File(
      '${Platform.environment['HOME']}/workspace/your_files/茉莉规则.md',
    );
    if (copy.existsSync()) {
      expect(copy.readAsStringSync(), rules);
    }
  });

  test('返回动作只剩一份统一表', () {
    expect(count('{ drawerHtml: "" }'), 1);
    expect(count('{ open: "browser", openUrl: "" }'), 1);
    expect(count('{ open: "drawer", openUrl: "", cookies: "" }'), 1);
    expect(count('button.tap 返回: 同第9节统一返回表'), 1);
    // 面板专属返回保留。
    expect(rules, contains('{ categoryId: "", filters: {} }'));
    expect(rules, contains('{ fields: [PanelField] }'));
    expect(rules, contains('{ values: {} }'));
  });

  test('扩展+ 双轨写法合并', () {
    expect(count('moli://shelf?data='), 1);
    expect(count('moli://action?action=next'), 1);
    expect(rules, contains('旧 MoliPlusBridge.postMessage'));
    expect(rules, contains('新写用 request({action: "shelf"})'));
    // bridge shelf 正规写法保留。
    expect(rules, contains('op: "query"'));
    expect(rules, contains('op: "add|remove|toggle"'));
  });

  test('名存实亡项：author 删行、required 注明、version 保留', () {
    // config 示例里不再有 author（Item/评论的 author 保留）。
    final configBlock = rules.substring(
      rules.indexOf('var config = {'),
      rules.indexOf('};', rules.indexOf('var config = {')),
    );
    expect(configBlock, isNot(contains('author:')));
    expect(rules, contains('required: false,       // 仅 login 面板校验必填'));
    // version 非必填是真实现，说明保留。
    expect(rules, contains('version == "" | undefined -> 非必填'));
    // 模型仍解析保存 author，旧扩展不受影响。
    final config = ExtensionConfig.fromJson({
      'id': 'com.test.b254',
      'name': '测试',
      'type': 'book',
      'author': '某人',
    });
    expect(config.author, '某人');
  });

  test('事件与函数清单补漏', () {
    expect(rules, contains('"chapterComment.tap" | "commentBox.tap"'));
    expect(rules, contains('"paragraphComment.replies"'));
    expect(
      rules,
      contains(
        'async function getParagraphReplies(chapter, item, comment, ctx)',
      ),
    );
    expect(
      rules,
      contains('async function getChapterComments(chapter, item, ctx)'),
    );
  });

  test('moli.env.appVersion 真实注入（真跑扩展）', () async {
    final runtime = ExtensionRuntime(
      const InstalledExtension(
        config: ExtensionConfig(
          id: 'com.test.b254env',
          name: 'env 测试',
          type: 'book',
        ),
        script: '''
var config = {id:"com.test.b254env",name:"env 测试",type:"book"};
var topLevelEnv = { platform: moli.env.platform, appVersion: moli.env.appVersion };
function probe() { return { top: topLevelEnv, now: moli.env }; }
''',
      ),
      loadStorage: () async => {},
      saveStorage: (_) async {},
      allowNetwork: false,
    );
    final out = await runtime.call('probe', []) as Map;
    // 顶层执行时就已注入，不是调用时才补。
    expect((out['top'] as Map)['platform'], 'android');
    expect((out['top'] as Map)['appVersion'], MoliAppInfo.versionLabel);
    expect((out['now'] as Map)['appVersion'], MoliAppInfo.versionLabel);
    expect(MoliAppInfo.versionLabel, isNotEmpty);
  });
}
