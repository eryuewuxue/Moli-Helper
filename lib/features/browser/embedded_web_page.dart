import 'dart:async' show unawaited;
import 'dart:convert' show jsonEncode;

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
    this.imageSrcReplacements = const {},
  });

  /// 网页图懒加载（batch201）：原 src -> 已取图/解密的 data URI。
  /// 页面先渲染，图片逐张就绪后 JS 换 src，不整页重载、不丢
  /// 滚动位置。扩展+加密图（声明 imageDecrypt）走这条。
  final Map<String, String> imageSrcReplacements;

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
              _applyImageReplacements();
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

  @override
  void didUpdateWidget(EmbeddedWebPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.html != oldWidget.html && widget.html != null) {
      // html 变了整页重载（旧实现不重载会一直显示上一页）。
      unawaited(
        _controller
            ?.loadHtmlString(widget.html!, baseUrl: widget.url)
            .catchError((_) {}),
      );
    } else if (widget.imageSrcReplacements != oldWidget.imageSrcReplacements) {
      _applyImageReplacements();
    }
  }

  void _applyImageReplacements() {
    final map = widget.imageSrcReplacements;
    if (map.isEmpty || _controller == null) return;
    unawaited(
      _controller!
          .runJavaScript(embeddedImageSwapScript(map))
          .catchError((_) {}),
    );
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

/// 生成换图脚本：按原 src 找 img，换成已解密 data URI 并
/// 恢复显示（扩展页给未就绪图加了 onerror 隐藏）。纯函数，
/// 可单测。map 经 JSON 编码进脚本，不拼用户字符串。
String embeddedImageSwapScript(Map<String, String> replacements) {
  final encoded = jsonEncode(replacements);
  return '(function(){var m=$encoded;'
      'document.querySelectorAll("img").forEach(function(im){'
      'var src=im.getAttribute("src");'
      'if(src&&m[src]){im.removeAttribute("onerror");'
      'im.style.opacity="1";im.src=m[src];}});})();';
}
