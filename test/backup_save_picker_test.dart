import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/features/library/backup_actions.dart';

/// Regression: backup export's save picker. file_selector's Android
/// implementation has no getSaveLocation (the platform-interface
/// base throws UnimplementedError), so Android must go through the
/// native ACTION_CREATE_DOCUMENT channel with exactly these
/// method/argument contracts, and failures must surface their real
/// reason instead of one vague line.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('test/backup_save');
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

  test('pickBackupSaveUri asks native createDocument with name/mime', () async {
    mockHandler((_) async => 'content://docs/tree/primary%3ADownload%2Fb.zip');

    final uri = await pickBackupSaveUri(channel: channel);

    expect(uri, 'content://docs/tree/primary%3ADownload%2Fb.zip');
    expect(calls, hasLength(1));
    expect(calls.single.method, 'createDocument');
    expect(calls.single.arguments, <String, Object?>{
      'suggestedName': '茉莉-完整备份.zip',
      'mimeType': 'application/zip',
    });
  });

  test('pickBackupSaveUri returns null on user cancel', () async {
    mockHandler((_) async => null);
    expect(await pickBackupSaveUri(channel: channel), isNull);
  });

  test('picker PlatformException propagates with its real reason', () async {
    mockHandler(
      (_) async => throw PlatformException(
        code: 'create_document_unavailable',
        message: 'No Activity found to handle Intent',
      ),
    );

    await expectLater(
      pickBackupSaveUri(channel: channel),
      throwsA(
        isA<PlatformException>().having(
          (e) => e.code,
          'code',
          'create_document_unavailable',
        ),
      ),
    );
  });

  test('copy/delete pass source path and uri through', () async {
    mockHandler((_) async => true);

    await copyBackupToSaveUri(
      '/tmp/moli_backup.zip',
      'content://x/1',
      channel: channel,
    );
    await deleteBackupSaveUri('content://x/1', channel: channel);

    expect(calls.map((c) => c.method), ['copyFileToUri', 'deleteDocument']);
    expect(calls.first.arguments, <String, Object?>{
      'sourcePath': '/tmp/moli_backup.zip',
      'uri': 'content://x/1',
    });
    expect(calls.last.arguments, <String, Object?>{'uri': 'content://x/1'});
  });

  test('deleteBackupSaveUri never throws (cleanup only)', () async {
    mockHandler(
      (_) async => throw PlatformException(code: 'gone', message: 'nope'),
    );
    await deleteBackupSaveUri('content://x/1', channel: channel);
  });

  test('error message carries code and message, strips local paths', () {
    final text = backupPickerErrorMessage(
      PlatformException(
        code: 'create_document_unavailable',
        message: 'No Activity found for /data/user/0/com.moli.reader/cache',
      ),
    );
    expect(text, contains('无法打开保存位置选择器'));
    expect(text, contains('create_document_unavailable'));
    expect(text, contains('No Activity found'));
    expect(text, isNot(contains('/data/user/')));
  });

  test('error message surfaces the old UnimplementedError verbatim', () {
    // The exact failure file_selector produced on Android before
    // this fix; it must stay diagnosable if it ever recurs.
    final text = backupPickerErrorMessage(
      UnimplementedError('getSavePath() has not been implemented.'),
    );
    expect(text, contains('getSavePath() has not been implemented.'));
  });
}
