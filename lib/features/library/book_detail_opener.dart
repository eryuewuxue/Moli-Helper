import 'dart:async' show unawaited;
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../data/library_repository.dart';
import '../../widgets/moli_page_route.dart';
import '../../widgets/moli_snackbar.dart';
import '../extensions/extension_models.dart';
import '../extensions/extension_screens.dart' show ExtensionDetailPage;
import '../extensions/extension_store.dart';
import '../reader/comic_reader_screen.dart' show ReaderContainer;
import 'book_detail_screen.dart';
import 'library_controller.dart';

/// 从阅读器/漫画/音频/TTS 的「更多功能」进入详情页，任何
/// 入口同一逻辑、只差 onShelf：
/// - 已入架（本地书恒入架）：书架详情 [BookDetailScreen]，
///   其「开始阅读」再 push 容器，返回仍回详情；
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
  ExtensionItem? item;
  try {
    final rawItem = await repository.getSetting('ext_item:${book.id}');
    if (rawItem != null && rawItem.isNotEmpty) {
      item = ExtensionItem.tryFromJson(jsonDecode(rawItem));
    }
    if (item == null) {
      final raw = await repository.getSetting('ext_book:${book.id}');
      if (raw != null && raw.isNotEmpty) {
        final meta = (jsonDecode(raw) as Map).cast<String, dynamic>();
        item = ExtensionItem.tryFromJson(meta['item']);
      }
    }
  } catch (_) {
    item = null;
  }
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
      builder: (_) => ExtensionDetailPage(extension: installed!, item: item!),
    ),
  );
  try {
    await controller?.reload(coalesce: true);
  } catch (_) {}
}
