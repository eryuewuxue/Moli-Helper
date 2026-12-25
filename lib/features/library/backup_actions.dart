import 'dart:convert';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';

import '../../core/app_theme.dart';
import '../../data/full_backup.dart';
import '../../data/library_repository.dart';
import '../../import/diagnostic_log.dart';
import '../../widgets/moli_dialog.dart';
import '../../widgets/moli_sheet.dart';
import '../../widgets/moli_snackbar.dart';
import 'user_error.dart';

/// Legacy partial backup (JSON, no book files). Kept for restoring old
/// exports; new exports use the complete ZIP produced by [FullBackupService].
const backupRestoreExplanation =
    '备份包含阅读进度、书签、划线/笔记与阅读设置（不含书籍原文件，'
    '会按书匹配已导入的书籍；尚未导入的书，其记录会保留，导入后自动恢复）。'
    '合并恢复：保留现有数据，进度取较新的一份，书签与划线合并去重；'
    '此前待恢复记录中，本备份未涉及的书继续保留，涉及的书以本备份为准。\n\n'
    '覆盖恢复：用备份替换现有进度、书签、划线与阅读设置，'
    '并丢弃此前待恢复的记录（书籍本身不会被删除）。此操作不可撤销，'
    '建议先导出一份当前备份。';

Future<void> showBackupSheet(
  BuildContext context, {
  required LibraryRepository repository,
  VoidCallback? onRestored,
}) async {
  await showMoliSheet<void>(
    context: context,
    builder: (sheetContext) {
      final scheme = Theme.of(sheetContext).colorScheme;
      final service = FullBackupService(repository);

      void toast(String message) {
        if (context.mounted) showMoliSnackBar(context, message);
      }

      Future<void> exportZip() async {
        Navigator.of(sheetContext).pop();
        toast('正在生成完整备份…');
        try {
          final bytes = await service.exportZip();
          if (!context.mounted) return;
          final location = await getSaveLocation(suggestedName: '茉莉-完整备份.zip');
          if (location == null) return;
          await XFile.fromData(
            bytes,
            mimeType: 'application/zip',
            name: '茉莉-完整备份.zip',
          ).saveTo(location.path);
          toast('完整备份已保存');
        } catch (error, stack) {
          logMoliDegradation(
            'full backup export failed',
            error,
            name: 'moli.data',
            stackTrace: stack,
          );
          toast(userFacingErrorMessage(error, '备份导出失败，未生成文件。'));
        }
      }

      Future<void> importBackup() async {
        Navigator.of(sheetContext).pop();
        XFile? file;
        try {
          file = await openFile(
            acceptedTypeGroups: const [
              XTypeGroup(
                label: '茉莉备份',
                extensions: ['zip', 'json'],
                mimeTypes: ['application/zip', 'application/json'],
                uniformTypeIdentifiers: ['public.zip-archive', 'public.json'],
              ),
            ],
          );
        } catch (error) {
          logMoliDegradation(
            'backup restore file picker failed',
            error,
            name: 'moli.data',
          );
          toast(userFacingErrorMessage(error, '无法打开文件选择器。'));
          return;
        }
        if (file == null || !context.mounted) return;
        Uint8List bytes;
        try {
          bytes = await file.readAsBytes();
        } catch (error) {
          logMoliDegradation(
            'backup file read failed',
            error,
            name: 'moli.data',
          );
          toast('备份文件读取失败，未做任何修改。');
          return;
        }
        if (!context.mounted) return;
        final isZip = bytes.length >= 4 && bytes[0] == 0x50 && bytes[1] == 0x4b;
        if (isZip) {
          final confirmed = await showMoliDialog<bool>(
            context: context,
            builder: (dialogContext) => AlertDialog(
              title: const Text('导入完整备份'),
              content: const Text(
                '将恢复备份中的全部书籍、阅读进度、书签、笔记、设置和字体/背景。'
                '现有数据会被替换，此操作不可撤销。',
                style: TextStyle(height: 1.6),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(false),
                  child: const Text('取消'),
                ),
                FilledButton(
                  onPressed: () => Navigator.of(dialogContext).pop(true),
                  child: const Text('恢复备份'),
                ),
              ],
            ),
          );
          if (confirmed != true || !context.mounted) return;
          toast('正在恢复完整备份…');
          try {
            final result = await service.restoreZip(bytes);
            onRestored?.call();
            toast('恢复完成：${result.restoreSummary}');
          } catch (error, stack) {
            logMoliDegradation(
              'full backup restore failed',
              error,
              name: 'moli.data',
              stackTrace: stack,
            );
            toast(userFacingErrorMessage(error, '恢复失败，现有数据未改变。'));
          }
          return;
        }

        // Old JSON backups stay restorable with their original merge /
        // overwrite choices. A JSON export never contained book files.
        String text;
        try {
          text = utf8.decode(bytes);
        } catch (error) {
          logMoliDegradation(
            'backup file decode failed',
            error,
            name: 'moli.data',
          );
          toast('备份文件读取失败，未做任何修改。');
          return;
        }
        final mode = await showMoliDialog<BackupImportMode>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: const Text('恢复旧版备份'),
            content: const SingleChildScrollView(
              child: Text(
                backupRestoreExplanation,
                style: TextStyle(height: 1.6),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: const Text('取消'),
              ),
              TextButton(
                onPressed: () =>
                    Navigator.of(dialogContext).pop(BackupImportMode.overwrite),
                child: const Text('覆盖恢复'),
              ),
              FilledButton(
                onPressed: () =>
                    Navigator.of(dialogContext).pop(BackupImportMode.merge),
                child: const Text('合并恢复（推荐）'),
              ),
            ],
          ),
        );
        if (mode == null || !context.mounted) return;
        try {
          final result = await repository.importBackup(text, mode: mode);
          onRestored?.call();
          toast('恢复完成：${result.summary}');
        } catch (error, stack) {
          logMoliDegradation(
            'legacy backup restore failed',
            error,
            name: 'moli.data',
            stackTrace: stack,
          );
          toast(userFacingErrorMessage(error, '恢复失败，未做任何修改。请确认备份文件完整后重试。'));
        }
      }

      return SingleChildScrollView(
        child: SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(0, 4, 0, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const SheetHeading(overline: 'BACKUP', title: '数据备份与恢复'),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: MoliSpace.sheetInset,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        '把书籍、进度、书签、笔记、设置、字体、背景和头像打包为一个 ZIP；可在另一台设备完整恢复。',
                        style: MoliType.sans(
                          fontSize: 13.5,
                          height: 1.65,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 18),
                      FilledButton.icon(
                        key: const ValueKey('backup-export-zip'),
                        onPressed: exportZip,
                        style: FilledButton.styleFrom(
                          minimumSize: const Size(0, 52),
                        ),
                        icon: const Icon(Icons.folder_zip_outlined),
                        label: const Text('导出完整备份（ZIP）'),
                      ),
                      const SizedBox(height: 10),
                      OutlinedButton.icon(
                        key: const ValueKey('backup-import'),
                        onPressed: importBackup,
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size(0, 52),
                        ),
                        icon: const Icon(Icons.restore_rounded),
                        label: const Text('导入备份（ZIP / 旧版 JSON）'),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}
