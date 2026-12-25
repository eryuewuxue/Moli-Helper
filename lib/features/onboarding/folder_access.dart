import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

const _folderAccessChannel = MethodChannel('com.moli.reader/folder_access');

/// Whether the folder grant required before entering the shelf is usable.
///
/// Android checks that the previously chosen SAF tree still has a live
/// persisted read/write grant on every supported Android version. Other
/// platforms and widget tests without a platform implementation return true
/// so they are not trapped at the welcome screen.
Future<bool> hasFolderAccess() async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return true;
  try {
    return await _folderAccessChannel.invokeMethod<bool>('hasAccess') ?? false;
  } on MissingPluginException {
    return true;
  } on PlatformException {
    return false;
  }
}

/// Asks the system for folder access and reports whether it was granted.
///
/// Android opens ACTION_OPEN_DOCUMENT_TREE on every supported release, persists the returned tree
/// URI only after read/write permission has actually been retained, and
/// re-checks it on later launches. A cancelled picker, refused persistable
/// grant, or unavailable picker returns false. Desktop and tests without a
/// platform implementation return true for compatibility; a real Android
/// PlatformException returns false so the caller stays on the welcome flow.
Future<bool> requestFolderAccess() async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return true;
  try {
    return await _folderAccessChannel.invokeMethod<bool>('request') ?? false;
  } on MissingPluginException {
    return true;
  } on PlatformException {
    return false;
  }
}
