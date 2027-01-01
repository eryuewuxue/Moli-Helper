// batch186: 导出本地文件默认名带对应规则前缀,
// 如「茉莉扩展-光遇聚合.js」。
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/features/extensions/extension_export.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';

InstalledExtension _ext(String name, {bool plus = false}) => InstalledExtension(
  config: ExtensionConfig(
    id: 't.$name',
    name: name,
    version: '1.0.0',
    type: 'book',
    plus: plus,
  ),
  script: '// $name',
  enabled: true,
  installedAt: 0,
);

void main() {
  test('扩展/扩展+/合集/各规则导出名带对应前缀', () {
    expect(buildExtensionExport([_ext('光遇聚合')]).fileName, '茉莉扩展-光遇聚合.js');
    expect(
      buildExtensionExport([_ext('一个APP', plus: true)]).fileName,
      '茉莉扩展+-一个APP.js',
    );
    expect(
      buildExtensionExport([_ext('甲'), _ext('乙')]).fileName,
      '茉莉扩展合集-2个.js',
    );
    expect(moliRuleExportFileName('茉莉直链规则', '知秋网盘'), '茉莉直链规则-知秋网盘.js');
    expect(moliRuleExportFileName('茉莉字典规则', '必应'), '茉莉字典规则-必应.js');
    expect(moliRuleExportFileName('茉莉气泡规则', '默认气泡'), '茉莉气泡规则-默认气泡.js');
    // 非法文件名字符清掉, 空名兜底。
    expect(moliRuleExportFileName('茉莉扩展', 'a/b:c'), '茉莉扩展-a-b-c.js');
    expect(moliRuleExportFileName('茉莉扩展', '  '), '茉莉扩展-未命名.js');
  });
}
