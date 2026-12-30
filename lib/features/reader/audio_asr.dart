import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

import '../extensions/extension_http.dart';
import '../extensions/extension_models.dart';
import '../extensions/system_proxy.dart';

/// 离线语音识别字幕：sherpa-onnx 中文 streaming zipformer 14M
/// int8 小模型（encoder/decoder/joiner/tokens 合计约 25MB），
/// 首次使用下载到应用目录，之后完全离线。音频按 30 秒分段
/// 解码识别，文本按标点/长度切行、时间按字数比例排布，
/// 喂给播放页三行字幕（上灰模糊/中黑/下灰模糊）。
class AudioAsr {
  static const _modelDirName = 'asr-zh-14m';
  static const _base =
      'https://huggingface.co/csukuangfj/'
      'sherpa-onnx-streaming-zipformer-zh-14M-2023-02-23/resolve/main';
  static const files = [
    'encoder-epoch-99-avg-1.int8.onnx',
    'decoder-epoch-99-avg-1.onnx',
    'joiner-epoch-99-avg-1.int8.onnx',
    'tokens.txt',
  ];

  static Future<Directory> _dir() async {
    final base = await getApplicationSupportDirectory();
    return Directory('${base.path}/$_modelDirName');
  }

  static Future<bool> modelReady() async {
    final dir = await _dir();
    for (final f in files) {
      final file = File('${dir.path}/$f');
      if (!await file.exists() || await file.length() < 1024) return false;
    }
    return true;
  }

  /// 下载模型（走系统代理+原生通道），[onProgress] 0..1。
  static Future<void> ensureModel({
    void Function(double progress)? onProgress,
  }) async {
    if (await modelReady()) return;
    final dir = await _dir();
    await dir.create(recursive: true);
    for (var i = 0; i < files.length; i++) {
      final name = files[i];
      final target = File('${dir.path}/$name');
      if (await target.exists() && await target.length() > 1024) {
        onProgress?.call((i + 1) / files.length);
        continue;
      }
      final uri = Uri.parse('$_base/$name');
      await SystemProxy.ensureFresh();
      final proxy = proxyFromDirective(SystemProxy.routeFor(uri).directive);
      final request = ExtensionHttpRequest(
        method: 'GET',
        url: uri,
        headers: const {'User-Agent': 'Moli-Helper'},
        timeoutMs: 600000,
        proxyHost: proxy?.host,
        proxyPort: proxy?.port,
        proxyType: proxy == null ? null : 'http',
      );
      ExtensionHttpResponse response;
      try {
        response = await ExtensionHttp.requestViaNative(request);
      } on ExtensionHttpUnavailable {
        response = await ExtensionHttp.requestViaDart(
          request,
          defaultUserAgent: 'Moli-Helper',
        );
      }
      if (response.status != 200 || response.bodyBytes.length < 1024) {
        throw Exception('字幕模型下载失败：HTTP ${response.status} $name');
      }
      final tmp = File('${target.path}.tmp');
      await tmp.writeAsBytes(response.bodyBytes, flush: true);
      await tmp.rename(target.path);
      onProgress?.call((i + 1) / files.length);
    }
  }

  /// 识别一段 16k 单声道 PCM，返回字幕行（时间从 [start] 起）。
  static Future<List<AudioLyricLine>> recognize(
    Float32List samples, {
    required Duration start,
    required Duration segmentDuration,
  }) async {
    final dir = await _dir();
    final segments = await Isolate.run(() => _recognizeSync(dir.path, samples));
    final lines = <AudioLyricLine>[];
    for (final seg in segments) {
      lines.addAll(
        splitAsrText(
          seg.text,
          start: start + Duration(milliseconds: (seg.startSec * 1000).round()),
          segmentDuration: Duration(
            milliseconds: ((seg.endSec - seg.startSec).clamp(1, 60) * 1000)
                .round(),
          ),
        ),
      );
    }
    if (lines.isNotEmpty) return lines;
    return const [];
  }

  static List<({String text, double startSec, double endSec})> _recognizeSync(
    String dir,
    Float32List samples,
  ) {
    sherpa.initBindings();
    final config = sherpa.OnlineRecognizerConfig(
      model: sherpa.OnlineModelConfig(
        transducer: sherpa.OnlineTransducerModelConfig(
          encoder: '$dir/encoder-epoch-99-avg-1.int8.onnx',
          decoder: '$dir/decoder-epoch-99-avg-1.onnx',
          joiner: '$dir/joiner-epoch-99-avg-1.int8.onnx',
        ),
        tokens: '$dir/tokens.txt',
        numThreads: 2,
        debug: false,
        modelType: 'zipformer2',
      ),
      enableEndpoint: true,
      rule1MinTrailingSilence: 2.4,
      rule2MinTrailingSilence: 1.2,
      rule3MinUtteranceLength: 20,
    );
    final recognizer = sherpa.OnlineRecognizer(config);
    final stream = recognizer.createStream();
    try {
      final parts = <({String text, double startSec, double endSec})>[];
      const chunk = 16000 ~/ 2; // 0.5 秒一喂
      for (var i = 0; i < samples.length; i += chunk) {
        final end = i + chunk > samples.length ? samples.length : i + chunk;
        stream.acceptWaveform(
          samples: Float32List.sublistView(samples, i, end),
          sampleRate: 16000,
        );
        while (recognizer.isReady(stream)) {
          recognizer.decode(stream);
        }
        if (recognizer.isEndpoint(stream)) {
          final r = recognizer.getResult(stream);
          final t = r.text.trim();
          if (t.isNotEmpty) {
            parts.add((
              text: t,
              startSec: r.timestamps.isEmpty ? 0 : r.timestamps.first,
              endSec: r.timestamps.isEmpty ? 0 : r.timestamps.last,
            ));
          }
          recognizer.reset(stream);
        }
      }
      stream.inputFinished();
      while (recognizer.isReady(stream)) {
        recognizer.decode(stream);
      }
      final r = recognizer.getResult(stream);
      final tail = r.text.trim();
      if (tail.isNotEmpty) {
        parts.add((
          text: tail,
          startSec: r.timestamps.isEmpty ? 0 : r.timestamps.first,
          endSec: r.timestamps.isEmpty ? 0 : r.timestamps.last,
        ));
      }
      return parts;
    } finally {
      stream.free();
      recognizer.free();
    }
  }

  /// 识别文本切字幕行：按标点断句、长句按 18 字切，
  /// 时间按字数占段时长比例排布。
  static List<AudioLyricLine> splitAsrText(
    String text, {
    required Duration start,
    required Duration segmentDuration,
  }) {
    final cleaned = text.replaceAll(RegExp(r'\s+'), '').trim();
    if (cleaned.isEmpty) return const [];
    final sentences = <String>[];
    final buf = StringBuffer();
    for (final ch in cleaned.split('')) {
      buf.write(ch);
      if ('。！？；.!?;'.contains(ch) || buf.length >= 18) {
        sentences.add(buf.toString());
        buf.clear();
      }
    }
    if (buf.isNotEmpty) sentences.add(buf.toString());
    final totalChars = sentences.fold<int>(0, (a, s) => a + s.length);
    if (totalChars == 0) return const [];
    final lines = <AudioLyricLine>[];
    var consumed = 0;
    for (final s in sentences) {
      final offsetMs = segmentDuration.inMilliseconds * consumed ~/ totalChars;
      lines.add(
        AudioLyricLine(
          time: start + Duration(milliseconds: offsetMs),
          text: s,
        ),
      );
      consumed += s.length;
    }
    return lines;
  }
}
