import 'dart:async' show Timer, unawaited;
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
    this.spinnerOffsetY = 0,
  });

  /// 加载圈纵向偏移（batch223）：扩展+网页在避开悬浮头
  /// 的区域里渲染，其中心比整屏中心低半个顶部留白；
  /// 调用方传负偏移把圈拉回整屏中心，与页面出来前
  /// 软件那圈同位置，接力不往下跳。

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
  final double spinnerOffsetY;

  @override
  State<EmbeddedWebPage> createState() => _EmbeddedWebPageState();
}

class _EmbeddedWebPageState extends State<EmbeddedWebPage> {
  WebViewController? _controller;
  bool _loading = true;
  String? _error;

  /// batch207 掉帧修复：换图只发增量。旧实现每张图就绪都把
  /// 全部已就绪 data URI 重新 JSON 编码经平台通道发一遍，
  /// 60 张图总流量 O(n²)（平均 100KB/张约 240MB 脚本），
  /// WebView 每收一遍还要全页 querySelectorAll 重排——滚动
  /// 中图片陆续就绪时逐帧掉帧。现只发未应用的条目，分片
  /// 串行发送；页面未 finished 前只排队不标记已应用（DOM
  /// 会被 loadHtmlString 换掉，提前标记会漏换图）。
  final _appliedSrcs = <String>{};
  bool _pageReady = false;
  bool _applying = false;
  int _pageGen = 0;

  /// batch218：页面已渲染但加载圈一直转的兜底。扩展+网页
  /// 里图片直连慢/挂死的图床时，Android WebView 的
  /// onPageFinished 会等子资源迟迟不回调（内容早已可见），
  /// 旧实现加载圈只靠它收起、换图与下拉脚本也只靠它
  /// 放行，于是圈一直转、图不换。现进度到 80 先收圈，
  /// 加载后 4 秒仍无 finished 按已就绪处理（收圈+换图），页面在底下继续加载不受影响。
  Timer? _readyFallback;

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
            onProgress: (progress) {
              // 内容已基本渲染先收圈，不等挂死的子资源。
              if (mounted &&
                  _loading &&
                  embeddedProgressHidesSpinner(progress)) {
                setState(() => _loading = false);
              }
            },
            onPageFinished: (_) => _markPageReady(_pageGen),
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

  /// 页面就绪统一出口：finished 回调与超时兜底都走这里，
  /// 收圈、放行换图。重复调用无害。
  void _markPageReady(int gen) {
    if (gen != _pageGen) return;
    _readyFallback?.cancel();
    _readyFallback = null;
    _pageReady = true;
    if (mounted && _loading) setState(() => _loading = false);
    _applyImageReplacements();
  }

  void _armReadyFallback(int gen) {
    _readyFallback?.cancel();
    _readyFallback = Timer(embeddedReadyFallbackDelay, () {
      if (mounted) _markPageReady(gen);
    });
  }

  @override
  void dispose() {
    _readyFallback?.cancel();
    super.dispose();
  }

  @override
  void didUpdateWidget(EmbeddedWebPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.html != null && widget.html != oldWidget.html) {
      // html 变了整页重载（旧实现不重载会一直显示上一页）。
      _pageGen++;
      _pageReady = false;
      _loading = true;
      _appliedSrcs.clear();
      _armReadyFallback(_pageGen);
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
    if (!_pageReady || _applying || _controller == null) return;
    _applying = true;
    final gen = _pageGen;
    unawaited(() async {
      try {
        while (mounted && gen == _pageGen && _pageReady) {
          final delta = embeddedImageSwapDelta(
            _appliedSrcs,
            widget.imageSrcReplacements,
          );
          if (delta.isEmpty) break;
          // 分片串行：一片最多 6 张，避免单条脚本过大卡住
          // WebView 主线程一帧以上。
          final chunk = Map.fromEntries(delta.entries.take(6));
          await _controller!.runJavaScript(embeddedImageSwapScript(chunk));
          if (gen != _pageGen) break;
          _appliedSrcs.addAll(chunk.keys);
        }
      } catch (_) {
        // 换图失败保留原 src，下一批增量时重试未应用条目。
      } finally {
        _applying = false;
      }
    }());
  }

  Future<void> _load(Uri? uri) async {
    final raw = widget.cookies?.trim() ?? '';
    if (raw.isNotEmpty && uri != null && uri.host.isNotEmpty) {
      try {
        final manager = WebViewCookieManager();
        // 预置挂死不挡打开：3 秒上限，超时直接加载页面。
        await Future.wait([
          for (final part in raw.split(';'))
            if (part.trim().indexOf('=') > 0)
              manager.setCookie(
                WebViewCookie(
                  name: part
                      .trim()
                      .substring(0, part.trim().indexOf('='))
                      .trim(),
                  value: part
                      .trim()
                      .substring(part.trim().indexOf('=') + 1)
                      .trim(),
                  domain: uri.host,
                  path: '/',
                ),
              ),
        ]).timeout(const Duration(seconds: 3));
      } catch (_) {
        // Cookie 预置失败不挡打开，页面内可重新登录。
      }
    }
    if (!mounted) return;
    _armReadyFallback(_pageGen);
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
        if (_loading)
          Center(
            child: Transform.translate(
              offset: Offset(0, widget.spinnerOffsetY),
              child: const MoliSpinner(),
            ),
          ),
      ],
    );
  }
}

/// 加载后无 onPageFinished 的就绪兜底延时（batch218）。
const embeddedReadyFallbackDelay = Duration(seconds: 4);

/// 进度到此先收加载圈（内容已渲染，子资源可能挂死）。
bool embeddedProgressHidesSpinner(int progress) => progress >= 80;

/// 生成换图脚本：按原 src 找 img，换成已解密 data URI 并
/// 恢复显示（扩展页给未就绪图加了 onerror 隐藏）。纯函数，
/// 可单测。map 经 JSON 编码进脚本，不拼用户字符串。
String embeddedImageSwapScript(Map<String, String> replacements) {
  final encoded = jsonEncode(replacements);
  return '(function(){var m=$encoded;'
      'Object.keys(m).forEach(function(src){'
      'var sel=window.CSS&&CSS.escape?CSS.escape(src):null;'
      'var imgs=sel?document.querySelectorAll("img[src=\\""+sel+"\\"]")'
      ':document.querySelectorAll("img");'
      'imgs.forEach(function(im){'
      'if(im.getAttribute("src")===src){'
      'im.removeAttribute("onerror");'
      'im.style.opacity="1";im.src=m[src];}});});})();';
}

/// 未应用增量（batch207）：已换过的 src 不再重发。纯函数。
Map<String, String> embeddedImageSwapDelta(
  Set<String> appliedSrcs,
  Map<String, String> replacements,
) => {
  for (final e in replacements.entries)
    if (!appliedSrcs.contains(e.key)) e.key: e.value,
};
