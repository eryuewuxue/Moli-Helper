import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

/// Opens a real OS descriptor for [file] so fake SAF access can
/// hand production code a descriptor it can actually `pread`
/// (1.0.8: referenced documents are read from the fd itself,
/// never reopened by path, so a fake fd number no longer works).
int openRealFd(File file) {
  if (Platform.isWindows) return _openWindowsFd(file);
  final lib = DynamicLibrary.process();
  final open = lib
      .lookupFunction<
        Int32 Function(Pointer<Uint8>, Int32),
        int Function(Pointer<Uint8>, int)
      >('open');
  final malloc = lib
      .lookupFunction<
        Pointer<Void> Function(IntPtr),
        Pointer<Void> Function(int)
      >('malloc');
  final free = lib
      .lookupFunction<
        Void Function(Pointer<Void>),
        void Function(Pointer<Void>)
      >('free');
  final bytes = utf8.encode(file.absolute.path);
  final buffer = malloc(bytes.length + 1).cast<Uint8>();
  try {
    buffer.asTypedList(bytes.length + 1).setAll(0, [...bytes, 0]);
    final fd = open(buffer, 0); // O_RDONLY
    if (fd < 0) throw StateError('open failed for ${file.path}');
    return fd;
  } finally {
    free(buffer.cast());
  }
}

/// UCRT descriptor for Windows: `_wopen` takes a UTF-16 path, and
/// `_O_BINARY` stops CRT newline/Ctrl-Z translation from corrupting
/// the ZIP/TXT bytes read through it.
int _openWindowsFd(File file) {
  final lib = DynamicLibrary.open('ucrtbase.dll');
  final wopen = lib
      .lookupFunction<
        Int32 Function(Pointer<Uint16>, Int32),
        int Function(Pointer<Uint16>, int)
      >('_wopen');
  final malloc = lib
      .lookupFunction<
        Pointer<Void> Function(IntPtr),
        Pointer<Void> Function(int)
      >('malloc');
  final free = lib
      .lookupFunction<
        Void Function(Pointer<Void>),
        void Function(Pointer<Void>)
      >('free');
  final width = file.absolute.path.length;
  final buffer = malloc((width + 1) * 2).cast<Uint16>();
  try {
    final wide = buffer.asTypedList(width + 1);
    wide.setAll(0, file.absolute.path.codeUnits);
    wide[width] = 0;
    final fd = wopen(buffer, 0x8000); // _O_RDONLY | _O_BINARY
    if (fd < 0) throw StateError('_wopen failed for ${file.path}');
    return fd;
  } finally {
    free(buffer.cast());
  }
}

void closeRealFd(int fd) {
  final lib = Platform.isWindows
      ? DynamicLibrary.open('ucrtbase.dll')
      : DynamicLibrary.process();
  final close = lib.lookupFunction<Int32 Function(Int32), int Function(int)>(
    Platform.isWindows ? '_close' : 'close',
  );
  close(fd);
}
