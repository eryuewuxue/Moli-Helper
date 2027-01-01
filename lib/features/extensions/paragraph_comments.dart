import 'dart:convert';

import '../../core/content_block.dart';

/// 段评气泡契约（书籍型扩展）：
/// `getContent` 返回
/// `{text, paragraphComments:[{index,count,id?,url?,comments?,open?}]}`，
/// 或 `{paragraphs:[{text,count?,id?,url?,comments?,open?}]}`。
/// 软件只负责在对应段落末尾渲染气泡（💬+数量），打开方式由扩展声明，
/// 软件不替扩展猜：
/// - `url`/`href` 只是传给扩展的数据地址，单独出现**不**跳浏览器；
/// - 条目带 `comments`，或点击时扩展 `getParagraphComments(...)` /
///   `paragraphComment.tap` 事件返回评论数组/`{comments:[...]}`
///   → 原生评论抽屉；
/// - 只有扩展显式声明 `openUrl`、`open:{mode:"browser",url}` 或
///   `open:"browser"`（此时 url 为目标），点击才进内置浏览器；
/// - 声明 `open:"drawer"`+`openUrl`（batch177，光遇段评/短评页）：
///   评论网页在阅读器抽屉里打开，不跳整页浏览器；
/// - 抽屉内容由扩展控制、软件只提供容器：条目/点击返回
///   `open:{mode:"drawer",html:"…"}` 或 `{drawerHtml:"…"}`，
///   扩展自己的 HTML 在抽屉里渲染，软件不套评论列表格式；
/// - 扩展也可返回 `{toast|message}`、`{copyText,message?}` 或
///   `{preventDefault:true}`/`open:"none"`，分别提示、复制或不打开。
/// index 为正文段落序号（按换行切分、去空段后从 0 计）。
/// 气泡样式由扩展声明 `style`（batch174）：bubble=💬数量（默认）、
/// pill=〔数量条〕、plain=数量条、icon=💬、dot=●数量；
/// 也认中文名 气泡/胶囊/纯文字/图标/圆点。未知值回退 bubble。

enum ParagraphCommentOpenMode {
  unspecified,
  comments,
  browser,
  drawer,
  custom,
  none,
}

enum ParagraphCommentStyle { bubble, pill, plain, icon, dot }

ParagraphCommentStyle paragraphCommentStyleOf(dynamic raw) {
  final value = '${raw ?? ''}'.trim().toLowerCase();
  return switch (value) {
    'pill' || 'capsule' || '胶囊' => ParagraphCommentStyle.pill,
    'plain' || 'text' || '纯文字' || '文字' => ParagraphCommentStyle.plain,
    'icon' || '图标' => ParagraphCommentStyle.icon,
    'dot' || '圆点' => ParagraphCommentStyle.dot,
    _ => ParagraphCommentStyle.bubble,
  };
}

String? _paragraphCommentStyleName(ParagraphCommentStyle style) =>
    style == ParagraphCommentStyle.bubble ? null : style.name;

/// 气泡后缀文字（样式由扩展声明，软件只渲染）。
String paragraphCommentBubbleLabel(ParagraphCommentRef ref) {
  final count = formatParagraphCommentCount(ref.count);
  return switch (ref.style) {
    ParagraphCommentStyle.bubble => '💬$count',
    ParagraphCommentStyle.pill => '〔$count条〕',
    ParagraphCommentStyle.plain => '$count条',
    ParagraphCommentStyle.icon => '💬',
    ParagraphCommentStyle.dot => '●$count',
  };
}

ParagraphCommentOpenMode paragraphCommentOpenModeOf(dynamic raw) {
  final value = '${raw ?? ''}'.trim().toLowerCase();
  return switch (value) {
    'comments' ||
    'comment' ||
    'sheet' ||
    'native' => ParagraphCommentOpenMode.comments,
    'drawer' ||
    'websheet' ||
    'sheetweb' ||
    'webdrawer' => ParagraphCommentOpenMode.drawer,
    'browser' ||
    'webview' ||
    'openurl' ||
    'open_url' ||
    'web' => ParagraphCommentOpenMode.browser,
    'custom' || 'event' || 'handler' => ParagraphCommentOpenMode.custom,
    'none' ||
    'noop' ||
    'preventdefault' ||
    'prevent_default' => ParagraphCommentOpenMode.none,
    _ => ParagraphCommentOpenMode.unspecified,
  };
}

String? _paragraphCommentOpenModeName(ParagraphCommentOpenMode mode) =>
    switch (mode) {
      ParagraphCommentOpenMode.unspecified => null,
      ParagraphCommentOpenMode.comments => 'comments',
      ParagraphCommentOpenMode.browser => 'browser',
      ParagraphCommentOpenMode.drawer => 'drawer',
      ParagraphCommentOpenMode.custom => 'custom',
      ParagraphCommentOpenMode.none => 'none',
    };

/// 评论者徽章/头衔（batch195）：等级、VIP、作家、粉丝称号等，
/// 扩展给 label 即可，icon/color 可选。
class ParagraphCommentBadge {
  const ParagraphCommentBadge({required this.label, this.icon, this.color});
  final String label;
  final String? icon;
  final String? color;

  Map<String, dynamic> toJson() => {
    'label': label,
    if (icon != null) 'icon': icon,
    if (color != null) 'color': color,
  };
}

class ParagraphComment {
  const ParagraphComment({
    required this.author,
    required this.text,
    this.id,
    this.likes,
    this.time,
    this.avatar,
    this.images = const [],
    this.emojis = const {},
    this.replies = const [],
    this.replyCount,
    this.replyTo,
    this.level,
    this.badges = const [],
    this.location,
    this.floor,
    this.views,
    this.pinned = false,
    this.signature,
  });
  final String author;
  final String text;
  final String? id;
  final int? likes;
  final String? time;
  final String? avatar;

  /// 评论图片（batch195）：扩展 `images:[url|{url}]`，软件网格
  /// 显示、点开大图；旧 `[图片] url` 文本也归一到这里。
  final List<String> images;

  /// 自定义 emoji：`emojis:{名字:url}` 或 `[{name,url}]`，
  /// 正文里的 `[名字]` 渲染成行内小图；Unicode emoji 原样显示。
  final Map<String, String> emojis;

  /// 楼中楼回复（内联）；[replyCount] 为总数，大于内联数时
  /// 点「查看回复」由软件再向扩展取（getParagraphReplies）。
  final List<ParagraphComment> replies;
  final int? replyCount;

  /// 回复对象昵称（「回复 @x」）。
  final String? replyTo;

  /// 等级文案（如 `Lv.12`/`粉丝榜 36`），扩展原样给。
  final String? level;

  /// 头衔徽章（VIP/作家/粉丝称号…）。
  final List<ParagraphCommentBadge> badges;

  /// 属地/来源、楼层、浏览量、置顶、个性签名：有就显示。
  final String? location;
  final String? floor;
  final int? views;
  final bool pinned;
  final String? signature;

  Map<String, dynamic> toJson() => {
    'author': author,
    'text': text,
    if (id != null) 'id': id,
    if (likes != null) 'likes': likes,
    if (time != null) 'time': time,
    if (avatar != null) 'avatar': avatar,
    if (images.isNotEmpty) 'images': images,
    if (emojis.isNotEmpty) 'emojis': emojis,
    if (replies.isNotEmpty) 'replies': [for (final r in replies) r.toJson()],
    if (replyCount != null) 'replyCount': replyCount,
    if (replyTo != null) 'replyTo': replyTo,
    if (level != null) 'level': level,
    if (badges.isNotEmpty) 'badges': [for (final b in badges) b.toJson()],
    if (location != null) 'location': location,
    if (floor != null) 'floor': floor,
    if (views != null) 'views': views,
    if (pinned) 'pinned': true,
    if (signature != null) 'signature': signature,
  };
}

class ParagraphCommentRef {
  const ParagraphCommentRef({
    required this.index,
    required this.count,
    this.id,
    this.url,
    this.comments = const [],
    this.openMode = ParagraphCommentOpenMode.unspecified,
    this.openUrl,
    this.cookies,
    this.message,
    this.copyText,
    this.style = ParagraphCommentStyle.bubble,
  });
  final int index;
  final int count;
  final String? id;

  /// 扩展自己的段评数据地址；本身不代表打开方式。
  final String? url;
  final List<ParagraphComment> comments;

  /// 扩展显式声明的打开方式；unspecified 时点击交给扩展处理。
  final ParagraphCommentOpenMode openMode;

  /// 显式浏览器目标（openUrl/open.url）；与数据 [url] 分开保存。
  final String? openUrl;
  final String? cookies;
  final String? message;
  final String? copyText;
  final ParagraphCommentStyle style;

  Map<String, dynamic> toJson() => {
    'index': index,
    'count': count,
    if (id != null) 'id': id,
    if (url != null) 'url': url,
    if (_paragraphCommentStyleName(style) case final styleName?)
      'style': styleName,
    if (_paragraphCommentOpenModeName(openMode) case final mode?) 'open': mode,
    if (openUrl != null) 'openUrl': openUrl,
  };
}

class ParagraphCommentResult {
  const ParagraphCommentResult({
    this.comments = const [],
    this.openUrl,
    this.cookies,
    this.baseUrl,
    this.message,
    this.copyText,
    this.handled = false,
    this.openInDrawer = false,
    this.drawerHtml,
    this.cursor,
    this.hasMore = false,
    this.total,
  });
  final List<ParagraphComment> comments;

  /// 非空才表示扩展明确要求内置浏览器打开；普通 url 不进这里。
  final String? openUrl;
  final String? cookies;
  final String? baseUrl;
  final String? message;
  final String? copyText;

  /// 扩展已接管点击但不要求软件再打开任何界面（如 preventDefault）。
  final bool handled;

  /// openUrl 在阅读器抽屉里打开（段评/短评网页），不跳整页浏览器。
  final bool openInDrawer;

  /// 扩展自己控制的抽屉 HTML 内容，软件只提供抽屉容器渲染。
  final String? drawerHtml;

  /// 滚动加载更多（batch195）：扩展返回 `{comments,cursor,hasMore}`，
  /// 软件滚到底再带 cursor/page 调同一入口续拉。
  final String? cursor;
  final bool hasMore;
  final int? total;

  bool get hasAction =>
      comments.isNotEmpty ||
      (openUrl != null && openUrl!.isNotEmpty) ||
      (drawerHtml != null && drawerHtml!.isNotEmpty) ||
      (message != null && message!.isNotEmpty) ||
      (copyText != null && copyText!.isNotEmpty) ||
      handled;

  ParagraphCommentResult copyWith({String? cookies, String? baseUrl}) =>
      ParagraphCommentResult(
        comments: comments,
        openUrl: openUrl,
        cookies: cookies ?? this.cookies,
        baseUrl: baseUrl ?? this.baseUrl,
        message: message,
        copyText: copyText,
        handled: handled,
        openInDrawer: openInDrawer,
        drawerHtml: drawerHtml,
        cursor: cursor,
        hasMore: hasMore,
        total: total,
      );

  ParagraphCommentResult withBaseUrl(String? value) => copyWith(baseUrl: value);
}

int? _intOf(dynamic v) {
  if (v is num) return v.toInt();
  if (v is String) {
    final m = RegExp(r'[\d.]+').firstMatch(v.replaceAll(',', ''));
    if (m == null) return null;
    var n = double.tryParse(m.group(0)!);
    if (n == null) return null;
    if (v.contains('万')) n *= 10000;
    return n.round();
  }
  return null;
}

String formatParagraphCommentCount(int count) {
  if (count >= 10000) {
    final v = (count / 10000).toStringAsFixed(1);
    return '${v.endsWith('.0') ? v.substring(0, v.length - 2) : v}万';
  }
  return '$count';
}

List<String> _commentImages(dynamic raw) {
  final out = <String>[];
  void add(dynamic v) {
    if (v is String) {
      final t = v.trim();
      if (t.startsWith('http') || t.startsWith('//')) out.add(t);
    } else if (v is Map) {
      add(v['url'] ?? v['src'] ?? v['web_url'] ?? v['image'] ?? v['href']);
    } else if (v is List) {
      for (final e in v) {
        add(e);
      }
    }
  }

  add(raw);
  return out;
}

Map<String, String> _commentEmojis(dynamic raw) {
  final out = <String, String>{};
  if (raw is Map) {
    for (final e in raw.entries) {
      final url = _commentImages(e.value);
      if (url.isNotEmpty) out['${e.key}'.trim()] = url.first;
    }
  } else if (raw is List) {
    for (final e in raw) {
      if (e is Map) {
        final name = '${e['name'] ?? e['code'] ?? e['text'] ?? ''}'.trim();
        final url = _commentImages(e['url'] ?? e['src'] ?? e['image']);
        if (name.isNotEmpty && url.isNotEmpty) out[name] = url.first;
      }
    }
  }
  return out;
}

List<ParagraphCommentBadge> _commentBadges(dynamic raw) {
  final out = <ParagraphCommentBadge>[];
  if (raw is List) {
    for (final e in raw) {
      if (e is String && e.trim().isNotEmpty) {
        out.add(ParagraphCommentBadge(label: e.trim()));
      } else if (e is Map) {
        final label = _textOf(
          e['label'] ?? e['title'] ?? e['name'] ?? e['text'],
        );
        if (label != null) {
          out.add(
            ParagraphCommentBadge(
              label: label,
              icon: _textOf(e['icon'] ?? e['iconUrl']),
              color: _textOf(e['color']),
            ),
          );
        }
      }
    }
  } else if (raw is String && raw.trim().isNotEmpty) {
    out.add(ParagraphCommentBadge(label: raw.trim()));
  }
  return out;
}

ParagraphComment? _commentOf(dynamic raw, [int depth = 0]) {
  if (raw is String) {
    final t = raw.trim();
    return t.isEmpty ? null : ParagraphComment(author: '读者', text: t);
  }
  if (raw is! Map) return null;
  final m = raw.cast<dynamic, dynamic>();
  var text = '${m['text'] ?? m['content'] ?? m['comment'] ?? ''}'.trim();
  final images = _commentImages(
    m['images'] ?? m['image'] ?? m['pics'] ?? m['photos'] ?? m['imageUrls'],
  );
  // 旧写法 `[图片] url` / `[emoji] url` 行归一成图片，不再
  // 把裸链接显示在正文里（batch195 前番茄即此写法）。
  final kept = <String>[];
  for (final line in text.split('\n')) {
    final match = RegExp(
      r'^\[(?:图片|image|emoji|表情)\]\s*(\S+)$',
      caseSensitive: false,
    ).firstMatch(line.trim());
    if (match != null) {
      images.add(match.group(1)!);
    } else {
      kept.add(line);
    }
  }
  text = kept.join('\n').trim();
  // 旧写法尾行「（回复 N）」归一成 replyCount。
  int? legacyReply;
  final replyLine = RegExp(r'（回复\s*(\d+)）\s*$').firstMatch(text);
  if (replyLine != null) {
    legacyReply = int.tryParse(replyLine.group(1)!);
    text = text.substring(0, replyLine.start).trim();
  }
  final replies = depth >= 2
      ? const <ParagraphComment>[]
      : [
          for (final r
              in (m['replies'] ?? m['replyList'] ?? m['children'] ?? const [])
                      as List? ??
                  const [])
            if (_commentOf(r, depth + 1) case final c?) c,
        ];
  if (text.isEmpty && images.isEmpty) return null;
  return ParagraphComment(
    id: (m['id'] ?? m['commentId'] ?? m['comment_id'])?.toString(),
    author: '${m['author'] ?? m['user'] ?? m['nickname'] ?? m['name'] ?? '读者'}'
        .trim(),
    text: text,
    likes: _intOf(m['likes'] ?? m['like'] ?? m['digg'] ?? m['praise']),
    time: (m['time'] ?? m['date'] ?? m['createdAt'])?.toString(),
    avatar: (m['avatar'] ?? m['avatarUrl'])?.toString(),
    images: images,
    emojis: _commentEmojis(m['emojis'] ?? m['emoji'] ?? m['emoticons']),
    replies: replies,
    replyCount:
        _intOf(m['replyCount'] ?? m['reply_count'] ?? m['repliesCount']) ??
        legacyReply ??
        (replies.isEmpty ? null : replies.length),
    replyTo: (m['replyTo'] ?? m['reply_to'] ?? m['toUser'])?.toString(),
    level: _textOf(m['level'] ?? m['lv'] ?? m['rank']),
    badges: _commentBadges(m['badges'] ?? m['titles'] ?? m['tags']),
    location: _textOf(m['location'] ?? m['ipLocation'] ?? m['region']),
    floor: _textOf(m['floor']),
    views: _intOf(m['views'] ?? m['pv'] ?? m['showPv']),
    pinned: m['pinned'] == true || m['stick'] == true || m['top'] == true,
    signature: _textOf(m['signature'] ?? m['desc'] ?? m['description']),
  );
}

/// 评论列表解析：数组 / {comments|list|data:[...]} / JSON 字符串。
List<ParagraphComment> parseParagraphComments(dynamic value) {
  dynamic v = value;
  if (v is String) {
    try {
      v = jsonDecode(v);
    } catch (_) {
      return const [];
    }
  }
  if (v is Map) {
    final m = v.cast<dynamic, dynamic>();
    v = m['comments'] ?? m['list'] ?? m['data'] ?? m['items'];
  }
  if (v is! List) return const [];
  return [
    for (final raw in v)
      if (_commentOf(raw) case final c?) c,
  ];
}

String? _textOf(dynamic raw) {
  final text = raw?.toString().trim() ?? '';
  return text.isEmpty ? null : text;
}

/// 解析扩展显式打开声明。普通 `url/href` 不在此处升级为浏览器动作；
/// 只有 openUrl/browserUrl、open 对象或 open/action 模式才算声明。
({
  ParagraphCommentOpenMode mode,
  String? openUrl,
  String? cookies,
  String? message,
  String? copyText,
  String? html,
})
_paragraphCommentOpenFields(Map<dynamic, dynamic> m) {
  final openRaw = m['open'] ?? m['openMode'] ?? m['mode'];
  final openMap = openRaw is Map ? openRaw.cast<dynamic, dynamic>() : null;
  var mode = paragraphCommentOpenModeOf(
    openMap == null
        ? (openRaw ?? m['action'])
        : (openMap['mode'] ?? openMap['type'] ?? openMap['action']),
  );
  final openUrl = _textOf(
    m['openUrl'] ??
        m['browserUrl'] ??
        openMap?['openUrl'] ??
        openMap?['browserUrl'] ??
        (mode == ParagraphCommentOpenMode.browser ||
                mode == ParagraphCommentOpenMode.drawer
            ? (openMap?['url'] ?? openMap?['href'] ?? m['url'] ?? m['href'])
            : null),
  );
  if (mode == ParagraphCommentOpenMode.unspecified && openUrl != null) {
    mode = ParagraphCommentOpenMode.browser;
  }
  final copyRaw =
      m['copyText'] ??
      m['copy'] ??
      openMap?['copyText'] ??
      openMap?['copy'] ??
      ('${m['action'] ?? ''}' == 'copy' ? (m['text'] ?? m['value']) : null);
  return (
    mode: mode,
    openUrl: openUrl,
    html: _textOf(
      m['drawerHtml'] ??
          m['html'] ??
          openMap?['html'] ??
          openMap?['drawerHtml'],
    ),
    cookies: _textOf(
      m['cookies'] ?? m['cookie'] ?? openMap?['cookies'] ?? openMap?['cookie'],
    ),
    message: _textOf(
      m['toast'] ?? m['message'] ?? openMap?['toast'] ?? openMap?['message'],
    ),
    copyText: _textOf(copyRaw),
  );
}

/// 解析扩展点击处理返回值。返回 null 表示扩展没有给出可执行动作，
/// 调用方不得再根据普通 url 猜浏览器。纯字符串按提示文字处理；
/// 要进浏览器必须显式返回 `{openUrl}` 或 `{open:{mode:"browser",url}}`。
ParagraphCommentResult? parseParagraphCommentResult(dynamic value) {
  if (value == false) return const ParagraphCommentResult(handled: true);
  if (value is String) {
    final message = _textOf(value);
    return message == null ? null : ParagraphCommentResult(message: message);
  }
  final comments = parseParagraphComments(value);
  if (value is! Map) {
    return comments.isEmpty ? null : ParagraphCommentResult(comments: comments);
  }
  final m = value.cast<dynamic, dynamic>();
  final open = _paragraphCommentOpenFields(m);
  final handled =
      m['preventDefault'] == true || open.mode == ParagraphCommentOpenMode.none;
  final opensPage =
      open.mode == ParagraphCommentOpenMode.browser ||
      open.mode == ParagraphCommentOpenMode.drawer ||
      open.html != null;
  final cursor = _textOf(m['cursor'] ?? m['nextCursor'] ?? m['next_cursor']);
  final result = ParagraphCommentResult(
    // 扩展显式声明打开网页时以网页为准，不同时弹原生评论列表。
    comments: opensPage ? const [] : comments,
    cursor: cursor,
    hasMore: m['hasMore'] == true || m['has_more'] == true || cursor != null,
    total: _intOf(m['total'] ?? m['count']),
    openUrl: opensPage ? open.openUrl : null,
    cookies: open.cookies,
    message: open.message,
    copyText: open.copyText,
    handled: handled,
    openInDrawer:
        open.mode == ParagraphCommentOpenMode.drawer || open.html != null,
    drawerHtml: open.html,
  );
  return result.hasAction ? result : null;
}

/// 气泡条目自身已足够决定的动作。unspecified/custom 返回 null，
/// 交给扩展点击处理；普通 url 在这里永远不会变成浏览器动作。
ParagraphCommentResult? paragraphCommentDeclaredResult(
  ParagraphCommentRef ref,
) {
  return switch (ref.openMode) {
    ParagraphCommentOpenMode.browser => ParagraphCommentResult(
      openUrl: ref.openUrl ?? ref.url,
      cookies: ref.cookies,
      message: ref.message,
      copyText: ref.copyText,
    ),
    ParagraphCommentOpenMode.drawer => ParagraphCommentResult(
      openUrl: ref.openUrl ?? ref.url,
      cookies: ref.cookies,
      message: ref.message,
      copyText: ref.copyText,
      openInDrawer: true,
    ),
    ParagraphCommentOpenMode.comments when ref.comments.isNotEmpty =>
      ParagraphCommentResult(
        comments: ref.comments,
        message: ref.message,
        copyText: ref.copyText,
      ),
    ParagraphCommentOpenMode.none => ParagraphCommentResult(
      message: ref.message,
      copyText: ref.copyText,
      handled: true,
    ),
    _ => null,
  };
}

/// 段评引用解析：数组条目
/// {index|para|paragraphIndex,count,id?,url?,comments?,open?,openUrl?}；
/// 也认 {0:{count,url},1:5} 对象形态。count 缺省时用 comments 长度，
/// 两者都无且无数据/打开声明的条目丢弃（没气泡可点）。
List<ParagraphCommentRef> parseParagraphCommentRefs(dynamic value) {
  dynamic v = value;
  if (v is String) {
    try {
      v = jsonDecode(v);
    } catch (_) {
      return const [];
    }
  }
  final out = <ParagraphCommentRef>[];
  void add(int? index, dynamic raw) {
    if (index == null || index < 0) return;
    if (raw is num || raw is String) {
      final count = _intOf(raw) ?? 0;
      if (count > 0) out.add(ParagraphCommentRef(index: index, count: count));
      return;
    }
    if (raw is! Map) return;
    final m = raw.cast<dynamic, dynamic>();
    final comments = parseParagraphComments(m['comments']);
    // url/href 仅为扩展数据；openUrl 单独保存为显式浏览器声明。
    final url = _textOf(m['url'] ?? m['href']);
    final open = _paragraphCommentOpenFields(m);
    final count =
        _intOf(m['count'] ?? m['total'] ?? m['num']) ?? comments.length;
    if (count <= 0 &&
        url == null &&
        open.openUrl == null &&
        comments.isEmpty &&
        open.mode == ParagraphCommentOpenMode.unspecified) {
      return;
    }
    out.add(
      ParagraphCommentRef(
        index: index,
        count: count,
        id: (m['id'] ?? m['paraId'])?.toString(),
        url: url,
        comments: comments,
        openMode: open.mode,
        openUrl: open.openUrl,
        cookies: open.cookies,
        message: open.message,
        copyText: open.copyText,
        style: paragraphCommentStyleOf(m['style'] ?? m['bubbleStyle']),
      ),
    );
  }

  if (v is List) {
    for (var i = 0; i < v.length; i++) {
      final raw = v[i];
      final idx = raw is Map
          ? _intOf(
              raw['index'] ??
                  raw['para'] ??
                  raw['paragraphIndex'] ??
                  raw['paragraph'],
            )
          : null;
      add(idx ?? i, raw);
    }
  } else if (v is Map) {
    for (final e in v.entries) {
      add(_intOf(e.key), e.value);
    }
  }
  out.sort((a, b) => a.index.compareTo(b.index));
  return out;
}

const paragraphCommentLinkKind = 'paragraphComment';

String paragraphCommentHref(ParagraphCommentRef ref) {
  String? encodedComments;
  if (ref.comments.isNotEmpty) {
    final encoded = base64Url.encode(
      utf8.encode(jsonEncode([for (final c in ref.comments) c.toJson()])),
    );
    // 内联评论随气泡链接保存，点击才能按扩展声明走原生抽屉；
    // 过大时不塞进章节缓存，改由 getParagraphComments 现取。
    if (encoded.length <= 12000) encodedComments = encoded;
  }
  final q = <String, String>{
    'count': '${ref.count}',
    if (ref.id != null && ref.id!.isNotEmpty) 'id': ref.id!,
    if (ref.url != null && ref.url!.isNotEmpty) 'url': ref.url!,
    if (_paragraphCommentOpenModeName(ref.openMode) case final mode?)
      'open': mode,
    if (ref.openUrl != null && ref.openUrl!.isNotEmpty) 'openUrl': ref.openUrl!,
    if (ref.cookies != null && ref.cookies!.isNotEmpty) 'cookies': ref.cookies!,
    if (ref.message != null && ref.message!.isNotEmpty) 'message': ref.message!,
    if (ref.copyText != null && ref.copyText!.isNotEmpty)
      'copyText': ref.copyText!,
    if (_paragraphCommentStyleName(ref.style) case final styleName?)
      'style': styleName,
    if (encodedComments != null) 'comments': encodedComments,
  };
  return Uri(
    scheme: 'moli-para',
    host: '${ref.index}',
    queryParameters: q,
  ).toString();
}

ParagraphCommentRef? paragraphCommentRefFromHref(String href) {
  final uri = Uri.tryParse(href);
  if (uri == null || uri.scheme != 'moli-para') return null;
  final index = int.tryParse(uri.host);
  if (index == null) return null;
  var comments = const <ParagraphComment>[];
  final encoded = uri.queryParameters['comments'];
  if (encoded != null && encoded.isNotEmpty) {
    try {
      comments = parseParagraphComments(
        jsonDecode(utf8.decode(base64Url.decode(encoded))),
      );
    } catch (_) {
      comments = const [];
    }
  }
  return ParagraphCommentRef(
    index: index,
    count: int.tryParse(uri.queryParameters['count'] ?? '') ?? 0,
    id: uri.queryParameters['id'],
    url: uri.queryParameters['url'],
    comments: comments,
    openMode: paragraphCommentOpenModeOf(uri.queryParameters['open']),
    openUrl: uri.queryParameters['openUrl'],
    cookies: uri.queryParameters['cookies'],
    message: uri.queryParameters['message'],
    copyText: uri.queryParameters['copyText'],
    style: paragraphCommentStyleOf(uri.queryParameters['style']),
  );
}

final _bubbleSuffix = RegExp(
  r'\s*(💬[\d.]+万?|💬|〔[\d.]+万?条〕|[\d.]+万?条|●[\d.]+万?)\s*$',
);

/// 去掉段末气泡后缀（TTS/复制等纯文本场景）。
String stripParagraphCommentBubble(String text) =>
    text.replaceFirst(_bubbleSuffix, '');

/// 正文纯文本 + 段评引用 → 阅读器 blocks：有段评的段落末尾
/// 追加气泡后缀并打特殊链接样式，分页自然换行、点击走链接链。
List<ContentBlock> extensionBlocksWithParagraphComments(
  String text,
  List<ParagraphCommentRef> refs,
) {
  final paragraphs = text
      .split(RegExp(r'\n\s*\n|\n'))
      .map((p) => p.trim())
      .where((p) => p.isNotEmpty)
      .toList();
  if (paragraphs.isEmpty) {
    return const [ContentBlock.paragraph('（本章暂无正文）')];
  }
  final byIndex = {for (final r in refs) r.index: r};
  return [
    for (var i = 0; i < paragraphs.length; i++)
      if (extensionParagraphToBlocks(paragraphs[i]) case final blocks
          when blocks.length != 1 || blocks.single.type == BlockType.image)
        ...blocks
      else if (byIndex[i] case final ref?)
        ContentBlock.paragraph(
          '${paragraphs[i]} ${paragraphCommentBubbleLabel(ref)}',
          spans: [
            InlineSpanData(
              start: paragraphs[i].length + 1,
              end:
                  paragraphs[i].length +
                  1 +
                  paragraphCommentBubbleLabel(ref).length,
              style: InlineStyle(
                colorArgb: ref.style == ParagraphCommentStyle.bubble
                    ? 0xFF6B7280
                    : 0xFF2F7CF6,
                fontScale: 0.82,
                linkHref: paragraphCommentHref(ref),
                linkKind: paragraphCommentLinkKind,
              ),
            ),
          ],
        )
      else
        ContentBlock.paragraph(paragraphs[i]),
  ];
}

/// 已有 blocks（扩展 HTML 正文，batch111）+ 段评引用：按正文
/// 段落顺序（heading/图片不计）给对应段落追加气泡后缀，
/// 保留段落原有样式字段。
List<ContentBlock> applyParagraphCommentsToBlocks(
  List<ContentBlock> blocks,
  List<ParagraphCommentRef> refs,
) {
  if (refs.isEmpty) return blocks;
  final byIndex = {for (final r in refs) r.index: r};
  var paragraphIndex = -1;
  final out = <ContentBlock>[];
  for (final block in blocks) {
    final isBodyParagraph =
        block.type == BlockType.paragraph &&
        !block.isTable &&
        !block.isListItem &&
        block.text.trim().isNotEmpty;
    if (!isBodyParagraph) {
      out.add(block);
      continue;
    }
    paragraphIndex++;
    final ref = byIndex[paragraphIndex];
    if (ref == null) {
      out.add(block);
      continue;
    }
    final bubble = paragraphCommentBubbleLabel(ref);
    out.add(
      block.copyWith(
        text: '${block.text} $bubble',
        spans: [
          ...block.spans,
          InlineSpanData(
            start: block.text.length + 1,
            end: block.text.length + 1 + bubble.length,
            style: InlineStyle(
              colorArgb: ref.style == ParagraphCommentStyle.bubble
                  ? 0xFF6B7280
                  : 0xFF2F7CF6,
              fontScale: 0.82,
              linkHref: paragraphCommentHref(ref),
              linkKind: paragraphCommentLinkKind,
            ),
          ),
        ],
      ),
    );
  }
  return out;
}
