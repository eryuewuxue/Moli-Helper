import 'package:flutter/services.dart';

import '../../import/pick_batch.dart';

export '../../import/pick_batch.dart' show PickBatchFailure;

/// One document handed over by the native SAF channel.
///
/// Either [path] points at a private copy that is safe to move/delete after
/// import, or the file is a 1.1.0 *pending candidate*: only a `content://`
/// [uri] is known and nothing has been copied or granted yet. The user then
/// chooses between referencing the original file and making a private copy
/// (see `lib/import/import_consent.dart`).
class PickedBookFile {
  const PickedBookFile({
    required this.name,
    required this.path,
    required this.size,
    this.uri = '',
    this.persistable = false,
    this.copyFallback = false,
    this.pending = false,
    this.referenceable = false,
  });

  final String name;
  final String path;
  final int size;

  /// content:// document referenced in place (1.0.6 storage): when
  /// non-empty with [persistable] and no local [path], the book is
  /// imported by reference (no app-private copy exists).
  final String uri;
  final bool persistable;

  /// True when this EPUB was copied into private storage only
  /// because the document's persistable grant was refused — the
  /// last-resort fallback. The import outcome must say a copy
  /// was made and how much app data it uses (1.0.8); a silent
  /// 200+ MB copy is the bug being fixed.
  final bool copyFallback;

  /// 1.1.0 import consent: true when the native side only validated the
  /// document and is waiting for Dart to ask the user. No copy exists yet
  /// and no persistable grant has been taken.
  final bool pending;

  /// True when the document format can actually stay referenced from the
  /// user's file without an app-private copy. Today only EPUB is (lazy
  /// chapter reads over a persisted SAF fd); TXT / Markdown / MOBI / AZW3
  /// are parsed into SQLite once and keep no copy either, but they do not
  /// need a long-lived URI grant.
  final bool referenceable;

  /// A pending candidate: a content:// URI awaiting the user's decision.
  bool get isPending => pending && path.isEmpty && uri.isNotEmpty;

  /// True only when there is no local copy to import from. The
  /// native picker used to return `uri` + `persistable` alongside an
  /// already-copied local [path] (every TXT, and EPUBs whose grant
  /// could not be taken), and keying only on uri/persistable sent
  /// those files down the referenced-document path — the one path
  /// that had never run on a real device — instead of importing the
  /// copy already sitting in private storage (1.0.7). A local path
  /// always wins; reference import is for path-less entries only.
  bool get isReferenced => path.isEmpty && uri.isNotEmpty && persistable;
}

/// One native pick / incoming batch (1.0.9): the importable files
/// plus one [PickBatchFailure] per file the native side rejected
/// (oversize, empty, unsupported, unreadable…). Failures used to be
/// filtered out here, so a batch of five with one bad file silently
/// imported four; callers now merge each failure into the import
/// outcomes via [PickBatchFailure.toOutcome] so the summary names
/// the bad files.
typedef PickedBookBatch = ({
  List<PickedBookFile> files,
  List<PickBatchFailure> failures,
});

const PickedBookBatch emptyPickedBookBatch = (
  files: <PickedBookFile>[],
  failures: <PickBatchFailure>[],
);

/// Android-only streaming picker. Deliberately does not send file contents
/// over the platform channel; the Kotlin side copies in small chunks instead.
class NativeBookPicker {
  const NativeBookPicker._();

  static const _channel = MethodChannel('com.moli.reader/native_files');

  /// Picks books and splits the raw native result with
  /// [splitPickBatch]: importable entries become [PickedBookFile]s,
  /// `error` entries become per-file failures (never dropped).
  static Future<PickedBookBatch> pickBooks() async {
    // EPUBs are referenced by URI under a persistable grant, never
    // copied into app storage (1.0.6 storage治理); the native side
    // has no copy mode for them any more (1.0.14 dead-branch cleanup).
    final raw = await _channel.invokeListMethod<dynamic>('pickBooks');
    if (raw == null) return emptyPickedBookBatch;
    return decodeBatch(raw);
  }

  /// Decodes a raw native batch (pick or incoming) into files +
  /// failures. Entries with neither a local path nor a referenced
  /// URI and no error are unusable and dropped (they cannot be
  /// imported or explained); error entries always survive as
  /// failures.
  static PickedBookBatch decodeBatch(List<dynamic> raw) {
    final split = splitPickBatch(raw);
    return (
      files: [for (final item in split.picked) _fromMap(item)]
          .where(
            (file) =>
                file.path.isNotEmpty || file.isReferenced || file.isPending,
          )
          .toList(growable: false),
      failures: split.failures,
    );
  }

  static PickedBookFile _fromMap(Map item) => PickedBookFile(
    name: item['name'] as String? ?? '未命名书籍',
    path: item['path'] as String? ?? '',
    size: (item['size'] as num?)?.toInt() ?? 0,
    uri: item['uri'] as String? ?? '',
    persistable: item['persistable'] == true,
    copyFallback: item['copyFallback'] == true,
    pending: item['pending'] == true,
    referenceable: item['referenceable'] == true,
  );

  /// 1.1.0 import consent: takes a persistable read grant for [uri].
  /// Called only after the user explicitly chose "授权引用原文件". Returns
  /// false when the document's provider does not offer a persistable grant
  /// (the caller then explains and offers/falls back to a copy).
  static Future<bool> takePersistable(String uri) async {
    try {
      final granted = await _channel.invokeMethod<bool>('takePersistable', {
        'uri': uri,
      });
      return granted == true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }
}

/// Files opened/shared into 茉莉阅读 from other apps (Android VIEW /
/// SEND intents). Since 1.1.0 the native side only validates them and
/// delivers pending candidates (no copy, no grant); the Dart import
/// consent flow decides what happens next. It either pushes them here
/// (hot start) or holds them as pending until [takePending] is called
/// (cold start / welcome flow first).
/// iOS/Windows file association will feed this same queue later.
class IncomingFiles {
  const IncomingFiles._();

  static const _channel = MethodChannel('com.moli.reader/incoming_files');
  static void Function(PickedBookBatch batch)? _onBatch;

  static PickedBookBatch _decode(Object? raw) {
    if (raw is! List) return emptyPickedBookBatch;
    return NativeBookPicker.decodeBatch(raw);
  }

  /// Registers the hot-start push handler. Safe on platforms without
  /// the native channel (calls simply never arrive). A batch of
  /// failures with no importable file is still delivered so the
  /// user hears why nothing arrived.
  static void listen(void Function(PickedBookBatch batch) onBatch) {
    _onBatch = onBatch;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'files') {
        final batch = _decode(call.arguments);
        if (batch.files.isNotEmpty || batch.failures.isNotEmpty) {
          _onBatch?.call(batch);
        }
        return true;
      }
      return null;
    });
  }

  static Future<PickedBookBatch> takePending() async {
    try {
      final raw = await _channel.invokeMethod<Object?>('takePending');
      return _decode(raw);
    } on MissingPluginException {
      return emptyPickedBookBatch;
    } on PlatformException {
      return emptyPickedBookBatch;
    }
  }
}
