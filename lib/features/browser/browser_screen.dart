import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../core/app_theme.dart';
import '../../widgets/edge_blur_band.dart';
import '../../widgets/floating_button.dart';
import '../../widgets/moli_page_route.dart';
import '../../widgets/moli_snackbar.dart';
import '../../widgets/moli_spinner.dart';
import 'browser_url.dart';
import 'webview_cookies.dart';

/// 内置浏览器：微软 Edge 形态——必应搜索首页落地，地址栏输入网址
/// 直达、输入词走必应搜索；加载进度是顶部块底边的一条细线。
///
/// 全部操作收进顶部一个悬浮块（[BrowserTopBar]）：第一行离开本页 /
/// 地址 / 刷新，第二行网页后退 / 前进 / 必应主页 / 页标题 / 复制
/// 链接，不再有顶部多块与底部胶囊。顶部边缘模糊带与「我的」页同高
/// （top insets.top+150），网页本体顶部让开悬浮块、底部铺满到
/// 屏幕底边（无底部留白与底模糊带，末行内容不被遮）。系统返回先退网页历史，
/// 退无可退才离开本页；块内左上返回键始终直接离开本页。
class BrowserScreen extends StatefulWidget {
  const BrowserScreen({
    super.key,
    this.initialUrl,
    this.initialCookies,
    this.onCookiesChanged,
  });

  /// 初始地址；为空时打开必应首页。经 [MoliBrowserUrl.resolveInput]
  /// 归一化，与地址栏输入同一判据。
  final String? initialUrl;

  /// 打开前预置到初始站点域名的 Cookie 头串（`a=1; b=2`）：
  /// 扩展 openUrl 打开用户后台等网页时带上扩展登录态，
  /// 页面打开即已登录，不必在网页里再登一次。
  final String? initialCookies;

  /// Cookie 回读同步（batch247）：扩展 openUrl 打开官网登录
  /// 页时传入。页面完成/地址变化/停留期间/退出时回读
  /// WebView Cookie 交回调落进该扩展 jar；普通浏览不传、
  /// 不同步。回调收到访问过的每个站点地址与原始头串。
  final BrowserCookieSink? onCookiesChanged;

  @override
  State<BrowserScreen> createState() => _BrowserScreenState();
}

class _BrowserScreenState extends State<BrowserScreen> {
  late final WebViewController _controller;
  final _addressController = TextEditingController();
  final _addressFocus = FocusNode();

  /// 加载进度走 notifier 只刷新进度细线：onProgress 在加载期
  /// 高频回调，旧逻辑每回调 setState 整页重建（平台视图+
  /// 模糊带+顶栏），是浏览器加载掉帧主因之一。
  final _progress = ValueNotifier<int>(0);
  bool _navRefreshing = false;
  bool _navRefreshPending = false;
  Timer? _navRefreshTimer;

  /// 平台视图延后到入场转场播完才挂载（batch131）：混合合成的
  /// WebView 在转场期逐帧改尺寸/位置是进浏览器掉帧主因，
  /// 转场期只出顶栏+骨架光圈，落位后一次挂载再发首个请求。
  bool _webViewReady = false;
  bool _backgroundSet = false;
  bool _canGoBack = false;
  bool _canGoForward = false;
  String _currentUrl = MoliBrowserUrl.home;
  String? _pageTitle;
  String? _loadError;

  /// 外部 scheme 拦截提示的节流：同一页面连发 intent: 跳转时
  /// 只提示一次，避免 snackbar 排队刷屏。
  DateTime? _lastBlockedAt;

  /// Cookie 回读（batch247）：记录本会话访问过的站点地址
  /// （含登录跳转的中间域），去重后逐个回读同步；同址
  /// 头串未变不重复回调。停留期间定时回读，覆盖 SPA
  /// 登录不跳页只 Set-Cookie 的情况。
  final _cookieSyncUrls = <String>{};
  final _lastSyncedCookies = <String, String>{};
  Timer? _cookieSyncTimer;
  Timer? _cookiePollTimer;
  bool _cookieSyncing = false;
  bool _cookieSyncPending = false;

  @override
  void initState() {
    super.initState();
    final initial = widget.initialUrl == null
        ? MoliBrowserUrl.homeUri
        : MoliBrowserUrl.resolveInput(widget.initialUrl!);
    _currentUrl = initial.toString();
    _trackCookieUrl(_currentUrl);
    if (widget.onCookiesChanged != null) {
      _cookiePollTimer = Timer.periodic(
        const Duration(seconds: 2),
        (_) => _scheduleCookieSync(),
      );
    }
    _addressController.text = _currentUrl;
    _addressFocus.addListener(_onAddressFocusChanged);
    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..enableZoom(true)
      ..setNavigationDelegate(
        NavigationDelegate(
          onProgress: (progress) {
            // 进度量化到 5% 步进：细线肉眼无差，加载期少重绘。
            final stepped = progress >= 100 ? 100 : (progress ~/ 5) * 5;
            if (_progress.value != stepped) _progress.value = stepped;
          },
          onPageStarted: (url) {
            _trackCookieUrl(url);
            if (!mounted) return;
            if (_loadError != null || _currentUrl != url) {
              setState(() {
                _loadError = null;
                _currentUrl = url;
              });
            }
            _syncAddress(url);
          },
          onPageFinished: (url) {
            _trackCookieUrl(url);
            _scheduleCookieSync();
            if (!mounted) return;
            _progress.value = 100;
            if (_currentUrl != url) setState(() => _currentUrl = url);
            _syncAddress(url);
            unawaited(_refreshNavState());
          },
          onUrlChange: (change) {
            final url = change.url;
            if (url == null) return;
            _trackCookieUrl(url);
            _scheduleCookieSync();
            if (!mounted) return;
            // SPA 高频 urlChange：同址不重建整页。
            if (_currentUrl != url) setState(() => _currentUrl = url);
            _syncAddress(url);
            _scheduleNavRefresh();
          },
          onWebResourceError: (error) {
            if (!mounted || error.isForMainFrame == false) return;
            _progress.value = 100;
            setState(() => _loadError = error.description);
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
      );
    // 转场期只建骨架（顶栏+模糊带），Cookie 预置与首个请求
    // 等入场动画播完再启动：WebView 平台视图创建+页面加载
    // 压在转场期会冻住动画（同详情/播放器根因）。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_loadInitial(initial));
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_backgroundSet) {
      _backgroundSet = true;
      // WebView 底色跟随主题，加载期不闪白块。
      unawaited(
        _controller.setBackgroundColor(Theme.of(context).colorScheme.surface),
      );
    }
  }

  /// 先把预置 Cookie 写进 WebView 的 Cookie 存储再加载，
  /// 否则首个请求不带登录态、后台页会先跳登录页。
  Future<void> _loadInitial(Uri initial) async {
    final raw = widget.initialCookies?.trim() ?? '';
    if (raw.isNotEmpty && initial.host.isNotEmpty) {
      try {
        final manager = WebViewCookieManager();
        for (final part in raw.split(';')) {
          final pair = part.trim();
          final eq = pair.indexOf('=');
          if (eq <= 0) continue;
          await manager.setCookie(
            WebViewCookie(
              name: pair.substring(0, eq).trim(),
              value: pair.substring(eq + 1).trim(),
              domain: initial.host,
              path: '/',
            ),
          );
        }
      } catch (e) {
        // Cookie 预置失败不挡打开网页，页面内可重新登录。
        debugPrint('内置浏览器预置 Cookie 失败：$e');
      }
    }
    if (!mounted) return;
    await waitForRouteTransition(context);
    if (!mounted) return;
    setState(() => _webViewReady = true);
    // 平台视图先落位一帧再发请求，创建与首屏渲染不叠同一帧。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_controller.loadRequest(initial));
    });
  }

  void _trackCookieUrl(String url) {
    if (widget.onCookiesChanged == null) return;
    final uri = Uri.tryParse(url);
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      return;
    }
    // 去 fragment 归一；上限防长会话无限攒地址。
    final key = uri.replace(fragment: '').toString();
    if (_cookieSyncUrls.add(key) && _cookieSyncUrls.length > 32) {
      _cookieSyncUrls.remove(_cookieSyncUrls.first);
    }
  }

  void _scheduleCookieSync() {
    if (widget.onCookiesChanged == null) return;
    _cookieSyncTimer?.cancel();
    _cookieSyncTimer = Timer(
      const Duration(milliseconds: 300),
      () => unawaited(_syncCookies()),
    );
  }

  /// 回读全部访问站点的 Cookie 交回调同步（batch247）。
  /// 并发合并：进行中只记 pending，完成后补跑一轮，
  /// 保证退出前最后一轮读到最新登录态。
  Future<void> _syncCookies() async {
    final sink = widget.onCookiesChanged;
    if (sink == null) return;
    if (_cookieSyncing) {
      _cookieSyncPending = true;
      return;
    }
    _cookieSyncing = true;
    try {
      do {
        _cookieSyncPending = false;
        for (final key in List.of(_cookieSyncUrls)) {
          final uri = Uri.parse(key);
          final header = await readWebViewCookieHeader(uri);
          if (header == null || header.isEmpty) continue;
          if (_lastSyncedCookies[key] == header) continue;
          _lastSyncedCookies[key] = header;
          try {
            await sink(uri, header);
          } catch (e) {
            // 同步失败不挡浏览；清标记让下一轮重试。
            _lastSyncedCookies.remove(key);
            debugPrint('官网登录 Cookie 同步失败：$e');
          }
        }
      } while (_cookieSyncPending);
    } finally {
      _cookieSyncing = false;
    }
  }

  /// 退出前先回读同步再离开，登录完立刻返回也不丢。
  Future<void> _exit() async {
    await _syncCookies();
    if (mounted) Navigator.of(context).pop();
  }

  @override
  void dispose() {
    _cookieSyncTimer?.cancel();
    _cookiePollTimer?.cancel();
    // 系统返回/手势退出不走 _exit：dispose 补最后一轮
    // 回读（回调与通道不依赖本页存活）。
    unawaited(_syncCookies());
    _navRefreshTimer?.cancel();
    _progress.dispose();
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
    // 不 setState 整页：顶栏用 ListenableBuilder 听焦点/文本，
    // 聚焦只重建顶栏，平台视图与模糊带不参与。
  }

  /// SPA 高频 urlChange 时导航状态去抖 250ms 再同步，
  /// 避免三次通道往返连发抢帧；页面完成时仍立即同步。
  void _scheduleNavRefresh() {
    _navRefreshTimer?.cancel();
    _navRefreshTimer = Timer(const Duration(milliseconds: 250), () {
      if (mounted) unawaited(_refreshNavState());
    });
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

  /// 后退/前进/标题同步：三次平台通道往返，SPA 高频 urlChange
  /// 时合并并发请求（进行中只记 pending，完成后补跑一次），
  /// 结果未变不 setState，避免加载期整页反复重建。
  Future<void> _refreshNavState() async {
    if (_navRefreshing) {
      _navRefreshPending = true;
      return;
    }
    _navRefreshing = true;
    try {
      do {
        _navRefreshPending = false;
        final results = await Future.wait<Object?>([
          _controller.canGoBack(),
          _controller.canGoForward(),
          _controller.getTitle(),
        ]);
        final back = results[0] as bool;
        final forward = results[1] as bool;
        final title = results[2] as String?;
        if (!mounted) return;
        final pageTitle = (title == null || title.trim().isEmpty)
            ? null
            : title;
        if (back != _canGoBack ||
            forward != _canGoForward ||
            pageTitle != _pageTitle) {
          setState(() {
            _canGoBack = back;
            _canGoForward = forward;
            _pageTitle = pageTitle;
          });
        }
      } while (_navRefreshPending && mounted);
    } finally {
      _navRefreshing = false;
    }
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
    final insets = MediaQuery.paddingOf(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return PopScope(
      // 系统返回先退网页历史；无历史时才放行离开本页。
      canPop: !_canGoBack,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _canGoBack) unawaited(_controller.goBack());
      },
      child: Scaffold(
        backgroundColor: scheme.surface,
        body: Stack(
          children: [
            Positioned.fill(
              child: Column(
                children: [
                  // 网页顶部让开单个悬浮块（块高固定，见
                  // BrowserTopBar.height）：状态栏 + 块顶距 8 +
                  // 块高 + 间距 10。
                  SizedBox(height: insets.top + 8 + BrowserTopBar.height + 10),
                  Expanded(
                    child: Stack(
                      children: [
                        Positioned.fill(
                          child: _webViewReady
                              ? WebViewWidget(controller: _controller)
                              : ColoredBox(
                                  color: scheme.surface,
                                  child: const Center(
                                    child: MoliSpinner(
                                      size: 28,
                                      strokeWidth: 2.5,
                                    ),
                                  ),
                                ),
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
                ],
              ),
            ),
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              height: insets.top + 150,
              child: IgnorePointer(
                child: EdgeBlurBand(
                  fromTop: true,
                  tint: scheme.surface,
                  isDark: isDark,
                  // 网页是平台视图且自身滚动：backdrop 模糊带
                  // 会在网页每帧滚动时对平台视图重模糊，是
                  // 浏览器滑动掉帧主因。停用 backdrop 只留
                  // 色调渐变（高度不变、边缘融化保留，色调
                  // 已按停用态补偿，观感基本一致）。
                  blurEnabled: false,
                ),
              ),
            ),
            Positioned(
              top: insets.top + 8,
              left: 14,
              right: 14,
              child: RepaintBoundary(
                child: ListenableBuilder(
                  listenable: Listenable.merge([
                    _addressFocus,
                    _addressController,
                  ]),
                  builder: (context, _) => BrowserTopBar(
                    addressController: _addressController,
                    addressFocus: _addressFocus,
                    isSecure: _currentUrl.startsWith('https://'),
                    progress: _progress.value,
                    progressListenable: _progress,
                    canGoBack: _canGoBack,
                    canGoForward: _canGoForward,
                    title: _pageTitle,
                    // 左上返回键始终离开本页（网页后退在块内第二行），
                    // 故绕开 PopScope 的历史拦截直接 pop。
                    onExit: () => unawaited(_exit()),
                    onRefresh: () => unawaited(_controller.reload()),
                    onWebBack: () => unawaited(_controller.goBack()),
                    onWebForward: () => unawaited(_controller.goForward()),
                    onHome: () => _submitAddress(MoliBrowserUrl.home),
                    onCopyLink: () => unawaited(_copyLink()),
                    onSubmitAddress: _submitAddress,
                    onClearAddress: _addressController.clear,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 浏览器顶部单个悬浮块：全部操作都在这一块内，块内按钮不再各自
/// 悬浮（无独立阴影/描边），材质与软件悬浮元素一致——card 面、
/// hairline 描边、冷蓝浮影、大圆角。
///
/// 第一行：离开本页 / 地址（锁或搜索图标 + 输入框，编辑中带清除）/
/// 刷新；细分隔线下第二行：网页后退 / 前进 / 必应主页 / 当前页
/// 标题 / 复制链接。加载进度贴块底边，加载完淡出。
class BrowserTopBar extends StatelessWidget {
  const BrowserTopBar({
    super.key,
    required this.addressController,
    required this.addressFocus,
    required this.isSecure,
    required this.progress,
    this.progressListenable,
    required this.canGoBack,
    required this.canGoForward,
    required this.title,
    required this.onExit,
    required this.onRefresh,
    required this.onWebBack,
    required this.onWebForward,
    required this.onHome,
    required this.onCopyLink,
    required this.onSubmitAddress,
    required this.onClearAddress,
  });

  /// 块高：两行各 48 + 分隔线 0.8。网页顶部留白按此计算。
  static const height = 96.8;

  final TextEditingController addressController;
  final FocusNode addressFocus;
  final bool isSecure;

  /// 加载进度 0–100；0 与 100 时进度细线隐藏。
  final int progress;

  /// 高频进度走 notifier 只重建进度细线，不重建整个顶栏。
  final ValueNotifier<int>? progressListenable;
  final bool canGoBack;
  final bool canGoForward;

  /// 当前页标题，无标题时第二行中部留空。
  final String? title;

  /// 离开浏览器页（区别于网页后退 [onWebBack]）。
  final VoidCallback onExit;
  final VoidCallback onRefresh;
  final VoidCallback onWebBack;
  final VoidCallback onWebForward;
  final VoidCallback onHome;
  final VoidCallback onCopyLink;
  final ValueChanged<String> onSubmitAddress;
  final VoidCallback onClearAddress;

  Widget _progressLine(int value, MoliSemanticColors semantic) {
    final loading = value > 0 && value < 100;
    return AnimatedOpacity(
      opacity: loading ? 1 : 0,
      duration: const Duration(milliseconds: 200),
      child: LinearProgressIndicator(
        value: loading ? value / 100 : 1,
        minHeight: 2.5,
        color: semantic.accent,
        backgroundColor: semantic.accentSoft,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final semantic = MoliSemanticColors.of(context);
    final editing = addressFocus.hasFocus;

    Widget button({
      required IconData icon,
      required String tooltip,
      required VoidCallback? onPressed,
      double iconSize = 22,
    }) {
      return IconButton(
        tooltip: tooltip,
        onPressed: onPressed,
        icon: Icon(icon, size: iconSize),
        color: scheme.onSurface,
        disabledColor: semantic.secondary.withValues(alpha: 0.4),
        constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
        padding: EdgeInsets.zero,
      );
    }

    return DecoratedBox(
      key: const ValueKey('browser-top-bar'),
      decoration: BoxDecoration(
        borderRadius: MoliRadius.largeBorder,
        boxShadow: MoliShadow.floating(Theme.of(context).brightness),
      ),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: semantic.card,
          borderRadius: MoliRadius.largeBorder,
          border: Border.all(color: semantic.hairline, width: 0.8),
        ),
        child: ClipRRect(
          borderRadius: MoliRadius.largeBorder,
          child: Stack(
            children: [
              Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    height: 48,
                    child: Row(
                      children: [
                        button(
                          icon: Icons.arrow_back_rounded,
                          tooltip: '返回',
                          onPressed: onExit,
                        ),
                        Icon(
                          editing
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
                            controller: addressController,
                            focusNode: addressFocus,
                            keyboardType: TextInputType.url,
                            textInputAction: TextInputAction.go,
                            autocorrect: false,
                            enableSuggestions: false,
                            maxLines: 1,
                            style: MoliType.sans(
                              fontSize: 14,
                              color: scheme.onSurface,
                            ),
                            decoration: InputDecoration(
                              isDense: true,
                              // 主题的 enabled/focused 描边会盖过
                              // border:none，在块内再套一个框；
                              // 全部关掉，地址只是一行字。
                              filled: false,
                              border: InputBorder.none,
                              enabledBorder: InputBorder.none,
                              focusedBorder: InputBorder.none,
                              disabledBorder: InputBorder.none,
                              hintText: '搜索或输入网址',
                              hintStyle: MoliType.sans(
                                fontSize: 14,
                                color: semantic.secondary,
                              ),
                              contentPadding: const EdgeInsets.symmetric(
                                vertical: 12,
                              ),
                            ),
                            onSubmitted: onSubmitAddress,
                          ),
                        ),
                        if (editing && addressController.text.isNotEmpty)
                          button(
                            icon: Icons.close_rounded,
                            tooltip: '清除',
                            iconSize: 18,
                            onPressed: onClearAddress,
                          ),
                        button(
                          icon: Icons.refresh_rounded,
                          tooltip: '刷新',
                          iconSize: 21,
                          onPressed: onRefresh,
                        ),
                      ],
                    ),
                  ),
                  Divider(
                    height: 0.8,
                    thickness: 0.8,
                    indent: 14,
                    endIndent: 14,
                    color: semantic.hairline,
                  ),
                  SizedBox(
                    height: 48,
                    child: Row(
                      children: [
                        button(
                          icon: Icons.arrow_back_ios_new_rounded,
                          tooltip: '后退',
                          iconSize: 20,
                          onPressed: canGoBack ? onWebBack : null,
                        ),
                        button(
                          icon: Icons.arrow_forward_ios_rounded,
                          tooltip: '前进',
                          iconSize: 20,
                          onPressed: canGoForward ? onWebForward : null,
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
                          iconSize: 21,
                          onPressed: onCopyLink,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              // 加载进度细线：贴块底边（圆角裁切内），加载完淡出。
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: progressListenable == null
                    ? _progressLine(progress, semantic)
                    : ValueListenableBuilder<int>(
                        valueListenable: progressListenable!,
                        builder: (context, value, _) =>
                            _progressLine(value, semantic),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
