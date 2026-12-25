/// User-facing error wording (1.0.5, #26).
///
/// Raw exception text (SqliteException, FileSystemException, platform
/// channel errors, stack fragments) must never reach the UI: it is
/// meaningless to readers and can leak local paths. Callers pass a
/// plain-language [fallback] that says what failed and what to do
/// next; only messages already written for users pass through.
String userFacingErrorMessage(Object error, String fallback) {
  // FormatException messages in this app are authored for users
  // (e.g. backup parsing: “备份文件格式不正确…”). Anything else —
  // database, IO, platform — collapses to the fallback.
  if (error is FormatException) {
    final message = error.message.trim();
    if (message.isNotEmpty && !looksTechnical(message)) return message;
  }
  return fallback;
}

/// Markers of developer-facing text that must not be shown verbatim.
/// Used to sanitize message strings that arrive pre-formatted from
/// lower layers (e.g. import outcomes) before they are announced.
bool looksTechnical(String message) {
  return message.contains('Exception') ||
      message.contains('Sqlite') ||
      message.contains('sqlite') ||
      message.contains('PlatformException') ||
      message.contains('FileSystemException') ||
      message.contains('MissingPluginException') ||
      message.contains('StackTrace') ||
      message.contains('#0 ') ||
      message.contains('/data/user/') ||
      message.contains('errno');
}

/// Returns [message] when it is safe to show, otherwise [fallback].
String sanitizeUserMessage(String? message, String fallback) {
  final text = message?.trim() ?? '';
  if (text.isEmpty || looksTechnical(text)) return fallback;
  return text;
}
