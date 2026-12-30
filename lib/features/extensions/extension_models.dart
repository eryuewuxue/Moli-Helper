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
    this.note,
    this.icon,
    this.homepage,
    this.permissions = const [],
    this.categories = const [],
    this.searchPlaceholder,
    this.hotKeywords = const [],
    this.login,
    this.filters = const [],
    this.buttons = const [],
    this.raw = const {},
    this.idGenerated = false,
  });

  final String id;

  /// id 是否为软件自动生成（config 未写 id）。生成规则见
  /// [generateExtensionId]；已装扩展的 id 固定不变，编辑保存时
  /// 未写 id 的脚本沿用原 id，不因改名漂移。
  final bool idGenerated;
  final String name;
  final String version;

  /// book | comic | audio | video（book/comic 已落地容器，
  /// video 已落地容器）。详情页骨架全类型统一，
  /// 只是开始阅读进入的容器不同。
  final String type;
  final String? author;

  final String? description;

  /// 作者注释（config.note，兼容别名 comment）：多行文本，
  /// 终端入口页显示注释板块；未填写（null/空白）不显示。
  final String? note;
  final String? icon;
  final String? homepage;
  final List<String> permissions;
  final List<ExtensionCategory> categories;
  final String? searchPlaceholder;
  final List<String> hotKeywords;

  /// 登录面板声明：{title, fields:[{id,type,label,...}], submitText}
  /// type 含 text/password/select/switch/captcha（动态验证码）。
  final Map<String, dynamic>? login;

  /// 全局筛选声明（分类未声明 filters 时用）；动态选项见 getFilters。
  final List<Map<String, dynamic>> filters;

  // config.home（旧按钮网格首页声明）已下线：解析时忽略不报错，
  // 扩展首页恒为分类行+列表。筛选/登录面板 button/dropdown 不受影响。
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
    final name = req('name');
    // config.id 可选：未写/空白时按名称+站点域名稳定自动生成，
    // 同一扩展重复导入生成同一 id（视为更新）；写了则原样用。
    final rawId = json['id'];
    final explicitId = rawId is String ? rawId.trim() : '';
    return ExtensionConfig(
      id: explicitId.isNotEmpty
          ? explicitId
          : generateExtensionId(
              name: name,
              homepage: json['homepage'] as String?,
              baseUrl: (json['baseUrl'] ?? json['url']) as String?,
            ),
      idGenerated: explicitId.isEmpty,
      name: name,
      version: req('version'),
      type: type,
      author: json['author'] as String?,
      description: json['description'] as String?,
      note: _noteText(json['note'] ?? json['comment']),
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
      filters: [
        for (final f in (json['filters'] as List? ?? const []))
          if (f is Map) f.cast<String, dynamic>(),
      ],
      buttons: [
        for (final b in (json['buttons'] as List? ?? const []))
          if (b is Map) ExtensionButton.fromJson(b.cast<String, dynamic>()),
      ],
      raw: json,
    );
  }

  /// 换 id 副本（导入冲突加后缀、编辑沿用原 id 时用）。
  ExtensionConfig withId(String newId) => ExtensionConfig(
    id: newId,
    name: name,
    version: version,
    type: type,
    author: author,
    description: description,
    note: note,
    icon: icon,
    homepage: homepage,
    permissions: permissions,
    categories: categories,
    searchPlaceholder: searchPlaceholder,
    hotKeywords: hotKeywords,
    login: login,
    filters: filters,
    buttons: buttons,
    raw: raw,
    idGenerated: idGenerated,
  );

  Map<String, dynamic> toJson() => raw.isNotEmpty
      // 自动生成的 id 写回持久化副本，重启/改名后 id 不漂移。
      ? (idGenerated ? {...raw, 'id': id} : raw)
      : {
          'id': id,
          'name': name,
          'version': version,
          'type': type,
          if (author != null) 'author': author,
          if (description != null) 'description': description,
          if (note != null) 'note': note,
          if (icon != null) 'icon': icon,
          'permissions': permissions,
        };
}

/// config 未写 id 时稳定自动生成：站点域名（homepage/baseUrl）
/// 或名称英文部分作可读段，名称+域名 FNV-1a 哈希作区分段，
/// 形如 `ext.example-com.1a2b3c4d`。同一扩展重复导入同 id
/// （视为更新）；纯中文名无域名时可读段为 `ext`，靠哈希区分。
String generateExtensionId({
  required String name,
  String? homepage,
  String? baseUrl,
}) {
  String slug(String s) => s
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
      .replaceAll(RegExp(r'^-+|-+$'), '');
  var host = '';
  for (final u in [homepage, baseUrl]) {
    if (u == null || u.trim().isEmpty) continue;
    host = Uri.tryParse(u.trim())?.host ?? '';
    if (host.isNotEmpty) break;
  }
  final readable = slug(host).isNotEmpty ? slug(host) : slug(name);
  var hash = 0x811c9dc5;
  for (final unit in '$name|$host'.codeUnits) {
    hash ^= unit;
    hash = (hash * 0x01000193) & 0xffffffff;
  }
  final tail = hash.toRadixString(16).padLeft(8, '0');
  return readable.isEmpty ? 'ext.$tail' : 'ext.$readable.$tail';
}

/// 作者注释归一化：字符串原样（去首尾空白），字符串数组按行拼接；
/// 空白/其它类型视为未填写返回 null，终端不显示注释板块。
String? _noteText(Object? v) {
  final text = switch (v) {
    String s => s.trim(),
    List l => [for (final e in l) '$e'].join('\n').trim(),
    _ => '',
  };
  return text.isEmpty ? null : text;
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

  /// 筛选组原始声明，面板渲染见 ExtensionPanelField。
  final List<Map<String, dynamic>> filters;

  List<ExtensionPanelField> get filterFields =>
      ExtensionPanelField.parseList(filters);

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
  /// 「发现」只是外层分组名时不拼进路径（只显扩展声明的子分类）；
  /// 扩展自己把「发现」声明成叶子分类则原样保留。
  List<({ExtensionCategory category, String path})> get leaves {
    if (children.isEmpty) return [(category: this, path: title)];
    final unwrap = title.trim() == '发现' || id == 'discover' || id == 'explore';
    return [
      for (final c in children)
        for (final leaf in c.leaves)
          (
            category: leaf.category,
            path: unwrap ? leaf.path : '$title · ${leaf.path}',
          ),
    ];
  }

  Map<String, dynamic> get defaultFilters =>
      ExtensionPanelField.defaultValues(filterFields);
}

/// 声明式面板字段（筛选与登录共用）。
/// type: select（单选 chips）| dropdown（下拉单选，标签+值+箭头）|
/// multi（多选）| switch | text | password | number | email | tel |
/// textarea | captcha（动态验证码，仅登录）| button（按钮，row/weight
/// 网格，点击 emit button.tap 带当前字段值；声明 categoryId 则进该
/// 分类列表）| label | divider（分隔标题行）。
/// options: [{id|value, title|label}] 或字符串数组。
/// default/value 为默认值；dependsOn 声明依赖的字段 id（联动提示，
/// 选项刷新由 getFilters/filter.change 动态返回）。
/// 行/权重：没写 row/weight 的字段默认两个一行等宽，最后落单
/// 占满一行；写了 row 的同 row 一行、按 weight 分宽（缺省 1）。
/// 选项同理：option 没写 row/weight 默认两个一行等宽、落单占满，
/// 写了 option.row/option.weight 按声明。
class ExtensionPanelField {
  const ExtensionPanelField({
    required this.id,
    required this.title,
    required this.type,
    this.options = const [],
    this.defaultValue,
    this.required = false,
    this.placeholder,
    this.dependsOn,
    this.weight = 1,
    this.row,
    this.raw = const {},
  });
  final String id;
  final String title;
  final String type;
  final List<
    ({String value, String label, double weight, String? row, bool hasWeight})
  >
  options;
  final dynamic defaultValue;
  final bool required;
  final String? placeholder;
  final String? dependsOn;

  /// 行内宽度权重（缺省 1 等分），与同 row 字段按比例分配。
  final double weight;

  /// 行标识：相同 row 的字段排同一行；null 且未写 weight 时
  /// 与相邻同类字段默认两个一行等宽。
  final String? row;

  /// 是否显式声明了 weight（区分缺省 1 与写了 weight:1）。
  bool get hasDeclaredWeight => raw.containsKey('weight');
  final Map<String, dynamic> raw;

  int get flex => (weight * 100).round().clamp(1, 100000);

  bool get isMulti => type == 'multi' || raw['multiple'] == true;
  bool get isSwitch => type == 'switch' || type == 'checkbox' || type == 'bool';
  bool get isDropdown => type == 'dropdown';
  bool get isSelect => type == 'select' || isMulti;
  bool get isButton => type == 'button';
  bool get isLabel => type == 'label' || type == 'divider';

  /// 无值字段（按钮/分隔行不进 values/filters 对象）。
  bool get isValueless => isButton || isLabel;

  /// button 声明的跳转分类（点击进该分类列表，不 emit）。
  String? get categoryId => (raw['categoryId'] ?? raw['category'])?.toString();

  /// button 自定义事件名（缺省 button.tap）。
  String get event => raw['event']?.toString() ?? 'button.tap';

  static ExtensionPanelField? tryFromJson(Object? raw, [int index = 0]) {
    if (raw is! Map) return null;
    final json = raw.cast<String, dynamic>();
    final id = '${json['id'] ?? json['name'] ?? json['key'] ?? ''}';
    if (id.isEmpty) return null;
    var type = '${json['type'] ?? 'text'}'.toLowerCase();
    if (type == 'multiple' || type == 'multiselect') type = 'multi';
    if (type == 'checkbox' || type == 'bool') type = 'switch';
    return ExtensionPanelField(
      id: id,
      title: '${json['title'] ?? json['label'] ?? json['name'] ?? id}',
      type: type,
      options: [
        for (final o in (json['options'] as List? ?? const []))
          if (o is Map)
            (
              value:
                  '${o['value'] ?? o['id'] ?? o['label'] ?? o['title'] ?? ''}',
              label:
                  '${o['label'] ?? o['title'] ?? o['value'] ?? o['id'] ?? ''}',
              weight: (o['weight'] as num?)?.toDouble() ?? 1,
              row: o['row']?.toString(),
              hasWeight: o.containsKey('weight'),
            )
          else
            (
              value: '$o',
              label: '$o',
              weight: 1.0,
              row: null,
              hasWeight: false,
            ),
      ],
      defaultValue: json.containsKey('default')
          ? json['default']
          : json['value'],
      required: json['required'] == true,
      placeholder: (json['placeholder'] ?? json['hint'])?.toString(),
      dependsOn: json['dependsOn']?.toString(),
      weight: (json['weight'] as num?)?.toDouble() ?? 1,
      row: json['row']?.toString(),
      raw: json,
    );
  }

  static List<ExtensionPanelField> parseList(Object? raw) {
    final list = raw is Map
        ? (raw['filters'] ?? raw['fields'] ?? raw['home'])
        : raw;
    return [
      for (var i = 0; i < (list as List? ?? const []).length; i++)
        if (tryFromJson((list as List)[i], i) case final f?) f,
    ];
  }

  /// 字段默认值：显式 default 优先；select 无 default 取首项
  /// （兼容旧声明只给 options 的写法）；multi 取 []，switch 取 false。
  dynamic get initialValue {
    final d = defaultValue;
    if (isMulti) {
      if (d is List) return [for (final e in d) '$e'];
      if (d != null && '$d'.isNotEmpty) return ['$d'];
      return <String>[];
    }
    if (isSwitch) return d == true;
    if (isValueless) return null;
    if (type == 'select' || isDropdown) {
      if (d != null && options.any((o) => o.value == '$d')) return '$d';
      return options.isEmpty ? null : options.first.value;
    }
    return d?.toString() ?? '';
  }

  /// 按行分组：写了 row 的相同 row（相邻声明顺序）排同一行、
  /// 按 weight 分宽；没写 row/weight 的相邻字段默认两个一行
  /// 等宽，最后落单的一个占满一行（行内只有一个 Expanded）。
  /// 只写 weight 没写 row 的独占一行。
  static List<List<ExtensionPanelField>> rows(
    List<ExtensionPanelField> fields,
  ) {
    final out = <List<ExtensionPanelField>>[];
    for (final f in fields) {
      final last = out.isEmpty ? null : out.last;
      if (f.row != null && last != null && last.first.row == f.row) {
        last.add(f);
      } else if (f.row == null &&
          !f.hasDeclaredWeight &&
          last != null &&
          last.length == 1 &&
          last.first.row == null &&
          !last.first.hasDeclaredWeight) {
        last.add(f);
      } else {
        out.add([f]);
      }
    }
    return out;
  }

  static Map<String, dynamic> defaultValues(List<ExtensionPanelField> fields) =>
      {
        for (final f in fields)
          if (!f.isValueless) f.id: f.initialValue,
      };

  /// 把已有值对齐到新字段表：保留仍合法的选择，失效的回默认值
  /// （动态选项联动刷新后不丢用户已选、也不留不存在的选项）。
  static Map<String, dynamic> reconcile(
    List<ExtensionPanelField> fields,
    Map<String, dynamic> values,
  ) {
    final out = <String, dynamic>{};
    for (final f in fields) {
      if (f.isValueless) continue;
      final v = values[f.id];
      if (f.isMulti) {
        final valid = f.options.map((o) => o.value).toSet();
        out[f.id] = v is List
            ? [
                for (final e in v)
                  if (valid.contains('$e')) '$e',
              ]
            : f.initialValue;
      } else if (f.type == 'select' || f.isDropdown) {
        out[f.id] = f.options.any((o) => o.value == '$v')
            ? '$v'
            : f.initialValue;
      } else if (f.isSwitch) {
        out[f.id] = v is bool ? v : f.initialValue;
      } else {
        out[f.id] = v?.toString() ?? f.initialValue;
      }
    }
    return out;
  }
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
    this.tags = const [],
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

  /// 分类/标签（扩展 tags/tag/category/categories 归一化；详情页
  /// 居中胶囊显示，空则不显示不占位）。
  final List<String> tags;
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
    List<String> parseTags(Object? v) {
      if (v is List) {
        return [
          for (final e in v)
            if ('$e'.trim().isNotEmpty) '$e'.trim(),
        ];
      }
      if (v is String && v.trim().isNotEmpty) {
        return [
          for (final e in v.split(RegExp(r'[,，、·/]')))
            if (e.trim().isNotEmpty) e.trim(),
        ];
      }
      return const [];
    }

    final tags = <String>{
      ...parseTags(json['tags']),
      ...parseTags(json['tag']),
      ...parseTags(json['categories']),
      ...parseTags(json['category']),
    }.toList();
    return ExtensionItem(
      id: '$id',
      title: '$title',
      author: json['author'] as String?,
      cover: json['cover'] as String?,
      intro: json['intro'] as String?,
      kind: kind is List ? kind.join(' · ') : kind as String?,
      tags: tags,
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
    tags: other.tags.isNotEmpty ? other.tags : tags,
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
    if (tags.isNotEmpty) 'tags': tags,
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
    this.duration,
    this.extra = const {},
  });
  final String id;
  final String title;
  final bool isVolume;
  final bool isVip;
  final String? updateTime;

  /// 音频章节时长（秒），目录显示用；extra.duration 亦可。
  final double? duration;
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
      duration:
          (json['duration'] as num?)?.toDouble() ??
          ((json['extra'] as Map?)?['duration'] as num?)?.toDouble(),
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
    if (duration != null) 'duration': duration,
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

/// 漫画一页图片：url + 可选请求头（Referer/UA/Cookie 等，
/// 软件经扩展 fetch 拉取，自动带本源 Cookie 与默认 UA，
/// headers 显式值优先）。
class ComicImage {
  const ComicImage({required this.url, this.headers = const {}});
  final String url;
  final Map<String, String> headers;

  Map<String, dynamic> toJson() => {
    'url': url,
    if (headers.isNotEmpty) 'headers': headers,
  };

  static ComicImage? tryFromJson(Object? raw, {Uri? base}) {
    String? url;
    var headers = const <String, String>{};
    if (raw is String) {
      url = raw.trim();
    } else if (raw is Map) {
      final json = raw.cast<String, dynamic>();
      url = (json['url'] ?? json['src'] ?? json['image'] ?? json['img'])
          ?.toString()
          .trim();
      final h = json['headers'];
      if (h is Map) {
        headers = {
          for (final e in h.entries)
            if (e.value != null) '${e.key}': '${e.value}',
        };
      }
      // 顶层 referer/userAgent 简写并入 headers。
      final referer = json['referer'] ?? json['referrer'];
      if (referer != null &&
          !headers.keys.any((k) => k.toLowerCase() == 'referer')) {
        headers = {...headers, 'Referer': '$referer'};
      }
      final ua = json['userAgent'] ?? json['ua'];
      if (ua != null &&
          !headers.keys.any((k) => k.toLowerCase() == 'user-agent')) {
        headers = {...headers, 'User-Agent': '$ua'};
      }
    }
    if (url == null || url.isEmpty) return null;
    if (base != null &&
        !url.startsWith('http://') &&
        !url.startsWith('https://') &&
        !url.startsWith('data:')) {
      url = base.resolve(url).toString();
    }
    return ComicImage(url: url, headers: headers);
  }
}

/// comic getContent 契约归一化：接受
/// `{images:[...]}` / `{pages:[...]}` / 直接数组，
/// 元素为字符串 URL 或 `{url|src|image, headers?, referer?}`。
/// 兼容扩展误返回 String：JSON 字符串（数组/对象/单 URL）、
/// 单图片 URL、HTML 中 `<img src>`、换行/逗号分隔 URL 列表。
/// 相对 URL 按 [base]（config.homepage/baseUrl）补全。
/// 无法识别返回 null（调用方明确报错，不静默）。
List<ComicImage>? parseComicImages(Object? value, {Uri? base}) =>
    _parseComicImages(value, base: base, depth: 0);

List<ComicImage>? _parseComicImages(
  Object? value, {
  Uri? base,
  required int depth,
}) {
  if (depth > 3) return null;
  if (value is String) return _parseComicImageString(value, base, depth);
  Object? list = value;
  if (value is Map) {
    list =
        value['images'] ??
        value['pages'] ??
        value['list'] ??
        value['content'] ??
        value['html'] ??
        value['text'] ??
        value['data'];
    // {url: "..."} 单图对象。
    if (list == null) {
      final single = ComicImage.tryFromJson(value, base: base);
      return single == null ? null : [single];
    }
    if (list is String) return _parseComicImageString(list, base, depth + 1);
    if (list is Map)
      return _parseComicImages(list, base: base, depth: depth + 1);
  }
  if (list is! List) return null;
  final images = <ComicImage>[];
  for (final raw in list) {
    if (raw is String && raw.contains('<')) {
      // 数组元素本身是 HTML 片段时展开其中图片。
      final parsed = _parseComicImageString(raw, base, depth + 1);
      if (parsed != null) {
        images.addAll(parsed);
        continue;
      }
    }
    final image = ComicImage.tryFromJson(raw, base: base);
    if (image != null) images.add(image);
  }
  return images;
}

List<ComicImage>? _parseComicImageString(String raw, Uri? base, int depth) {
  final text = raw.trim();
  if (text.isEmpty) return null;

  // 1) JSON 字符串：'["a.jpg"]' / '{"images":[...]}' / '"a.jpg"'。
  if (text.startsWith('[') || text.startsWith('{') || text.startsWith('"')) {
    try {
      final decoded = jsonDecode(text);
      final parsed = _parseComicImages(decoded, base: base, depth: depth + 1);
      if (parsed != null && parsed.isNotEmpty) return parsed;
    } catch (_) {
      // 不是合法 JSON，继续按其它形态尝试。
    }
  }

  // 2) HTML：提取 <img> 的 src / data-src 等懒加载属性。
  if (text.contains('<')) {
    final fromHtml = _extractHtmlImages(text, base);
    if (fromHtml.isNotEmpty) return fromHtml;
  }

  // 3) Markdown 图片 ![alt](url)。
  final markdown = RegExp(r'!\[[^\]]*\]\(\s*([^)\s]+)[^)]*\)')
      .allMatches(text)
      .map((m) => m.group(1)!)
      .where(_looksLikeImageUrl)
      .toList();
  if (markdown.isNotEmpty) {
    return [
      for (final url in markdown)
        if (ComicImage.tryFromJson(url, base: base) case final image?) image,
    ];
  }

  // 4) 换行/逗号/分号分隔的 URL 列表（每项都须像 URL，
  // 避免把普通正文误判成图片；单 URL 自带逗号时不拆）。
  final tokens = text
      .split(RegExp(r'[\r\n,，;；]+'))
      .map((t) => t.trim().replaceAll(RegExp(r'''^["'\[]+|["'\]]+$'''), ''))
      .where((t) => t.isNotEmpty)
      .toList();
  if (tokens.length > 1 && tokens.every(_looksLikeImageUrl)) {
    return [
      for (final url in tokens)
        if (ComicImage.tryFromJson(url, base: base) case final image?) image,
    ];
  }

  // 5) 单图片 URL（绝对/协议相对/data:/相对路径）。
  if (_looksLikeImageUrl(text)) {
    final image = ComicImage.tryFromJson(text, base: base);
    if (image != null) return [image];
  }
  return null;
}

bool _looksLikeImageUrl(String text) {
  if (text.isEmpty || RegExp(r'[\s<>"]').hasMatch(text)) return false;
  final lower = text.toLowerCase();
  if (lower.startsWith('http://') ||
      lower.startsWith('https://') ||
      lower.startsWith('//') ||
      lower.startsWith('data:image/')) {
    return true;
  }
  // 相对路径：带目录分隔，或以图片扩展名结尾（可带 query）。
  if (text.startsWith('/') || text.startsWith('./') || text.startsWith('../')) {
    return true;
  }
  if (text.contains('/')) return true;
  return RegExp(
    r'\.(?:jpe?g|png|gif|webp|avif|bmp|svg)(?:[?#].*)?$',
    caseSensitive: false,
  ).hasMatch(text);
}

List<ComicImage> _extractHtmlImages(String html, Uri? base) {
  final images = <ComicImage>[];
  final seen = <String>{};
  for (final tag in RegExp(
    r'<img\b[^>]*>',
    caseSensitive: false,
  ).allMatches(html)) {
    final attrs = <String, String>{};
    for (final attr in RegExp(
      r'''([\w-]+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))''',
    ).allMatches(tag.group(0)!)) {
      attrs[attr.group(1)!.toLowerCase()] =
          attr.group(2) ?? attr.group(3) ?? attr.group(4) ?? '';
    }
    // 懒加载属性优先于占位 src。
    var url =
        attrs['data-src'] ??
        attrs['data-original'] ??
        attrs['data-lazy-src'] ??
        attrs['data-url'] ??
        attrs['src'] ??
        '';
    if (url.isEmpty && attrs['srcset'] != null) {
      url = attrs['srcset']!
          .split(',')
          .first
          .trim()
          .split(RegExp(r'\s+'))
          .first;
    }
    url = _decodeHtmlEntities(url.trim());
    if (url.isEmpty ||
        url.toLowerCase().startsWith('javascript:') ||
        !_looksLikeImageUrl(url)) {
      continue;
    }
    final image = ComicImage.tryFromJson(url, base: base);
    if (image != null && seen.add(image.url)) images.add(image);
  }
  return images;
}

String _decodeHtmlEntities(String text) => text
    .replaceAll('&amp;', '&')
    .replaceAll('&#38;', '&')
    .replaceAll('&quot;', '"')
    .replaceAll('&#39;', "'")
    .replaceAll('&apos;', "'")
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>');

/// 音频歌词一行（LRC 解析后）。
class AudioLyricLine {
  const AudioLyricLine({required this.time, required this.text});
  final Duration time;
  final String text;
}

/// audio getContent 归一化结果。自定义解密：扩展可在 JS 内
/// 解密/签名后返回 url+headers，或把解密后的音频字节以
/// dataBase64 返回（软件落临时文件播放）；format 声明
/// mp3/m4a/aac/ogg/opus/flac/wav/m3u8 之一供选解码与后缀。
class AudioContent {
  const AudioContent({
    this.url,
    this.dataBase64,
    this.headers = const {},
    this.duration,
    this.lyrics = const [],
    this.title,
    this.cover,
    this.expiresAt,
    this.format,
    this.webviewUrl,
    this.webviewHtml,
    this.webviewBaseUrl,
    this.subtitleUrl,
  });
  final String? url;

  /// WebView 兜底：扩展只给播放网页时，软件用 WebView 加载
  /// 该页嗅探真实音频地址，再进原生播放器。
  final String? webviewUrl;

  /// 自定义播放器页 HTML 原文（data:text/html 等解码后）：
  /// WebView loadHtmlString 加载执行其解密/播放逻辑后嗅探。
  final String? webviewHtml;

  /// 播放器页相对资源基准（扩展 homepage/baseUrl）。
  final String? webviewBaseUrl;
  bool get needsWebViewSniff =>
      (url == null || url!.isEmpty) &&
      (dataBase64 == null || dataBase64!.isEmpty) &&
      ((webviewUrl != null && webviewUrl!.isNotEmpty) ||
          (webviewHtml != null && webviewHtml!.isNotEmpty));
  final String? dataBase64;
  final Map<String, String> headers;
  final Duration? duration;
  final List<AudioLyricLine> lyrics;
  final String? title;
  final String? cover;
  final int? expiresAt;
  final String? format;
  final String? subtitleUrl;
  bool get isHls =>
      format == 'm3u8' || (url?.toLowerCase().contains('.m3u8') ?? false);

  Map<String, dynamic> toCacheJson() => {
    'url': url,
    'dataBase64': dataBase64,
    'headers': headers,
    'durationMs': duration?.inMilliseconds,
    'lyrics': [
      for (final l in lyrics) {'timeMs': l.time.inMilliseconds, 'text': l.text},
    ],
    'title': title,
    'cover': cover,
    'expiresAt': expiresAt,
    'format': format,
    'webviewUrl': webviewUrl,
    'webviewHtml': webviewHtml,
    'webviewBaseUrl': webviewBaseUrl,
    'subtitleUrl': subtitleUrl,
  };

  static AudioContent? fromCacheJson(Object? value) {
    if (value is! Map) return null;
    final j = value.cast<String, dynamic>();
    final h = j['headers'];
    return AudioContent(
      url: j['url']?.toString(),
      dataBase64: j['dataBase64']?.toString(),
      headers: h is Map
          ? {for (final e in h.entries) '${e.key}': '${e.value}'}
          : const {},
      duration: (j['durationMs'] as num?) == null
          ? null
          : Duration(milliseconds: (j['durationMs'] as num).toInt()),
      lyrics: [
        for (final l in (j['lyrics'] as List? ?? const []))
          if (l is Map)
            AudioLyricLine(
              time: Duration(
                milliseconds: ((l['timeMs'] as num?) ?? 0).toInt(),
              ),
              text: '${l['text'] ?? ''}',
            ),
      ],
      title: j['title']?.toString(),
      cover: j['cover']?.toString(),
      expiresAt: (j['expiresAt'] as num?)?.toInt(),
      format: j['format']?.toString(),
      webviewUrl: j['webviewUrl']?.toString(),
      webviewHtml: j['webviewHtml']?.toString(),
      webviewBaseUrl: j['webviewBaseUrl']?.toString(),
      subtitleUrl: j['subtitleUrl']?.toString(),
    );
  }

  bool get cacheExpired =>
      expiresAt != null && expiresAt! <= DateTime.now().millisecondsSinceEpoch;
}

/// video getContent 归一化结果，与音频同构多画质档位。

/// 一条弹幕：出现时间、文本、颜色（ARGB，缺省白）、模式
/// （scroll 滚动 / top 顶部固定 / bottom 底部固定）。
class DanmakuItem {
  const DanmakuItem({
    required this.time,
    required this.text,
    this.color = 0xFFFFFFFF,
    this.mode = 'scroll',
  });
  final Duration time;
  final String text;
  final int color;
  final String mode;

  Map<String, dynamic> toJson() => {
    'timeMs': time.inMilliseconds,
    'text': text,
    'color': color,
    'mode': mode,
  };

  static DanmakuItem? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final j = raw.cast<String, dynamic>();
    final text = '${j['text'] ?? j['content'] ?? j['message'] ?? ''}'.trim();
    if (text.isEmpty) return null;
    final timeMs = j['timeMs'] ?? j['time_ms'];
    final timeSec = j['time'] ?? j['at'] ?? j['second'] ?? j['seconds'];
    final ms = timeMs is num
        ? timeMs.toInt()
        : timeSec is num
        ? (timeSec * 1000).round()
        : int.tryParse('${timeMs ?? ''}') ??
              ((double.tryParse('${timeSec ?? ''}') ?? 0) * 1000).round();
    var color = 0xFFFFFFFF;
    final c = j['color'] ?? j['colour'];
    if (c is num) {
      color = 0xFF000000 | (c.toInt() & 0xFFFFFF);
    } else if (c is String && c.isNotEmpty) {
      final hex = c.replaceFirst('#', '');
      final v = int.tryParse(hex, radix: 16);
      if (v != null) color = hex.length <= 6 ? 0xFF000000 | v : v;
    }
    final modeRaw = '${j['mode'] ?? j['type'] ?? 'scroll'}'.toLowerCase();
    final mode = switch (modeRaw) {
      'top' || '5' => 'top',
      'bottom' || '4' => 'bottom',
      _ => 'scroll',
    };
    return DanmakuItem(
      time: Duration(milliseconds: ms < 0 ? 0 : ms),
      text: text,
      color: color,
      mode: mode,
    );
  }
}

/// 弹幕解析：数组 / {danmaku:[...]} / JSON 字符串 / B站 XML
/// （<d p="秒,模式,字号,颜色,...">文本</d>）。按时间排序，
/// 上限 20000 条防恶意大包拖垮渲染。
List<DanmakuItem> parseDanmaku(Object? value) {
  final items = <DanmakuItem>[];
  void addAll(Iterable<Object?> list) {
    for (final e in list) {
      final item = DanmakuItem.tryFromJson(e);
      if (item != null) items.add(item);
      if (items.length >= 20000) return;
    }
  }

  if (value is List) {
    addAll(value);
  } else if (value is Map) {
    final inner =
        value['danmaku'] ??
        value['danmakus'] ??
        value['comments'] ??
        value['data'];
    if (inner is List) addAll(inner);
  } else if (value is String) {
    final text = value.trim();
    if (text.startsWith('[') || text.startsWith('{')) {
      try {
        return parseDanmaku(jsonDecode(text));
      } catch (_) {
        return const [];
      }
    }
    // B站 XML 弹幕。
    final re = RegExp(r'<d\s+p="([^"]*)"[^>]*>([^<]*)</d>');
    for (final m in re.allMatches(text)) {
      final parts = m.group(1)!.split(',');
      final sec = double.tryParse(parts.isEmpty ? '' : parts[0]) ?? 0;
      final modeNum = parts.length > 1 ? parts[1].trim() : '1';
      final colorNum = parts.length > 3 ? int.tryParse(parts[3].trim()) : null;
      final content = m
          .group(2)!
          .replaceAll('&lt;', '<')
          .replaceAll('&gt;', '>')
          .replaceAll('&amp;', '&')
          .trim();
      if (content.isEmpty) continue;
      items.add(
        DanmakuItem(
          time: Duration(milliseconds: (sec * 1000).round()),
          text: content,
          color: colorNum == null
              ? 0xFFFFFFFF
              : 0xFF000000 | (colorNum & 0xFFFFFF),
          mode: modeNum == '5'
              ? 'top'
              : modeNum == '4'
              ? 'bottom'
              : 'scroll',
        ),
      );
      if (items.length >= 20000) break;
    }
  }
  items.sort((a, b) => a.time.compareTo(b.time));
  return items;
}

class VideoContent {
  const VideoContent({
    this.url,
    this.headers = const {},
    this.duration,
    this.lyrics = const [],
    this.title,
    this.cover,
    this.expiresAt,
    this.format,
    this.webviewUrl,
    this.webviewHtml,
    this.webviewBaseUrl,
    this.subtitleUrl,
    this.qualities = const [],
    this.width,
    this.height,
    this.dataBase64,
    this.danmaku = const [],
    this.danmakuUrl,
    this.decryptScheme,
    this.decryptKey,
    this.decryptKid,
    this.fallbackHtml,
  });
  final String? url;
  final Map<String, String> headers;
  final Duration? duration;
  final List<AudioLyricLine> lyrics;
  final String? title;
  final String? cover;
  final int? expiresAt;
  final String? format;
  final String? webviewUrl;

  /// 自定义播放器页 HTML 原文（同音频）：loadHtmlString 后嗅探。
  final String? webviewHtml;
  final String? webviewBaseUrl;
  final String? subtitleUrl;
  final List<
    ({
      String label,
      String url,
      String? decryptScheme,
      String? decryptKey,
      String? decryptKid,
    })
  >
  qualities;

  /// 扩展可声明的视频宽高（像素），用于自动横竖屏；
  /// 未声明时以原生播放器实际视频尺寸为准。
  final int? width;
  final int? height;

  /// 自定义解密（同音频）：JS 解密/签名后给 url+headers，
  /// 或把解密字节以 dataBase64 返回，软件落临时文件播放。
  final String? dataBase64;

  /// 弹幕：getContent 直接给的列表，或弹幕文件地址（软件拉取
  /// 解析）；也可由扩展可选 getDanmaku(chapter,item) 提供。
  final List<DanmakuItem> danmaku;
  final String? danmakuUrl;

  /// CENC 加密流原生解密：扩展给 url + decrypt
  /// {scheme:'cenc', key:32位hex或16字节base64, kid?}，
  /// 软件本地代理边下边解密进原生播放器，不整集下载、
  /// 不走可见 WebView。cbcs 等不支持方案明确报错。
  final String? decryptScheme;
  final String? decryptKey;
  final String? decryptKid;

  /// 原生播放失败时的自定义播放器页兜底（可选）：
  /// getContent 同时给 url+decrypt 与 fallbackHtml/html 时，
  /// 先原生解密播，失败才切可见 WebView 用扩展播放器。
  final String? fallbackHtml;
  bool get hasDecrypt => decryptKey != null && decryptKey!.isNotEmpty;
  bool get needsWebViewSniff =>
      (url == null || url!.isEmpty) &&
      (dataBase64 == null || dataBase64!.isEmpty) &&
      ((webviewUrl != null && webviewUrl!.isNotEmpty) ||
          (webviewHtml != null && webviewHtml!.isNotEmpty));
  bool get cacheExpired =>
      expiresAt != null && expiresAt! <= DateTime.now().millisecondsSinceEpoch;
  Map<String, dynamic> toCacheJson() => {
    'url': url,
    'headers': headers,
    'durationMs': duration?.inMilliseconds,
    'lyrics': [
      for (final l in lyrics) {'timeMs': l.time.inMilliseconds, 'text': l.text},
    ],
    'title': title,
    'cover': cover,
    'expiresAt': expiresAt,
    'format': format,
    'webviewUrl': webviewUrl,
    'webviewHtml': webviewHtml,
    'webviewBaseUrl': webviewBaseUrl,
    'subtitleUrl': subtitleUrl,
    'qualities': [
      for (final q in qualities)
        {
          'label': q.label,
          'url': q.url,
          'decryptScheme': q.decryptScheme,
          'decryptKey': q.decryptKey,
          'decryptKid': q.decryptKid,
        },
    ],
    'decryptScheme': decryptScheme,
    'decryptKey': decryptKey,
    'decryptKid': decryptKid,
    'fallbackHtml': fallbackHtml,
    'width': width,
    'height': height,
    'dataBase64': dataBase64,
    'danmaku': [for (final d in danmaku) d.toJson()],
    'danmakuUrl': danmakuUrl,
  };
  static VideoContent? fromCacheJson(Object? value) {
    if (value is! Map) return null;
    final j = value.cast<String, dynamic>();
    final h = j['headers'];
    return VideoContent(
      url: j['url']?.toString(),
      headers: h is Map
          ? {for (final e in h.entries) '${e.key}': '${e.value}'}
          : const {},
      duration: (j['durationMs'] as num?) == null
          ? null
          : Duration(milliseconds: (j['durationMs'] as num).toInt()),
      lyrics: [
        for (final l in (j['lyrics'] as List? ?? const []))
          if (l is Map)
            AudioLyricLine(
              time: Duration(
                milliseconds: ((l['timeMs'] as num?) ?? 0).toInt(),
              ),
              text: '${l['text'] ?? ''}',
            ),
      ],
      title: j['title']?.toString(),
      cover: j['cover']?.toString(),
      expiresAt: (j['expiresAt'] as num?)?.toInt(),
      format: j['format']?.toString(),
      webviewUrl: j['webviewUrl']?.toString(),
      webviewHtml: j['webviewHtml']?.toString(),
      webviewBaseUrl: j['webviewBaseUrl']?.toString(),
      subtitleUrl: j['subtitleUrl']?.toString(),
      qualities: [
        for (final q in (j['qualities'] as List? ?? const []))
          if (q is Map)
            (
              label: '${q['label'] ?? ''}',
              url: '${q['url'] ?? ''}',
              decryptScheme: q['decryptScheme']?.toString(),
              decryptKey: q['decryptKey']?.toString(),
              decryptKid: q['decryptKid']?.toString(),
            ),
      ],
      decryptScheme: j['decryptScheme']?.toString(),
      decryptKey: j['decryptKey']?.toString(),
      decryptKid: j['decryptKid']?.toString(),
      fallbackHtml: j['fallbackHtml']?.toString(),
      width: (j['width'] as num?)?.toInt(),
      height: (j['height'] as num?)?.toInt(),
      dataBase64: j['dataBase64']?.toString(),
      danmaku: parseDanmaku(j['danmaku']),
      danmakuUrl: j['danmakuUrl']?.toString(),
    );
  }
}

/// 系统 VideoView/MediaPlayer 可播格式。
const nativeVideoFormats = {
  'mp4',
  'm4v',
  'webm',
  'mkv',
  'mov',
  'm3u8',
  'ts',
  '3gp',
};

/// 系统解码不支持的格式：识别后明确报错，不引入大体积解码库。
const unsupportedVideoFormats = {
  'avi',
  'flv',
  'rmvb',
  'rm',
  'wmv',
  'asf',
  'mpeg',
  'mpg',
  'vob',
  'f4v',
  'divx',
  'ogv',
};

const videoFormats = {...nativeVideoFormats, ...unsupportedVideoFormats};

bool videoIsUnsupported(String? format) =>
    format != null && unsupportedVideoFormats.contains(format.toLowerCase());

String? videoFormatOf(String? url, [String? declared]) {
  final d = declared?.toLowerCase().replaceFirst('.', '');
  if (d != null && videoFormats.contains(d)) return d;
  if (url == null) return null;
  final m = RegExp(
    r'\.(mp4|webm|mkv|mov|m3u8|ts|3gp|avi|flv|rmvb|rm|wmv|asf|mpeg|mpg|m4v|vob|f4v|divx|ogv)(?:[?#]|$)',
    caseSensitive: false,
  ).firstMatch(url);
  return m?.group(1)?.toLowerCase();
}

String? pickSniffedVideoUrl(Iterable<String> candidates) {
  final urls = <String>[];
  for (final raw in candidates) {
    final u = raw.trim();
    if ((u.startsWith('http://') || u.startsWith('https://')) &&
        !urls.contains(u)) {
      urls.add(u);
    }
  }
  for (final u in urls) {
    final f = videoFormatOf(u);
    if (f != null && f != 'm3u8' && f != 'ts' && !videoIsUnsupported(f)) {
      return u;
    }
  }
  for (final u in urls) {
    if (videoFormatOf(u) == 'm3u8') return u;
  }
  // ts 多为 HLS 分片，最后才选，避免误切到单个分片。
  for (final u in urls) {
    if (videoFormatOf(u) == 'ts') return u;
  }
  return null;
}

const audioFormats = {
  'mp3',
  'm4a',
  'aac',
  'ogg',
  'opus',
  'flac',
  'wav',
  'm3u8',
};

String? audioFormatOf(String? url, [String? declared]) {
  final d = declared?.toLowerCase().replaceFirst('.', '');
  if (d != null && audioFormats.contains(d)) return d;
  if (url == null) return null;
  final m = RegExp(
    r'\.(mp3|m4a|aac|ogg|opus|flac|wav|m3u8)(?:[?#]|$)',
    caseSensitive: false,
  ).firstMatch(url);
  return m?.group(1)?.toLowerCase();
}

/// 是否像网页播放页（非直链音频）：.html/.htm/.php 等页面后缀。
bool isAudioWebPageUrl(String? url) {
  if (url == null) return false;
  return RegExp(
    r'\.(html?|php|aspx?|jsp)(?:[?#]|$)',
    caseSensitive: false,
  ).hasMatch(url.trim());
}

/// 自定义播放器页解码：扩展把整个播放器 HTML 以
/// data:text/html（百分号编码/base64/原文）、百分号编码
/// HTML（%3C...）或原始 HTML 返回时，解码出 HTML 原文，
/// 软件用 WebView loadHtmlString 加载后嗅探真实地址。
/// 不是播放器页返回 null。
String? decodeCustomPlayerHtml(String? value) {
  if (value == null) return null;
  final text = value.trim();
  if (text.isEmpty) return null;
  if (text.startsWith('<')) return text;
  final lower = text.toLowerCase();
  if (lower.startsWith('data:')) {
    final comma = text.indexOf(',');
    if (comma < 0) return null;
    final meta = lower.substring(5, comma);
    if (!meta.contains('text/html') && meta.isNotEmpty) return null;
    final payload = text.substring(comma + 1);
    try {
      final html = meta.contains('base64')
          ? utf8.decode(base64Decode(payload.trim()), allowMalformed: true)
          : Uri.decodeComponent(payload);
      return html.trim().startsWith('<') ? html : null;
    } catch (_) {
      return null;
    }
  }
  if (lower.startsWith('%3c')) {
    try {
      final html = Uri.decodeComponent(text);
      return html.trim().startsWith('<') ? html : null;
    } catch (_) {
      return null;
    }
  }
  return null;
}

/// WebView 嗅探候选里挑真实音频地址：优先已知音频格式，
/// 其次 m3u8，再次带 audio/media 路径段的 http 地址。
String? pickSniffedAudioUrl(Iterable<String> candidates) {
  final urls = <String>[];
  for (final raw in candidates) {
    final u = raw.trim();
    if ((u.startsWith('http://') || u.startsWith('https://')) &&
        !urls.contains(u)) {
      urls.add(u);
    }
  }
  for (final u in urls) {
    final f = audioFormatOf(u);
    if (f != null && f != 'm3u8') return u;
  }
  for (final u in urls) {
    if (audioFormatOf(u) == 'm3u8') return u;
  }
  for (final u in urls) {
    if (RegExp(
          r'/(audio|media|stream|play)/',
          caseSensitive: false,
        ).hasMatch(u) &&
        !isAudioWebPageUrl(u)) {
      return u;
    }
  }
  return null;
}

List<AudioLyricLine> parseLrc(String text) {
  final lines = <AudioLyricLine>[];
  final tag = RegExp(r'\[(\d+):(\d+(?:\.\d+)?)\]');
  for (final raw in text.split('\n')) {
    final matches = tag.allMatches(raw).toList();
    if (matches.isEmpty) continue;
    final content = raw.replaceAll(tag, '').trim();
    if (content.isEmpty) continue;
    for (final m in matches) {
      final sec = int.parse(m.group(1)!) * 60 + double.parse(m.group(2)!);
      lines.add(
        AudioLyricLine(
          time: Duration(milliseconds: (sec * 1000).round()),
          text: content,
        ),
      );
    }
  }
  lines.sort((a, b) => a.time.compareTo(b.time));
  return lines;
}

/// 字幕/歌词统一解析：LRC / SRT / WebVTT / [{time,text}] /
/// {subtitles|lyrics|data|url...} 对象 / JSON 字符串。
/// 纯文本无时间戳时按行顺序每行 4 秒排布，保证能显示。
List<AudioLyricLine> parseSubtitleLines(Object? value) {
  if (value is Map) {
    for (final k in [
      'subtitles',
      'subtitle',
      'lyrics',
      'lyric',
      'lrc',
      'srt',
      'vtt',
      'data',
      'lines',
      'items',
      'result',
      'content',
      'text',
    ]) {
      final inner = value[k];
      if (inner != null) {
        final lines = parseSubtitleLines(inner);
        if (lines.isNotEmpty) return lines;
      }
    }
    return const [];
  }
  if (value is List) {
    final out = <AudioLyricLine>[];
    for (var i = 0; i < value.length; i++) {
      final raw = value[i];
      if (raw is String && raw.trim().isNotEmpty) {
        out.add(
          AudioLyricLine(
            time: Duration(seconds: i * 4),
            text: raw.trim(),
          ),
        );
      } else if (raw is Map) {
        final text =
            raw['text'] ??
            raw['content'] ??
            raw['line'] ??
            raw['value'] ??
            raw['subtitle'];
        if (text == null || '$text'.trim().isEmpty) continue;
        var sec =
            ((raw['time'] ??
                        raw['start'] ??
                        raw['startTime'] ??
                        raw['begin'] ??
                        raw['from'] ??
                        raw['timestamp'])
                    as num?)
                ?.toDouble();
        final ms = (raw['timeMs'] ?? raw['startMs'] ?? raw['beginMs']) as num?;
        if (sec == null && ms != null) sec = ms.toDouble() / 1000;
        // 毫秒级时间戳误当秒：> 6 小时视为毫秒。
        if (sec != null && sec > 21600) sec = sec / 1000;
        out.add(
          AudioLyricLine(
            time: Duration(milliseconds: ((sec ?? i * 4) * 1000).round()),
            text: '$text'.trim(),
          ),
        );
      }
    }
    out.sort((a, b) => a.time.compareTo(b.time));
    return out;
  }
  if (value is! String) return const [];
  final text = value.trim();
  if (text.isEmpty) return const [];
  if (text.startsWith('{') || text.startsWith('[')) {
    try {
      final lines = parseSubtitleLines(jsonDecode(text));
      if (lines.isNotEmpty) return lines;
    } catch (_) {}
  }
  // 字幕文件地址本身不是字幕文本，交给调用方下载。
  if (RegExp(r'^https?://\S+$').hasMatch(text)) return const [];
  final lrc = parseLrc(text);
  if (lrc.isNotEmpty) return lrc;
  final lines = <AudioLyricLine>[];
  final timeRe = RegExp(
    r'(?:(\d+):)?(\d{1,2}):(\d{2})[,.](\d{1,3})\s*-->\s*(?:(\d+):)?(\d{1,2}):(\d{2})[,.](\d{1,3})',
  );
  final blocks = text.replaceAll('\r\n', '\n').split(RegExp(r'\n\s*\n'));
  for (final block in blocks) {
    final m = timeRe.firstMatch(block);
    if (m == null) continue;
    final ms =
        ((int.parse(m.group(1) ?? '0') * 3600 +
                int.parse(m.group(2)!) * 60 +
                int.parse(m.group(3)!)) *
            1000) +
        int.parse(m.group(4)!.padRight(3, '0'));
    final t = block
        .substring(m.end)
        .split('\n')
        .map((e) => e.replaceAll(RegExp(r'<[^>]+>'), '').trim())
        .where((e) => e.isNotEmpty && e != 'WEBVTT')
        .join(' ');
    if (t.isNotEmpty)
      lines.add(
        AudioLyricLine(
          time: Duration(milliseconds: ms),
          text: t,
        ),
      );
  }
  if (lines.isNotEmpty) {
    lines.sort((a, b) => a.time.compareTo(b.time));
    return lines;
  }
  // 纯文本逐行字幕：按行排布显示，不再报暂无。
  final plain = text
      .split('\n')
      .map((e) => e.trim())
      .where(
        (e) => e.isNotEmpty && e != 'WEBVTT' && !RegExp(r'^\d+$').hasMatch(e),
      )
      .toList();
  return [
    for (var i = 0; i < plain.length; i++)
      AudioLyricLine(
        time: Duration(seconds: i * 4),
        text: plain[i],
      ),
  ];
}

/// 从字幕返回值里提取字幕文件地址（字符串 URL 或对象 url 字段）。
String? subtitleUrlOf(Object? value) {
  if (value is String) {
    final t = value.trim();
    return RegExp(r'^https?://\S+$').hasMatch(t) ? t : null;
  }
  if (value is Map) {
    for (final k in [
      'subtitleUrl',
      'subtitlesUrl',
      'url',
      'href',
      'link',
      'srt',
      'vtt',
      'lrc',
      'subtitle',
      'subtitles',
    ]) {
      final u = subtitleUrlOf(value[k]);
      if (u != null) return u;
    }
  }
  return null;
}

/// audio getContent 契约归一化：URL 字符串 / JSON 字符串 /
/// {url|audio|src|playUrl, headers?, duration?, lyric?/lyrics?,
/// title?, cover?, expiresAt?, format?, dataBase64?}；
/// 只给播放网页时 {webview: 网页地址}（或 url 为 .html 等
/// 播放页），软件 WebView 嗅探音频地址后原生播放。
/// 相对 URL 按 [base] 补全；无法识别返回 null。
AudioContent? parseAudioContent(Object? value, {Uri? base}) {
  if (value is String) {
    final text = value.trim();
    if (text.isEmpty) return null;
    if (text.startsWith('{')) {
      try {
        return parseAudioContent(jsonDecode(text), base: base);
      } catch (_) {
        return null;
      }
    }
    final playerHtml = decodeCustomPlayerHtml(text);
    if (playerHtml != null) {
      return AudioContent(
        webviewHtml: playerHtml,
        webviewBaseUrl: base?.toString(),
      );
    }
    if (RegExp(r'\s').hasMatch(text)) return null;
    var url = text;
    if (base != null && !url.contains('://') && !url.startsWith('data:')) {
      url = base.resolve(url).toString();
    }
    if (isAudioWebPageUrl(url)) return AudioContent(webviewUrl: url);
    return AudioContent(url: url, format: audioFormatOf(url));
  }
  if (value is! Map) return null;
  final json = value.cast<String, dynamic>();
  final inner = json['data'] ?? json['content'];
  if (inner is Map || (inner is String && inner.trim().startsWith('{'))) {
    final parsed = parseAudioContent(inner, base: base);
    if (parsed != null) return parsed;
  }
  var url =
      (json['url'] ??
              json['audio'] ??
              json['video'] ??
              json['src'] ??
              json['playUrl'] ??
              json['play_url'])
          ?.toString()
          .trim();
  var webviewUrl =
      (json['webview'] ?? json['webView'] ?? json['pageUrl'] ?? json['page'])
          ?.toString()
          .trim();
  // {url: 网页, webview: true} 或 url 本身是播放页：走嗅探。
  if ((json['webview'] == true || isAudioWebPageUrl(url)) &&
      (webviewUrl == null || webviewUrl.isEmpty || webviewUrl == 'true')) {
    webviewUrl = url;
    url = null;
  }
  final dataBase64 = (json['dataBase64'] ?? json['bytesBase64'])
      ?.toString()
      .trim();
  // 自定义播放器页：url/webview 为 data:text/html、编码 HTML
  // 或原始 HTML，或直接 {html: 播放器页}；解码后 loadHtmlString
  // 执行其解密逻辑再嗅探。已有直链 url 时直链优先。
  var webviewHtml =
      decodeCustomPlayerHtml(url) ?? decodeCustomPlayerHtml(webviewUrl);
  if (webviewHtml != null) {
    if (decodeCustomPlayerHtml(url) != null) url = null;
    webviewUrl = null;
  } else if (url == null || url.isEmpty) {
    final htmlField = (json['html'] ?? json['webviewHtml'])?.toString();
    webviewHtml =
        decodeCustomPlayerHtml(htmlField) ??
        ((htmlField != null && htmlField.contains('<')) ? htmlField : null);
    if (webviewHtml != null) webviewUrl = null;
  }
  if ((url == null || url.isEmpty) &&
      (dataBase64 == null || dataBase64.isEmpty) &&
      (webviewUrl == null || webviewUrl.isEmpty) &&
      (webviewHtml == null || webviewHtml.isEmpty)) {
    return null;
  }
  if (webviewUrl != null &&
      webviewUrl.isNotEmpty &&
      base != null &&
      !webviewUrl.contains('://')) {
    webviewUrl = base.resolve(webviewUrl).toString();
  }
  if (url != null &&
      url.isNotEmpty &&
      base != null &&
      !url.contains('://') &&
      !url.startsWith('data:')) {
    url = base.resolve(url).toString();
  }
  var headers = <String, String>{};
  final h = json['headers'];
  if (h is Map) {
    headers = {
      for (final e in h.entries)
        if (e.value != null) '${e.key}': '${e.value}',
    };
  }
  final referer = json['referer'] ?? json['referrer'];
  if (referer != null &&
      !headers.keys.any((k) => k.toLowerCase() == 'referer')) {
    headers['Referer'] = '$referer';
  }
  final ua = json['userAgent'] ?? json['ua'];
  if (ua != null && !headers.keys.any((k) => k.toLowerCase() == 'user-agent')) {
    headers['User-Agent'] = '$ua';
  }
  final lyric =
      json['lyric'] ??
      json['lyrics'] ??
      json['lrc'] ??
      json['subtitle'] ??
      json['subtitles'] ??
      json['srt'] ??
      json['vtt'];
  final lyrics = parseSubtitleLines(lyric);
  var subtitleUrl =
      subtitleUrlOf(lyric) ??
      subtitleUrlOf(json['subtitleUrl'] ?? json['subtitlesUrl']);
  if (subtitleUrl != null && base != null && !subtitleUrl.contains('://')) {
    subtitleUrl = base.resolve(subtitleUrl).toString();
  }
  final durationSec = (json['duration'] as num?)?.toDouble();
  return AudioContent(
    url: (url == null || url.isEmpty) ? null : url,
    dataBase64: (dataBase64 == null || dataBase64.isEmpty) ? null : dataBase64,
    headers: headers,
    duration: durationSec == null
        ? null
        : Duration(milliseconds: (durationSec * 1000).round()),
    lyrics: lyrics,
    title: json['title']?.toString(),
    cover: json['cover']?.toString(),
    expiresAt: (json['expiresAt'] as num?)?.toInt(),
    format: audioFormatOf(url, json['format']?.toString()),
    webviewUrl: (webviewUrl == null || webviewUrl.isEmpty) ? null : webviewUrl,
    webviewHtml: webviewHtml,
    webviewBaseUrl: webviewHtml == null ? null : base?.toString(),
    subtitleUrl: subtitleUrl,
  );
}

/// 解析 decrypt 声明：{decrypt:{scheme?,key,kid?}} 或平铺
/// {cencKey|decryptKey|key, kid|keyId, scheme?}。
/// key 归一为小写 hex（32 位）或原样 base64（16 字节）。
({String? scheme, String? key, String? kid}) parseDecryptDecl(Object? value) {
  if (value is! Map) return (scheme: null, key: null, kid: null);
  final d = value['decrypt'] ?? value['drm'] ?? value['cenc'];
  final src = d is Map ? d : value;
  var key =
      (src['key'] ?? src['cencKey'] ?? src['decryptKey'] ?? src['contentKey'])
          ?.toString()
          .trim();
  if (key != null && key.isEmpty) key = null;
  if (key != null && RegExp(r'^[0-9a-fA-F]{32}$').hasMatch(key)) {
    key = key.toLowerCase();
  }
  final scheme = (src['scheme'] ?? src['type'] ?? (d != null ? 'cenc' : null))
      ?.toString()
      .trim()
      .toLowerCase();
  final kid = (src['kid'] ?? src['keyId'] ?? src['key_id'])?.toString().trim();
  return (
    scheme: (scheme == null || scheme.isEmpty) ? null : scheme,
    key: key,
    kid: (kid == null || kid.isEmpty) ? null : kid,
  );
}

/// video getContent 契约：同音频（url 字符串/JSON/{url|video|src|
/// playUrl,headers?,duration?,subtitle?,qualities?:[{label,url}]}），
/// 只给播放网页 {webview:地址} 走嗅探后原生播放；
/// CENC 加密流给 {url, decrypt:{scheme:'cenc',key,kid?},
/// fallbackHtml?} 软件边下边解密原生播，失败回退播放器页。
VideoContent? parseVideoContent(Object? value, {Uri? base}) {
  final audio = parseAudioContent(value, base: base);
  if (audio == null) return null;
  final decrypt = parseDecryptDecl(value);
  var qualities =
      <
        ({
          String label,
          String url,
          String? decryptScheme,
          String? decryptKey,
          String? decryptKid,
        })
      >[];
  if (value is Map) {
    final q = value['qualities'] ?? value['quality'] ?? value['sources'];
    if (q is List) {
      qualities = [
        for (final e in q)
          if (e is Map && e['url'] != null)
            (
              label: '${e['label'] ?? e['name'] ?? e['quality'] ?? '画质'}',
              url: base != null && !'${e['url']}'.contains('://')
                  ? base.resolve('${e['url']}').toString()
                  : '${e['url']}',
              decryptScheme: parseDecryptDecl(e).scheme,
              decryptKey: parseDecryptDecl(e).key,
              decryptKid: parseDecryptDecl(e).kid,
            ),
      ];
    }
  }
  // 已有直链时 html 字段作原生失败兜底，不再被丢弃。
  String? fallbackHtml;
  if (value is Map && audio.url != null) {
    final raw = (value['fallbackHtml'] ?? value['html'] ?? value['webviewHtml'])
        ?.toString();
    fallbackHtml =
        decodeCustomPlayerHtml(raw) ??
        ((raw != null && raw.contains('<')) ? raw : null);
  }
  int? dim(String a, String b) {
    if (value is! Map) return null;
    final v = value[a] ?? value[b];
    return v is num ? v.toInt() : int.tryParse('${v ?? ''}');
  }

  return VideoContent(
    url: audio.url,
    headers: audio.headers,
    duration: audio.duration,
    lyrics: audio.lyrics,
    title: audio.title,
    cover: audio.cover,
    expiresAt: audio.expiresAt,
    format: videoFormatOf(
      audio.url,
      audio.format ?? (value is Map ? value['format']?.toString() : null),
    ),
    webviewUrl: audio.webviewUrl,
    webviewHtml: audio.webviewHtml,
    webviewBaseUrl: audio.webviewBaseUrl,
    subtitleUrl: audio.subtitleUrl,
    qualities: qualities,
    width: dim('width', 'videoWidth'),
    height: dim('height', 'videoHeight'),
    dataBase64: audio.dataBase64,
    danmaku: value is Map
        ? parseDanmaku(
            value['danmaku'] ?? value['danmakus'] ?? value['comments'],
          )
        : const [],
    danmakuUrl: value is Map
        ? (value['danmakuUrl'] ?? value['danmaku_url'])?.toString()
        : null,
    decryptScheme: decrypt.scheme,
    decryptKey: decrypt.key,
    decryptKid: decrypt.kid,
    fallbackHtml: fallbackHtml,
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
