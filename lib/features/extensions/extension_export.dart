import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'extension_ecosystem.dart';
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
      .replaceAll(RegExp(r'[\\/:*?"<>|]+'), '-')
      .replaceAll(RegExp(r'\s+'), '')
      .replaceAll(RegExp(r'^-+|-+$'), '');
  return cleaned.isEmpty ? '未命名' : cleaned;
}

/// 导出本地文件默认名（batch186）：对应规则前缀 + 名字，
/// 如「茉莉扩展-光遇聚合.js」「茉莉直链规则-知秋网盘.js」
/// 「茉莉字典规则-必应.js」「茉莉气泡规则-默认气泡.js」。
String moliRuleExportFileName(String kind, String name) =>
    '$kind-${_safeFileStem(name)}.js';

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
      fileName: moliRuleExportFileName(
        ext.config.plus ? '茉莉扩展+' : '茉莉扩展',
        ext.config.name,
      ),
      script: stripLoginStateFromScript(ext.script),
      count: 1,
    );
  }
  final encoded = [
    for (final ext in extensions)
      base64Encode(utf8.encode(stripLoginStateFromScript(ext.script))),
  ];
  return ExtensionExportPayload(
    fileName:
        '${extensions.every((e) => e.config.plus) ? '茉莉扩展+合集' : '茉莉扩展合集'}-${extensions.length}个.js',
    script:
        '$extensionBundleMarker\n'
        '// 茉莉扩展合集（${extensions.length} 个），导入茉莉自动拆开安装。\n'
        'const __moliExtensionBundle = ${jsonEncode(encoded)};\n',
    count: extensions.length,
  );
}

/// 是 bundle 则返回内含脚本列表，否则 null（普通单扩展）。
List<String>? decodeExtensionBundle(String script) {
  // 下载回来的合集可能带 BOM，剥掉再认标记（batch165）。
  final trimmed = script.replaceFirst('\uFEFF', '').trimLeft();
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

  /// 复制/导出用的 JS 规则（一套格式，导入可直接认）。
  String toJsRule() =>
      'export default {\n'
      '  name: ${jsonEncode(name)},\n'
      '  uploadUrl: ${jsonEncode(uploadUrl)},\n'
      '  fileField: ${jsonEncode(fileField)},\n'
      '  downloadPrefix: ${jsonEncode(downloadPrefix)},\n'
      '};\n';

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

/// 解析粘贴导入的直链规则 JSON（batch167）。只认一种格式
/// （用户定版，不做多套）：单个对象，summary 名称、uploadUrl
/// 上传地址（形如 地址,{请求选项}，body 里值为 fileRequest
/// 的键是文件字段名）、downloadUrlRule 下载拼接
/// （$.data@js:... '前缀' + result）。转内部简单规则
/// [ExportTarget]。解析不了抛 FormatException 带真实原因。
ExportTarget parseExportTargetImport(String raw) {
  final text = raw.replaceFirst('\uFEFF', '').trim();
  if (text.isEmpty) {
    throw const FormatException('没有粘贴内容');
  }
  // 只填上传地址也能加：其余自动（名称取域名、文件字段
  // file、返回自动识别链接）。
  final bareUri = Uri.tryParse(text);
  if (!text.startsWith('{') &&
      bareUri != null &&
      (bareUri.scheme == 'https' || bareUri.scheme == 'http') &&
      bareUri.host.isNotEmpty &&
      !text.contains(RegExp(r'\s'))) {
    return ExportTarget(
      id: 'target-${DateTime.now().microsecondsSinceEpoch}-${bareUri.host.hashCode}',
      name: bareUri.host,
      uploadUrl: text,
    );
  }
  final Object? decoded;
  try {
    decoded = jsonDecode(jsConfigToJson(text));
  } catch (e) {
    if (e is FormatException && e.message.contains('JS 配置')) rethrow;
    throw FormatException('不是有效 JSON/JS 配置，也不是上传地址：$e');
  }
  if (decoded is! Map) {
    throw const FormatException('直链规则 JSON 应是单个对象');
  }
  // JS 简单字段：name/uploadUrl/fileField/downloadPrefix。
  if (decoded['summary'] == null &&
      decoded['downloadUrlRule'] == null &&
      decoded['uploadUrl'] != null) {
    final url = '${decoded['uploadUrl']}'.trim();
    final uri = Uri.tryParse(url);
    if (uri == null ||
        (uri.scheme != 'https' && uri.scheme != 'http') ||
        uri.host.isEmpty) {
      throw FormatException('上传地址不是有效链接：$url');
    }
    final simpleName = '${decoded['name'] ?? ''}'.trim();
    return ExportTarget(
      id: 'target-${DateTime.now().microsecondsSinceEpoch}-${uri.host.hashCode}',
      name: simpleName.isEmpty ? uri.host : simpleName,
      uploadUrl: url,
      fileField: '${decoded['fileField'] ?? 'file'}'.trim().isEmpty
          ? 'file'
          : '${decoded['fileField']}'.trim(),
      linkMode: decoded['linkMode'] == 'plainUrl' ? 'plainUrl' : 'jsonData',
      downloadPrefix: '${decoded['downloadPrefix'] ?? ''}'.trim(),
    );
  }
  final name = '${decoded['summary'] ?? ''}'.trim();
  if (name.isEmpty) {
    throw const FormatException('缺名称（summary）');
  }
  final uploadRaw = '${decoded['uploadUrl'] ?? ''}'.trim();
  if (uploadRaw.isEmpty) {
    throw const FormatException('缺上传地址（uploadUrl）');
  }
  final rule = '${decoded['downloadUrlRule'] ?? ''}'.trim();
  if (rule.isEmpty) {
    throw const FormatException('缺下载规则（downloadUrlRule）');
  }
  var uploadUrl = uploadRaw;
  var fileField = 'file';
  final optionAt = uploadRaw.indexOf(',{');
  if (optionAt >= 0) {
    uploadUrl = uploadRaw.substring(0, optionAt).trim();
    Object? options;
    try {
      options = jsonDecode(uploadRaw.substring(optionAt + 1).trim());
    } catch (e) {
      throw FormatException('uploadUrl 里的请求选项不是有效 JSON：$e');
    }
    if (options is Map) {
      final method = '${options['method'] ?? 'POST'}'.toUpperCase();
      if (method != 'POST') {
        throw FormatException('只支持 POST 上传，这个是 $method');
      }
      final body = options['body'];
      if (body is Map && body.isNotEmpty) {
        fileField = '${body.entries.first.key}';
        for (final entry in body.entries) {
          if ('${entry.value}' == 'fileRequest') {
            fileField = '${entry.key}';
            break;
          }
        }
      }
    }
  }
  final uri = Uri.tryParse(uploadUrl);
  if (uri == null ||
      (uri.scheme != 'https' && uri.scheme != 'http') ||
      uri.host.isEmpty) {
    throw FormatException('上传地址不是有效链接：$uploadUrl');
  }
  if (!rule.contains(r'$.data')) {
    throw const FormatException('downloadUrlRule 应含 \$.data');
  }
  final prefix = RegExp(r"""['"](https?://[^'"]*)['"]\s*\+\s*result""")
      .firstMatch(rule);
  return ExportTarget(
    id: 'target-${DateTime.now().microsecondsSinceEpoch}-${name.hashCode}',
    name: name,
    uploadUrl: uploadUrl,
    fileField: fileField.isEmpty ? 'file' : fileField,
    linkMode: 'jsonData',
    downloadPrefix: prefix?.group(1) ?? '',
  );
}

/// 网络导入直链规则（batch167）：GET 链接内容（JS/JSON
/// 都认），解析成内部规则。失败带真实原因。
Future<ExportTarget> fetchExportTargetImport(
  String url, {
  HttpClient? client,
}) async {
  final uri = Uri.tryParse(url.trim());
  if (uri == null ||
      (uri.scheme != 'https' && uri.scheme != 'http') ||
      uri.host.isEmpty) {
    throw FormatException('不是有效链接：${url.trim()}');
  }
  final ownClient = client == null;
  final http = client ?? HttpClient();
  try {
    if (ownClient) {
      await SystemProxy.ensureFresh();
      http.findProxy = (u) => SystemProxy.routeFor(u).directive;
    }
    http.connectionTimeout = const Duration(seconds: 30);
    final request = await http.getUrl(uri).timeout(const Duration(seconds: 60));
    request.headers.set(
      HttpHeaders.userAgentHeader,
      'Moli-Helper/1.0 export-target-import',
    );
    final response = await request.close().timeout(const Duration(seconds: 60));
    final text = await utf8.decoder.bind(response).join();
    if (response.statusCode != 200) {
      throw FormatException(
        '下载直链规则失败：HTTP ${response.statusCode}'
        '${text.trim().isEmpty ? '' : '，服务返回：${text.trim().length > 200 ? text.trim().substring(0, 200) : text.trim()}'}',
      );
    }
    return parseExportTargetImport(text);
  } finally {
    if (ownClient) http.close(force: true);
  }
}

/// 下载规则原文（JS/JSON），供自动识别类型后解析。
Future<String> fetchRuleText(String url, {HttpClient? client}) async {
  final uri = Uri.tryParse(url.trim());
  if (uri == null ||
      (uri.scheme != 'https' && uri.scheme != 'http') ||
      uri.host.isEmpty) {
    throw FormatException('不是有效链接：${url.trim()}');
  }
  final ownClient = client == null;
  final http = client ?? HttpClient();
  try {
    if (ownClient) {
      await SystemProxy.ensureFresh();
      http.findProxy = (u) => SystemProxy.routeFor(u).directive;
    }
    final request = await http.getUrl(uri).timeout(const Duration(seconds: 60));
    final response = await request.close().timeout(const Duration(seconds: 60));
    final text = await utf8.decoder.bind(response).join();
    if (response.statusCode != 200) {
      throw FormatException('下载规则失败：HTTP ${response.statusCode}');
    }
    return text;
  } finally {
    if (ownClient) http.close(force: true);
  }
}

/// JS 配置转 JSON（batch167）：认 export default {...}、
/// const/let/var config = {...}、module.exports = {...}，
/// 只解析简单字段对象，不执行 JS。普通 JSON 原样返回。
String jsConfigToJson(String text) {
  final trimmed = text.trim();
  final isJs = RegExp(
    r'^(export\s+default|module\.exports\s*=|(const|let|var)\s+\w+\s*=)',
  ).hasMatch(trimmed);
  if (!isJs) return text;
  final start = trimmed.indexOf('{');
  if (start < 0) {
    throw const FormatException('JS 配置里找不到对象 {...}');
  }
  // 找配平的右括号（跳过字符串）。
  var depth = 0;
  String? quote;
  var end = -1;
  for (var i = start; i < trimmed.length; i++) {
    final c = trimmed[i];
    if (quote != null) {
      if (c == r'\') {
        i++;
      } else if (c == quote) {
        quote = null;
      }
      continue;
    }
    if (c == "'" || c == '"' || c == '`') {
      quote = c;
    } else if (c == '{') {
      depth++;
    } else if (c == '}') {
      depth--;
      if (depth == 0) {
        end = i;
        break;
      }
    }
  }
  if (end < 0) {
    throw const FormatException('JS 配置对象括号不配平');
  }
  return _jsObjectToJson(trimmed.substring(start, end + 1));
}

/// JS 对象字面量 → JSON：无引号键补引号、单引号/模板字符串
/// 转双引号、去尾逗号与注释。只处理简单字段。
String _jsObjectToJson(String src) {
  final out = StringBuffer();
  var i = 0;
  while (i < src.length) {
    final c = src[i];
    // 注释。
    if (c == '/' && i + 1 < src.length && src[i + 1] == '/') {
      while (i < src.length && src[i] != '\n') {
        i++;
      }
      continue;
    }
    if (c == '/' && i + 1 < src.length && src[i + 1] == '*') {
      final close = src.indexOf('*/', i + 2);
      i = close < 0 ? src.length : close + 2;
      continue;
    }
    // 字符串：统一双引号转义。
    if (c == "'" || c == '"' || c == '`') {
      final quote = c;
      i++;
      final value = StringBuffer();
      while (i < src.length && src[i] != quote) {
        if (src[i] == '\\' && i + 1 < src.length) {
          final next = src[i + 1];
          value.write(switch (next) {
            'n' => '\n',
            't' => '\t',
            'r' => '\r',
            _ => next,
          });
          i += 2;
        } else {
          value.write(src[i]);
          i++;
        }
      }
      i++; // closing quote
      out.write(jsonEncode(value.toString()));
      continue;
    }
    // 尾逗号：逗号后只剩空白和 ]/} 则丢弃。
    if (c == ',') {
      var j = i + 1;
      while (j < src.length && ' \t\r\n'.contains(src[j])) {
        j++;
      }
      if (j < src.length && (src[j] == '}' || src[j] == ']')) {
        i++;
        continue;
      }
      out.write(c);
      i++;
      continue;
    }
    // 无引号键 / 裸标识符值。
    if (RegExp(r'[A-Za-z_$]').hasMatch(c)) {
      var j = i;
      while (j < src.length && RegExp(r'[\w$]').hasMatch(src[j])) {
        j++;
      }
      final word = src.substring(i, j);
      var k = j;
      while (k < src.length && ' \t\r\n'.contains(src[k])) {
        k++;
      }
      if (k < src.length && src[k] == ':') {
        out.write(jsonEncode(word));
      } else if (word == 'true' || word == 'false' || word == 'null') {
        out.write(word);
      } else {
        throw FormatException('JS 配置只支持简单字段，遇到变量 $word');
      }
      i = j;
      continue;
    }
    out.write(c);
    i++;
  }
  return out.toString();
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
    final trimmed = text.trim();
    if (target.linkMode == 'plainUrl' ||
        trimmed.startsWith('http://') ||
        trimmed.startsWith('https://')) {
      // 返回自动识别：纯文本链接直接用，JSON 取 data 拼前缀。
      link = trimmed;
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
