import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../data/library_repository.dart';
import 'extension_http.dart';
import 'extension_models.dart';
import 'extension_runtime.dart' show ExtensionRuntime;
import 'system_proxy.dart';

/// 在线音视频单入口导入：用户只填一个链接，软件自动识别
/// 音频/视频——直链按格式，m3u8 按播放列表编码，播放网页
/// 按 Content-Type 与页面标记；落书架为一本书一章，payload
/// 与扩展容器同槽（audio:/video:），打开进对应播放器，
/// 网页形态由播放器 WebView 嗅探（视频嗅不到可见兜底）。

typedef OnlineMediaProbe = Future<ExtensionHttpResponse> Function(
  Uri uri, {
  required String method,
  Map<String, String> headers,
});

class OnlineMediaClassification {
  const OnlineMediaClassification({
    required this.type,
    required this.isWebPage,
    this.format,
  });

  /// audio / video。
  final String type;
  final bool isWebPage;
  final String? format;
}

class OnlineMediaImportResult {
  const OnlineMediaImportResult({
    required this.bookId,
    required this.title,
    required this.type,
    required this.duplicate,
  });
  final String bookId;
  final String title;
  final String type;
  final bool duplicate;
}

const _audioExts = {
  'mp3',
  'm4a',
  'm4b',
  'aac',
  'ogg',
  'opus',
  'flac',
  'wav',
  'amr',
};
const _webPageExts = {'html', 'htm', 'php', 'asp', 'aspx', 'jsp', 'shtml'};

String? _extensionOf(Uri uri) {
  final segment = uri.pathSegments.isEmpty ? '' : uri.pathSegments.last;
  final dot = segment.lastIndexOf('.');
  if (dot <= 0 || dot == segment.length - 1) return null;
  return segment.substring(dot + 1).toLowerCase();
}

Future<ExtensionHttpResponse> _defaultProbe(
  Uri uri, {
  required String method,
  Map<String, String> headers = const {},
}) async {
  await SystemProxy.ensureFresh();
  final proxy = proxyFromDirective(SystemProxy.routeFor(uri).directive);
  final request = ExtensionHttpRequest(
    method: method,
    url: uri,
    headers: {'User-Agent': ExtensionRuntime.defaultUserAgent, ...headers},
    timeoutMs: 20000,
    proxyHost: proxy?.host,
    proxyPort: proxy?.port,
    proxyType: proxy == null ? null : 'http',
  );
  try {
    return await ExtensionHttp.requestViaNative(request);
  } on ExtensionHttpUnavailable {
    return ExtensionHttp.requestViaDart(
      request,
      defaultUserAgent: ExtensionRuntime.defaultUserAgent,
    );
  }
}

/// m3u8 播放列表判型：RESOLUTION/视频编码 → video；
/// 只有音频编码/音频 rendition → audio；判不出默认 video
/// （绝大多数 m3u8 为视频，音频 HLS 列表通常带音频编码声明）。
String classifyHlsPlaylist(String text) {
  final upper = text.toUpperCase();
  if (upper.contains('RESOLUTION=') ||
      RegExp(r'CODECS="[^"]*(AVC|HVC|HEV|VP9|AV01)').hasMatch(upper)) {
    return 'video';
  }
  if (upper.contains('TYPE=AUDIO') ||
      RegExp(r'CODECS="[^"]*(MP4A|AAC|OPUS)').hasMatch(upper)) {
    return 'audio';
  }
  return 'video';
}

/// 播放网页判型：og:type / <audio> / <video> 标记；
/// 两者都有或都没有默认 video（可见兜底能播自定义播放器）。
String classifyWebPageHtml(String html) {
  final lower = html.toLowerCase();
  final audioMark =
      lower.contains('<audio') ||
      lower.contains('og:type" content="music') ||
      lower.contains("og:type' content='music") ||
      lower.contains('music.song') ||
      lower.contains('music.album');
  final videoMark =
      lower.contains('<video') ||
      lower.contains('og:type" content="video') ||
      lower.contains("og:type' content='video");
  if (audioMark && !videoMark) return 'audio';
  return 'video';
}

/// 自动识别链接类型。已知直链格式不联网；m3u8 拉列表判型；
/// 网页/无后缀先 HEAD 看 Content-Type，网页再拉页面标记。
/// 探测失败不阻断导入：m3u8/网页默认 video 进嗅探兜底。
Future<OnlineMediaClassification> classifyOnlineMedia(
  Uri uri, {
  OnlineMediaProbe? probe,
}) async {
  final ext = _extensionOf(uri);
  if (ext != null && _audioExts.contains(ext)) {
    return OnlineMediaClassification(
      type: 'audio',
      isWebPage: false,
      format: ext,
    );
  }
  if (ext != null && nativeVideoFormats.contains(ext) && ext != 'm3u8') {
    return OnlineMediaClassification(
      type: 'video',
      isWebPage: false,
      format: ext,
    );
  }
  if (ext != null && videoIsUnsupported(ext)) {
    throw FormatException('不支持的视频格式：$ext（支持 mp4/webm/mkv/mov/m3u8/ts/3gp）');
  }
  final doProbe = probe ?? _defaultProbe;
  if (ext == 'm3u8') {
    var type = 'video';
    try {
      final response = await doProbe(
        uri,
        method: 'GET',
        headers: const {'Range': 'bytes=0-65535'},
      );
      if (response.status >= 200 && response.status < 300) {
        type = classifyHlsPlaylist(
          utf8.decode(response.bodyBytes, allowMalformed: true),
        );
      }
    } catch (_) {}
    return OnlineMediaClassification(
      type: type,
      isWebPage: false,
      format: 'm3u8',
    );
  }
  // 网页后缀 / 无后缀 / 未知后缀：HEAD 判 Content-Type。
  String? contentType;
  Uri finalUri = uri;
  try {
    final head = await doProbe(uri, method: 'HEAD');
    contentType = head.header('content-type')?.toLowerCase();
    finalUri = head.url;
  } catch (_) {}
  final finalExt = _extensionOf(finalUri);
  if (finalExt != null && _audioExts.contains(finalExt)) {
    return OnlineMediaClassification(
      type: 'audio',
      isWebPage: false,
      format: finalExt,
    );
  }
  if (finalExt != null &&
      nativeVideoFormats.contains(finalExt) &&
      finalExt != 'm3u8') {
    return OnlineMediaClassification(
      type: 'video',
      isWebPage: false,
      format: finalExt,
    );
  }
  if (contentType != null) {
    if (contentType.startsWith('audio/')) {
      return const OnlineMediaClassification(type: 'audio', isWebPage: false);
    }
    if (contentType.startsWith('video/')) {
      return const OnlineMediaClassification(type: 'video', isWebPage: false);
    }
    if (contentType.contains('mpegurl') || contentType.contains('m3u8')) {
      var type = 'video';
      try {
        final response = await doProbe(
          uri,
          method: 'GET',
          headers: const {'Range': 'bytes=0-65535'},
        );
        if (response.status >= 200 && response.status < 300) {
          type = classifyHlsPlaylist(
            utf8.decode(response.bodyBytes, allowMalformed: true),
          );
        }
      } catch (_) {}
      return OnlineMediaClassification(
        type: type,
        isWebPage: false,
        format: 'm3u8',
      );
    }
  }
  // 播放网页：拉页面标记判型，失败默认 video。
  var type = 'video';
  if (ext == null ||
      _webPageExts.contains(ext) ||
      contentType == null ||
      contentType.contains('text/html')) {
    try {
      final page = await doProbe(
        uri,
        method: 'GET',
        headers: const {'Range': 'bytes=0-262143'},
      );
      final pageType = page.header('content-type')?.toLowerCase() ?? '';
      if (pageType.startsWith('audio/')) {
        return const OnlineMediaClassification(type: 'audio', isWebPage: false);
      }
      if (pageType.startsWith('video/')) {
        return const OnlineMediaClassification(type: 'video', isWebPage: false);
      }
      if (page.status >= 200 && page.status < 300) {
        type = classifyWebPageHtml(
          utf8.decode(page.bodyBytes, allowMalformed: true),
        );
      }
    } catch (_) {}
  }
  return OnlineMediaClassification(type: type, isWebPage: true);
}

/// 标题：用户填的优先；否则链接文件名（解码去后缀），
/// 再不行用域名 + 类型。
String onlineMediaTitle(Uri uri, String type, {String? given}) {
  final trimmed = given?.trim() ?? '';
  if (trimmed.isNotEmpty) return trimmed;
  final segment = uri.pathSegments.isEmpty ? '' : uri.pathSegments.last;
  var name = segment;
  try {
    name = Uri.decodeComponent(segment);
  } catch (_) {}
  final dot = name.lastIndexOf('.');
  if (dot > 0) name = name.substring(0, dot);
  name = name.replaceAll(RegExp(r'[_-]+'), ' ').trim();
  if (name.isNotEmpty && name.length > 1) return name;
  return '${uri.host} ${type == 'audio' ? '音频' : '视频'}';
}

/// 导入在线音视频落书架。重复链接返回 duplicate 不重复落。
Future<OnlineMediaImportResult> importOnlineMedia(
  LibraryRepository repository,
  String rawUrl, {
  String? title,
  OnlineMediaProbe? probe,
}) async {
  final uri = Uri.tryParse(rawUrl.trim());
  if (uri == null ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty) {
    throw const FormatException('请输入 http/https 链接');
  }
  final classification = await classifyOnlineMedia(uri, probe: probe);
  final type = classification.type;
  final name = onlineMediaTitle(uri, type, given: title);
  final id =
      'online-media-${sha256.convert(utf8.encode('$type\n$uri')).toString().substring(0, 32)}';
  final existing = await repository.getBook(id);
  if (existing != null) {
    return OnlineMediaImportResult(
      bookId: id,
      title: existing.title,
      type: type,
      duplicate: true,
    );
  }
  final payload = classification.isWebPage
      ? '$type:${jsonEncode({'webviewUrl': uri.toString()})}'
      : '$type:${jsonEncode({'url': uri.toString(), 'format': classification.format})}';
  final ext = classification.format ?? _extensionOf(uri) ?? 'html';
  await repository.insertLocalMediaBook(
    id: id,
    title: name,
    format: type,
    fileName: '$name.$ext',
    sourcePath: uri.toString(),
    sourceBytes: 0,
    chapterTitle: name,
    locator: uri.toString(),
    payload: payload,
  );
  return OnlineMediaImportResult(
    bookId: id,
    title: name,
    type: type,
    duplicate: false,
  );
}
