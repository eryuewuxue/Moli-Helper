import 'dart:async';

import 'book_source.dart';
import 'legado_engine.dart' show SourceBookItem;

/// 聚合搜索策略（批次5）：权重排序 + 并发上限 + 单源超时 + 去重。
///
/// 权重来自书源 JSON 的 `weight` 字段（Legado 同名字段，越大越
/// 靠前；缺失为 0）。同权重保持书源管理里的原有顺序（customOrder
/// 已在 store 层排好，这里只做稳定排序）。
///
/// 去重键为规范化「书名|作者」：同名同作者只保留权重最高书源的
/// 那条（聚合搜索的意义就是一本书出现一次，点开走最可信的源）；
/// 作者缺失时退化为「书名|bookUrl 主机」避免误杀同名不同书。
/// 单源搜索（onlySource）不跨源去重，由调用方决定是否启用。
class AggregateSearchPolicy {
  const AggregateSearchPolicy({
    this.maxConcurrent = 4,
    this.perSourceTimeout = const Duration(seconds: 25),
  });

  /// 同时在飞的书源数上限。书源 JS 引擎按源串行，但跨源并发过高
  /// 会同时打爆网络与 QuickJS 运行时；4 是手机上的稳妥值。
  final int maxConcurrent;

  /// 单个书源一页的等待上限；超时记为该源失败，不拖住整页结果。
  final Duration perSourceTimeout;

  static const AggregateSearchPolicy standard = AggregateSearchPolicy();
}

class AggregateSourceOutcome {
  const AggregateSourceOutcome({
    required this.source,
    this.items = const <SourceBookItem>[],
    this.error,
    this.elapsed = Duration.zero,
  });

  final BookSource source;
  final List<SourceBookItem> items;
  final Object? error;
  final Duration elapsed;

  bool get ok => error == null;
}

/// 按 weight 降序稳定排序（同权重保持输入顺序）。
List<BookSource> sortSourcesByWeight(List<BookSource> sources) {
  final indexed =
      <({int index, BookSource source})>[
        for (var i = 0; i < sources.length; i++) (index: i, source: sources[i]),
      ]..sort((a, b) {
        final byWeight = b.source.weight.compareTo(a.source.weight);
        return byWeight != 0 ? byWeight : a.index.compareTo(b.index);
      });
  return <BookSource>[for (final e in indexed) e.source];
}

String _normalize(String value) => value
    .toLowerCase()
    .replaceAll(RegExp(r'[\s　·・\-—_《》「」『』\[\]()（）:：,，.。!！?？]'), '')
    .trim();

/// 跨源去重键。
String aggregateDedupeKey(SourceBookItem item) {
  final title = _normalize(item.title);
  final author = _normalize(item.author);
  if (author.isNotEmpty) return '$title|$author';
  final host = Uri.tryParse(item.bookUrl)?.host ?? '';
  return '$title|@$host';
}

/// 对已按权重排序的各源结果做跨源去重：先到（权重高）者保留。
/// 返回 sourceKey → 去重后列表，保持输入源顺序。
Map<String, List<SourceBookItem>> dedupeAggregateResults(
  List<AggregateSourceOutcome> outcomes, {
  Set<String>? alreadySeen,
}) {
  final seen = <String>{...?alreadySeen};
  final out = <String, List<SourceBookItem>>{};
  for (final outcome in outcomes) {
    final kept = <SourceBookItem>[];
    for (final item in outcome.items) {
      if (seen.add(aggregateDedupeKey(item))) kept.add(item);
    }
    out[outcome.source.key] = kept;
  }
  return out;
}

/// 并发受限地跑一轮聚合搜索。结果顺序与权重排序后的源顺序一致
/// （与完成先后无关），单源失败/超时收进 outcome.error 不抛错。
Future<List<AggregateSourceOutcome>> runAggregateSearch({
  required List<BookSource> sources,
  required Future<List<SourceBookItem>> Function(BookSource source) load,
  AggregateSearchPolicy policy = AggregateSearchPolicy.standard,
  void Function(AggregateSourceOutcome outcome)? onOutcome,
}) async {
  final ordered = sortSourcesByWeight(sources);
  final outcomes = List<AggregateSourceOutcome?>.filled(ordered.length, null);
  var next = 0;

  Future<void> worker() async {
    while (true) {
      final index = next++;
      if (index >= ordered.length) return;
      final source = ordered[index];
      final watch = Stopwatch()..start();
      AggregateSourceOutcome outcome;
      try {
        final items = await load(source).timeout(policy.perSourceTimeout);
        outcome = AggregateSourceOutcome(
          source: source,
          items: items,
          elapsed: watch.elapsed,
        );
      } catch (error) {
        outcome = AggregateSourceOutcome(
          source: source,
          error: error,
          elapsed: watch.elapsed,
        );
      }
      outcomes[index] = outcome;
      onOutcome?.call(outcome);
    }
  }

  final workers = policy.maxConcurrent.clamp(1, 16);
  await Future.wait(<Future<void>>[
    for (var i = 0; i < workers && i < ordered.length; i++) worker(),
  ]);
  return <AggregateSourceOutcome>[
    for (final outcome in outcomes)
      if (outcome != null) outcome,
  ];
}
