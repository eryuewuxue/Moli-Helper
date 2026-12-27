import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../core/app_theme.dart';
import '../../widgets/floating_button.dart';
import '../../widgets/moli_floating_page.dart';
import '../../widgets/moli_snackbar.dart';
import 'browser_url.dart';

/// 内置浏览器：微软 Edge 形态——必应搜索首页落地，地址栏是顶部
/// 悬浮胶囊（输入网址直达、输入词走必应搜索），前进/后退/主页
/// 在底部悬浮胶囊，加载进度是地址栏下的一条细线。
///
/// 悬浮形态与软件一致：复用 [MoliFloatingScaffold] 的标题位
/// （此处放地址胶囊）、圆形按钮与上下模糊带；网页本体在悬浮层
/// 之间留白，不被地址栏和底栏压住。系统返回先退网页历史，
/// 退无可退才离开本页；左上圆形返回键始终直接离开本页。
class BrowserScreen extends StatefulWidget {
  const BrowserScreen({super.key, this.initialUrl});

  /// 初始地址；为空时打开必应首页。经 [MoliBrowserUrl.resolveInput]
  /// 归一化，与地址栏输入同一判据。
  final String? initialUrl;

  @override
  State<BrowserScreen> createState() => _BrowserScreenState();
}

class _BrowserScreenState extends State<BrowserScreen> {
  late final WebViewController _controller;
  final _addressController = TextEditingController();
  final _addressFocus = FocusNode();

  int _progress = 0;
  bool _canGoBack = false;
  bool _canGoForward = false;
  String _currentUrl = MoliBrowserUrl.home;
  String? _pageTitle;
  String? _loadError;

  /// 外部 scheme 拦截提示的节流：同一页面连发 intent: 跳转时
  /// 只提示一次，避免 snackbar 排队刷屏。
  DateTime? _lastBlockedAt;

  @override
  void initState() {
    super.initState();
    final initial = widget.initialUrl == null
        ? MoliBrowserUrl.homeUri
        : MoliBrowserUrl.resolveInput(widget.initialUrl!);
    _currentUrl = initial.toString();
    _addressController.text = _currentUrl;
    _addressFocus.addListener(_onAddressFocusChanged);
    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..enableZoom(true)
      ..setNavigationDelegate(
        NavigationDelegate(
          onProgress: (progress) {
            if (mounted) setState(() => _progress = progress);
          },
          onPageStarted: (url) {
            if (!mounted) return;
            setState(() {
              _loadError = null;
              _currentUrl = url;
            });
            _syncAddress(url);
          },
          onPageFinished: (url) {
            if (!mounted) return;
            setState(() {
              _progress = 100;
              _currentUrl = url;
            });
            _syncAddress(url);
            unawaited(_refreshNavState());
          },
          onUrlChange: (change) {
            final url = change.url;
            if (url == null || !mounted) return;
            setState(() => _currentUrl = url);
            _syncAddress(url);
            unawaited(_refreshNavState());
          },
          onWebResourceError: (error) {
            if (!mounted || error.isForMainFrame == false) return;
            setState(() {
              _progress = 100;
              _loadError = error.description;
            });
          },
          onNavigationRequest: (request) {
            final uri = Uri.tryParse(request.url);
            if (uri != null && MoliBrowserUrl.isLoadable(uri)) {
              return NavigationDecision.navigate;
            }
            // intent:/market: 等外部应用 scheme 不放行：内置浏览器
            // 只浏览网页，不替网页拉起其它应用。
            final now = DateTime.now();
            if (mounted &&
                (_lastBlockedAt == null ||
                    now.difference(_lastBlockedAt!) >
                        const Duration(seconds: 3))) {
              _lastBlockedAt = now;
              showMoliSnackBar(context, '已阻止网页打开外部应用');
            }
            return NavigationDecision.prevent;
          },
        ),
      )
      ..loadRequest(initial);
  }

  @override
  void dispose() {
    _addressFocus.removeListener(_onAddressFocusChanged);
    _addressFocus.dispose();
    _addressController.dispose();
    super.dispose();
  }

  void _onAddressFocusChanged() {
    if (_addressFocus.hasFocus) {
      // 聚焦即全选（Edge 行为）：直接打字就是新搜索/新网址。
      _addressController.selection = TextSelection(
        baseOffset: 0,
        extentOffset: _addressController.text.length,
      );
    } else {
      _syncAddress(_currentUrl, force: true);
    }
    if (mounted) setState(() {});
  }

  /// 地址栏未聚焦时跟随当前 URL；聚焦编辑中不打断用户输入。
  void _syncAddress(String url, {bool force = false}) {
    if (!force && _addressFocus.hasFocus) return;
    if (_addressController.text == url) return;
    _addressController.value = TextEditingValue(
      text: url,
      selection: TextSelection.collapsed(offset: url.length),
    );
  }

  Future<void> _refreshNavState() async {
    final back = await _controller.canGoBack();
    final forward = await _controller.canGoForward();
    final title = await _controller.getTitle();
    if (!mounted) return;
    setState(() {
      _canGoBack = back;
      _canGoForward = forward;
      _pageTitle = (title == null || title.trim().isEmpty) ? null : title;
    });
  }

  void _submitAddress(String input) {
    final uri = MoliBrowserUrl.resolveInput(input);
    _addressFocus.unfocus();
    setState(() {
      _loadError = null;
      _currentUrl = uri.toString();
    });
    _syncAddress(uri.toString(), force: true);
    unawaited(_controller.loadRequest(uri));
  }

  Future<void> _copyLink() async {
    await Clipboard.setData(ClipboardData(text: _currentUrl));
    if (mounted) showMoliSnackBar(context, '链接已复制');
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final semantic = MoliSemanticColors.of(context);
    final isSecure = _currentUrl.startsWith('https://');
    final loading = _progress > 0 && _progress < 100;

    return PopScope(
      // 系统返回先退网页历史；无历史时才放行离开本页。
      canPop: !_canGoBack,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _canGoBack) unawaited(_controller.goBack());
      },
      child: MoliFloatingScaffold(
        title: '内置浏览器',
        // 左上返回键始终离开本页（网页后退在底部胶囊），故绕开
        // PopScope 的历史拦截直接 pop。
        onBack: () => Navigator.of(context).pop(),
        center: MoliFloatingCapsule(
          padding: const EdgeInsets.only(left: 14, right: 6),
          child: Row(
            children: [
              Icon(
                _addressFocus.hasFocus
                    ? Icons.search_rounded
                    : isSecure
                    ? Icons.lock_outline_rounded
                    : Icons.language_outlined,
                size: 17,
                color: semantic.secondary,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: TextField(
                  controller: _addressController,
                  focusNode: _addressFocus,
                  keyboardType: TextInputType.url,
                  textInputAction: TextInputAction.go,
                  autocorrect: false,
                  enableSuggestions: false,
                  maxLines: 1,
                  style: MoliType.sans(fontSize: 14, color: scheme.onSurface),
                  decoration: InputDecoration(
                    isDense: true,
                    border: InputBorder.none,
                    hintText: '搜索或输入网址',
                    hintStyle: MoliType.sans(
                      fontSize: 14,
                      color: semantic.secondary,
                    ),
                    contentPadding: const EdgeInsets.symmetric(vertical: 12),
                  ),
                  onSubmitted: _submitAddress,
                ),
              ),
              if (_addressFocus.hasFocus && _addressController.text.isNotEmpty)
                IconButton(
                  tooltip: '清除',
                  visualDensity: VisualDensity.compact,
                  icon: Icon(
                    Icons.close_rounded,
                    size: 18,
                    color: semantic.secondary,
                  ),
                  onPressed: () => setState(_addressController.clear),
                ),
            ],
          ),
        ),
        trailing: [
          MoliFloatingButton(
            icon: Icons.refresh_rounded,
            tooltip: '刷新',
            onPressed: () => unawaited(_controller.reload()),
          ),
        ],
        bottomBar: _BrowserBottomBar(
          canGoBack: _canGoBack,
          canGoForward: _canGoForward,
          title: _pageTitle,
          onBack: () => unawaited(_controller.goBack()),
          onForward: () => unawaited(_controller.goForward()),
          onHome: () => _submitAddress(MoliBrowserUrl.home),
          onCopyLink: () => unawaited(_copyLink()),
        ),
        body: Column(
          children: [
            SizedBox(height: MoliFloatingScaffold.topPadding(context)),
            // 加载进度细线：贴在地址胶囊下方，加载完淡出。
            AnimatedOpacity(
              opacity: loading ? 1 : 0,
              duration: const Duration(milliseconds: 200),
              child: LinearProgressIndicator(
                value: loading ? _progress / 100 : 1,
                minHeight: 2.5,
                color: semantic.accent,
                backgroundColor: semantic.accentSoft,
              ),
            ),
            Expanded(
              child: Stack(
                children: [
                  Positioned.fill(
                    child: WebViewWidget(controller: _controller),
                  ),
                  if (_loadError != null)
                    Positioned.fill(
                      child: ColoredBox(
                        color: scheme.surface,
                        child: Center(
                          child: Padding(
                            padding: const EdgeInsets.all(MoliSpace.xl),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.cloud_off_outlined,
                                  size: 40,
                                  color: semantic.secondary,
                                ),
                                const SizedBox(height: MoliSpace.md),
                                Text(
                                  '页面加载失败',
                                  style: MoliType.serif(
                                    fontSize: 17,
                                    fontWeight: FontWeight.w700,
                                    color: scheme.onSurface,
                                  ),
                                ),
                                const SizedBox(height: MoliSpace.sm),
                                Text(
                                  _loadError!,
                                  textAlign: TextAlign.center,
                                  style: MoliType.sans(
                                    fontSize: 12.5,
                                    height: 1.5,
                                    color: semantic.secondary,
                                  ),
                                ),
                                const SizedBox(height: MoliSpace.lg),
                                MoliFloatingButton(
                                  icon: Icons.refresh_rounded,
                                  tooltip: '重试',
                                  label: '重试',
                                  onPressed: () =>
                                      unawaited(_controller.reload()),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            SizedBox(
              height: MoliFloatingScaffold.bottomPadding(context, hasBar: true),
            ),
          ],
        ),
      ),
    );
  }
}

/// 底部悬浮胶囊：后退 / 前进 / 必应主页 / 复制链接，中间是当前
/// 页标题（无标题时留空）。与软件其它底部胶囊同一材质。
class _BrowserBottomBar extends StatelessWidget {
  const _BrowserBottomBar({
    required this.canGoBack,
    required this.canGoForward,
    required this.title,
    required this.onBack,
    required this.onForward,
    required this.onHome,
    required this.onCopyLink,
  });

  final bool canGoBack;
  final bool canGoForward;
  final String? title;
  final VoidCallback onBack;
  final VoidCallback onForward;
  final VoidCallback onHome;
  final VoidCallback onCopyLink;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final semantic = MoliSemanticColors.of(context);

    Widget button({
      required IconData icon,
      required String tooltip,
      required VoidCallback? onPressed,
    }) {
      return IconButton(
        tooltip: tooltip,
        onPressed: onPressed,
        icon: Icon(icon, size: 22),
        color: scheme.onSurface,
        disabledColor: semantic.secondary.withValues(alpha: 0.4),
        constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
      );
    }

    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: MoliRadius.pillBorder,
        boxShadow: MoliShadow.floating(Theme.of(context).brightness),
      ),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: semantic.card,
          borderRadius: MoliRadius.pillBorder,
          border: Border.all(color: semantic.hairline, width: 0.8),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6),
          child: Row(
            children: [
              button(
                icon: Icons.arrow_back_ios_new_rounded,
                tooltip: '后退',
                onPressed: canGoBack ? onBack : null,
              ),
              button(
                icon: Icons.arrow_forward_ios_rounded,
                tooltip: '前进',
                onPressed: canGoForward ? onForward : null,
              ),
              button(
                icon: Icons.home_outlined,
                tooltip: '必应主页',
                onPressed: onHome,
              ),
              Expanded(
                child: Text(
                  title ?? '',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: MoliType.sans(
                    fontSize: 12.5,
                    color: semantic.secondary,
                  ),
                ),
              ),
              button(
                icon: Icons.link_rounded,
                tooltip: '复制链接',
                onPressed: onCopyLink,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
