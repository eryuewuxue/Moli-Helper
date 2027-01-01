import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/app_theme.dart';
import '../../widgets/moli_action_row.dart';
import '../../widgets/moli_dialog.dart';
import '../../widgets/moli_floating_page.dart';
import '../../widgets/moli_mark.dart';
import '../../widgets/moli_page_route.dart';
import '../../widgets/moli_snackbar.dart';
import '../browser/browser_screen.dart';
import '../extensions/system_proxy.dart';

/// 关于茉莉（batch173）：设置列表选项点击进入的新页面。
/// 版本号实时读安装包，作者/联系方式/反馈与免责声明、
/// 用户隐私与协议、开源声明都在此页。
class AboutMoliPage extends StatefulWidget {
  const AboutMoliPage({super.key});

  @override
  State<AboutMoliPage> createState() => _AboutMoliPageState();
}

class _AboutMoliPageState extends State<AboutMoliPage> {
  String? _appVersion;
  bool _checkingUpdate = false;

  @override
  void initState() {
    super.initState();
    () async {
      try {
        final version = await const MethodChannel('com.moli.reader/app_info')
            .invokeMethod<String>('getVersion');
        if (mounted && version != null && version.isNotEmpty) {
          setState(() => _appVersion = stripVersionCode(version));
        }
      } catch (_) {
        // 通道缺失时保留兜底版本字样。
      }
    }();
  }

  String get _versionText {
    final v = stripVersionCode(_appVersion ?? MoliAppInfo.versionLabel);
    return v.startsWith('v') ? v : 'v$v';
  }

  /// 点击版本号检测更新（batch187）：查 GitHub 最新 Release，
  /// 有新版弹窗去下载（内置浏览器打开 APK 直链），
  /// 已是最新/失败如实提示。
  Future<void> _checkUpdate() async {
    if (_checkingUpdate) return;
    setState(() => _checkingUpdate = true);
    try {
      // Dart HttpClient 不自动跟随系统代理：不装代理时直连
      // GitHub 被按出口拦截报 403（batch194）。先刷新系统
      // 代理并装上，UA 用浏览器样式。
      await SystemProxy.ensureFresh();
      final client = HttpClient()..findProxy = SystemProxy.findProxy;
      try {
        var tag = '';
        var downloadUrl = '';
        final request = await client
            .getUrl(
              Uri.parse(
                'https://api.github.com/repos/eryuewuxue/Moli-Helper/releases/latest',
              ),
            )
            .timeout(const Duration(seconds: 20));
        request.headers.set(
          HttpHeaders.acceptHeader,
          'application/vnd.github+json',
        );
        request.headers.set(
          HttpHeaders.userAgentHeader,
          'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 '
          '(KHTML, like Gecko) Chrome/126.0 Mobile Safari/537.36',
        );
        final response = await request.close().timeout(
          const Duration(seconds: 20),
        );
        final body = await response.transform(utf8.decoder).join();
        if (response.statusCode == 200) {
          final json = (jsonDecode(body) as Map).cast<String, dynamic>();
          tag = '${json['tag_name'] ?? ''}'.trim();
          downloadUrl = '${json['html_url'] ?? ''}';
          final assets = json['assets'];
          if (assets is List) {
            for (final asset in assets) {
              if (asset is Map &&
                  '${asset['name']}'.toLowerCase().endsWith('.apk')) {
                downloadUrl = '${asset['browser_download_url']}';
                break;
              }
            }
          }
        } else {
          // API 未登录限流也报 403：改走 releases/latest 跳转，
          // 从 Location 解析最新 tag，不依赖 API 配额。
          final fallback = await _latestTagViaRedirect(client);
          if (fallback == null) {
            throw HttpException('HTTP ${response.statusCode}');
          }
          tag = fallback;
          downloadUrl =
              'https://github.com/eryuewuxue/Moli-Helper/releases/tag/$tag';
        }
        if (tag.isEmpty) throw const FormatException('没有版本号');
        if (!mounted) return;
        if (!isNewerVersion(tag, _versionText)) {
          showMoliSnackBar(context, '已是最新版本 $_versionText');
          return;
        }
        final go = await showMoliDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('有新版本'),
            content: Text('最新版本 $tag，当前 $_versionText。'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('以后再说'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('去下载'),
              ),
            ],
          ),
        );
        if (go == true && mounted && downloadUrl.isNotEmpty) {
          await Navigator.of(context).push(
            MoliPageRoute<void>(
              builder: (_) => BrowserScreen(initialUrl: downloadUrl),
            ),
          );
        }
      } finally {
        client.close(force: true);
      }
    } catch (e) {
      if (mounted) showMoliSnackBar(context, '检测更新失败：$e');
    } finally {
      if (mounted) setState(() => _checkingUpdate = false);
    }
  }

  /// API 403 兜底：GET releases/latest 不跟随跳转，
  /// Location 形如 .../releases/tag/v0.0.89，解析 tag。
  Future<String?> _latestTagViaRedirect(HttpClient client) async {
    try {
      final request = await client
          .getUrl(
            Uri.parse(
              'https://github.com/eryuewuxue/Moli-Helper/releases/latest',
            ),
          )
          .timeout(const Duration(seconds: 20));
      request.followRedirects = false;
      request.headers.set(
        HttpHeaders.userAgentHeader,
        'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 '
        '(KHTML, like Gecko) Chrome/126.0 Mobile Safari/537.36',
      );
      final response = await request.close().timeout(
        const Duration(seconds: 20),
      );
      await response.drain<void>();
      return releaseTagFromLocation(
        response.headers.value(HttpHeaders.locationHeader),
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> _copy(String text, String message) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) showMoliSnackBar(context, message);
  }

  void _showText(String title, String body) {
    showMoliDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: SingleChildScrollView(child: SelectableText(body)),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final semantic = MoliSemanticColors.of(context);
    return MoliFloatingScaffold(
      title: '关于茉莉',
      body: ListView(
        padding: EdgeInsets.fromLTRB(
          18,
          MoliFloatingScaffold.topPadding(context) + 6,
          18,
          MoliFloatingScaffold.bottomPadding(context),
        ),
        children: [
          Container(
            key: const ValueKey('about-intro'),
            padding: const EdgeInsets.fromLTRB(16, 20, 16, 16),
            decoration: BoxDecoration(
              color: semantic.card,
              borderRadius: MoliRadius.mediumBorder,
              border: Border.all(color: semantic.hairline),
              boxShadow: MoliShadow.card(Theme.of(context).brightness),
            ),
            child: Column(
              children: [
                Container(
                  width: 88,
                  height: 88,
                  decoration: BoxDecoration(
                    color: semantic.card,
                    shape: BoxShape.circle,
                    border: Border.all(color: semantic.hairline),
                    boxShadow: MoliShadow.card(Theme.of(context).brightness),
                  ),
                  alignment: Alignment.center,
                  child: Semantics(
                    label: '茉莉助手图标',
                    image: true,
                    child: const MoliMark(size: 58),
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  '茉莉助手',
                  style: MoliType.serif(
                    fontSize: 24,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 2,
                    color: scheme.onSurface,
                  ),
                ),
                const SizedBox(height: 6),
                // 版本号在「茉莉助手」下面，点击检测更新
                // （batch187）；不带括号里的 versionCode。
                InkWell(
                  key: const ValueKey('about-version'),
                  borderRadius: BorderRadius.circular(999),
                  onTap: _checkUpdate,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    child: Text(
                      _checkingUpdate ? '检测更新中…' : '$_versionText · 检测更新',
                      style: MoliType.sans(
                        fontSize: 12.5,
                        color: scheme.primary,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  '欢迎大家使用的本地优先阅读器，小说、漫画、音频、视频都能装。'
                  '本地书导入就能看，在线内容靠纯 JS 扩展，软件自动用对应的容器打开。'
                  '有意见和建议欢迎提出。',
                  textAlign: TextAlign.center,
                  style: MoliType.sans(
                    fontSize: 13.5,
                    height: 1.65,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Container(
            decoration: BoxDecoration(
              color: semantic.card,
              borderRadius: MoliRadius.mediumBorder,
              border: Border.all(color: semantic.hairline),
              boxShadow: MoliShadow.card(Theme.of(context).brightness),
            ),
            child: ClipRRect(
              borderRadius: MoliRadius.mediumBorder,
              child: Column(
                children: [
                  const MoliActionRow(
                    key: ValueKey('about-author'),
                    icon: Icons.person_outline_rounded,
                    title: '作者',
                    subtitle: 'Ey',
                    onTap: null,
                  ),
                  Divider(
                    height: 1,
                    indent: MoliSpace.lg,
                    endIndent: MoliSpace.lg,
                    color: semantic.hairline,
                  ),
                  MoliActionRow(
                    key: const ValueKey('about-contact'),
                    icon: Icons.mail_outline_rounded,
                    title: '联系作者',
                    subtitle: 'eryuewuxue@gmail.com',
                    onTap: () => _copy('eryuewuxue@gmail.com', '邮箱已复制'),
                  ),
                  Divider(
                    height: 1,
                    indent: MoliSpace.lg,
                    endIndent: MoliSpace.lg,
                    color: semantic.hairline,
                  ),
                  MoliActionRow(
                    key: const ValueKey('about-feedback'),
                    icon: Icons.bug_report_outlined,
                    title: '优化建议和 bug 反馈',
                    subtitle: 'QQ 1820480783',
                    onTap: () => _copy('1820480783', 'QQ 号已复制'),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Container(
            decoration: BoxDecoration(
              color: semantic.card,
              borderRadius: MoliRadius.mediumBorder,
              border: Border.all(color: semantic.hairline),
              boxShadow: MoliShadow.card(Theme.of(context).brightness),
            ),
            child: ClipRRect(
              borderRadius: MoliRadius.mediumBorder,
              child: Column(
                children: [
                  MoliActionRow(
                    key: const ValueKey('settings-disclaimer'),
                    showChevron: true,
                    icon: Icons.info_outlined,
                    title: '免责声明',
                    subtitle: '内容来源与使用责任',
                    onTap: () => _showText(
                      '免责声明',
                      '茉莉助手仅提供本地阅读与扩展运行环境，软件本身不提供、不存储任何书籍、漫画、音频、视频内容。'
                          '扩展与其中内容均来自用户自行导入或访问的第三方来源，其合法性、准确性与可用性由来源方负责。'
                          '请勿将本软件用于侵犯他人合法权益的用途；因使用第三方内容产生的纠纷与责任，由使用者自行承担。'
                          '软件按现状提供，不保证无故障或持续可用；重要数据请自行备份。',
                    ),
                  ),
                  Divider(
                    height: 1,
                    indent: MoliSpace.lg,
                    endIndent: MoliSpace.lg,
                    color: semantic.hairline,
                  ),
                  MoliActionRow(
                    key: const ValueKey('settings-privacy'),
                    showChevron: true,
                    icon: Icons.privacy_tip_outlined,
                    title: '用户隐私与协议',
                    subtitle: '数据只保存在本机',
                    onTap: () => _showText(
                      '用户隐私与协议',
                      '书籍、进度、书签、划线、笔记与设置只保存在本机，系统云备份已关闭，软件不收集、不上传你的个人数据。'
                          '使用扩展访问网络时，请求直接发往扩展声明的第三方站点，相关站点可能记录其自身的访问日志，请查阅其隐私政策。'
                          '继续使用本软件即表示你同意：仅在合法范围内使用，自行保管本地数据与备份，卸载或换机前先导出备份。',
                    ),
                  ),
                  Divider(
                    height: 1,
                    indent: MoliSpace.lg,
                    endIndent: MoliSpace.lg,
                    color: semantic.hairline,
                  ),
                  MoliActionRow(
                    key: const ValueKey('settings-open-source'),
                    showChevron: true,
                    icon: Icons.code_rounded,
                    title: '开源声明',
                    subtitle: '所用开源组件与许可',
                    onTap: () => _showText(
                      '开源声明',
                      '本软件基于 Flutter 框架开发，使用了 QuickJS、Drift/SQLite、OkHttp 等开源组件，'
                          '其版权归各自作者所有，并遵循其各自的开源许可证（如 MIT、Apache-2.0、BSD 等）。'
                          '感谢开源社区。组件许可证原文随其发行包提供，可在对应项目仓库查阅。',
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 去掉版本号后面括号里的数字（versionCode）：`0.0.87 (114)` -> `0.0.87`。
String stripVersionCode(String version) =>
    version.replaceAll(RegExp(r'\s*\([^)]*\)\s*$'), '').trim();

/// releases/latest 跳转 Location -> tag（如 v0.0.89）。
String? releaseTagFromLocation(String? location) {
  if (location == null || location.isEmpty) return null;
  final match = RegExp(r'/releases/tag/([^/?#]+)').firstMatch(location);
  final tag = match?.group(1)?.trim() ?? '';
  return tag.isEmpty ? null : Uri.decodeComponent(tag);
}

/// [latest] 是否比 [current] 新（数字段逐段比，容忍 v 前缀）。
bool isNewerVersion(String latest, String current) {
  List<int> parts(String v) => [
    for (final p in stripVersionCode(
      v,
    ).replaceFirst(RegExp(r'^v'), '').split('.'))
      int.tryParse(p.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0,
  ];
  final a = parts(latest);
  final b = parts(current);
  for (var i = 0; i < a.length || i < b.length; i++) {
    final x = i < a.length ? a[i] : 0;
    final y = i < b.length ? b[i] : 0;
    if (x != y) return x > y;
  }
  return false;
}
