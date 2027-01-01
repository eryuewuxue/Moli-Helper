import 'package:flutter/material.dart';

import '../../core/app_theme.dart';
import '../../widgets/moli_spinner.dart';
import 'extension_cover_image.dart';
import 'paragraph_comments.dart';

/// 段评/章评原生抽屉（batch195 重设计）：
/// 头像+昵称+时间+点赞，正文支持 Unicode emoji 与扩展自定义
/// emoji 行内小图（`[名字]`），评论图片网格点开大图，楼中楼
/// 回复可展开/续拉，列表滚动到底自动加载更多（扩展给
/// cursor/hasMore 时）。软件只渲染扩展返回的数据。
typedef ParagraphCommentPageLoader = Future<ParagraphCommentResult> Function(
  String? cursor,
  int page,
);
typedef ParagraphReplyLoader = Future<ParagraphCommentResult> Function(
  ParagraphComment comment,
  String? cursor,
  int page,
);

class ParagraphCommentList extends StatefulWidget {
  const ParagraphCommentList({
    super.key,
    required this.initial,
    this.onLoadMore,
    this.onLoadReplies,
  });

  final ParagraphCommentResult initial;
  final ParagraphCommentPageLoader? onLoadMore;
  final ParagraphReplyLoader? onLoadReplies;

  @override
  State<ParagraphCommentList> createState() => _ParagraphCommentListState();
}

class _ParagraphCommentListState extends State<ParagraphCommentList> {
  late final List<ParagraphComment> _comments = [...widget.initial.comments];
  late String? _cursor = widget.initial.cursor;
  late bool _hasMore = widget.initial.hasMore && widget.onLoadMore != null;
  var _page = 1;
  var _loading = false;
  String? _error;
  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_maybeLoadMore);
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _maybeLoadMore() {
    if (!_hasMore || _loading || !_scroll.hasClients) return;
    if (_scroll.position.extentAfter < 240) _loadMore();
  }

  Future<void> _loadMore() async {
    final loader = widget.onLoadMore;
    if (loader == null || _loading) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final next = await loader(_cursor, _page + 1);
      if (!mounted) return;
      setState(() {
        _page++;
        _comments.addAll(next.comments);
        _cursor = next.cursor;
        _hasMore = next.hasMore && next.comments.isNotEmpty;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '$e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListView.separated(
      controller: _scroll,
      shrinkWrap: true,
      padding: const EdgeInsets.symmetric(horizontal: MoliSpace.sheetInset),
      itemCount: _comments.length + 1,
      separatorBuilder: (_, _) => const Divider(height: 1),
      itemBuilder: (context, i) {
        if (i == _comments.length) return _footer(context);
        return _CommentTile(
          comment: _comments[i],
          onLoadReplies: widget.onLoadReplies,
        );
      },
    );
  }

  Widget _footer(BuildContext context) {
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    if (_loading) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 18),
        child: Center(child: MoliPageSpinner()),
      );
    }
    if (_error != null) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 14),
        child: Column(
          children: [
            Text('加载更多失败：$_error', style: TextStyle(color: muted)),
            TextButton(onPressed: _loadMore, child: const Text('重试')),
          ],
        ),
      );
    }
    if (_hasMore) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 14),
        child: Center(
          child: TextButton(onPressed: _loadMore, child: const Text('加载更多')),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 14),
      child: Center(
        child: Text(
          _comments.isEmpty ? '暂无评论' : '没有更多了',
          style: TextStyle(color: muted, fontSize: 12),
        ),
      ),
    );
  }
}

class _CommentTile extends StatefulWidget {
  const _CommentTile({
    required this.comment,
    this.onLoadReplies,
    this.depth = 0,
  });

  final ParagraphComment comment;
  final ParagraphReplyLoader? onLoadReplies;
  final int depth;

  @override
  State<_CommentTile> createState() => _CommentTileState();
}

class _CommentTileState extends State<_CommentTile> {
  var _expanded = false;
  var _loadingReplies = false;
  String? _replyError;
  late final List<ParagraphComment> _replies = [...widget.comment.replies];
  String? _replyCursor;
  var _replyPage = 1;
  var _replyHasMore = false;

  int get _replyTotal =>
      widget.comment.replyCount ?? widget.comment.replies.length;

  Future<void> _toggleReplies() async {
    if (_expanded) {
      setState(() => _expanded = false);
      return;
    }
    setState(() => _expanded = true);
    if (_replies.isEmpty && _replyTotal > 0) await _loadReplies();
  }

  Future<void> _loadReplies() async {
    final loader = widget.onLoadReplies;
    if (loader == null || _loadingReplies) return;
    setState(() {
      _loadingReplies = true;
      _replyError = null;
    });
    try {
      final next = await loader(widget.comment, _replyCursor, _replyPage);
      if (!mounted) return;
      setState(() {
        _replyPage++;
        // 首拉替换内联（扩展返回完整一页），续拉追加。
        if (_replyCursor == null && _replies.isNotEmpty) {
          _replies
            ..clear()
            ..addAll(next.comments);
        } else {
          _replies.addAll(next.comments);
        }
        _replyCursor = next.cursor;
        _replyHasMore = next.hasMore && next.comments.isNotEmpty;
        _loadingReplies = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadingReplies = false;
        _replyError = '$e';
      });
    }
  }

  Widget _chip(BuildContext context, String label, {bool filled = false}) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
      decoration: BoxDecoration(
        color: filled
            ? theme.colorScheme.primary
            : theme.colorScheme.primaryContainer,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w700,
          color: filled
              ? theme.colorScheme.onPrimary
              : theme.colorScheme.onPrimaryContainer,
        ),
      ),
    );
  }

  Widget _badgeChip(BuildContext context, ParagraphCommentBadge badge) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
      decoration: BoxDecoration(
        color: theme.colorScheme.secondaryContainer,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (badge.icon != null && badge.icon!.isNotEmpty) ...[
            SizedBox(
              width: 18,
              height: 12,
              child: ExtensionCoverImage(
                url: badge.icon,
                width: 18,
                height: 12,
                fit: BoxFit.contain,
                fallback: const SizedBox.shrink(),
              ),
            ),
            const SizedBox(width: 3),
          ],
          Text(
            badge.label,
            style: TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.w700,
              color: theme.colorScheme.onSecondaryContainer,
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.comment;
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    final avatarSize = widget.depth == 0 ? 36.0 : 28.0;
    return Padding(
      padding: EdgeInsets.only(left: widget.depth * 14.0, top: 12, bottom: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ClipOval(
            child: SizedBox(
              width: avatarSize,
              height: avatarSize,
              child: ExtensionCoverImage(
                url: c.avatar,
                width: avatarSize,
                height: avatarSize,
                fallback: ColoredBox(
                  color: theme.colorScheme.primaryContainer,
                  child: Center(
                    child: Text(
                      c.author.isEmpty ? '读' : c.author.characters.first,
                      style: TextStyle(
                        color: theme.colorScheme.onPrimaryContainer,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Wrap(
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          Text(
                            c.replyTo == null || c.replyTo!.isEmpty
                                ? c.author
                                : '${c.author} 回复 @${c.replyTo}',
                            style: const TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 13.5,
                            ),
                          ),
                          if (c.pinned) _chip(context, '置顶', filled: true),
                          if (c.level != null && c.level!.isNotEmpty)
                            _chip(context, c.level!),
                          for (final badge in c.badges)
                            _badgeChip(context, badge),
                        ],
                      ),
                    ),
                    if (c.likes != null) ...[
                      const SizedBox(width: 8),
                      // 点赞：灰色描边爱心图标（不用红色心形字形），
                      // 固定在行尾，不随徽章换行跳动。
                      Padding(
                        padding: const EdgeInsets.only(top: 1),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.favorite_border, size: 14, color: muted),
                            const SizedBox(width: 3),
                            Text(
                              formatParagraphCommentCount(c.likes!),
                              style: TextStyle(
                                color: muted,
                                fontSize: 12,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
                if (c.signature != null && c.signature!.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      c.signature!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: muted, fontSize: 11),
                    ),
                  ),
                if (c.text.isNotEmpty) ...[
                  const SizedBox(height: 3),
                  _CommentText(comment: c),
                ],
                if (c.images.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  _CommentImages(images: c.images),
                ],
                const SizedBox(height: 5),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      // 浏览量完整数字、不缩成「万」；行太长时换行，
                      // 不用省略号截掉行尾的浏览量。
                      child: Text(
                        [
                          if (c.time != null && c.time!.isNotEmpty) c.time!,
                          if (c.location != null && c.location!.isNotEmpty)
                            c.location!,
                          if (c.floor != null && c.floor!.isNotEmpty) c.floor!,
                          if (c.views != null) '浏览 ${c.views}',
                        ].join(' · '),
                        style: TextStyle(
                          color: muted,
                          fontSize: 11,
                          height: 1.35,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                    if (_replyTotal > 0 && widget.depth < 2) ...[
                      const SizedBox(width: 14),
                      InkWell(
                        key: ValueKey('para-replies-${c.id ?? c.author}'),
                        onTap: _toggleReplies,
                        child: Text(
                          _expanded ? '收起回复' : '查看回复 $_replyTotal',
                          style: TextStyle(
                            color: theme.colorScheme.primary,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                if (_expanded) ...[
                  if (_loadingReplies && _replies.isEmpty)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 12),
                      child: Center(child: MoliPageSpinner()),
                    ),
                  if (_replyError != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(
                        '回复加载失败：$_replyError',
                        style: TextStyle(color: muted, fontSize: 12),
                      ),
                    ),
                  for (final r in _replies)
                    _CommentTile(
                      comment: r,
                      onLoadReplies: widget.onLoadReplies,
                      depth: widget.depth + 1,
                    ),
                  if (_replyHasMore)
                    TextButton(
                      onPressed: _loadingReplies ? null : _loadReplies,
                      child: Text(_loadingReplies ? '加载中…' : '更多回复'),
                    ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 正文：Unicode emoji 原样；扩展自定义 emoji `[名字]` 行内小图。
class _CommentText extends StatelessWidget {
  const _CommentText({required this.comment});

  final ParagraphComment comment;

  @override
  Widget build(BuildContext context) {
    final style = const TextStyle(fontSize: 14, height: 1.45);
    if (comment.emojis.isEmpty) return Text(comment.text, style: style);
    final spans = <InlineSpan>[];
    final pattern = RegExp(r'\[([^\[\]]{1,20})\]');
    var pos = 0;
    for (final m in pattern.allMatches(comment.text)) {
      final url = comment.emojis[m.group(1)];
      if (url == null) continue;
      if (m.start > pos) {
        spans.add(TextSpan(text: comment.text.substring(pos, m.start)));
      }
      spans.add(
        WidgetSpan(
          alignment: PlaceholderAlignment.middle,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 1),
            child: SizedBox(
              width: 20,
              height: 20,
              child: ExtensionCoverImage(
                url: url,
                width: 20,
                height: 20,
                cacheWidth: 60,
                fit: BoxFit.contain,
                fallback: Text('[${m.group(1)}]', style: style),
              ),
            ),
          ),
        ),
      );
      pos = m.end;
    }
    if (spans.isEmpty) return Text(comment.text, style: style);
    if (pos < comment.text.length) {
      spans.add(TextSpan(text: comment.text.substring(pos)));
    }
    return Text.rich(TextSpan(style: style, children: spans));
  }
}

class _CommentImages extends StatelessWidget {
  const _CommentImages({required this.images});

  final List<String> images;

  @override
  Widget build(BuildContext context) {
    final shown = images.take(9).toList();
    if (shown.length == 1) {
      return _image(context, shown.single, width: 180, height: 180);
    }
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        for (final url in shown) _image(context, url, width: 96, height: 96),
      ],
    );
  }

  Widget _image(
    BuildContext context,
    String url, {
    required double width,
    required double height,
  }) {
    return InkWell(
      onTap: () => showDialog<void>(
        context: context,
        builder: (dialogContext) => Dialog(
          insetPadding: const EdgeInsets.all(12),
          child: InteractiveViewer(
            child: ExtensionCoverImage(
              url: url,
              fit: BoxFit.contain,
              fallback: const Padding(
                padding: EdgeInsets.all(32),
                child: Icon(Icons.broken_image_outlined, size: 40),
              ),
            ),
          ),
        ),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: SizedBox(
          width: width,
          height: height,
          child: ExtensionCoverImage(
            url: url,
            width: width,
            height: height,
            fallback: const ColoredBox(
              color: Color(0x11000000),
              child: Center(child: Icon(Icons.image_outlined)),
            ),
          ),
        ),
      ),
    );
  }
}
