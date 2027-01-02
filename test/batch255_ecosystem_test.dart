import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_ecosystem.dart';
import 'package:moli_reader/features/extensions/extension_export.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/extensions/extension_store.dart';

/// batch255：生态地基——契约版本、更新预览、权限门控、
/// 超时限流、失败归因、调试前缀、导出剥离登录态。
/// （batch271 已删仓库订阅/发布自检/锁定/回滚。）
void main() {
  ExtensionConfig config(Map<String, dynamic> extra) =>
      ExtensionConfig.fromJson({
        'id': 'com.test.eco',
        'name': '生态测试',
        'type': 'book',
        ...extra,
      });

  test('契约版本与 minAppVersion 拦截', () {
    expect(ExtensionEcosystem.contractIssue(config({})), isNull);
    expect(
      ExtensionEcosystem.contractIssue(config({'contractVersion': 99})),
      contains('契约版本 99'),
    );
    expect(
      ExtensionEcosystem.contractIssue(config({'minAppVersion': '99.0.0'})),
      contains('需要茉莉 99.0.0'),
    );
    expect(
      ExtensionEcosystem.compareVersions('1.10.0', '1.9.9'),
      greaterThan(0),
    );
  });

  test('权限门控：声明后按声明、未声明旧扩展放行', () {
    final declared = config({
      'permissions': ['network'],
    });
    expect(ExtensionEcosystem.permissionAllowed(declared, 'network'), isTrue);
    expect(ExtensionEcosystem.permissionAllowed(declared, 'cookie'), isFalse);
    expect(
      () => ExtensionEcosystem.requirePermission(declared, 'clipboard'),
      throwsFormatException,
    );
    expect(ExtensionEcosystem.permissionAllowed(config({}), 'cookie'), isTrue);
  });

  test('限流滑动窗口与失败归因', () {
    ExtensionRateLimiter.resetForTest();
    ExtensionRateLimiter.check('a', '2/60000', nowMs: 0);
    ExtensionRateLimiter.check('a', '2/60000', nowMs: 1000);
    expect(
      () => ExtensionRateLimiter.check('a', '2/60000', nowMs: 2000),
      throwsFormatException,
    );
    ExtensionRateLimiter.check('a', '2/60000', nowMs: 61000);
    expect(ExtensionEcosystem.classifyFailure('HTTP 超时'), '网络超时');
    expect(ExtensionEcosystem.classifyFailure('401 未登录'), '登录态失效');
    expect(ExtensionEcosystem.classifyFailure('签名校验失败'), '签名或脚本失效');
  });

  test('调试前缀解析', () {
    expect(ExtensionDebugInput.parse('我的').mode, ExtensionDebugMode.search);
    expect(
      ExtensionDebugInput.parse('https://a.com/book/1').mode,
      ExtensionDebugMode.detail,
    );
    expect(
      ExtensionDebugInput.parse('++https://a.com/book/1').mode,
      ExtensionDebugMode.chapters,
    );
    expect(
      ExtensionDebugInput.parse('--https://a.com/book/1').mode,
      ExtensionDebugMode.content,
    );
    final discover = ExtensionDebugInput.parse('书名::https://a.com/book/1');
    expect(discover.mode, ExtensionDebugMode.discover);
    expect(discover.title, '书名');
  });

  test('导出剥离登录态', () {
    const script =
        'var config={id:"x",name:"x",type:"book",token:"secret-token-123",'
        'cookie:"session=abc123456"}; eval("1");';
    final stripped = stripLoginStateFromScript(script);
    expect(stripped, isNot(contains('secret-token-123')));
    expect(stripped, isNot(contains('session=abc123456')));
    final payload = buildExtensionExport([
      InstalledExtension(config: config({}), script: script),
    ]);
    expect(payload.script, isNot(contains('secret-token-123')));
  });

  test('更新预览摘要含影响说明', () {
    final preview = ExtensionUpdatePreview(
      installed: InstalledExtension(
        config: config({'version': '1.0.0'}),
        script: 'old',
      ),
      newConfig: config({'version': '2.0.0'}),
      newScript: 'new-script',
      sameScript: false,
    );
    expect(preview.summary, contains('1.0.0 → 2.0.0'));
    expect(preview.summary, contains('覆盖脚本'));
  });

  test('同 id 覆盖导入与更新预览应用', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final store = ExtensionStore(LibraryRepository(db));
    String script(String version) =>
        'var config={id:"com.test.eco",name:"生态测试",type:"book",'
        'version:"$version",permissions:["network","storage"]};'
        'async function search(){return [];}'
        'async function explore(){return [];}'
        'async function getDetail(i){return i;}'
        'async function getChapters(){return [];}'
        'async function getContent(){return "";}';
    await store.importScript(script('1.0.0'));
    final installed = (await store.list()).single;
    final preview = ExtensionUpdatePreview(
      installed: installed,
      newConfig: config({'version': '2.0.0'}),
      newScript: script('2.0.0'),
      sameScript: false,
    );
    await store.applyUpdatePreview(preview);
    expect((await store.list()).single.config.version, '2.0.0');
  });

  test('规则两处一致且含生态地基', () {
    final rules = File('docs/茉莉规则.md').readAsStringSync();
    expect(rules, contains('contractVersion'));
    expect(rules, isNot(contains('repository.json')));
    expect(rules, isNot(contains('locked')));
    expect(rules, contains('更新预览'));
    final copy = File(
      '${Platform.environment['HOME']}/workspace/your_files/茉莉规则.md',
    );
    if (copy.existsSync()) expect(copy.readAsStringSync(), rules);
  });
}
