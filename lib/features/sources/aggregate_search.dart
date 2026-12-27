import 'dart:async';

import 'book_source.dart';
import 'source_debug.dart';
import 'legado_engine.dart' show SourceBookItem;

/// 聚合搜索策略：并发上限 + 单源等待上限。
///
/// 顺序语义（用户 2026-12-27 定版）：删除权重（weight）功能，
/// 谁响应快谁先出结果——结果按各源到达顺序流式呈现，书源
/// JSON 的 `weight` 字段只保留解析兼容，不影响调度、排序
/// 或去重保留。去重保留先到者。
///
/// 去重键为规范化「书名|作者」：同名同作者只保留先到书源的
/// 那条。作者缺失时退化为「书名|bookUrl 主机」避免误杀同名
/// 不同书。单源搜索（onlySource）不跨源去重，由调用方决定。
class AggregateSearchPolicy {
  const AggregateSearchPolicy({
    this.maxConcurrent = 4,
    this.perSourceTimeout = const Duration(seconds: 60),
  });

  /// 同时在飞的书源数上限。书源 JS 引擎按源串行，但跨源并发过高
  /// 会同时打爆网络与 QuickJS 运行时；4 是手机上的稳妥值。
  final int maxConcurrent;

  /// 聚合层单个书源一页的等待上限：慢源不拖住整页结果，超时
  /// 记为该源失败并写调试日志（源名+等待时长）。单源搜索不
  /// 走这里，按引擎的宽松预算走。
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

/// 对按到达顺序排列的各源结果做跨源去重：先到者保留。
/// 返回 sourceKey → 去重后列表，保持到达顺序。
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

/// 并发受限地跑一轮聚合搜索。调度按输入顺序（书源管理里的
/// 顺序），结果按**到达顺序**返回并经 [onOutcome] 流式回调，
/// 快源先出、慢源不插队，weight 不参与。单源失败/超时收进
/// outcome.error 不抛错，并写调试日志（源名、耗时、错误原文；
/// 超时写明等待上限）。
Future<List<AggregateSourceOutcome>> runAggregateSearch({
  required List<BookSource> sources,
  required Future<List<SourceBookItem>> Function(BookSource source) load,
  AggregateSearchPolicy policy = AggregateSearchPolicy.standard,
  void Function(AggregateSourceOutcome outcome)? onOutcome,
}) async {
  final outcomes = <AggregateSourceOutcome>[];
  var next = 0;

  Future<void> worker() async {
    while (true) {
      final index = next++;
      if (index >= sources.length) return;
      final source = sources[index];
      final watch = Stopwatch()..start();
      AggregateSourceOutcome outcome;
      try {
        final items = await load(source).timeout(policy.perSourceTimeout);
        outcome = AggregateSourceOutcome(
          source: source,
          items: items,
          elapsed: watch.elapsed,
        );
        SourceDebugLog.instance.add(
          sourceKey: source.key,
          sourceName: source.bookSourceName,
          stage: '聚合搜索',
          message: '返回 ${items.length} 本（${watch.elapsed.inMilliseconds}ms）',
        );
      } catch (error) {
        outcome = AggregateSourceOutcome(
          source: source,
          error: error,
          elapsed: watch.elapsed,
        );
        SourceDebugLog.instance.add(
          sourceKey: source.key,
          sourceName: source.bookSourceName,
          stage: '聚合搜索',
          message: error is TimeoutException
              ? '超时：等待超过 ${policy.perSourceTimeout.inSeconds} 秒未返回'
                    '（已等 ${watch.elapsed.inMilliseconds}ms），跳过该源'
              : '失败（${watch.elapsed.inMilliseconds}ms）：$error',
          level: SourceDebugLevel.error,
        );
      }
      outcomes.add(outcome);
      onOutcome?.call(outcome);
    }
  }

  final workers = policy.maxConcurrent.clamp(1, 16);
  await Future.wait(<Future<void>>[
    for (var i = 0; i < workers && i < sources.length; i++) worker(),
  ]);
  return outcomes;
}

/// One row of the merged aggregate list: the first-arriving
/// source's entry for a book, plus how many sources carry it.
class AggregateMergedItem {
  const AggregateMergedItem({
    required this.item,
    required this.source,
    required this.sourceCount,
    required this.matchTier,
    required this.arrivalIndex,
  });

  final SourceBookItem item;

  /// The fastest source that returned this book; tapping the row
  /// opens through it.
  final BookSource source;

  /// Distinct sources that returned the same book (≥1).
  final int sourceCount;

  /// Keyword match tier: 0 title exact, 1 title contains,
  /// 2 author match, 3 other. Lower sorts first.
  final int matchTier;

  /// Global arrival order across sources (streaming stability:
  /// within a tier, earlier arrivals never move).
  final int arrivalIndex;
}

/// Keyword match tier for [item] (normalized comparison).
int aggregateMatchTier(SourceBookItem item, String keyword) {
  final key = _normalize(keyword);
  if (key.isEmpty) return 3;
  final title = _normalize(item.title);
  if (title == key) return 0;
  if (title.contains(key)) return 1;
  if (_normalize(item.author).contains(key)) return 2;
  return 3;
}

/// Merges per-source outcomes (already in arrival order) into the
/// single best-match list: same book (normalized title+author)
/// collapses to one row keeping the first-arriving source and
/// counting carriers; ordering is match tier first, arrival order
/// within a tier. Because arrival indices only grow, streaming
/// updates insert new rows without reordering shown ones within
/// a tier. `weight` plays no part.
List<AggregateMergedItem> mergeAggregateResults(
  List<AggregateSourceOutcome> outcomes,
  String keyword,
) {
  final byKey = <String, AggregateMergedItem>{};
  final carriers = <String, Set<String>>{};
  var arrival = 0;
  for (final outcome in outcomes) {
    for (final item in outcome.items) {
      final key = aggregateDedupeKey(item);
      carriers.putIfAbsent(key, () => <String>{}).add(outcome.source.key);
      byKey.putIfAbsent(
        key,
        () => AggregateMergedItem(
          item: item,
          source: outcome.source,
          sourceCount: 1,
          matchTier: aggregateMatchTier(item, keyword),
          arrivalIndex: arrival,
        ),
      );
      arrival++;
    }
  }
  final merged =
      <AggregateMergedItem>[
        for (final entry in byKey.entries)
          AggregateMergedItem(
            item: entry.value.item,
            source: entry.value.source,
            sourceCount: carriers[entry.key]!.length,
            matchTier: entry.value.matchTier,
            arrivalIndex: entry.value.arrivalIndex,
          ),
      ]..sort((a, b) {
        final byTier = a.matchTier.compareTo(b.matchTier);
        return byTier != 0 ? byTier : a.arrivalIndex.compareTo(b.arrivalIndex);
      });
  return merged;
}
