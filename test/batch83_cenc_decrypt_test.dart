// Batch83: CENC 加密流原生解密契约——url+decrypt{key,kid}
// 解析、画质各自 key、fallbackHtml 保留、章节缓存往返。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';

void main() {
  test('decrypt 对象声明解析（hex 归一小写）', () {
    final v = parseVideoContent({
      'url': 'https://cdn.example.com/v.mp4',
      'decrypt': {
        'scheme': 'CENC',
        'key': 'AABBCCDDEEFF00112233445566778899',
        'kid': 'kid-1',
      },
      'width': 1280,
      'height': 720,
    });
    expect(v, isNotNull);
    expect(v!.url, 'https://cdn.example.com/v.mp4');
    expect(v.decryptScheme, 'cenc');
    expect(v.decryptKey, 'aabbccddeeff00112233445566778899');
    expect(v.decryptKid, 'kid-1');
    expect(v.hasDecrypt, isTrue);
    expect(v.needsWebViewSniff, isFalse);
  });

  test('平铺 cencKey/kid 解析', () {
    final v = parseVideoContent({
      'url': 'https://cdn.example.com/v.mp4',
      'cencKey': '00112233445566778899aabbccddeeff',
      'kid': 'k2',
    });
    expect(v!.decryptKey, '00112233445566778899aabbccddeeff');
    expect(v.decryptKid, 'k2');
  });

  test('画质各自 decrypt + fallbackHtml 保留', () {
    final v = parseVideoContent({
      'url': 'https://cdn.example.com/720.mp4',
      'decrypt': {'scheme': 'cenc', 'key': 'aa' * 16, 'kid': 'k720'},
      'fallbackHtml': '<html><body>player</body></html>',
      'qualities': [
        {
          'label': '720p',
          'url': 'https://cdn.example.com/720.mp4',
          'decrypt': {'scheme': 'cenc', 'key': 'aa' * 16, 'kid': 'k720'},
        },
        {'label': '360p', 'url': 'https://cdn.example.com/360.mp4'},
      ],
    });
    expect(v!.fallbackHtml, contains('player'));
    expect(v.qualities.length, 2);
    expect(v.qualities[0].decryptKey, 'aa' * 16);
    expect(v.qualities[0].decryptKid, 'k720');
    expect(v.qualities[1].decryptKey, isNull);
  });

  test('章节缓存往返保留 decrypt 与 fallbackHtml', () {
    final v = parseVideoContent({
      'url': 'https://cdn.example.com/v.mp4',
      'decrypt': {'scheme': 'cenc', 'key': 'bb' * 16, 'kid': 'kk'},
      'fallbackHtml': '<html>x</html>',
      'qualities': [
        {
          'label': '720p',
          'url': 'https://cdn.example.com/720.mp4',
          'decrypt': {'scheme': 'cenc', 'key': 'cc' * 16},
        },
      ],
    })!;
    final back = VideoContent.fromCacheJson(v.toCacheJson())!;
    expect(back.decryptScheme, 'cenc');
    expect(back.decryptKey, 'bb' * 16);
    expect(back.decryptKid, 'kk');
    expect(back.fallbackHtml, '<html>x</html>');
    expect(back.qualities.single.decryptKey, 'cc' * 16);
  });

  test('cbcs 方案保留声明供上层明确报错', () {
    final v = parseVideoContent({
      'url': 'https://cdn.example.com/v.mp4',
      'decrypt': {'scheme': 'cbcs', 'key': 'dd' * 16},
    });
    expect(v!.decryptScheme, 'cbcs');
  });

  test('原生代理与播放页接线（源码断言）', () {
    final proxy = File(
      'android/app/src/main/kotlin/com/moli/reader/moli_reader/'
      'CencDecryptProxy.kt',
    ).readAsStringSync();
    expect(proxy, contains('AES/CTR/NoPadding'));
    expect(proxy, contains('127.0.0.1'));
    expect(proxy, contains('"senc"'));
    expect(proxy, contains('cbcs'));
    final view = File(
      'android/app/src/main/kotlin/com/moli/reader/moli_reader/'
      'VideoPlayerView.kt',
    ).readAsStringSync();
    expect(view, contains('CencDecryptProxy'));
    expect(view, contains('decryptKey'));
    final screen = File('lib/features/reader/video_player_screen.dart')
        .readAsStringSync();
    expect(screen, contains("'decryptKey': decryptKey"));
    expect(screen, contains('_openFallbackHtml'));
  });
}
