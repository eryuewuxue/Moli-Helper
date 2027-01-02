import '../../core/app_theme.dart';
import 'extension_models.dart';

/// 扩展生态地基（batch255）：契约版本、权限、限流、失败归因、
/// 调试前缀与导出剥离登录态的纯逻辑层。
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
  /// 按历史行为放行，避免升级即全坏）。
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
      '影响：覆盖脚本、清章节缓存；登录/Cookie/存储/宝藏/进度保留',
    ];
    return lines.join('\n');
  }
}
