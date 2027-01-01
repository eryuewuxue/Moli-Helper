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
/// plugin version, web quirks), degrades to the share preview so the
/// user can copy it themselves. Returns a user-facing result message,
/// or null when the user cancelled.
///
/// 1.0.10: the degrade path no longer copies to the clipboard on its
/// own — opening a preview must never silently overwrite whatever
/// the user had copied. Copying happens only when the user taps
/// 「复制」 inside the preview.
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
    await showSharePreview(
      context,
      title: '保存不可用',
      items: [ShareItem(text: text)],
      fullText: text,
    );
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

/// One entry in the share preview: quoted text plus its source line
/// and, when the caller knows it, the book it came from (1.0.10:
/// drives the cover/title/author header of the styled share card).
/// [coverBytes] null falls back to the generated typographic cover.
class ShareItem {
  const ShareItem({
    required this.text,
    this.source = '',
    this.bookTitle = '',
    this.author = '',
    this.coverBytes,
    this.coverSeed = '',
  });
  final String text;
  final String source;
  final String bookTitle;
  final String author;
  final Uint8List? coverBytes;

  /// Stable seed for the generated cover palette (usually book id).
  final String coverSeed;
}

/// Visual style of the share card / styled share text (1.0.10).
/// 素笺 = warm paper, 夜航 = deep night blue, 极简 = plain surface.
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

/// Styled plain text for [items] in [style] — what the system share
/// sheet and the clipboard receive. Pure and tested.
///
/// The native share channel (`com.moli.reader/share`) only carries
/// `text/plain` today, so the shared artefact is this typeset text;
/// the same card can be saved as a PNG from the preview （存图）.
/// Image *sharing* needs a native `shareImage` method + FileProvider
/// (integration wiring, outside this file).
String buildStyledShareText(
  List<ShareItem> items,
  ShareCardStyle style, {
  String fallbackText = '',
}) {
  if (items.isEmpty) return fallbackText;
  final first = items.first;
  final bookLine = first.bookTitle.isEmpty
      ? ''
      : '《${first.bookTitle}》'
            '${first.author.isNotEmpty ? ' · ${first.author}' : ''}';
  final body = [
    for (final item in items)
      item.source.isEmpty ? item.text : '${item.text}\n—— ${item.source}',
  ].join('\n\n');
  return switch (style) {
    ShareCardStyle.sujian => [
      '❀ 茉莉',
      if (bookLine.isNotEmpty) bookLine,
      '',
      body,
      '',
      '—— 茉莉结契，愿君莫离。',
    ].join('\n'),
    ShareCardStyle.yehang => [
      '☾ 茉莉 · 夜航',
      if (bookLine.isNotEmpty) bookLine,
      '',
      body,
      '',
      '—— 夜航微光，字里相逢。',
    ].join('\n'),
    ShareCardStyle.jian => [
      if (bookLine.isNotEmpty) bookLine,
      if (bookLine.isNotEmpty) '',
      body,
    ].join('\n'),
  };
}

/// Hard caps for the saved share-card image (1.0.11). The card
/// renders at most [shareCardMaxItems] excerpts of at most
/// [shareCardMaxCharsPerItem] characters each (the preview notes
/// the truncation; the styled share *text* always carries
/// everything), and the PNG is at most [shareCardMaxPixelHeight]
/// × [shareCardMaxPixelWidth] pixels. Before this, the pixel
/// ratio was clamped to >= 1.0, so a very long card produced an
/// unbounded-height PNG (memory / share-target failures).
const shareCardMaxItems = 20;
const shareCardMaxCharsPerItem = 1200;
const shareCardMaxPixelHeight = 6000.0;
const shareCardMaxPixelWidth = 2400.0;

/// Pixel ratio for rasterising a card of [size]: crisp 3x for
/// normal cards, scaled down (below 1.0 when needed) so the
/// output never exceeds the pixel caps above.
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

/// Card-visible excerpt text, hard-truncated with an ellipsis.
String shareCardItemText(String text) {
  final runes = text.runes;
  if (runes.length <= shareCardMaxCharsPerItem) return text;
  return '${String.fromCharCodes(runes.take(shareCardMaxCharsPerItem))}…';
}

const _shareChannel = MethodChannel('com.moli.reader/share');

/// Hands [text] to the Android system share sheet; false where no
/// share target/channel exists. Callers must NOT fall back to a
/// silent clipboard copy (1.0.10) — tell the user and let them tap
/// 「复制」 themselves.
Future<bool> shareTextViaSystem(String text) async {
  try {
    return await _shareChannel.invokeMethod<bool>('shareText', {
          'text': text,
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

/// Share/copy preview (1.0.10 redesign): style picker （素笺/夜航/极简）,
/// a typeset card (cover + book title/author + excerpts) that is
/// exactly what 「存图」 saves as PNG, and a fixed action bar.
/// Opening the preview copies nothing; 分享 hands the styled text to
/// the system share sheet, 复制 copies the styled text — both only
/// on the user's tap. [fullText] is the legacy plain export, used
/// only when [items] is empty.
Future<void> showSharePreview(
  BuildContext context, {
  required String title,
  required List<ShareItem> items,
  required String fullText,
}) async {
  await showMoliSheet<void>(
    context: context,
    builder: (sheetContext) =>
        _SharePreviewSheet(title: title, items: items, fullText: fullText),
  );
}

class _SharePreviewSheet extends StatefulWidget {
  const _SharePreviewSheet({
    required this.title,
    required this.items,
    required this.fullText,
  });

  final String title;
  final List<ShareItem> items;
  final String fullText;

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
  final GlobalKey _cardKey = GlobalKey();
  bool _savingImage = false;
  bool _sharing = false;
  bool _copying = false;

  String get _styledText =>
      buildStyledShareText(widget.items, _style, fallbackText: widget.fullText);

  Future<void> _share() async {
    // One attempt at a time: a double-tap must not fire the
    // system sheet twice or stack fallback toasts (1.0.11).
    if (_sharing) return;
    if (_styledText.trim().isEmpty) {
      showMoliSnackBar(context, '没有可分享的内容');
      return;
    }
    _sharing = true;
    try {
      final ok = await shareTextViaSystem(_styledText);
      if (!mounted) return;
      if (ok) {
        Navigator.of(context).pop();
      } else {
        // No target / channel failure: exactly one toast, stay
        // in the preview, never a silent clipboard copy.
        showMoliSnackBar(context, '系统分享不可用，可点「复制」或「存图」');
      }
    } finally {
      _sharing = false;
    }
  }

  Future<void> _copy() async {
    if (_copying) return;
    if (_styledText.trim().isEmpty) {
      showMoliSnackBar(context, '没有可复制的内容');
      return;
    }
    _copying = true;
    try {
      await Clipboard.setData(ClipboardData(text: _styledText));
      if (!mounted) return;
      showMoliSnackBar(context, '已复制');
      Navigator.of(context).pop();
    } catch (_) {
      // Clipboard failure must not be silent (1.0.11): one toast,
      // preview stays open so the text can be long-pressed.
      if (mounted) showMoliSnackBar(context, '复制失败，可长按卡片文字手动复制');
    } finally {
      _copying = false;
    }
  }

  /// Renders the preview card to a PNG and saves it to the photo
  /// gallery (1.0.22: MediaStore first — the old save-dialog path
  /// failed silently on device; permission is requested natively
  /// on Android <= 9, none needed on Android 10+). The platform
  /// save dialog remains only where no gallery channel exists.
  Future<void> _saveImage() async {
    if (_savingImage) return;
    setState(() => _savingImage = true);
    try {
      final boundary =
          _cardKey.currentContext?.findRenderObject() as RenderRepaintBoundary?;
      if (boundary == null) throw StateError('card not laid out');
      // Hard pixel cap (1.0.11): ratio may drop below 1.0 so a
      // very long card still rasterises within the cap instead
      // of producing an unbounded PNG.
      final ratio = shareCardPixelRatio(boundary.size);
      final image = await boundary.toImage(pixelRatio: ratio);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      if (data == null) throw StateError('png encode failed');
      final bytes = data.buffer.asUint8List();
      final status = await savePngToGallery(bytes, '茉莉-分享卡.png');
      if (!mounted) return;
      switch (status) {
        case 'saved':
          showMoliSnackBar(context, '分享卡图片已保存到相册');
        case 'permissionDenied':
          showMoliSnackBar(context, '没有存储权限，图片未能保存；请在系统设置里允许茉莉的存储权限后重试');
        case 'failed':
          showMoliSnackBar(context, '存图失败，可点「复制」分享文本');
        default:
          // No gallery channel: save dialog fallback. Android goes
          // through the native SAF picker (file_selector cannot
          // save there); elsewhere the platform save dialog.
          if (Platform.isAndroid) {
            final saved = await saveBytesViaNativeSavePicker(
              bytes: bytes,
              fileName: '茉莉-分享卡.png',
              mimeType: 'image/png',
            );
            if (saved && mounted) showMoliSnackBar(context, '分享卡图片已保存');
            return;
          }
          final location = await getSaveLocation(suggestedName: '茉莉-分享卡.png');
          if (location == null) return; // user cancelled
          await XFile.fromData(
            bytes,
            mimeType: 'image/png',
            name: '茉莉-分享卡.png',
          ).saveTo(location.path);
          if (mounted) showMoliSnackBar(context, '分享卡图片已保存');
      }
    } catch (_) {
      if (mounted) showMoliSnackBar(context, '存图失败，可点「复制」分享文本');
    } finally {
      if (mounted) setState(() => _savingImage = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    // Drawer height is the unified MoliDrawerSpec token applied by
    // showMoliSheet (35%–92% of screen, content-adaptive, the card
    // scrolls internally past the cap) — no per-sheet cap here.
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
                '${widget.items.length} 条',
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
            child: RepaintBoundary(
              key: _cardKey,
              child: _ShareCard(items: widget.items, style: _style),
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
                // Minimum height only, never a fixed height
                // (1.0.23): a fixed 56dp box plus textStyle
                // height 1.0 clipped the CJK label to half a
                // glyph on device, worse at large system fonts.
                // The button now grows with the text scaler and
                // the line height leaves room for the glyphs.
                Expanded(
                  child: FilledButton.icon(
                    onPressed: _share,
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
                    label: const Text('分享', maxLines: 1),
                  ),
                ),
                const SizedBox(width: MoliSpace.sm),
                Expanded(
                  child: OutlinedButton.icon(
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
                    onPressed: _copy,
                    icon: const Icon(Icons.content_copy_rounded, size: 18),
                    label: const Text('复制', maxLines: 1),
                  ),
                ),
                const SizedBox(width: MoliSpace.xs),
                IconButton(
                  key: const ValueKey('share-save-image'),
                  tooltip: '存图',
                  constraints: const BoxConstraints(
                    minWidth: 56,
                    minHeight: 56,
                  ),
                  onPressed: _savingImage ? null : _saveImage,
                  icon: const Icon(Icons.image_outlined),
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

/// The typeset share card: cover + book title/author header, the
/// excerpts in serif, source lines, and the 茉莉 footer. Colours come
/// from the chosen style, never from the app theme (except 极简，
/// which deliberately follows it), so the saved PNG looks the same
/// in light and dark mode.
class _ShareCard extends StatelessWidget {
  const _ShareCard({required this.items, required this.style});

  final List<ShareItem> items;
  final ShareCardStyle style;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final palette = _paletteFor(style, scheme);
    final first = items.isEmpty ? null : items.first;
    final bookCount = items.map((i) => i.bookTitle).toSet().length;
    // Hard truncation for the image card (1.0.11): bounded items
    // and per-item length keep layout/raster cost finite however
    // much was multi-selected. The styled share text is whole.
    final visible = items.take(shareCardMaxItems).toList();
    final hiddenCount = items.length - visible.length;
    final anyTruncated = visible.any(
      (i) => i.text.runes.length > shareCardMaxCharsPerItem,
    );
    return Container(
      key: const ValueKey('share-card'),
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
          if (first != null && first.bookTitle.isNotEmpty) ...[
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
                      if (bookCount > 1) ...[
                        const SizedBox(height: MoliSpace.xs),
                        Text(
                          '等 $bookCount 本书',
                          style: TextStyle(fontSize: 12, color: palette.muted),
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
          for (var i = 0; i < visible.length; i++) ...[
            if (i > 0) ...[
              const SizedBox(height: MoliSpace.lg),
              Divider(height: 1, color: palette.divider),
              const SizedBox(height: MoliSpace.lg),
            ],
            SelectableText(
              shareCardItemText(visible[i].text),
              style: MoliType.serif(
                fontSize: 15,
                height: 1.8,
                color: palette.ink,
              ),
            ),
            if (visible[i].source.isNotEmpty) ...[
              const SizedBox(height: MoliSpace.sm),
              Text(
                '—— ${visible[i].source}',
                style: TextStyle(fontSize: 12, color: palette.muted),
              ),
            ],
          ],
          if (hiddenCount > 0 || anyTruncated) ...[
            const SizedBox(height: MoliSpace.lg),
            Text(
              hiddenCount > 0
                  ? '另有 $hiddenCount 条未在卡片显示，完整内容见分享文本'
                  : '卡片文字已截断，完整内容见分享文本',
              style: TextStyle(fontSize: 12, color: palette.muted),
            ),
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
              // Expanded so large system fonts wrap the footer
              // instead of overflowing the card (1.0.23: 82px
              // RenderFlex overflow at 1.6x).
              Expanded(
                child: Text(
                  '茉莉 · 茉莉结契，愿君莫离。',
                  style: TextStyle(fontSize: 12, color: palette.muted),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
