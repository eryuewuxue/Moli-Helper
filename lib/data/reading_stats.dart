/// Reading-statistics aggregation (1.0.16): pure functions over
/// the per-day second counters the reader banks into
/// `app_settings` under `stats_today_seconds_YYYY-MM-DD` (see
/// `statsDayKey` in core/moli_date.dart). No new tracking: the
/// statistics page reads exactly what the reader already writes,
/// plus the `stats_total_seconds` / `stats_finished_books`
/// counters and row counts from the highlights/bookmarks tables.
///
/// Everything here is a pure function of a `Map<DateTime, int>`
/// keyed by local midnight, so streaks, windows and chart scales
/// are unit-testable without a database or a clock. Day
/// arithmetic always goes through `DateTime(year, month, day ± n)`
/// (calendar fields), never `Duration(days: n)` on an instant, so
/// a DST transition cannot shift a day key by an hour and split
/// one reading day into two.
library;

/// One day's banked reading seconds.
typedef ReadingDay = ({DateTime day, int seconds});

/// Everything the statistics root page shows, read in one go by
/// `LibraryRepository.readingStats`.
class ReadingStatsSnapshot {
  const ReadingStatsSnapshot({
    required this.byDay,
    required this.totalSeconds,
    required this.finishedBooks,
    required this.highlightCount,
    required this.noteCount,
    required this.bookmarkCount,
    this.byBook = const {},
  });

  /// Per-day seconds keyed by local midnight; only days with a
  /// positive, parseable record are present.
  final Map<DateTime, int> byDay;

  /// Lifetime reading seconds (`stats_total_seconds`, never less
  /// than the sum of the known days).
  final int totalSeconds;

  /// Books counted finished (`stats_finished_books`).
  final int finishedBooks;

  /// Highlights whose note is empty （划线）.
  final int highlightCount;

  /// Highlights carrying a note （笔记）.
  final int noteCount;

  /// Bookmark rows.
  final int bookmarkCount;

  /// Lifetime reading seconds keyed by the book id. Older installs have no
  /// per-book counter yet, so an absent entry simply means zero.
  final Map<String, int> byBook;

  /// True when nothing has ever been recorded: no reading time,
  /// no finished book, no excerpt. The page shows its empty card
  /// only then — a reader with highlights but no banked minute
  /// still sees their counts.
  bool get isEmpty =>
      byDay.isEmpty &&
      totalSeconds <= 0 &&
      finishedBooks <= 0 &&
      highlightCount <= 0 &&
      noteCount <= 0 &&
      bookmarkCount <= 0 &&
      byBook.isEmpty;

  /// Seconds spent with one particular book. Kept beside the legacy
  /// aggregate counters so existing databases keep working untouched.
  int secondsForBook(String bookId) => byBook[bookId] ?? 0;
}

/// Prefix used by the reader for a single book's lifetime seconds.
const statsBookSecondsPrefix = 'stats_book_seconds_';

/// Key under which the reader banks time for [bookId].
String statsBookSecondsKey(String bookId) => '$statsBookSecondsPrefix$bookId';

/// Parses per-book counters from the settings prefix query.
Map<String, int> parseStatsBookEntries(Map<String, String> entries) {
  final byBook = <String, int>{};
  for (final entry in entries.entries) {
    if (!entry.key.startsWith(statsBookSecondsPrefix)) continue;
    final id = entry.key.substring(statsBookSecondsPrefix.length);
    if (id.isEmpty) continue;
    final seconds = int.tryParse(entry.value);
    if (seconds == null || seconds <= 0) continue;
    byBook[id] = seconds;
  }
  return byBook;
}

/// Local midnight of [day]'s calendar date.
DateTime statsDay(DateTime day) => DateTime(day.year, day.month, day.day);

/// [day] shifted by [n] calendar days (DST-safe: field
/// arithmetic, not instant arithmetic).
DateTime statsAddDays(DateTime day, int n) =>
    DateTime(day.year, day.month, day.day + n);

/// Monday of the week containing [day] (weeks run Mon–Sun).
DateTime statsMondayOf(DateTime day) =>
    statsAddDays(statsDay(day), -(day.weekday - DateTime.monday));

final _dayKeyPattern = RegExp(r'^stats_today_seconds_(\d{4})-(\d{2})-(\d{2})$');

/// Parses raw `app_settings` entries into per-day seconds. The
/// repository's prefix query can only narrow by LIKE, so this
/// anchored pattern is the real filter: look-alike keys (a
/// wildcard-matched `statsXtoday…`, a junk suffix, an impossible
/// date like Feb 30) are dropped, as are non-numeric, negative
/// and zero values — the reader only ever banks positive
/// seconds, so a zero row is corruption, not a reading day, and
/// must not become the earliest record or inflate 阅读天数.
Map<DateTime, int> parseStatsDayEntries(Map<String, String> entries) {
  final byDay = <DateTime, int>{};
  for (final entry in entries.entries) {
    final match = _dayKeyPattern.firstMatch(entry.key);
    if (match == null) continue;
    final year = int.parse(match.group(1)!);
    final month = int.parse(match.group(2)!);
    final day = int.parse(match.group(3)!);
    final date = DateTime(year, month, day);
    // DateTime normalises overflow (Feb 30 → Mar 2); a key that
    // does not round-trip was never a real day.
    if (date.year != year || date.month != month || date.day != day) {
      continue;
    }
    final seconds = int.tryParse(entry.value);
    if (seconds == null || seconds <= 0) continue;
    byDay[date] = seconds;
  }
  return byDay;
}

/// Parses a lifetime counter (`stats_total_seconds`,
/// `stats_finished_books`): missing, non-numeric or negative
/// reads as 0 — the old settings page's parse-or-zero behaviour.
int parseStatsCounter(String? raw) {
  final value = int.tryParse(raw ?? '');
  return (value == null || value < 0) ? 0 : value;
}

/// Seconds banked on [day] (0 when unrecorded).
int statsSecondsOn(Map<DateTime, int> byDay, DateTime day) =>
    byDay[statsDay(day)] ?? 0;

/// Sum of the known per-day records.
int statsDaySecondsTotal(Map<DateTime, int> byDay) =>
    byDay.values.fold(0, (sum, seconds) => sum + seconds);

/// Days with any recorded reading.
int statsReadingDayCount(Map<DateTime, int> byDay) =>
    byDay.values.where((seconds) => seconds > 0).length;

/// Current streak ending today — or yesterday when today is
/// still blank, so the streak is not reported broken before the
/// day is over. A blank yesterday ends it at 0.
int statsCurrentStreak(Map<DateTime, int> byDay, DateTime today) {
  var cursor = statsDay(today);
  if (statsSecondsOn(byDay, cursor) <= 0) {
    cursor = statsAddDays(cursor, -1);
    if (statsSecondsOn(byDay, cursor) <= 0) return 0;
  }
  var streak = 0;
  while (statsSecondsOn(byDay, cursor) > 0) {
    streak++;
    cursor = statsAddDays(cursor, -1);
  }
  return streak;
}

/// Longest run of consecutive reading days ever recorded.
int statsLongestStreak(Map<DateTime, int> byDay) {
  final days = byDay.keys.where((day) => (byDay[day] ?? 0) > 0).toList()
    ..sort();
  var longest = 0;
  var run = 0;
  DateTime? previous;
  for (final day in days) {
    run = (previous != null && statsAddDays(previous, 1) == day) ? run + 1 : 1;
    if (run > longest) longest = run;
    previous = day;
  }
  return longest;
}

/// Earliest recorded reading day, or null when there is none.
/// The heatmap draws nothing before it.
DateTime? statsEarliestDay(Map<DateTime, int> byDay) {
  DateTime? earliest;
  for (final entry in byDay.entries) {
    if (entry.value <= 0) continue;
    if (earliest == null || entry.key.isBefore(earliest)) {
      earliest = entry.key;
    }
  }
  return earliest;
}

/// The single biggest reading day; ties keep the earliest date.
/// Null when nothing is recorded.
ReadingDay? statsBestDay(Map<DateTime, int> byDay) {
  ReadingDay? best;
  for (final entry in byDay.entries) {
    if (entry.value <= 0) continue;
    if (best == null ||
        entry.value > best.seconds ||
        (entry.value == best.seconds && entry.key.isBefore(best.day))) {
      best = (day: entry.key, seconds: entry.value);
    }
  }
  return best;
}

/// Monday–Sunday of the week containing [today].
List<DateTime> statsWeekDays(DateTime today) {
  final monday = statsMondayOf(today);
  return [for (var i = 0; i < 7; i++) statsAddDays(monday, i)];
}

/// The [count] days ending today, oldest first (the trend
/// chart's month window is the last 30 days, not a calendar
/// month, so it never shrinks at a month boundary).
List<DateTime> statsLastDays(DateTime today, int count) {
  final end = statsDay(today);
  return [for (var i = count - 1; i >= 0; i--) statsAddDays(end, -i)];
}

/// [weeks] Monday-first week columns ending with the current
/// week, for the heatmap: column-major, each column Mon–Sun.
/// The last column contains [today] at row `today.weekday - 1`;
/// days after today in that column are in the future and the
/// painter leaves them blank.
List<List<DateTime>> statsHeatmapWeeks(DateTime today, {int weeks = 26}) {
  final firstMonday = statsAddDays(statsMondayOf(today), -(weeks - 1) * 7);
  return [
    for (var week = 0; week < weeks; week++)
      [
        for (var row = 0; row < 7; row++)
          statsAddDays(firstMonday, week * 7 + row),
      ],
  ];
}

/// Bar-chart scale top, in minutes, rounded up to the
/// 1/5/10/15/30/60 tiers (then whole hours) so a sub-minute
/// day still gets a visible bar instead of a 15-minute scale: a 42-minute best day
/// charts against 60, a 10-minute day against 15, so short
/// sessions still read as bars instead of a flat line. An empty
/// window keeps the 15-minute floor.
int statsChartScaleMinutes(int maxSeconds) {
  final maxMinutes = (maxSeconds + 59) ~/ 60;
  if (maxMinutes <= 1) return 1;
  if (maxMinutes <= 5) return 5;
  if (maxMinutes <= 10) return 10;
  if (maxMinutes <= 15) return 15;
  if (maxMinutes <= 30) return 30;
  if (maxMinutes <= 60) return 60;
  return ((maxMinutes + 59) ~/ 60) * 60;
}

/// Heatmap blue level 0–4 for one day: blank, then the
/// 15/30/60-minute thresholds.
int statsHeatLevel(int seconds) {
  if (seconds <= 0) return 0;
  if (seconds < 15 * 60) return 1;
  if (seconds < 30 * 60) return 2;
  if (seconds < 60 * 60) return 3;
  return 4;
}

/// Reading level: 1,000 levels in total, six banked reading hours per
/// level. Every existing second counter contributes, including sessions
/// banked before per-book counters were added.
const int statsSecondsPerLevel = 6 * 60 * 60;
const int statsMaxLevel = 1000;

int statsLevelFor(int totalSeconds) {
  if (totalSeconds <= 0) return 1;
  return (totalSeconds ~/ statsSecondsPerLevel + 1).clamp(1, statsMaxLevel);
}

/// Progress within the current level, from 0 to 1. The final level is full.
double statsLevelProgress(int totalSeconds) {
  final level = statsLevelFor(totalSeconds);
  if (level >= statsMaxLevel) return 1;
  final inLevel = totalSeconds % statsSecondsPerLevel;
  return inLevel / statsSecondsPerLevel;
}

/// Seconds still needed to reach the next level; zero at max level.
int statsSecondsToNextLevel(int totalSeconds) {
  if (statsLevelFor(totalSeconds) >= statsMaxLevel) return 0;
  final inLevel = totalSeconds % statsSecondsPerLevel;
  return statsSecondsPerLevel - inLevel;
}

/// A display title matching the reader's current level band.
String statsLevelTitle(int level) {
  if (level >= 1000) return '阅界宗师';
  if (level >= 600) return '书海行者';
  if (level >= 300) return '阅界行者';
  if (level >= 100) return '博阅者';
  if (level >= 50) return '藏书家';
  if (level >= 30) return '研读者';
  if (level >= 10) return '书友';
  return '初读者';
}
