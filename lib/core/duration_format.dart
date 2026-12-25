/// The one reading-duration label (1.0.16): whole minutes, hours
/// once past an hour, and an honest 不足1分钟 for a positive
/// sub-minute total instead of rounding it down to 0. Moved out
/// of the settings page when 阅读统计 became its own root page;
/// the statistics page is the caller now, and any future surface
/// showing reading time shares this wording.
String formatReadingDuration(int seconds) {
  if (seconds <= 0) return '0分钟';
  final hours = seconds ~/ 3600;
  final minutes = (seconds % 3600) ~/ 60;
  if (hours > 0) return minutes > 0 ? '$hours小时$minutes分钟' : '$hours小时';
  if (minutes > 0) return '$minutes分钟';
  return '不足1分钟';
}
