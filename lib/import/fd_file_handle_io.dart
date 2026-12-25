import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';

import 'diagnostic_log.dart';

/// Random-access reader over an already-open file descriptor.
///
/// Why this exists (1.0.8 storage fix): a referenced EPUB lives
/// behind a SAF `content://` URI. The native side opens it with
/// `ContentResolver.openFileDescriptor` and hands Dart the fd.
/// The 1.0.6/1.0.7 code then reopened that fd *by path*
/// (`File('/proc/self/fd/N')`), which Android refuses for
/// documents outside app storage: the symlink resolves to the
/// real `/storage/...` path, and scoped storage / SELinux deny
/// opening it directly without a storage permission the app does
/// not hold. Every referenced EPUB therefore looked "unreadable
/// in place" on a real device and 1.0.7's fallback copied the
/// whole book (200+ MB) into app storage.
///
/// The mature SAF pattern — what native readers do — is to use
/// the descriptor itself: `dup` it so this handle owns its copy,
/// and `pread` at absolute offsets. No path is ever reopened, no
/// storage permission is needed, and the persistable URI grant
/// that produced the fd is the only authorization involved.
/// Positional reads also make the handle safe to use from a
/// background isolate while the native side keeps the original
/// descriptor alive until `closeFd`.
class FdFileHandle extends AbstractFileHandle {
  /// Wraps [fd] (duplicated; the caller keeps ownership of the
  /// original) with the document's byte length as reported by
  /// the native side (`fstat`/`statSize`). Throws
  /// [FileSystemException] when the descriptor cannot be
  /// duplicated — the caller treats that as "cannot read in
  /// place", the same classification as a non-seekable provider.
  FdFileHandle(int fd, this._length) {
    final duped = _Libc.instance.dup(fd);
    if (duped < 0) {
      throw FileSystemException(
        '无法打开原书文件描述符',
        null,
        OSError('dup failed', _Libc.instance.errno),
      );
    }
    _fd = duped;
  }

  int _fd = -1;
  final int _length;
  int _position = 0;

  @override
  int get position => _position;

  @override
  set position(int p) => _position = p < 0 ? 0 : p;

  @override
  int get length => _length;

  @override
  bool get isOpen => _fd >= 0;

  @override
  bool open({FileAccess mode = FileAccess.read}) => isOpen;

  @override
  int readInto(Uint8List buffer, [int? length]) {
    if (_fd < 0) return 0;
    var count = length ?? buffer.length;
    if (count > buffer.length) count = buffer.length;
    if (count <= 0) return 0;
    final remaining = _length - _position;
    if (remaining <= 0) return 0;
    if (count > remaining) count = remaining;
    final libc = _Libc.instance;
    final scratch = libc.malloc(count);
    if (scratch == nullptr) {
      throw const FileSystemException('内存不足，无法读取原书文件');
    }
    try {
      var done = 0;
      while (done < count) {
        final read = libc.pread(
          _fd,
          Pointer<Void>.fromAddress(scratch.address + done),
          count - done,
          _position + done,
        );
        if (read < 0) {
          final error = libc.errno;
          if (error == _eintr) continue;
          throw FileSystemException(
            '读取原书文件失败',
            null,
            OSError('pread failed', error),
          );
        }
        if (read == 0) {
          // EOF before the declared length: the document was
          // truncated (or the provider overstated its size).
          // Returning the short count here used to shelve a book
          // silently missing its tail (TXT) or fail later with a
          // vague zip error (EPUB). Throw so callers classify it
          // as unreadable and can fall back / report precisely.
          throw FileSystemException(
            '原书文件不完整（实际长度小于声明长度）',
            null,
            OSError('short read: ${_position + done} of $_length bytes', 0),
          );
        }
        done += read;
      }
      if (done > 0) {
        buffer.setRange(0, done, scratch.cast<Uint8>().asTypedList(done));
        _position += done;
      }
      return done;
    } finally {
      libc.free(scratch);
    }
  }

  @override
  void writeFromSync(List<int> buffer, [int start = 0, int? end]) {
    throw UnsupportedError('FdFileHandle is read-only');
  }

  @override
  Future<void> close() async => closeSync();

  @override
  void closeSync() {
    if (_fd < 0) return;
    final fd = _fd;
    _fd = -1;
    _position = 0;
    _Libc.instance.close(fd);
  }

  static const _eintr = 4;
}

typedef _PreadNative = IntPtr Function(Int32, Pointer<Void>, IntPtr, Int64);
typedef _PreadDart = int Function(int, Pointer<Void>, int, int);
typedef _LseekNative = Int64 Function(Int32, Int64, Int32);
typedef _LseekDart = int Function(int, int, int);
typedef _ReadNative = Int32 Function(Int32, Pointer<Uint8>, Uint32);
typedef _ReadDart = int Function(int, Pointer<Uint8>, int);
typedef _DupNative = Int32 Function(Int32);
typedef _DupDart = int Function(int);
typedef _CloseNative = Int32 Function(Int32);
typedef _CloseDart = int Function(int);
typedef _MallocNative = Pointer<Void> Function(IntPtr);
typedef _MallocDart = Pointer<Void> Function(int);
typedef _FreeNative = Void Function(Pointer<Void>);
typedef _FreeDart = void Function(Pointer<Void>);
typedef _ErrnoNative = Pointer<Int32> Function();
typedef _ErrnoDart = Pointer<Int32> Function();

/// Minimal libc bindings (bionic on Android, glibc on the test
/// host). No extra dependency: `dart:ffi` plus the C library the
/// process already links.
class _Libc {
  _Libc._(DynamicLibrary lib)
    : pread = _lookupPread(lib),
      dup = lib.lookupFunction<_DupNative, _DupDart>('dup'),
      close = lib.lookupFunction<_CloseNative, _CloseDart>('close'),
      malloc = lib.lookupFunction<_MallocNative, _MallocDart>('malloc'),
      free = lib.lookupFunction<_FreeNative, _FreeDart>('free'),
      _errnoLocation = _lookupErrno(lib);

  /// Windows tests hand [FdFileHandle] a real UCRT descriptor (see
  /// test/fake_fd.dart). UCRT has no pread, so emulate it with
  /// _lseeki64 + _read over the handle's private duplicate; each dup
  /// owns its own file pointer, so this is still positional and safe
  /// from a background isolate.
  _Libc._windows(DynamicLibrary lib)
    : pread = _windowsPread(lib),
      dup = lib.lookupFunction<_DupNative, _DupDart>('_dup'),
      close = lib.lookupFunction<_CloseNative, _CloseDart>('_close'),
      malloc = lib.lookupFunction<_MallocNative, _MallocDart>('malloc'),
      free = lib.lookupFunction<_FreeNative, _FreeDart>('free'),
      _errnoLocation = _lookupWindowsErrno(lib);

  static final _Libc instance = Platform.isWindows
      ? _Libc._windows(DynamicLibrary.open('ucrtbase.dll'))
      : _Libc._(_openLibc());

  final _PreadDart pread;
  final _DupDart dup;
  final _CloseDart close;
  final _MallocDart malloc;
  final _FreeDart free;
  final _ErrnoDart? _errnoLocation;

  int get errno => _errnoLocation?.call().value ?? 0;

  static DynamicLibrary _openLibc() {
    if (Platform.isAndroid) {
      try {
        return DynamicLibrary.open('libc.so');
      } catch (error) {
        // Fall through to the process image, which links bionic.
        logMoliDegradation(
          'libc.so open failed, using process image',
          error,
          level: 500,
        );
      }
    }
    return DynamicLibrary.process();
  }

  static _PreadDart _windowsPread(DynamicLibrary lib) {
    final lseek = lib.lookupFunction<_LseekNative, _LseekDart>('_lseeki64');
    final read = lib.lookupFunction<_ReadNative, _ReadDart>('_read');
    return (fd, buffer, count, offset) {
      if (lseek(fd, offset, 0) < 0) return -1;
      return read(fd, buffer.cast<Uint8>(), count);
    };
  }

  static _ErrnoDart? _lookupWindowsErrno(DynamicLibrary lib) {
    try {
      return lib.lookupFunction<_ErrnoNative, _ErrnoDart>('_errno');
    } catch (error) {
      logMoliDegradation('errno symbol _errno unavailable', error, level: 500);
      return null;
    }
  }

  static _PreadDart _lookupPread(DynamicLibrary lib) {
    // pread64 only, deliberately no plain-pread fallback: pread64
    // takes a 64-bit offset on every ABI (32-bit Android
    // included), while plain pread's off_t is 32-bit there, so
    // calling it through this Int64 signature would corrupt the
    // calling convention for large books. bionic and glibc both
    // export pread64; if it is ever missing, failing loudly here
    // routes the import to the copy fallback instead of reading
    // at wrong offsets.
    try {
      return lib.lookupFunction<_PreadNative, _PreadDart>('pread64');
    } catch (error) {
      logMoliDegradation('pread64 symbol lookup failed', error);
      throw UnsupportedError('pread64 is unavailable on this platform');
    }
  }

  static _ErrnoDart? _lookupErrno(DynamicLibrary lib) {
    // bionic: __errno; glibc: __errno_location.
    for (final name in const ['__errno', '__errno_location']) {
      try {
        return lib.lookupFunction<_ErrnoNative, _ErrnoDart>(name);
      } catch (error) {
        // Diagnostics only; keep going without errno.
        logMoliDegradation('errno symbol $name unavailable', error, level: 500);
      }
    }
    return null;
  }
}

/// Reads [size] bytes from descriptor [fd] (duplicated, so the
/// caller's descriptor stays open) — referenced TXT parsing
/// without a transient copy. Throws [FileSystemException] when
/// the descriptor cannot be read in place.
Uint8List readAllFdBytes(int fd, int size) {
  if (size < 0) {
    throw const FileSystemException('原书文件大小无效');
  }
  final handle = FdFileHandle(fd, size);
  try {
    final bytes = Uint8List(size);
    var done = 0;
    while (done < size) {
      final chunk = Uint8List.sublistView(bytes, done);
      // FdFileHandle.readInto already throws on EOF before the
      // declared length; this loop only reassembles partial
      // pread results. A zero return here would mean the handle
      // contract broke — treat it as the same truncation error
      // rather than handing the parser a silently shortened book.
      final read = handle.readInto(chunk);
      if (read <= 0) {
        throw FileSystemException(
          '原书文件不完整（实际长度小于声明长度）',
          null,
          OSError('short read: $done of $size bytes', 0),
        );
      }
      done += read;
    }
    return bytes;
  } finally {
    handle.closeSync();
  }
}
