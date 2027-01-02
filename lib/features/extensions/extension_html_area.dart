import 'dart:async' show unawaited;
import 'dart:convert' show jsonDecode;

import 'package:flutter/material.dart';

import '../../widgets/moli_snackbar.dart';
import '../browser/embedded_web_page.dart';
import 'extension_cover_image.dart';
import 'extension_models.dart';
import 'extension_open_url.dart';
import 'extension_store.dart';

/// 普通扩展 HTML 自定义区域（batch252）：详情/发现/搜索/目录/
/// 正文/面板共用。扩展给 htmlBlocks，软件 WebView 渲染，
/// 区域内点击经桥回软件：
/// - `MoliBridge.request({action:"button.tap",buttonId,data})`
///   -> emit button.tap ctx{buttonId,place,item,chapter,data}
/// - `{action:"openUrl",url}` -> 内置浏览器（带扩展 Cookie，
///   登录 Cookie 回读同步同 batch247）
/// - `{action:"toast",message}` / `{action:"copyText",text}`
/// - `moli://button?id=..` / `moli://openUrl?url=..` /
///   `moli://toast?message=..` 链接同义
/// button.tap 返回 {toast,openUrl,copyText,htmlBlocks}：
/// htmlBlocks 局部替换本区域（不整页重载宿主页）。
class ExtensionHtmlAreas extends StatelessWidget {
  const ExtensionHtmlAreas({
    super.key,
    required this.blocks,
    required this.store,
    required this.extension,
    required this.place,
    this.item,
    this.chapter,
  });

  final List<ExtensionHtmlBlock> blocks;
  final ExtensionStore store;
  final InstalledExtension extension;
  final String place;
  final ExtensionItem? item;
  final ExtensionChapter? chapter;

  @override
  Widget build(BuildContext context) {
    if (blocks.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < blocks.length; i++)
          ExtensionHtmlArea(
            key: ValueKey('ext-html-$place-${blocks[i].id ?? i}'),
            block: blocks[i],
            store: store,
            extension: extension,
            place: place,
            item: item,
            chapter: chapter,
          ),
      ],
    );
  }
}

class ExtensionHtmlArea extends StatefulWidget {
  const ExtensionHtmlArea({
    super.key,
    required this.block,
    required this.store,
    required this.extension,
    required this.place,
    this.item,
    this.chapter,
  });

  final ExtensionHtmlBlock block;
  final ExtensionStore store;
  final InstalledExtension extension;
  final String place;
  final ExtensionItem? item;
  final ExtensionChapter? chapter;

  @override
  State<ExtensionHtmlArea> createState() => _ExtensionHtmlAreaState();
}

class _ExtensionHtmlAreaState extends State<ExtensionHtmlArea> {
  late ExtensionHtmlBlock _block = widget.block;

  /// 动态图片换 src（batch253）：区域内 JS 渲染/新建的
  /// img 经观察上报，宿主取图+解密后换 data URI。
  Map<String, String> _imgReplacements = const {};
  final _imgSeen = <String>{};

  void _onDynamicImages(List<String> urls) {
    for (final url in urls.take(60)) {
      if (!_imgSeen.add(url)) continue;
      unawaited(() async {
        try {
          final bytes = await ExtensionCoverImage.load(
            url,
            decrypt: widget.extension.config.imageDecrypt,
          ).timeout(const Duration(seconds: 8));
          if (!mounted || bytes.isEmpty || bytes.length > 6 * 1024 * 1024) {
            return;
          }
          setState(() {
            _imgReplacements = {
              ..._imgReplacements,
              url: extensionImageDataUri(bytes),
            };
          });
        } catch (_) {
          // 取图失败保留原 src。
        }
      }());
    }
  }

  Future<Map<String, dynamic>> _resolveImages(List<String> urls) async {
    final images = <String, String>{};
    await Future.wait([
      for (final url in urls.take(60))
        () async {
          try {
            final bytes = await ExtensionCoverImage.load(
              url,
              decrypt: widget.extension.config.imageDecrypt,
            ).timeout(const Duration(seconds: 8));
            if (bytes.isNotEmpty && bytes.length <= 6 * 1024 * 1024) {
              images[url] = extensionImageDataUri(bytes);
            }
          } catch (_) {}
        }(),
    ]);
    return images;
  }

  @override
  void didUpdateWidget(ExtensionHtmlArea oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.block.html != oldWidget.block.html) _block = widget.block;
  }

  Future<Map<String, dynamic>> _onRequest(Map<String, dynamic> request) async {
    final action = '${request['action'] ?? ''}'.trim();
    try {
      // batch253：持久存储与动态图解析（与扩展+同口径）。
      final runtime = widget.store.runtimeFor(widget.extension);
      switch (action) {
        case 'storage.get':
          return {
            'ok': true,
            'value': await runtime.storageGet('${request['key'] ?? ''}'),
          };
        case 'storage.set':
          await runtime.storageSet('${request['key'] ?? ''}', request['value']);
          return {'ok': true};
        case 'storage.remove':
          await runtime.storageRemove('${request['key'] ?? ''}');
          return {'ok': true};
        case 'resolveImage':
          final url = '${request['url'] ?? ''}';
          final images = await _resolveImages([url]);
          return images.containsKey(url)
              ? {'ok': true, 'url': url, 'dataUri': images[url]}
              : {'ok': false, 'error': '图片解析失败：$url'};
        case 'resolveImages':
          final urls = [
            for (final e in (request['urls'] as List? ?? const [])) '$e',
          ];
          return {'ok': true, 'images': await _resolveImages(urls)};
        case 'clearCache':
          return await widget.store.clearCacheForExtension(
            extensionId: widget.extension.config.id,
            bookId: request['bookId']?.toString(),
            itemId: request['itemId']?.toString(),
            contextBookId: widget.item == null
                ? null
                : ExtensionStore.shelfBookId(
                    widget.extension.config.id,
                    widget.item!.id,
                  ),
          );
        case 'toast' || 'message':
          final msg = '${request['message'] ?? request['text'] ?? ''}';
          if (mounted && msg.trim().isNotEmpty) {
            showMoliSnackBar(context, msg);
          }
          return {'ok': true};
        case 'copyText' || 'copy':
          await applyExtensionCopyAction({
            'copyText': '${request['text'] ?? request['value'] ?? ''}',
          });
          if (mounted) showMoliSnackBar(context, '已复制');
          return {'ok': true};
        case 'openUrl' || 'open-url' || 'browser':
          final url = '${request['url'] ?? ''}';
          if (url.trim().isEmpty) {
            return {'ok': false, 'error': 'openUrl 缺 url'};
          }
          if (mounted) {
            unawaited(
              openExtensionUrl(
                context,
                ExtensionOpenUrlRequest(url: url, cookies: _block.cookies),
                baseUrl:
                    _block.baseUrl ??
                    extensionBaseUrlOf(widget.extension.config),
                cookieProvider: (uri) => widget.store
                    .runtimeFor(widget.extension)
                    .cookieHeaderForUrl(uri.toString()),
                cookieSink: widget.store
                    .runtimeFor(widget.extension)
                    .syncBrowserCookies,
              ),
            );
          }
          return {'ok': true};
        case 'button.tap' || 'tap' || 'button' || 'action' || '':
          final buttonId = '${request['buttonId'] ?? request['id'] ?? ''}';
          final result = await widget.store.emitEvent(
            widget.extension,
            'button.tap',
            {
              'buttonId': buttonId,
              'place': widget.place,
              'htmlBlockId': _block.id,
              if (widget.item != null)
                'item': ExtensionStore.jsItemJson(widget.item!),
              if (widget.chapter != null) 'chapter': widget.chapter!.toJson(),
              if (request['data'] != null) 'data': request['data'],
              if (request['value'] != null) 'value': request['value'],
            },
          );
          if (!mounted) return {'ok': true};
          if (result is Map) {
            final map = result.cast<dynamic, dynamic>();
            final blocks = ExtensionHtmlBlock.ofMap(map);
            if (blocks.isNotEmpty) {
              setState(() => _block = blocks.first);
            }
            final copied = await applyExtensionCopyAction(result);
            if (!mounted) return {'ok': true};
            final openUrl = extensionOpenUrlRequestOf(result);
            if (openUrl != null) {
              unawaited(
                openExtensionUrl(
                  context,
                  openUrl,
                  baseUrl: extensionBaseUrlOf(widget.extension.config),
                  cookieProvider: (uri) => widget.store
                      .runtimeFor(widget.extension)
                      .cookieHeaderForUrl(uri.toString()),
                  cookieSink: widget.store
                      .runtimeFor(widget.extension)
                      .syncBrowserCookies,
                ),
              );
            } else {
              final msg = result['toast'] ?? result['message'];
              if (msg != null && '$msg'.trim().isNotEmpty) {
                showMoliSnackBar(context, '$msg');
              } else if (copied != null) {
                showMoliSnackBar(context, '已复制');
              }
            }
            return {
              'ok': true,
              if (result['data'] != null) 'data': result['data'],
            };
          }
          return {'ok': true, if (result != null) 'data': result};
        default:
          // 未知 action 原样 emit 给扩展（自定义事件），
          // 扩展 onEvent 可处理并回 data。
          final result = await widget.store.emitEvent(
            widget.extension,
            action,
            {
              'place': widget.place,
              'htmlBlockId': _block.id,
              if (widget.item != null)
                'item': ExtensionStore.jsItemJson(widget.item!),
              if (widget.chapter != null) 'chapter': widget.chapter!.toJson(),
              if (request['data'] != null) 'data': request['data'],
              if (request['value'] != null) 'value': request['value'],
            },
          );
          return {
            'ok': true,
            if (result is Map && result['data'] != null)
              'data': result['data']
            else if (result != null)
              'data': result,
          };
      }
    } catch (e) {
      return {'ok': false, 'error': '$e'};
    }
  }

  void _onBridgeUri(Uri uri) {
    final q = uri.queryParameters;
    switch (uri.host) {
      case 'button' || 'tap':
        Object? data;
        final raw = q['data'];
        if (raw != null) {
          try {
            data = jsonDecode(raw);
          } catch (_) {
            data = raw;
          }
        }
        unawaited(
          _onRequest({
            'action': 'button.tap',
            'buttonId': q['id'] ?? q['buttonId'] ?? '',
            if (data != null) 'data': data,
          }),
        );
      case 'openUrl' || 'browser':
        unawaited(_onRequest({'action': 'openUrl', 'url': q['url'] ?? ''}));
      case 'toast':
        unawaited(
          _onRequest({'action': 'toast', 'message': q['message'] ?? ''}),
        );
      case 'copyText' || 'copy':
        unawaited(_onRequest({'action': 'copyText', 'text': q['text'] ?? ''}));
      case 'clearCache':
        unawaited(
          _onRequest({
            'action': 'clearCache',
            if (q['bookId'] != null) 'bookId': q['bookId'],
            if (q['itemId'] != null) 'itemId': q['itemId'],
          }),
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: SizedBox(
        height: _block.height,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(16),
          child: EmbeddedWebPage(
            key: ValueKey('ext-html-web-${_block.id}-${_block.html.hashCode}'),
            html: _block.html,
            url: _block.baseUrl,
            cookies: _block.cookies,
            onBridge: _onBridgeUri,
            onBridgeRequest: _onRequest,
            onConsole: (level, message) => widget.store
                .runtimeFor(widget.extension)
                .addWebLog(level, message),
            onDynamicImages: _onDynamicImages,
            imageSrcReplacements: _imgReplacements,
          ),
        ),
      ),
    );
  }
}
