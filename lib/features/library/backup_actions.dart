import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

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

/// Legacy JSON backups carry no book files, so even a huge library
/// stays far below this. Anything bigger is rejected by size before
/// a single byte is read into memory (the old flow read the whole
/// picked file into RAM just to sniff its type — one of the ways a
/// large backup froze/killed the app).
const _legacyBackupMaxBytes = 96 * 1024 * 1024;

/// Suggested name / MIME for the complete-backup document.
const backupSaveSuggestedName = '茉莉-完整备份.zip';
const backupSaveMimeType = 'application/zip';

/// Native SAF bridge (MainActivity). `file_selector`'s Android
/// implementation (file_selector_android 0.5.2+13) does not override
/// `getSaveLocation`/`getSavePath` at all, so the platform-interface
/// base throws `UnimplementedError: getSavePath() has not been
/// implemented` on every Android device — the save picker could
/// never open. Android therefore goes through our own
/// ACTION_CREATE_DOCUMENT channel; other platforms keep
/// [getSaveLocation], which is implemented there.
@visibleForTesting
const backupSaveChannel = MethodChannel('com.moli.reader/native_files');

/// Opens the system "create document" picker and returns the chosen
/// content URI, or null when the user cancels. [PlatformException]s
/// from the native side propagate so the caller can show the real
/// reason instead of a generic message.
@visibleForTesting
Future<String?> pickBackupSaveUri({MethodChannel channel = backupSaveChannel}) {
  return channel.invokeMethod<String>('createDocument', <String, Object?>{
    'suggestedName': backupSaveSuggestedName,
    'mimeType': backupSaveMimeType,
  });
}

/// Streams the finished temp ZIP at [sourcePath] into the document
/// at [uri] (native side copies in chunks, never via RAM bytes).
@visibleForTesting
Future<void> copyBackupToSaveUri(
  String sourcePath,
  String uri, {
  MethodChannel channel = backupSaveChannel,
}) async {
  await channel.invokeMethod<void>('copyFileToUri', <String, Object?>{
    'sourcePath': sourcePath,
    'uri': uri,
  });
}

/// Best-effort removal of the (empty or partial) document the system
/// created at pick time when the export then fails, so no corrupt
/// "backup" is left behind. Never throws.
@visibleForTesting
Future<void> deleteBackupSaveUri(
  String uri, {
  MethodChannel channel = backupSaveChannel,
}) async {
  try {
    await channel.invokeMethod<void>('deleteDocument', <String, Object?>{
      'uri': uri,
    });
  } catch (_) {
    // Cleanup only; the original export error is what gets shown.
  }
}

/// Real failure reason (exception code/message), cleaned of local
/// file paths and length-capped, so a device failure is diagnosable
/// from the toast alone instead of one vague line for everything.
@visibleForTesting
String backupErrorReason(Object error) {
  final String reason;
  if (error is PlatformException) {
    final message = (error.message ?? '').trim();
    reason = message.isEmpty ? error.code : '${error.code}：$message';
  } else if (error is UnimplementedError) {
    reason = (error.message ?? '保存位置选择器未实现').trim();
  } else {
    reason = error.toString().trim();
  }
  var cleaned = reason.replaceAll(RegExp(r'/data/user/\S+'), '…');
  if (cleaned.length > 160) cleaned = '${cleaned.substring(0, 160)}…';
  return cleaned;
}

/// Picker failure wording carrying [backupErrorReason].
@visibleForTesting
String backupPickerErrorMessage(Object error) {
  final reason = backupErrorReason(error);
  return reason.isEmpty ? '无法打开保存位置选择器。' : '无法打开保存位置选择器：$reason';
}

/// Runs [task] behind a progress dialog fed by the backup service's
/// progress callbacks. The heavy work itself happens off the UI
/// isolate (see full_backup.dart), so the indicator keeps animating
/// instead of the app looking hung. The dialog is always closed,
/// success or failure; if the user dismisses it via the scrim the
/// task keeps running and its result is still reported by toast.
Future<T> _withBackupProgress<T>(
  BuildContext context,
  String title,
  Future<T> Function(FullBackupProgressCallback onProgress) task,
) async {
  final progress = ValueNotifier<FullBackupProgress>(
    const FullBackupProgress('准备中', 0, 0),
  );
  BuildContext? dialogContext;
  var dialogOpen = true;
  final dialogFuture = showMoliDialog<void>(
    context: context,
    builder: (ctx) {
      dialogContext = ctx;
      return PopScope(
        canPop: false,
        child: AlertDialog(
          title: Text(title),
          content: ValueListenableBuilder<FullBackupProgress>(
            valueListenable: progress,
            builder: (context, value, _) {
              final fraction = value.fraction;
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  LinearProgressIndicator(value: fraction),
                  const SizedBox(height: 14),
                  Text(
                    fraction == null
                        ? value.stage
                        : '${value.stage} · ${(fraction * 100).round()}%',
                    style: const TextStyle(height: 1.5),
                  ),
                ],
              );
            },
          ),
        ),
      );
    },
  );
  // ignore: unawaited_futures
  dialogFuture.whenComplete(() {
    dialogOpen = false;
    progress.dispose();
  });
  // Let the dialog build before starting, so the finally below can
  // always close it even if the task finishes almost immediately.
  await WidgetsBinding.instance.endOfFrame;
  try {
    return await task((value) {
      if (dialogOpen) progress.value = value;
    });
  } finally {
    final ctx = dialogContext;
    if (dialogOpen && ctx != null && ctx.mounted) {
      Navigator.of(ctx).pop();
    }
  }
}

Future<void> _deleteQuietly(File file) async {
  try {
    if (await file.exists()) await file.delete();
  } catch (_) {}
}

Future<void> showBackupSheet(
  BuildContext context, {
  required LibraryRepository repository,
  VoidCallback? onRestored,
}) async {
  await showMoliSheet<void>(
    context: context,
    builder: (sheetContext) {
      final service = FullBackupService(repository);

      void toast(String message) {
        if (context.mounted) showMoliSnackBar(context, message);
      }

      Future<void> exportZip() async {
        Navigator.of(sheetContext).pop();
        // Pick the destination first: cancelling must not waste a
        // full library compression, and the ZIP is built into a
        // temp file (streamed, off the UI isolate) then copied to
        // the destination by the OS — never held in RAM as bytes.
        // Android: native ACTION_CREATE_DOCUMENT (see
        // [backupSaveChannel] — file_selector cannot save there).
        // Elsewhere: file_selector's save dialog, which returns a
        // plain file path. Exactly one of the two is set.
        String? saveUri;
        String? savePath;
        try {
          if (Platform.isAndroid) {
            saveUri = await pickBackupSaveUri();
          } else {
            final location = await getSaveLocation(
              suggestedName: backupSaveSuggestedName,
            );
            savePath = location?.path;
          }
        } catch (error, stack) {
          logMoliDegradation(
            'full backup save picker failed',
            error,
            name: 'moli.data',
            stackTrace: stack,
          );
          toast(backupPickerErrorMessage(error));
          return;
        }
        if ((saveUri == null && savePath == null) || !context.mounted) {
          return;
        }
        File? tempFile;
        try {
          final tempDir = await getTemporaryDirectory();
          tempFile = File(
            p.join(
              tempDir.path,
              'moli_backup_${DateTime.now().microsecondsSinceEpoch}.zip',
            ),
          );
          final backupFile = tempFile;
          if (!context.mounted) return;
          await _withBackupProgress(context, '正在导出完整备份', (onProgress) async {
            await service.exportZipToFile(
              destination: backupFile,
              onProgress: onProgress,
            );
            onProgress(const FullBackupProgress('正在保存备份文件', 0, 0));
            if (saveUri != null) {
              await copyBackupToSaveUri(backupFile.path, saveUri);
            } else {
              await XFile(
                backupFile.path,
                mimeType: backupSaveMimeType,
                name: backupSaveSuggestedName,
              ).saveTo(savePath!);
            }
          });
          toast('完整备份已保存');
        } catch (error, stack) {
          logMoliDegradation(
            'full backup export failed',
            error,
            name: 'moli.data',
            stackTrace: stack,
          );
          // The system created the destination document at pick
          // time; remove the empty/partial file so it is not
          // mistaken for a usable backup.
          if (saveUri != null) await deleteBackupSaveUri(saveUri);
          toast(
            error is PlatformException
                ? '备份导出失败：${backupErrorReason(error)}'
                : userFacingErrorMessage(error, '备份导出失败，未生成文件。'),
          );
        } finally {
          if (tempFile != null) await _deleteQuietly(tempFile);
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
        final picked = file;
        // Sniff the type from the first bytes only; the whole file
        // is never read into memory to decide what it is.
        int length;
        List<int> head;
        try {
          length = await picked.length();
          head = await picked
              .openRead(0, 4)
              .expand((chunk) => chunk)
              .take(4)
              .toList();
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
        if (length == 0) {
          toast('备份文件为空，未做任何修改。');
          return;
        }
        final isZip = head.length >= 2 && head[0] == 0x50 && head[1] == 0x4b;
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
          File? tempFile;
          try {
            final result = await _withBackupProgress(context, '正在恢复完整备份', (
              onProgress,
            ) async {
              final pickedFile = File(picked.path);
              if (picked.path.isNotEmpty && await pickedFile.exists()) {
                return service.restoreZipFile(
                  pickedFile,
                  onProgress: onProgress,
                );
              }
              // No usable path (content URI etc.): stream-copy to
              // a temp file in chunks, then restore from disk.
              final tempDir = await getTemporaryDirectory();
              tempFile = File(
                p.join(
                  tempDir.path,
                  'moli_restore_${DateTime.now().microsecondsSinceEpoch}.zip',
                ),
              );
              final sink = tempFile!.openWrite();
              var copied = 0;
              try {
                await for (final chunk in picked.openRead()) {
                  sink.add(chunk);
                  copied += chunk.length;
                  onProgress(FullBackupProgress('正在读取备份文件', copied, length));
                }
                await sink.flush();
              } finally {
                await sink.close();
              }
              return service.restoreZipFile(tempFile!, onProgress: onProgress);
            });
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
          } finally {
            if (tempFile != null) await _deleteQuietly(tempFile!);
          }
          return;
        }

        // Old JSON backups stay restorable with their original merge /
        // overwrite choices. A JSON export never contained book files.
        if (length > _legacyBackupMaxBytes) {
          toast('备份文件过大，未做任何修改。请确认选择的是茉莉备份文件。');
          return;
        }
        String text;
        try {
          text = await picked.readAsString();
        } catch (error) {
          logMoliDegradation(
            'backup file decode failed',
            error,
            name: 'moli.data',
          );
          toast('备份文件读取失败，未做任何修改。');
          return;
        }
        if (!context.mounted) return;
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
          final result = await _withBackupProgress(context, '正在恢复旧版备份', (
            onProgress,
          ) async {
            onProgress(const FullBackupProgress('正在恢复记录', 0, 0));
            return repository.importBackup(text, mode: mode);
          });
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
                const SheetHeading(title: '数据备份与恢复'),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: MoliSpace.sheetInset,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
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
                        label: const Text('导入备份'),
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
