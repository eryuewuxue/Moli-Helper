import 'dart:convert';

import '../../core/reader_settings.dart';

/// Black-overlay alpha for the brightness fallback used when the native
/// window-brightness channel is unavailable: manual value 1 = no dim,
/// 0 = strongly dimmed but never fully black (controls stay findable).
double brightnessOverlayAlpha(ReaderSettings settings) {
  if (settings.brightnessMode != ReaderBrightnessMode.manual) return 0;
  return ((1 - settings.brightnessValue) * 0.72).clamp(0.0, 0.72);
}

// ---------------------------------------------------------------------------
// 1.0.10 reader-menu preferences (B group).
//
// New menu/session fields that ReaderSettings (C group) does not carry
// yet live in their own app_settings JSON under [readerMenuPrefsKey],
// written through the same repository setting store as reader_settings.
// Integration接线点： fold these fields into ReaderSettings (defaults:
// hideStatusBar=true, keepScreenOnMinutes=0,
// progressBarMode=chapterPages, lastAutoTurnSeconds=30, plus
// keepScreenOn=true / volumeKeyTurn=true) and add the key to the
// backup whitelist, then this side store can be retired.
// ---------------------------------------------------------------------------

const readerMenuPrefsKey = 'reader_menu_prefs_v1';

/// Auto-turn custom interval bounds (seconds). The upper bound matches
/// ReaderSettings.maxAutoTurnSeconds so copyWith never silently clamps
/// a validated value.
const minAutoTurnSeconds = 3;
const maxAutoTurnSeconds = ReaderSettings.maxAutoTurnSeconds;

/// Keep-screen-on timed cap: 0 = unlimited, otherwise 1..720 minutes.
const maxKeepScreenOnMinutes = 720;

/// What the menu progress slider adjusts (1.0.10). Default is
/// [chapterPages] （页数： slider moves within the current chapter);
/// [chapter] makes it a chapter slider. The 上一章/下一章 buttons beside
/// the slider work the same in both modes.
enum ReaderProgressBarMode {
  chapterPages('chapterPages', '页数'),
  chapter('chapter', '章节');

  const ReaderProgressBarMode(this.id, this.label);

  final String id;
  final String label;

  static ReaderProgressBarMode fromId(String? id) {
    for (final mode in ReaderProgressBarMode.values) {
      if (mode.id == id) return mode;
    }
    return ReaderProgressBarMode.chapterPages;
  }
}

class ReaderMenuPrefs {
  const ReaderMenuPrefs({
    this.hideStatusBar = true,
    this.keepScreenOnMinutes = 0,
    this.progressBarMode = ReaderProgressBarMode.chapterPages,
    this.lastAutoTurnSeconds = ReaderSettings.defaultAutoTurnSeconds,
    this.menuColorArgb,
  });

  /// Hide the status bar while reading (menu open shows it again).
  final bool hideStatusBar;

  /// Timed keep-screen-on cap in minutes; 0 = unlimited while the
  /// keepScreenOn switch is on.
  final int keepScreenOnMinutes;

  final ReaderProgressBarMode progressBarMode;

  /// Interval the top auto-turn button re-enables with one tap.
  final int lastAutoTurnSeconds;

  /// Optional floating-menu colour. Null follows the reading palette.
  final int? menuColorArgb;

  ReaderMenuPrefs copyWith({
    bool? hideStatusBar,
    int? keepScreenOnMinutes,
    ReaderProgressBarMode? progressBarMode,
    int? lastAutoTurnSeconds,
    int? menuColorArgb,
    bool clearMenuColor = false,
  }) {
    return ReaderMenuPrefs(
      hideStatusBar: hideStatusBar ?? this.hideStatusBar,
      keepScreenOnMinutes: (keepScreenOnMinutes ?? this.keepScreenOnMinutes)
          .clamp(0, maxKeepScreenOnMinutes),
      progressBarMode: progressBarMode ?? this.progressBarMode,
      lastAutoTurnSeconds: (lastAutoTurnSeconds ?? this.lastAutoTurnSeconds)
          .clamp(minAutoTurnSeconds, maxAutoTurnSeconds),
      menuColorArgb: clearMenuColor
          ? null
          : (menuColorArgb ?? this.menuColorArgb),
    );
  }

  Map<String, dynamic> toJson() => {
    '_v': 2,
    'hideStatusBar': hideStatusBar,
    'keepScreenOnMinutes': 0,
    'progressBarMode': progressBarMode.id,
    'lastAutoTurnSeconds': lastAutoTurnSeconds,
    'menuColorArgb': menuColorArgb,
  };

  factory ReaderMenuPrefs.fromJson(Map<String, dynamic> json) {
    const defaults = ReaderMenuPrefs();
    return ReaderMenuPrefs(
      hideStatusBar: json['hideStatusBar'] is bool
          ? json['hideStatusBar'] as bool
          : defaults.hideStatusBar,
      // Legacy 'hideNavigationBar' keys in stored JSON are ignored:
      // the gesture bar is never hidden (1.0.14 double-back fix).
      // 2.0: screen-on is a plain switch; a timeout is no longer applied.
      keepScreenOnMinutes: 0,
      progressBarMode: ReaderProgressBarMode.fromId(
        json['progressBarMode'] is String
            ? json['progressBarMode'] as String
            : null,
      ),
      lastAutoTurnSeconds: json['lastAutoTurnSeconds'] is num
          ? (json['lastAutoTurnSeconds'] as num).toInt()
          : defaults.lastAutoTurnSeconds,
      menuColorArgb: json['menuColorArgb'] is num
          ? (json['menuColorArgb'] as num).toInt().clamp(0x00000000, 0xFFFFFFFF)
          : null,
    ).copyWith();
  }

  String encode() => jsonEncode(toJson());

  static ReaderMenuPrefs decode(String? encoded) {
    if (encoded == null || encoded.isEmpty) return const ReaderMenuPrefs();
    try {
      final raw = jsonDecode(encoded);
      if (raw is Map<String, dynamic>) return ReaderMenuPrefs.fromJson(raw);
      if (raw is Map) {
        return ReaderMenuPrefs.fromJson(Map<String, dynamic>.from(raw));
      }
    } catch (_) {
      // Corrupt preferences should never stop someone from reading.
    }
    return const ReaderMenuPrefs();
  }

  /// Version 1 encoded the old "keep on for N minutes" feature. Apply the
  /// new always-on default for that legacy store exactly once; after `_v: 2`
  /// is persisted an explicit off choice is respected.
  static bool needsKeepScreenOnDefault(String? encoded) {
    if (encoded == null || encoded.isEmpty) return true;
    try {
      final raw = jsonDecode(encoded);
      return raw is! Map ||
          (raw['_v'] is! num) ||
          (raw['_v'] as num).toInt() < 2;
    } catch (_) {
      return true;
    }
  }

  @override
  bool operator ==(Object other) =>
      other is ReaderMenuPrefs &&
      other.hideStatusBar == hideStatusBar &&
      other.keepScreenOnMinutes == keepScreenOnMinutes &&
      other.progressBarMode == progressBarMode &&
      other.lastAutoTurnSeconds == lastAutoTurnSeconds &&
      other.menuColorArgb == menuColorArgb;

  @override
  int get hashCode => Object.hash(
    hideStatusBar,
    keepScreenOnMinutes,
    progressBarMode,
    lastAutoTurnSeconds,
    menuColorArgb,
  );
}

/// Parses a user-typed auto-turn interval. Returns null outside
/// [minAutoTurnSeconds]..[maxAutoTurnSeconds] or for non-numeric input.
int? parseAutoTurnSecondsInput(String input) {
  final value = int.tryParse(input.trim());
  if (value == null ||
      value < minAutoTurnSeconds ||
      value > maxAutoTurnSeconds) {
    return null;
  }
  return value;
}

/// Parses a user-typed keep-screen-on cap. 0 = unlimited; returns null
/// outside 0..[maxKeepScreenOnMinutes] or for non-numeric input.
int? parseKeepScreenOnMinutesInput(String input) {
  final value = int.tryParse(input.trim());
  if (value == null || value < 0 || value > maxKeepScreenOnMinutes) {
    return null;
  }
  return value;
}

/// 1.0.10 defaults migration: the first reader open with no menu prefs
/// turns keep-screen-on and volume-key turns ON (the new defaults),
/// whatever older builds stored. Once menu prefs exist the user's own
/// switches are respected exactly.
ReaderSettings applyReaderMenuDefaults(
  ReaderSettings settings, {
  required bool firstMenuPrefs,
}) {
  if (!firstMenuPrefs) return settings;
  return settings.copyWith(keepScreenOn: true, volumeKeyTurn: true);
}
