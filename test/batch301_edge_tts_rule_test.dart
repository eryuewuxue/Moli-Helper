// batch301：微软 Edge 在线 TTS 规则 + moli.wsRequest 一次性 WebSocket。
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/data/database.dart';
import 'package:moli_reader/data/library_repository.dart';
import 'package:moli_reader/features/extensions/extension_http.dart';
import 'package:moli_reader/features/reader/tts_rule.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Edge 规则沙盒提取：无字段、14 个中文音色', () async {
    final script = File(
      '/home/hatch/workspace/your_files/extensions/edge-tts.js',
    ).readAsStringSync();
    final rule = await parseTtsRuleImport(script);
    expect(rule.id, 'edge-tts');
    expect(rule.name, '微软 Edge');
    expect(rule.fields, isEmpty);
    expect(rule.voices.map((v) => v.id), [
      'zh-CN-XiaoxiaoNeural',
      'zh-CN-XiaoyiNeural',
      'zh-CN-YunxiNeural',
      'zh-CN-YunyangNeural',
      'zh-CN-YunjianNeural',
      'zh-CN-YunxiaNeural',
      'zh-CN-liaoning-XiaobeiNeural',
      'zh-CN-shaanxi-XiaoniNeural',
      'zh-TW-HsiaoChenNeural',
      'zh-TW-HsiaoYuNeural',
      'zh-TW-YunJheNeural',
      'zh-HK-HiuGaaiNeural',
      'zh-HK-HiuMaanNeural',
      'zh-HK-WanLungNeural',
    ]);
  });

  test('synthesize 经 wsRequest 发 SSML 并拼回音频帧', () async {
    final script = File(
      '/home/hatch/workspace/your_files/extensions/edge-tts.js',
    ).readAsStringSync();
    final rule = await parseTtsRuleImport(script);
    final db = AppDatabase(NativeDatabase.memory());
    final repo = LibraryRepository(db);
    final dir = await Directory.systemTemp.createTemp('tts301');
    ExtensionWsRequest? captured;
    ExtensionHttp.debugWsTransport = (request) async {
      captured = request;
      // 伪造 Edge 音频帧：2 字节头长 + Path:audio 头 + mp3 字节。
      final header = utf8.encode(
        'X-RequestId:abc\r\nContent-Type:audio/mpeg\r\nPath:audio\r\n',
      );
      final audio = [0xFF, 0xFB, 1, 2, 3, 4, 5];
      final frame = [
        (header.length >> 8) & 0xFF,
        header.length & 0xFF,
        ...header,
        ...audio,
      ];
      return [
        ExtensionWsFrame(type: 'binary', dataBase64: base64Encode(frame)),
        const ExtensionWsFrame(
          type: 'text',
          data: 'Path:turn.end\r\n\r\n{}',
        ),
      ];
    };
    try {
      final synth = TtsRuleSynthesizer(repo, cacheDirOverride: dir);
      final file = await synth.synthesize(
        rule: rule,
        voiceId: 'zh-CN-YunxiNeural',
        role: 'male',
        text: '你好<世界>。',
      );
      expect(await file.readAsBytes(), [0xFF, 0xFB, 1, 2, 3, 4, 5]);
      final req = captured!;
      expect(req.url.scheme, 'wss');
      expect(req.url.host, 'speech.platform.bing.com');
      expect(
        req.url.queryParameters['Sec-MS-GEC'],
        matches(RegExp(r'^[0-9A-F]{16}-[0-9A-F]{64}$')),
      );
      expect(req.stopIncludes, 'Path:turn.end');
      expect(req.messages.length, 2);
      expect(req.messages.first, contains('Path:speech.config'));
      expect(req.messages.last, contains("voice name='zh-CN-YunxiNeural'"));
      expect(req.messages.last, contains('你好&lt;世界&gt;。'));
      synth.dispose();
    } finally {
      ExtensionHttp.resetForTest();
      await dir.delete(recursive: true);
      await db.close();
    }
  });
}
