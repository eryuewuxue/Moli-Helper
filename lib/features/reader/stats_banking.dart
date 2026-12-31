import 'dart:async';

import '../../data/library_repository.dart';
import '../../data/reading_stats.dart';

/// Browsing-time banker for the comic/audio/video containers
/// (batch144). The novel reader banks its own foreground time;
/// the other containers had no statistics at all, so 我的统计
/// only ever saw novels — and only shelved ones in the duration
/// list. Each container drives [setCounting] from its real
/// state (comic: foreground; audio/video: actually playing,
/// background playback included) and this banks whole seconds
/// into the same day/total/per-item counters the reader uses,
/// so 趋势 / 足迹 / 时长 cover all four types and preview
/// items that never joined 我的宝藏 count too.
///
/// Flushes every 30s while counting and on stop/dispose.
/// Statistics must never break playback: write failures drop
/// the seconds instead of retrying.
class StatsTimeBanker {
  StatsTimeBanker({DateTime Function()? now}) : _now = now ?? DateTime.now;

  final DateTime Function() _now;

  LibraryRepository? _repository;
  String? _bookId;
  DateTime? _since;
  final _segments = <({DateTime start, DateTime end})>[];
  Map<String, int> _remainderMicros = {};
  Timer? _timer;
  bool _disposed = false;

  bool get counting => _since != null;

  /// Points the banker at [bookId]; switching items flushes the
  /// previous item's banked time first.
  void bind(LibraryRepository repository, String bookId) {
    if (_repository == repository && _bookId == bookId) return;
    _bankSegment();
    unawaited(_flush());
    _repository = repository;
    _bookId = bookId;
    if (_since != null) _since = _now();
  }

  /// Starts/stops counting. Idempotent; stopping flushes.
  void setCounting(bool counting) {
    if (_disposed) return;
    if (counting) {
      _since ??= _now();
      _timer ??= Timer.periodic(const Duration(seconds: 30), (_) {
        _bankSegment();
        _since = _now();
        unawaited(_flush());
      });
    } else {
      _bankSegment();
      _since = null;
      _timer?.cancel();
      _timer = null;
      unawaited(_flush());
    }
  }

  void _bankSegment() {
    final since = _since;
    if (since == null) return;
    final now = _now();
    if (now.isAfter(since)) _segments.add((start: since, end: now));
  }

  Future<void> _flush() async {
    final repository = _repository;
    final bookId = _bookId;
    if (repository == null || bookId == null || _segments.isEmpty) return;
    final segments = List.of(_segments);
    _segments.clear();
    final allocation = statsFlushAllocationShared(segments, _remainderMicros);
    _remainderMicros = allocation.remainderMicros;
    final total = allocation.secondsByDay.values.fold(0, (a, b) => a + b);
    if (total <= 0) return;
    try {
      await repository.incrementSettings({
        ...allocation.secondsByDay,
        statsTotalSecondsKey: total,
        statsBookSecondsKey(bookId): total,
      });
    } catch (_) {
      // Best-effort, like the reader's statistics.
    }
  }

  /// Flushes and releases the timer. The flush is fire-and-forget
  /// (dispose paths cannot await), matching the reader.
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _bankSegment();
    _since = null;
    _timer?.cancel();
    _timer = null;
    unawaited(_flush());
  }
}

/// Counts one finished work of [type] exactly once (batch144),
/// so 追完漫画 / 听完音频 / 看完视频 survive removing the work
/// from 我的宝藏 afterwards. Best-effort.
void claimFinishedWork(
  LibraryRepository repository,
  String type,
  String bookId,
) {
  unawaited(() async {
    try {
      await repository.claimOnceCounter(
        guardKey: statsFinishedGuardKey(type, bookId),
        countKey: statsFinishedCountKey(type),
      );
    } catch (_) {}
  }());
}
