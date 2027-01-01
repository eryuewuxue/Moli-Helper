import 'dart:async';

import 'package:flutter/material.dart';

import '../../data/library_repository.dart';
import '../../widgets/moli_sheet.dart';
import '../browser/embedded_web_page.dart';
import '../../widgets/moli_snackbar.dart';
import 'extension_models.dart';
import 'extension_open_url.dart';
import 'extension_store.dart';
import 'paragraph_comment_sheet.dart';
import 'paragraph_comments.dart';

/// 自定义按钮全链路：config.buttons / moli.ui.addButton 按 place
/// 渲染到发现/搜索/详情/目录/正文/四容器，点击 emit `button.tap`
/// ctx {buttonId, place, item?, chapter?}，handler 返回
/// {toast|message} 提示、{openUrl,cookies?} 内置浏览器、
/// {refresh:true} 回调当前页刷新、{comments,cursor?,hasMore?}
/// 原生评论抽屉（章评由扩展自己声明按钮打开，软件无固定入口）、
/// {drawerHtml} / {open:{mode:"drawer",url|html}} 抽屉网页。
Future<void> tapExtensionButton(
  BuildContext context, {
  required ExtensionStore store,
  required InstalledExtension extension,
  required ExtensionButton button,
  ExtensionItem? item,
  ExtensionChapter? chapter,
  Map<String, dynamic> extra = const {},
  Future<void> Function()? onRefresh,
}) async {
  try {
    final result = await store.emitEvent(extension, 'button.tap', {
      'buttonId': button.id,
      'place': button.place,
      if (item != null) 'item': ExtensionStore.jsItemJson(item),
      if (chapter != null) 'chapter': chapter.toJson(),
      ...extra,
    });
    if (!context.mounted) return;
    if (result is Map) {
      final copied = await applyExtensionCopyAction(result);
      if (!context.mounted) return;
      // 评论/抽屉返回（章评等由扩展自定义按钮自己打开）：
      // comments -> 原生评论抽屉；drawerHtml / open drawer -> 抽屉网页。
      // 滚动加载更多同按钮再 emit button.tap，ctx 带 cursor/page。
      final commentResult = parseParagraphCommentResult(result);
      if (commentResult != null &&
          (commentResult.comments.isNotEmpty || commentResult.openInDrawer)) {
        await _showExtensionButtonDrawer(
          context,
          title: button.label,
          initial: commentResult,
          baseUrl: extensionBaseUrlOf(extension.config),
          onLoadMore: (cursor, page) async {
            final more = await store.emitEvent(extension, 'button.tap', {
              'buttonId': button.id,
              'place': button.place,
              if (item != null) 'item': ExtensionStore.jsItemJson(item),
              if (chapter != null) 'chapter': chapter.toJson(),
              ...extra,
              if (cursor != null && cursor.isNotEmpty) 'cursor': cursor,
              'page': page,
              'loadMore': true,
            });
            return parseParagraphCommentResult(more) ??
                const ParagraphCommentResult();
          },
        );
        if (!context.mounted) return;
        if (result['refresh'] == true && onRefresh != null) {
          await onRefresh();
        }
        return;
      }
      final openUrl = extensionOpenUrlRequestOf(result);
      if (openUrl != null) {
        await openExtensionUrl(
          context,
          openUrl,
          baseUrl: extensionBaseUrlOf(extension.config),
          cookieProvider: (uri) =>
              store.runtimeFor(extension).cookieHeaderForUrl(uri.toString()),
        );
        if (!context.mounted) return;
      } else {
        final message = result['toast'] ?? result['message'];
        if (message != null && '$message'.trim().isNotEmpty) {
          showMoliSnackBar(context, '$message');
        } else if (copied != null) {
          showMoliSnackBar(context, '已复制');
        }
      }
      if (result['refresh'] == true && onRefresh != null) {
        await onRefresh();
      }
    }
  } catch (e) {
    if (context.mounted) showMoliSnackBar(context, '操作失败：$e');
  }
}

/// 自定义按钮返回的评论/抽屉内容：软件只出抽屉容器，
/// 标题用扩展按钮名，内容全由扩展返回决定。
Future<void> _showExtensionButtonDrawer(
  BuildContext context, {
  required String title,
  required ParagraphCommentResult initial,
  required String? baseUrl,
  required ParagraphCommentPageLoader onLoadMore,
}) async {
  final isDrawerPage =
      initial.openInDrawer &&
      ((initial.openUrl != null && initial.openUrl!.isNotEmpty) ||
          (initial.drawerHtml != null && initial.drawerHtml!.isNotEmpty));
  await showMoliSheet<void>(
    context: context,
    builder: (sheetContext) => SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(0, 4, 0, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!isDrawerPage) SheetHeading(title: title),
            Flexible(
              child: isDrawerPage
                  ? SizedBox(
                      height: MediaQuery.sizeOf(sheetContext).height * 0.72,
                      child: EmbeddedWebPage(
                        url: initial.openUrl == null
                            ? null
                            : resolveExtensionOpenUrl(
                                initial.openUrl!,
                                baseUrl: initial.baseUrl ?? baseUrl,
                              )?.toString(),
                        cookies: initial.cookies,
                        html: initial.drawerHtml,
                      ),
                    )
                  : SizedBox(
                      height: MediaQuery.sizeOf(sheetContext).height * 0.72,
                      child: ParagraphCommentList(
                        initial: initial,
                        onLoadMore: onLoadMore,
                      ),
                    ),
            ),
          ],
        ),
      ),
    ),
  );
}

/// 按 place 加载按钮的横滑 chips 行（发现/搜索/目录工具栏）。
/// 无按钮时不占位。ext 与 bookId 二选一：bookId 时按书解析扩展。
class ExtensionButtonChips extends StatefulWidget {
  const ExtensionButtonChips({
    super.key,
    required this.store,
    required this.place,
    this.extension,
    this.bookId,
    this.chapterId,
    this.item,
    this.onRefresh,
  });

  final ExtensionStore store;
  final String place;
  final InstalledExtension? extension;
  final String? bookId;
  final String? chapterId;
  final ExtensionItem? item;
  final Future<void> Function()? onRefresh;

  @override
  State<ExtensionButtonChips> createState() => _ExtensionButtonChipsState();
}

class _ExtensionButtonChipsState extends State<ExtensionButtonChips> {
  List<ExtensionButton> _buttons = const [];
  InstalledExtension? _ext;
  ExtensionItem? _item;
  ExtensionChapter? _chapter;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    var ext = widget.extension;
    var item = widget.item;
    ExtensionChapter? chapter;
    if (ext == null && widget.bookId != null) {
      final ctx = await widget.store.extensionContextForBook(
        widget.bookId!,
        chapterId: widget.chapterId,
      );
      if (ctx == null) return;
      ext = ctx.ext;
      item ??= ctx.item;
      chapter = ctx.chapter;
    }
    if (ext == null) return;
    final buttons = await widget.store.buttonsFor(ext, widget.place);
    if (!mounted || buttons.isEmpty) return;
    setState(() {
      _ext = ext;
      _item = item;
      _chapter = chapter;
      _buttons = buttons;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_buttons.isEmpty || _ext == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            for (final b in _buttons)
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: ActionChip(
                  key: ValueKey('ext-button-${b.place}-${b.id}'),
                  label: Text(
                    b.icon == null || b.icon!.isEmpty
                        ? b.label
                        : '${b.icon} ${b.label}',
                  ),
                  onPressed: () => tapExtensionButton(
                    context,
                    store: widget.store,
                    extension: _ext!,
                    button: b,
                    item: _item,
                    chapter: _chapter,
                    onRefresh: widget.onRefresh,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// 抽屉里的自定义按钮行（详情更多/四容器更多功能）。
/// 无按钮不占位；点击先关抽屉再执行（openUrl 不与抽屉叠层）。
class ExtensionButtonTiles extends StatelessWidget {
  const ExtensionButtonTiles({
    super.key,
    required this.repository,
    required this.place,
    required this.bookId,
    this.chapterId,
    this.onRefresh,
  });

  final LibraryRepository repository;
  final String place;
  final String bookId;
  final String? chapterId;
  final Future<void> Function()? onRefresh;

  @override
  Widget build(BuildContext context) {
    final store = ExtensionStore(repository);
    return FutureBuilder(
      future: () async {
        final ctx = await store.extensionContextForBook(
          bookId,
          chapterId: chapterId,
        );
        if (ctx == null) return null;
        final buttons = await store.buttonsFor(ctx.ext, place);
        // 容器 place 别名互通：reader.menu/comic.menu/player.controls
        // 任一声明都在四容器更多功能出现，扩展不必逐容器重复声明。
        final alias = place == 'reader.menu'
            ? const ['comic.menu', 'player.controls']
            : place == 'comic.menu'
            ? const ['reader.menu', 'player.controls']
            : place == 'player.controls'
            ? const ['reader.menu', 'comic.menu']
            : const <String>[];
        final all = [...buttons];
        for (final a in alias) {
          for (final b in await store.buttonsFor(ctx.ext, a)) {
            if (!all.any((x) => x.id == b.id)) all.add(b);
          }
        }
        return (ctx: ctx, buttons: all);
      }(),
      builder: (context, snapshot) {
        final data = snapshot.data;
        if (data == null || data.buttons.isEmpty) {
          return const SizedBox.shrink();
        }
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final b in data.buttons)
              ListTile(
                key: ValueKey('ext-button-${b.place}-${b.id}'),
                dense: true,
                leading: const Icon(Icons.extension_outlined),
                title: Text(
                  b.icon == null || b.icon!.isEmpty
                      ? b.label
                      : '${b.icon} ${b.label}',
                ),
                onTap: () {
                  Navigator.of(context).pop();
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (context.mounted) {
                      unawaited(
                        tapExtensionButton(
                          context,
                          store: store,
                          extension: data.ctx.ext,
                          button: b,
                          item: data.ctx.item,
                          chapter: data.ctx.chapter,
                          onRefresh: onRefresh,
                        ),
                      );
                    }
                  });
                },
              ),
          ],
        );
      },
    );
  }
}

/// 条目长按自定义菜单（item.longPress）：无按钮时不弹。
Future<void> showExtensionItemLongPressMenu(
  BuildContext context, {
  required ExtensionStore store,
  required InstalledExtension extension,
  required ExtensionItem item,
  Future<void> Function()? onRefresh,
}) async {
  final buttons = await store.buttonsFor(extension, 'item.longPress');
  if (!context.mounted || buttons.isEmpty) return;
  await showMoliSheet<void>(
    context: context,
    builder: (sheetContext) => SafeArea(
      top: false,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 4),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                item.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
          for (final b in buttons)
            ListTile(
              key: ValueKey('ext-button-item.longPress-${b.id}'),
              leading: const Icon(Icons.extension_outlined),
              title: Text(
                b.icon == null || b.icon!.isEmpty
                    ? b.label
                    : '${b.icon} ${b.label}',
              ),
              onTap: () {
                Navigator.of(sheetContext).pop();
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (context.mounted) {
                    unawaited(
                      tapExtensionButton(
                        context,
                        store: store,
                        extension: extension,
                        button: b,
                        item: item,
                        onRefresh: onRefresh,
                      ),
                    );
                  }
                });
              },
            ),
          const SizedBox(height: 12),
        ],
      ),
    ),
  );
}
