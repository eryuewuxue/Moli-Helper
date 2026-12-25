import 'import_service.dart';
import 'parsed_book.dart';

/// Per-file failures from a native pick batch (1.0.9).
///
/// The Kotlin picker used to throw on the first bad file and fail
/// the whole batch (5 picked, 1 oversize → 0 imported, no hint
/// which file was bad). It now returns one entry per picked file:
/// importable entries keep the existing shape (`path`/`uri`/…),
/// failed entries carry `error` (user-facing wording) +
/// `errorCode` with empty `path`/`uri`.
///
/// Wiring (1.0.9 integration): `NativeBookPicker.decodeBatch`
/// runs the raw `pickBooks` / incoming result through
/// [splitPickBatch]; the library controller imports `picked` as
/// before and merges each failure into the outcomes via
/// [PickBatchFailure.toOutcome] so the batch summary names the
/// bad files (the native summary toast was removed then, to avoid
/// announcing the same failures twice).
class PickBatchFailure {
  const PickBatchFailure({
    required this.name,
    required this.message,
    required this.code,
  });

  /// Display name of the file that failed.
  final String name;

  /// User-facing wording from the native side (already sanitised:
  /// file name + plain reason, no paths/exception text).
  final String message;

  /// Machine-readable category: `too_large`, `batch_too_large`,
  /// `empty`, `unsupported`, `unreadable` or `copy_failed`.
  final String code;

  ImportOutcome toOutcome() => ImportOutcome.failed(
    message,
    failureKind: switch (code) {
      'too_large' || 'batch_too_large' => BookImportFailureKind.tooLarge,
      'empty' => BookImportFailureKind.empty,
      'unsupported' => BookImportFailureKind.unsupported,
      'unreadable' || 'copy_failed' => BookImportFailureKind.unreadable,
      _ => BookImportFailureKind.unknown,
    },
  );

  @override
  String toString() => 'PickBatchFailure($code, $name)';
}

/// Splits a raw native pick result into importable entries and
/// per-file failures, preserving pick order within each list.
({List<Map<dynamic, dynamic>> picked, List<PickBatchFailure> failures})
splitPickBatch(List<dynamic> raw) {
  final picked = <Map<dynamic, dynamic>>[];
  final failures = <PickBatchFailure>[];
  for (final item in raw) {
    if (item is! Map) continue;
    final error = item['error'];
    if (error is String && error.isNotEmpty) {
      failures.add(
        PickBatchFailure(
          name: item['name'] as String? ?? '未命名书籍',
          message: error,
          code: item['errorCode'] as String? ?? 'copy_failed',
        ),
      );
    } else {
      picked.add(item);
    }
  }
  return (picked: picked, failures: failures);
}
