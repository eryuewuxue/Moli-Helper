import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'extension_models.dart';
import 'system_proxy.dart';

/// 扩展导出（batch155）：单个扩展原样导出为 .js；多个扩展打包为
/// 一个 bundle .js（base64 列表），茉莉导入时自动拆开逐个安装，
/// 网络链接导入同样适用。
///
/// batch163：原托管 0x0.st 已关闭上传（实测 503 uploads
/// disabled），改「导出指向」：默认知秋网盘一条，用户可在设置
/// 里删除/添加自己的指向（名称、上传地址、文件字段名、返回取
/// 链接方式、下载前缀），导出时可选指向。
const extensionBundleMarker = '// moli-extension-bundle-v1';

class ExtensionExportPayload {
  const ExtensionExportPayload({
    required this.fileName,
    required this.script,
    required this.count,
  });

  final String fileName;
  final String script;
  final int count;
}

String _safeFileStem(String raw) {
  final cleaned = raw
      .replaceAll(RegExp(r'[\\/:*?"<>|\s]+'), '-')
      .replaceAll(RegExp(r'^-+|-+$'), '');
  return cleaned.isEmpty ? 'extension' : cleaned;
}

/// 所选扩展（调用方已按列表顺序排好）→ 导出文件内容。
ExtensionExportPayload buildExtensionExport(
  List<InstalledExtension> extensions,
) {
  if (extensions.isEmpty) {
    throw const FormatException('没有可导出的扩展');
  }
  if (extensions.length == 1) {
    final ext = extensions.single;
    return ExtensionExportPayload(
      fileName: '${_safeFileStem(ext.config.id)}.js',
      script: ext.script,
      count: 1,
    );
  }
  final encoded = [
    for (final ext in extensions) base64Encode(utf8.encode(ext.script)),
  ];
  return ExtensionExportPayload(
    fileName: 'moli-extensions-${extensions.length}.js',
    script:
        '$extensionBundleMarker\n'
        '// 茉莉扩展合集（${extensions.length} 个），导入茉莉自动拆开安装。\n'
        'const __moliExtensionBundle = ${jsonEncode(encoded)};\n',
    count: extensions.length,
  );
}

/// 是 bundle 则返回内含脚本列表，否则 null（普通单扩展）。
List<String>? decodeExtensionBundle(String script) {
  final trimmed = script.trimLeft();
  if (!trimmed.startsWith(extensionBundleMarker)) return null;
  final match = RegExp(r'__moliExtensionBundle\s*=\s*(\[[\s\S]*?\])\s*;')
      .firstMatch(trimmed);
  if (match == null) {
    throw const FormatException('扩展合集文件损坏：找不到合集数据');
  }
  final Object? decoded;
  try {
    decoded = jsonDecode(match.group(1)!);
  } catch (_) {
    throw const FormatException('扩展合集文件损坏：合集数据不是有效 JSON');
  }
  if (decoded is! List || decoded.isEmpty) {
    throw const FormatException('扩展合集文件为空');
  }
  return [
    for (final item in decoded) utf8.decode(base64Decode(item.toString())),
  ];
}

/// 一个导出指向：把扩展文件 multipart POST 到 [uploadUrl]，
/// 文件字段名 [fileField]；返回取链接方式 [linkMode]：
/// - 'jsonData'：返回 JSON 取 $.data，拼 [downloadPrefix] 成直链
///   （知秋网盘：POST /upload，data 拼 /download/<data>）；
/// - 'plainUrl'：返回纯文本即链接本身。
class ExportTarget {
  const ExportTarget({
    required this.id,
    required this.name,
    required this.uploadUrl,
    this.fileField = 'file',
    this.linkMode = 'jsonData',
    this.downloadPrefix = '',
  });

  final String id;
  final String name;
  final String uploadUrl;
  final String fileField;
  final String linkMode;
  final String downloadPrefix;

  static const defaultTarget = ExportTarget(
    id: 'zhiqiu',
    name: '知秋网盘',
    uploadUrl: 'https://sy.vv9v.cn/upload',
    fileField: 'file',
    linkMode: 'jsonData',
    downloadPrefix: 'https://sy.vv9v.cn/download/',
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'uploadUrl': uploadUrl,
    'fileField': fileField,
    'linkMode': linkMode,
    'downloadPrefix': downloadPrefix,
  };

  static ExportTarget? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final name = '${raw['name'] ?? ''}'.trim();
    final uploadUrl = '${raw['uploadUrl'] ?? ''}'.trim();
    if (name.isEmpty || uploadUrl.isEmpty) return null;
    return ExportTarget(
      id: '${raw['id'] ?? ''}'.trim().isEmpty
          ? 'target-${name.hashCode}'
          : '${raw['id']}',
      name: name,
      uploadUrl: uploadUrl,
      fileField: '${raw['fileField'] ?? 'file'}'.trim().isEmpty
          ? 'file'
          : '${raw['fileField']}'.trim(),
      linkMode: raw['linkMode'] == 'plainUrl' ? 'plainUrl' : 'jsonData',
      downloadPrefix: '${raw['downloadPrefix'] ?? ''}'.trim(),
    );
  }
}

/// 上传到导出指向，返回可直接导入的网络链接。
/// [client]/[endpoint] 仅供测试注入本地服务（endpoint 覆盖
/// target.uploadUrl）。失败时错误带服务真实返回原文。
Future<String> uploadExtensionExport(
  ExtensionExportPayload payload, {
  ExportTarget target = ExportTarget.defaultTarget,
  HttpClient? client,
  Uri? endpoint,
}) async {
  final uri = endpoint ?? Uri.parse(target.uploadUrl);
  final ownClient = client == null;
  final http = client ?? HttpClient();
  try {
    if (ownClient) {
      await SystemProxy.ensureFresh();
      http.findProxy = (url) => SystemProxy.routeFor(url).directive;
    }
    http.connectionTimeout = const Duration(seconds: 30);
    final boundary =
        '----moli${DateTime.now().microsecondsSinceEpoch}'
        '${Random().nextInt(1 << 32)}';
    final body = <int>[];
    void addText(String text) => body.addAll(utf8.encode(text));
    addText(
      '--$boundary\r\n'
      'Content-Disposition: form-data; name="${target.fileField}"; '
      'filename="${payload.fileName}"\r\n'
      'Content-Type: text/javascript; charset=utf-8\r\n\r\n',
    );
    body.addAll(utf8.encode(payload.script));
    addText('\r\n--$boundary--\r\n');

    final request = await http
        .postUrl(uri)
        .timeout(const Duration(seconds: 60));
    request.headers
      ..set(HttpHeaders.userAgentHeader, 'Moli-Helper/1.0 extension-export')
      ..set(
        HttpHeaders.contentTypeHeader,
        'multipart/form-data; boundary=$boundary',
      )
      ..contentLength = body.length;
    request.add(body);
    final response = await request.close().timeout(const Duration(seconds: 60));
    final text = await utf8.decoder.bind(response).join();
    if (response.statusCode != 200) {
      final detail = text.trim();
      throw FormatException(
        '上传到「${target.name}」失败：HTTP ${response.statusCode}'
        '${detail.isEmpty ? '' : '，服务返回：${detail.length > 300 ? detail.substring(0, 300) : detail}'}',
      );
    }
    final String link;
    if (target.linkMode == 'plainUrl') {
      link = text.trim();
    } else {
      Object? decoded;
      try {
        decoded = jsonDecode(text);
      } catch (_) {
        throw FormatException(
          '上传到「${target.name}」失败：返回不是 JSON，原文：'
          '${text.trim().length > 300 ? text.trim().substring(0, 300) : text.trim()}',
        );
      }
      final data = decoded is Map ? decoded['data'] : null;
      final value = '${data ?? ''}'.trim();
      if (value.isEmpty) {
        throw FormatException(
          '上传到「${target.name}」失败：返回 JSON 没有 data，原文：'
          '${text.trim().length > 300 ? text.trim().substring(0, 300) : text.trim()}',
        );
      }
      link = value.startsWith('http://') || value.startsWith('https://')
          ? value
          : '${target.downloadPrefix}'
                '${value.startsWith('/') ? value.substring(1) : value}';
    }
    final parsed = Uri.tryParse(link);
    if (parsed == null ||
        (parsed.scheme != 'https' && parsed.scheme != 'http') ||
        parsed.host.isEmpty) {
      throw FormatException('上传失败：拼出的不是链接（$link）');
    }
    return link;
  } finally {
    if (ownClient) http.close(force: true);
  }
}
