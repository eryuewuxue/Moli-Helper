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

/// Lightweight ring buffer for turn/box instrumentation (1.0.30).
///
/// The page-flip and border-box device reports could not be
/// convicted from code alone: the next reproduction needs one
/// trace. Events go to `developer.log` under `moli.turn` /
/// `moli.box` AND into this bounded ring (newest 200), exportable
/// via [MoliDiagRing.export] for a bug report. Privacy contract
/// matches [logMoliDegradation]: callers pass only numbers, enums
/// and flags — never book titles, chapter text or paths; the
/// composed line is still scrubbed here. Consecutive identical
/// lines are dropped so build-time box logging cannot flood the
/// ring with repeats of the same page.
class MoliDiagRing {
  MoliDiagRing._();

  static const int capacity = 200;
  static final List<String> _lines = [];
  static int _seq = 0;
  static String? _lastLine;

  static void log(String name, String event, Map<String, Object?> fields) {
    final parts = <String>[
      for (final e in fields.entries)
        if (e.value != null) '${e.key}=${e.value}',
    ];
    final body = sanitizeLogText('$event ${parts.join(' ')}', maxLength: 500);
    if (body == _lastLine) return;
    _lastLine = body;
    final line = '#${++_seq} $name $body';
    _lines.add(line);
    if (_lines.length > capacity) {
      _lines.removeRange(0, _lines.length - capacity);
    }
    developer.log(body, name: name);
  }

  /// Newest-last dump of the ring, for export/sharing.
  static String export() => _lines.join('\n');

  static int get length => _lines.length;

  /// Test hook.
  static void clearForTest() {
    _lines.clear();
    _seq = 0;
    _lastLine = null;
  }
}
