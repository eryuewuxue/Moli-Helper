/// The one date label (1.0.14 dedup): `yyyy-MM-dd` in local
/// time, previously hand-formatted in highlights, bookmarks
/// and the settings daily-stats key.
String moliDateLabel(DateTime date) =>
    '${date.year.toString().padLeft(4, '0')}-${date.month.toString().padLeft(2, '0')}'
    '-${date.day.toString().padLeft(2, '0')}';

/// app_settings key for one day's reading seconds (statistics
/// display reads these; the reader only writes).
String statsDayKey(DateTime day) => 'stats_today_seconds_${moliDateLabel(day)}';

/// [moliDateLabel] for a milliseconds-since-epoch timestamp.
String moliDateLabelMs(int ms) =>
    moliDateLabel(DateTime.fromMillisecondsSinceEpoch(ms));
