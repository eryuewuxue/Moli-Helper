import 'dart:async';

import 'package:flutter/material.dart';

import '../../widgets/moli_spinner.dart';

import '../../core/app_theme.dart';
import '../../data/library_repository.dart';
import '../../widgets/floating_button.dart';
import '../../widgets/moli_floating_page.dart';
import '../../widgets/moli_page_route.dart';
import '../library/user_error.dart';

/// In-book full-text search (1.0.3). Debounced, generation-cancelled:
/// a newer keystroke abandons the stale scan. Tapping a result pops
/// with the [BookSearchHit] so the reader jumps to its anchor.
///
/// Top row follows the standalone-floating-button rule: back button,
/// search capsule and clear button are separate floating surfaces.
class BookSearchScreen extends StatefulWidget {
  const BookSearchScreen({
    super.key,
    required this.book,
    required this.repository,
    this.initialQuery = '',
  });

  final Book book;
  final LibraryRepository repository;
  final String initialQuery;

  @override
  State<BookSearchScreen> createState() => _BookSearchScreenState();
}

class _BookSearchScreenState extends State<BookSearchScreen> {
  final _focusNode = FocusNode();
  late final TextEditingController _controller;
  Timer? _debounce;
  int _generation = 0;
  bool _searching = false;
  String _searchedQuery = '';
  String? _searchError;
  List<BookSearchHit> _hits = const [];

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialQuery);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      // batch142: keyboard / whole-book scan wait for entrance.
      await waitForRouteTransition(context);
      if (!mounted) return;
      if (widget.initialQuery.trim().isNotEmpty) {
        _runSearch();
      } else {
        _focusNode.requestFocus();
      }
    });
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _onChanged(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 280), _runSearch);
    setState(() {});
  }

  Future<void> _runSearch() async {
    // A submitted search supersedes any pending debounce tick;
    // otherwise the timer fires afterwards, bumps the generation
    // and discards the submitted search's results (double scan).
    _debounce?.cancel();
    final query = _controller.text.trim();
    final generation = ++_generation;
    if (query.isEmpty) {
      setState(() {
        _hits = const [];
        _searching = false;
        _searchedQuery = '';
        _searchError = null;
      });
      return;
    }
    setState(() {
      _searching = true;
      _searchError = null;
    });
    try {
      final hits = await widget.repository.searchInBook(
        widget.book,
        query,
        shouldCancel: () => generation != _generation || !mounted,
      );
      if (!mounted || generation != _generation) return;
      setState(() {
        _hits = hits;
        _searchedQuery = query;
      });
    } catch (error) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _hits = const [];
        _searchedQuery = query;
        _searchError = userFacingErrorMessage(error, '搜索失败，请重试。');
      });
    } finally {
      // Whatever happened — success, failure, cancellation — the
      // spinner must not stick. A superseded generation leaves the
      // flag to the newer search that owns it now.
      if (mounted && generation == _generation && _searching) {
        setState(() => _searching = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final showStatus = _searching || _searchedQuery.isNotEmpty;
    // 悬浮头：返回圆钮 + 搜索胶囊不占布局流，结果从其下滚过
    // （上下模糊带由脚手架提供，滚动时关 blur）。
    return MoliFloatingScaffold(
      title: '书内搜索',
      center: MoliFloatingCapsule(
        key: const ValueKey('fulltext-search-capsule'),
        padding: const EdgeInsets.symmetric(horizontal: 6),
        child: TextField(
          key: const ValueKey('fulltext-search-field'),
          controller: _controller,
          focusNode: _focusNode,
          textAlign: TextAlign.center,
          textInputAction: TextInputAction.search,
          onChanged: _onChanged,
          onSubmitted: (_) => _runSearch(),
          decoration: InputDecoration(
            hintText: '在《${widget.book.title}》中搜索',
            hintStyle: MoliType.sans(
              fontSize: 14,
              color: scheme.onSurfaceVariant,
            ),
            hintMaxLines: 1,
            suffixIcon: _controller.text.isEmpty
                ? null
                : IconButton(
                    key: const ValueKey('fulltext-search-clear'),
                    icon: const Icon(Icons.close_rounded, size: 18),
                    tooltip: '清除搜索词',
                    visualDensity: VisualDensity.compact,
                    onPressed: () {
                      _controller.clear();
                      _onChanged('');
                    },
                  ),
            suffixIconConstraints: const BoxConstraints(
              minWidth: 38,
              minHeight: 38,
            ),
            border: InputBorder.none,
            isDense: true,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 12,
              vertical: 13,
            ),
          ),
          style: MoliType.sans(fontSize: 15, color: scheme.onSurface),
        ),
      ),
      body: ListView.builder(
        padding: EdgeInsets.fromLTRB(
          16,
          MoliFloatingScaffold.topPadding(context) + 4,
          16,
          MoliFloatingScaffold.bottomPadding(context),
        ),
        itemCount:
            _hits.length + (showStatus ? 1 : 0) + (_hits.isEmpty ? 1 : 0),
        itemBuilder: (context, index) {
          var i = index;
          if (showStatus) {
            if (i == 0) {
              return _searching
                  ? const Padding(
                      padding: EdgeInsets.only(bottom: 10),
                      child: Center(
                        child: SizedBox(
                          width: 20,
                          height: 20,
                          child: MoliSpinner(strokeWidth: 2),
                        ),
                      ),
                    )
                  : Padding(
                      padding: const EdgeInsets.fromLTRB(4, 0, 4, 10),
                      child: Text(
                        _searchError ??
                            (_hits.isEmpty
                                ? '没有找到「$_searchedQuery」'
                                : '找到 ${_hits.length} 处${_hits.length >= 200 ? '（仅显示前 200 处）' : ''}'),
                        style: MoliType.sans(
                          fontSize: 12.5,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    );
            }
            i -= 1;
          }
          if (_hits.isEmpty) {
            return Padding(
              padding: const EdgeInsets.fromLTRB(16, 72, 16, 0),
              child: Text(
                _searchedQuery.isEmpty
                    ? '输入关键词，搜索全书正文。\n点结果即可跳到对应位置。'
                    : '换个关键词试试。',
                textAlign: TextAlign.center,
                style: MoliType.sans(
                  fontSize: 14,
                  height: 1.7,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            );
          }
          final hit = _hits[i];
          final matchStart = hit.excerptMatchStart.clamp(0, hit.excerpt.length);
          final matchEnd = (matchStart + hit.matchLength).clamp(
            matchStart,
            hit.excerpt.length,
          );
          // Theme card基准 (1.0.14).
          return Card(
            child: InkWell(
              borderRadius: MoliRadius.mediumBorder,
              onTap: () => Navigator.of(context).pop(hit),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 13, 16, 13),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      // chapterIndex counts volume pages,
                      // so it is not a chapter number.
                      hit.chapterTitle.isEmpty ? '正文' : hit.chapterTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: MoliType.sans(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: scheme.primary,
                      ),
                    ),
                    const SizedBox(height: 5),
                    Text.rich(
                      TextSpan(
                        children: [
                          TextSpan(text: hit.excerpt.substring(0, matchStart)),
                          TextSpan(
                            text: hit.excerpt.substring(matchStart, matchEnd),
                            style: TextStyle(
                              backgroundColor: scheme.primary.withValues(
                                alpha: 0.22,
                              ),
                              fontWeight: FontWeight.w700,
                              color: scheme.onSurface,
                            ),
                          ),
                          TextSpan(text: hit.excerpt.substring(matchEnd)),
                        ],
                      ),
                      style: MoliType.serif(
                        fontSize: 14.5,
                        height: 1.65,
                        color: scheme.onSurface,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}
