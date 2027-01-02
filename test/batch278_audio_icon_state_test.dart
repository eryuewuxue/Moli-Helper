// batch278：音频已出声但按钮停在播放三角——状态以原生
// isPlaying 真值为准，不被服务状态变量拖住。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/features/reader/audio_player_screen.dart';

void main() {
  group('audioStateFromSnapshot', () {
    test('已出声但状态变量停在 paused/preparing 一律 playing', () {
      for (final reported in ['paused', 'preparing', 'idle']) {
        expect(
          audioStateFromSnapshot(
            reportedState: reported,
            nativePlaying: true,
            positionAdvanced: true,
          ),
          'playing',
          reason: reported,
        );
      }
    });

    test('状态报 playing 但没真播且位置不动降为 preparing', () {
      expect(
        audioStateFromSnapshot(
          reportedState: 'playing',
          nativePlaying: false,
          positionAdvanced: false,
        ),
        'preparing',
      );
    });

    test('旧原生无 playing 字段时沿用状态变量', () {
      expect(
        audioStateFromSnapshot(
          reportedState: 'playing',
          nativePlaying: null,
          positionAdvanced: false,
        ),
        'playing',
      );
      expect(
        audioStateFromSnapshot(
          reportedState: 'paused',
          nativePlaying: false,
          positionAdvanced: false,
        ),
        'paused',
      );
    });
  });

  test('源码口径：轮询用真值、点按先同步、原生报 isPlaying', () {
    final dart = File('lib/features/reader/audio_player_screen.dart')
        .readAsStringSync();
    expect(dart, contains('audioStateFromSnapshot('));
    expect(dart, contains("snap['playing'] as bool?"));
    final toggleAt = dart.indexOf('Future<void> toggle(');
    final pollAt = dart.indexOf('await _poll();', toggleAt);
    final branchAt = dart.indexOf('if (isPlaying)', toggleAt);
    expect(pollAt, greaterThan(toggleAt));
    expect(pollAt, lessThan(branchAt));

    final kotlin = File(
      'android/app/src/main/kotlin/com/moli/reader/moli_reader/'
      'AudioPlaybackService.kt',
    ).readAsStringSync();
    expect(kotlin, contains('player?.isPlaying == true'));
    expect(kotlin, contains('"playing" to nativePlaying'));
  });
}
