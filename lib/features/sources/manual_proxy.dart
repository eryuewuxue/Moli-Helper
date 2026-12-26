import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'manual_proxy_config.dart';
import 'source_debug.dart';
import 'source_http.dart';

export 'manual_proxy_config.dart';

typedef ManualProxySettingReader = Future<String?> Function(String key);
typedef ManualProxySettingWriter = Future<void> Function(
  String key,
  String value,
);

class ManualProxyStore extends ChangeNotifier {
  ManualProxyStore._();

  static final ManualProxyStore instance = ManualProxyStore._();

  static const String settingKey = 'manual_proxy_v1';

  ManualProxySettingReader? _read;
  ManualProxySettingWriter? _write;
  ManualProxyConfig _config = const ManualProxyConfig();
  bool _loaded = false;

  ManualProxyConfig get config => _config;
  bool get loaded => _loaded;

  Future<void> bind({
    required ManualProxySettingReader read,
    required ManualProxySettingWriter write,
  }) async {
    _read = read;
    _write = write;
    await reload();
  }

  Future<void> reload() async {
    final read = _read;
    if (read != null) {
      try {
        _config = ManualProxyConfig.tryParse(await read(settingKey));
      } catch (_) {
        _config = const ManualProxyConfig();
      }
    }
    _loaded = true;
    _apply();
    notifyListeners();
  }

  /// 保存并立即生效（换掉连接池，旧连接不沿用旧路由）。
  /// 返回校验错误文案；null = 已保存。
  Future<String?> save(ManualProxyConfig config) async {
    final error = config.validate();
    if (error != null) return error;
    _config = config;
    _apply();
    notifyListeners();
    final write = _write;
    if (write != null) {
      await write(settingKey, jsonEncode(config.toJson()));
    }
    SourceDebugLog.instance.add(
      stage: '代理',
      message: '已切换为${config.description}',
    );
    return null;
  }

  void _apply() => SourceHttp.setManualProxy(_config);

  @visibleForTesting
  void debugSetConfig(ManualProxyConfig config) {
    _config = config;
    _loaded = true;
    _apply();
    notifyListeners();
  }
}
