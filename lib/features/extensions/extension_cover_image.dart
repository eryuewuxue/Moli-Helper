import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import 'extension_http.dart';
import 'extension_image_decrypt.dart';
import 'extension_models.dart';
import 'extension_runtime.dart';
import 'system_proxy.dart';

/// 扩展封面地址归一：去空白、空串当无封面、协议相对地址补
/// https。相对路径没有基准无法解析，返回 null 走占位封面，
/// 不拿坏地址去请求（旧 Image.network('')/相对地址直接报错
/// 显示占位，看起来就是「封面不显示」）。
String? normalizeExtensionCoverUrl(String? raw) {
  final url = raw?.trim() ?? '';
  if (url.isEmpty) return null;
  if (url.startsWith('//')) return 'https:$url';
  if (url.startsWith('data:image/')) return url;
  final uri = Uri.tryParse(url);
  if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
    return null;
  }
  if (uri.host.isEmpty) return null;
  return url;
}

/// 扩展条目封面图（batch189）。
///
/// 旧实现各处直接 Image.network：Dart HttpClient 不走系统
/// 代理、UA 是 Dart/x.y、TLS 指纹与扩展 fetch 不同，防盗链/
/// WAF/需代理的图床整批 403 或超时，列表只剩占位图标——
/// 扩展接口明明返回了封面却不显示。现与扩展 fetch 同一套
/// 通道：原生 OkHttp 优先（通道不可用回退 Dart）、系统代理、
/// 浏览器 UA；先带同源 Referer 请求，失败再无 Referer 重试
/// 一次（两种防盗链策略都覆盖）。字节进内存 LRU 缓存，
/// 列表滚动复用不重下；并发封顶防一屏封面抢带宽。
/// 图片字节 -> data URI（batch253，动态图换 src /
/// resolveImage 共用）：按魔数判 mime。
String extensionImageDataUri(List<int> bytes) {
  var mime = 'image/jpeg';
  if (bytes.length >= 8 &&
      bytes[0] == 0x89 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x4E &&
      bytes[3] == 0x47) {
    mime = 'image/png';
  } else if (bytes.length >= 6 &&
      bytes[0] == 0x47 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46) {
    mime = 'image/gif';
  } else if (bytes.length >= 12 &&
      bytes[0] == 0x52 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46 &&
      bytes[3] == 0x46) {
    mime = 'image/webp';
  }
  return 'data:$mime;base64,${base64Encode(bytes)}';
}

class ExtensionCoverImage extends StatefulWidget {
  const ExtensionCoverImage({
    super.key,
    required this.url,
    required this.fallback,
    this.width,
    this.height,
    this.cacheWidth,
    this.cacheHeight,
    this.fit = BoxFit.cover,
    this.decrypt,
  });

  final String? url;

  /// 加载中/无封面/失败时显示（生成封面或占位图标），不留白。
  final Widget fallback;
  final double? width;
  final double? height;
  final int? cacheWidth;
  final int? cacheHeight;
  final BoxFit fit;

  /// 图片解密声明（batch196）：显示时才取图+逐张解密，
  /// 扩展不必整页预解密。null 为明文图。
  final ExtensionImageDecrypt? decrypt;

  /// 测试注入取图实现（返回图片字节，抛错算失败）。
  @visibleForTesting
  static Future<Uint8List> Function(String url)? debugFetcher;

  @visibleForTesting
  static void debugClearCache() {
    _cache.clear();
    _inFlight.clear();
    _failedAt.clear();
  }

  static final _cache = <String, Uint8List>{};
  static final _inFlight = <String, Future<Uint8List>>{};
  static final _failedAt = <String, DateTime>{};
  static const _maxCacheEntries = 120;
  static const _failureCooldown = Duration(seconds: 30);

  static int _active = 0;
  static final _waiters = <Completer<void>>[];
  static const _maxConcurrent = 4;

  static String _cacheKey(String url, ExtensionImageDecrypt? decrypt) =>
      decrypt == null
      ? url
      : '$url#${decrypt.scheme}:${decrypt.key.hashCode}:${decrypt.iv?.hashCode}:${decrypt.prefixBytes}';

  static Future<Uint8List> load(String url, {ExtensionImageDecrypt? decrypt}) {
    final key = _cacheKey(url, decrypt);
    final hit = _cache.remove(key);
    if (hit != null) {
      _cache[key] = hit; // LRU 触摸
      return Future.value(hit);
    }
    final failed = _failedAt[key];
    if (failed != null &&
        DateTime.now().difference(failed) < _failureCooldown) {
      return Future.error(StateError('封面刚失败过，冷却中：$url'));
    }
    return _inFlight.putIfAbsent(key, () async {
      try {
        final bytes = await _fetch(url, decrypt: decrypt);
        _failedAt.remove(key);
        _cache[key] = bytes;
        while (_cache.length > _maxCacheEntries) {
          _cache.remove(_cache.keys.first);
        }
        return bytes;
      } catch (e) {
        _failedAt[key] = DateTime.now();
        rethrow;
      } finally {
        _inFlight.remove(key);
      }
    });
  }

  static Future<Uint8List> _fetch(
    String url, {
    ExtensionImageDecrypt? decrypt,
  }) async {
    final debug = debugFetcher;
    if (debug != null) {
      return decryptExtensionImageBytes(await debug(url), decrypt);
    }
    if (url.startsWith('data:image/')) {
      final comma = url.indexOf(',');
      if (comma < 0) throw const FormatException('data 封面格式不对');
      return base64Decode(url.substring(comma + 1));
    }
    final uri = Uri.parse(url);
    await _acquire();
    try {
      Object? lastError;
      // 先同源 Referer（防盗链认来源），失败再无 Referer
      // （防盗链拒外站来源）重试一次。
      for (final referer in ['${uri.origin}/', null]) {
        try {
          final raw = await _fetchOnce(uri, referer: referer);
          final bytes = await decryptExtensionImageBytes(raw, decrypt);
          if (_looksLikeImage(bytes)) return bytes;
          lastError = StateError('封面响应不是图片：$url');
        } catch (e) {
          lastError = e;
        }
      }
      throw lastError ?? StateError('封面下载失败：$url');
    } finally {
      _release();
    }
  }

  static Future<Uint8List> _fetchOnce(Uri uri, {String? referer}) async {
    await SystemProxy.ensureFresh();
    final proxy = proxyFromDirective(SystemProxy.routeFor(uri).directive);
    final request = ExtensionHttpRequest(
      method: 'GET',
      url: uri,
      headers: {
        'User-Agent': ExtensionRuntime.defaultUserAgent,
        'Accept': 'image/jpeg,image/png,image/webp,image/gif,image/*',
        if (referer != null) 'Referer': referer,
      },
      timeoutMs: 20000,
      proxyHost: proxy?.host,
      proxyPort: proxy?.port,
      proxyType: proxy == null ? null : 'http',
    );
    ExtensionHttpResponse response;
    try {
      response = await ExtensionHttp.requestViaNative(request);
    } on ExtensionHttpUnavailable {
      response = await ExtensionHttp.requestViaDart(
        request,
        defaultUserAgent: ExtensionRuntime.defaultUserAgent,
      );
    }
    if (response.status != 200) {
      throw StateError('封面 HTTP ${response.status}：$uri');
    }
    return Uint8List.fromList(response.bodyBytes);
  }

  static bool _looksLikeImage(Uint8List b) {
    if (b.length < 12) return false;
    bool starts(List<int> m) {
      for (var i = 0; i < m.length; i++) {
        if (b[i] != m[i]) return false;
      }
      return true;
    }

    return starts(const [0xFF, 0xD8, 0xFF]) || // jpeg
        starts(const [0x89, 0x50, 0x4E, 0x47]) || // png
        starts('GIF8'.codeUnits) ||
        (starts('RIFF'.codeUnits) &&
            String.fromCharCodes(b.sublist(8, 12)) == 'WEBP') ||
        starts('BM'.codeUnits);
  }

  static Future<void> _acquire() {
    if (_active < _maxConcurrent) {
      _active++;
      return Future.value();
    }
    final waiter = Completer<void>();
    _waiters.add(waiter);
    return waiter.future;
  }

  static void _release() {
    if (_waiters.isNotEmpty) {
      _waiters.removeAt(0).complete(); // 槽位直接转交，_active 不变
    } else {
      _active--;
    }
  }

  @override
  State<ExtensionCoverImage> createState() => _ExtensionCoverImageState();
}

class _ExtensionCoverImageState extends State<ExtensionCoverImage> {
  Uint8List? _bytes;
  String? _loadedKey;
  ScrollPosition? _scrollPosition;
  bool _started = false;

  @override
  void initState() {
    super.initState();
    // 懒加载（batch196）：首帧后确认在可见范围附近才取图，
    // 列表预构建的屏外封面不抢带宽/不预解密；滚动进入
    // 范围时再启动。无滚动祖先（详情等）直接加载。
    WidgetsBinding.instance.addPostFrameCallback((_) => _maybeLoad());
  }

  @override
  void didUpdateWidget(ExtensionCoverImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url || oldWidget.decrypt != widget.decrypt) {
      _bytes = null;
      _started = false;
      _loadedKey = null;
      WidgetsBinding.instance.addPostFrameCallback((_) => _maybeLoad());
    }
  }

  @override
  void dispose() {
    _scrollPosition?.removeListener(_maybeLoad);
    super.dispose();
  }

  void _maybeLoad() {
    if (!mounted || _started) return;
    final url = normalizeExtensionCoverUrl(widget.url);
    if (url == null) return;
    if (!_nearViewport()) {
      final position = Scrollable.maybeOf(context)?.position;
      if (position != null && !identical(position, _scrollPosition)) {
        _scrollPosition?.removeListener(_maybeLoad);
        _scrollPosition = position..addListener(_maybeLoad);
      }
      return;
    }
    _scrollPosition?.removeListener(_maybeLoad);
    _scrollPosition = null;
    _started = true;
    _load(url);
  }

  /// 是否在屏幕可见范围（含上下各 160 预取带）内。
  bool _nearViewport() {
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return true;
    final topLeft = box.localToGlobal(Offset.zero);
    final size = MediaQuery.sizeOf(context);
    const margin = 160.0;
    return topLeft.dy + box.size.height > -margin &&
        topLeft.dy < size.height + margin &&
        topLeft.dx + box.size.width > -margin &&
        topLeft.dx < size.width + margin;
  }

  void _load(String url) {
    final key = ExtensionCoverImage._cacheKey(url, widget.decrypt);
    _loadedKey = key;
    final cached = ExtensionCoverImage._cache[key];
    if (cached != null) {
      setState(() => _bytes = cached);
      return;
    }
    ExtensionCoverImage.load(url, decrypt: widget.decrypt).then(
      (bytes) {
        if (mounted && _loadedKey == key) {
          setState(() => _bytes = bytes);
        }
      },
      onError: (_) {
        // 失败保留占位封面；冷却后滚动回来会重试。
        _started = false;
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final bytes = _bytes;
    if (bytes == null) return widget.fallback;
    // 动态封面（batch208）：GIF 带 cacheWidth 走 ResizeImage
    // 只剩首帧，动图封面不设解码尺寸、原样播放。
    final isGif =
        bytes.length > 4 &&
        bytes[0] == 0x47 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x38;
    return Image.memory(
      bytes,
      width: widget.width,
      height: widget.height,
      fit: widget.fit,
      cacheWidth: isGif ? null : widget.cacheWidth,
      cacheHeight: isGif ? null : widget.cacheHeight,
      gaplessPlayback: true,
      errorBuilder: (_, _, _) => widget.fallback,
    );
  }
}
