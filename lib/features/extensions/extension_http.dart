import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';

import 'system_proxy.dart';

/// 扩展 HTTP 传输层：Android 上走原生 OkHttp 通道，云端/桌面回退
/// Dart HttpClient。
///
/// 为什么不用 Dart HttpClient 出真机请求：爱下 ixdzs.tw 真机实测
/// （v0.0.24）经 Clash 系统代理、UA 为 okhttp/4.12.0 仍 403，
/// 云端 Node 同 UA 同代理形态 301/200；旧 Legado 用 OkHttp 能通。
/// 差异只剩 Dart HttpClient 的 TLS 指纹（BoringSSL ClientHello
/// 与 OkHttp/Conscrypt 不同）与请求头形态，站点 WAF 按指纹拦。
/// OkHttp 是 Android 生态标准栈，指纹与 Legado 一致。
///
/// 通道协议（com.moli.reader/extension_http，method=request）：
/// 入参 {method, url, headers: Map, bodyBase64?,
/// timeoutMs, followRedirects, proxyHost?, proxyPort?, proxyType?}
/// 返回 {status, statusText, headers: Map（name→取值列表）,
/// bodyBytes（字节数组）, url, redirected, engine}
/// Cookie 由 Dart jar 管理：请求 Cookie 头透传，响应 set-cookie
/// 从 headers 里收回 jar，原生侧不做 cookie 存储。
class ExtensionHttpRequest {
  const ExtensionHttpRequest({
    required this.method,
    required this.url,
    this.headers = const {},
    this.bodyBytes,
    this.timeoutMs = 300000,
    this.followRedirects = true,
    this.proxyHost,
    this.proxyPort,
    this.proxyType,
  });

  final String method;
  final Uri url;

  /// 已组装好的请求头（含 UA、Cookie），键大小写不敏感地透传。
  final Map<String, String> headers;
  final List<int>? bodyBytes;
  final int timeoutMs;
  final bool followRedirects;

  /// 手动/系统代理解析结果：host 为空表示直连（原生侧 NO_PROXY，
  /// TUN 型 VPN 仍在 IP 层接管）。proxyType: http | socks。
  final String? proxyHost;
  final int? proxyPort;
  final String? proxyType;

  Map<String, dynamic> toChannelArgs() => {
    'method': method,
    'url': url.toString(),
    'headers': headers,
    if (bodyBytes != null && bodyBytes!.isNotEmpty)
      'bodyBase64': base64Encode(bodyBytes!),
    'timeoutMs': timeoutMs,
    'followRedirects': followRedirects,
    if (proxyHost != null && proxyHost!.isNotEmpty) 'proxyHost': proxyHost,
    if (proxyPort != null && proxyPort! > 0) 'proxyPort': proxyPort,
    if (proxyType != null) 'proxyType': proxyType,
  };
}

class ExtensionHttpResponse {
  const ExtensionHttpResponse({
    required this.status,
    required this.statusText,
    required this.headers,
    required this.bodyBytes,
    required this.url,
    required this.redirected,
    required this.engine,
  });

  final int status;
  final String statusText;

  /// 键为小写头名，值为全部取值（set-cookie 多条不合并）。
  final Map<String, List<String>> headers;
  final List<int> bodyBytes;

  /// 重定向后的最终 URL。
  final Uri url;
  final bool redirected;

  /// okhttp | dart，诊断日志用。
  final String engine;

  String? header(String name) {
    final values = headers[name.toLowerCase()];
    if (values == null || values.isEmpty) return null;
    return values.join(', ');
  }

  List<String> get setCookies => headers['set-cookie'] ?? const [];

  /// 内容编码解压：哔哩弹幕 XML 恒定 `Content-Encoding: deflate`
  /// （不看 Accept-Encoding），OkHttp/Dart HttpClient 只自动解
  /// gzip，deflate 原样透传会让扩展拿到乱码、弹幕解析 0 条。
  /// 按头解 deflate（zlib 包装与裸流都试）/gzip，解不开原样
  /// 返回不阻断；解开后去掉编码头防二次解压。
  static List<int> decodeContentEncoding(
    List<int> bytes,
    Map<String, List<String>> headers,
  ) {
    if (bytes.isEmpty) return bytes;
    final encoding = (headers['content-encoding']?.join(',') ?? '')
        .toLowerCase();
    List<int>? decoded;
    try {
      if (encoding.contains('deflate')) {
        try {
          decoded = ZLibDecoder().convert(bytes);
        } catch (_) {
          decoded = ZLibDecoder(raw: true).convert(bytes);
        }
      } else if (encoding.contains('gzip') &&
          bytes.length > 2 &&
          bytes[0] == 0x1f &&
          bytes[1] == 0x8b) {
        decoded = gzip.decode(bytes);
      }
    } catch (_) {
      return bytes;
    }
    if (decoded == null) return bytes;
    headers.remove('content-encoding');
    headers.remove('content-length');
    return decoded;
  }

  /// 通道返回解码（纯函数，可测）。字段缺失时给明确错误，
  /// 不静默当空响应。
  static ExtensionHttpResponse fromChannel(Map<dynamic, dynamic> raw) {
    final status = (raw['status'] as num?)?.toInt();
    if (status == null) {
      throw const ExtensionHttpException('原生 HTTP 通道返回缺少 status');
    }
    final headers = <String, List<String>>{};
    final rawHeaders = raw['headers'];
    if (rawHeaders is Map) {
      rawHeaders.forEach((k, v) {
        final name = '$k'.toLowerCase();
        if (v is List) {
          headers[name] = [for (final item in v) '$item'];
        } else if (v != null) {
          headers[name] = ['$v'];
        }
      });
    }
    // 原生直传字节（Uint8List）优先；bodyBase64 为旧通道兼容。
    final rawBytes = raw['bodyBytes'];
    final bodyBase64 = raw['bodyBase64'];
    return ExtensionHttpResponse(
      status: status,
      statusText: '${raw['statusText'] ?? ''}',
      headers: headers,
      bodyBytes: decodeContentEncoding(
        rawBytes is Uint8List
            ? rawBytes
            : rawBytes is List
            ? Uint8List.fromList(rawBytes.cast<int>())
            : bodyBase64 is String && bodyBase64.isNotEmpty
            ? base64Decode(bodyBase64)
            : const [],
        headers,
      ),
      url: Uri.parse('${raw['url'] ?? ''}'),
      redirected: raw['redirected'] == true,
      engine: '${raw['engine'] ?? 'okhttp'}',
    );
  }
}

class ExtensionHttpException implements Exception {
  const ExtensionHttpException(this.message, {this.code});
  final String message;
  final String? code;
  @override
  String toString() => message;
}

/// 原生通道不可用（非 Android / 通道未注册）：调用方回退 Dart。
class ExtensionHttpUnavailable extends ExtensionHttpException {
  const ExtensionHttpUnavailable(super.message);
}

typedef ExtensionHttpTransport = Future<ExtensionHttpResponse> Function(
  ExtensionHttpRequest request,
);

/// 一次性 WebSocket 请求（batch301，moli.wsRequest）：连接后
/// 依次发 [messages] 文本帧，收集回帧直到文本帧含
/// [stopIncludes]、服务端关闭或超时，整包返回。
class ExtensionWsRequest {
  const ExtensionWsRequest({
    required this.url,
    this.headers = const {},
    this.messages = const [],
    this.stopIncludes,
    this.timeoutMs = 60000,
    this.proxyHost,
    this.proxyPort,
    this.proxyType,
  });

  final Uri url;
  final Map<String, String> headers;
  final List<String> messages;
  final String? stopIncludes;
  final int timeoutMs;
  final String? proxyHost;
  final int? proxyPort;
  final String? proxyType;

  Map<String, dynamic> toChannelArgs() => {
    'url': url.toString(),
    'headers': headers,
    'messages': messages,
    if (stopIncludes != null && stopIncludes!.isNotEmpty)
      'stopIncludes': stopIncludes,
    'timeoutMs': timeoutMs,
    if (proxyHost != null && proxyHost!.isNotEmpty) 'proxyHost': proxyHost,
    if (proxyPort != null && proxyPort! > 0) 'proxyPort': proxyPort,
    if (proxyType != null) 'proxyType': proxyType,
  };
}

/// WebSocket 回帧：text 带 [data]，binary 带 [dataBase64]。
class ExtensionWsFrame {
  const ExtensionWsFrame({required this.type, this.data, this.dataBase64});

  final String type;
  final String? data;
  final String? dataBase64;

  Map<String, dynamic> toJson() => {
    'type': type,
    if (data != null) 'data': data,
    if (dataBase64 != null) 'dataBase64': dataBase64,
  };

  static ExtensionWsFrame fromChannel(Map<dynamic, dynamic> raw) =>
      ExtensionWsFrame(
        type: '${raw['type'] ?? 'text'}',
        data: raw['data']?.toString(),
        dataBase64: raw['dataBase64']?.toString(),
      );
}

typedef ExtensionWsTransport = Future<List<ExtensionWsFrame>> Function(
  ExtensionWsRequest request,
);

class ExtensionHttp {
  ExtensionHttp._();

  static const MethodChannel _channel = MethodChannel(
    'com.moli.reader/extension_http',
  );

  /// 测试注入：非空时所有请求走注入的传输（通道协议单测用）。
  static ExtensionHttpTransport? debugTransport;

  /// 测试注入：WebSocket 通道协议单测用。
  static ExtensionWsTransport? debugWsTransport;

  static void resetForTest() {
    debugTransport = null;
    debugWarmup = null;
    debugWsTransport = null;
  }

  /// 测试注入：预热调用记录（batch98）。
  static void Function(String url, Map<String, String> headers)? debugWarmup;

  /// 视频首片预热（batch98）：邻集地址预取到手后拉首片
  /// 256KB，暖 DNS/TLS/CDN 边缘缓存，落位切集首帧更快。
  /// 只走原生 OkHttp 共享连接池；失败静默，不挡播放。
  static Future<void> warmup(String url, Map<String, String> headers) async {
    final injected = debugWarmup;
    if (injected != null) {
      injected(url, headers);
      return;
    }
    if (!Platform.isAndroid || !url.startsWith('http')) return;
    try {
      await SystemProxy.ensureFresh();
      final proxy = proxyFromDirective(
        SystemProxy.routeFor(Uri.parse(url)).directive,
      );
      await _channel.invokeMethod('warmup', {
        'url': url,
        'headers': headers,
        if (proxy != null) 'proxyHost': proxy.host,
        if (proxy != null) 'proxyPort': proxy.port,
      });
    } catch (_) {}
  }

  /// 优先原生 OkHttp；通道不可用抛 [ExtensionHttpUnavailable]，
  /// 调用方回退 Dart。原生侧网络错误抛 [ExtensionHttpException]
  /// （带 code），不回退，避免重复请求掩盖真实失败。
  static Future<ExtensionHttpResponse> requestViaNative(
    ExtensionHttpRequest request,
  ) async {
    final injected = debugTransport;
    if (injected != null) return injected(request);
    if (!Platform.isAndroid) {
      throw const ExtensionHttpUnavailable('非 Android 平台无原生 HTTP 通道');
    }
    try {
      final raw = await _channel
          .invokeMapMethod<dynamic, dynamic>('request', request.toChannelArgs())
          .timeout(Duration(milliseconds: request.timeoutMs + 30000));
      if (raw == null) {
        throw const ExtensionHttpException('原生 HTTP 通道返回为空');
      }
      return ExtensionHttpResponse.fromChannel(raw);
    } on MissingPluginException catch (e) {
      throw ExtensionHttpUnavailable('原生 HTTP 通道未注册：$e');
    } on PlatformException catch (e) {
      throw ExtensionHttpException(
        e.message ?? '原生 HTTP 请求失败（${e.code}）',
        code: e.code,
      );
    } on TimeoutException {
      throw ExtensionHttpException(
        '原生 HTTP 请求超时（${request.timeoutMs}ms）',
        code: 'timeout',
      );
    }
  }

  /// Dart HttpClient 回退（云端测试/桌面）：行为与原生通道对齐
  /// （重定向、set-cookie 收集、代理路由、UA 由调用方组装）。
  static Future<ExtensionHttpResponse> requestViaDart(
    ExtensionHttpRequest request, {
    required String defaultUserAgent,
  }) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 60)
      ..userAgent = defaultUserAgent
      ..findProxy = SystemProxy.findProxy;
    try {
      final req = await client
          .openUrl(request.method, request.url)
          .timeout(Duration(milliseconds: request.timeoutMs));
      req.followRedirects = request.followRedirects;
      req.maxRedirects = 10;
      request.headers.forEach(req.headers.set);
      if (request.bodyBytes != null && request.bodyBytes!.isNotEmpty) {
        req.add(request.bodyBytes!);
      }
      final response = await req.close().timeout(
        Duration(milliseconds: request.timeoutMs),
      );
      final bytes = await response
          .fold<List<int>>(<int>[], (a, b) => a..addAll(b))
          .timeout(Duration(milliseconds: request.timeoutMs));
      var finalUrl = request.url;
      for (final redirect in response.redirects) {
        finalUrl = finalUrl.resolveUri(redirect.location);
      }
      final headers = <String, List<String>>{};
      response.headers.forEach((name, values) {
        headers[name.toLowerCase()] = values;
      });
      return ExtensionHttpResponse(
        status: response.statusCode,
        statusText: response.reasonPhrase,
        headers: headers,
        bodyBytes: ExtensionHttpResponse.decodeContentEncoding(bytes, headers),
        url: finalUrl,
        redirected: response.redirects.isNotEmpty,
        engine: 'dart',
      );
    } finally {
      client.close(force: true);
    }
  }

  /// 一次性 WebSocket：优先原生 OkHttp（系统代理/TLS 指纹与
  /// HTTP 通道一致），通道不可用回退 Dart WebSocket；原生侧
  /// 网络错误不回退，避免重复连接掩盖真实失败。
  static Future<List<ExtensionWsFrame>> wsRequest(
    ExtensionWsRequest request,
  ) async {
    final injected = debugWsTransport;
    if (injected != null) return injected(request);
    if (Platform.isAndroid) {
      try {
        final raw = await _channel
            .invokeMapMethod<dynamic, dynamic>(
              'wsRequest',
              request.toChannelArgs(),
            )
            .timeout(Duration(milliseconds: request.timeoutMs + 30000));
        if (raw == null) {
          throw const ExtensionHttpException('原生 WebSocket 通道返回为空');
        }
        final frames = raw['frames'];
        return [
          if (frames is List)
            for (final frame in frames)
              if (frame is Map) ExtensionWsFrame.fromChannel(frame),
        ];
      } on MissingPluginException {
        // 通道未注册（旧包/测试环境）：落到 Dart 回退。
      } on PlatformException catch (e) {
        throw ExtensionHttpException(
          e.message ?? 'WebSocket 请求失败（${e.code}）',
          code: e.code,
        );
      } on TimeoutException {
        throw ExtensionHttpException(
          'WebSocket 请求超时（${request.timeoutMs}ms）',
          code: 'timeout',
        );
      }
    }
    return _wsRequestViaDart(request);
  }

  static Future<List<ExtensionWsFrame>> _wsRequestViaDart(
    ExtensionWsRequest request,
  ) async {
    final client = HttpClient()..findProxy = SystemProxy.findProxy;
    final frames = <ExtensionWsFrame>[];
    var totalBytes = 0;
    const maxBytes = 32 * 1024 * 1024;
    try {
      final ws = await WebSocket.connect(
        request.url.toString(),
        headers: request.headers,
        customClient: client,
      ).timeout(Duration(milliseconds: request.timeoutMs));
      for (final message in request.messages) {
        ws.add(message);
      }
      await for (final msg in ws.timeout(
        Duration(milliseconds: request.timeoutMs),
      )) {
        if (msg is String) {
          frames.add(ExtensionWsFrame(type: 'text', data: msg));
          final stop = request.stopIncludes;
          if (stop != null && stop.isNotEmpty && msg.contains(stop)) break;
        } else if (msg is List<int>) {
          totalBytes += msg.length;
          if (totalBytes > maxBytes) {
            throw const ExtensionHttpException('WebSocket 回帧过大（上限 32MB）');
          }
          frames.add(
            ExtensionWsFrame(type: 'binary', dataBase64: base64Encode(msg)),
          );
        }
      }
      await ws.close();
      return frames;
    } on ExtensionHttpException {
      rethrow;
    } catch (e) {
      throw ExtensionHttpException('WebSocket 连接失败：$e');
    } finally {
      client.close(force: true);
    }
  }
}

/// 从 ProxyRoute 指令解析原生通道代理参数（纯函数，可测）：
/// `PROXY host:port` → (host, port)，DIRECT → null。
({String host, int port})? proxyFromDirective(String directive) {
  final trimmed = directive.trim();
  if (!trimmed.toUpperCase().startsWith('PROXY ')) return null;
  final authority = trimmed.substring(6).trim();
  final colon = authority.lastIndexOf(':');
  if (colon <= 0) return null;
  final host = authority.substring(0, colon).trim();
  final port = int.tryParse(authority.substring(colon + 1).trim());
  if (host.isEmpty || port == null || port <= 0 || port > 65535) return null;
  return (host: host, port: port);
}
