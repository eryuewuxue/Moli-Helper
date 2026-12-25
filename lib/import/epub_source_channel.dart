import 'package:flutter/services.dart';

import 'diagnostic_log.dart';

/// Access to a book file that stays where the user put it (1.0.6
/// storage governance): EPUBs are no longer copied into app storage,
/// the shelf row references the user's document by its SAF
/// `content://` URI under a persistable read permission, and chapters
/// are read from it on demand.
///
/// The native side (MainActivity, channel `com.moli.reader/native_files`)
/// provides:
/// * `checkUri` — exists / readable / size / persistable-grant state;
/// * `sha256Uri` — streaming digest for dedupe/rebind verification;
/// * `openFd` — open a ParcelFileDescriptor and hand back the
///   descriptor number plus whether it is seekable. Dart reads it
///   in place with `pread` (see fd_file_handle.dart); the
///   document is never reopened by path — Android refuses
///   `/proc/self/fd/N` opens for files outside app storage,
///   which is what forced the 1.0.7 copy fallback (1.0.8 fix);
/// * `closeFd`, `releasePersistable`, `copyUriToTemp` (TXT fallback).
///
/// Everything is behind this interface so repository/import logic can
/// be tested with a fake backed by real temp files.
abstract class EpubSourceAccess {
  const EpubSourceAccess();

  /// Whether [source] is an external document reference rather than
  /// an app-private file path.
  bool isExternalReference(String source) => source.startsWith('content://');

  Future<ExternalSourceCheck> check(String uri);

  /// SHA-256 hex digest of the referenced document, or null when it
  /// cannot be read (deleted, moved, permission revoked).
  Future<String?> sha256(String uri);

  /// Digest plus the byte count actually read while hashing (1.0.7).
  ///
  /// A provider-reported size of 0 does NOT mean the file is empty:
  /// some document providers omit `OpenableColumns.SIZE` (or report
  /// 0) for perfectly good multi-hundred-MB files, and treating
  /// that as “文件是空的” rejected them before a single byte was
  /// read. The counted bytes from the hashing pass are the only
  /// authoritative size / emptiness signal.
  ///
  /// The default implementation (test fakes, older native side)
  /// falls back to [sha256] with unknown size; the method-channel
  /// implementation overrides it with the native counting pass,
  /// which also distinguishes empty / oversize / unreadable.
  Future<ExternalSourceDigest> sha256WithSize(String uri) async {
    final digest = await sha256(uri);
    if (digest == null) {
      return const ExternalSourceDigest.failure(ExternalDigestError.unreadable);
    }
    return ExternalSourceDigest(digest: digest);
  }

  /// Opens a seekable file descriptor for [uri]. Returns null when
  /// the document cannot be opened or is not seekable (some cloud
  /// providers hand out pipes; a zip cannot be lazily read from one).
  Future<ExternalSourceFd?> openFd(String uri);

  Future<void> closeFd(int fd);

  /// Releases the persistable permission for [uri] (book deleted).
  Future<void> releasePersistable(String uri);

  /// Copies the document into the private incoming folder and returns
  /// the temp path. Used for the TXT parsing fallback (caller deletes
  /// the copy after parsing) and, since 1.0.7, for the EPUB fallback
  /// when a referenced document cannot be read in place — then the
  /// copy is moved into the books directory as the book's source, so
  /// a large EPUB still imports instead of failing outright.
  Future<String?> copyToTemp(String uri, String displayName);
}

/// Why a digest pass produced no digest.
enum ExternalDigestError {
  /// The document really contains zero bytes (counted, not declared).
  empty,

  /// The document exceeds the single-file import ceiling.
  tooLarge,

  /// The document could not be opened/read at all.
  unreadable,
}

class ExternalSourceDigest {
  const ExternalSourceDigest({required this.digest, this.size}) : error = null;

  const ExternalSourceDigest.failure(this.error, {this.size}) : digest = null;

  final String? digest;

  /// Bytes actually read while hashing; null when unknown (the
  /// fallback implementation cannot count). Never treat null/0 here
  /// as proof of emptiness — that is [ExternalDigestError.empty].
  final int? size;

  final ExternalDigestError? error;

  bool get isSuccess => digest != null;
}

class ExternalSourceCheck {
  const ExternalSourceCheck({
    required this.exists,
    required this.readable,
    required this.size,
    required this.hasPersistablePermission,
  });

  const ExternalSourceCheck.missing()
    : exists = false,
      readable = false,
      size = 0,
      hasPersistablePermission = false;

  final bool exists;
  final bool readable;

  /// Provider-reported size. 0 means “unknown” as often as it means
  /// empty (providers may omit SIZE); only a counted read
  /// ([EpubSourceAccess.sha256WithSize]) can prove emptiness.
  final int size;
  final bool hasPersistablePermission;
}

class ExternalSourceFd {
  const ExternalSourceFd({
    required this.fd,
    required this.seekable,
    required this.size,
  });

  /// Process-wide descriptor number. Read it with `pread`
  /// (FdFileHandle), never by reopening a path derived from it.
  /// The native side keeps the descriptor alive until closeFd.
  final int fd;
  final bool seekable;

  /// Byte length from fstat/statSize; 0 = unknown.
  final int size;
}

class MethodChannelEpubSourceAccess extends EpubSourceAccess {
  const MethodChannelEpubSourceAccess();

  static const _channel = MethodChannel('com.moli.reader/native_files');

  @override
  Future<ExternalSourceCheck> check(String uri) async {
    try {
      final raw = await _channel.invokeMapMethod<String, Object?>('checkUri', {
        'uri': uri,
      });
      if (raw == null) return const ExternalSourceCheck.missing();
      return ExternalSourceCheck(
        exists: raw['exists'] == true,
        readable: raw['readable'] == true,
        size: (raw['size'] as num?)?.toInt() ?? 0,
        hasPersistablePermission: raw['persistable'] == true,
      );
    } on MissingPluginException catch (error) {
      logMoliDegradation('checkUri channel unavailable', error, level: 500);
      return const ExternalSourceCheck.missing();
    } on PlatformException catch (error) {
      logMoliDegradation('checkUri failed', error);
      return const ExternalSourceCheck.missing();
    }
  }

  @override
  Future<String?> sha256(String uri) async {
    try {
      return await _channel.invokeMethod<String>('sha256Uri', {'uri': uri});
    } on MissingPluginException catch (error) {
      logMoliDegradation('sha256Uri channel unavailable', error, level: 500);
      return null;
    } on PlatformException catch (error) {
      logMoliDegradation('sha256Uri failed', error);
      return null;
    }
  }

  @override
  Future<ExternalSourceDigest> sha256WithSize(String uri) async {
    try {
      final raw = await _channel.invokeMapMethod<String, Object?>(
        'sha256UriWithSize',
        {'uri': uri},
      );
      if (raw == null) {
        return const ExternalSourceDigest.failure(
          ExternalDigestError.unreadable,
        );
      }
      final size = (raw['size'] as num?)?.toInt();
      final digest = raw['digest'] as String?;
      if (digest != null && digest.isNotEmpty) {
        return ExternalSourceDigest(digest: digest, size: size);
      }
      return ExternalSourceDigest.failure(switch (raw['error'] as String?) {
        'empty' => ExternalDigestError.empty,
        'too_large' => ExternalDigestError.tooLarge,
        _ => ExternalDigestError.unreadable,
      }, size: size);
    } on MissingPluginException catch (error) {
      // Older native side without the counting pass: digest only.
      logMoliDegradation(
        'sha256UriWithSize unavailable, digest-only fallback',
        error,
        level: 500,
      );
      return super.sha256WithSize(uri);
    } on PlatformException catch (error) {
      logMoliDegradation('sha256UriWithSize failed', error);
      return const ExternalSourceDigest.failure(ExternalDigestError.unreadable);
    }
  }

  @override
  Future<ExternalSourceFd?> openFd(String uri) async {
    try {
      final raw = await _channel.invokeMapMethod<String, Object?>('openFd', {
        'uri': uri,
      });
      if (raw == null) return null;
      final fd = (raw['fd'] as num?)?.toInt();
      if (fd == null || fd < 0) return null;
      return ExternalSourceFd(
        fd: fd,
        seekable: raw['seekable'] == true,
        size: (raw['size'] as num?)?.toInt() ?? 0,
      );
    } on MissingPluginException catch (error) {
      logMoliDegradation('openFd channel unavailable', error, level: 500);
      return null;
    } on PlatformException catch (error) {
      logMoliDegradation('openFd failed', error);
      return null;
    }
  }

  @override
  Future<void> closeFd(int fd) async {
    try {
      await _channel.invokeMethod<void>('closeFd', {'fd': fd});
    } on MissingPluginException catch (error) {
      // Nothing to close off-Android.
      logMoliDegradation('closeFd channel unavailable', error, level: 500);
    } on PlatformException catch (error) {
      // Best effort: the fd dies with the process at the latest.
      logMoliDegradation('closeFd failed', error, level: 500);
    }
  }

  @override
  Future<void> releasePersistable(String uri) async {
    try {
      await _channel.invokeMethod<void>('releasePersistable', {'uri': uri});
    } on MissingPluginException catch (error) {
      // Nothing held off-Android.
      logMoliDegradation(
        'releasePersistable channel unavailable',
        error,
        level: 500,
      );
    } on PlatformException catch (error) {
      // Already released / never held.
      logMoliDegradation('releasePersistable failed', error, level: 500);
    }
  }

  @override
  Future<String?> copyToTemp(String uri, String displayName) async {
    try {
      return await _channel.invokeMethod<String>('copyUriToTemp', {
        'uri': uri,
        'name': displayName,
      });
    } on MissingPluginException catch (error) {
      logMoliDegradation(
        'copyUriToTemp channel unavailable',
        error,
        level: 500,
      );
      return null;
    } on PlatformException catch (error) {
      logMoliDegradation('copyUriToTemp failed', error);
      return null;
    }
  }
}
