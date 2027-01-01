import 'dart:async' show unawaited;
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../data/library_repository.dart';
import '../../widgets/moli_page_route.dart';
import '../../widgets/moli_snackbar.dart';
import '../extensions/extension_models.dart';
import '../extensions/extension_screens.dart'
    show ExtensionDetailPage, ExtensionPlusPage;
import '../extensions/extension_store.dart';
import '../reader/comic_reader_screen.dart' show ReaderContainer;
import 'book_detail_screen.dart';
import 'library_controller.dart';

/// 扩展+条目已加入宝藏后打开详情（batch216）：扩展+自己
/// 设计了页面（plusPage/getPlusPage，含手动移入扩展+的）
/// 就进它自己的详情网页 [ExtensionPlusPage]（ctx 带
/// action='detail' 与 item，同扩展+内点条目）；没设计
/// 页面的扩展+、普通扩展、本地书返回 null，调用方走
/// 软件默认详情。扩展已卸载/条目元数据缺失同样返回
/// null 回默认详情（书架行还在，默认详情能打开），不挡路。
/// 只判「是不是扩展+ + 有没有自有页」，不查入架状态：
/// 宝藏、预览、容器更多功能等入口一致（batch223），
/// 加入宝藏走扩展+自己的 moli://shelf 接口。
Future<Widget?> resolvePlusShelfDetailPage(
  BuildContext context, {
  required Book book,
  required LibraryRepository repository,
}) async {
  if (book.format != 'extension') return null;
  final parts = book.id.split(':');
  final extId = parts.length >= 3 && parts.first == 'ext' ? parts[1] : null;
  if (extId == null) return null;
  ExtensionStore store;
  try {
    store = Provider.of<ExtensionStore>(context, listen: false);
  } catch (_) {
    store = ExtensionStore(repository);
  }
  try {
    InstalledExtension? installed;
    for (final e in await store.list()) {
      if (e.config.id == extId) {
        installed = e;
        break;
      }
    }
    if (installed == null) return null;
    if (!ExtensionStore.isPlus(installed, await store.plusIds())) return null;
    if (!ExtensionStore.hasPlusPage(installed)) return null;
    final item = await _loadExtensionItem(repository, book.id);
    if (item == null) return null;
    return ExtensionPlusPage(
      store: store,
      extension: installed,
      detailItem: item,
    );
  } catch (_) {
    return null;
  }
}

/// 条目元数据：小键 ext_item 优先、旧大键 ext_book 兜底
/// （与书架详情同取法）。
Future<ExtensionItem?> _loadExtensionItem(
  LibraryRepository repository,
  String bookId,
) async {
  try {
    final rawItem = await repository.getSetting('ext_item:$bookId');
    if (rawItem != null && rawItem.isNotEmpty) {
      final item = ExtensionItem.tryFromJson(jsonDecode(rawItem));
      if (item != null) return item;
    }
    final raw = await repository.getSetting('ext_book:$bookId');
    if (raw != null && raw.isNotEmpty) {
      final meta = (jsonDecode(raw) as Map).cast<String, dynamic>();
      return ExtensionItem.tryFromJson(meta['item']);
    }
  } catch (_) {}
  return null;
}

/// 从阅读器/漫画/音频/TTS 的「更多功能」进入详情页，任何
/// 入口同一逻辑、只差 onShelf：
/// - 扩展+条目且扩展+有自有页（入架与否都一样）：
///   扩展+自己的详情网页（batch216/223，
///   [resolvePlusShelfDetailPage]）；
/// - 已入架其余（本地书恒入架）：书架详情
///   [BookDetailScreen]，其「开始阅读」再 push 容器，
///   返回仍回详情；
/// - 未入架的扩展预览书：不在书架列表里，书架详情会因
///   找不到行直接退出，改走扩展详情 [ExtensionDetailPage]
///   （同一骨架，加入书架键为未入架态）。
/// 扩展已卸载/元数据缺失时明确提示，不静默无反应。
Future<void> openBookDetailPage(
  BuildContext context, {
  required Book book,
  required LibraryRepository repository,
}) async {
  LibraryController? controller;
  try {
    controller = Provider.of<LibraryController>(context, listen: false);
  } catch (_) {
    controller = null;
  }
  final onShelf =
      controller?.allItems.any((e) => e.book.id == book.id) ?? false;
  if (book.format == 'extension') {
    // batch216/223：扩展+条目进扩展+自己的详情页，入架
    // 与否一致；没设计页面（或已卸载/元数据缺失）才落默认。
    final plusPage = await resolvePlusShelfDetailPage(
      context,
      book: book,
      repository: repository,
    );
    if (plusPage != null) {
      if (!context.mounted) return;
      await Navigator.of(context)
          .push<void>(MoliPageRoute<void>(builder: (_) => plusPage));
      try {
        await controller?.reload(coalesce: true);
      } catch (_) {}
      return;
    }
    if (!context.mounted) return;
  }
  if (book.format != 'extension' || onShelf) {
    if (controller == null) {
      showMoliSnackBar(context, '详情页暂不可用');
      return;
    }
    final navigator = Navigator.of(context);
    await navigator.push<bool>(
      MoliPageRoute<bool>(
        builder: (_) => BookDetailScreen(
          bookId: book.id,
          onRead: (fresh) {
            unawaited(
              navigator.push<void>(
                MoliPageRoute<void>(
                  builder: (_) => ReaderContainer(
                    book: fresh.book,
                    repository: repository,
                    onReselectSource: () =>
                        controller!.rebindBookSource(fresh.book.id),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
    try {
      await controller.reload(coalesce: true);
    } catch (_) {
      // 书架刷新失败不挡返回阅读。
    }
    return;
  }

  // 未入架扩展预览：按 bookId 前缀解析扩展 id，元数据小键
  // ext_item 优先、旧大键 ext_book 兜底（与书架详情同取法）。
  ExtensionStore? store;
  try {
    store = Provider.of<ExtensionStore>(context, listen: false);
  } catch (_) {
    store = ExtensionStore(repository);
  }
  final parts = book.id.split(':');
  final extId = parts.length >= 3 && parts.first == 'ext' ? parts[1] : null;
  final item = await _loadExtensionItem(repository, book.id);
  InstalledExtension? installed;
  if (extId != null) {
    try {
      for (final e in await store.list()) {
        if (e.config.id == extId) {
          installed = e;
          break;
        }
      }
    } catch (_) {
      installed = null;
    }
  }
  if (!context.mounted) return;
  if (installed == null || item == null) {
    showMoliSnackBar(context, '扩展信息不可用，无法打开详情页');
    return;
  }
  await Navigator.of(context).push<void>(
    MoliPageRoute<void>(
      builder: (_) => ExtensionDetailPage(extension: installed!, item: item),
    ),
  );
  try {
    await controller?.reload(coalesce: true);
  } catch (_) {}
}
