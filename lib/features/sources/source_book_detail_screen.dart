import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../core/app_theme.dart';
import '../../data/library_repository.dart';
import '../../widgets/moli_page_route.dart';
import '../../widgets/moli_snackbar.dart';
import '../library/library_controller.dart';
import '../reader/reader_screen.dart';
import 'book_source.dart';
import 'legado_engine.dart';
import 'source_service.dart';

/// Online book detail reached from a source search / explore result.
/// Fetches the full book info from the source, then adds the book (its
/// table of contents is fetched too) to the shelf and opens the reader.
class SourceBookDetailScreen extends StatefulWidget {
  const SourceBookDetailScreen({
    super.key,
    required this.source,
    required this.item,
  });

  final BookSource source;
  final SourceBookItem item;

  @override
  State<SourceBookDetailScreen> createState() => _SourceBookDetailScreenState();
}

class _SourceBookDetailScreenState extends State<SourceBookDetailScreen> {
  SourceBookInfo? _info;
  Book? _existing;
  String? _error;
  bool _loading = true;
  bool _adding = false;

  LibraryRepository get _repository =>
      context.read<LibraryController>().repository;

  @override
  void initState() {
    super.initState();
    _load();
  }

  String _friendly(Object error) {
    final message = error.toString();
    for (final prefix in const [
      'SourceHttpException: ',
      'SourceRuleException: ',
      'LegadoJsException: ',
      'FormatException: ',
    ]) {
      if (message.startsWith(prefix)) {
        return message.substring(prefix.length).trim();
      }
    }
    return '加载失败，请稍后重试';
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final service = SourceService.instanceFor(_repository);
      final info = await service.bookInfo(widget.source, widget.item.bookUrl);
      final existing = await service.findOnlineBook(
        widget.source.bookSourceUrl,
        widget.item.bookUrl,
      );
      if (!mounted) return;
      setState(() {
        _info = info;
        _existing = existing;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = _friendly(error);
      });
    }
  }

  Future<void> _addToShelf() async {
    if (_adding) return;
    setState(() => _adding = true);
    final controller = context.read<LibraryController>();
    try {
      final service = SourceService.instanceFor(controller.repository);
      final id = await service.addToShelf(widget.source, widget.item);
      final book = await controller.repository.getBook(id);
      if (!mounted) return;
      setState(() {
        _adding = false;
        _existing = book;
      });
      await controller.reload();
      if (!mounted) return;
      showMoliSnackBar(context, '已加入书架');
      if (book != null) _openReader(book);
    } catch (error) {
      if (!mounted) return;
      setState(() => _adding = false);
      showMoliSnackBar(context, _friendly(error), isError: true);
    }
  }

  void _openReader(Book book) {
    Navigator.of(context).push(
      MoliPageRoute<void>(
        builder: (_) => ReaderScreen(
          book: book,
          repository: _repository,
        ),
      ),
    );
  }

  Widget _topBar() {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 4, 6, 0),
      child: Row(
        children: [
          IconButton(
            tooltip: '返回',
            onPressed: () => Navigator.of(context).pop(),
            icon: const Icon(Icons.arrow_back_rounded),
          ),
          Expanded(
            child: Text(
              widget.source.bookSourceName.isEmpty
                  ? '书源详情'
                  : widget.source.bookSourceName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: MoliType.sans(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: scheme.onSurfaceVariant,
                letterSpacing: 0.5,
              ),
            ),
          ),
          IconButton(
            tooltip: '刷新',
            onPressed: _loading ? null : _load,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
    );
  }

  Widget _cover(String url) {
    final scheme = Theme.of(context).colorScheme;
    final fallback = Container(
      width: 96,
      height: 136,
      color: scheme.surfaceContainerHighest,
      child: Icon(Icons.menu_book_rounded, size: 32, color: scheme.onSurfaceVariant),
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: url.trim().isEmpty
          ? fallback
          : Image.network(
              url,
              width: 96,
              height: 136,
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => fallback,
            ),
    );
  }

  Widget _metaLine(String label, String value) {
    final scheme = Theme.of(context).colorScheme;
    if (value.trim().isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 64,
            child: Text(
              label,
              style: MoliType.sans(
                fontSize: 12.5,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value.trim(),
              style: MoliType.sans(
                fontSize: 13,
                color: scheme.onSurface,
                height: 1.45,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _body(SourceBookInfo info) {
    final scheme = Theme.of(context).colorScheme;
    final existing = _existing;
    final showCover = info.coverUrl.trim().isNotEmpty
        ? info.coverUrl
        : widget.item.coverUrl;
    final author = info.author.trim().isNotEmpty
        ? info.author.trim()
        : widget.item.author.trim();
    final intro = info.intro.trim().isNotEmpty
        ? info.intro.trim()
        : widget.item.intro.trim();
    final kind = info.kind.trim().isNotEmpty
        ? info.kind.trim()
        : widget.item.kind.trim();
    final words = info.wordCount.trim().isNotEmpty
        ? info.wordCount.trim()
        : widget.item.wordCount.trim();
    final lastChapter = info.lastChapter.trim().isNotEmpty
        ? info.lastChapter.trim()
        : widget.item.lastChapter.trim();
    final tags = kind
        .split(RegExp(r'[,，·]'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _cover(showCover),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      info.name.trim().isEmpty ? widget.item.title : info.name.trim(),
                      style: MoliType.serif(
                        fontSize: 26,
                        fontWeight: FontWeight.w700,
                        color: scheme.onSurface,
                        height: 1.2,
                      ),
                    ),
                    const SizedBox(height: 8),
                    if (author.isNotEmpty)
                      Text(
                        author,
                        style: MoliType.sans(
                          fontSize: 14,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    if (tags.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final tag in tags)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 9,
                                vertical: 5,
                              ),
                              decoration: BoxDecoration(
                                color: scheme.surfaceContainerHighest,
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Text(
                                tag,
                                style: MoliType.sans(
                                  fontSize: 11.5,
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 22),
          _metaLine('最新章节', lastChapter),
          _metaLine('字数', words),
          _metaLine('书源', widget.source.bookSourceName),
          const SizedBox(height: 10),
          Divider(color: scheme.outlineVariant.withValues(alpha: 0.5)),
          const SizedBox(height: 16),
          Text(
            '简介',
            style: MoliType.serif(
              fontSize: 19,
              fontWeight: FontWeight.w700,
              color: scheme.onSurface,
            ),
          ),
          const SizedBox(height: 10),
          SelectableText(
            intro.isEmpty ? '暂无简介' : intro,
            style: MoliType.sans(
              fontSize: 14.5,
              height: 1.7,
              color: scheme.onSurface,
            ),
          ),
          const SizedBox(height: 24),
          Text(
            '原文网址',
            style: MoliType.sans(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: scheme.onSurfaceVariant,
              letterSpacing: 0.5,
            ),
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: SelectableText(
                  info.bookUrl,
                  maxLines: 1,
                  style: MoliType.sans(
                    fontSize: 12.5,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
              IconButton(
                tooltip: '复制网址',
                onPressed: () async {
                  await Clipboard.setData(ClipboardData(text: info.bookUrl));
                  if (!mounted) return;
                  showMoliSnackBar(context, '已复制原文网址');
                },
                icon: const Icon(Icons.copy_rounded, size: 18),
              ),
            ],
          ),
          const SizedBox(height: 22),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              key: const ValueKey('source-detail-primary'),
              onPressed: _adding
                  ? null
                  : existing != null
                      ? () => _openReader(existing)
                      : _addToShelf,
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(52),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                ),
              ),
              child: _adding
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Text(
                      existing != null ? '开始阅读' : '加入书架并阅读',
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _errorView() {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 36),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.cloud_off_rounded, size: 36, color: scheme.onSurfaceVariant),
            const SizedBox(height: 14),
            Text(
              _error ?? '加载失败',
              textAlign: TextAlign.center,
              style: MoliType.sans(fontSize: 14, color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 18),
            OutlinedButton(
              onPressed: _load,
              child: const Text('重试'),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      backgroundColor: scheme.surface,
      body: SafeArea(
        child: Column(
          children: [
            _topBar(),
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : _error != null
                      ? _errorView()
                      : _body(_info!),
            ),
          ],
        ),
      ),
    );
  }
}
