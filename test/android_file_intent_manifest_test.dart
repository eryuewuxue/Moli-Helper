import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Contract checks for Android's Open with / Share entry points.
/// The real OS chooser still has to be checked on a device; these assertions
/// keep the manifest from silently falling back to the old TXT+EPUB list.
void main() {
  final manifest = File('android/app/src/main/AndroidManifest.xml')
      .readAsStringSync();
  final filters = manifest
      .split('<intent-filter')
      .skip(1)
      .map((part) => part.split('</intent-filter>').first)
      .toList();

  bool hasFilter(String action, String mime, {bool generic = false}) {
    return filters.any(
      (part) =>
          part.contains(action) &&
          part.contains('android:mimeType="$mime"') &&
          (!generic || !part.contains('pathPattern')),
    );
  }

  test(
    'VIEW accepts every newly supported format MIME and generic streams',
    () {
      for (final mime in [
        'text/plain',
        'application/epub+zip',
        'text/markdown',
        'text/x-markdown',
        'application/x-mobipocket-ebook',
        'application/vnd.amazon.ebook',
        'application/vnd.amazon.mobi8-ebook',
        'application/x-mobi8-ebook',
        'application/x-azw3',
        'application/octet-stream',
        'text/javascript',
        'application/javascript',
        'application/x-javascript',
        'text/x-javascript',
      ]) {
        expect(
          hasFilter('android.intent.action.VIEW', mime),
          isTrue,
          reason: 'Open with chooser must list Moli for $mime',
        );
      }
      expect(
        hasFilter(
          'android.intent.action.VIEW',
          'application/octet-stream',
          generic: true,
        ),
        isTrue,
        reason:
            'DocumentProviders often hide the suffix from a content URI; '
            'only a suffix-free octet-stream filter can list us there.',
      );
    },
  );

  test('SEND and SEND_MULTIPLE accept the same supported formats', () {
    for (final mime in [
      'text/plain',
      'application/epub+zip',
      'text/markdown',
      'text/x-markdown',
      'application/x-mobipocket-ebook',
      'application/vnd.amazon.mobi8-ebook',
      'application/octet-stream',
      'text/javascript',
      'application/javascript',
    ]) {
      expect(
        filters.any(
          (part) =>
              part.contains('android.intent.action.SEND') &&
              part.contains('android.intent.action.SEND_MULTIPLE') &&
              part.contains('android:mimeType="$mime"'),
        ),
        isTrue,
        reason: 'Share chooser must accept $mime',
      );
    }
  });

  test('manifest never asks Android for every MIME type', () {
    expect(manifest, isNot(contains('android:mimeType="*/*"')));
  });

  test('external opens stay in Moli own task instead of caller task', () {
    expect(manifest, contains('android:launchMode="singleTask"'));
    expect(
      manifest,
      contains('android:taskAffinity="com.moli.reader.moli_reader"'),
    );
    expect(manifest, isNot(contains('android:launchMode="singleTop"')));
    expect(manifest, isNot(contains('android:taskAffinity=""')));
  });

  test('native MIME fallback keeps new formats instead of turning them into TXT', () {
    final native = File(
      'android/app/src/main/kotlin/com/moli/reader/moli_reader/MainActivity.kt',
    ).readAsStringSync();
    expect(native, contains('mime.contains("mobi8") || mime.contains("azw3")'));
    expect(native, contains('-> ".azw3"'));
    for (final name in ['.md', '.markdown', '.mobi', '.azw', '.azw3']) {
      expect(native, contains('"$name"'));
    }
  });
  test('path patterns cover js/mjs and book formats, file scheme too', () {
    for (final ext in [
      'js',
      'mjs',
      'javascript',
      'md',
      'mobi',
      'azw3',
      'txt',
      'epub',
    ]) {
      expect(manifest, contains(r'.*\\.' + ext), reason: ext);
    }
    expect(manifest, contains('android:scheme="file"'));
    final native = File(
      'android/app/src/main/kotlin/com/moli/reader/moli_reader/MainActivity.kt',
    ).readAsStringSync();
    expect(native, contains('isExtensionFileName'));
    expect(
      native,
      contains('"kind" to if (isExtension) "extension" else "book"'),
    );
    // .txt stays a book, never routed to extension confirmation.
    expect(
      native,
      isNot(contains('endsWith(".txt") || lower.endsWith(".js")')),
    );
  });
}
