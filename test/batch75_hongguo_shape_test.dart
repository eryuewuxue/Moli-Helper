// Batch75: 红果短剧扩展实测形态适配——
// getContent 返回 {webview: 原始HTML, width:1280, height:720}，
// 播放器页 MediaSource/blob 自带 CENC 解密，直接可见兜底。
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/features/extensions/extension_models.dart';
import 'package:moli_reader/features/reader/video_player_screen.dart';

void main() {
  test('红果 getContent 形态解析与可见播放器判定', () {
    const html =
        '<!DOCTYPE html><html><head><meta charset="utf-8"></head>'
        '<body><video></video><script>var ms=new MediaSource();'
        'video.src=URL.createObjectURL(ms);/* blob: CENC 解密 */'
        '</script></body></html>';
    final c = parseVideoContent({
      'webview': html,
      'width': 1280,
      'height': 720,
    }, base: Uri.parse('https://fanqienovel.com'));
    expect(c, isNotNull);
    expect(c!.needsWebViewSniff, isTrue);
    expect(c.webviewHtml, contains('MediaSource'));
    expect(c.width, 1280);
    expect(c.height, 720);
    expect(videoAutoLandscape(c.width, c.height), isTrue);
    expect(videoNeedsVisiblePlayer(c.webviewHtml), isTrue);
    expect(
      videoNeedsVisiblePlayer('<video src="https://x.com/a.mp4">'),
      isFalse,
    );
    expect(videoNeedsVisiblePlayer(null), isFalse);
  });
}
