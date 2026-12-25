import 'dart:typed_data';

import 'package:archive/archive.dart';

class FdFileHandle extends AbstractFileHandle {
  FdFileHandle(int fd, int length) {
    throw UnsupportedError('FdFileHandle not supported on web');
  }
  @override
  int get position => 0;
  @override
  set position(int p) {}
  @override
  int get length => 0;
  @override
  bool get isOpen => false;
  @override
  bool open({FileAccess mode = FileAccess.read}) => false;
  @override
  int readInto(Uint8List buffer, [int? length]) => 0;
  @override
  void writeFromSync(List<int> buffer, [int start = 0, int? end]) {
    throw UnsupportedError('read-only');
  }

  @override
  Future<void> close() async {}
  @override
  void closeSync() {}
}

Uint8List readAllFdBytes(int fd, int size) {
  throw UnsupportedError('not supported on web');
}
