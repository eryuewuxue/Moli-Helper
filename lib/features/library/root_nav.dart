import 'dart:convert';

import 'package:flutter/material.dart';

/// The four root pages behind the floating bottom bar, in their
/// default order. 「我的」 and 「设置」 can be reordered but never
/// hidden — hiding either would strand the user without the shelf
/// or without the very settings page that could undo it.
enum RootTab {
  mine(
    'mine',
    '我的',
    Icons.account_circle_rounded,
    Icons.account_circle_outlined,
    canHide: false,
  ),
  extensions(
    'extensions',
    '扩展',
    Icons.extension_rounded,
    Icons.extension_outlined,
    canHide: true,
  ),
  // 扩展+（增强版板块，batch184）：设计与扩展页一样，导航栏
  // 可显示、可排序，默认开启（batch188），默认位置在扩展
  // 右边、设置左边。
  extensionsPlus(
    'extensionsPlus',
    '扩展+',
    Icons.extension_rounded,
    Icons.extension_outlined,
    canHide: true,
  ),
  stats(
    'stats',
    '统计',
    Icons.insights_rounded,
    Icons.insights_outlined,
    canHide: true,
  ),
  settings(
    'settings',
    '设置',
    Icons.settings_rounded,
    Icons.settings_outlined,
    canHide: false,
  );

  const RootTab(
    this.id,
    this.label,
    this.selectedIcon,
    this.icon, {
    required this.canHide,
  });

  final String id;
  final String label;
  final IconData selectedIcon;
  final IconData icon;
  final bool canHide;

  static RootTab? fromId(Object? id) {
    for (final tab in RootTab.values) {
      if (tab.id == id) return tab;
    }
    return null;
  }
}

/// Bottom-bar layout the user chose in 设置 · 导航栏： the order of
/// all four tabs (hidden ones keep their slot so unhiding restores
/// their place) plus the set currently hidden.
@immutable
class RootNavConfig {
  const RootNavConfig({required this.order, required this.hidden});

  static const defaults = RootNavConfig(
    order: RootTab.values,
    hidden: <RootTab>{},
  );

  /// Every tab exactly once, in bar order.
  final List<RootTab> order;

  /// Tabs kept off the bar. Only [RootTab.canHide] tabs may appear.
  final Set<RootTab> hidden;

  List<RootTab> get visibleTabs => [
    for (final tab in order)
      if (!hidden.contains(tab)) tab,
  ];

  bool isVisible(RootTab tab) => !hidden.contains(tab);

  /// Where to land when [current] is (or becomes) hidden: the first
  /// visible tab. Always exists — 我的/设置 cannot be hidden.
  RootTab fallbackFor(RootTab current) =>
      isVisible(current) ? current : visibleTabs.first;

  RootNavConfig reorder(int oldIndex, int newIndex) {
    final next = [...order];
    final tab = next.removeAt(oldIndex);
    next.insert(newIndex, tab);
    return RootNavConfig(order: next, hidden: hidden);
  }

  /// Hiding a tab that [RootTab.canHide] forbids is a no-op, so no
  /// caller (settings switch, restored backup, hand-edited JSON)
  /// can strand the user.
  RootNavConfig setHidden(RootTab tab, bool hide) {
    if (hide && !tab.canHide) return this;
    final next = {...hidden};
    if (hide) {
      next.add(tab);
    } else {
      next.remove(tab);
    }
    return RootNavConfig(order: order, hidden: next);
  }

  String encode() => jsonEncode({
    // v2（batch188）：扩展+改默认开启。旧版存量（无 v 或 v<2）
    // 里扩展+的隐藏多半是旧默认而非用户主动关，解码时迁移
    // 为开启；v2 之后用户主动关会原样保留。
    'v': 2,
    'order': [for (final tab in order) tab.id],
    'hidden': [
      for (final tab in order)
        if (hidden.contains(tab)) tab.id,
    ],
  });

  /// Tolerant decode: unknown/duplicate ids drop out, tabs missing
  /// from a stored order (older/newer app versions) append in
  /// default order, and non-hideable tabs are never hidden.
  static RootNavConfig decode(String? raw) {
    if (raw == null || raw.isEmpty) return defaults;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return defaults;
      final order = <RootTab>[];
      final rawOrder = decoded['order'];
      if (rawOrder is List) {
        for (final id in rawOrder) {
          final tab = RootTab.fromId(id);
          if (tab != null && !order.contains(tab)) order.add(tab);
        }
      }
      for (final tab in RootTab.values) {
        if (order.contains(tab)) continue;
        if (tab == RootTab.extensionsPlus) {
          // 旧存量没有扩展+：插到扩展右边（设置左边），
          // 不追加到设置后面。
          final ext = order.indexOf(RootTab.extensions);
          if (ext >= 0) {
            order.insert(ext + 1, tab);
            continue;
          }
        }
        order.add(tab);
      }
      final hidden = <RootTab>{};
      final rawHidden = decoded['hidden'];
      if (rawHidden is List) {
        for (final id in rawHidden) {
          final tab = RootTab.fromId(id);
          if (tab != null && tab.canHide) hidden.add(tab);
        }
      }
      // 旧版存量迁移（batch188）：扩展+默认开启，旧默认的
      // 隐藏不算用户主动关；v2 存量尊重用户自己的开关。
      final version = decoded['v'];
      if (version is! num || version < 2) {
        hidden.remove(RootTab.extensionsPlus);
      }
      return RootNavConfig(order: order, hidden: hidden);
    } catch (_) {
      return defaults;
    }
  }

  @override
  bool operator ==(Object other) =>
      other is RootNavConfig &&
      _listEquals(order, other.order) &&
      hidden.length == other.hidden.length &&
      hidden.containsAll(other.hidden);

  @override
  int get hashCode =>
      Object.hash(Object.hashAll(order), Object.hashAll(hidden));

  static bool _listEquals(List<RootTab> a, List<RootTab> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}

/// The live bottom-bar layout, shared between the shell (which
/// renders the bar) and 设置 (which edits it), mirroring
/// MoliAppearance: a plain [ValueNotifier], persistence is the
/// callers' repository read/write under [settingKey].
abstract final class RootNav {
  static const settingKey = 'root_nav_v1';

  /// Generation guard, same contract as MoliAppearance: async
  /// readers capture [generation] before awaiting the stored value
  /// and apply via [applyLoaded], so a stale read never overwrites
  /// a choice the user just made in settings.
  static int _generation = 0;
  static int get generation => _generation;

  static final ValueNotifier<RootNavConfig> config =
      ValueNotifier<RootNavConfig>(RootNavConfig.defaults)
        ..addListener(() => _generation++);

  static void setConfig(RootNavConfig next) {
    _generation++;
    config.value = next;
  }

  static bool applyLoaded(RootNavConfig loaded, int generationAtStart) {
    if (generationAtStart != _generation) return false;
    config.value = loaded;
    return true;
  }
}
