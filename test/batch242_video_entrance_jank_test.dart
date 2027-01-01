import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('batch242 视频入场转场期不整页重建不预建邻集', () {
    final src = File('lib/features/reader/video_player_screen.dart')
        .readAsStringSync();
    expect(src, contains('_entranceSettled'));
    expect(src, contains('allowImplicitScrolling: _entranceSettled'));
    expect(src, contains('_rebuildUnlessEntering'));
    expect(src, contains('if (firstLoad && !_entranceSettled)'));
  });
}
