import 'dart:convert';

import '../../core/content_block.dart';

/// 段评气泡契约（书籍型扩展）：
/// `getContent` 返回 `{text, paragraphComments:[{index,count,id?,url?,comments?}]}`，
/// 或 `{paragraphs:[{text,count?,id?,url?,comments?}]}`。
/// 软件在对应段落末尾渲染气泡（💬+数量），点击后：
/// - 条目带 `comments` 或扩展实现 `getParagraphComments(chapter,item,paragraph)`
///   返回评论数组/`{comments:[...]}` → 原生评论抽屉；
/// - 条目带 `url`（或 getParagraphComments 返回 `{openUrl}`/网址字符串）
///   → 内置浏览器打开段评页。
/// index 为正文段落序号（按换行切分、去空段后从 0 计）。

class ParagraphComment {
  const ParagraphComment({
    required this.author,
    required this.text,
    this.likes,
    this.time,
    this.avatar,
  });
  final String author;
  final String text;
  final int? likes;
  final String? time;
  final String? avatar;
}

class ParagraphCommentRef {
  const ParagraphCommentRef({
    required this.index,
    required this.count,
    this.id,
    this.url,
    this.comments = const [],
  });
  final int index;
  final int count;
  final String? id;
  final String? url;
  final List<ParagraphComment> comments;

  Map<String, dynamic> toJson() => {
    'index': index,
    'count': count,
    if (id != null) 'id': id,
    if (url != null) 'url': url,
  };
}

class ParagraphCommentResult {
  const ParagraphCommentResult({this.comments = const [], this.url});
  final List<ParagraphComment> comments;
  final String? url;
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

ParagraphComment? _commentOf(dynamic raw) {
  if (raw is String) {
    final t = raw.trim();
    return t.isEmpty ? null : ParagraphComment(author: '读者', text: t);
  }
  if (raw is! Map) return null;
  final m = raw.cast<dynamic, dynamic>();
  final text = '${m['text'] ?? m['content'] ?? m['comment'] ?? ''}'.trim();
  if (text.isEmpty) return null;
  return ParagraphComment(
    author: '${m['author'] ?? m['user'] ?? m['nickname'] ?? m['name'] ?? '读者'}'
        .trim(),
    text: text,
    likes: _intOf(m['likes'] ?? m['like'] ?? m['digg'] ?? m['praise']),
    time: (m['time'] ?? m['date'] ?? m['createdAt'])?.toString(),
    avatar: (m['avatar'] ?? m['avatarUrl'])?.toString(),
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

/// 段评引用解析：数组条目 {index|para|paragraphIndex,count,id?,url?,comments?}；
/// 也认 {0:{count,url},1:5} 对象形态。count 缺省时用 comments 长度，
/// 两者都无且无 url 的条目丢弃（没气泡可点）。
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
    final url = (m['url'] ?? m['href'] ?? m['openUrl'])?.toString().trim();
    final count =
        _intOf(m['count'] ?? m['total'] ?? m['num']) ?? comments.length;
    if (count <= 0 && (url == null || url.isEmpty)) return;
    out.add(
      ParagraphCommentRef(
        index: index,
        count: count,
        id: (m['id'] ?? m['paraId'])?.toString(),
        url: (url == null || url.isEmpty) ? null : url,
        comments: comments,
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
  final q = <String, String>{
    'count': '${ref.count}',
    if (ref.id != null && ref.id!.isNotEmpty) 'id': ref.id!,
    if (ref.url != null && ref.url!.isNotEmpty) 'url': ref.url!,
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
  return ParagraphCommentRef(
    index: index,
    count: int.tryParse(uri.queryParameters['count'] ?? '') ?? 0,
    id: uri.queryParameters['id'],
    url: uri.queryParameters['url'],
  );
}

final _bubbleSuffix = RegExp(r'\s*💬[\d.]+万?\s*$');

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
          '${paragraphs[i]} 💬${formatParagraphCommentCount(ref.count)}',
          spans: [
            InlineSpanData(
              start: paragraphs[i].length + 1,
              end:
                  paragraphs[i].length +
                  1 +
                  '💬${formatParagraphCommentCount(ref.count)}'.length,
              style: InlineStyle(
                colorArgb: 0xFF2F7CF6,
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
