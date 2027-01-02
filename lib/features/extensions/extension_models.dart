import 'dart:convert';

/// 条目封面归一（batch189）：认 cover 及常见别名
/// （coverUrl/image/poster/pic/thumbnail…，含 extra 里同名），
/// 值可以是字符串或 {url/src} 对象；去空白、空串当无封面、
/// 协议相对地址补 https。旧实现只认 cover 且空串原样保留，
/// 扩展用别名字段或返回空串时列表整批无封面。
String? extensionCoverOf(Map<String, dynamic> json) {
  String? pick(Object? v) {
    if (v is Map) {
      return pick(v['url'] ?? v['src'] ?? v['href']);
    }
    final s = v?.toString().trim() ?? '';
    if (s.isEmpty || s == 'null' || s == 'undefined') return null;
    return s.startsWith('//') ? 'https:$s' : s;
  }

  const keys = [
    'cover',
    'coverUrl',
    'cover_url',
    'image',
    'imageUrl',
    'poster',
    'pic',
    'thumbnail',
    'thumb',
    'img',
    'imgUrl',
  ];
  for (final key in keys) {
    final v = pick(json[key]);
    if (v != null) return v;
  }
  final extra = json['extra'];
  if (extra is Map) {
    for (final key in keys) {
      final v = pick(extra[key]);
      if (v != null) return v;
    }
  }
  return null;
}

/// 图片解密声明（batch196）：扩展只声明，软件在图片真正
/// 显示时逐张取图+解密（懒加载），扩展不必整页预解密成
/// data URI 拖慢列表。config.imageDecrypt 为全扩展默认，
/// 条目 cover:{url,decrypt} / coverDecrypt / imageDecrypt、
/// 漫画 {url,decrypt}、getContent {images,imageDecrypt}
/// 可逐张覆盖。scheme: aes-cbc|aes-ecb|aes-ctr|aes-cfb|
/// aes-ofb|xor；key/iv 默认 utf8，keyEncoding/ivEncoding
/// 可声明 hex|base64|utf8。prefixBytes（别名 length/
/// prefixLength）只解前 N 字节（xor 前缀加密图，如前
/// 100 字节加密、其余明文），缺省整张。
class ExtensionImageDecrypt {
  const ExtensionImageDecrypt({
    required this.scheme,
    required this.key,
    this.iv,
    this.keyEncoding,
    this.ivEncoding,
    this.prefixBytes,
  });
  final String scheme;
  final String key;
  final String? iv;
  final String? keyEncoding;
  final String? ivEncoding;
  final int? prefixBytes;

  static ExtensionImageDecrypt? tryParse(Object? raw) {
    if (raw is! Map) return null;
    final json = raw.cast<String, dynamic>();
    final key = (json['key'] ?? json['aesKey'] ?? json['imageKey'])
        ?.toString()
        .trim();
    if (key == null || key.isEmpty) return null;
    var scheme =
        (json['scheme'] ?? json['mode'] ?? json['algorithm'] ?? 'aes-cbc')
            .toString()
            .trim()
            .toLowerCase()
            .replaceAll('_', '-')
            .replaceAll('/', '-');
    if (scheme == 'cbc' || scheme == 'aes') scheme = 'aes-cbc';
    if (scheme == 'ecb') scheme = 'aes-ecb';
    if (!scheme.startsWith('aes-') && scheme != 'xor') return null;
    final iv = (json['iv'] ?? json['aesIv'] ?? json['imageIv'])
        ?.toString()
        .trim();
    final prefixRaw =
        json['prefixBytes'] ?? json['length'] ?? json['prefixLength'];
    final prefix = prefixRaw is num
        ? prefixRaw.toInt()
        : int.tryParse(prefixRaw?.toString().trim() ?? '');
    return ExtensionImageDecrypt(
      scheme: scheme,
      key: key,
      iv: iv == null || iv.isEmpty ? null : iv,
      keyEncoding: json['keyEncoding']?.toString().trim().toLowerCase(),
      ivEncoding: json['ivEncoding']?.toString().trim().toLowerCase(),
      prefixBytes: prefix != null && prefix > 0 ? prefix : null,
    );
  }

  Map<String, dynamic> toJson() => {
    'scheme': scheme,
    'key': key,
    if (iv != null) 'iv': iv,
    if (keyEncoding != null) 'keyEncoding': keyEncoding,
    if (ivEncoding != null) 'ivEncoding': ivEncoding,
    if (prefixBytes != null) 'prefixBytes': prefixBytes,
  };
}

/// 从条目 JSON 提取封面解密声明：cover 对象内 decrypt 优先，
/// 其次 coverDecrypt/imageDecrypt/decrypt（extra 同名兜底）。
ExtensionImageDecrypt? extensionCoverDecryptOf(Map<String, dynamic> json) {
  for (final key in const ['cover', 'coverUrl', 'image', 'poster']) {
    final v = json[key];
    if (v is Map) {
      final d = ExtensionImageDecrypt.tryParse(
        v['decrypt'] ?? v['imageDecrypt'],
      );
      if (d != null) return d;
    }
  }
  for (final key in const ['coverDecrypt', 'imageDecrypt', 'decrypt']) {
    final d = ExtensionImageDecrypt.tryParse(json[key]);
    if (d != null) return d;
  }
  final extra = json['extra'];
  if (extra is Map) {
    for (final key in const ['coverDecrypt', 'imageDecrypt', 'decrypt']) {
      final d = ExtensionImageDecrypt.tryParse(extra[key]);
      if (d != null) return d;
    }
  }
  return null;
}

/// 茉莉扩展（纯 JS 小程序）数据模型。扩展只做数据层+声明，渲染全软件。
/// 协议见设计文档：config 顶层声明 + 五函数（book 型第一期）。

class ExtensionConfig {
  const ExtensionConfig({
    required this.id,
    required this.name,
    this.version = '',
    required this.type,
    this.author,
    this.description,
    this.note,
    this.icon,
    this.homepage,
    this.permissions = const [],
    this.categories = const [],
    this.searchPlaceholder,
    this.discoverSearch = false,
    this.plus = false,
    this.hotKeywords = const [],
    this.login,
    this.filters = const [],
    this.buttons = const [],
    this.sources = const [],
    this.raw = const {},
    this.idGenerated = false,
  });

  final String id;

  /// id 是否为软件自动生成（config 未写 id）。生成规则见
  /// [generateExtensionId]；已装扩展的 id 固定不变，编辑保存时
  /// 未写 id 的脚本沿用原 id，不因改名漂移。
  final bool idGenerated;
  final String name;

  /// 版本号非必填（batch213）：config.version 未写/空白为空串，
  /// 导入与校验不拦截；数字写法（1 / 1.0）转字符串收下。
  final String version;

  /// 显示用版本号：未标版本时兜底文案，不显空白/裸 v。
  String get versionDisplay => version.isEmpty ? '未标版本' : version;

  /// book | comic | audio | video | aggregate。
  /// aggregate（别名 mixed/all/multi）：聚合扩展，一个扩展内
  /// 多个子源（config.sources）且/或混合四类内容，搜索由扩展
  /// 自控返回，软件按条目 type 或正文内容自动识别容器。
  /// 详情页骨架全类型统一，只是开始阅读进入的容器不同。
  final String type;

  /// 聚合子源声明（config.sources，兼容 subSources/sites）：
  /// [{id, name, homepage?, type?}]。非空且多于一个时扩展页
  /// 显示子源切换行（全部聚合/各子源），搜索/发现按选中子源
  /// 调用，全部聚合时软件并发扇出各子源合并去重。
  final List<ExtensionSubSource> sources;

  bool get isAggregate => type == 'aggregate' || sources.length > 1;
  bool get isMixedType => type == 'aggregate';

  ExtensionSubSource? sourceById(String? id) {
    for (final s in sources) {
      if (s.id == id) return s;
    }
    return null;
  }

  /// 分类归属的子源 id。优先分类（或其分组）显式声明的
  /// sourceId/type；旧聚合扩展没声明时，再从分类 id 分段与
  /// 路径前缀推断（如光遇 `d|听书|...`、路径「听书 ...」），
  /// 这样已导入的旧扩展切子源也能过滤分类，不必重新导入。
  /// 推断不出返回 null，表示共享分类（各子源都显示）。
  String? categorySourceId(ExtensionCategory category, [String path = '']) {
    final declared = category.sourceId?.trim() ?? '';
    if (declared.isNotEmpty) return declared;
    final type = category.type;
    if (type != null) {
      final typed = sources.where((s) => s.type == type).toList();
      if (typed.length == 1) return typed.single.id;
    }
    if (sources.length < 2) return null;
    final idSegments = category.id
        .split(RegExp(r'[|/:_\-\s·]+'))
        .where((s) => s.isNotEmpty)
        .toSet();
    for (final source in sources) {
      for (final needle in {source.id, source.name}) {
        if (needle.isEmpty) continue;
        if (idSegments.contains(needle) ||
            path == needle ||
            path.startsWith('$needle ') ||
            path.startsWith('$needle ·') ||
            category.title == needle) {
          return source.id;
        }
      }
    }
    return null;
  }

  /// 选中某子源时该分类是否显示：全部聚合（sourceId 空）全显；
  /// 明确归属其它子源、或声明 type 与子源 type 不符的不显；
  /// 无归属的共享分类各子源都显。
  bool categoryVisibleForSource(
    ExtensionCategory category,
    String path,
    String sourceId,
  ) {
    if (sourceId.isEmpty || sources.length < 2) return true;
    final owner = categorySourceId(category, path);
    if (owner != null) return owner == sourceId;
    final type = category.type;
    final sourceType = sourceById(sourceId)?.type;
    if (type != null && sourceType != null) return type == sourceType;
    return true;
  }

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

  /// 发现页搜索输入框（batch183）：扩展自己声明才有，不是
  /// 每个都有。`config.discoverSearch:true` 或
  /// `config.search:{discover:true}`；只写 placeholder 不算声明。
  final bool discoverSearch;

  /// 扩展+（增强版，batch184）：`config.plus:true`（兼容
  /// enhanced/extensionPlus）的扩展进「扩展+」板块，不进普通
  /// 扩展页。
  final bool plus;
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

  /// 扩展更新地址（config.updateUrl，兼容 update_url）：指向新版
  /// JS 脚本直链。声明后扩展管理「更新」可拉取覆盖导入（保位、
  /// 清章节缓存）；未声明的扩展更新时明确提示无更新地址。
  String? get updateUrl {
    final v = raw['updateUrl'] ?? raw['update_url'];
    final text = v?.toString().trim() ?? '';
    return text.isEmpty ? null : text;
  }

  /// 契约版本（batch255）：未声明按 1；高于软件支持时导入拦截。
  int get contractVersion {
    final v = raw['contractVersion'] ?? raw['contract_version'];
    return v is num ? v.toInt() : int.tryParse('${v ?? ''}') ?? 1;
  }

  /// 最低软件版本（batch255）：config.minAppVersion。
  String? get minAppVersion {
    final v = raw['minAppVersion'] ?? raw['min_app_version'];
    final text = v?.toString().trim() ?? '';
    return text.isEmpty ? null : text;
  }

  /// config.locked：导入即锁定，同 id 覆盖不生效（用户可在管理页解锁）。
  bool get lockedDeclared => raw['locked'] == true || raw['isLocked'] == true;

  /// 限流声明（batch255）：config.rateLimit/concurrentRate "20/60000"。
  Object? get rateLimit => raw['rateLimit'] ?? raw['concurrentRate'];

  /// 单次 HTTP 超时上限声明（毫秒，batch255）。
  int? get timeoutMs {
    final v = raw['timeoutMs'] ?? raw['timeout'];
    final n = v is num ? v.toInt() : int.tryParse('${v ?? ''}');
    return n == null || n <= 0 ? null : n.clamp(1000, 300000);
  }

  /// 默认分类（batch253）：config.defaultCategory（兼容
  /// defaultCategoryId/default_category）写分类 id（也认标题/
  /// 路径）；未写时看分类 default:true，再未写第一个叶子。
  String? get defaultCategory {
    final v =
        raw['defaultCategory'] ??
        raw['defaultCategoryId'] ??
        raw['default_category'];
    final text = v?.toString().trim() ?? '';
    return text.isEmpty ? null : text;
  }

  /// 全扩展图片解密默认声明（config.imageDecrypt，兼容
  /// image_decrypt/coverDecrypt）。条目/漫画逐张声明优先。
  ExtensionImageDecrypt? get imageDecrypt => ExtensionImageDecrypt.tryParse(
    raw['imageDecrypt'] ?? raw['image_decrypt'] ?? raw['coverDecrypt'],
  );

  static ExtensionConfig fromJson(Map<String, dynamic> json) {
    String req(String key) {
      final v = json[key];
      if (v is! String || v.trim().isEmpty) {
        throw FormatException('扩展 config 缺少必填字段 $key');
      }
      return v.trim();
    }

    final rawType = req('type').toLowerCase();
    final type = switch (rawType) {
      'mixed' || 'all' || 'multi' || 'aggregate' => 'aggregate',
      _ => rawType,
    };
    if (!const {
      'book',
      'comic',
      'audio',
      'video',
      'aggregate',
    }.contains(type)) {
      throw FormatException('扩展 config.type 不合法：$rawType');
    }
    final sources = ExtensionSubSource.parseList(
      json['sources'] ?? json['subSources'] ?? json['sites'],
    );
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
      // 版本号非必填：缺省/空白/数字都放行（见 version 注释）。
      version: _versionText(json['version']),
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
      discoverSearch:
          json['discoverSearch'] == true ||
          json['searchInput'] == true ||
          (search is Map &&
              (search['discover'] == true || search['input'] == true)),
      plus:
          json['plus'] == true ||
          json['enhanced'] == true ||
          json['extensionPlus'] == true,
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
      sources: sources,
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
    discoverSearch: discoverSearch,
    plus: plus,
    hotKeywords: hotKeywords,
    login: login,
    filters: filters,
    buttons: buttons,
    sources: sources,
    raw: raw,
    idGenerated: idGenerated,
  );

  Map<String, dynamic> toJson() => raw.isNotEmpty
      // 自动生成的 id 写回持久化副本，重启/改名后 id 不漂移。
      ? (idGenerated ? {...raw, 'id': id} : raw)
      : {
          'id': id,
          'name': name,
          if (version.isNotEmpty) 'version': version,
          'type': type,
          if (author != null) 'author': author,
          if (description != null) 'description': description,
          if (note != null) 'note': note,
          if (icon != null) 'icon': icon,
          'permissions': permissions,
        };
}

/// 聚合扩展的一个子源。type 可选：该子源固定内容类型时声明，
/// 条目未带 type 时软件按它选容器；不声明则按正文内容识别。
class ExtensionSubSource {
  const ExtensionSubSource({
    required this.id,
    required this.name,
    this.homepage,
    this.type,
  });
  final String id;
  final String name;
  final String? homepage;
  final String? type;

  static List<ExtensionSubSource> parseList(Object? raw) {
    if (raw == null) return const [];
    if (raw is! List) {
      throw const FormatException('扩展 config.sources 应为数组');
    }
    final seen = <String>{};
    final out = <ExtensionSubSource>[];
    for (final e in raw) {
      if (e is! Map) {
        throw const FormatException('扩展 config.sources 每项应为对象');
      }
      final json = e.cast<String, dynamic>();
      final id = '${json['id'] ?? json['key'] ?? ''}'.trim();
      final name = '${json['name'] ?? json['title'] ?? id}'.trim();
      if (id.isEmpty || name.isEmpty) {
        throw const FormatException('扩展 config.sources 每项必须有 id 和 name');
      }
      if (!seen.add(id)) {
        throw FormatException('扩展 config.sources 子源 id 重复：$id');
      }
      out.add(
        ExtensionSubSource(
          id: id,
          name: name,
          homepage: (json['homepage'] ?? json['url'] ?? json['baseUrl'])
              ?.toString(),
          type: normalizeExtensionContentType(json['type']?.toString()),
        ),
      );
    }
    return out;
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    if (homepage != null) 'homepage': homepage,
    if (type != null) 'type': type,
  };
}

/// 内容类型归一化：novel/text→book，manga/image→comic，
/// music/sound→audio，movie/tv→video；不认识返回 null。
String? normalizeExtensionContentType(String? raw) {
  return switch (raw?.trim().toLowerCase()) {
    'book' || 'novel' || 'text' || 'txt' || 'epub' => 'book',
    'comic' || 'manga' || 'image' || 'images' || 'manhua' => 'comic',
    'audio' || 'music' || 'sound' || 'podcast' => 'audio',
    'video' || 'movie' || 'tv' || 'film' || 'drama' => 'video',
    _ => null,
  };
}

const _audioExts = {
  'mp3',
  'm4a',
  'm4b',
  'aac',
  'ogg',
  'opus',
  'flac',
  'wav',
  'amr',
  'wma',
};
const _videoExts = {
  'mp4',
  'm4v',
  'webm',
  'mkv',
  'mov',
  'ts',
  '3gp',
  'avi',
  'flv',
  'wmv',
};
const _imageExts = {'jpg', 'jpeg', 'png', 'webp', 'gif', 'bmp', 'avif'};

String? _urlExtType(String url) {
  final path = Uri.tryParse(url.trim())?.path.toLowerCase() ?? '';
  final dot = path.lastIndexOf('.');
  if (dot < 0) return null;
  final ext = path.substring(dot + 1);
  if (_audioExts.contains(ext)) return 'audio';
  if (_videoExts.contains(ext)) return 'video';
  if (_imageExts.contains(ext)) return 'comic';
  if (ext == 'm3u8') return 'video';
  return null;
}

/// 按 getContent 返回内容自动识别容器类型（聚合/混合扩展用）：
/// {images/pages}→comic，{text}→book，url 按扩展名，
/// qualities/danmaku/webview 播放页→video，lyric→audio，
/// dataBase64 按 format 扩展名，长文本→book，HTML 含 img→comic。
/// 判不出返回 null（调用方回退 book 并记日志，不静默猜）。
String? classifyExtensionContent(Object? value, {int depth = 0}) {
  if (depth > 3 || value == null) return null;
  if (value is List) {
    if (value.isEmpty) return null;
    // 图片数组（字符串 URL 或 {url} 且为图片）→漫画。
    final first = value.first;
    if (first is String) return _urlExtType(first) ?? 'comic';
    if (first is Map) {
      final u = (first['url'] ?? first['src'] ?? first['image'])?.toString();
      if (u != null) return _urlExtType(u) ?? 'comic';
    }
    return null;
  }
  if (value is Map) {
    final json = value.cast<String, dynamic>();
    final declared = normalizeExtensionContentType(
      (json['type'] ?? json['kind'])?.toString(),
    );
    if (declared != null) return declared;
    if (json['images'] is List || json['pages'] is List) return 'comic';
    if (json['text'] is String && (json['text'] as String).isNotEmpty) {
      return 'book';
    }
    if (json['qualities'] != null ||
        json['danmaku'] != null ||
        json['danmakuUrl'] != null ||
        json['video'] != null) {
      return 'video';
    }
    if (json['lyric'] != null ||
        json['lyrics'] != null ||
        json['audio'] != null) {
      return 'audio';
    }
    final format = json['format']?.toString().toLowerCase();
    if (format != null && format.isNotEmpty) {
      final byFormat = _urlExtType('x.$format');
      if (byFormat != null) return byFormat;
    }
    final url = (json['url'] ?? json['src'] ?? json['playUrl'])?.toString();
    if (url != null && url.isNotEmpty) {
      final byExt = _urlExtType(url);
      if (byExt != null) return byExt;
      // 无扩展名直链：带字幕多为视频，带歌词已在上面判音频。
      if (json['subtitle'] != null || json['subtitles'] != null) {
        return 'video';
      }
      return null;
    }
    final webview = (json['webview'] ?? json['html'])?.toString();
    if (webview != null && webview.isNotEmpty) return 'video';
    if (json['dataBase64'] != null) return null;
    return null;
  }
  if (value is String) {
    final text = value.trim();
    if (text.isEmpty) return null;
    if (text.startsWith('{') || text.startsWith('[')) {
      try {
        return classifyExtensionContent(jsonDecode(text), depth: depth + 1);
      } catch (_) {
        return 'book';
      }
    }
    if (text.startsWith('http://') || text.startsWith('https://')) {
      return _urlExtType(text);
    }
    if (text.contains('<img')) return 'comic';
    return 'book';
  }
  return null;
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

/// 版本号归一化：非必填，缺省/空白为空串；数字（1 / 1.0）
/// 转字符串，整数值不带 .0 尾巴（1.0 显示 1，与作者写法无关）。
String _versionText(Object? v) => switch (v) {
  null => '',
  num n => n == n.roundToDouble() ? '${n.toInt()}' : '$n',
  _ => '$v'.trim(),
};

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
    this.weight,
    this.row,
    this.sourceId,
    this.type,
    this.isDefault = false,
  });
  final String id;
  final String title;
  final double? weight;
  final String? row;

  /// 聚合扩展中该分类归属的子源 id（别名 source/source_id），
  /// 分组声明时子分类继承；切到其它子源时不显示本分类。
  final String? sourceId;

  /// 该分类的内容类型（book/comic/audio/video），分组声明时
  /// 子分类继承；与子源 type 不符时切子源不显示。
  final String? type;

  /// 默认分类标记（batch253）：categories[].default:true
  /// （兼容 isDefault/defaultCategory:true）。分组声明时
  /// 其第一个叶子为默认（见 pickDefaultCategoryLeaf）。
  final bool isDefault;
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
        weight: extensionNumOrNull(json['weight'] ?? json['flexBasisPercent'])
            ?.toDouble(),
        row: json['row']?.toString(),
        sourceId: (json['sourceId'] ?? json['source_id'] ?? json['source'])
            ?.toString(),
        type: normalizeExtensionContentType(json['type']?.toString()),
        isDefault:
            json['default'] == true ||
            json['isDefault'] == true ||
            json['defaultCategory'] == true,
      );

  ExtensionCategory _inherit({String? sourceId, String? type}) =>
      (this.sourceId != null || sourceId == null) &&
          (this.type != null || type == null)
      ? this
      : ExtensionCategory(
          id: id,
          title: title,
          children: children,
          filters: filters,
          weight: weight,
          row: row,
          sourceId: this.sourceId ?? sourceId,
          type: this.type ?? type,
          isDefault: isDefault,
        );

  /// 叶子分类（可直接 explore 的节点），层级路径标题拼好。
  /// 「发现」只是外层分组名时不拼进路径（只显扩展声明的子分类）；
  /// 扩展自己把「发现」声明成叶子分类则原样保留。
  List<({ExtensionCategory category, String path})> get leaves {
    if (children.isEmpty) return [(category: this, path: title)];
    final unwrap = title.trim() == '发现' || id == 'discover' || id == 'explore';
    final out = [
      for (final c in children)
        for (final leaf in c.leaves)
          (
            category: leaf.category._inherit(sourceId: sourceId, type: type),
            path: unwrap ? leaf.path : '$title · ${leaf.path}',
          ),
    ];
    // 分组标 default:true 时其第一个叶子为默认（batch253）。
    if (isDefault && out.isNotEmpty && !out.first.category.isDefault) {
      final first = out.first;
      out[0] = (category: first.category._withDefault(), path: first.path);
    }
    return out;
  }

  Map<String, dynamic> get defaultFilters =>
      ExtensionPanelField.defaultValues(filterFields);

  ExtensionCategory _withDefault() => isDefault
      ? this
      : ExtensionCategory(
          id: id,
          title: title,
          children: children,
          filters: filters,
          weight: weight,
          row: row,
          sourceId: sourceId,
          type: type,
          isDefault: true,
        );
}

/// 默认分类选择（batch253，纯函数）：优先级
/// config.defaultCategory（按 id，其次标题/路径）>
/// 分类 default:true > 第一个叶子。leaves 为当前可见
/// （已按子源过滤）列表，选不中不跨子源乱选。
({ExtensionCategory category, String path})? pickDefaultCategoryLeaf(
  List<({ExtensionCategory category, String path})> leaves,
  String? defaultCategory,
) {
  if (leaves.isEmpty) return null;
  final wanted = defaultCategory?.trim() ?? '';
  if (wanted.isNotEmpty) {
    for (final leaf in leaves) {
      if (leaf.category.id == wanted) return leaf;
    }
    for (final leaf in leaves) {
      if (leaf.category.title == wanted || leaf.path == wanted) return leaf;
    }
  }
  for (final leaf in leaves) {
    if (leaf.category.isDefault) return leaf;
  }
  return leaves.first;
}

/// 声明式面板字段（筛选与登录共用）。
/// type: select（单选 chips）| dropdown（下拉单选，标签+值+箭头）|
/// multi（多选）| switch | text | password | number | email | tel |
/// textarea | captcha（动态验证码，仅登录）| button（按钮，row/weight
/// 网格，点击 emit button.tap 带当前字段值；声明 categoryId 则进该
/// 分类列表）| label | divider（分隔标题行）|
/// rating/stars（星级可点，值 number，max 缺省 5、step:0.5 半星）|
/// slider/range（滑杆，min/max/step，值 number）|
/// chips（多选标签，值 string[]，options 同 select）|
/// segmented（分段单选，值 string，options 同 select）|
/// image（展示图 url/src，可带 event/clickable 点击走按钮事件，无值）|
/// text-block/display（多行文本展示 text/content，无值）|
/// progress（进度条 value/percent + min/max 展示，无值）。
/// 通用样式（label/button/新组件）：color/background/radius/align/
/// fontSize/bold，颜色容错解析（色名/#hex/rgb()/rgba()/整数）。
/// options: [{id|value, title|label}] 或字符串数组。
/// default/value 为默认值；dependsOn 声明依赖的字段 id（联动提示，
/// 选项刷新由 getFilters/filter.change 动态返回）。
/// 行/权重：没写 row/weight 的字段默认两个一行等宽，最后落单
/// 占满一行；写了 row 的同 row 一行、按 weight 分宽（缺省 1）。
/// 选项同理：option 没写 row/weight 默认两个一行等宽、落单占满；
/// 同 row 按 weight 分宽（weight>=1 相对比例），分数 weight
/// （0.25/0.5）按容量换行。分类标签同规则。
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
  bool get hasDeclaredWeight => extensionNumOrNull(raw['weight']) != null;
  final Map<String, dynamic> raw;

  int get flex => (weight * 100).round().clamp(1, 100000);

  bool get isMulti => type == 'multi' || raw['multiple'] == true;
  bool get isSwitch => type == 'switch' || type == 'checkbox' || type == 'bool';
  bool get isDropdown => type == 'dropdown';
  bool get isSelect => type == 'select' || isMulti;
  bool get isButton => type == 'button';
  bool get isLabel => type == 'label' || type == 'divider';
  bool get isRating => type == 'rating' || type == 'stars';
  bool get isSlider => type == 'slider' || type == 'range';
  bool get isChips => type == 'chips';
  bool get isSegmented => type == 'segmented';
  bool get isImage => type == 'image';
  bool get isTextBlock =>
      type == 'text-block' || type == 'display' || type == 'textblock';
  bool get isProgress => type == 'progress';
  bool get isHtml => type == 'html' || type == 'html-block';

  /// 无值字段（按钮/分隔行/展示组件不进 values/filters 对象）。
  bool get isValueless =>
      isButton || isLabel || isImage || isTextBlock || isProgress || isHtml;

  /// 数值下限：rating/slider/progress 缺省 0。
  double get minValue => extensionNumOrNull(raw['min'])?.toDouble() ?? 0;

  /// 数值上限：rating 缺省 5（max/count/stars 均可声明，
  /// 钳制 1..10）；slider 缺省 100；progress 缺省 1
  /// （value>1 且未声明 max 时按百分制 100，见 progressFraction）。
  double get maxValue {
    final declared = extensionNumOrNull(
      raw['max'] ?? raw['count'] ?? raw['stars'],
    )?.toDouble();
    if (isRating) return (declared ?? 5).clamp(1, 10).toDouble();
    if (isSlider) {
      final max = declared ?? 100;
      return max > minValue ? max : minValue + 1;
    }
    if (isProgress) {
      if (declared != null) {
        return declared > minValue ? declared : minValue + 1;
      }
      final v = extensionNumOrNull(raw['value'] ?? defaultValue)?.toDouble();
      return v != null && v > 1 ? 100 : 1;
    }
    return declared ?? 1;
  }

  /// 步长：slider 未声明为连续值；rating 声明 step:0.5 才半星。
  double? get stepValue {
    final step = extensionNumOrNull(raw['step'])?.toDouble();
    return step != null && step > 0 ? step : null;
  }

  /// 数值钳制 + 按 step 吸附（rating/slider 共用）：
  /// 整数结果回 int，其余保留至多两位小数，避免浮点尾巴进 values。
  num normalizeNumber(num value) {
    var v = value.toDouble().clamp(minValue, maxValue).toDouble();
    final step = stepValue;
    if (step != null) {
      v = minValue + ((v - minValue) / step).round() * step;
      v = v.clamp(minValue, maxValue).toDouble();
    }
    v = (v * 100).round() / 100;
    return v == v.roundToDouble() ? v.toInt() : v;
  }

  /// progress 展示比例 0..1：percent（0..100）优先，
  /// 否则 (value-min)/(max-min) 钳制。
  double get progressFraction {
    final percent = extensionNumOrNull(raw['percent'])?.toDouble();
    if (percent != null) return (percent / 100).clamp(0, 1).toDouble();
    final v =
        extensionNumOrNull(raw['value'] ?? defaultValue)?.toDouble() ??
        minValue;
    return ((v - minValue) / (maxValue - minValue)).clamp(0, 1).toDouble();
  }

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
    // 新组件别名归一（与 checkbox→switch 同口径）。
    if (type == 'stars') type = 'rating';
    if (type == 'range') type = 'slider';
    if (type == 'display' || type == 'textblock') type = 'text-block';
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
              // weight 容错：数字字符串/flexBasisPercent 与分类
              // 同口径，不让 String 强转 num 抛错整字段丢失。
              weight:
                  extensionNumOrNull(o['weight'] ?? o['flexBasisPercent'])
                      ?.toDouble() ??
                  1,
              row: o['row']?.toString(),
              hasWeight:
                  extensionNumOrNull(o['weight'] ?? o['flexBasisPercent']) !=
                  null,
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
      weight: extensionNumOrNull(json['weight'])?.toDouble() ?? 1,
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
  /// （兼容旧声明只给 options 的写法）；multi 取 []，switch 取 false；
  /// rating/slider 取钳制吸附后的 number（无 default 分别 0/min）；
  /// chips 同 multi、segmented 同 select；展示组件无值。
  dynamic get initialValue {
    final d = defaultValue;
    if (isMulti || isChips) {
      if (d is List) return [for (final e in d) '$e'];
      if (d != null && '$d'.isNotEmpty) return ['$d'];
      return <String>[];
    }
    if (isSwitch) return d == true;
    if (isValueless) return null;
    if (isRating || isSlider) {
      final n = extensionNumOrNull(d);
      return normalizeNumber(n ?? (isRating ? 0 : minValue));
    }
    if (type == 'select' || isDropdown || isSegmented) {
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
    // 多选项 select/multi（或联动字段）默认独占整行：番茄频道+
    // 分类曾被默认两个一行并排，分类选项只剩半屏宽被挤成竖线。
    // 扩展显式写同一 row 时仍尊重声明并排。
    // 新组件：slider/image/text-block/progress 内容横向展开，
    // 默认独占整行；chips/segmented 选项多时同 select；
    // rating 星级半宽够放，照常两个一行。
    bool wide(ExtensionPanelField f) =>
        (f.isSelect && (f.options.length > 2 || f.dependsOn != null)) ||
        ((f.isChips || f.isSegmented) &&
            (f.options.length > 2 || f.dependsOn != null)) ||
        f.isSlider ||
        f.isImage ||
        f.isTextBlock ||
        f.isProgress;
    final out = <List<ExtensionPanelField>>[];
    for (final f in fields) {
      final last = out.isEmpty ? null : out.last;
      if (f.row != null && last != null && last.first.row == f.row) {
        last.add(f);
      } else if (f.row == null &&
          !f.hasDeclaredWeight &&
          !wide(f) &&
          last != null &&
          last.length == 1 &&
          last.first.row == null &&
          !last.first.hasDeclaredWeight &&
          !wide(last.first)) {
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
      if (f.isMulti || f.isChips) {
        final valid = f.options.map((o) => o.value).toSet();
        out[f.id] = v is List
            ? [
                for (final e in v)
                  if (valid.contains('$e')) '$e',
              ]
            : f.initialValue;
      } else if (f.type == 'select' || f.isDropdown || f.isSegmented) {
        out[f.id] = f.options.any((o) => o.value == '$v')
            ? '$v'
            : f.initialValue;
      } else if (f.isRating || f.isSlider) {
        // 已存值可能是数字字符串（旧登录持久化/动态 values），
        // 容错解析后钳制吸附，解析不了回默认值不留字符串。
        final n = extensionNumOrNull(v);
        out[f.id] = n == null ? f.initialValue : f.normalizeNumber(n);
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

/// extra 值毒值容错（batch264 风险清零）：只保留可 JSON 序列化
/// 的 null/bool/String/有限 num/Map/List，Map 键转字符串；其它
/// 对象转字符串（转失败为 null），NaN/Infinity 转字符串，循环
/// 引用断为 null。迭代式遍历，深嵌套/大对象不爆栈。
Object? _sanitizeExtraValue(Object? root) {
  Object? scalar(Object? v) {
    if (v == null || v is bool || v is String) return v;
    if (v is num) return v.isFinite ? v : '$v';
    try {
      return '$v';
    } catch (_) {
      return null;
    }
  }

  if (root is! Map && root is! List) return scalar(root);
  final rootOut = root is Map ? <String, dynamic>{} : <dynamic>[];
  // 帧：[源容器, 输出容器, 待处理条目(MapEntry 或下标), 下标]
  final stack = <List<Object?>>[
    [root, rootOut, null, 0],
  ];
  while (stack.isNotEmpty) {
    final frame = stack.last;
    final source = frame[0];
    final out = frame[1];
    var entries = frame[2] as List?;
    if (entries == null) {
      entries = source is Map
          ? source.entries.toList()
          : [for (var i = 0; i < (source as List).length; i++) i];
      frame[2] = entries;
    }
    final index = frame[3] as int;
    if (index >= entries.length) {
      stack.removeLast();
      continue;
    }
    frame[3] = index + 1;
    final Object? child;
    final String? key;
    if (source is Map) {
      final entry = entries[index] as MapEntry;
      key = '${entry.key}';
      child = entry.value;
    } else {
      key = null;
      child = (source as List)[entries[index] as int];
    }
    void attach(Object? value) {
      if (out is Map<String, dynamic>) {
        out[key!] = value;
      } else {
        (out as List).add(value);
      }
    }

    if (child is Map || child is List) {
      // 循环引用：子容器是任一祖先源容器时断为 null。
      if (stack.any((f) => identical(f[0], child))) {
        attach(null);
        continue;
      }
      final childOut = child is Map ? <String, dynamic>{} : <dynamic>[];
      attach(childOut);
      stack.add([child, childOut, null, 0]);
    } else {
      attach(scalar(child));
    }
  }
  return rootOut;
}

/// 条目/章节顶层未知字段保留进 extra（batch264 风险清零）：
/// 扩展把链接等自有数据放在顶层自定义字段（不在 extra）时
/// 不再被模型解析丢弃。已知字段（软件已消费的契约字段与别名）
/// 不重复塞；extra 内同名优先于顶层同名（extra 是显式通道）。
/// 值经 [_sanitizeExtraValue] 容错，toJson/落库往返不丢不重复。
Map<String, dynamic> _extraWithUnknownTopLevel(
  Map<String, dynamic> json,
  Set<String> knownKeys,
) {
  final extra = <String, dynamic>{};
  final rawExtra = json['extra'];
  if (rawExtra is Map) {
    for (final entry in rawExtra.entries) {
      extra['${entry.key}'] = _sanitizeExtraValue(entry.value);
    }
  }
  for (final entry in json.entries) {
    if (knownKeys.contains(entry.key) || extra.containsKey(entry.key)) {
      continue;
    }
    extra[entry.key] = _sanitizeExtraValue(entry.value);
  }
  return extra;
}

/// 扩展数值字段容错：数字字符串/空串/带单位文本都归一，
/// 不让 String 强转 num 抛错整页失败（爱丽丝 wordCount:''）。
num? extensionNumOrNull(Object? v) {
  if (v is num) return v;
  if (v is String) {
    final t = v.trim().replaceAll(',', '');
    if (t.isEmpty) return null;
    return num.tryParse(t) ??
        num.tryParse(RegExp(r'-?\d+(?:\.\d+)?').firstMatch(t)?.group(0) ?? '');
  }
  return null;
}

/// 最新章节文案归一化（batch95）：契约字段是 latest，但不少扩展
/// （含自带模板）返回 latestChapter / lastChapter /
/// latestChapterName / last_chapter_title 等别名，或对象形式
/// {title/name/chapterName/cname}。只认 latest 会把真实最新章节
/// 丢掉（换源抽屉第三行缺失或只剩被塞进 latest 的评分等非章节
/// 文案），对象/数字形式还会让 `as String?` 强转抛错整条丢弃。
/// 章节命名的别名优先于 latest（latest 可能被扩展挪作评分/集数），
/// 空串归一为 null（免得 merge 用空串盖掉真实值、各页显「最新：」）。
String? latestChapterText(Map<String, dynamic> json) {
  String? textOf(Object? v, {bool allowNum = false}) {
    if (v is String) {
      final t = v.trim();
      return t.isEmpty ? null : t;
    }
    if (allowNum && v is num) return '$v';
    if (v is Map) {
      for (final key in const [
        'title',
        'name',
        'chapterName',
        'cname',
        'text',
      ]) {
        final t = textOf(v[key]);
        if (t != null) return t;
      }
    }
    return null;
  }

  for (final key in const [
    'latestChapter',
    'lastChapter',
    'latestChapterName',
    'lastChapterName',
    'latestChapterTitle',
    'lastChapterTitle',
    'latest_chapter_title',
    'last_chapter_title',
    'latest_chapter',
    'last_chapter',
    'newChapter',
    'updateChapter',
  ]) {
    // 别名是数字多半是章节 id/章数，不是章名，不当文案显示。
    final t = textOf(json[key]);
    if (t != null) return t;
  }
  return textOf(json['latest'], allowNum: true);
}

/// 普通扩展 HTML 自定义区域（batch252）：扩展在详情/发现/搜索/
/// 目录/正文/面板返回 `htmlBlocks:[{id,html,height,baseUrl,
/// cookies,position,afterIndex}]`（或单个 `htmlBlock`），软件以
/// WebView 渲染该区域，扩展自己排版美化；区域内
/// `window.MoliBridge.request({action,...})` 与 `moli://` 链接
/// 回软件桥接（button.tap/openUrl/toast/copyText 等）。
/// height 缺省 240、钳制 40..1200；html 上限 512KB、最多 20 块。
class ExtensionHtmlBlock {
  const ExtensionHtmlBlock({
    this.id,
    required this.html,
    this.height = 240,
    this.baseUrl,
    this.cookies,
    this.position,
    this.afterIndex,
  });
  final String? id;
  final String html;
  final double height;
  final String? baseUrl;
  final String? cookies;

  /// start/end（正文文前/文后）；afterIndex 段后优先。
  final String? position;
  final int? afterIndex;

  static ExtensionHtmlBlock? tryFromJson(Object? raw) {
    if (raw is String) {
      final h = raw.trim();
      return h.isEmpty || h.length > 512 * 1024
          ? null
          : ExtensionHtmlBlock(html: h);
    }
    if (raw is! Map) return null;
    final m = raw.cast<dynamic, dynamic>();
    final h = '${m['html'] ?? m['content'] ?? ''}'.trim();
    if (h.isEmpty || h.length > 512 * 1024) return null;
    final pos = '${m['position'] ?? m['place'] ?? ''}'.trim().toLowerCase();
    return ExtensionHtmlBlock(
      id: _scalarText(m['id']),
      html: h,
      height: (extensionNumOrNull(m['height'])?.toDouble() ?? 240).clamp(
        40,
        1200,
      ),
      baseUrl: _scalarText(m['baseUrl'] ?? m['base_url']),
      cookies: _scalarText(m['cookies'] ?? m['cookie']),
      position: switch (pos) {
        'start' || 'before' || 'head' => 'start',
        'end' || 'after' || 'tail' => 'end',
        _ => null,
      },
      afterIndex: extensionNumOrNull(
        m['afterIndex'] ?? m['after'] ?? m['paragraphIndex'] ?? m['index'],
      )?.toInt(),
    );
  }

  static String? _scalarText(Object? v) {
    if (v == null || v is Map || v is List) return null;
    final t = '$v'.trim();
    return t.isEmpty ? null : t;
  }

  /// htmlBlocks 数组 / htmlBlock 单个 / 字符串，合并解析。
  static List<ExtensionHtmlBlock> parseList(Object? raw) {
    if (raw == null) return const [];
    if (raw is List) {
      return [
        for (final e in raw.take(20))
          if (tryFromJson(e) case final b?) b,
      ];
    }
    final one = tryFromJson(raw);
    return one == null ? const [] : [one];
  }

  /// 从返回对象取 htmlBlocks + htmlBlock 两键合并。
  static List<ExtensionHtmlBlock> ofMap(Map<dynamic, dynamic> m) => [
    ...parseList(m['htmlBlocks']),
    ...parseList(m['htmlBlock']),
  ].take(20).toList();

  Map<String, dynamic> toJson() => {
    if (id != null) 'id': id,
    'html': html,
    'height': height,
    if (baseUrl != null) 'baseUrl': baseUrl,
    if (cookies != null) 'cookies': cookies,
    if (position != null) 'position': position,
    if (afterIndex != null) 'afterIndex': afterIndex,
  };
}

class ExtensionItem {
  const ExtensionItem({
    required this.id,
    required this.title,
    this.author,
    this.cover,
    this.coverDecrypt,
    this.intro,
    this.kind,
    this.tags = const [],
    this.latest,
    this.wordCount,
    this.score,
    this.type,
    this.sourceId,
    this.sourceName,
    this.extra = const {},
    this.sections = const [],
    this.cards = const [],
    this.htmlBlocks = const [],
  });
  final String id;
  final String title;

  /// 条目内容类型（聚合/混合扩展自控搜索时逐条声明）：
  /// book/comic/audio/video。未声明时软件按子源 type 或
  /// 正文内容自动识别容器。
  final String? type;

  /// 聚合子源标记：条目来自哪个子源（软件扇出搜索时打标，
  /// 扩展也可自己声明）。id 已带 `sourceId::` 前缀防撞，
  /// 原始 id 在 extra.rawId，传回 JS 前软件还原。
  final String? sourceId;
  final String? sourceName;
  final String? author;
  final String? cover;

  /// 封面解密声明（batch196）：软件显示时才取图解密。
  final ExtensionImageDecrypt? coverDecrypt;
  final String? intro;
  final String? kind;

  /// 分类/标签（扩展 tags/tag/category/categories 归一化；详情页
  /// 居中胶囊显示，空则不显示不占位）。
  final List<String> tags;

  /// 最新章节文案（latest 及 latestChapter/lastChapter 等别名
  /// 归一化，见 [latestChapterText]；空串为 null）。
  final String? latest;
  final int? wordCount;
  final double? score;
  final Map<String, dynamic> extra;
  final List<ExtensionSection> sections;

  /// 详情页自定义卡片（batch249）：getDetail（或搜索/发现条目）
  /// 返回 `cards:[{id,type,title,subtitle,count,rating,
  /// actionLabel,buttonId/openUrl,items,components}]`，宝藏详情
  /// 与扩展详情同渲染（extension_detail_cards.dart）。
  /// type: reviews|rating|text|image|stats|components，
  /// 未知 type 带 components 按组件树渲染、带 items 按通用行。
  final List<ExtensionDetailCard> cards;

  /// 详情 HTML 自定义区域（batch252）：getDetail 返回
  /// htmlBlocks，详情页卡片后渲染，桥接点击同扩展+。
  final List<ExtensionHtmlBlock> htmlBlocks;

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
      author: json['author']?.toString(),
      cover: extensionCoverOf(json),
      coverDecrypt: extensionCoverDecryptOf(json),
      intro: json['intro']?.toString(),
      kind: kind is List ? kind.join(' · ') : kind as String?,
      tags: tags,
      latest: latestChapterText(json),
      wordCount: extensionNumOrNull(json['wordCount'])?.toInt(),
      score: extensionNumOrNull(json['score'])?.toDouble(),
      type: normalizeExtensionContentType(
        (json['type'] ??
                (json['extra'] is Map ? (json['extra'] as Map)['type'] : null))
            ?.toString(),
      ),
      sourceId:
          (json['sourceId'] ??
                  (json['extra'] is Map
                      ? (json['extra'] as Map)['sourceId']
                      : null))
              ?.toString(),
      sourceName:
          (json['sourceName'] ??
                  (json['extra'] is Map
                      ? (json['extra'] as Map)['sourceName']
                      : null))
              ?.toString(),
      // 顶层未知字段保留进 extra（extra 同名优先），已知契约
      // 字段与别名不重复塞。
      extra: _extraWithUnknownTopLevel(json, const {
        'id',
        'title',
        'author',
        'cover',
        'coverUrl',
        'cover_url',
        'image',
        'imageUrl',
        'poster',
        'pic',
        'thumbnail',
        'thumb',
        'img',
        'imgUrl',
        'coverDecrypt',
        'imageDecrypt',
        'decrypt',
        'intro',
        'kind',
        'tags',
        'tag',
        'categories',
        'category',
        'latest',
        'latestChapter',
        'lastChapter',
        'latestChapterName',
        'lastChapterName',
        'latestChapterTitle',
        'lastChapterTitle',
        'latest_chapter_title',
        'last_chapter_title',
        'latest_chapter',
        'last_chapter',
        'newChapter',
        'updateChapter',
        'wordCount',
        'score',
        'type',
        'sourceId',
        'sourceName',
        'sections',
        'cards',
        'detailCards',
        'htmlBlocks',
        'htmlBlock',
        'extra',
      }),
      sections: [
        for (final s
            in (json['sections'] is List ? json['sections'] as List : const []))
          if (s is Map)
            ExtensionSection(
              title: '${s['title'] ?? ''}',
              items: [
                for (final i
                    in (s['items'] is List ? s['items'] as List : const []))
                  if (ExtensionItem.tryFromJson(i) case final item?) item,
              ],
            ),
      ],
      cards: ExtensionDetailCard.parseList(
        json['cards'] ??
            json['detailCards'] ??
            (json['extra'] is Map ? (json['extra'] as Map)['cards'] : null),
      ),
      htmlBlocks: ExtensionHtmlBlock.ofMap(json),
    );
  }

  /// 注入扩展级图片解密默认（条目自己声明优先）。
  ExtensionItem withCoverDecrypt(ExtensionImageDecrypt? fallback) =>
      coverDecrypt != null || fallback == null
      ? this
      : ExtensionItem(
          id: id,
          title: title,
          author: author,
          cover: cover,
          coverDecrypt: fallback,
          intro: intro,
          kind: kind,
          tags: tags,
          latest: latest,
          wordCount: wordCount,
          score: score,
          type: type,
          sourceId: sourceId,
          sourceName: sourceName,
          extra: extra,
          sections: sections,
          cards: cards,
          htmlBlocks: htmlBlocks,
        );

  ExtensionItem merge(ExtensionItem other) => ExtensionItem(
    id: id,
    title: other.title.isEmpty ? title : other.title,
    author: other.author ?? author,
    cover: (other.cover != null && other.cover!.trim().isNotEmpty)
        ? other.cover
        : cover,
    coverDecrypt: other.coverDecrypt ?? coverDecrypt,
    intro: other.intro ?? intro,
    kind: other.kind ?? kind,
    tags: other.tags.isNotEmpty ? other.tags : tags,
    latest: other.latest ?? latest,
    wordCount: other.wordCount ?? wordCount,
    score: other.score ?? score,
    type: other.type ?? type,
    sourceId: other.sourceId ?? sourceId,
    sourceName: other.sourceName ?? sourceName,
    extra: {...extra, ...other.extra},
    sections: other.sections.isNotEmpty ? other.sections : sections,
    cards: other.cards.isNotEmpty ? other.cards : cards,
    htmlBlocks: other.htmlBlocks.isNotEmpty ? other.htmlBlocks : htmlBlocks,
  );

  /// 打子源标记：id 加 `sourceId::` 前缀（已带不重复），
  /// 原始 id 存 extra.rawId，type 未声明时用子源 type。
  ExtensionItem withSource(ExtensionSubSource source) {
    final prefix = '${source.id}::';
    return ExtensionItem(
      id: id.startsWith(prefix) ? id : '$prefix$id',
      title: title,
      author: author,
      cover: cover,
      coverDecrypt: coverDecrypt,
      intro: intro,
      kind: kind,
      tags: tags,
      latest: latest,
      wordCount: wordCount,
      score: score,
      type: type ?? source.type,
      sourceId: source.id,
      sourceName: source.name,
      extra: {
        ...extra,
        'sourceId': source.id,
        'sourceName': source.name,
        'rawId': extra['rawId'] ?? id,
      },
      sections: sections,
      cards: cards,
      htmlBlocks: htmlBlocks,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    if (author != null) 'author': author,
    if (cover != null) 'cover': cover,
    if (coverDecrypt != null) 'coverDecrypt': coverDecrypt!.toJson(),
    if (intro != null) 'intro': intro,
    if (kind != null) 'kind': kind,
    if (tags.isNotEmpty) 'tags': tags,
    if (latest != null) 'latest': latest,
    if (wordCount != null) 'wordCount': wordCount,
    if (score != null) 'score': score,
    if (type != null) 'type': type,
    if (sourceId != null) 'sourceId': sourceId,
    if (sourceName != null) 'sourceName': sourceName,
    if (cards.isNotEmpty) 'cards': [for (final c in cards) c.toJson()],
    if (htmlBlocks.isNotEmpty)
      'htmlBlocks': [for (final b in htmlBlocks) b.toJson()],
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

// ---- 详情页自定义卡片（batch249）----
// 契约（getDetail 返回的 Item 上，或搜索/发现条目直接带）：
// cards: [{
//   id, type: 'reviews'|'rating'|'text'|'image'|'stats'|'components',
//   title, subtitle, count, rating, text, image,
//   actionLabel, buttonId, openUrl,          // 卡片头/整卡动作
//   rateButtonId, rateOpenUrl,               // reviews 轻点评分动作
//   items: [{avatar, author, rating, likes, text, image, title,
//            subtitle, time, buttonId, openUrl}],
//   components: [{type:'text'|'image'|'stars'|'chips'|'button'|
//                 'divider'|'progress'|'stats'|'row'|'column', ...}],
// }]
// 解析全容错：字段类型写错只丢该字段/该条，不拖垮整页详情；
// 数量设上限防扩展误传巨型数组卡死详情页。未知字段进 extra
// 原样回传 toJson，扩展自有数据不丢。

String? _cardText(Object? v) {
  if (v == null || v is Map || v is List) return null;
  final t = '$v'.trim();
  return t.isEmpty ? null : t;
}

String? _cardFirstText(Map<dynamic, dynamic> m, List<String> keys) {
  for (final k in keys) {
    final t = _cardText(m[k]);
    if (t != null) return t;
  }
  return null;
}

/// count/likes 展示文案：数字按万/亿缩写，字符串原样。
String? formatCardCount(num? count, String? countText) {
  if (countText != null && countText.isNotEmpty) return countText;
  if (count == null) return null;
  final v = count.toDouble();
  String trim(double x) =>
      x.toStringAsFixed(1).replaceFirst(RegExp(r'\.0$'), '');
  if (v.abs() >= 100000000) return '${trim(v / 100000000)}亿';
  if (v.abs() >= 10000) return '${trim(v / 10000)}万';
  return v == v.roundToDouble() ? '${v.round()}' : trim(v);
}

/// 评分归一到 0..5 星：>5 视为十分制（9.2 → 4.6 星）。
double? cardStarsOf(double? rating) {
  if (rating == null || rating.isNaN) return null;
  final v = rating > 5 ? rating / 2 : rating;
  return v.clamp(0, 5).toDouble();
}

class ExtensionDetailCardItem {
  const ExtensionDetailCardItem({
    this.avatar,
    this.author,
    this.rating,
    this.likes,
    this.likesText,
    this.text,
    this.image,
    this.title,
    this.subtitle,
    this.time,
    this.buttonId,
    this.openUrl,
    this.extra = const {},
  });
  final String? avatar;
  final String? author;
  final double? rating;
  final num? likes;
  final String? likesText;
  final String? text;
  final String? image;
  final String? title;
  final String? subtitle;
  final String? time;
  final String? buttonId;
  final String? openUrl;
  final Map<String, dynamic> extra;

  String? get likesLabel => formatCardCount(likes, likesText);

  static const _known = {
    'avatar',
    'author',
    'name',
    'nickname',
    'rating',
    'score',
    'stars',
    'likes',
    'likeCount',
    'like',
    'text',
    'content',
    'comment',
    'body',
    'image',
    'cover',
    'pic',
    'title',
    'subtitle',
    'time',
    'date',
    'buttonId',
    'openUrl',
    'url',
  };

  static ExtensionDetailCardItem? tryFromJson(Object? raw) {
    if (raw is String) {
      final t = raw.trim();
      return t.isEmpty ? null : ExtensionDetailCardItem(text: t);
    }
    if (raw is! Map) return null;
    final m = raw.cast<dynamic, dynamic>();
    final likesRaw = m['likes'] ?? m['likeCount'] ?? m['like'];
    final item = ExtensionDetailCardItem(
      avatar: _cardFirstText(m, ['avatar', 'avatarUrl', 'head', 'icon']),
      author: _cardFirstText(m, ['author', 'name', 'nickname', 'user']),
      rating: extensionNumOrNull(m['rating'] ?? m['score'] ?? m['stars'])
          ?.toDouble(),
      likes: likesRaw is num ? likesRaw : null,
      likesText: likesRaw is String ? _cardText(likesRaw) : null,
      text: _cardFirstText(m, ['text', 'content', 'comment', 'body']),
      image: _cardFirstText(m, ['image', 'cover', 'pic', 'img']),
      title: _cardText(m['title']),
      subtitle: _cardText(m['subtitle']),
      time: _cardFirstText(m, ['time', 'date', 'createdAt']),
      buttonId: _cardText(m['buttonId']),
      openUrl: _cardFirstText(m, ['openUrl', 'url']),
      extra: {
        for (final e in m.entries)
          if (!_known.contains('${e.key}')) '${e.key}': e.value,
      },
    );
    final empty =
        item.avatar == null &&
        item.author == null &&
        item.text == null &&
        item.image == null &&
        item.title == null &&
        item.subtitle == null;
    return empty ? null : item;
  }

  static List<ExtensionDetailCardItem> parseStats(Object? raw) {
    if (raw is Map) {
      // {阅读: '12万', 收藏: 3400} 键值形态。
      return [
        for (final e in raw.entries.take(12))
          ExtensionDetailCardItem(
            title: '${e.key}',
            text: _cardText(e.value) ?? '${e.value}',
          ),
      ];
    }
    if (raw is! List) return const [];
    return [
      for (final e in raw.take(12))
        if (e is Map)
          ExtensionDetailCardItem(
            title: _cardFirstText(e.cast<dynamic, dynamic>(), [
              'label',
              'title',
              'name',
            ]),
            text: _cardFirstText(e.cast<dynamic, dynamic>(), [
              'value',
              'count',
              'text',
            ]),
          )
        else if (_cardText(e) case final t?)
          ExtensionDetailCardItem(text: t),
    ].where((s) => s.title != null || s.text != null).toList();
  }

  Map<String, dynamic> toJson() => {
    ...extra,
    if (avatar != null) 'avatar': avatar,
    if (author != null) 'author': author,
    if (rating != null) 'rating': rating,
    if (likesText != null)
      'likes': likesText
    else if (likes != null)
      'likes': likes,
    if (text != null) 'text': text,
    if (image != null) 'image': image,
    if (title != null) 'title': title,
    if (subtitle != null) 'subtitle': subtitle,
    if (time != null) 'time': time,
    if (buttonId != null) 'buttonId': buttonId,
    if (openUrl != null) 'openUrl': openUrl,
  };
}

/// 组件树节点：type 决定渲染，字段按 type 取用，未知 type
/// 有 children/components 时按 column 渲染子节点，否则忽略。
class ExtensionDetailCardComponent {
  const ExtensionDetailCardComponent({
    required this.type,
    this.text,
    this.title,
    this.subtitle,
    this.label,
    this.value,
    this.image,
    this.rating,
    this.chips = const [],
    this.buttonId,
    this.openUrl,
    this.actionLabel,
    this.progress,
    this.stats = const [],
    this.children = const [],
    this.align,
    this.fontSize,
    this.bold,
    this.color,
    this.height,
    this.aspectRatio,
    this.extra = const {},
  });
  final String type;
  final String? text;
  final String? title;
  final String? subtitle;
  final String? label;
  final String? value;
  final String? image;
  final double? rating;
  final List<String> chips;
  final String? buttonId;
  final String? openUrl;
  final String? actionLabel;

  /// 0..1（>1 视为百分数，如 72 → 0.72）。
  final double? progress;

  /// stats 组件的数据行（复用 item：title=标签，text/value=值）。
  final List<ExtensionDetailCardItem> stats;
  final List<ExtensionDetailCardComponent> children;

  /// left|center|right。
  final String? align;
  final double? fontSize;
  final bool? bold;

  /// #RRGGBB / #AARRGGBB，解析失败忽略用主题色。
  final String? color;
  final double? height;
  final double? aspectRatio;
  final Map<String, dynamic> extra;

  static const _known = {
    'type',
    'text',
    'content',
    'title',
    'subtitle',
    'label',
    'value',
    'image',
    'avatar',
    'url',
    'src',
    'rating',
    'score',
    'stars',
    'chips',
    'tags',
    'items',
    'buttonId',
    'openUrl',
    'actionLabel',
    'progress',
    'percent',
    'stats',
    'children',
    'components',
    'align',
    'fontSize',
    'size',
    'bold',
    'color',
    'height',
    'aspectRatio',
  };

  static ExtensionDetailCardComponent? tryFromJson(
    Object? raw, {
    int depth = 0,
  }) {
    if (raw is String) {
      final t = raw.trim();
      return t.isEmpty
          ? null
          : ExtensionDetailCardComponent(type: 'text', text: t);
    }
    if (raw is! Map || depth > 4) return null;
    final m = raw.cast<dynamic, dynamic>();
    final type = (_cardText(m['type']) ?? 'text').toLowerCase();
    List<String> chipsOf(Object? v) {
      if (v is List) {
        return [
          for (final e in v.take(24))
            if (e is Map)
              ?_cardFirstText(e.cast<dynamic, dynamic>(), [
                'label',
                'title',
                'text',
                'name',
              ])
            else
              ?_cardText(e),
        ];
      }
      final t = _cardText(v);
      return t == null ? const [] : [t];
    }

    final progressRaw = extensionNumOrNull(m['progress'] ?? m['percent']);
    return ExtensionDetailCardComponent(
      type: type,
      text: _cardFirstText(m, ['text', 'content', 'body']),
      title: _cardText(m['title']),
      subtitle: _cardText(m['subtitle']),
      label: _cardText(m['label']),
      value: _cardFirstText(m, ['value', 'count']),
      image: _cardFirstText(m, ['image', 'avatar', 'src', 'pic', 'cover']),
      rating: extensionNumOrNull(m['rating'] ?? m['score'] ?? m['stars'])
          ?.toDouble(),
      chips: chipsOf(
        m['chips'] ?? m['tags'] ?? (type == 'chips' ? m['items'] : null),
      ),
      buttonId: _cardText(m['buttonId']),
      openUrl:
          _cardText(m['openUrl']) ??
          (type == 'button' || type == 'image' ? _cardText(m['url']) : null),
      actionLabel: _cardFirstText(m, ['actionLabel', 'buttonLabel']),
      progress: progressRaw == null
          ? null
          : (progressRaw > 1 ? progressRaw / 100 : progressRaw.toDouble())
                .clamp(0, 1)
                .toDouble(),
      stats: type == 'stats'
          ? ExtensionDetailCardItem.parseStats(m['stats'] ?? m['items'])
          : const [],
      children: parseList(m['children'] ?? m['components'], depth: depth + 1),
      align: _cardText(m['align'])?.toLowerCase(),
      fontSize: extensionNumOrNull(m['fontSize'] ?? m['size'])?.toDouble(),
      bold: m['bold'] is bool ? m['bold'] as bool : null,
      color: _cardText(m['color']),
      height: extensionNumOrNull(m['height'])?.toDouble(),
      aspectRatio: extensionNumOrNull(m['aspectRatio'])?.toDouble(),
      extra: {
        for (final e in m.entries)
          if (!_known.contains('${e.key}')) '${e.key}': e.value,
      },
    );
  }

  static List<ExtensionDetailCardComponent> parseList(
    Object? raw, {
    int depth = 0,
  }) {
    if (raw is! List) return const [];
    return [
      for (final e in raw.take(100))
        if (tryFromJson(e, depth: depth) case final c?) c,
    ];
  }

  Map<String, dynamic> toJson() => {
    ...extra,
    'type': type,
    if (text != null) 'text': text,
    if (title != null) 'title': title,
    if (subtitle != null) 'subtitle': subtitle,
    if (label != null) 'label': label,
    if (value != null) 'value': value,
    if (image != null) 'image': image,
    if (rating != null) 'rating': rating,
    if (chips.isNotEmpty) 'chips': chips,
    if (buttonId != null) 'buttonId': buttonId,
    if (openUrl != null) 'openUrl': openUrl,
    if (actionLabel != null) 'actionLabel': actionLabel,
    if (progress != null) 'progress': progress,
    if (stats.isNotEmpty) 'stats': [for (final s in stats) s.toJson()],
    if (children.isNotEmpty) 'children': [for (final c in children) c.toJson()],
    if (align != null) 'align': align,
    if (fontSize != null) 'fontSize': fontSize,
    if (bold != null) 'bold': bold,
    if (color != null) 'color': color,
    if (height != null) 'height': height,
    if (aspectRatio != null) 'aspectRatio': aspectRatio,
  };
}

class ExtensionDetailCard {
  const ExtensionDetailCard({
    this.id,
    required this.type,
    this.title,
    this.subtitle,
    this.count,
    this.countText,
    this.rating,
    this.text,
    this.image,
    this.actionLabel,
    this.buttonId,
    this.openUrl,
    this.rateButtonId,
    this.rateOpenUrl,
    this.background,
    this.color,
    this.radius,
    this.items = const [],
    this.components = const [],
    this.extra = const {},
  });
  final String? id;

  /// reviews|rating|text|image|stats|components（未知按
  /// components/items 兜底渲染，不丢卡）。
  final String type;
  final String? title;
  final String? subtitle;
  final num? count;
  final String? countText;
  final double? rating;
  final String? text;
  final String? image;
  final String? actionLabel;
  final String? buttonId;
  final String? openUrl;

  /// reviews「轻点评分」动作：点星 emit button.tap
  /// ctx 带 cardId+rating；未声明只本地亮星。
  final String? rateButtonId;
  final String? rateOpenUrl;

  /// 卡片自定义样式：background 卡底色、color 标题色、
  /// radius 圆角（0..32）；未声明走软件主题。颜色写法同面板
  /// （色名/#RGB/#RRGGBB/#AARRGGBB/rgb()/rgba()）。
  final String? background;
  final String? color;
  final double? radius;
  final List<ExtensionDetailCardItem> items;
  final List<ExtensionDetailCardComponent> components;
  final Map<String, dynamic> extra;

  String? get countLabel => formatCardCount(count, countText);
  bool get hasAction => buttonId != null || openUrl != null;

  static const _known = {
    'id',
    'type',
    'title',
    'subtitle',
    'count',
    'total',
    'rating',
    'score',
    'text',
    'content',
    'body',
    'image',
    'cover',
    'actionLabel',
    'buttonLabel',
    'buttonId',
    'openUrl',
    'url',
    'rateButtonId',
    'ratingButtonId',
    'rateOpenUrl',
    'background',
    'color',
    'radius',
    'items',
    'components',
    'stats',
  };

  static ExtensionDetailCard? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final m = raw.cast<dynamic, dynamic>();
    final components = ExtensionDetailCardComponent.parseList(m['components']);
    var items = <ExtensionDetailCardItem>[
      if (m['items'] is List)
        for (final e in (m['items'] as List).take(30))
          if (ExtensionDetailCardItem.tryFromJson(e) case final i?) i,
    ];
    final type =
        (_cardText(m['type']) ??
                (components.isNotEmpty ? 'components' : 'text'))
            .toLowerCase();
    // stats 卡可直接给 stats 字段（数组或键值对象）。
    if (type == 'stats' && items.isEmpty && m['stats'] != null) {
      items = ExtensionDetailCardItem.parseStats(m['stats']);
    }
    final countRaw = m['count'] ?? m['total'];
    final card = ExtensionDetailCard(
      id: _cardText(m['id']),
      type: type,
      title: _cardText(m['title']),
      subtitle: _cardText(m['subtitle']),
      count: countRaw is num ? countRaw : null,
      countText: countRaw is String ? _cardText(countRaw) : null,
      rating: extensionNumOrNull(m['rating'] ?? m['score'])?.toDouble(),
      text: _cardFirstText(m, ['text', 'content', 'body']),
      image: _cardFirstText(m, ['image', 'cover', 'pic']),
      actionLabel: _cardFirstText(m, ['actionLabel', 'buttonLabel']),
      buttonId: _cardText(m['buttonId']),
      openUrl: _cardFirstText(m, ['openUrl', 'url']),
      rateButtonId: _cardFirstText(m, ['rateButtonId', 'ratingButtonId']),
      rateOpenUrl: _cardText(m['rateOpenUrl']),
      background: _cardText(m['background']),
      color: _cardText(m['color']),
      radius: extensionNumOrNull(m['radius'])?.toDouble().clamp(0, 32),
      items: items,
      components: components,
      extra: {
        for (final e in m.entries)
          if (!_known.contains('${e.key}')) '${e.key}': e.value,
      },
    );
    // 全空卡不渲染不占位（只给 type 的空壳多半是扩展占位）。
    final empty =
        card.title == null &&
        card.subtitle == null &&
        card.text == null &&
        card.image == null &&
        card.rating == null &&
        card.items.isEmpty &&
        card.components.isEmpty &&
        !card.hasAction;
    return empty ? null : card;
  }

  static List<ExtensionDetailCard> parseList(Object? raw) {
    if (raw is! List) return const [];
    return [
      for (final e in raw.take(20))
        if (tryFromJson(e) case final c?) c,
    ];
  }

  Map<String, dynamic> toJson() => {
    ...extra,
    if (id != null) 'id': id,
    'type': type,
    if (title != null) 'title': title,
    if (subtitle != null) 'subtitle': subtitle,
    if (countText != null)
      'count': countText
    else if (count != null)
      'count': count,
    if (rating != null) 'rating': rating,
    if (text != null) 'text': text,
    if (image != null) 'image': image,
    if (actionLabel != null) 'actionLabel': actionLabel,
    if (buttonId != null) 'buttonId': buttonId,
    if (openUrl != null) 'openUrl': openUrl,
    if (rateButtonId != null) 'rateButtonId': rateButtonId,
    if (rateOpenUrl != null) 'rateOpenUrl': rateOpenUrl,
    if (background != null) 'background': background,
    if (color != null) 'color': color,
    if (radius != null) 'radius': radius,
    if (items.isNotEmpty) 'items': [for (final i in items) i.toJson()],
    if (components.isNotEmpty)
      'components': [for (final c in components) c.toJson()],
  };
}

class ExtensionChapter {
  const ExtensionChapter({
    required this.id,
    required this.title,
    this.isVolume = false,
    this.isVip = false,
    this.updateTime,
    this.wordCount,
    this.subtitle,
    this.duration,
    this.volumeName,
    this.volumeCover,
    this.extra = const {},
  });
  final String id;
  final String title;
  final bool isVolume;
  final bool isVip;
  final String? updateTime;

  /// 章节字数（batch244）：顶层 wordCount 或 extra.wordCount，
  /// 目录小字与阅读进度用；不拼进标题。
  final int? wordCount;

  /// 目录小字（batch244）：扩展自声明的标题下方小字，顶层
  /// subtitle 或 extra.subtitle；未声明时软件按字数/时间/时长拼。
  final String? subtitle;

  /// 所属卷名（batch106）：扩展在章节上声明 volumeName/volume
  /// （或 extra.volumeName）时，软件在卷名变化处自动插入卷行，
  /// 目录分卷显示、阅读器出卷扉页。扩展也可直接返回
  /// {isVolume:true,title:卷名} 卷行。
  final String? volumeName;

  /// 卷首图 URL（batch108）：卷行声明 volumeCover/cover/image
  /// （或 extra.volumeCover）时，阅读器卷扉页全屏显示该图；
  /// 也可由卷行 getContent 返回 {volumeCover} 现取。
  final String? volumeCover;

  /// 音频章节时长（秒），目录显示用；extra.duration 亦可。
  final double? duration;
  final Map<String, dynamic> extra;

  /// 目录小字（batch244）：自声明优先；否则字数 · 更新时间 ·
  /// 时长按有的拼，无可拼返回 null（目录不占高）。
  String? get tocSubtitle {
    final own = subtitle?.trim();
    if (own != null && own.isNotEmpty) return own;
    final parts = <String>[
      if (wordCount != null && wordCount! > 0) '$wordCount字',
      if (updateTime != null && updateTime!.trim().isNotEmpty)
        updateTime!.trim(),
      if (duration != null && duration! > 0) _durationText(duration!),
    ];
    return parts.isEmpty ? null : parts.join(' · ');
  }

  static String _durationText(double seconds) {
    final total = seconds.round();
    final h = total ~/ 3600;
    final m = (total % 3600) ~/ 60;
    final s = total % 60;
    String two(int v) => v.toString().padLeft(2, '0');
    return h > 0 ? '$h:${two(m)}:${two(s)}' : '$m:${two(s)}';
  }

  static String? _scalarText(Object? value) {
    if (value == null || value is Map || value is List) return null;
    final text = '$value'.trim();
    return text.isEmpty ? null : text;
  }

  static ExtensionChapter? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final json = raw.cast<String, dynamic>();
    if (!_isScalar(json['id']) || !_isScalar(json['title'])) return null;
    final extraMap = json['extra'] is Map
        ? (json['extra'] as Map).cast<String, dynamic>()
        : const <String, dynamic>{};
    final volumeName =
        (json['volumeName'] ??
                json['volume'] ??
                extraMap['volumeName'] ??
                extraMap['volume'])
            ?.toString()
            .trim();
    final volumeCover =
        (json['volumeCover'] ??
                json['volumeCoverUrl'] ??
                extraMap['volumeCover'] ??
                extraMap['volumeCoverUrl'] ??
                ((json['isVolume'] == true || json['kind'] == 'volume')
                    ? (json['cover'] ?? json['image'] ?? extraMap['cover'])
                    : null))
            ?.toString()
            .trim();
    return ExtensionChapter(
      id: '${json['id']}',
      title: '${json['title']}',
      isVolume:
          json['isVolume'] == true ||
          json['volume'] == true ||
          json['kind'] == 'volume' ||
          json['type'] == 'volume',
      isVip: json['isVip'] == true,
      volumeName: (volumeName == null || volumeName.isEmpty)
          ? null
          : volumeName,
      volumeCover: (volumeCover == null || volumeCover.isEmpty)
          ? null
          : volumeCover,
      updateTime: _scalarText(json['updateTime'] ?? extraMap['updateTime']),
      wordCount: extensionNumOrNull(json['wordCount'] ?? extraMap['wordCount'])
          ?.toInt(),
      subtitle: _scalarText(json['subtitle'] ?? extraMap['subtitle']),
      duration: extensionNumOrNull(json['duration'] ?? extraMap['duration'])
          ?.toDouble(),
      // 顶层未知字段保留进 extra（extra 同名优先）。
      extra: _extraWithUnknownTopLevel(json, const {
        'id',
        'title',
        'isVolume',
        'isVip',
        'volumeName',
        'volume',
        'volumeCover',
        'volumeCoverUrl',
        'cover',
        'image',
        'kind',
        'type',
        'updateTime',
        'wordCount',
        'subtitle',
        'duration',
        'extra',
      }),
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'isVolume': isVolume,
    'isVip': isVip,
    if (updateTime != null) 'updateTime': updateTime,
    if (wordCount != null) 'wordCount': wordCount,
    if (subtitle != null) 'subtitle': subtitle,
    if (duration != null) 'duration': duration,
    if (volumeName != null) 'volumeName': volumeName,
    if (volumeCover != null) 'volumeCover': volumeCover,
    'extra': extra,
  };
}

/// 目录分卷（batch106）：章节带 volumeName 且卷名变化时，在该章
/// 前插入卷行（isVolume，目录显示卷名、阅读器卷扉页、不计章数）。
/// 扩展已自己返回卷行时不重复插；无卷名目录原样返回。
List<ExtensionChapter> withVolumeRows(List<ExtensionChapter> chapters) {
  if (!chapters.any((c) => !c.isVolume && c.volumeName != null)) {
    return chapters;
  }
  final out = <ExtensionChapter>[];
  String? current;
  for (final chapter in chapters) {
    if (chapter.isVolume) {
      current = chapter.title.trim();
      out.add(chapter);
      continue;
    }
    final volume = chapter.volumeName?.trim();
    if (volume != null && volume.isNotEmpty && volume != current) {
      current = volume;
      out.add(
        ExtensionChapter(
          id: 'volume:$volume',
          title: volume,
          isVolume: true,
          volumeName: volume,
          volumeCover: chapter.volumeCover,
          extra: {
            // 卷首章就是触发插卷行的这一章：默认声明可现取
            // 卷首图，扩展不必在每章 extra 里重复写 firstChapterId
            // （batch113：没写时卷扉页取不到图、只剩卷名）。
            'firstChapterId': chapter.extra['firstChapterId'] ?? chapter.id,
            'firstChapterTitle':
                chapter.extra['firstChapterTitle'] ?? chapter.title,
          },
        ),
      );
    }
    out.add(chapter);
  }
  return out;
}

/// 已安装扩展：config + 脚本原文 + 启停状态。
class InstalledExtension {
  const InstalledExtension({
    required this.config,
    required this.script,
    this.enabled = true,
    this.installedAt = 0,
    this.locked = false,
  });
  final ExtensionConfig config;
  final String script;
  final bool enabled;
  final int installedAt;

  /// 锁定（batch255）：同 id 覆盖导入/更新不生效，防手滑冲掉调好的扩展。
  final bool locked;

  InstalledExtension copyWith({bool? enabled, bool? locked}) =>
      InstalledExtension(
        config: config,
        script: script,
        enabled: enabled ?? this.enabled,
        installedAt: installedAt,
        locked: locked ?? this.locked,
      );

  Map<String, dynamic> toJson() => {
    'config': config.toJson(),
    'script': script,
    'enabled': enabled,
    'installedAt': installedAt,
    if (locked) 'locked': true,
  };

  static InstalledExtension fromJson(Map<String, dynamic> json) =>
      InstalledExtension(
        config: ExtensionConfig.fromJson(
          (json['config'] as Map).cast<String, dynamic>(),
        ),
        script: '${json['script'] ?? ''}',
        enabled: json['enabled'] != false,
        installedAt: (json['installedAt'] as num?)?.toInt() ?? 0,
        locked: json['locked'] == true,
      );
}

/// 漫画一页图片：url + 可选请求头（Referer/UA/Cookie 等，
/// 软件经扩展 fetch 拉取，自动带本源 Cookie 与默认 UA，
/// headers 显式值优先）。
class ComicImage {
  const ComicImage({required this.url, this.headers = const {}, this.decrypt});
  final String url;
  final Map<String, String> headers;

  /// 图片解密声明（batch196）：翻到该页才取图解密。
  final ExtensionImageDecrypt? decrypt;

  Map<String, dynamic> toJson() => {
    'url': url,
    if (headers.isNotEmpty) 'headers': headers,
    if (decrypt != null) 'decrypt': decrypt!.toJson(),
  };

  static ComicImage? tryFromJson(Object? raw, {Uri? base}) {
    String? url;
    var headers = const <String, String>{};
    ExtensionImageDecrypt? decrypt;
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
      decrypt = ExtensionImageDecrypt.tryParse(
        json['decrypt'] ?? json['imageDecrypt'],
      );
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
    return ComicImage(url: url, headers: headers, decrypt: decrypt);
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
  ExtensionImageDecrypt? sharedDecrypt;
  if (value is Map) {
    sharedDecrypt = ExtensionImageDecrypt.tryParse(
      value['imageDecrypt'] ?? value['decrypt'],
    );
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
    if (image != null) {
      images.add(
        image.decrypt != null || sharedDecrypt == null
            ? image
            : ComicImage(
                url: image.url,
                headers: image.headers,
                decrypt: sharedDecrypt,
              ),
      );
    }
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
    // batch214 解析优化：常见形态 text 已是 String、mode 已是
    // 小写枚举，免字符串插值与 toLowerCase 分配；非标准
    // 类型仍走原插值路径，结果与旧实现一致。
    final rawText = j['text'] ?? j['content'] ?? j['message'] ?? '';
    final text = (rawText is String ? rawText : '$rawText').trim();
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
    final rawMode = j['mode'] ?? j['type'] ?? 'scroll';
    final mode = switch (rawMode) {
      'top' || '5' => 'top',
      'bottom' || '4' => 'bottom',
      'scroll' || '1' => 'scroll',
      _ => switch ('$rawMode'.toLowerCase()) {
        'top' || '5' => 'top',
        'bottom' || '4' => 'bottom',
        _ => 'scroll',
      },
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
  // batch214：弹幕包绝大多数已按时间升序，跟踪单调性，
  // 已有序跳过整表 sort（乱序仍排序，结果不变）。
  var ordered = true;
  var lastMs = -1;
  void add(DanmakuItem item) {
    final ms = item.time.inMilliseconds;
    if (ms < lastMs) ordered = false;
    lastMs = ms;
    items.add(item);
  }

  void addAll(Iterable<Object?> list) {
    for (final e in list) {
      final item = DanmakuItem.tryFromJson(e);
      if (item != null) add(item);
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
    // B站 XML 弹幕。batch214：只取秒/模式/颜色三段，
    // 手工切逗号免 split 整表分配；无实体时免三次
    // replaceAll 全文扫描。字段缺失语义与旧 split 一致。
    final re = RegExp(r'<d\s+p="([^"]*)"[^>]*>([^<]*)</d>');
    for (final m in re.allMatches(text)) {
      final attrs = m.group(1)!;
      final c1 = attrs.indexOf(',');
      final sec = double.tryParse(c1 < 0 ? attrs : attrs.substring(0, c1)) ?? 0;
      var modeNum = '1';
      int? colorNum;
      if (c1 >= 0) {
        final c2 = attrs.indexOf(',', c1 + 1);
        modeNum =
            (c2 < 0 ? attrs.substring(c1 + 1) : attrs.substring(c1 + 1, c2))
                .trim();
        if (c2 >= 0) {
          final c3 = attrs.indexOf(',', c2 + 1);
          if (c3 >= 0) {
            final c4 = attrs.indexOf(',', c3 + 1);
            colorNum = int.tryParse(
              (c4 < 0 ? attrs.substring(c3 + 1) : attrs.substring(c3 + 1, c4))
                  .trim(),
            );
          }
        }
      }
      var content = m.group(2)!;
      if (content.contains('&')) {
        content = content
            .replaceAll('&lt;', '<')
            .replaceAll('&gt;', '>')
            .replaceAll('&amp;', '&');
      }
      content = content.trim();
      if (content.isEmpty) continue;
      add(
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
  if (!ordered) items.sort((a, b) => a.time.compareTo(b.time));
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
