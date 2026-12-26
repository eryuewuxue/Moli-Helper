import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../widgets/moli_spinner.dart';

import '../../core/app_theme.dart';
import '../../widgets/floating_button.dart';
import '../../widgets/moli_page_route.dart';
import '../../widgets/moli_sheet.dart';
import '../browser/moli_browser_screen.dart';
import 'legado_js_bridge.dart';
import 'source_http.dart';

/// Root navigator, wired into MaterialApp so source JS can ask
/// the user for a captcha (`java.getVerificationCode`) from
/// engine operations that have no BuildContext of their own.
final GlobalKey<NavigatorState> moliNavigatorKey = GlobalKey<NavigatorState>();

/// Captcha prompt entry point used by the engine's replay loop.
/// Returns the typed code, or null when the user cancels (or no
/// UI is available, which the bridge replays as a JS error).
/// Opens a source-requested web page (`java.startBrowser` /
/// `java.startBrowserAwait`) in the built-in browser. The WebView login
/// cookies are harvested into the source cookie jar on close, then the
/// source JS operation replays with the new session.
Future<JsBrowserResult?> promptSourceBrowser(
  JsBrowserRequest request, {
  String sourceName = '',
}) async {
  final navigator = moliNavigatorKey.currentState;
  if (navigator == null) return null;
  final url = request.url.trim();
  if (!url.startsWith('http://') && !url.startsWith('https://')) {
    return null;
  }
  final title = request.title.trim().isNotEmpty
      ? request.title.trim()
      : (sourceName.isEmpty ? '网页登录' : '$sourceName · 登录');
  await navigator.push<bool>(
    MoliPageRoute<bool>(
      builder: (_) => MoliBrowserScreen(
        initialUrl: url,
        title: title,
        harvestCookies: true,
        loginMode: request.awaitResult,
      ),
    ),
  );
  return JsBrowserResult(url: url);
}

Future<String?> promptSourceVerification(
  JsVerificationRequest request, {
  String sourceName = '',
  Map<String, String> headers = const <String, String>{},
  bool useCookieJar = true,
}) async {
  final context = moliNavigatorKey.currentContext;
  if (context == null) return null;
  return showMoliSheet<String>(
    context: context,
    builder: (_) => SourceVerificationSheet(
      imageUrl: request.imageUrl,
      sourceName: sourceName,
      headers: headers,
      useCookieJar: useCookieJar,
    ),
  );
}

/// 图形验证码抽屉: captcha image + input, same chrome language
/// as the login drawer (centred title capsule). The image is
/// fetched through the guarded source HTTP stack with the
/// source's headers/cookies, so session-bound captchas load;
/// tapping the image reloads it (fresh code, same session).
class SourceVerificationSheet extends StatefulWidget {
  const SourceVerificationSheet({
    super.key,
    required this.imageUrl,
    this.sourceName = '',
    this.headers = const <String, String>{},
    this.useCookieJar = true,
    this.imageBytesOverride,
  });

  final String imageUrl;
  final String sourceName;
  final Map<String, String> headers;
  final bool useCookieJar;

  /// Test seam: skips the network fetch.
  final Uint8List? imageBytesOverride;

  @override
  State<SourceVerificationSheet> createState() =>
      _SourceVerificationSheetState();
}

class _SourceVerificationSheetState extends State<SourceVerificationSheet> {
  final TextEditingController _controller = TextEditingController();
  Uint8List? _imageBytes;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadImage();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _loadImage() async {
    final override = widget.imageBytesOverride;
    if (override != null) {
      _imageBytes = override;
      _loading = false;
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      // Cache-bust on reload: captcha endpoints usually issue a
      // fresh code per request, and intermediaries must not
      // serve the previous image.
      final uri = Uri.parse(widget.imageUrl);
      final bust = uri.replace(
        queryParameters: <String, String>{
          ...uri.queryParameters,
          '_moli_t': DateTime.now().millisecondsSinceEpoch.toString(),
        },
      );
      final result = await SourceHttp.request(
        bust.toString(),
        headers: widget.headers,
        useCookieJar: widget.useCookieJar,
        allowErrorStatus: true,
        maxBytes: 2 * 1024 * 1024,
      );
      if (!mounted) return;
      final bytes = result.bytes;
      setState(() {
        _loading = false;
        if (bytes == null || bytes.isEmpty) {
          _error = '验证码图片加载失败，点图片重试';
        } else {
          _imageBytes = bytes;
        }
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '验证码图片加载失败，点图片重试';
      });
    }
  }

  void _submit() {
    final code = _controller.text.trim();
    if (code.isEmpty) return;
    Navigator.of(context).pop(code);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final title = widget.sourceName.isEmpty
        ? '图形验证码'
        : '${widget.sourceName} · 图形验证码';
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
        child: Column(
          key: const ValueKey('source-verification-sheet'),
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: MoliFloatingCapsule(
                hugWidth: true,
                alignment: Alignment.center,
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: MoliType.sans(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: scheme.onSurface,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 10),
            Text(
              '书源需要输入图形验证码，点图片可换一张。',
              textAlign: TextAlign.center,
              style: MoliType.sans(
                fontSize: 13,
                height: 1.5,
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 18),
            Center(
              child: GestureDetector(
                key: const ValueKey('source-verification-image'),
                onTap: _loading ? null : _loadImage,
                child: Container(
                  width: 200,
                  height: 72,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainerLow,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: scheme.outlineVariant),
                  ),
                  child: _loading
                      ? const SizedBox(
                          width: 22,
                          height: 22,
                          child: MoliSpinner(strokeWidth: 2),
                        )
                      : _imageBytes != null
                      ? ClipRRect(
                          borderRadius: BorderRadius.circular(14),
                          child: Image.memory(
                            _imageBytes!,
                            width: 200,
                            height: 72,
                            fit: BoxFit.contain,
                            gaplessPlayback: true,
                            errorBuilder: (_, _, _) => Text(
                              '图片无法显示，点此重试',
                              style: MoliType.sans(
                                fontSize: 13,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                        )
                      : Text(
                          _error ?? '点此加载验证码',
                          textAlign: TextAlign.center,
                          style: MoliType.sans(
                            fontSize: 13,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                ),
              ),
            ),
            const SizedBox(height: 16),
            TextField(
              key: const ValueKey('source-verification-input'),
              controller: _controller,
              autofocus: true,
              autocorrect: false,
              enableSuggestions: false,
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => _submit(),
              decoration: const InputDecoration(
                labelText: '验证码',
                hintText: '输入图片中的字符',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    key: const ValueKey('source-verification-cancel'),
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('取消'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton(
                    key: const ValueKey('source-verification-submit'),
                    onPressed: _submit,
                    child: const Text('确定'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
