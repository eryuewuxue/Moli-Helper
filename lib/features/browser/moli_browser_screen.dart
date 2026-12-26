import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../core/app_theme.dart';
import '../../widgets/floating_button.dart';
import '../../widgets/moli_page_route.dart';
import '../sources/source_http.dart';
import 'webview_cookies.dart';

/// Opens [url] in the built-in browser. Only http(s) links are
/// accepted; anything else is ignored by the caller-facing helper.
Future<void> openMoliBrowser(
  BuildContext context, {
  String? url,
  String? title,
  bool harvestCookies = false,
}) {
  return Navigator.of(context).push<void>(
    MoliPageRoute<void>(
      builder: (_) => MoliBrowserScreen(
        initialUrl: url,
        title: title,
        harvestCookies: harvestCookies,
      ),
    ),
  );
}

/// Normalises address-bar input into a loadable URL: bare domains get
/// https, plain words become a web search. Returns null for empty
/// input or non-http(s) schemes (never hand those to the WebView).
Uri? normalizeBrowserInput(String raw) {
  final text = raw.trim();
  if (text.isEmpty) return null;
  final parsed = Uri.tryParse(text);
  if (parsed != null && parsed.hasScheme) {
    if ((parsed.scheme == 'http' || parsed.scheme == 'https') &&
        parsed.hasAuthority) {
      return parsed;
    }
    return null;
  }
  if (!text.contains(' ') && text.contains('.')) {
    return Uri.tryParse('https://$text');
  }
  return Uri.https('www.bing.com', '/search', {'q': text});
}

/// General-purpose built-in browser (书源 login pages, source sites,
/// arbitrary links) on the system WebView. Same chrome language as
/// the rest of the app: floating round buttons, centred title
/// capsule, address bar below. JavaScript stays enabled (source
/// sites need it); navigation is confined to http(s).
class MoliBrowserScreen extends StatefulWidget {
  const MoliBrowserScreen({
    super.key,
    this.initialUrl,
    this.title,
    this.bodyOverride,
    this.harvestCookies = false,
  });

  final String? initialUrl;
  final String? title;

  /// WebView login (Legado loginUrl page): after each page
  /// load, copy the page's cookies into the source cookie jar
  /// so later source requests carry the login session. Read
  /// through Android's native CookieManager (includes
  /// HttpOnly cookies); document.cookie is only a fallback
  /// where the channel is unavailable.
  final bool harvestCookies;

  /// Test seam: replaces the platform WebView (unavailable in
  /// widget tests / golden screenshots).
  final Widget? bodyOverride;

  @override
  State<MoliBrowserScreen> createState() => _MoliBrowserScreenState();
}

class _MoliBrowserScreenState extends State<MoliBrowserScreen> {
  WebViewController? _controller;
  final TextEditingController _address = TextEditingController();
  String _pageTitle = '';
  bool _loading = false;
  int _progress = 0;
  bool _canBack = false;
  bool _canForward = false;

  @override
  void initState() {
    super.initState();
    _pageTitle = widget.title ?? '';
    if (widget.bodyOverride == null) {
      _controller = WebViewController()
        ..setJavaScriptMode(JavaScriptMode.unrestricted)
        ..setNavigationDelegate(
          NavigationDelegate(
            onNavigationRequest: (request) {
              final uri = Uri.tryParse(request.url);
              if (uri != null &&
                  (uri.scheme == 'http' || uri.scheme == 'https')) {
                return NavigationDecision.navigate;
              }
              return NavigationDecision.prevent;
            },
            onPageStarted: (url) {
              if (!mounted) return;
              setState(() {
                _loading = true;
                _progress = 0;
                _address.text = url;
              });
            },
            onProgress: (progress) {
              if (mounted) setState(() => _progress = progress);
            },
            onPageFinished: (url) async {
              if (widget.harvestCookies) {
                await _harvestCookies(url);
              }
              final title = await _controller!.getTitle();
              final canBack = await _controller!.canGoBack();
              final canForward = await _controller!.canGoForward();
              if (!mounted) return;
              setState(() {
                _loading = false;
                _progress = 100;
                _address.text = url;
                if (title != null && title.trim().isNotEmpty) {
                  _pageTitle = title.trim();
                }
                _canBack = canBack;
                _canForward = canForward;
              });
            },
            onWebResourceError: (_) {
              if (mounted) setState(() => _loading = false);
            },
          ),
        );
      final initial = normalizeBrowserInput(widget.initialUrl ?? '');
      if (initial != null) {
        _address.text = initial.toString();
        _controller!.loadRequest(initial);
      }
    } else if ((widget.initialUrl ?? '').isNotEmpty) {
      _address.text = widget.initialUrl!;
    }
  }

  @override
  void dispose() {
    _address.dispose();
    super.dispose();
  }

  /// Copies the WebView's cookies for [url] into the source
  /// jar. Native CookieManager first (HttpOnly included);
  /// document.cookie only where the channel is unavailable.
  Future<void> _harvestCookies(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null) return;
    try {
      var cookies = await WebViewCookies.getCookies(url);
      if (cookies == null || cookies.trim().isEmpty) {
        final raw = await _controller?.runJavaScriptReturningResult(
          'document.cookie',
        );
        cookies = raw?.toString().replaceAll('"', '');
      }
      if (cookies != null && cookies.trim().isNotEmpty) {
        SourceHttp.cookieJar.storeFromJs(uri, cookies);
      }
    } catch (_) {}
  }

  Future<void> _close() async {
    // Final harvest before leaving: login may have completed
    // without another page-finished event (SPA form submit).
    if (widget.harvestCookies) {
      final url = await _controller?.currentUrl();
      if (url != null && url.isNotEmpty) await _harvestCookies(url);
    }
    if (mounted) Navigator.of(context).pop();
  }

  void _submitAddress() {
    final uri = normalizeBrowserInput(_address.text);
    if (uri == null) return;
    FocusScope.of(context).unfocus();
    _controller?.loadRequest(uri);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final semantic = MoliSemanticColors.of(context);
    final title = _pageTitle.isEmpty ? '内置浏览器' : _pageTitle;
    return Scaffold(
      backgroundColor: scheme.surface,
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: SizedBox(
                height: 48,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 56),
                      child: MoliFloatingCapsule(
                        alignment: Alignment.center,
                        child: Text(
                          title,
                          key: const ValueKey('browser-title'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center,
                          style: MoliType.sans(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            color: scheme.onSurface,
                          ),
                        ),
                      ),
                    ),
                    Row(
                      children: [
                        MoliFloatingButton(
                          icon: Icons.arrow_back_rounded,
                          tooltip: '返回',
                          onPressed: _close,
                        ),
                        const Spacer(),
                        MoliFloatingButton(
                          icon: Icons.refresh_rounded,
                          tooltip: '刷新',
                          onPressed: () => _controller?.reload(),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
              child: Row(
                children: [
                  MoliFloatingButton(
                    key: const ValueKey('browser-back'),
                    icon: Icons.chevron_left_rounded,
                    tooltip: '后退',
                    onPressed: _canBack ? () => _controller?.goBack() : null,
                  ),
                  const SizedBox(width: 8),
                  MoliFloatingButton(
                    key: const ValueKey('browser-forward'),
                    icon: Icons.chevron_right_rounded,
                    tooltip: '前进',
                    onPressed: _canForward
                        ? () => _controller?.goForward()
                        : null,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: MoliFloatingCapsule(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: TextField(
                        key: const ValueKey('browser-address'),
                        controller: _address,
                        keyboardType: TextInputType.url,
                        textInputAction: TextInputAction.go,
                        autocorrect: false,
                        enableSuggestions: false,
                        onSubmitted: (_) => _submitAddress(),
                        decoration: const InputDecoration(
                          hintText: '输入网址或搜索',
                          filled: false,
                          border: InputBorder.none,
                          enabledBorder: InputBorder.none,
                          focusedBorder: InputBorder.none,
                          isDense: true,
                          contentPadding: EdgeInsets.zero,
                        ),
                        style: MoliType.sans(
                          fontSize: 14,
                          color: scheme.onSurface,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            if (_loading)
              LinearProgressIndicator(
                value: _progress == 0 ? null : _progress / 100,
                minHeight: 2,
                color: semantic.accent,
                backgroundColor: semantic.accentSoft,
              ),
            Expanded(
              child:
                  widget.bodyOverride ??
                  WebViewWidget(controller: _controller!),
            ),
          ],
        ),
      ),
    );
  }
}
