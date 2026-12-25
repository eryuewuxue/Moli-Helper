import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

const _startupPermissionChannel = MethodChannel(
  'com.moli.reader/startup_permissions',
);

/// Asks Android for the runtime permissions needed by the app after the
/// reader taps the final welcome button, before the shelf is shown.
///
/// Android 13+ requests notifications; Android 9 and older requests the
/// legacy storage permission used when saving shared images. Android
/// 10–12 need no runtime permission here: importing and saving images use
/// the system document picker / scoped media store instead of broad file
/// access. A refusal is non-fatal and the reader still enters the shelf.
///
/// Missing platform implementations and channel errors are deliberately
/// ignored so onboarding can never strand the reader on the welcome page.
Future<void> requestStartupPermissions() async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
  try {
    await _startupPermissionChannel.invokeMethod<void>('request');
  } on MissingPluginException {
    // Desktop/test host: no Android permission dialog to show.
  } on PlatformException {
    // A cancelled or already-running system request must not block entry.
  }
}
