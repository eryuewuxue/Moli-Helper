import 'dart:async' show unawaited;

import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../widgets/moli_spinner.dart';
import 'browser_url.dart';

/// 抽屉内嵌网页（batch177）：段评/短评页在阅读器抽屉里打开，
/// 不跳整页浏览器。带扩展登录 Cookie，外部 scheme 不放行。
/// 平台 WebView 不可用（云端测试）时显示地址占位，不崩。
class EmbeddedWebPage extends StatefulWidget {
  const EmbeddedWebPage({
    super.key,
    this.url,
    this.cookies,
    this.html,
    this.onBridge,
  });

  /// 网页地址；与 [html] 二选一。
  final String? url;
  final String? cookies;

  /// 扩展自己控制的 HTML 内容（抽屉容器只负责渲染）。
  final String? html;

  /// 网页内 `moli://` 链接的回调（扩展+自有网页点条目/搜索/页签
  /// 回软件处理，不真的导航）。未传时 moli:// 一律拦截不放行。
  final void Function(Uri uri)? onBridge;

  @override
  State<EmbeddedWebPage> createState() => _EmbeddedWebPageState();
}

class _EmbeddedWebPageState extends State<EmbeddedWebPage> {
  WebViewController? _controller;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    final uri = widget.url == null ? null : Uri.tryParse(widget.url!);
    if (widget.html == null &&
        (uri == null || !MoliBrowserUrl.isLoadable(uri))) {
      _error = '网址无效：${widget.url}';
      _loading = false;
      return;
    }
    try {
      _controller = WebViewController()
        ..setJavaScriptMode(JavaScriptMode.unrestricted)
        ..setNavigationDelegate(
          NavigationDelegate(
            onPageFinished: (_) {
              if (mounted) setState(() => _loading = false);
            },
            onWebResourceError: (error) {
              if (!mounted || error.isForMainFrame == false) return;
              setState(() {
                _loading = false;
                _error = error.description;
              });
            },
            onNavigationRequest: (request) {
              final target = Uri.tryParse(request.url);
              if (target != null && target.scheme == 'moli') {
                widget.onBridge?.call(target);
                return NavigationDecision.prevent;
              }
              return target != null && MoliBrowserUrl.isLoadable(target)
                  ? NavigationDecision.navigate
                  : NavigationDecision.prevent;
            },
          ),
        );
    } catch (_) {
      _controller = null;
      _loading = false;
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_load(uri));
    });
  }

  Future<void> _load(Uri? uri) async {
    final raw = widget.cookies?.trim() ?? '';
    if (raw.isNotEmpty && uri != null && uri.host.isNotEmpty) {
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
              domain: uri.host,
              path: '/',
            ),
          );
        }
      } catch (_) {
        // Cookie 预置失败不挡打开，页面内可重新登录。
      }
    }
    if (!mounted) return;
    if (widget.html != null) {
      await _controller?.loadHtmlString(widget.html!, baseUrl: widget.url);
    } else if (uri != null) {
      await _controller?.loadRequest(uri);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            _error!,
            style: TextStyle(color: scheme.onSurfaceVariant),
          ),
        ),
      );
    }
    final controller = _controller;
    if (controller == null) {
      // 云端无平台 WebView：占位显示地址，真机正常加载网页。
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            widget.url ?? '扩展抽屉内容',
            key: const ValueKey('embedded-web-placeholder'),
            style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12),
          ),
        ),
      );
    }
    return Stack(
      children: [
        WebViewWidget(controller: controller),
        if (_loading) const Center(child: MoliSpinner()),
      ],
    );
  }
}
