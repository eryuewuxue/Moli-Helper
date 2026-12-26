import 'package:flutter/foundation.dart';

/// 书源调试日志（批次5）：规则逐步输出与 `java.log` 的可见汇聚点。
///
/// 引擎每一步（搜索/发现/详情/目录/正文）与书源 JS 的 `java.log`
/// 都写到这里，校验页与调试页实时展示。环形上限防止长会话无限增长；
/// 单条截断防止书源把整页 HTML 打进日志。日志只存内存，不落盘——
/// 里面可能含书源自己打印的敏感串，复制分享前由用户自行检查。
enum SourceDebugLevel { info, warn, error }

class SourceDebugEntry {
  const SourceDebugEntry({
    required this.time,
    required this.sourceKey,
    required this.sourceName,
    required this.stage,
    required this.message,
    this.level = SourceDebugLevel.info,
  });

  final DateTime time;

  /// BookSource.key；全局日志为空串。
  final String sourceKey;
  final String sourceName;

  /// 阶段：搜索/发现/详情/目录/正文/java.log/校验/代理 等。
  final String stage;
  final String message;
  final SourceDebugLevel level;

  String get clock {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(time.hour)}:${two(time.minute)}:${two(time.second)}';
  }

  String get line =>
      '[$clock]${sourceName.isEmpty ? '' : ' $sourceName'} · $stage · $message';
}

class SourceDebugLog extends ChangeNotifier {
  SourceDebugLog._();

  static final SourceDebugLog instance = SourceDebugLog._();

  static const int maxEntries = 600;
  static const int maxMessageLength = 2000;

  final List<SourceDebugEntry> _entries = <SourceDebugEntry>[];

  List<SourceDebugEntry> get entries => List.unmodifiable(_entries);

  List<SourceDebugEntry> entriesFor(String sourceKey) => _entries
      .where((e) => e.sourceKey.isEmpty || e.sourceKey == sourceKey)
      .toList(growable: false);

  void add({
    String sourceKey = '',
    String sourceName = '',
    required String stage,
    required String message,
    SourceDebugLevel level = SourceDebugLevel.info,
  }) {
    var text = message.trim();
    if (text.isEmpty) return;
    if (text.length > maxMessageLength) {
      text = '${text.substring(0, maxMessageLength)}…（已截断）';
    }
    _entries.add(
      SourceDebugEntry(
        time: DateTime.now(),
        sourceKey: sourceKey,
        sourceName: sourceName,
        stage: stage,
        message: text,
        level: level,
      ),
    );
    if (_entries.length > maxEntries) {
      _entries.removeRange(0, _entries.length - maxEntries);
    }
    notifyListeners();
  }

  void clear({String? sourceKey}) {
    if (sourceKey == null) {
      _entries.clear();
    } else {
      _entries.removeWhere((e) => e.sourceKey == sourceKey);
    }
    notifyListeners();
  }

  String exportText({String? sourceKey}) {
    final list = sourceKey == null ? _entries : entriesFor(sourceKey);
    return list.map((e) => e.line).join('\n');
  }
}
