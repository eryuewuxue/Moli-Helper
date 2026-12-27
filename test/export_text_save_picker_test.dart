import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/widgets/export_text.dart';

/// Regression: export_text's two save paths (text export, share-card
/// PNG fallback) hit the same root cause as backup export —
/// file_selector's Android implementation has no getSaveLocation —
/// so Android must use the native ACTION_CREATE_DOCUMENT channel
/// with exactly these method/argument contracts.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('test/export_save');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];

  void mockHandler(Future<Object?> Function(MethodCall call)? handler) {
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (handler == null) return null;
      return handler(call);
    });
  }

  setUp(calls.clear);
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('text bytes: createDocument then copyFileToUri with content', () async {
    String? copiedContent;
    mockHandler((call) async {
      if (call.method == 'createDocument') return 'content://x/1';
      if (call.method == 'copyFileToUri') {
        final args = call.arguments as Map;
        copiedContent = await File(args['sourcePath'] as String).readAsString();
        return true;
      }
      return null;
    });

    final saved = await saveBytesViaNativeSavePicker(
      bytes: Uint8List.fromList(utf8.encode('茉莉')),
      fileName: '笔记.txt',
      mimeType: 'text/plain',
      channel: channel,
    );

    expect(saved, isTrue);
    expect(copiedContent, '茉莉');
    expect(calls.map((c) => c.method), ['createDocument', 'copyFileToUri']);
    expect(calls.first.arguments, <String, Object?>{
      'suggestedName': '笔记.txt',
      'mimeType': 'text/plain',
    });
    expect((calls.last.arguments as Map)['uri'], 'content://x/1');
  });

  test('png bytes use image/png mime and suggested name', () async {
    mockHandler(
      (call) async => call.method == 'createDocument' ? 'content://x/2' : true,
    );

    final saved = await saveBytesViaNativeSavePicker(
      bytes: Uint8List.fromList([0x89, 0x50, 0x4E, 0x47]),
      fileName: '茉莉-分享卡.png',
      mimeType: 'image/png',
      channel: channel,
    );

    expect(saved, isTrue);
    expect(calls.first.arguments, <String, Object?>{
      'suggestedName': '茉莉-分享卡.png',
      'mimeType': 'image/png',
    });
  });

  test('user cancel returns false and copies nothing', () async {
    mockHandler((_) async => null);

    final saved = await saveBytesViaNativeSavePicker(
      bytes: Uint8List.fromList([1]),
      fileName: 'a.txt',
      mimeType: 'text/plain',
      channel: channel,
    );

    expect(saved, isFalse);
    expect(calls.map((c) => c.method), ['createDocument']);
  });

  test('copy failure deletes the empty document and rethrows', () async {
    mockHandler((call) async {
      if (call.method == 'createDocument') return 'content://x/3';
      if (call.method == 'copyFileToUri') {
        throw PlatformException(code: 'copy_failed', message: 'disk full');
      }
      return true;
    });

    await expectLater(
      saveBytesViaNativeSavePicker(
        bytes: Uint8List.fromList([1]),
        fileName: 'a.txt',
        mimeType: 'text/plain',
        channel: channel,
      ),
      throwsA(
        isA<PlatformException>().having((e) => e.code, 'code', 'copy_failed'),
      ),
    );
    expect(calls.map((c) => c.method), [
      'createDocument',
      'copyFileToUri',
      'deleteDocument',
    ]);
    expect(calls.last.arguments, <String, Object?>{'uri': 'content://x/3'});
  });
}
