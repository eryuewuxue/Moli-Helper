import 'dart:convert';

/// 茉莉扩展（纯 JS 小程序）数据模型。扩展只做数据层+声明，渲染全软件。
/// 协议见设计文档：config 顶层声明 + 五函数（book 型第一期）。

class ExtensionConfig {
  const ExtensionConfig({
    required this.id,
    required this.name,
    required this.version,
    required this.type,
    this.author,
    this.description,
    this.icon,
    this.homepage,
    this.permissions = const [],
    this.categories = const [],
    this.searchPlaceholder,
    this.hotKeywords = const [],
    this.login,
    this.buttons = const [],
    this.raw = const {},
  });

  final String id;
  final String name;
  final String version;

  /// book | comic | audio | video（第一期只运行 book，其余导入时明确报错）
  final String type;
  final String? author;
  final String? description;
  final String? icon;
  final String? homepage;
  final List<String> permissions;
  final List<ExtensionCategory> categories;
  final String? searchPlaceholder;
  final List<String> hotKeywords;

  /// 登录面板声明（第二期渲染，第一期预留字段原样保留）
  final Map<String, dynamic>? login;
  final List<ExtensionButton> buttons;
  final Map<String, dynamic> raw;

  static ExtensionConfig fromJson(Map<String, dynamic> json) {
    String req(String key) {
      final v = json[key];
      if (v is! String || v.trim().isEmpty) {
        throw FormatException('扩展 config 缺少必填字段 $key');
      }
      return v.trim();
    }

    final type = req('type');
    if (!const {'book', 'comic', 'audio', 'video'}.contains(type)) {
      throw FormatException('扩展 config.type 不合法：$type');
    }
    final search = json['search'];
    return ExtensionConfig(
      id: req('id'),
      name: req('name'),
      version: req('version'),
      type: type,
      author: json['author'] as String?,
      description: json['description'] as String?,
      icon: json['icon'] as String?,
      homepage: json['homepage'] as String?,
      permissions: _stringList(json['permissions']),
      categories: [
        for (final c in (json['categories'] as List? ?? const []))
          if (c is Map) ExtensionCategory.fromJson(c.cast<String, dynamic>()),
      ],
      searchPlaceholder: search is Map
          ? search['placeholder'] as String?
          : null,
      hotKeywords: search is Map
          ? _stringList(search['hotKeywords'])
          : const [],
      login: json['login'] is Map
          ? (json['login'] as Map).cast<String, dynamic>()
          : null,
      buttons: [
        for (final b in (json['buttons'] as List? ?? const []))
          if (b is Map) ExtensionButton.fromJson(b.cast<String, dynamic>()),
      ],
      raw: json,
    );
  }

  Map<String, dynamic> toJson() => raw.isNotEmpty
      ? raw
      : {
          'id': id,
          'name': name,
          'version': version,
          'type': type,
          if (author != null) 'author': author,
          if (description != null) 'description': description,
          if (icon != null) 'icon': icon,
          'permissions': permissions,
        };
}

List<String> _stringList(Object? v) => [
  for (final e in (v as List? ?? const []))
    if (e != null) '$e',
];

class ExtensionCategory {
  const ExtensionCategory({
    required this.id,
    required this.title,
    this.children = const [],
    this.filters = const [],
  });
  final String id;
  final String title;
  final List<ExtensionCategory> children;

  /// 筛选组原始声明（第二期面板渲染，第一期透传给 explore 的默认 filters）
  final List<Map<String, dynamic>> filters;

  static ExtensionCategory fromJson(Map<String, dynamic> json) =>
      ExtensionCategory(
        id: '${json['id'] ?? ''}',
        title: '${json['title'] ?? json['id'] ?? ''}',
        children: [
          for (final c in (json['children'] as List? ?? const []))
            if (c is Map) ExtensionCategory.fromJson(c.cast<String, dynamic>()),
        ],
        filters: [
          for (final f in (json['filters'] as List? ?? const []))
            if (f is Map) f.cast<String, dynamic>(),
        ],
      );

  /// 叶子分类（可直接 explore 的节点），层级路径标题拼好。
  List<({ExtensionCategory category, String path})> get leaves {
    if (children.isEmpty) return [(category: this, path: title)];
    return [
      for (final c in children)
        for (final leaf in c.leaves)
          (category: leaf.category, path: '$title · ${leaf.path}'),
    ];
  }

  Map<String, String> get defaultFilters => {
    for (final f in filters)
      if (f['id'] != null &&
          f['options'] is List &&
          (f['options'] as List).isNotEmpty)
        '${f['id']}': '${((f['options'] as List).first as Map)['id']}',
  };
}

class ExtensionButton {
  const ExtensionButton({
    required this.id,
    required this.place,
    required this.label,
    this.icon,
  });
  final String id;

  /// detail.actions | detail.more | chapters.toolbar | reader.menu |
  /// player.controls | item.longPress | home.toolbar
  final String place;
  final String label;
  final String? icon;

  static ExtensionButton fromJson(Map<String, dynamic> json) => ExtensionButton(
    id: '${json['id'] ?? ''}',
    place: '${json['place'] ?? ''}',
    label: '${json['label'] ?? json['id'] ?? ''}',
    icon: json['icon'] as String?,
  );
}

bool _isScalar(Object? v) => v is String || v is num;

class ExtensionItem {
  const ExtensionItem({
    required this.id,
    required this.title,
    this.author,
    this.cover,
    this.intro,
    this.kind,
    this.latest,
    this.wordCount,
    this.score,
    this.extra = const {},
    this.sections = const [],
  });
  final String id;
  final String title;
  final String? author;
  final String? cover;
  final String? intro;
  final String? kind;
  final String? latest;
  final int? wordCount;
  final double? score;
  final Map<String, dynamic> extra;
  final List<ExtensionSection> sections;

  /// 归一化一条扩展返回；缺 id/title 返回 null（调用方记丢弃日志）。
  static ExtensionItem? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final json = raw.cast<String, dynamic>();
    final id = json['id'];
    final title = json['title'];
    // id/title 必须是标量（字符串/数字）。扩展误把对象塞进 id 时
    // 直接丢弃并由调用方记日志，不拼成 "{...}" 垃圾 id 静默传下去，
    // 否则详情/目录拿到假 id 只会服务端 404，定位不到真因。
    if (!_isScalar(id) ||
        '$id'.isEmpty ||
        !_isScalar(title) ||
        '$title'.isEmpty) {
      return null;
    }
    final kind = json['kind'];
    return ExtensionItem(
      id: '$id',
      title: '$title',
      author: json['author'] as String?,
      cover: json['cover'] as String?,
      intro: json['intro'] as String?,
      kind: kind is List ? kind.join(' · ') : kind as String?,
      latest: json['latest'] as String?,
      wordCount: (json['wordCount'] as num?)?.toInt(),
      score: (json['score'] as num?)?.toDouble(),
      extra: json['extra'] is Map
          ? (json['extra'] as Map).cast<String, dynamic>()
          : const {},
      sections: [
        for (final s in (json['sections'] as List? ?? const []))
          if (s is Map)
            ExtensionSection(
              title: '${s['title'] ?? ''}',
              items: [
                for (final i in (s['items'] as List? ?? const []))
                  if (ExtensionItem.tryFromJson(i) case final item?) item,
              ],
            ),
      ],
    );
  }

  ExtensionItem merge(ExtensionItem other) => ExtensionItem(
    id: id,
    title: other.title.isEmpty ? title : other.title,
    author: other.author ?? author,
    cover: other.cover ?? cover,
    intro: other.intro ?? intro,
    kind: other.kind ?? kind,
    latest: other.latest ?? latest,
    wordCount: other.wordCount ?? wordCount,
    score: other.score ?? score,
    extra: {...extra, ...other.extra},
    sections: other.sections.isNotEmpty ? other.sections : sections,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    if (author != null) 'author': author,
    if (cover != null) 'cover': cover,
    if (intro != null) 'intro': intro,
    if (kind != null) 'kind': kind,
    if (latest != null) 'latest': latest,
    if (wordCount != null) 'wordCount': wordCount,
    if (score != null) 'score': score,
    'extra': extra,
  };

  String encode() => jsonEncode(toJson());
  static ExtensionItem decode(String raw) =>
      ExtensionItem.tryFromJson(jsonDecode(raw))!;
}

class ExtensionSection {
  const ExtensionSection({required this.title, required this.items});
  final String title;
  final List<ExtensionItem> items;
}

class ExtensionChapter {
  const ExtensionChapter({
    required this.id,
    required this.title,
    this.isVolume = false,
    this.isVip = false,
    this.updateTime,
    this.extra = const {},
  });
  final String id;
  final String title;
  final bool isVolume;
  final bool isVip;
  final String? updateTime;
  final Map<String, dynamic> extra;

  static ExtensionChapter? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final json = raw.cast<String, dynamic>();
    if (!_isScalar(json['id']) || !_isScalar(json['title'])) return null;
    return ExtensionChapter(
      id: '${json['id']}',
      title: '${json['title']}',
      isVolume: json['isVolume'] == true,
      isVip: json['isVip'] == true,
      updateTime: json['updateTime'] as String?,
      extra: json['extra'] is Map
          ? (json['extra'] as Map).cast<String, dynamic>()
          : const {},
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'isVolume': isVolume,
    'isVip': isVip,
    if (updateTime != null) 'updateTime': updateTime,
    'extra': extra,
  };
}

/// 已安装扩展：config + 脚本原文 + 启停状态。
class InstalledExtension {
  const InstalledExtension({
    required this.config,
    required this.script,
    this.enabled = true,
    this.installedAt = 0,
  });
  final ExtensionConfig config;
  final String script;
  final bool enabled;
  final int installedAt;

  InstalledExtension copyWith({bool? enabled}) => InstalledExtension(
    config: config,
    script: script,
    enabled: enabled ?? this.enabled,
    installedAt: installedAt,
  );

  Map<String, dynamic> toJson() => {
    'config': config.toJson(),
    'script': script,
    'enabled': enabled,
    'installedAt': installedAt,
  };

  static InstalledExtension fromJson(Map<String, dynamic> json) =>
      InstalledExtension(
        config: ExtensionConfig.fromJson(
          (json['config'] as Map).cast<String, dynamic>(),
        ),
        script: '${json['script'] ?? ''}',
        enabled: json['enabled'] != false,
        installedAt: (json['installedAt'] as num?)?.toInt() ?? 0,
      );
}

class ExtensionException implements Exception {
  const ExtensionException(this.message, {this.extensionId, this.functionName});
  final String message;
  final String? extensionId;
  final String? functionName;
  @override
  String toString() => message;
}

/// 多选整组移动一步：选中项保持相对顺序，整组向 [delta] 方向
/// （-1 上移 / +1 下移）移动一格，与相邻未选中项交换位置。
/// 非连续选中时各选中项同步移动一格，逐步聚拢；已到边缘的
/// 选中项不动（其余仍移动）。返回新顺序的 id 列表。
List<String> moveSelectedIds(
  List<String> ids,
  Set<String> selected,
  int delta,
) {
  final next = List.of(ids);
  if (selected.isEmpty || delta == 0) return next;
  if (delta < 0) {
    for (var i = 1; i < next.length; i++) {
      if (selected.contains(next[i]) && !selected.contains(next[i - 1])) {
        final tmp = next[i - 1];
        next[i - 1] = next[i];
        next[i] = tmp;
      }
    }
  } else {
    for (var i = next.length - 2; i >= 0; i--) {
      if (selected.contains(next[i]) && !selected.contains(next[i + 1])) {
        final tmp = next[i + 1];
        next[i + 1] = next[i];
        next[i] = tmp;
      }
    }
  }
  return next;
}

/// 多选长按拖动整组插入：被拖项 [oldIndex] 落到 [newIndex]
/// （onReorderItem 语义，newIndex 已按移除被拖项调整）时，
/// 全部选中项保持原相对顺序作为一组插入：group = ids 中选中项，
/// rest = 未选中项；L = ids 去掉被拖项，k = L 前 newIndex 项中
/// 未选中个数，group 插入 rest 的 k 处。
/// 例 ids[a,b,c,d,e] selected{b,d} drag b old1 new3 => [a,c,b,d,e]；
/// drag d old3 new0 => [b,d,a,c,e]。
List<String> insertSelectedGroup(
  List<String> ids,
  Set<String> selected,
  int oldIndex,
  int newIndex,
) {
  if (oldIndex < 0 || oldIndex >= ids.length || selected.isEmpty) {
    return List.of(ids);
  }
  final group = [
    for (final id in ids)
      if (selected.contains(id)) id,
  ];
  final rest = [
    for (final id in ids)
      if (!selected.contains(id)) id,
  ];
  final withoutDragged = List.of(ids)..removeAt(oldIndex);
  final clamped = newIndex.clamp(0, withoutDragged.length);
  final k = withoutDragged
      .take(clamped)
      .where((id) => !selected.contains(id))
      .length;
  return [...rest.sublist(0, k), ...group, ...rest.sublist(k)];
}
