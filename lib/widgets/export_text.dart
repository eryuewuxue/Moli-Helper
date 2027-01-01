import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import '../core/app_theme.dart';
import 'book_cover.dart';
import 'moli_sheet.dart';
import 'moli_snackbar.dart';

/// Native SAF bridge (MainActivity), shared with backup export.
/// `file_selector`'s Android implementation does not override
/// `getSaveLocation`, so it throws `UnimplementedError` on every
/// Android device; Android saves go through ACTION_CREATE_DOCUMENT
/// instead, other platforms keep [getSaveLocation].
@visibleForTesting
const exportSaveChannel = MethodChannel('com.moli.reader/native_files');

/// MIME actually handed to the Android save picker, chosen by
/// the file name's extension so the MIME's canonical extension
/// IS the file's extension. DocumentsUI rewrites the suggested
/// name's suffix to the canonical extension of the MIME it is
/// given: `text/javascript` landed as `.javascript` on ColorOS,
/// and the batch212 workaround `application/octet-stream`
/// landed as `.bin` — that IS octet-stream's canonical
/// extension in Android's MimeTypeMap, so it must never be
/// handed to the picker for a named export. The native side
/// additionally renames the created document back to the
/// suggested name if a provider still rewrites the suffix
/// (MainActivity.onCreateDocumentResult), covering every export
/// that saves through [saveBytesViaNativeSavePicker] or the
/// backup channel: extensions/plus/bundles, direct-link /
/// dictionary / bubble rules, backup and layout-pack ZIPs,
/// text and images.
@visibleForTesting
String exportSaveMimeType(String fileName, String mimeType) {
  final dot = fileName.lastIndexOf('.');
  final ext = dot < 0 ? '' : fileName.substring(dot + 1).toLowerCase();
  const byExtension = <String, String>{
    'js': 'application/javascript',
    'mjs': 'application/javascript',
    'json': 'application/json',
    'zip': 'application/zip',
    'txt': 'text/plain',
    'md': 'text/markdown',
    'png': 'image/png',
    'jpg': 'image/jpeg',
    'jpeg': 'image/jpeg',
    'gif': 'image/gif',
    'webp': 'image/webp',
    'bmp': 'image/bmp',
    'avif': 'image/avif',
    'heic': 'image/heic',
    'heif': 'image/heif',
    'svg': 'image/svg+xml',
  };
  // Unknown extension: keep the caller's MIME; the native
  // rename-back restores the suggested name if the provider
  // rewrites its suffix.
  return byExtension[ext] ?? mimeType;
}

/// Picks a save location natively and streams [bytes] into it via
/// a temp file (native side copies in chunks). Returns false when
/// the user cancels; on copy failure the empty document the system
/// created at pick time is removed before rethrowing.
/// Also used to export .js files.
Future<bool> saveBytesViaNativeSavePicker({
  required Uint8List bytes,
  required String fileName,
  required String mimeType,
  MethodChannel channel = exportSaveChannel,
}) async {
  final uri = await channel.invokeMethod<String>('createDocument', {
    'suggestedName': fileName,
    'mimeType': exportSaveMimeType(fileName, mimeType),
  });
  if (uri == null) return false;
  final temp = File(
    '${Directory.systemTemp.path}/moli_export_'
    '${DateTime.now().microsecondsSinceEpoch}.tmp',
  );
  try {
    await temp.writeAsBytes(bytes, flush: true);
    await channel.invokeMethod<void>('copyFileToUri', {
      'sourcePath': temp.path,
      'uri': uri,
    });
    return true;
  } catch (_) {
    try {
      await channel.invokeMethod<void>('deleteDocument', {'uri': uri});
    } catch (_) {
      // Cleanup only; the original error is what propagates.
    }
    rethrow;
  } finally {
    try {
      if (await temp.exists()) await temp.delete();
    } catch (_) {}
  }
}

/// Saves [text] as a file through the platform save dialog (Android
/// SAF / desktop save panel). Where no save dialog exists (iOS in this
/// plugin version, web quirks), degrades to a copy sheet so the user
/// can copy it themselves. Returns a user-facing result message, or
/// null when the user cancelled.
///
/// 1.0.10: the degrade path no longer copies to the clipboard on its
/// own — opening the sheet must never silently overwrite whatever the
/// user had copied. Copying happens only when the user taps 「复制」.
Future<String?> saveTextFile(
  BuildContext context, {
  required String fileName,
  required String text,
  String mimeType = 'text/plain',
}) async {
  try {
    final bytes = Uint8List.fromList(utf8.encode(text));
    if (Platform.isAndroid) {
      final saved = await saveBytesViaNativeSavePicker(
        bytes: bytes,
        fileName: fileName,
        mimeType: mimeType,
      );
      return saved ? '已保存 $fileName' : null; // null = user cancelled
    }
    final location = await getSaveLocation(suggestedName: fileName);
    if (location == null) return null; // user cancelled
    final file = XFile.fromData(bytes, mimeType: mimeType, name: fileName);
    await file.saveTo(location.path);
    return '已保存到 ${location.path}';
  } catch (_) {
    if (!context.mounted) return '保存不可用，内容未复制';
    await showCopyTextSheet(context, title: '保存不可用', text: text);
    return '可点「复制」后粘贴保存为 $fileName';
  }
}

/// Saves binary [bytes] through the platform save dialog (Android
/// SAF / desktop save panel). Returns a user-facing result message,
/// or null when the user cancelled. Throws on save failure so the
/// caller can show its own error (batch203 layout-pack export).
Future<String?> saveBytesFile({
  required String fileName,
  required Uint8List bytes,
  required String mimeType,
}) async {
  if (Platform.isAndroid) {
    final saved = await saveBytesViaNativeSavePicker(
      bytes: bytes,
      fileName: fileName,
      mimeType: mimeType,
    );
    return saved ? '已保存 $fileName' : null;
  }
  final location = await getSaveLocation(suggestedName: fileName);
  if (location == null) return null;
  await XFile.fromData(
    bytes,
    mimeType: mimeType,
    name: fileName,
  ).saveTo(location.path);
  return '已保存到 ${location.path}';
}

/// One entry in the image-share preview: quoted text plus its source
/// line and, when the caller knows it, the book it came from (drives
/// the cover/title/author header of the share card). [coverBytes]
/// null falls back to the generated typographic cover.
class ShareItem {
  const ShareItem({
    required this.text,
    this.source = '',
    this.bookTitle = '',
    this.author = '',
    this.coverBytes,
    this.coverSeed = '',
    this.continued = false,
  });
  final String text;
  final String source;
  final String bookTitle;
  final String author;
  final Uint8List? coverBytes;

  /// Stable seed for the generated cover palette (usually book id).
  final String coverSeed;

  /// True for a page-split continuation of the previous item: the
  /// card marks it （续） instead of repeating the source line.
  final bool continued;
}

/// Visual style of the share card (1.0.10). 素笺 = warm paper,
/// 夜航 = deep night blue, 极简 = plain surface.
enum ShareCardStyle {
  sujian('素笺'),
  yehang('夜航'),
  jian('极简');

  const ShareCardStyle(this.label);
  final String label;
}

class _StylePalette {
  const _StylePalette({
    required this.background,
    required this.ink,
    required this.muted,
    required this.accent,
    required this.divider,
  });
  final Color background;
  final Color ink;
  final Color muted;
  final Color accent;
  final Color divider;
}

_StylePalette _paletteFor(ShareCardStyle style, ColorScheme scheme) =>
    switch (style) {
      ShareCardStyle.sujian => const _StylePalette(
        background: Color(0xFFFAF5EA),
        ink: Color(0xFF33302A),
        muted: Color(0xFF6B6152),
        accent: Color(0xFF33506B),
        divider: Color(0xFFE3D9C4),
      ),
      ShareCardStyle.yehang => const _StylePalette(
        background: Color(0xFF16283C),
        ink: Color(0xFFF4EFE2),
        muted: Color(0xFF9DB2C4),
        accent: Color(0xFFD9C48F),
        divider: Color(0xFF2C4358),
      ),
      ShareCardStyle.jian => _StylePalette(
        background: scheme.surfaceContainerLowest,
        ink: scheme.onSurface,
        muted: scheme.onSurfaceVariant,
        accent: scheme.primary,
        divider: scheme.outlineVariant,
      ),
    };

/// Share-card pagination (batch235): bookmarks/highlights/notes share
/// as images only — never text/txt. Long selections split into
/// several card pages so nothing is truncated: each page holds about
/// [shareCardMaxLinesPerPage] estimated body lines (15px serif at
/// ~20 CJK glyphs per line on a phone-width card), a single over-long
/// item is cut at a paragraph/sentence boundary into continuation
/// segments, and every character of every item lands on some page.
const shareCardMaxLinesPerPage = 32;
const _shareCharsPerLine = 20;

/// Estimated rendered body lines for [text] on the share card.
@visibleForTesting
int shareCardEstimatedLines(String text) {
  var lines = 0;
  for (final paragraph in text.split('\n')) {
    final runes = paragraph.runes.length;
    lines += runes == 0
        ? 1
        : (runes + _shareCharsPerLine - 1) ~/ _shareCharsPerLine;
  }
  return lines == 0 ? 1 : lines;
}

/// Splits [items] into card pages, preserving order and full text.
/// Pure and tested: joining every page segment's text reproduces the
/// original items' text exactly.
List<List<ShareItem>> paginateShareItems(List<ShareItem> items) {
  final pages = <List<ShareItem>>[];
  var page = <ShareItem>[];
  var usedLines = 0;

  void flush() {
    if (page.isEmpty) return;
    pages.add(page);
    page = <ShareItem>[];
    usedLines = 0;
  }

  for (final item in items) {
    var rest = item.text;
    var firstSegment = true;
    while (true) {
      final room = shareCardMaxLinesPerPage - usedLines;
      if (room <= 0) {
        flush();
        continue;
      }
      final restLines = shareCardEstimatedLines(rest);
      // Source line + divider spacing cost ~2 lines on the segment
      // that carries the source (the last one).
      if (restLines + 2 <= room) {
        page.add(
          ShareItem(
            text: rest,
            source: item.source,
            bookTitle: item.bookTitle,
            author: item.author,
            coverBytes: item.coverBytes,
            coverSeed: item.coverSeed,
            continued: !firstSegment,
          ),
        );
        usedLines += restLines + 2;
        break;
      }
      if (page.isNotEmpty && room < 8) {
        // Too little room to start this item here; keep it whole on
        // the next page instead of stranding a few lines.
        flush();
        continue;
      }
      // Cut a segment that fits this page, preferring a paragraph,
      // then sentence, then line boundary near the budget.
      final budgetRunes = (room - 2) * _shareCharsPerLine;
      final cut = _shareCutIndex(rest, budgetRunes);
      page.add(
        ShareItem(
          text: rest.substring(0, cut),
          bookTitle: item.bookTitle,
          author: item.author,
          coverBytes: item.coverBytes,
          coverSeed: item.coverSeed,
          continued: !firstSegment,
        ),
      );
      rest = rest.substring(cut);
      firstSegment = false;
      flush();
    }
  }
  flush();
  return pages;
}

/// Rune-safe cut index into [text] at or before [budgetRunes] runes,
/// preferring the last paragraph/sentence/line break in the back
/// half of the budget; never 0 and never splitting a surrogate pair
/// (indexes are UTF-16 offsets derived from rune boundaries).
int _shareCutIndex(String text, int budgetRunes) {
  final runes = text.runes.toList(growable: false);
  if (runes.length <= budgetRunes) return text.length;
  final budget = math.max(1, budgetRunes);
  // UTF-16 offset of each rune boundary.
  final offsets = <int>[0];
  for (final rune in runes) {
    offsets.add(offsets.last + (rune > 0xFFFF ? 2 : 1));
  }
  final floor = budget ~/ 2;
  for (final marker in const ['\n\n', '。', '！', '？', '；', '\n', '，']) {
    var best = -1;
    for (var i = floor; i < budget; i++) {
      final end = offsets[i + 1];
      if (end >= marker.length &&
          text.substring(end - marker.length, end) == marker) {
        best = end;
      }
    }
    if (best > 0) return best;
  }
  return offsets[budget];
}

/// Pixel caps for one share-card page PNG: a page is line-budgeted,
/// so 3x stays crisp and bounded; the ratio only drops below 3 when
/// a huge system font makes the laid-out page taller/wider than the
/// caps (content is still whole, never truncated).
const shareCardMaxPixelHeight = 6000.0;
const shareCardMaxPixelWidth = 2400.0;

double shareCardPixelRatio(Size size) {
  if (size.width <= 0 || size.height <= 0) return 3.0;
  return math.min(
    3.0,
    math.min(
      shareCardMaxPixelHeight / size.height,
      shareCardMaxPixelWidth / size.width,
    ),
  );
}

const _shareChannel = MethodChannel('com.moli.reader/share');

/// Hands PNG [images] to the Android system share sheet as image/png
/// (single ACTION_SEND, several ACTION_SEND_MULTIPLE via FileProvider
/// cache files). False where no share target/channel exists. There
/// is deliberately no text/txt share path for bookmarks, highlights
/// or notes (batch235).
Future<bool> shareImagesViaSystem(List<Uint8List> images) async {
  if (images.isEmpty) return false;
  try {
    return await _shareChannel.invokeMethod<bool>('shareImages', {
          'images': images,
        }) ??
        false;
  } catch (_) {
    return false;
  }
}

/// Saves PNG [bytes] to the photo gallery （相册） through the
/// native MediaStore path (1.0.22): Android 10+ needs no
/// permission; Android 9 and below asks for the storage
/// permission at tap time. Returns 'saved', 'permissionDenied'
/// or 'failed'; null when the native channel is absent (tests /
/// non-Android), where the caller falls back to the save dialog.
Future<String?> savePngToGallery(Uint8List bytes, String name) =>
    saveImageToGallery(bytes, name, 'image/png');

/// Same gallery path for an EPUB illustration's original bytes
/// (1.0.25 long-press 保存图片）: [mimeType] travels to the
/// native MediaStore insert so JPEG/GIF/WebP/SVG plates are
/// saved as themselves, not mislabelled PNG. Permission
/// behaviour identical to [savePngToGallery].
Future<String?> saveImageToGallery(
  Uint8List bytes,
  String name,
  String mimeType,
) async {
  try {
    return await _shareChannel.invokeMethod<String>('saveImageToGallery', {
      'bytes': bytes,
      'name': name,
      'mimeType': mimeType,
    });
  } on MissingPluginException {
    return null;
  } catch (_) {
    return 'failed';
  }
}

/// Copy-only sheet: the [saveTextFile] fallback when no save dialog
/// exists. Not a share path — copying happens only on the user's tap.
Future<void> showCopyTextSheet(
  BuildContext context, {
  required String title,
  required String text,
}) async {
  await showMoliSheet<void>(
    context: context,
    builder: (sheetContext) => _CopyTextSheet(title: title, text: text),
  );
}

class _CopyTextSheet extends StatelessWidget {
  const _CopyTextSheet({required this.title, required this.text});
  final String title;
  final String text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            MoliSpace.xl,
            MoliSpace.lg,
            MoliSpace.xl,
            MoliSpace.xs,
          ),
          child: Text(
            title,
            style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w700),
          ),
        ),
        Flexible(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(
              MoliSpace.xl,
              MoliSpace.sm,
              MoliSpace.xl,
              MoliSpace.lg,
            ),
            child: SelectableText(
              text,
              style: TextStyle(
                fontSize: 13.5,
                height: 1.7,
                color: scheme.onSurface,
              ),
            ),
          ),
        ),
        Divider(height: 1, color: scheme.outlineVariant),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
              MoliSpace.lg,
              MoliSpace.md,
              MoliSpace.lg,
              MoliSpace.md,
            ),
            child: FilledButton.icon(
              style: FilledButton.styleFrom(
                minimumSize: const Size(0, 56),
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 12,
                ),
                textStyle: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  height: 1.25,
                ),
              ),
              onPressed: () async {
                try {
                  await Clipboard.setData(ClipboardData(text: text));
                  if (context.mounted) {
                    showMoliSnackBar(context, '已复制');
                    Navigator.of(context).pop();
                  }
                } catch (_) {
                  if (context.mounted) {
                    showMoliSnackBar(context, '复制失败，可长按文字手动复制');
                  }
                }
              },
              icon: const Icon(Icons.content_copy_rounded, size: 18),
              label: const Text('复制', maxLines: 1),
            ),
          ),
        ),
      ],
    );
  }
}

/// Image-share preview (batch235): style picker （素笺/夜航/极简） and
/// the typeset card pages exactly as they will be shared/saved.
/// 分享 renders every page to PNG and hands the images to the system
/// share sheet; 存图 saves every page to the gallery. No text/txt
/// or clipboard path: content is complete across pages, never
/// truncated.
Future<void> showSharePreview(
  BuildContext context, {
  required String title,
  required List<ShareItem> items,
}) async {
  await showMoliSheet<void>(
    context: context,
    builder: (sheetContext) => _SharePreviewSheet(title: title, items: items),
  );
}

class _SharePreviewSheet extends StatefulWidget {
  const _SharePreviewSheet({required this.title, required this.items});

  final String title;
  final List<ShareItem> items;

  @override
  State<_SharePreviewSheet> createState() => _SharePreviewSheetState();
}

class _SharePreviewSheetState extends State<_SharePreviewSheet> {
  ShareCardStyle? _styleChoice;

  /// Default follows appearance (1.0.13): 夜航 at night instead of
  /// flashing a warm-white card, 素笺 by day.
  ShareCardStyle get _style =>
      _styleChoice ??
      (Theme.of(context).brightness == Brightness.dark
          ? ShareCardStyle.yehang
          : ShareCardStyle.sujian);

  late final List<List<ShareItem>> _pages = paginateShareItems(widget.items);
  late final List<GlobalKey> _pageKeys = [
    for (var i = 0; i < _pages.length; i++) GlobalKey(),
  ];
  bool _busy = false;

  /// Renders every card page to PNG bytes, in page order. Pages are
  /// all laid out in the preview scroll view; a page far below the
  /// fold may not have a render object yet, so scroll it into view
  /// first when needed.
  Future<List<Uint8List>> _renderPages() async {
    final images = <Uint8List>[];
    for (final key in _pageKeys) {
      var boundary =
          key.currentContext?.findRenderObject() as RenderRepaintBoundary?;
      if (boundary == null && key.currentContext != null) {
        await Scrollable.ensureVisible(
          key.currentContext!,
          duration: Duration.zero,
        );
        await WidgetsBinding.instance.endOfFrame;
        boundary =
            key.currentContext?.findRenderObject() as RenderRepaintBoundary?;
      }
      if (boundary == null) throw StateError('card page not laid out');
      final image = await boundary.toImage(
        pixelRatio: shareCardPixelRatio(boundary.size),
      );
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      if (data == null) throw StateError('png encode failed');
      images.add(data.buffer.asUint8List());
    }
    return images;
  }

  Future<void> _share() async {
    if (_busy) return;
    if (widget.items.isEmpty) {
      showMoliSnackBar(context, '没有可分享的内容');
      return;
    }
    setState(() => _busy = true);
    try {
      final images = await _renderPages();
      final ok = await shareImagesViaSystem(images);
      if (!mounted) return;
      if (ok) {
        Navigator.of(context).pop();
      } else {
        showMoliSnackBar(context, '系统分享不可用，可点「存图」保存图片');
      }
    } catch (_) {
      if (mounted) showMoliSnackBar(context, '图片生成失败，请重试');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Saves every card page to the photo gallery (MediaStore first;
  /// the platform save dialog only where no gallery channel exists,
  /// one file per page).
  Future<void> _saveImages() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final images = await _renderPages();
      var saved = 0;
      for (var i = 0; i < images.length; i++) {
        final name = images.length == 1 ? '茉莉-分享卡.png' : '茉莉-分享卡-${i + 1}.png';
        final status = await savePngToGallery(images[i], name);
        if (!mounted) return;
        switch (status) {
          case 'saved':
            saved++;
          case 'permissionDenied':
            showMoliSnackBar(context, '没有存储权限，图片未能保存；请在系统设置里允许茉莉的存储权限后重试');
            return;
          case 'failed':
            showMoliSnackBar(context, '存图失败，请重试');
            return;
          default:
            // No gallery channel: save-dialog fallback per page.
            if (Platform.isAndroid) {
              final ok = await saveBytesViaNativeSavePicker(
                bytes: images[i],
                fileName: name,
                mimeType: 'image/png',
              );
              if (ok) saved++;
            } else {
              final location = await getSaveLocation(suggestedName: name);
              if (location == null) return; // user cancelled
              await XFile.fromData(
                images[i],
                mimeType: 'image/png',
                name: name,
              ).saveTo(location.path);
              saved++;
            }
        }
        if (!mounted) return;
      }
      if (mounted && saved > 0) {
        showMoliSnackBar(
          context,
          saved == 1 ? '分享卡图片已保存到相册' : '$saved 张分享卡图片已保存到相册',
        );
      }
    } catch (_) {
      if (mounted) showMoliSnackBar(context, '存图失败，请重试');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            MoliSpace.xl,
            MoliSpace.lg,
            MoliSpace.xl,
            MoliSpace.xs,
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  widget.title,
                  style: const TextStyle(
                    fontSize: 19,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              Text(
                _pages.length > 1
                    ? '${widget.items.length} 条 · ${_pages.length} 张图'
                    : '${widget.items.length} 条',
                style: TextStyle(
                  fontSize: 12.5,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        // Style picker: 48dp touch targets, 4dp-grid spacing.
        Padding(
          padding: const EdgeInsets.fromLTRB(
            MoliSpace.xl,
            MoliSpace.sm,
            MoliSpace.xl,
            MoliSpace.md,
          ),
          child: Row(
            children: [
              for (final style in ShareCardStyle.values) ...[
                Expanded(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(
                      minHeight: MoliSpace.touchTarget,
                    ),
                    child: ChoiceChip(
                      key: ValueKey('share-style-${style.name}'),
                      label: Text(style.label),
                      selected: _style == style,
                      showCheckmark: false,
                      onSelected: (_) => setState(() => _styleChoice = style),
                    ),
                  ),
                ),
                if (style != ShareCardStyle.values.last)
                  const SizedBox(width: MoliSpace.sm),
              ],
            ],
          ),
        ),
        Flexible(
          child: SingleChildScrollView(
            key: const ValueKey('share-preview-list'),
            padding: const EdgeInsets.fromLTRB(
              MoliSpace.xl,
              MoliSpace.xs,
              MoliSpace.xl,
              MoliSpace.lg,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < _pages.length; i++) ...[
                  if (i > 0) const SizedBox(height: MoliSpace.lg),
                  RepaintBoundary(
                    key: _pageKeys[i],
                    child: _ShareCard(
                      items: _pages[i],
                      style: _style,
                      pageIndex: i,
                      pageCount: _pages.length,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        Divider(height: 1, color: scheme.outlineVariant),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
              MoliSpace.lg,
              MoliSpace.md,
              MoliSpace.lg,
              MoliSpace.md,
            ),
            child: Row(
              children: [
                // Minimum height only, never a fixed height (1.0.23):
                // the button grows with the text scaler.
                Expanded(
                  child: FilledButton.icon(
                    onPressed: _busy ? null : _share,
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(0, 56),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 12,
                      ),
                      textStyle: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        height: 1.25,
                      ),
                    ),
                    icon: const Icon(Icons.share_rounded, size: 18),
                    label: const Text('分享图片', maxLines: 1),
                  ),
                ),
                const SizedBox(width: MoliSpace.sm),
                Expanded(
                  child: OutlinedButton.icon(
                    key: const ValueKey('share-save-image'),
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, 56),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 12,
                      ),
                      textStyle: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        height: 1.25,
                      ),
                    ),
                    onPressed: _busy ? null : _saveImages,
                    icon: const Icon(Icons.image_outlined, size: 18),
                    label: const Text('存图', maxLines: 1),
                  ),
                ),
                // No ✕ close (1.0.33): handle/scrim/back close.
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// One typeset share-card page: cover + book title/author header (first
/// page), the excerpts in serif, source lines, and the 茉莉 footer
/// with page number when paginated. Colours come from the chosen
/// style, never from the app theme (except 极简）, so the shared PNG
/// looks the same in light and dark mode.
class _ShareCard extends StatelessWidget {
  const _ShareCard({
    required this.items,
    required this.style,
    required this.pageIndex,
    required this.pageCount,
  });

  final List<ShareItem> items;
  final ShareCardStyle style;
  final int pageIndex;
  final int pageCount;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final palette = _paletteFor(style, scheme);
    final first = items.isEmpty ? null : items.first;
    final showHeader =
        pageIndex == 0 && first != null && first.bookTitle.isNotEmpty;
    return Container(
      key: ValueKey('share-card-$pageIndex'),
      decoration: BoxDecoration(
        color: palette.background,
        borderRadius: BorderRadius.circular(MoliRadius.medium),
        border: Border.all(color: palette.divider),
      ),
      padding: const EdgeInsets.all(MoliSpace.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (showHeader) ...[
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 56,
                  height: 80,
                  child: BookCover(
                    title: first.bookTitle,
                    author: first.author,
                    seed: first.coverSeed.isEmpty
                        ? first.bookTitle
                        : first.coverSeed,
                    imageBytes: first.coverBytes,
                    borderRadius: BorderRadius.circular(MoliSpace.sm),
                    shadows: const [],
                  ),
                ),
                const SizedBox(width: MoliSpace.lg),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const SizedBox(height: MoliSpace.xs),
                      Text(
                        '《${first.bookTitle}》',
                        style: MoliType.serif(
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                          color: palette.ink,
                          height: 1.4,
                        ),
                      ),
                      if (first.author.isNotEmpty) ...[
                        const SizedBox(height: MoliSpace.xs),
                        Text(
                          first.author,
                          style: TextStyle(fontSize: 13, color: palette.muted),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: MoliSpace.lg),
            Divider(height: 1, color: palette.divider),
            const SizedBox(height: MoliSpace.lg),
          ],
          for (var i = 0; i < items.length; i++) ...[
            if (i > 0) ...[
              const SizedBox(height: MoliSpace.lg),
              Divider(height: 1, color: palette.divider),
              const SizedBox(height: MoliSpace.lg),
            ],
            if (items[i].continued)
              Padding(
                padding: const EdgeInsets.only(bottom: MoliSpace.sm),
                child: Text(
                  '（续）',
                  style: TextStyle(fontSize: 12, color: palette.muted),
                ),
              ),
            SelectableText(
              items[i].text,
              style: MoliType.serif(
                fontSize: 15,
                height: 1.8,
                color: palette.ink,
              ),
            ),
            if (items[i].source.isNotEmpty) ...[
              const SizedBox(height: MoliSpace.sm),
              Text(
                '—— ${items[i].source}',
                style: TextStyle(fontSize: 12, color: palette.muted),
              ),
            ],
          ],
          const SizedBox(height: MoliSpace.xl),
          Row(
            children: [
              Icon(
                Icons.local_florist_outlined,
                size: 16,
                color: palette.accent,
              ),
              const SizedBox(width: MoliSpace.sm),
              Expanded(
                child: Text(
                  '茉莉 · 茉莉结契，愿君莫离。',
                  style: TextStyle(fontSize: 12, color: palette.muted),
                ),
              ),
              if (pageCount > 1)
                Text(
                  '${pageIndex + 1} / $pageCount',
                  style: TextStyle(fontSize: 12, color: palette.muted),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
