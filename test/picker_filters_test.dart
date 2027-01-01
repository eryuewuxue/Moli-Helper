import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/picker_filters.dart';

/// Regression: folders looked empty in the system picker because
/// file_selector_android turns extensions into MIME filters and
/// providers report different MIMEs for .js/.json/font/.epub files.
/// Every group must widen the Android MIME filter to a wildcard and
/// rely on post-pick validation instead.
void main() {
  test('non-image pickers show every file on Android', () {
    for (final group in [
      bookPickerGroup,
      backupPickerGroup,
      extensionPickerGroup,
      fontPickerGroup,
    ]) {
      expect(group.mimeTypes, contains('*/*'), reason: group.label);
      expect(group.extensions, isNotEmpty, reason: group.label);
    }
  });

  test('extension picker accepts js/mjs/javascript/txt', () {
    expect(
      extensionPickerGroup.extensions,
      containsAll(['js', 'mjs', 'javascript']),
    );
  });

  test('book picker covers all importable formats', () {
    expect(
      bookPickerGroup.extensions,
      containsAll(['txt', 'epub', 'md', 'mobi', 'azw3']),
    );
  });

  test('image pickers use image wildcard, keep extensions', () {
    final group = imagePickerGroup('封面图片');
    expect(group.mimeTypes, ['image/*']);
    expect(group.extensions, containsAll(['jpg', 'png', 'heic', 'avif']));
  });
}
