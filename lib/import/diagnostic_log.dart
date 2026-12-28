import 'dart:developer' as developer;

/// Sanitised diagnostic logging for degradation points (1.0.9).
///
/// 1.0.6's import outage was hard to diagnose because internal
/// fallbacks swallowed their errors (`catch (_)`) with no trace.
/// Every swallowed/degraded error in the import + data layers now
/// goes through here so a device log shows *which* operation
/// degraded and why, while the user keeps the clean failure state
/// the caller already produces.
///
/// Privacy contract: callers pass an operation context (plus, when
/// useful, a book id = content digest and a chapter index — never a
/// book title, file name, chapter text or absolute path). The error
/// text itself is scrubbed here as a second line of defence:
/// `content://` URIs and absolute filesystem paths embedded in
/// exception messages are replaced before logging, and the message
/// is truncated so a pathological error cannot flood the log.
void logMoliDegradation(
  String context,
  Object error, {
  StackTrace? stackTrace,
  String name = 'moli.import',
  int level = 900, // warning: something degraded, user may notice
}) {
  // Deliberately no `error:` argument: that would attach the raw
  // exception (with any path/URI inside it) unsanitised.
  developer.log(
    '$context: ${sanitizeLogText(error.toString())}',
    name: name,
    level: level,
    stackTrace: stackTrace,
  );
}

/// Scrubs URIs / absolute paths out of [text] and caps its length.
/// Exposed for tests; also the single place the scrub rules live.
String sanitizeLogText(String text, {int maxLength = 300}) {
  var out = text
      // SAF document URIs identify the user's file location.
      .replaceAll(RegExp(r'content://\S+'), '<uri>')
      // Absolute paths (Android app storage, shared storage, host
      // paths in tests). Keep the leading slash out of the match so
      // ordinary "a/b" prose survives.
      .replaceAll(
        RegExp(r'(?<![\w.])(?:/[\w.\-]+){2,}(?:/[\w.\-]*)?'),
        '<path>',
      );
  if (out.length > maxLength) {
    out = '${out.substring(0, maxLength)}…';
  }
  return out;
}
