import 'package:flutter/services.dart';

/// 第三方导入目录的原生桥（`com.moli.reader/import_dir`）。
///
/// 从其他应用打开/分享的书默认直写到这个目录（首次导入时由原生
/// 引导选择，之后可在设置页更换），不再逐本弹保存对话框。
/// 目录的持久化与授权有效性由原生持有，Dart 只读展示名与更换。
///
/// 平台缺失（桌面/测试未 mock）或通道异常一律返回 null，不崩：
/// 设置页按「未设置」展示即可。
class ImportDirInfo {
  const ImportDirInfo({
    required this.uri,
    required this.name,
    required this.valid,
  });

  /// SAF tree URI 字符串，仅作标识透传，Dart 不解析。
  final String uri;

  /// 目录展示名（如「茉莉导入」）。
  final String name;

  /// 持久化授权是否仍有效；失效时需重新选择。
  final bool valid;

  static ImportDirInfo? fromMap(Object? value) {
    if (value is! Map) return null;
    final name = value['name'];
    if (name is! String || name.isEmpty) return null;
    return ImportDirInfo(
      uri: value['uri'] is String ? value['uri'] as String : '',
      name: name,
      valid: value['valid'] == true,
    );
  }
}

const _importDirChannel = MethodChannel('com.moli.reader/import_dir');

/// 当前第三方导入目录；未设置/平台缺失/异常时为 null。
Future<ImportDirInfo?> getImportDir() async {
  try {
    return ImportDirInfo.fromMap(
      await _importDirChannel.invokeMethod<Object?>('getImportDir'),
    );
  } on MissingPluginException {
    return null;
  } on PlatformException {
    return null;
  }
}

/// 打开系统目录选择器更换导入目录；用户取消/平台缺失/异常时为
/// null（保持原目录不变）。
Future<ImportDirInfo?> pickImportDir() async {
  try {
    return ImportDirInfo.fromMap(
      await _importDirChannel.invokeMethod<Object?>('pickImportDir'),
    );
  } on MissingPluginException {
    return null;
  } on PlatformException {
    return null;
  }
}
