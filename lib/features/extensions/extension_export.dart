import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'extension_models.dart';
import 'system_proxy.dart';

/// 扩展导出（batch155）：单个扩展原样导出为 .js；多个扩展打包为
/// 一个 bundle .js（base64 列表），茉莉导入时自动拆开逐个安装，
/// 网络链接导入同样适用。网络托管用 0x0.st（免账号、免梯子外
/// 的公开文件托管，secret 长链接，文件小保留约一年）。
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

/// 上传到 0x0.st，返回可直接导入的网络链接。
/// [client]/[endpoint] 仅供测试注入本地服务。
Future<String> uploadExtensionExport(
  ExtensionExportPayload payload, {
  HttpClient? client,
  Uri? endpoint,
}) async {
  final uri = endpoint ?? Uri.parse('https://0x0.st');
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
    // secret：长随机链接，不容易被猜到。
    addText(
      '--$boundary\r\n'
      'Content-Disposition: form-data; name="secret"\r\n\r\n'
      '\r\n',
    );
    addText(
      '--$boundary\r\n'
      'Content-Disposition: form-data; name="file"; '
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
        '上传失败：HTTP ${response.statusCode}'
        '${detail.isEmpty ? '' : '（$detail）'}',
      );
    }
    final link = text.trim();
    final parsed = Uri.tryParse(link);
    if (parsed == null ||
        (parsed.scheme != 'https' && parsed.scheme != 'http') ||
        parsed.host.isEmpty) {
      throw FormatException('上传失败：托管服务返回的不是链接（$link）');
    }
    return link;
  } finally {
    if (ownClient) http.close(force: true);
  }
}
