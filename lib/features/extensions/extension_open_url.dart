import 'dart:async' show unawaited;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;

import '../../widgets/moli_page_route.dart';
import '../../widgets/moli_snackbar.dart';
import '../browser/browser_screen.dart';
import '../browser/browser_url.dart';
import '../browser/webview_cookies.dart';
import 'extension_models.dart';
import 'extension_runtime.dart';

/// 扩展打开网页的动作契约（用户后台/注册/打赏/发布页等网页按钮）：
/// 按钮 handler 返回 `{openUrl: "https://…"}`，或带登录态
/// `{openUrl: "https://…", cookies: "a=1; b=2"}`；也可直接调
/// `await moli.ui.openUrl(url, {cookies})`。软件用内置浏览器打开，
/// 不再把网址当提示文字显示。相对地址按 config homepage/baseUrl 补全；
/// 未显式给 cookies 时自动带该扩展在目标站点的 Cookie jar。
class ExtensionOpenUrlRequest {
  const ExtensionOpenUrlRequest({required this.url, this.cookies});

  final String url;
  final String? cookies;
}

/// 从 handler 返回值解析 openUrl 动作；无此动作返回 null。
/// 兼容 `{openUrl:{url,cookies}}` 与 `{action:"openUrl",url,cookies}`。
ExtensionOpenUrlRequest? extensionOpenUrlRequestOf(dynamic result) {
  if (result is! Map) return null;
  final map = result.cast<dynamic, dynamic>();
  dynamic raw = map['openUrl'] ?? map['openBrowser'];
  if (raw == null && '${map['action'] ?? ''}' == 'openUrl') {
    raw = map['url'];
  }
  if (raw == null) return null;
  String? cookiesOf(Map<dynamic, dynamic> m) {
    final c = (m['cookies'] ?? m['cookie'])?.toString().trim();
    return (c == null || c.isEmpty) ? null : c;
  }

  if (raw is Map) {
    final inner = raw.cast<dynamic, dynamic>();
    final url = '${inner['url'] ?? inner['href'] ?? ''}'.trim();
    if (url.isEmpty) return null;
    return ExtensionOpenUrlRequest(
      url: url,
      cookies: cookiesOf(inner) ?? cookiesOf(map),
    );
  }
  final url = '$raw'.trim();
  if (url.isEmpty) return null;
  return ExtensionOpenUrlRequest(url: url, cookies: cookiesOf(map));
}

/// 扩展复制动作契约（QQ 群号/口令/链接等点击复制）：按钮 handler
/// 返回 `{copyText: "1097919737", message: "群号已复制"}`，
/// 兼容 `{copy: "..."}` 与 `{action:"copy", text:"..."}`。
/// 软件写入系统剪贴板；message 缺省时调用方提示「已复制」。
String? extensionCopyTextOf(dynamic result) {
  if (result is! Map) return null;
  final map = result.cast<dynamic, dynamic>();
  dynamic raw = map['copyText'] ?? map['copy'];
  if (raw == null && '${map['action'] ?? ''}' == 'copy') {
    raw = map['text'] ?? map['value'];
  }
  if (raw == null) return null;
  final text = '$raw';
  return text.isEmpty ? null : text;
}

/// 执行复制动作：有 copyText 时写剪贴板并返回复制的文本，
/// 否则返回 null。调用方据此决定提示文案。
Future<String?> applyExtensionCopyAction(dynamic result) async {
  final text = extensionCopyTextOf(result);
  if (text == null) return null;
  await Clipboard.setData(ClipboardData(text: text));
  return text;
}

/// 扩展声明的相对地址基准：homepage 优先，其次 raw baseUrl/url。
String? extensionBaseUrlOf(ExtensionConfig config) {
  final raw = config.raw;
  for (final v in [config.homepage, raw['baseUrl'], raw['url']]) {
    final s = v?.toString().trim() ?? '';
    if (s.isNotEmpty) return s;
  }
  return null;
}

/// 把扩展给的地址解析为可加载的 http/https URL；无效返回 null。
/// 只放行网页地址：javascript:/data:/file:/intent: 等 scheme 一律拒绝，
/// 不像地址栏输入那样转必应搜索（扩展动作给错地址要明确报错）。
Uri? resolveExtensionOpenUrl(String raw, {String? baseUrl}) {
  final text = raw.trim();
  if (text.isEmpty || RegExp(r'\s').hasMatch(text)) return null;
  Uri? uri;
  if (text.startsWith('//')) {
    uri = Uri.tryParse('https:$text');
  } else if (text.startsWith('/')) {
    final base = baseUrl == null ? null : Uri.tryParse(baseUrl.trim());
    if (base == null || base.host.isEmpty) return null;
    uri = base.resolve(text);
  } else {
    final scheme = RegExp(r'^([a-zA-Z][a-zA-Z0-9+.-]*):')
        .firstMatch(text)
        ?.group(1)
        ?.toLowerCase();
    if (scheme == 'http' || scheme == 'https') {
      uri = Uri.tryParse(text);
    } else if (scheme != null &&
        !RegExp(r'^[a-zA-Z][a-zA-Z0-9+.-]*:\d+([/?#]|$)').hasMatch(text)) {
      // 非 http(s) scheme（host:port 形态除外）拒绝。
      return null;
    } else {
      // 裸域名/host:port：与地址栏同一判据补 scheme；
      // 判不出是网址时 resolveInput 会转必应搜索，这里视为无效。
      final resolved = MoliBrowserUrl.resolveInput(text);
      if (resolved.host == 'www.bing.com' &&
          !text.toLowerCase().contains('bing.com')) {
        // 相对路径（user、./user）按 base 补全。
        final base = baseUrl == null ? null : Uri.tryParse(baseUrl.trim());
        if (base == null || base.host.isEmpty) return null;
        uri = base.resolve(text);
      } else {
        uri = resolved;
      }
    }
  }
  if (uri == null ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty) {
    return null;
  }
  return uri;
}

/// 用内置浏览器打开扩展给的网页。返回是否已打开；
/// 地址无效时提示并返回 false（不静默、不转搜索）。
/// [cookieProvider] 供调用方补该扩展在目标站点的 Cookie jar，
/// 与动作显式 cookies 合并（显式值优先）。[cookieSink]
/// 官网登录后回读 Cookie 同步进该扩展 jar（batch247）。
Future<bool> openExtensionUrl(
  BuildContext context,
  ExtensionOpenUrlRequest request, {
  String? baseUrl,
  Future<String?> Function(Uri uri)? cookieProvider,
  BrowserCookieSink? cookieSink,
}) async {
  final uri = resolveExtensionOpenUrl(request.url, baseUrl: baseUrl);
  if (uri == null) {
    if (context.mounted) {
      showMoliSnackBar(context, '扩展给的网址无效：${request.url}');
    }
    return false;
  }
  var cookies = request.cookies;
  if (cookieProvider != null) {
    try {
      final jar = await cookieProvider(uri);
      if (jar != null && jar.trim().isNotEmpty) {
        cookies = ExtensionRuntime.mergeCookies(jar, cookies ?? '');
      }
    } catch (_) {
      // Cookie jar 读取失败不挡打开网页，页面内可重新登录。
    }
  }
  if (!context.mounted) return false;
  unawaited(
    Navigator.of(context).push(
      MoliPageRoute<void>(
        builder: (_) => BrowserScreen(
          initialUrl: uri.toString(),
          initialCookies: cookies,
          onCookiesChanged: cookieSink,
        ),
      ),
    ),
  );
  return true;
}
