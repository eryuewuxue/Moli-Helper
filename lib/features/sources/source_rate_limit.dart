import 'dart:async';

/// Legado `concurrentRate` request throttling (批次6 P2).
///
/// Two authored forms (Legado rule help):
/// * `"1000"` — at least 1000 ms between two requests of this source.
/// * `"20/60000"` — at most 20 requests per 60 s sliding window.
///
/// Malformed / empty / non-positive values mean "no limit", matching
/// Legado's tolerant parsing. Absurd values are clamped so a hostile
/// or mistyped source cannot park an operation for hours: the
/// interval/window cap is [maxWindowMs] and the count floor is 1.
class ConcurrentRate {
  const ConcurrentRate({required this.maxRequests, required this.windowMs});

  /// Requests allowed inside one [windowMs] sliding window.
  /// The plain-interval form is `maxRequests == 1`.
  final int maxRequests;
  final int windowMs;

  static const int maxWindowMs = 10 * 60 * 1000;
  static const int maxRequestsCap = 10000;

  bool get isLimited => maxRequests > 0 && windowMs > 0;

  static ConcurrentRate? parse(Object? raw) {
    if (raw == null) return null;
    final text = raw.toString().trim();
    if (text.isEmpty) return null;
    final slash = text.indexOf('/');
    if (slash >= 0) {
      final count = int.tryParse(text.substring(0, slash).trim());
      final window = int.tryParse(text.substring(slash + 1).trim());
      if (count == null || window == null || count <= 0 || window <= 0) {
        return null;
      }
      return ConcurrentRate(
        maxRequests: count.clamp(1, maxRequestsCap),
        windowMs: window.clamp(1, maxWindowMs),
      );
    }
    final interval = int.tryParse(text) ?? double.tryParse(text)?.round();
    if (interval == null || interval <= 0) return null;
    return ConcurrentRate(
      maxRequests: 1,
      windowMs: interval.clamp(1, maxWindowMs),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is ConcurrentRate &&
      other.maxRequests == maxRequests &&
      other.windowMs == windowMs;

  @override
  int get hashCode => Object.hash(maxRequests, windowMs);

  @override
  String toString() =>
      maxRequests == 1 ? '$windowMs' : '$maxRequests/$windowMs';
}

/// Per-source sliding-window limiter. One instance is shared per
/// source key across engines/operations (aggregate search, detail
/// and chapter loads of the same source all count), exactly like
/// Legado's per-source ConcurrentRateLimiter.
///
/// [nowMs] / [delay] are injectable so tests can drive a fake clock
/// without real sleeps.
class SourceRateLimiter {
  SourceRateLimiter({
    int Function()? nowMs,
    Future<void> Function(Duration duration)? delay,
  }) : _nowMs = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch),
       _delay = delay ?? ((d) => Future<void>.delayed(d));

  final int Function() _nowMs;
  final Future<void> Function(Duration duration) _delay;

  /// Request start timestamps (ms) still inside some window.
  final List<int> _starts = <int>[];

  /// Serialises acquirers so two concurrent operations cannot both
  /// observe the same free slot.
  Future<void> _tail = Future<void>.value();

  /// Waits until one more request fits [rate], then records it.
  /// A null/unlimited rate returns immediately.
  Future<void> acquire(ConcurrentRate? rate) {
    if (rate == null || !rate.isLimited) return Future<void>.value();
    final previous = _tail;
    final gate = Completer<void>();
    _tail = gate.future;
    return previous.then((_) => _acquireLocked(rate)).whenComplete(() {
      if (!gate.isCompleted) gate.complete();
    });
  }

  Future<void> _acquireLocked(ConcurrentRate rate) async {
    while (true) {
      final now = _nowMs();
      final cutoff = now - rate.windowMs;
      _starts.removeWhere((t) => t <= cutoff);
      if (_starts.length < rate.maxRequests) {
        _starts.add(now);
        return;
      }
      // Oldest in-window start frees its slot at start + window.
      final waitMs = _starts.first + rate.windowMs - now;
      if (waitMs <= 0) continue;
      await _delay(Duration(milliseconds: waitMs));
    }
  }

  /// Test/inspection helper: starts still tracked.
  int get trackedStarts => _starts.length;

  void reset() => _starts.clear();
}

/// Process-wide limiters keyed by source identity (`BookSource.key`),
/// so every engine instance for one source shares one budget.
class SourceRateLimiters {
  SourceRateLimiters._();

  static final Map<String, SourceRateLimiter> _byKey =
      <String, SourceRateLimiter>{};

  static SourceRateLimiter forSource(String sourceKey) =>
      _byKey.putIfAbsent(sourceKey, SourceRateLimiter.new);

  /// Drops all limiters (tests; also safe at runtime — the next
  /// request simply starts a fresh window).
  static void resetAll() => _byKey.clear();
}
