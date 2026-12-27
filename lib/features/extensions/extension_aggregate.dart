import 'extension_models.dart';

/// 聚合搜索：跨书籍扩展同时搜，谁快谁先出，最佳匹配单一合并列表，
/// 同书（规范化书名+作者）去重合并为一条，来源并列可点选。
/// 旧规矩：无权重，匹配档排序，同档先到靠前。

class AggregateSource {
  const AggregateSource({required this.extension, required this.item});
  final InstalledExtension extension;
  final ExtensionItem item;
}

class AggregateEntry {
  AggregateEntry({required this.key, required this.firstArrival})
    : sources = [];
  final String key;

  /// 首次到达序号（同档排序依据，先到靠前）。
  final int firstArrival;
  final List<AggregateSource> sources;

  AggregateSource get primary => sources.first;
  ExtensionItem get item => primary.item;
}

String normalizeAggregateText(String raw) => raw.toLowerCase().replaceAll(
  RegExp(
    r'[\s　·・\-—_：:，,。．.！!？?《》〈〉\[\]（）()“”‘’"'
    "'"
    r']',
  ),
  '',
);

String aggregateDedupeKey(ExtensionItem item) =>
    '${normalizeAggregateText(item.title)}|'
    '${normalizeAggregateText(item.author ?? '')}';

/// 匹配档：0 书名全等，1 书名前缀，2 书名包含，
/// 3 作者全等/包含，4 其他。
int aggregateMatchTier(String query, ExtensionItem item) {
  final q = normalizeAggregateText(query);
  if (q.isEmpty) return 4;
  final title = normalizeAggregateText(item.title);
  final author = normalizeAggregateText(item.author ?? '');
  if (title == q) return 0;
  if (title.startsWith(q)) return 1;
  if (title.contains(q)) return 2;
  if (author == q || author.contains(q)) return 3;
  return 4;
}

/// 合并器：按到达顺序喂入各扩展结果，任意时刻可取排序后快照。
class AggregateMerger {
  AggregateMerger(this.query);
  final String query;
  final Map<String, AggregateEntry> _byKey = {};
  int _arrival = 0;

  void addAll(InstalledExtension extension, List<ExtensionItem> items) {
    for (final item in items) {
      final key = aggregateDedupeKey(item);
      final entry = _byKey.putIfAbsent(
        key,
        () => AggregateEntry(key: key, firstArrival: _arrival),
      );
      _arrival++;
      // 同一扩展同一本书重复返回只留一条来源。
      final dup = entry.sources.any(
        (s) =>
            s.extension.config.id == extension.config.id &&
            s.item.id == item.id,
      );
      if (!dup) {
        entry.sources.add(AggregateSource(extension: extension, item: item));
      }
    }
  }

  List<AggregateEntry> get entries {
    final list = _byKey.values.toList();
    list.sort((a, b) {
      final tier = aggregateMatchTier(
        query,
        a.item,
      ).compareTo(aggregateMatchTier(query, b.item));
      if (tier != 0) return tier;
      return a.firstArrival.compareTo(b.firstArrival);
    });
    return list;
  }

  int get length => _byKey.length;
}
