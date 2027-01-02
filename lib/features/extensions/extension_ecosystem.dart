import 'dart:convert';

import '../../core/app_theme.dart';
import 'extension_models.dart';

/// 扩展生态地基（batch255）：契约版本、权限、限流、失败归因、
/// 调试前缀、仓库索引、自检与导出剥离登录态的纯逻辑层。
/// 界面与落盘在 store/screens 接线，这里保持可单测。
abstract final class ExtensionEcosystem {
  /// 当前软件支持的扩展契约版本。未声明 contractVersion 的
  /// 旧扩展按 1 处理；声明更高版本时导入明确拦截，不静默白屏。
  static const supportedContractVersion = 1;

  static int compareVersions(String a, String b) {
    List<int> parts(String v) => [
      for (final p in v.replaceFirst(RegExp(r'^[vV]'), '').split('.'))
        int.tryParse(p.replaceAll(RegExp(r'[^0-9].*$'), '')) ?? 0,
    ];
    final pa = parts(a);
    final pb = parts(b);
    for (var i = 0; i < pa.length || i < pb.length; i++) {
      final x = i < pa.length ? pa[i] : 0;
      final y = i < pb.length ? pb[i] : 0;
      if (x != y) return x.compareTo(y);
    }
    return 0;
  }

  /// 契约/最低软件版本不满足时返回中文原因，满足返回 null。
  static String? contractIssue(ExtensionConfig config) {
    final contract = config.contractVersion;
    if (contract > supportedContractVersion) {
      return '扩展「${config.name}」需要契约版本 $contract，'
          '当前软件只支持 $supportedContractVersion，请更新软件或扩展';
    }
    final minApp = config.minAppVersion;
    if (minApp != null &&
        compareVersions(MoliAppInfo.versionLabel, minApp) < 0) {
      return '扩展「${config.name}」需要茉莉 $minApp 或更高版本，'
          '当前 ${MoliAppInfo.versionLabel}，请先更新软件';
    }
    return null;
  }

  /// 权限门控：声明了 permissions 才按声明执行（旧扩展未声明
  /// 按历史行为放行，避免升级即全坏；自检会提示补声明）。
  /// 别名归一：net/http→network，cookie/cookies→cookie，
  /// clipboard/copy→clipboard，storage/localStorage→storage。
  static bool permissionAllowed(ExtensionConfig config, String permission) {
    if (config.permissions.isEmpty) return true;
    String norm(String p) => switch (p.trim().toLowerCase()) {
      'net' || 'http' || 'https' => 'network',
      'cookies' => 'cookie',
      'copy' => 'clipboard',
      'localstorage' || 'local-storage' => 'storage',
      final other => other,
    };
    final wanted = norm(permission);
    return config.permissions.map(norm).contains(wanted) ||
        config.permissions.map(norm).contains('*');
  }

  static void requirePermission(ExtensionConfig config, String permission) {
    if (!permissionAllowed(config, permission)) {
      throw FormatException(
        '扩展「${config.name}」未声明 $permission 权限，'
        '请在 config.permissions 里加上后再用',
      );
    }
  }

  /// 失败归因标签：校验/调试列表一眼看出该重登还是修规则。
  static String classifyFailure(Object? error) {
    final text = '$error'.toLowerCase();
    if (text.contains('超时') || text.contains('timeout')) return '网络超时';
    if (text.contains('401') ||
        text.contains('403') ||
        text.contains('登录') ||
        text.contains('未登录') ||
        text.contains('cookie') ||
        text.contains('token')) {
      return '登录态失效';
    }
    if (text.contains('签名') ||
        text.contains('sign') ||
        text.contains('syntax') ||
        text.contains('referenceerror') ||
        text.contains('typeerror') ||
        text.contains('脚本')) {
      return '签名或脚本失效';
    }
    if (text.contains('404') ||
        text.contains('无结果') ||
        text.contains('为空') ||
        text.contains('解析') ||
        text.contains('json')) {
      return '站点改版或无数据';
    }
    if (text.contains('网络') ||
        text.contains('socket') ||
        text.contains('http')) {
      return '网络失败';
    }
    return '其它失败';
  }
}

/// 按扩展 id 的滑动窗口限流（config.rateLimit / concurrentRate，
/// 形如 "20/60000" = 60 秒最多 20 次；缺省 240/60000 防失控
/// 刷站又不误伤聚合搜索与漫画取图）。
class ExtensionRateLimiter {
  ExtensionRateLimiter._();
  static final Map<String, List<int>> _hits = {};

  static ({int max, int windowMs}) parseLimit(Object? raw) {
    final text = '${raw ?? ''}'.trim();
    final m = RegExp(r'^(\d+)\s*/\s*(\d+)$').firstMatch(text);
    if (m == null) return (max: 240, windowMs: 60000);
    final max = int.parse(m.group(1)!).clamp(1, 10000);
    final window = int.parse(m.group(2)!).clamp(1000, 3600000);
    return (max: max, windowMs: window);
  }

  static void check(String extensionId, Object? rawLimit, {int? nowMs}) {
    final limit = parseLimit(rawLimit);
    final now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final hits = _hits.putIfAbsent(extensionId, () => []);
    hits.removeWhere((t) => now - t >= limit.windowMs);
    if (hits.length >= limit.max) {
      throw FormatException(
        '扩展请求太频繁：${limit.windowMs ~/ 1000} 秒内已达 '
        '${limit.max} 次上限（config.rateLimit），稍后再试',
      );
    }
    hits.add(now);
  }

  static void resetForTest() => _hits.clear();
}

/// 终端调试输入前缀（借 Legado 调试页口径）：
/// 普通词=搜索；http(s) 链接=详情；++链接=目录；--链接=正文；
/// 标题::链接=发现条目详情。
enum ExtensionDebugMode { search, detail, chapters, content, discover }

class ExtensionDebugInput {
  const ExtensionDebugInput(this.mode, this.value, {this.title});
  final ExtensionDebugMode mode;
  final String value;
  final String? title;

  static ExtensionDebugInput parse(String raw) {
    final text = raw.trim();
    if (text.startsWith('++')) {
      return ExtensionDebugInput(
        ExtensionDebugMode.chapters,
        text.substring(2).trim(),
      );
    }
    if (text.startsWith('--')) {
      return ExtensionDebugInput(
        ExtensionDebugMode.content,
        text.substring(2).trim(),
      );
    }
    final sep = text.indexOf('::');
    if (sep > 0 && text.substring(sep + 2).trim().startsWith('http')) {
      return ExtensionDebugInput(
        ExtensionDebugMode.discover,
        text.substring(sep + 2).trim(),
        title: text.substring(0, sep).trim(),
      );
    }
    if (text.startsWith('http://') || text.startsWith('https://')) {
      return ExtensionDebugInput(ExtensionDebugMode.detail, text);
    }
    return ExtensionDebugInput(ExtensionDebugMode.search, text);
  }
}

/// 仓库索引一条（repository.json）：数组或 {extensions:[...]}。
class ExtensionRepositoryEntry {
  const ExtensionRepositoryEntry({
    required this.id,
    required this.name,
    required this.downloadUrl,
    this.version = '',
    this.author,
    this.type,
    this.contractVersion,
    this.fileSize,
    this.updatedAt,
    this.status,
  });
  final String id;
  final String name;
  final String downloadUrl;
  final String version;
  final String? author;
  final String? type;
  final int? contractVersion;
  final int? fileSize;
  final String? updatedAt;

  /// 稳定 / 测试 / 实验（索引自报，软件原样显示）。
  final String? status;

  static List<ExtensionRepositoryEntry> parseIndex(String text) {
    final decoded = jsonDecode(text.replaceFirst('\uFEFF', ''));
    final list = decoded is List
        ? decoded
        : decoded is Map
        ? (decoded['extensions'] ?? decoded['items'] ?? const [])
        : const [];
    if (list is! List) {
      throw const FormatException('仓库索引应是数组或 {extensions:[...]}');
    }
    final out = <ExtensionRepositoryEntry>[];
    final seen = <String>{};
    for (final e in list) {
      if (e is! Map) continue;
      final id = '${e['id'] ?? ''}'.trim();
      final url = '${e['downloadUrl'] ?? e['url'] ?? ''}'.trim();
      if (id.isEmpty || url.isEmpty || !seen.add(id)) continue;
      out.add(
        ExtensionRepositoryEntry(
          id: id,
          name: '${e['name'] ?? id}'.trim(),
          downloadUrl: url,
          version: '${e['version'] ?? ''}'.trim(),
          author: e['author']?.toString(),
          type: e['type']?.toString(),
          contractVersion: (e['contractVersion'] as num?)?.toInt(),
          fileSize: (e['fileSize'] as num?)?.toInt(),
          updatedAt: e['updatedAt']?.toString(),
          status: e['status']?.toString(),
        ),
      );
    }
    return out;
  }

  /// 相对已装版本是否有更新（未装也算可安装）。
  bool hasUpdateOver(InstalledExtension? installed) {
    if (installed == null) return true;
    if (version.isEmpty) return false;
    return ExtensionEcosystem.compareVersions(
          version,
          installed.config.version,
        ) >
        0;
  }
}

/// 发布前自检结果：errors 拦截导入，warnings 只提示。
class ExtensionSelfCheck {
  const ExtensionSelfCheck(this.errors, this.warnings);
  final List<String> errors;
  final List<String> warnings;
  bool get ok => errors.isEmpty;
  String get summary => [
    if (errors.isNotEmpty) '错误：${errors.join('；')}',
    if (warnings.isNotEmpty) '提醒：${warnings.join('；')}',
    if (errors.isEmpty && warnings.isEmpty) '自检通过',
  ].join('\n');
}

ExtensionSelfCheck selfCheckExtensionScript(
  String script, {
  ExtensionConfig? config,
}) {
  final errors = <String>[];
  final warnings = <String>[];
  if (script.trim().isEmpty) errors.add('脚本为空');
  if (script.length > 2 * 1024 * 1024) errors.add('脚本超过 2MB 上限');
  if (script.contains('\uFFFD')) warnings.add('含替换字符，疑似编码损坏');
  if (RegExp(r'\beval\s*\(').hasMatch(script) ||
      RegExp(r'new\s+Function\s*\(').hasMatch(script)) {
    warnings.add('含 eval/Function 动态执行，来源需可信');
  }
  if (RegExp(
    r'''(cookie|token|password|authorization|user[-_]?key)\s*[:=]\s*['"][^'"]{8,}['"]''',
    caseSensitive: false,
  ).hasMatch(script)) {
    warnings.add('疑似写死 Cookie/Token/密码，导出时会自动剥离');
  }
  if (config != null) {
    final issue = ExtensionEcosystem.contractIssue(config);
    if (issue != null) errors.add(issue);
    if (config.permissions.isEmpty) {
      warnings.add('未声明 config.permissions（network/storage/cookie/clipboard）');
    }
    final updateUrl = config.updateUrl;
    if (updateUrl != null &&
        !(updateUrl.startsWith('http://') ||
            updateUrl.startsWith('https://'))) {
      errors.add('config.updateUrl 不是 http/https 链接');
    }
  }
  return ExtensionSelfCheck(errors, warnings);
}

/// 导出剥离登录态：脚本里写死的 Cookie/Token/密码/Authorization
/// 字面量与 __cookies 对象值替换为空，公共导出不带账号凭据。
/// 只动敏感键的字符串值，正常逻辑与空占位不受影响。
String stripLoginStateFromScript(String script) {
  var out = script;
  out = out.replaceAllMapped(
    RegExp(
      r'''((?:cookie|token|password|passwd|authorization|user[-_]?key|session)\s*[:=]\s*)(['"`])[^'"`]*\2''',
      caseSensitive: false,
    ),
    (m) => '${m.group(1)}${m.group(2)}${m.group(2)}',
  );
  out = out.replaceAllMapped(
    RegExp(r'(__cookies\s*[:=]\s*)\{[^}]*\}'),
    (m) => '${m.group(1)}{}',
  );
  out = out.replaceAll(RegExp(r'Bearer\s+[A-Za-z0-9._\-]{12,}'), 'Bearer ');
  return out;
}

/// 更新预览：应用前给用户看的新旧对照与影响说明。
class ExtensionUpdatePreview {
  const ExtensionUpdatePreview({
    required this.installed,
    required this.newConfig,
    required this.newScript,
    required this.sameScript,
  });
  final InstalledExtension installed;
  final ExtensionConfig newConfig;
  final String newScript;
  final bool sameScript;

  bool get hasChange => !sameScript;

  String get summary {
    final old = installed.config;
    final lines = <String>[
      '「${old.name}」${old.versionDisplay} → ${newConfig.versionDisplay}',
      'id：${old.id}${newConfig.id == old.id ? '' : ' → ${newConfig.id}'}',
      '类型：${old.type}${newConfig.type == old.type ? '' : ' → ${newConfig.type}'}',
      '脚本：${installed.script.length} → ${newScript.length} 字符',
      if (installed.locked) '该扩展已锁定，更新不会生效（先解锁）',
      '影响：覆盖脚本、清章节缓存；登录/Cookie/存储/宝藏/进度保留',
      '失败自动回滚到当前版本',
    ];
    return lines.join('\n');
  }
}
