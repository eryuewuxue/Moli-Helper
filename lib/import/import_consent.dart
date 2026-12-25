import 'package:flutter/material.dart';

import '../core/app_theme.dart';
import '../widgets/moli_dialog.dart';

/// What the user decided when asked about file access (1.1.0).
enum ImportConsentChoice {
  /// Take a persistable read grant and read the original file in place.
  reference,

  /// Copy the document into app storage and import that copy.
  copy,

  /// TXT / Markdown / MOBI / AZW3: parsed into the shelf once; no copy is
  /// kept and no long-lived grant is needed.
  importInPlace,

  /// Do nothing (dialog dismissed, back pressed, or no UI available).
  cancel,
}

/// One document the consent dialog is being shown for.
class ImportConsentRequest {
  const ImportConsentRequest({
    required this.name,
    required this.sizeBytes,
    required this.referenceable,
    this.index = 1,
    this.total = 1,
    this.rebind = false,
  });

  /// Display name of the book (may carry its extension).
  final String name;

  /// Size reported by the document provider; 0 when unknown.
  final int sizeBytes;

  /// Whether this format can stay referenced from the user's file
  /// (EPUB: chapter-by-chapter reads over the persisted URI).
  final bool referenceable;

  /// Position in a multi-file pick/share, 1-based.
  final int index;
  final int total;

  /// True while re-selecting the original of an already imported EPUB
  /// (the settings "release copy" flow): there is no copy choice.
  final bool rebind;

  bool get isBatch => total > 1;

  /// Human size for dialog / outcome copy, e.g. "12.3 MB"; empty when
  /// the provider did not report a size.
  String get sizeLabel {
    if (sizeBytes <= 0) return '';
    const mb = 1024 * 1024;
    if (sizeBytes >= mb) return '${(sizeBytes / mb).toStringAsFixed(1)} MB';
    final kb = sizeBytes / 1024;
    return '${kb < 10 ? kb.toStringAsFixed(1) : kb.round()} KB';
  }
}

/// Asks the user how an externally supplied book should be imported.
abstract class ImportConsentPrompt {
  const ImportConsentPrompt();

  Future<ImportConsentChoice> ask(ImportConsentRequest request);
}

/// The app prompt: the one Editorial dialog (`showMoliDialog`) opened via
/// the root [Navigator]. No `navigatorKey` exists in the app and the
/// controller has no BuildContext (it is created above MaterialApp), so
/// the navigator is found from the widget tree's root element.
class NavigatorImportConsentPrompt extends ImportConsentPrompt {
  const NavigatorImportConsentPrompt();

  @override
  Future<ImportConsentChoice> ask(ImportConsentRequest request) async {
    final navigator = _rootNavigator();
    if (navigator == null) return ImportConsentChoice.cancel;
    final choice = await showMoliDialog<ImportConsentChoice>(
      context: navigator.context,
      builder: (_) => ImportConsentDialog(request: request),
    );
    return choice ?? ImportConsentChoice.cancel;
  }
}

NavigatorState? _rootNavigator() {
  final root = WidgetsBinding.instance.rootElement;
  if (root == null) return null;
  NavigatorState? found;
  void visit(Element element) {
    if (found != null) return;
    if (element is StatefulElement && element.state is NavigatorState) {
      found = element.state as NavigatorState;
      return;
    }
    element.visitChildren(visit);
  }

  visit(root);
  return found;
}

/// Editorial choice dialog for one import (1.1.0): permission first, and
/// "reference the original" (no copy) is the primary action whenever the
/// format can truly be read in place.
class ImportConsentDialog extends StatelessWidget {
  const ImportConsentDialog({super.key, required this.request});

  final ImportConsentRequest request;

  @override
  Widget build(BuildContext context) {
    final colors = MoliSemanticColors.of(context);
    final size = request.sizeLabel;
    final isRebind = request.rebind;
    final canReference = request.referenceable;
    final title = isRebind ? '重新关联《${request.name}》' : '导入《${request.name}》';

    final String body;
    if (isRebind) {
      body = '重新选择手机里的原文件并授权读取，茉莉阅读会直接引用它（不复制、不占应用空间），但会释放应用内的旧副本。';
    } else if (canReference) {
      body =
          '先选一下原文件的读取权限：\n\n'
          '授权引用原文件：直接读手机里的这本书，不复制、不占应用空间，之后重启也能接着读。\n\n'
          '复制一份到应用内：在应用里留一份副本${size.isEmpty ? '' : '（约 $size）'}，之后不再需要原文件。\n\n'
          '如果这个位置不支持长期授权，会改为复制一份并明确告诉你。';
    } else {
      body =
          '《${request.name}》会在导入时把文字和目录读进书架：不在应用内留下原文件副本，也不用申请长期文件权限。\n\n'
          '原文件仍然留在手机的原位置。';
    }

    return AlertDialog(
      backgroundColor: colors.card,
      surfaceTintColor: Colors.transparent,
      shape: const RoundedRectangleBorder(borderRadius: MoliRadius.largeBorder),
      titlePadding: const EdgeInsets.fromLTRB(24, 24, 24, 0),
      contentPadding: const EdgeInsets.fromLTRB(24, 12, 24, 0),
      actionsPadding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
      title: Text(
        title,
        style: MoliType.serif(
          fontSize: 21,
          fontWeight: FontWeight.w700,
          color: colors.ink,
          height: 1.35,
        ),
      ),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (request.isBatch && !isRebind)
                Padding(
                  padding: const EdgeInsets.only(bottom: MoliSpace.sm),
                  child: Text(
                    '第 ${request.index} 本 · 共 ${request.total} 本',
                    style: MoliType.sans(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: colors.secondary,
                      letterSpacing: 0.4,
                    ),
                  ),
                ),
              Text(
                body,
                style: MoliType.sans(
                  fontSize: 14,
                  height: 1.65,
                  color: colors.ink,
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () =>
              Navigator.of(context).pop(ImportConsentChoice.cancel),
          child: const Text('取消'),
        ),
        if (isRebind)
          FilledButton(
            onPressed: () =>
                Navigator.of(context).pop(ImportConsentChoice.reference),
            child: const Text('授权并重新关联'),
          )
        else if (canReference) ...[
          TextButton(
            onPressed: () =>
                Navigator.of(context).pop(ImportConsentChoice.copy),
            child: Text(size.isEmpty ? '复制一份到应用内' : '复制一份（约 $size）'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.of(context).pop(ImportConsentChoice.reference),
            child: const Text('授权引用原文件（不复制）'),
          ),
        ] else
          FilledButton(
            onPressed: () =>
                Navigator.of(context).pop(ImportConsentChoice.importInPlace),
            child: const Text('读入书架'),
          ),
      ],
    );
  }
}
