import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show compute, listEquals;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../../widgets/moli_loading.dart';
import '../../widgets/moli_spinner.dart';

import 'package:flutter/scheduler.dart' show SchedulerBinding, SchedulerPhase;
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:provider/provider.dart';

import '../../core/app_theme.dart';
import '../../core/content_block.dart';
import '../../core/highlight_colors.dart';
import '../../core/moli_date.dart';
import '../../core/volume_title.dart';
import '../../core/reader_settings.dart';
import '../../data/library_repository.dart';
import '../../data/reading_stats.dart' show statsBookSecondsPrefix;
import '../../import/parsed_book.dart' show ParsedFont;
import '../../import/woff2_decoder.dart';
import '../../widgets/book_cover.dart';
import '../../widgets/edge_blur_band.dart';
import '../../widgets/export_text.dart'
    show saveBytesViaNativeSavePicker, saveImageToGallery;
import '../../widgets/moli_color_panel.dart';
import '../../widgets/moli_dialog.dart';
import '../../widgets/floating_button.dart';
import '../../widgets/moli_sheet.dart';
import '../../widgets/moli_snackbar.dart';
import '../extensions/extension_buttons.dart';
import '../extensions/extension_html_area.dart';
import '../extensions/extension_models.dart';
import '../extensions/extension_open_url.dart';
import '../extensions/extension_login_sheet.dart' show ExtensionLoginButton;
import '../extensions/extension_store.dart';
import '../browser/embedded_web_page.dart';
import '../extensions/paragraph_comment_sheet.dart';
import '../extensions/paragraph_comments.dart';
import '../library/book_detail_opener.dart';
import 'change_source.dart';
import 'bubble_rule.dart' show bubbleRuleConfig, loadBubbleRuleConfig;
import 'dictionary_rule.dart' show showDictionarySheet;
import '../library/highlights_screen.dart';
import '../library/user_error.dart';
import 'book_search_screen.dart';
import 'contents_sheet.dart';
import 'custom_background.dart';
import 'custom_font_import.dart';
import 'image_viewer.dart';
import 'interface_panel.dart';
import 'moli_page_scroll_physics.dart';
import 'page_curl.dart';
import 'page_turn_intent.dart';
import 'pagination.dart';
import 'player_settings.dart'
    show loadPlayerSettings, playerSettingsCache, precacheChapterIndices;
import 'reader_menu_preferences.dart';
import 'text_selection.dart';
import 'tts_engine.dart';
import 'tts_screen.dart';
import '../../widgets/moli_page_route.dart';
export 'reader_menu_preferences.dart';

// Persisted pagination is only a cache: decoded numbers are bounded before
// they become indices, doubles or geometry. Actual chapter bounds are checked
// again when a restored entry is first used.
const double _persistedGeometryLimit = 1000000000;

int? _persistedInt(Object? value, int min, int max) {
  if (value is! num) return null;
  final d = value.toDouble();
  if (!d.isFinite || d < min || d > max || d != d.truncateToDouble()) {
    return null;
  }
  return d.toInt();
}

double? _persistedDouble(
  Object? value, {
  double min = 0,
  double max = _persistedGeometryLimit,
}) {
  if (value is! num) return null;
  final d = value.toDouble();
  if (!d.isFinite || d < min || d > max) return null;
  return d;
}

PageFragment? _decodePersistedFragment(Object? raw) {
  if (raw is! List || raw.length < 13) return null;
  final blockIndex = _persistedInt(raw[0], 0, 0x7fffffff);
  final typeIndex = _persistedInt(raw[1], 0, BlockType.values.length - 1);
  final start = _persistedInt(raw[2], 0, 0x7fffffff);
  final end = _persistedInt(raw[3], 0, 0x7fffffff);
  final leadingGap = _persistedDouble(raw[4]);
  final trailingGap = _persistedDouble(raw[5]);
  final height = _persistedDouble(raw[6]);
  final boxTop = _persistedInt(raw[7], 0, 1);
  final boxBottom = _persistedInt(raw[8], 0, 1);
  final tableRowStart = _persistedInt(raw[9], 0, 0x7fffffff);
  final tableRowEnd = _persistedInt(raw[10], 0, 0x7fffffff);
  final sliceOffset = _persistedDouble(raw[11]);
  final sliceContentHeight = _persistedDouble(raw[12]);
  final entireTable = raw.length > 13 ? _persistedInt(raw[13], 0, 1) : 0;
  final tableFontShrink = raw.length > 14
      ? _persistedDouble(raw[14], max: 100)
      : 0.0;
  final tableFitScale = raw.length > 15
      ? _persistedDouble(raw[15], min: 1e-6, max: 100)
      : 1.0;
  final tableCanvasWidth = raw.length > 16 ? _persistedDouble(raw[16]) : 0.0;
  if (blockIndex == null ||
      typeIndex == null ||
      start == null ||
      end == null ||
      leadingGap == null ||
      trailingGap == null ||
      height == null ||
      boxTop == null ||
      boxBottom == null ||
      tableRowStart == null ||
      tableRowEnd == null ||
      sliceOffset == null ||
      sliceContentHeight == null ||
      entireTable == null ||
      tableFontShrink == null ||
      tableFitScale == null ||
      tableCanvasWidth == null ||
      start > end ||
      tableRowStart > tableRowEnd) {
    return null;
  }
  return PageFragment(
    blockIndex: blockIndex,
    type: BlockType.values[typeIndex],
    start: start,
    end: end,
    leadingGap: leadingGap,
    trailingGap: trailingGap,
    height: height,
    boxTop: boxTop != 0,
    boxBottom: boxBottom != 0,
    tableRowStart: tableRowStart,
    tableRowEnd: tableRowEnd,
    sliceOffset: sliceOffset,
    sliceContentHeight: sliceContentHeight,
    entireTable: entireTable != 0,
    tableFontShrink: tableFontShrink,
    tableFitScale: tableFitScale,
    tableCanvasWidth: tableCanvasWidth,
  );
}

ReaderPage? _decodePersistedPage(Object? raw) {
  if (raw is! Map) return null;
  final rawTitle = raw['t'];
  final rawVolume = raw['v'];
  final rawVolumeCover = raw['vc'];
  if ((rawTitle != null && rawTitle is! String) ||
      (rawVolume != null && rawVolume is! String)) {
    return null;
  }
  final titleHeight = raw['th'] == null
      ? 0.0
      : _persistedDouble(raw['th'], max: _persistedGeometryLimit);
  final rawFragments = raw['f'];
  if (titleHeight == null ||
      rawFragments is! List ||
      (rawFragments.isEmpty && rawVolume is! String)) {
    return null;
  }
  final fragments = <PageFragment>[];
  for (final rf in rawFragments) {
    final fragment = _decodePersistedFragment(rf);
    if (fragment == null) return null;
    fragments.add(fragment);
  }
  return ReaderPage(
    fragments: fragments,
    chapterTitle: rawTitle as String?,
    chapterTitleHeight: titleHeight,
    volumeTitle: rawVolume as String?,
    volumeCoverBlockIndex: rawVolumeCover is int ? rawVolumeCover : null,
  );
}

bool _persistedGeometryIsFinite(num value) =>
    value.isFinite && value >= 0 && value <= _persistedGeometryLimit;

/// Checks a restored cache entry against the chapter it claims to describe.
/// A valid signature alone is not enough: persisted JSON is untrusted input.
bool _persistedPagesMatchBlocks(
  List<ReaderPage> pages,
  List<ContentBlock> blocks,
) {
  if (pages.isEmpty || blocks.isEmpty) return false;
  for (final page in pages) {
    if ((page.fragments.isEmpty && !page.isVolumePage) ||
        !_persistedGeometryIsFinite(page.chapterTitleHeight)) {
      return false;
    }
    final coverIndex = page.volumeCoverBlockIndex;
    if (coverIndex != null &&
        (coverIndex < 0 ||
            coverIndex >= blocks.length ||
            blocks[coverIndex].type != BlockType.image)) {
      return false;
    }
    for (final f in page.fragments) {
      if (f.blockIndex < 0 || f.blockIndex >= blocks.length) return false;
      final block = blocks[f.blockIndex];
      if (f.type != block.type ||
          f.start < 0 ||
          f.end < f.start ||
          f.end > block.text.length ||
          f.tableRowStart < 0 ||
          f.tableRowEnd < f.tableRowStart ||
          f.tableRowEnd > block.tableRows.length ||
          !_persistedGeometryIsFinite(f.leadingGap) ||
          !_persistedGeometryIsFinite(f.trailingGap) ||
          !_persistedGeometryIsFinite(f.height) ||
          !_persistedGeometryIsFinite(f.sliceOffset) ||
          !_persistedGeometryIsFinite(f.sliceContentHeight) ||
          !f.tableFontShrink.isFinite ||
          f.tableFontShrink < 0 ||
          f.tableFontShrink > 100 ||
          !f.tableFitScale.isFinite ||
          f.tableFitScale < 1e-6 ||
          f.tableFitScale > 100 ||
          !_persistedGeometryIsFinite(f.tableCanvasWidth)) {
        return false;
      }
    }
  }
  return true;
}

// ---------------------------------------------------------------------------
// 1.0.9 reader-session settings & helpers.
//
// Session preferences live in ReaderSettings (settings/theme group
// fields brightnessMode / brightnessValue / keepScreenOn /
// volumeKeyTurn / autoTurnSeconds / sleepTimerMinutes, persisted in
// the reader_settings JSON); the reader applies their side effects.
//
// Native contract (D group implements in MainActivity), channel
// [readerNativeChannelName]:
//   Dart -> native  setKeepScreenOn {enabled: bool}
//   Dart -> native  setBrightness {value: double}   // 0..1 manual,
//                                                    // -1 = follow system
//   Dart -> native  setVolumeKeyTurn {enabled: bool} // intercept or not
//   native -> Dart  volumeKey  arguments: 'next' | 'prev'
//                   returns bool: true = consumed (page turned),
//                   false = not consumed (native adjusts volume).
//   Dart -> native  batteryPercent  returns int 0..100, or null
//                   when the level is unknown (the {电量图标}
//                   template segment then renders nothing).
// Every call is best-effort: a missing native side degrades to the
// overlay brightness fallback / no-op, never a crash.
// ---------------------------------------------------------------------------

const readerNativeChannelName = 'com.moli.reader/reader';

/// Framework system-bar mode for the reader (1.0.10, back fix
/// 1.0.14): menu/selection open always shows both bars; reading
/// may hide the status bar per [prefs], but the navigation /
/// gesture bar is NEVER hidden and immersiveSticky is never used.
///
/// Root cause of the device report "主菜单显示一次返回、纯阅读
/// 页面两次返回": pure reading hid both bars with
/// immersiveSticky, so the first edge swipe was consumed by the
/// system to reveal the bars transiently and only the second
/// swipe was delivered as back; with the menu up the bars were
/// already shown (edgeToEdge) and one swipe left the book. The
/// one-back iron rule outranks hiding the gesture bar: it stays
/// visible but transparent over the edge-blur melt (edge-to-edge),
/// so the predictive-back gesture is armed on the first swipe
/// exactly as it is with the menu open. The old hide-navigation-bar
/// preference and its toggle are deleted (1.0.14); legacy stored
/// keys are ignored on decode.
({SystemUiMode mode, List<SystemUiOverlay> overlays}) readerSystemUiMode({
  required bool chromeVisible,
  required ReaderMenuPrefs prefs,
}) {
  if (chromeVisible || !prefs.hideStatusBar) {
    return (mode: SystemUiMode.edgeToEdge, overlays: SystemUiOverlay.values);
  }
  return (mode: SystemUiMode.manual, overlays: const [SystemUiOverlay.bottom]);
}

/// Effective reading palette: the three built-in palettes are all
/// light, so 黑夜 is one dedicated night palette (semantic night
/// background + night ink) that overrides every daytime choice —
/// built-in palette, imported custom background image and its text
/// colour alike (1.0.13, user report: at night some backgrounds
/// made the text invisible and the day/night button appeared dead
/// with a custom background because the light palette short-
/// circuited the night branch). The custom background selection is
/// kept in settings and returns untouched in 白天. In 白天 a custom
/// background owns its surface/text colour as before.
/// WCAG contrast ratio between two opaque colours (batch234).
double _contrastRatio(Color a, Color b) {
  final la = a.computeLuminance();
  final lb = b.computeLuminance();
  final hi = la > lb ? la : lb;
  final lo = la > lb ? lb : la;
  return (hi + 0.05) / (lo + 0.05);
}

ReadingPalette readerPaletteFor({
  required ReaderSettings settings,
  required Brightness brightness,
  required MoliSemanticColors semantic,
}) {
  if (brightness != Brightness.dark && settings.customBackground != null) {
    // batch234, narrowed batch235 (user定版): only the reader
    // menu bar and the top/bottom blur bands follow the image
    // tone, not just the ink — a beige background with white menu
    // capsules looked pasted on. Drawer pages keep the app theme
    // untouched (showMoliSheet captures no caller theme and the
    // reader-local Theme carries no palette colours).
    // Background/blur tint = the image mean colour at
    // its opacity over the palette ground; surface keeps the hue,
    // lifted toward white on light images and deepened on dark
    // ones; divider is surface pulled toward the ink. Menu ink
    // keeps the chosen/effective colour while it stays readable
    // on the surface (contrast >= 4.5), otherwise it flips to
    // whichever of near-black / near-white reads better, so menu
    // text follows the background brightness automatically.
    final tone = customBackgroundPlaceholderColor(
      settings.customBackground!,
      settings.palette.background,
    );
    final dark = tone.computeLuminance() < 0.35;
    final surface = dark
        ? Color.lerp(tone, Colors.black, 0.22)!
        : Color.lerp(tone, Colors.white, 0.45)!;
    var ink = settings.effectiveTextColor;
    if (_contrastRatio(ink, surface) < 4.5) {
      const nearBlack = Color(0xFF1A1712);
      const nearWhite = Color(0xFFF7F3EA);
      ink =
          _contrastRatio(nearBlack, surface) >=
              _contrastRatio(nearWhite, surface)
          ? nearBlack
          : nearWhite;
    }
    return settings.palette.copyWith(
      background: tone,
      surface: surface,
      accent: semantic.accent,
      text: ink,
      secondary: Color.lerp(ink, surface, 0.34)!,
      divider: Color.lerp(surface, ink, 0.18)!,
      brightness: dark ? Brightness.dark : Brightness.light,
      usesResolvedInk: true,
    );
  }
  // 'auto' is not a stored palette id: the default is 'snow' and
  // normalizePaletteId maps 'auto' (and any unknown id) to 素白 on
  // copyWith/decode, so this branch is only reachable from a direct
  // ReaderSettings(paletteId: 'auto') construction. It is kept so
  // that construction still follows the global appearance in both
  // directions instead of silently pinning 素白. An explicit light
  // palette is the 白天 choice and 黑夜 always takes the semantic
  // night colours, so the reader never sits on a white page inside
  // a dark app.
  final auto = settings.paletteId == 'auto';
  if (settings.customPaletteColorArgb != null) return settings.palette;
  if (brightness != Brightness.dark && !auto) return settings.palette;
  return ReadingPalette(
    id: auto ? 'auto' : 'night',
    name: brightness == Brightness.dark ? '黑夜' : '自动',
    description: brightness == Brightness.dark ? '深蓝夜色，柔和蓝白字' : '跟随全局外观',
    background: semantic.paper,
    surface: semantic.card,
    text: semantic.ink,
    secondary: semantic.secondary,
    divider: semantic.hairline,
    accent: semantic.accent,
    brightness: brightness,
  );
}

/// System-bar insets the reader layout is allowed to see (1.0.11).
///
/// Root cause of the menu-open reflow: reading hides the status
/// bar by default, opening the menu shows both bars
/// (edgeToEdge, see [readerSystemUiMode]), and Android reports that
/// as a MediaQuery padding change (0 → status/nav height). Feeding
/// the live padding into the layout shrank the content box, changed
/// the pagination signature and re-paginated the chapter ~120ms
/// after the menu appeared — the text visibly jumped and the
/// synchronous re-measure hitched the menu animation.
///
/// The layout therefore reserves the bars-shown insets permanently:
/// the largest top/bottom inset observed this reader session wins
/// and never shrinks back when the bars hide. The bars are shown
/// while loading and whenever the menu/selection is open, so the
/// real values are observed before or at the first menu open; from
/// then on menu open/close cannot change the geometry at all.
/// [viewPadding] is folded in because it keeps the cutout/bar
/// reservation that [padding] drops when the keyboard or a
/// SafeArea consumes it. Insets are tens of dp, so keeping the max
/// across rotation/split-screen only ever reserves a little extra
/// edge space — it can never push content under a bar.
({double top, double bottom}) readerStableInsets({
  required EdgeInsets padding,
  required EdgeInsets viewPadding,
  required ({double top, double bottom})? previous,
}) {
  final top = math.max(padding.top, viewPadding.top);
  final bottom = math.max(padding.bottom, viewPadding.bottom);
  if (previous == null) return (top: top, bottom: bottom);
  return (
    top: math.max(previous.top, top),
    bottom: math.max(previous.bottom, bottom),
  );
}

const statsTotalSecondsKey = 'stats_total_seconds';
const statsFinishedBooksKey = 'stats_finished_books';

/// Splits one foreground reading segment [start, end) at local
/// midnights (1.0.16 statistics spec): microseconds per
/// `stats_today_seconds_YYYY-MM-DD` day key, so a segment that
/// crosses midnight is booked to both days instead of landing
/// entirely on the flush day. Empty when end <= start.
Map<String, int> statsMicrosByDay(DateTime start, DateTime end) {
  final byDay = <String, int>{};
  var cursor = start;
  while (cursor.isBefore(end)) {
    final midnight = DateTime(cursor.year, cursor.month, cursor.day + 1);
    final segmentEnd = end.isBefore(midnight) ? end : midnight;
    final micros = segmentEnd.difference(cursor).inMicroseconds;
    if (micros > 0) {
      final key = statsDayKey(cursor);
      byDay[key] = (byDay[key] ?? 0) + micros;
    }
    cursor = segmentEnd;
  }
  return byDay;
}

/// Allocates banked reading segments to whole seconds per day
/// (1.0.16): each segment is cut at midnight via
/// [statsMicrosByDay], sub-second remainders carry over per day
/// in [remainderMicros] so no fraction is lost or double-counted
/// across flushes, and the written total always equals the sum
/// of the written day seconds.
({Map<String, int> secondsByDay, Map<String, int> remainderMicros})
statsFlushAllocation(
  List<({DateTime start, DateTime end})> segments,
  Map<String, int> remainderMicros,
) {
  final microsByDay = Map<String, int>.of(remainderMicros);
  for (final segment in segments) {
    statsMicrosByDay(segment.start, segment.end).forEach((key, micros) {
      microsByDay[key] = (microsByDay[key] ?? 0) + micros;
    });
  }
  final secondsByDay = <String, int>{};
  final remainder = <String, int>{};
  microsByDay.forEach((key, micros) {
    final seconds = micros ~/ Duration.microsecondsPerSecond;
    if (seconds > 0) secondsByDay[key] = seconds;
    final rest = micros % Duration.microsecondsPerSecond;
    if (rest > 0) remainder[key] = rest;
  });
  return (secondsByDay: secondsByDay, remainderMicros: remainder);
}

/// Immutable copy of the visible chapter used as the outgoing layer while the
/// next/previous chapter slides in. Keeping pages/blocks/assets by reference
/// avoids copying text while still leaving the live reader state free to load.
class _ReaderChapterSnapshot {
  const _ReaderChapterSnapshot({
    required this.pages,
    required this.blocks,
    required this.assets,
    required this.pageIndex,
    required this.chapterTitle,
    required this.backgroundBytes,
    required this.backgroundSvgText,
    required this.percent,
    this.highlightsByBlock = const {},
  });

  final List<ReaderPage> pages;
  final List<ContentBlock> blocks;
  final Map<int, Uint8List> assets;
  final int pageIndex;
  final String chapterTitle;
  final Uint8List? backgroundBytes;
  final String? backgroundSvgText;

  /// Progress percent of the snapshotted page, so its footer keeps
  /// showing its own value while it slides away (1.0.6).
  final double percent;

  /// Highlight spans of the snapshotted page by block index, so
  /// the snapshot paints the same underlines as the live page —
  /// without them the marks vanished for the whole slide and
  /// popped back on settle (1.0.8 flicker audit).
  final Map<int, List<HighlightSpan>> highlightsByBlock;

  ReaderPage get page => pages[pageIndex.clamp(0, pages.length - 1)];
}

/// Where a chapter switch must land (1.0.6 ⑨⑩): the landing is decided
/// by the navigation intent alone, never by a remembered anchor.
/// Anchors only restore progress / keep position across re-pagination.
enum _LandingKind { firstPage, lastPage, anchor }

class _ChapterLanding {
  const _ChapterLanding.firstPage()
    : kind = _LandingKind.firstPage,
      block = 0,
      offset = 0;
  const _ChapterLanding.lastPage()
    : kind = _LandingKind.lastPage,
      block = 0,
      offset = 0;
  const _ChapterLanding.anchor(this.block, this.offset)
    : kind = _LandingKind.anchor;

  final _LandingKind kind;
  final int block;
  final int offset;

  int pageIn(List<ReaderPage> pages) {
    if (pages.isEmpty) return 0;
    return switch (kind) {
      _LandingKind.firstPage => 0,
      _LandingKind.lastPage => pages.length - 1,
      _LandingKind.anchor => findPageForAnchor(pages, block, offset),
    };
  }
}

/// One chapter's data fetched without touching live reader state
/// (1.0.6 atomic chapter switch): the caller applies every field in a
/// single setState, so a build can never see new blocks under the old
/// chapter index / page list (the 货不对板 root cause).
class _FetchedChapter {
  const _FetchedChapter({
    required this.index,
    required this.row,
    required this.loaded,
    required this.backgroundBytes,
    required this.backgroundSvgText,
    this.highlights = const [],
  });

  final int index;
  final Chapter row;
  final LoadedChapterContent loaded;
  final Uint8List? backgroundBytes;
  final String? backgroundSvgText;

  /// The chapter's highlights, fetched with the chapter and
  /// applied in the same setState: loading them afterwards made
  /// underlines pop in mid-transition (1.0.8 flicker audit).
  final List<Highlight> highlights;
}

/// One chapter spliced into the vertical long scroll (1.0.21):
/// its fetched data plus its pages at the current layout, so the
/// PageView can hold prev/current/next chapters head-to-tail and
/// scrolling crosses chapter boundaries without a transition.
/// [signature] is the pagination signature the pages were measured
/// with; a layout/settings change invalidates neighbour entries.
class _ScrollChapterEntry {
  const _ScrollChapterEntry({
    required this.fetched,
    required this.pages,
    required this.signature,
    required this.highlightsByBlock,
  });

  final _FetchedChapter fetched;
  final List<ReaderPage> pages;
  final String signature;
  final Map<int, List<HighlightSpan>> highlightsByBlock;
  int get index => fetched.index;
}

/// Release judgement for a chapter-boundary swipe (1.0.25).
/// In-chapter, PageScrollPhysics turns the page on any outward
/// release velocity past ~8px/s (tolerance) or past half a page
/// at rest. The boundary used to demand a 650px/s fling or 18%
/// displacement, so a natural swipe that would turn a page
/// in-chapter sprang back at the chapter edge — the cross-
/// chapter 阻尼感. Now a modest outward velocity (100px/s,
/// well above release noise, well below a deliberate swipe)
/// commits from a small displacement, 18% at rest still
/// commits, and a clear inward velocity springs back like
/// in-chapter. Displacement mapping itself was already 1:1
/// (overscroll delta -> boundaryDisp, no attenuation).
@visibleForTesting
bool boundaryDragCommits({
  required double disp,
  required double width,
  required double outwardSpeed,
}) {
  if (width <= 0 || disp <= 0) return false;
  if (disp > 16 && outwardSpeed > 100) return true;
  return disp > width * 0.18 && outwardSpeed > -100;
}

/// Identity of one physical tap: pointer id + its down timestamp
/// + a local press sequence. Pointer ids are reused by the
/// platform and timestamps can repeat (coarse clocks, synthetic
/// events), so the sequence — incremented on every recorded
/// pointer-down — is what guarantees one identity per press.
typedef ReaderTapIdentity = ({
  int pointer,
  Duration downStamp,
  int seq,
  int epoch,
});

/// Idempotent tap delivery (1.0.26). One physical tap can be
/// delivered twice — by the page GestureDetector and by the
/// raw-pointer fallback — in EITHER order: switching the turn mode
/// remounts recognizers and the first tap afterwards can reach the
/// fallback (post-frame) before the detector. The old dedup keyed
/// on the pointer-down frame record, which pointer-up cleared, so
/// fallback-first delivery left the detector's copy with no key
/// and the same tap turned two pages. This gate keys on the tap
/// identity instead and retains the last completed pointer, so
/// whichever copy arrives second is recognised and dropped,
/// independent of arena delivery order. Genuine rapid taps have
/// distinct down timestamps and are never eaten.
@visibleForTesting
class ReaderTapDedup {
  final Map<int, ({ReaderTapIdentity identity, Offset pos})> _down = {};
  final List<({ReaderTapIdentity identity, Offset pos, Duration? stamp})>
  _completed = [];
  Offset? _lastUntrackedPos;
  Duration? _lastUntrackedStamp;
  int _pressSeq = 0;
  int _epoch = 0;
  int? lastClaimedSeq;
  final List<ReaderTapIdentity> _handled = [];

  /// Duplicate deliveries of one press arrive within a frame or
  /// two of pointer-up; a genuine rapid next tap either carries
  /// its own tracked pointer-down identity or lands later than
  /// this window. 80ms sits below human rapid-tap intervals and
  /// below the 90ms rapid-turn animation step.
  static const Duration duplicateWindow = Duration(milliseconds: 80);

  void pointerDown(int pointer, Duration downStamp, Offset pos) {
    _down[pointer] = (
      identity: (
        pointer: pointer,
        downStamp: downStamp,
        seq: ++_pressSeq,
        epoch: _epoch,
      ),
      pos: pos,
    );
  }

  /// Records the release and returns the tap's identity (null when
  /// this pointer was never tracked as the reading pointer).
  ReaderTapIdentity? pointerUp(int pointer, Offset pos, {Duration? stamp}) {
    final entry = _down.remove(pointer);
    if (entry == null) return null;
    _completed.add((identity: entry.identity, pos: pos, stamp: stamp));
    if (_completed.length > 8) _completed.removeAt(0);
    return entry.identity;
  }

  void pointerCancel(int pointer) {
    _down.remove(pointer);
  }

  /// Turn-mode switch: drop retained identities so the first tap
  /// in the new mode cannot resolve against the old mode's press.
  void reset() {
    // Epoch bump: any identity minted before the switch is
    // rejected at claim time, however late it is delivered.
    _epoch++;
    _down.clear();
    _completed.clear();
    _lastUntrackedPos = null;
    _lastUntrackedStamp = null;
    _handled.clear();
  }

  /// Returns THIS claim's token (seq) or null when rejected:
  /// duplicate delivery or an identity from a previous epoch
  /// (mode switch). Callers must use the returned token as the
  /// intent id, never a shared last-claimed field (DS 1.0.29).
  int? _claimToken(ReaderTapIdentity identity) {
    if (identity.epoch != _epoch) return null;
    if (_handled.contains(identity)) return null;
    lastClaimedSeq = identity.seq;
    _handled.add(identity);
    if (_handled.length > 16) _handled.removeAt(0);
    return identity.seq;
  }

  bool _claim(ReaderTapIdentity identity) => _claimToken(identity) != null;

  /// Raw-pointer fallback delivery: identity known exactly.
  bool claimFallback(ReaderTapIdentity identity) => _claim(identity);
  int? claimFallbackToken(ReaderTapIdentity identity) => _claimToken(identity);

  /// GestureDetector delivery: TapUpDetails carries no pointer id
  /// or timestamp, so resolve the identity from the pointer
  /// lifecycle — a still-down pointer at this position
  /// (detector-first order), or the retained last completed
  /// pointer at the same position within [duplicateWindow] of
  /// its release (fallback-first / second detector copy, e.g.
  /// page detector + transition overlay both firing on the
  /// first tap after a turn-mode switch, 1.0.27). A later
  /// same-position tap is a genuine rapid tap and is processed.
  bool claimDetector(Offset pos, {Duration? stamp}) =>
      claimDetectorToken(pos, stamp: stamp) != null;

  int? claimDetectorToken(Offset pos, {Duration? stamp}) {
    ReaderTapIdentity? identity;
    for (final entry in _down.values) {
      if ((entry.pos - pos).distance <= 48) {
        identity = entry.identity;
        break;
      }
    }
    if (identity == null) {
      for (final done in _completed.reversed) {
        if ((done.pos - pos).distance <= 64 &&
            (stamp == null ||
                done.stamp == null ||
                stamp - done.stamp! <= duplicateWindow)) {
          identity = done.identity;
          break;
        }
      }
    }
    if (identity != null) return _claimToken(identity);
    // Untracked delivery (no pointer lifecycle seen): the same
    // press can still be delivered by two detectors in the same
    // frame. Only the first copy inside the window processes.
    if (_lastUntrackedPos != null &&
        (_lastUntrackedPos! - pos).distance <= 18 &&
        stamp != null &&
        _lastUntrackedStamp != null &&
        stamp - _lastUntrackedStamp! <= duplicateWindow) {
      return null;
    }
    _lastUntrackedPos = pos;
    _lastUntrackedStamp = stamp;
    return ++_pressSeq;
  }
}

class ReaderScreen extends StatefulWidget {
  const ReaderScreen({
    super.key,
    required this.book,
    required this.repository,
    this.initialChapter,
    this.initialBlock,
    this.initialOffset,
    this.onReselectSource,
  });

  final Book book;
  final LibraryRepository repository;

  /// Broken-source recovery: re-select the book file (digest
  /// verified). Returns null on success, else a message.
  final Future<String?> Function()? onReselectSource;

  /// Optional jump target (highlight list / search result). When set,
  /// the book opens at this anchor instead of the saved progress.
  final int? initialChapter;
  final int? initialBlock;
  final int? initialOffset;

  /// Drops the reader-side caches belonging to one book when it leaves the
  /// shelf: font registration state and in-memory pagination pages. The
  /// persisted pagination entries are pruned by the repository delete.
  static void clearBookCaches(String bookId) {
    _ReaderScreenState._fontFamiliesByBook.remove(bookId);
    _ReaderScreenState._attemptedFontsByBook.remove(bookId);
    _ReaderScreenState._paginationCache.removeWhere(
      (signature, _) => signature.split('|').contains(bookId),
    );
    _ReaderScreenState._unverifiedPaginationSignatures.removeWhere(
      (signature) => signature.split('|').contains(bookId),
    );
  }

  @override
  State<ReaderScreen> createState() => _ReaderScreenState();
}

/// Reader-local themes, built once (1.0.11): sheets, 目录 and toasts
/// opened from the reader follow the reading brightness instead of
/// staying light at night (or dark by day) when it differs from the
/// global appearance.
final _readerLightTheme = MoliTheme.light();
final _readerDarkTheme = MoliTheme.dark();

class _ReaderScreenState extends State<ReaderScreen>
    with WidgetsBindingObserver, TickerProviderStateMixin {
  /// Last known reader settings in this process (batch210):
  /// re-entering the reader paints the real palette / custom
  /// background tone on the very first frame instead of the
  /// default white palette while the settings row re-reads.
  /// Bootstrap still re-reads and overwrites, so a stale cache
  /// can only tint the loading frames, never the session.
  static ReaderSettings? _lastSettingsCache;

  ReaderSettings _settings = _lastSettingsCache ?? const ReaderSettings();

  /// Scaffold key so sheets/dialogs/toasts can be opened from a
  /// context under the reader's local Theme (night sheets/toast
  /// stay dark even when the global appearance is light).
  final _scaffoldKey = GlobalKey<ScaffoldState>();
  BuildContext get _readerContext => _scaffoldKey.currentContext ?? context;

  // --- 1.0.9 reader-session state -------------------------------------
  static const _readerChannel = MethodChannel(readerNativeChannelName);

  /// False once a native brightness call proves the channel is not
  /// implemented yet; manual brightness then uses the black-overlay
  /// fallback. Null = not probed yet (no overlay, no double-dim).
  bool? _brightnessChannelAvailable;

  /// Header/footer info clock (1.0.10): {时间}/{电量图标} refresh on
  /// the minute boundary. Battery null = unknown, so the battery
  /// segment renders nothing instead of a fake level. 1.0.16: a
  /// [ValueNotifier] listened to only by the header/footer chrome,
  /// so the minute tick rebuilds two text rows instead of
  /// setState-ing the whole reader (pages included).
  final ValueNotifier<({DateTime now, int? battery})> _infoClock =
      ValueNotifier((now: DateTime.now(), battery: null));
  Timer? _infoClockTimer;

  /// True while the app is paused/hidden (1.0.16): auto-turn,
  /// statistics and info-clock timers are cancelled outright in
  /// the background instead of waking the process to no-op, and
  /// re-armed on resume. Guards every (re)arm entry point so a
  /// settings push landing while backgrounded cannot resurrect
  /// a timer behind the lifecycle handler's back.
  bool _backgrounded = false;
  Timer? _autoTurnTimer;
  Timer? _sleepTimer;
  Timer? _keepOnTimer;
  String? _keepOnTimerKey;
  String? _autoTurnTimerKey;

  /// 1.0.10 menu preferences (see [ReaderMenuPrefs]).
  ReaderMenuPrefs _menuPrefs = const ReaderMenuPrefs();
  bool _sleepFired = false;

  /// Sleep-timer dim layer target alpha (0 = awake). Animated with a
  /// framework implicit animation; any touch wakes it back to 0.
  double _sleepDimAlpha = 0;

  /// Normalised slider position while the progress slider is being
  /// dragged (drives the preview bubble); null when not seeking.
  /// Meaning follows ReaderMenuPrefs.progressBarMode. A notifier,
  /// not setState (1.0.11): dragging the seek slider used to rebuild
  /// the whole reader — PageView pages included — on every tick.
  final ValueNotifier<double?> _seekSliderValue = ValueNotifier(null);

  /// Brightness slider position while dragging (1.0.16): a
  /// notifier, not setState — a drag used to rebuild the whole
  /// reader and re-push keep-screen-on/volume/brightness to the
  /// native channel on every tick. Only the brightness row
  /// listens; the channel push is throttled (see
  /// [_onBrightnessDrag]); settings land once on release.
  final ValueNotifier<double?> _brightnessDragValue = ValueNotifier(null);
  Timer? _brightnessThrottleTimer;
  double? _brightnessPendingPush;

  /// Last values actually sent to the native channel, so
  /// keep-screen-on / volume-key / brightness are pushed only
  /// when they change (1.0.16), never per slider tick.
  bool? _lastKeepOnSent;
  bool? _lastVolumeSent;
  double? _lastBrightnessSent;

  /// Palette currently painted, for footnote/selection styles built
  /// outside build. Day/night switching is instant: this is always a
  /// settled endpoint palette, never an interpolated frame.
  ReadingPalette? _displayPalette;

  /// Endpoint palette pinned while the app-wide AnimatedTheme (250ms)
  /// is still cross-fading the rest of the app. The reader itself
  /// switches instantly on the first frame — background, text and
  /// chrome all jump straight to the target — so it must not derive
  /// its colours from the theme's interpolated semantic colours
  /// during that window. The pin clears in build once the theme has
  /// reached the same endpoint; other pages keep their cross-fade.
  ReadingPalette? _palettePin;

  /// 1.1.0: a top-bar refresh is in flight → show a small spinner and
  /// ignore repeat taps instead of firing another reload.
  bool _refreshingPage = false;

  /// 先导航后加载：进阅读器立即显示光圈+骨架占位，不再等
  /// 600ms 才出光圈（旧逻辑慢开时整页空白像卡住）。

  // Reading statistics (write side only; display is the settings
  // group's page). Elapsed foreground time is banked on lifecycle
  // pauses and flushed periodically, so a crash loses <30s.
  bool _statsActive = false;
  DateTime? _statsSince;

  /// Banked foreground segments with their start times (1.0.16):
  /// the start stamp is what lets a flush cut a segment at
  /// midnight and book each part to its own day.
  final List<({DateTime start, DateTime end})> _statsSegments = [];

  /// Sub-second remainder per day key, carried between flushes.
  Map<String, int> _statsRemainderMicros = {};
  Timer? _statsTimer;
  bool _finishedCounted = false;
  List<ChapterMeta> _metas = const [];
  Chapter? _chapter;

  /// 目录后台刷新（batch140）：新章追加时原位扩目录，
  /// 当前章/页不动，翻到末章后新章直接可进。
  late final ExtensionStore _tocStore = ExtensionStore(widget.repository);

  void _onTocUpdated() {
    final update = _tocStore.tocUpdates.value;
    if (!mounted || update == null || update.bookId != widget.book.id) {
      return;
    }
    unawaited(() async {
      final fresh = await widget.repository.getChapterMetas(
        widget.book.id,
        forceRefresh: true,
      );
      if (!mounted) return;
      if (ExtensionStore.tocExtendsSession(_metas, fresh) &&
          fresh.length != _metas.length) {
        setState(() => _metas = fresh);
      }
    }());
  }

  Future<Chapter?> _chapterRowFor(int index) =>
      widget.repository.getChapter(widget.book.id, index);

  Future<LoadedChapterContent> _loadChapterFor(Chapter row) =>
      widget.repository.loadChapterContent(widget.book, row);

  List<ContentBlock> _blocks = const [];
  List<ReaderPage> _pages = const [];
  final Map<int, Uint8List> _assets = {};

  /// Full-bleed background artwork for the current chapter, resolved once
  /// per chapter load. Resolving it in every page's build scanned all
  /// blocks of the chapter for every visible page on every rebuild.
  Uint8List? _backgroundBytes;
  String? _backgroundSvgText;
  bool _fixedLayout = false;
  List<Bookmark> _bookmarks = const [];

  /// Embedded-font resolution for this book (source family -> registered
  /// family, null = failed and degraded). [_fontVersion] bumps when a
  /// face finishes registering so pagination re-measures with real
  /// metrics while keeping the reading anchor.
  Map<String, String?> _fontFamilies = {};
  int _fontVersion = 0;

  /// 1.0.19 enter-jank: font registrations in flight. Pagination
  /// waits for them (bounded by timeouts at the load sites) so a
  /// chapter is never measured twice — once with fallback metrics
  /// and again when the real face lands.
  int _fontsPending = 0;

  /// 1.0.19: adjacent pages build after the enter transition
  /// settles instead of competing with its first frames.
  bool _adjacentWarm = false;
  Timer? _adjacentWarmTimer;

  /// Per-book caches shared across reader instances: registered faces are
  /// not reloaded and failed faces are not retried on every chapter.
  static final Map<String, Map<String, String?>> _fontFamiliesByBook = {};
  static final Map<String, Set<String>> _attemptedFontsByBook = {};

  int _chapterIndex = 0;
  int _pageIndex = 0;
  int _anchorBlock = 0;
  int _anchorOffset = 0;
  _ChapterLanding? _pendingLanding;
  bool _finished = false;
  double _percent = 0;

  bool _loading = true;
  bool _switchingChapter = false;

  /// 章节占位页：点到哪章立即切到该章占位（标题+光圈+骨架），
  /// 正文加载完原位替换；失败原位重试/返回，不卡在旧页等。
  /// 目录/菜单/滑条跳转立即显示；翻页跨章先给快章一个短窗口
  /// 走原转场，超过 140ms 还没加载完才亮占位，边界拖拽不打断手势。
  int? _pendingChapterIndex;
  String? _pendingChapterError;
  bool _pendingChapterVisible = false;
  Timer? _pendingChapterTimer;
  String? _error;
  // Entering a book opens the clean reading page. A single tap in the centre
  // summons the floating frosted menu bars; it never pushes the text around.
  bool _chromeVisible = false;

  /// 章节原网址胶囊（主菜单顶部栏正下方）解析缓存：按章节索引
  /// 缓存 Future，菜单展开/收起的重建不重复查库；换章时索引
  /// 不符自动重解析。仅扩展书使用。
  int? _chapterUrlChapter;
  Future<String?>? _chapterUrlFuture;

  /// ext_book meta 章节表缓存：meta 含全部章节（数百 KB），
  /// 每换一章整包 jsonDecode 是阅读器掉帧之一；一本书只解一次。
  List<dynamic>? _metaChaptersCache;

  // --- 1.0.3 gesture state machine -------------------------------------
  // States are mutually exclusive: menu open (_chromeVisible) or a text
  // selection (_selection != null) disables every page-turn gesture on
  // the underlying page. Rapid page-turn taps are timestamped so a
  // centre tap that is part of a rapid sequence can never summon the
  // menu (the reported "连点翻页呼出菜单" bug: taps drift towards the
  // centre zone while turning quickly).
  /// Centre-tap menu suppression window (1.0.6): only long enough to
  /// cover the turn animation itself (~170-220ms) plus a finger-drift
  /// margin. The old 650ms window made a deliberate centre tap after
  /// rapid turning keep turning instead of summoning the menu. A
  /// manual swipe never opens this window at all.
  static const _rapidTapWindow = Duration(milliseconds: 250);

  /// Page-turn motion uses framework animation only: slide is the
  /// four shipped styles (1.0.17, see PageTurnMode), driven by a
  /// framework [AnimationController] + an M3 easing token that
  /// writes the page offset each tick (see [_animateToReaderPage]
  /// for why animateToPage cannot be used); the chapter-boundary
  /// drag follows the finger 1:1 and uses no curve. Durations are
  /// M3 tokens too: medium1 (250ms, nearest token above the old
  /// hand-tuned 220/240ms; medium1/250ms let a 240ms tap burst
  /// complete an extra turn and broke the 1.0.8 stop guarantee).
  ///
  /// Curve (1.0.14, device feel report "不知动画还是掉帧、视觉
  /// 不舒服"): Curves.ease (Cubic 0.25,0.1,0.25,1, the framework
  /// curve mature slide readers approximate), replacing 1.0.11's
  /// Easing.standard. Measured on a 390dp page at 120Hz over the
  /// same 250ms, standard's velocity profile lurches: frame steps
  /// 4 → 18 → 39dp, peaking at ~52dp/frame mid-turn, then a long
  /// sub-2dp/frame crawl — the eye reads the acceleration spike
  /// plus crawl as judder even at a locked frame rate. Ease steps
  /// ~7 → 12 → 16dp, peaks at ~30dp/frame (42% lower), is visibly
  /// moving on the first frame (no ease-in lag after the tap) and
  /// still lands softly (90% by ~162ms, last frames <1dp). The
  /// 250ms duration is unchanged, so the rapid-tap stop guarantee
  /// calibrated against it (1.0.8) is untouched.
  static const _turnCurve = Curves.ease;

  /// Ease-out continuation/recoil (1.0.14): the page arrives at
  /// the chapter switch already moving with the finger, so the
  /// remaining slide must not re-ease from rest (Curves.ease
  /// starts near-zero velocity — a visible hitch at release).
  /// Ease-out cubic starts at speed and only decelerates, the
  /// same shape as a swipe-release snap.
  static const _easeOutTurnCurve = Curves.easeOutCubic;
  static const _slideTurnDuration = Durations.medium1;

  /// Active page-turn style (1.0.17): 滑动 slide / 覆盖 cover /
  /// 上下滚动 vertical / 无动画 none. Pagination geometry never
  /// depends on it — modes only change how pages travel.
  PageTurnMode get _turnMode => _settings.pageTurnMode;
  bool get _verticalTurn => _turnMode == PageTurnMode.vertical;

  /// Whole-page turn modes (1.0.22): 滑动 and 覆盖 each carry a
  /// complete page — background, body, header and footer travel
  /// together; the fixed chrome overlay serves only 滚动/无动画.
  bool get _wholePageTurn =>
      _turnMode == PageTurnMode.slide ||
      _turnMode == PageTurnMode.cover ||
      _turnMode == PageTurnMode.simulation;

  /// 仿真 fold slant (1.0.23; discrete zones 1.0.24): -1 上斜折 /
  /// 0 近直折 / 1 下斜折 by grab third for forward turns, -1
  /// （左上卷回） for backward turns. Latched mid-turn so the fold
  /// angle never snaps between frames; only the long-press
  /// corner free drag drives it continuously from finger height.
  double _curlSlant = 1.0;

  // --- Long-press corner free drag (1.0.24, simulation only) ---
  // Long-pressing a page corner (right-top/right-bottom forward,
  // left-top back) grabs the corner: progress and slant follow
  // the finger until release completes or springs back.
  //
  // 1.0.25: the grab is a real arena participant
  // (_CornerGrabGestureRecognizer on the stable outer layer,
  // 320ms, 40dp pre-accept drift tolerance), not the 1.0.24
  // passive Listener + 480ms Timer. That design never entered
  // the arena: it needed the finger to stay within 18dp for
  // 480ms (any drift disarmed the timer) and relied on the
  // selection long-press recognizer winning at 500ms to block
  // the PageView drag. On a real finger — settling/rolling at
  // the screen edge, or starting to drag before the invisible
  // 480ms deadline — movement past 18dp disarmed the timer and
  // the PageView horizontal drag won the arena, so the corner
  // never followed. Synthetic tests held perfectly still for
  // 600ms and missed it. Now the corner recognizer wins the
  // arena itself (PageView drag and selection long-press are
  // rejected), while outside the corners it never enters the
  // arena at all, so selection/tap/swipe are untouched. A fast
  // swipe from a corner still turns ordinarily: the PageView
  // drag accepts at 18dp horizontal, well before 320ms.
  bool _cornerDragActive = false;

  /// Pointer claimed by the corner grab (1.0.30). The grab
  /// recognizer's end callback runs BEFORE the raw-pointer
  /// Listener sees the same pointer-up, so by the time
  /// _maybeRawTap judges the release _cornerDragActive is
  /// already false; a press held 320-350ms (grab deadline to
  /// raw-tap held limit) then turned twice — once by the corner
  /// release, once by the raw tap. The claim survives the
  /// release until the raw layer has seen (and dropped) that
  /// pointer's up.
  int? _cornerClaimedPointerId;
  CurlCorner? _cornerDragCorner;
  Offset _cornerDragGrab = Offset.zero;
  int _cornerDragOriginPage = 0;
  double _cornerDragProgress = 0;
  bool _cornerDragBoundary = false;
  final List<({double progress, Duration stamp})> _cornerDragSamples = [];

  /// Cover anchor page (1.0.22): the integer page the current
  /// cover travel started from. Forward of the anchor the
  /// current page slides away revealing the next page already
  /// in place beneath; backward of it the previous page is
  /// stationary beneath while the current page slides right
  /// over it. Direction is judged by the fractional page
  /// relative to this anchor — never by drag delta or
  /// programmatic target — so reversing mid-drag (or tapping
  /// back mid-animation) retraces the same rendering instead
  /// of flipping style mid-interval and snapping the departing
  /// page back to rest. The anchor re-syncs whenever the page
  /// lands on an integer, the one point where both renderings
  /// are the identity, so a flip there is continuous.
  int _coverAnchorPage = 0;

  /// Whether cover travel at fractional page [p] uses the
  /// forward rendering; re-syncs [_coverAnchorPage] at integer
  /// landings. Plain field write during build: idempotent for
  /// every page built in the same frame, no setState needed —
  /// the AnimatedBuilder rebuilds on controller ticks.
  bool _coverForwardFor(double p) {
    final nearest = p.round();
    if ((p - nearest).abs() < 0.002) _coverAnchorPage = nearest;
    return p >= _coverAnchorPage;
  }

  /// Offset along the turn axis for [px] travelled pixels.
  Offset _axisOffset(double px) =>
      _verticalTurn ? Offset(0, px) : Offset(px, 0);

  /// Offset for [fraction] of a page along the turn axis.
  Offset _fractionOffset(double fraction, double width, double height) =>
      _verticalTurn
      ? Offset(0, fraction * height)
      : Offset(fraction * width, 0);
  static const _chapterTurnDuration = Durations.medium1;
  Duration? _lastTurnTapStamp;
  Duration? _lastPointerUpStamp;
  Duration? _lastTurnTapFrameStamp;

  /// Monotonic gesture clock (batch114). Replaces the old
  /// process-wide persistent frame callback + shared static
  /// frame clock: that callback could never be unregistered
  /// and fired on every frame for the life of the process.
  /// SchedulerBinding.currentFrameTimeStamp is only valid
  /// inside frame production (null outside, assert in debug),
  /// while every reader here runs in gesture/timer callbacks,
  /// so the equivalent is this State's Stopwatch ([_tapClock],
  /// already the epoch of the corner-drag samples). Same-press
  /// dedup semantics are preserved: a link claim recorded
  /// after pointer-down still compares >= the down stamp, and
  /// rapid-tap windows now measure real elapsed time instead
  /// of a frame clock that froze while idle (which made the
  /// first tap after idle look like a rapid-sequence tap).
  Duration get _gestureClock => _tapClock.elapsed;

  /// Direction of the most recent page-turn tap (+1 forward, -1 back).
  /// A centre tap inside a rapid sequence continues this direction
  /// instead of being judged by which half it landed in (1.0.4: fast
  /// forward tapping drifting to centre-left used to jump back).

  /// Persisted highlights for the current chapter + live selection.
  List<Highlight> _chapterHighlights = const [];
  SelectionSpan? _selection;

  bool get _selectionActive => _selection != null;
  bool get _turnGesturesBlocked => _chromeVisible || _selectionActive;

  /// Images already precached, keyed by chapter + pagination signature
  /// + asset + display size + DPR (1.0.5): the old asset-id-only guard
  /// skipped re-precaching after a resize/rotation changed the decode
  /// size, and never guarded the background artwork at all.
  final Set<String> _precachedImageKeys = {};

  /// Adjacent chapters' loaded content, prewarmed near a chapter
  /// boundary so crossing into a chapter whose first page is a
  /// full-page illustration does not pay DB/zip + decode on the
  /// turn frame (1.0.4 full-image-page hitch). Capped to neighbours.
  final Map<int, Future<LoadedChapterContent>> _chapterContentCache = {};
  final Map<int, int> _chapterContentBytes = {};

  /// 1.1.0: the settled value behind each cached content future. Font
  /// stripping only rewrites the cache entry when it is still THIS
  /// loaded chapter, so an edit/refresh never resurrects stale text.
  final Map<int, LoadedChapterContent> _chapterContentValues = {};
  final Set<String> _prewarmedChapterKeys = {};
  String? _precacheScheduledKey;

  /// Resident-byte budget for cached neighbour chapters (1.0.5 memory
  /// audit): current chapter always stays, neighbours evict oldest
  /// first past this. Without it, three chapters of a picture book
  /// (full image/font bytes each) pinned a large slice of the book.
  static const _chapterCacheBudgetBytes = 32 << 20;

  /// Bumped on every chapter load; async work started for an older
  /// chapter (embedded fonts, highlights) must not apply its result
  /// to the chapter now on screen (1.0.5).
  int _chapterGeneration = 0;

  /// Selection drag updates go through this notifier so a drag rebuilds
  /// only the selection overlay, not the whole reader (1.0.5). The
  /// [_selection] field remains the source of truth for gesture
  /// blocking and toolbar actions.
  final ValueNotifier<SelectionSpan?> _selectionNotifier =
      ValueNotifier<SelectionSpan?>(null);
  final ValueNotifier<bool> _draggingSelectionNotifier = ValueNotifier<bool>(
    false,
  );

  /// Magnifier focal point while a handle (or the long-press
  /// drag) is moving: caret + line height of the moving end.
  final ValueNotifier<({Offset caret, double lineHeight})?>
  _selectionMagnifierNotifier =
      ValueNotifier<({Offset caret, double lineHeight})?>(null);

  /// Cross-page selection drag state: while the finger holds
  /// the top/bottom content edge, a dwell timer flips pages and
  /// the moving end advances to the new page's edge, so a span
  /// can grow across pages without releasing the handle.
  Timer? _selectionEdgeTimer;
  Offset? _selectionDragPoint;
  bool _selectionDragMovingStart = false;
  _ReaderLayout? _selectionDragLayout;
  bool _selectionPageTurning = false;
  Offset _selectionDragGrabOffset = Offset.zero;

  /// Last drag point actually processed (batch171): the same
  /// pointer move reaches _dragSelectionHandle twice — once via
  /// the handle's own raw Listener and once via the reading
  /// Listener's cross-page route — so an identical repeat is
  /// dropped instead of redoing anchor/magnifier work per move.
  Offset? _lastSelectionDragPoint;
  bool _lastSelectionDragStart = false;

  /// Selection read-aloud state: the span being spoken, its
  /// chunks (offsets in the selection text) and the chunk index
  /// currently painted as the stronger progress block.
  SelectionSpan? _selectionSpeechSpan;
  List<SelectionSpeechChunk> _selectionSpeechChunks = const [];
  final ValueNotifier<int?> _selectionSpeechChunkNotifier = ValueNotifier<int?>(
    null,
  );
  bool get _selectionSpeechActive => _selectionSpeechSpan != null;
  _SelectionGeometryCache? _selectionGeometry;

  /// Last non-empty selection boxes + the page/signature they belong
  /// to. While dragging, if a frame's geometry comes back empty
  /// (mid-repagination), the previous boxes stay painted until the
  /// new geometry is ready instead of flashing away (1.0.6 ①).
  List<Rect> _lastSelectionBoxes = const [];
  String? _lastSelectionBoxesKey;
  int? _pendingTapTarget;

  /// Controller driving the in-flight tap turn's page offset.
  /// Only a real drag (ScrollStart with drag details), menu,
  /// selection, chapter switch or re-pagination cancels it; a
  /// tap-down hold must not (1.0.8 sustained-tap fix).
  AnimationController? _turnAnimController;

  /// Pending tap-turn credits, FIFO with their request stamps
  /// (gesture clock). Credits expire: see [_pruneTurnQueue].
  final List<
    ({int direction, Duration stamp, int target, int epoch, int chapter})
  >
  _turnQueue = [];

  /// Mode epoch (DS 1.0.29): bumped on every turn-mode switch;
  /// queued credits and drain continuations from an older epoch
  /// are discarded wholesale.
  int _modeEpoch = 0;

  /// Frame-clock stamp of when the most recent turn started
  /// (its credit was popped). The freshness gate compares the
  /// newest request against this.
  bool _drainingTurns = false;

  /// Drain handoff (1.0.30): a submit that arrives while a
  /// drain loop is alive sets the wake flag instead of being
  /// turned away; the old loop's finally restarts the drain
  /// when the flag is set (or its epoch/generation went stale),
  /// so a credit can no longer strand until the next tap and
  /// then play out together with it.
  bool _drainWakeRequested = false;
  int _drainToken = 0;

  /// A queued page only starts while the finger is still in the
  /// sequence (1.0.8): at each settle, the newest turn request
  /// must have arrived no earlier than the start of the turn
  /// that just finished — i.e. the finger tapped again while
  /// that page was turning — otherwise the whole backlog is
  /// void. Rapid tapping used to bank seconds of credits that
  /// kept turning pages long after the finger stopped.
  ///
  /// This replaced a fixed 320ms recency window: that window
  /// only bounded a burst while tap-down holds stretched the
  /// old animateToPage turn past its nominal 220ms. With the
  /// AnimationController driver the turn is exactly 220ms, so a
  /// burst's last tap (just before a settle) was still "fresh"
  /// one settle later and the burst played out 3 pages. The
  /// start-stamp gate guarantees overshoot after the finger
  /// stops is at most the running animation plus one queued
  /// page, while sustained tapping at any interval shorter
  /// than the turn duration always lands a tap inside each
  /// turn window and keeps turning at animation pace.

  /// Hard cap on banked credits; the oldest is dropped first.
  static const _maxQueuedTurns = 8;
  // --- Chapter-boundary finger-follow drag (1.0.7) -------------------
  // The PageView holds only the current chapter, so at its edge the
  // framework clamping physics stops the page dead while the finger
  // keeps moving — the reported 阻隔感 (48dp of dead drag, then a
  // transition restarting from zero). Instead the overscroll distance
  // now drives the outgoing page and the prewarmed neighbour page
  // 1:1 under the finger, exactly like an in-chapter swipe; release
  // either commits (the chapter transition continues from the finger
  // displacement, never resets) or springs back.
  bool _boundaryDragging = false;
  int _boundaryDirection = 0;

  /// Total overscroll accumulated at the edge this drag (px). The
  /// base layer is translated by this amount; PageView pixels that
  /// move back into the chapter on reversal cancel against it, so
  /// the net page displacement always equals the finger's.
  double _boundaryOverscrollPx = 0;

  /// Net finger displacement past the chapter edge (px, >= 0 while
  /// the neighbour page is being revealed). Drives the incoming
  /// layer and the commit/revert decision; animated on release.
  final ValueNotifier<double> _boundaryDispPx = ValueNotifier<double>(0);
  _ReaderChapterSnapshot? _boundaryIncoming;

  /// Current edge page snapshot for a forward simulation
  /// boundary drag (1.0.24): the curling layer double-draws its
  /// page (flat front + mirrored back), which the live PageView
  /// cannot do, so the snapshot curls while the base is
  /// offstage — the same page the committing transition then
  /// keeps curling as its outgoing snapshot.
  _ReaderChapterSnapshot? _boundaryOutgoing;

  /// Incoming landing-page snapshot retained for the first frame of
  /// a boundary-committed chapter transition: the PageView pixels
  /// are corrected to the landing page only in post-frame (the
  /// pre-reveal jump is clamped by the outgoing extent), so the
  /// base would otherwise paint a wrong page in the revealed strip
  /// for one frame. This layer covers it until landing is confirmed.
  _ReaderChapterSnapshot? _transitionIncoming;
  AnimationController? _boundaryAnimController;
  bool _boundaryFinishing = false;

  /// A manual swipe is in flight (its ScrollEnd must clear the
  /// rapid-tap stamps; a tap-turn animation's must not).
  bool _manualSwipeActive = false;

  /// Raw-pointer tap fallback (1.0.6): the first tap after a swipe
  /// can be swallowed by the Scrollable's hold/ballistic handling
  /// (the page looks settled but the spring is still micro-settling),
  /// so the page GestureDetector never fires — 滑动后点中间没反应.
  /// The Listener layer therefore also recognises a tap and, one
  /// frame later, handles it if the page tap did not. Link taps and
  /// long presses are excluded via [_lastLinkTapFrame] / duration.
  int? _tapPointerId;
  Offset? _tapPointerDownPos;
  DateTime? _tapPointerDownTime;
  Duration? _tapPointerDownFrame;
  Duration? _tapPointerDownStamp;
  double? _tapDownPage;
  double _tapMaxDisplacement = 0;
  final Stopwatch _tapClock = Stopwatch()..start();
  int? _longPressPointerId;
  final ReaderTapDedup _tapDedup = ReaderTapDedup();

  /// 1.0.28 single-entry turn intent gate: absolute target +
  /// generation token (see page_turn_intent.dart).
  final PageTurnIntentGate _turnGate = PageTurnIntentGate();
  int _intentSeq = 0;

  /// Page index last observed via onPageChanged; applied only
  /// on settle (ScrollEnd / animation end), never mid-swipe.
  int? _observedGlobalPage;

  /// 无动画 swipe tracking (1.0.27 audit F5): State fields keyed
  /// by pointer, not build locals — a rebuild between down and
  /// up used to drop the whole swipe.
  final Map<int, ({Offset pos, Duration stamp})> _noneSwipeDown = {};
  Duration? _lastLinkTapFrame;

  /// The one pointer that owns reading gestures; extra fingers are
  /// ignored so a second touch cannot hijack a drag/tap mid-turn.
  int? _activePointerId;

  /// When the active pointer went down. 1.1.0 gesture fallback: a
  /// pointer whose up/cancel never reached the raw layer (system
  /// gesture, route hand-off, app switch) must not own gestures
  /// forever — a new press older than this window reclaims ownership.
  DateTime? _activePointerDownAt;
  final List<({Offset pos, Duration stamp})> _pointerSamples = [];

  late final AnimationController _chapterSlideController;
  _ReaderChapterSnapshot? _turnFromSnapshot;
  int _chapterSlideDirection = 1;

  /// Completes when the in-flight single-page turn animation settles
  /// (or is cancelled). The turn queue awaits it, so rapid taps are
  /// consumed strictly one page at a time (1.0.6 ⑤).
  Completer<void>? _turnSettled;
  bool get _turnAnimationActive => _turnSettled != null;

  /// Generation tokens (1.0.6): every chapter switch / programmatic
  /// page jump bumps its token; post-frame callbacks and async loads
  /// from an older generation must not move the reader.
  int _navGeneration = 0;
  int _pageJumpGeneration = 0;

  /// Latest chapter navigation requested while a switch was already
  /// in flight; executed right after it instead of being dropped.
  ({int index, _ChapterLanding landing, bool directJump})? _pendingChapterNav;

  /// Last layout seen in build; chapter switches pre-paginate the
  /// incoming chapter with it before revealing anything.
  _ReaderLayout? _lastLayout;

  /// Bars-shown system insets latched for the whole session so
  /// showing/hiding the system bars with the menu can never change
  /// the page geometry (1.0.11, see [readerStableInsets]).
  ({double top, double bottom})? _stableInsets;

  /// Neighbour chapter landing-page snapshots from prewarming, keyed
  /// by chapter index, for the boundary-drag reveal. Validated
  /// against the pagination signature at use.
  final Map<
    int,
    ({String signature, Object? rowId, _ReaderChapterSnapshot snapshot})
  >
  _neighbourSnapshots = {};

  String? _paginatedSignature;
  String? _lastPaginationSettingsKey;
  String? _lastPaginationSizeKey;
  Timer? _paginationSizeDebounce;
  bool _paginationSizeReady = false;
  String? _lastPaginationChapterKey;

  /// In-flight chunked pagination of the CURRENT chapter
  /// (1.0.16, very large chapters): signature + generation token.
  /// A newer signature (chapter/settings/size change) bumps the
  /// generation, so a stale job's result is dropped, never
  /// applied over the reader's current intent.
  String? _paginationJobSignature;

  /// Signature whose chunked pagination threw (1.1.0). The failure is
  /// remembered so build does not retry the same job every frame; a
  /// refresh/edit/evict clears it and allows a fresh attempt.
  String? _paginationFailureSignature;
  int _paginationJobGeneration = 0;
  bool _programmaticPageJump = false;
  int _progressGeneration = 0;
  int _settingsGeneration = 0;
  bool _disposed = false;

  /// Small LRU pagination cache: re-entering a chapter, rotating back, or
  /// toggling a typography setting back skips re-pagination, which is what
  /// made entering a huge single-chapter TXT feel stuck. Keyed by the
  /// pagination signature (book + chapter + size + layout settings).
  static final Map<String, List<ReaderPage>> _paginationCache = {};

  /// Entries read back from settings are checked against their chapter on
  /// first use. Entries computed in this session never enter this set.
  static final Set<String> _unverifiedPaginationSignatures = <String>{};

  /// 持久分页缓存本会话只解码一次（batch143）：返回重进
  /// 直接用静态缓存，不再整包 jsonDecode 挡首帧。
  static bool _persistedPaginationLoaded = false;
  PageController _pageController = PageController();

  // --- Vertical long scroll (1.0.21) -------------------------------------
  // 上下滚动 splices prev/current/next chapters into one PageView:
  // item extent is the content height plus one paragraph gap (no
  // header/footer placeholder between pages), neighbours are loaded
  // ahead so a drag or fling crosses the chapter boundary in the
  // same gesture, and crossing adopts the neighbour as the live
  // chapter (chrome/progress/anchor follow). Other turn modes keep
  // the single-chapter PageView and boundary-drag semantics.
  final List<_ScrollChapterEntry> _scrollEntries = [];
  final Set<int> _scrollNeighbourLoading = {};
  _FetchedChapter? _liveFetched;
  double? _pendingViewportFraction;

  /// Paragraph gap spliced between pages in vertical mode: exactly
  /// the trailing gap a body paragraph carries in pagination
  /// (batch284 made the in-page gap exact too, so scroll and
  /// paged modes now space paragraphs identically).
  double get _scrollPageGap => _settings.fontSize * _settings.paragraphSpacing;

  int get _scrollTotalPages =>
      _scrollEntries.fold(0, (sum, e) => sum + e.pages.length);

  _ScrollChapterEntry? _scrollEntryFor(int chapterIndex) {
    for (final entry in _scrollEntries) {
      if (entry.index == chapterIndex) return entry;
    }
    return null;
  }

  /// Global PageView index of a chapter-local page, or null when
  /// the chapter is not spliced into the scroll window.
  int? _scrollGlobalPage(int chapterIndex, int localPage) {
    var base = 0;
    for (final entry in _scrollEntries) {
      if (entry.index == chapterIndex) return base + localPage;
      base += entry.pages.length;
    }
    return null;
  }

  /// Chapter entry + local page for a global PageView index.
  (_ScrollChapterEntry, int)? _scrollLocate(int globalPage) {
    var base = 0;
    for (final entry in _scrollEntries) {
      if (globalPage < base + entry.pages.length) {
        return (entry, globalPage - base);
      }
      base += entry.pages.length;
    }
    return null;
  }

  bool get _scrollWindowActive =>
      _verticalTurn && _scrollEntryFor(_chapterIndex) != null;

  /// True while page pixels are moving (swipe, tap turn, chapter
  /// slide, boundary drag): edge blur bands suspend their
  /// BackdropFilters and paint gradient only (1.0.13). Driven by
  /// controller notifications + a settle timer, so every motion
  /// source is covered without per-frame rebuilds of the reader.
  final ValueNotifier<bool> _blurSuspended = ValueNotifier(false);

  /// Page-motion tick for chrome/layer AnimatedBuilders. They used
  /// to listen to the PageController directly, but swapping the
  /// controller for the vertical splice fraction (1.0.21) notifies
  /// during build (attach) and markNeedsBuild there throws; this
  /// tick is only ever bumped outside the build phase.
  final ValueNotifier<int> _pageMotionTick = ValueNotifier(0);
  Timer? _blurResumeTimer;
  int _pageMotionCount = 0;

  /// Blur returns one quiet window after the last page motion
  /// (1.0.14): the old 140ms exact timer was cancel+recreated on
  /// every 120Hz scroll tick (per-frame allocation) and re-armed
  /// the four backdrop passes between consecutive turns. Now a
  /// single standing timer snapshots the motion counter; if the
  /// counter moved during the window it re-arms once, so blur
  /// returns 200-400ms after the page truly settles and stays
  /// off across a natural reading rhythm's next turn.
  static const _blurResumeDelay = Duration(milliseconds: 200);

  /// Non-page-motion blur holds (1.0.16): while the reader's own
  /// route transition runs (enter, predictive-back swipe, pop)
  /// or a sheet/dialog/page above it is animating in/out
  /// (secondaryAnimation), the edge bands paint gradient only — four
  /// backdrop passes re-blurring under a full-screen transition
  /// were pure heat. Release goes through the same quiet-window
  /// resume as page motion, so blur fades back (1.0.15) instead
  /// of hard-cutting the frame the transition lands.
  bool _routeAnimating = false;
  bool get _blurHeld => _routeAnimating;

  void _syncBlurHold() {
    if (_disposed) return;
    if (_blurHeld) {
      _blurResumeTimer?.cancel();
      _blurResumeTimer = null;
      if (!_blurSuspended.value) _blurSuspended.value = true;
    } else if (_blurSuspended.value && _blurResumeTimer == null) {
      // Last hold released: resume after the usual quiet window.
      _pageMotionCount++;
      _armBlurResume();
    }
  }

  void _notePageMotion() {
    _pageMotionCount++;
    if (WidgetsBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      // Controller attach during build notifies synchronously;
      // defer the notifier writes to post-frame.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_disposed) return;
        _pageMotionTick.value++;
        if (!_blurSuspended.value) _blurSuspended.value = true;
      });
    } else {
      _pageMotionTick.value++;
      if (!_blurSuspended.value) _blurSuspended.value = true;
    }
    if (_blurHeld || _blurResumeTimer != null) return;
    _armBlurResume();
  }

  void _armBlurResume() {
    final snapshot = _pageMotionCount;
    _blurResumeTimer = Timer(_blurResumeDelay, () {
      _blurResumeTimer = null;
      if (_disposed) return;
      if (_blurHeld) return; // release re-arms via _syncBlurHold
      if (_pageMotionCount != snapshot) {
        _armBlurResume();
        return;
      }
      _blurSuspended.value = false;
    });
  }

  // --- Route-transition blur hold (1.0.16) -------------------------
  Animation<double>? _routeAnimation;
  Animation<double>? _routeSecondaryAnimation;

  static bool _animationRunning(Animation<double>? animation) {
    if (animation == null) return false;
    final status = animation.status;
    if (status == AnimationStatus.forward ||
        status == AnimationStatus.reverse) {
      return true;
    }
    // Predictive-back drives the route animation's VALUE with the
    // finger; mid-gesture the value sits strictly between the
    // rest positions even when the status has not flipped yet.
    final value = animation.value;
    return value > 0 && value < 1;
  }

  void _onRouteAnimationChanged() {
    if (_disposed) return;
    final running =
        _animationRunning(_routeAnimation) ||
        _animationRunning(_routeSecondaryAnimation);
    if (running == _routeAnimating) return;
    _routeAnimating = running;
    _syncBlurHold();
  }

  void _detachRouteAnimations() {
    _routeAnimation?.removeListener(_onRouteAnimationChanged);
    _routeAnimation?.removeStatusListener(_onRouteAnimationStatus);
    _routeSecondaryAnimation?.removeListener(_onRouteAnimationChanged);
    _routeSecondaryAnimation?.removeStatusListener(_onRouteAnimationStatus);
    _routeAnimation = null;
    _routeSecondaryAnimation = null;
  }

  void _onRouteAnimationStatus(AnimationStatus _) => _onRouteAnimationChanged();

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    final animation = route?.animation;
    final secondary = route?.secondaryAnimation;
    if (identical(animation, _routeAnimation) &&
        identical(secondary, _routeSecondaryAnimation)) {
      return;
    }
    _detachRouteAnimations();
    _routeAnimation = animation;
    _routeSecondaryAnimation = secondary;
    animation?.addListener(_onRouteAnimationChanged);
    animation?.addStatusListener(_onRouteAnimationStatus);
    secondary?.addListener(_onRouteAnimationChanged);
    secondary?.addStatusListener(_onRouteAnimationStatus);
    // Entry transition is already running on first attach.
    _onRouteAnimationChanged();
  }

  // --- Instant day/night palette pin ---------------------------------
  Brightness _appearanceBrightness() => switch (MoliAppearance.mode.value) {
    MoliAppearanceMode.light => Brightness.light,
    MoliAppearanceMode.dark => Brightness.dark,
    MoliAppearanceMode.system =>
      WidgetsBinding.instance.platformDispatcher.platformBrightness,
  };

  /// Pins the endpoint palette for the current appearance choice so
  /// the next build paints it immediately, ahead of the app-wide
  /// AnimatedTheme cross-fade.
  void _pinPaletteForAppearance() {
    final brightness = _appearanceBrightness();
    _palettePin = readerPaletteFor(
      settings: _settings,
      brightness: brightness,
      semantic: brightness == Brightness.dark
          ? MoliSemanticColors.dark
          : MoliSemanticColors.light,
    );
  }

  void _onAppearanceChanged() {
    if (_disposed) return;
    _pinPaletteForAppearance();
  }

  @override
  void didChangePlatformBrightness() {
    if (MoliAppearance.mode.value == MoliAppearanceMode.system) {
      _pinPaletteForAppearance();
    }
  }

  // Boundary overscroll/recoil moves pixels via _boundaryDispPx, not
  // the page controllers, so it needs its own motion hook (WB 1.0.13).
  void _noteBoundaryMotion() {
    if (_boundaryDispPx.value != 0) _notePageMotion();
  }

  /// Built page widgets by page index (1.0.14): every settle,
  /// menu toggle and info-clock minute setStates the whole
  /// reader, and the PageView then rebuilt each cached page's
  /// full fragment/TextSpan tree — a hitch exactly at landing
  /// that read as a dropped frame, plus steady heat. Returning
  /// the identical widget lets the element tree skip the page
  /// subtree entirely. Validity is a token of everything a page
  /// paints from (identity for replaced-on-change state, values
  /// for layout/palette which are rebuilt per build); any change
  /// clears the cache. Assets mutate in place but only alongside
  /// a blocks/pages replacement, which the token covers.
  final Map<int, Widget> _pageWidgetCache = {};
  Object? _pageWidgetCacheToken;

  Timer? _persistTimer;
  Timer? _settingsSaveTimer;
  bool _settingsDirty = false;
  bool _progressDirty = false;
  bool _savingTableImage = false;

  /// One-time discovery hint for the otherwise hidden table long-press.
  /// The repository setting is deliberately app-wide (not per book): a
  /// reader only needs to be told once that tables have actions.
  static const _tableHintSeenKey = 'reader_table_long_press_hint_seen_v1';
  bool _tableHintSeen = true;
  bool _tableHintScheduled = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _chapterSlideController = AnimationController(
      vsync: this,
      duration: _chapterTurnDuration,
    );
    MoliAppearance.mode.addListener(_onAppearanceChanged);
    TtsReadingController.instance.addListener(_onSelectionSpeechChanged);
    _pageController.addListener(_notePageMotion);
    _chapterSlideController.addListener(_notePageMotion);
    _boundaryDispPx.addListener(_noteBoundaryMotion);
    _readerChannel.setMethodCallHandler(_onReaderChannelCall);
    _syncInfoClock(refreshNow: true);
    if (widget.book.format == 'extension') {
      _tocStore.tocUpdates.addListener(_onTocUpdated);
    }
    // batch142: settings/metas/chapter fetch + pagination wait
    // for the entrance; the loading page paints first and the
    // transition composites it without competing rebuilds.
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await waitForRouteTransition(context);
      if (mounted && !_disposed) unawaited(_bootstrap());
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden) {
      // 1.1.0 gesture fallback: the system may swallow the pointer
      // up when the shade / switcher / another app takes over.
      // Forget the pointer so taps work again on return.
      _resetPointerTracking();
      _flushProgress();
      _flushSettings();
      _bankStatsTime(stop: true);
      unawaited(_flushStats());
      if (state != AppLifecycleState.inactive) {
        // Background (1.0.16): cancel the periodic timers outright
        // instead of waking the process every 30s / minute /
        // auto-turn interval to no-op. `inactive` is transient
        // (shade, switcher peek) and keeps them, as before.
        _backgrounded = true;
        _autoTurnTimer?.cancel();
        _autoTurnTimer = null;
        _autoTurnTimerKey = null;
        _statsTimer?.cancel();
        _statsTimer = null;
        _infoClockTimer?.cancel();
        _infoClockTimer = null;
        _brightnessThrottleTimer?.cancel();
        _brightnessThrottleTimer = null;
        _brightnessPendingPush = null;
      }
    } else if (state == AppLifecycleState.resumed) {
      // batch211: only inactive (shade / switcher peek) — the
      // page never left, so re-pushing system bars, brightness
      // and the info clock only flashes. Just resume counting.
      if (!_backgrounded) {
        if (_statsActive && _statsSince == null) {
          _statsSince = DateTime.now();
        }
        _armStatsTimer();
        return;
      }
      _backgrounded = false;
      if (_statsActive && _statsSince == null) {
        _statsSince = DateTime.now();
      }
      _armStatsTimer();
      // The system may have restored its bars while we were away.
      _applySystemBars();
      // Re-push session state once (the activity may have been
      // recreated); keep/volume/brightness dedupe is bypassed
      // only here, never per slider tick.
      _applySessionSideEffects(forceChannel: true, restartSleep: false);
      // Info clock re-arms only when the visible templates use
      // {时间}/{电量} (_syncInfoClock checks), auto-turn only
      // when it is switched on — nothing arms in the background
      // configuration the user did not ask for.
      _syncInfoClock(refreshNow: true);
      // No catch-up flips after backgrounding: auto-turn restarts a
      // full interval from the return, never burst-turns missed pages.
      if (_autoTurnOn) _restartAutoTurn(force: true);
    }
  }

  Future<void> _bootstrap() async {
    try {
      // 1.0.19 enter-jank: independent reads run in parallel;
      // bookmarks/highlights/touch no longer block the first
      // content frame (deferred to after it, below).
      final settingsFuture = widget.repository.getSetting('reader_settings');
      final bubbleFuture = loadBubbleRuleConfig(widget.repository);
      unawaited(
        loadPlayerSettings(widget.repository).catchError((_) {
          return playerSettingsCache.value;
        }),
      );
      final menuPrefsFuture = widget.repository.getSetting(readerMenuPrefsKey);
      final tableHintSeenFuture = widget.repository.getSetting(
        _tableHintSeenKey,
      );
      final metasFuture = widget.repository.getChapterMetas(widget.book.id);
      // A chapter list read can fail before the settings reads
      // finish; attach a listener now so the failure is handled by the
      // await below instead of surfacing as an unhandled async error.
      metasFuture.ignore();
      final progressFuture = widget.repository.getProgress(widget.book.id);
      final cacheFuture = _loadPersistedPaginationCache();
      _settings = ReaderSettings.decode(await settingsFuture);
      await bubbleFuture;
      final rawMenuPrefs = await menuPrefsFuture;
      _tableHintSeen = await tableHintSeenFuture == '1';
      _menuPrefs = ReaderMenuPrefs.decode(rawMenuPrefs);
      final firstMenuPrefs = rawMenuPrefs == null || rawMenuPrefs.isEmpty;
      final migrateLegacyKeepOn = ReaderMenuPrefs.needsKeepScreenOnDefault(
        rawMenuPrefs,
      );
      _settings = applyReaderMenuDefaults(
        _settings,
        firstMenuPrefs: firstMenuPrefs,
      );
      if (migrateLegacyKeepOn) {
        _settings = _settings.copyWith(keepScreenOn: true);
      }
      _lastSettingsCache = _settings;
      // batch210: pre-resolve + pre-decode the imported
      // background image in parallel with the chapter load
      // below, and repaint now so the loading frames already
      // sit on the image's tone instead of flashing the plain
      // palette first. The wait is capped further down.
      final backgroundPreload = mounted
          ? preloadReaderBackground(
              context,
              settings: _settings,
              dark: Theme.of(context).brightness == Brightness.dark,
            )
          : Future<void>.value();
      if (mounted) setState(() {});
      if (firstMenuPrefs || migrateLegacyKeepOn) {
        // Persist the migration marker + new defaults so the user's
        // later switch choices are respected from here on.
        unawaited(
          widget.repository.setSetting(readerMenuPrefsKey, _menuPrefs.encode()),
        );
        _settingsDirty = true;
      }
      // Settings are loaded: the info templates may now need the
      // minute clock / battery, and imported custom fonts from a
      // previous session must register again before their metrics
      // can be trusted (1.0.10 wiring).
      _syncInfoClock(refreshNow: true);
      unawaited(_registerCustomFontsAfterSettingsLoad());
      _fontFamilies = Map.of(_fontFamiliesByBook[widget.book.id] ?? const {});
      if (!mounted) return;
      _metas = await metasFuture;
      if (!mounted) return;
      if (_metas.isEmpty) {
        throw const FormatException('这本书没有可阅读的章节。');
      }
      final progress = await progressFuture;
      _chapterIndex = (progress?.chapterIndex ?? 0).clamp(0, _metas.length - 1);
      _anchorBlock = progress?.blockIndex ?? 0;
      _anchorOffset = progress?.charOffset ?? 0;
      if (widget.initialChapter != null) {
        _chapterIndex = widget.initialChapter!.clamp(0, _metas.length - 1);
        _anchorBlock = widget.initialBlock ?? 0;
        _anchorOffset = widget.initialOffset ?? 0;
      }
      _finished = progress?.finished ?? false;
      // A book already finished before this session must not be
      // counted again in the statistics (1.0.9).
      _finishedCounted = _finished;
      // Restoring saved progress (or an explicit initial target) is
      // the one landing an anchor may decide (1.0.6 ⑩).
      _pendingLanding = _ChapterLanding.anchor(_anchorBlock, _anchorOffset);
      final fetched = await _fetchChapterData(_chapterIndex);
      if (!mounted) return;
      _applyFetchedChapter(fetched);
      if (_fixedLayout) {
        // Fixed-layout pages are contain-scaled whole-page (1.0.21);
        // say so once instead of silently approximating the layout.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _toast('本书为固定版式，已按整页缩放适配阅读');
        });
      }
      await cacheFuture;
      if (!mounted) return;
      // batch210: first content frame waits for the background
      // decode only up to a cap — past it the tone placeholder
      // covers the remainder and reading never stalls on it.
      await backgroundPreload.timeout(
        const Duration(milliseconds: 450),
        onTimeout: () {},
      );
      if (!mounted) return;
      // Deferred past the first content frame (1.0.19): none of
      // these decide what the first page looks like.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _disposed) return;
        unawaited(() async {
          _bookmarks = await widget.repository.listBookmarks(widget.book.id);
          await _loadChapterHighlights();
          await widget.repository.touchBook(widget.book.id);
          if (mounted && !_disposed) setState(() {});
        }());
      });
    } catch (error) {
      // batch163: show the real error verbatim — the generic
      // "文件可能已移动或损坏" hid the actual cause and made
      // every failure look the same.
      _error = '真实错误：$error';
    }
    if (!mounted) return;
    setState(() {
      _loading = false;
    });
    if (_error == null) {
      // After the first frame with the saved page: channel pushes and
      // timers start once the reader is actually on screen.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _disposed) return;
        _applySessionSideEffects();
        _flushSettings();
        _startStats();
        // 1.0.19: the system-bar mode switch (inset change) and
        // adjacent-page prebuild wait for the enter transition
        // to finish instead of stealing its frames.
        void afterTransition() {
          if (!mounted || _disposed) return;
          _applySystemBars();
          _adjacentWarmTimer?.cancel();
          _adjacentWarmTimer = Timer(const Duration(milliseconds: 60), () {
            if (mounted && !_disposed && !_adjacentWarm) {
              setState(() => _adjacentWarm = true);
            }
          });
        }

        final animation = ModalRoute.of(context)?.animation;
        if (animation == null ||
            animation.status == AnimationStatus.completed) {
          afterTransition();
        } else {
          late void Function(AnimationStatus) listener;
          listener = (status) {
            if (status == AnimationStatus.completed ||
                status == AnimationStatus.dismissed) {
              animation.removeStatusListener(listener);
              afterTransition();
            }
          };
          animation.addStatusListener(listener);
        }
      });
    }
  }

  // ---------------------------------------------------------------------------
  // Reader-session settings: brightness / keep-on / volume keys /
  // auto-turn / sleep timer (1.0.9)
  // ---------------------------------------------------------------------------

  Timer? _sessionPersistTimer;

  /// Applies only the session fields of [source] onto the live
  /// settings (typography in [source] may be a sheet draft ahead of
  /// re-pagination and must not be reverted), then pushes side
  /// effects and persists through the reader_settings JSON.
  void _applySessionSettings(ReaderSettings source, {bool persist = true}) {
    final next = _settings.copyWith(
      brightnessMode: source.brightnessMode,
      brightnessValue: source.brightnessValue,
      keepScreenOn: source.keepScreenOn,
      volumeKeyTurn: source.volumeKeyTurn,
      autoTurnSeconds: source.autoTurnSeconds,
      sleepTimerMinutes: source.sleepTimerMinutes,
    );
    if (next.autoTurnSeconds > 0 &&
        next.autoTurnSeconds != _menuPrefs.lastAutoTurnSeconds) {
      _menuPrefs = _menuPrefs.copyWith(
        lastAutoTurnSeconds: next.autoTurnSeconds,
      );
      unawaited(
        widget.repository.setSetting(readerMenuPrefsKey, _menuPrefs.encode()),
      );
    }
    if (next == _settings) {
      // Sleep-fired state may have cleared around an unchanged
      // interval; keyed restarts re-arm only when something changed.
      _restartAutoTurn();
      _restartKeepOnTimer();
      if (persist) _persistSessionSettings();
      return;
    }
    final sleepChanged = next.sleepTimerMinutes != _settings.sleepTimerMinutes;
    setState(() {
      _settings = next;
      _lastSettingsCache = next;
      if (sleepChanged) {
        _sleepFired = false;
        _sleepDimAlpha = 0;
      }
    });
    _applySessionSideEffects(restartSleep: sleepChanged);
    if (persist) {
      _persistSessionSettings();
    } else {
      // Slider drags update state/channel instantly and persist once
      // the finger settles.
      _sessionPersistTimer?.cancel();
      _sessionPersistTimer = Timer(
        const Duration(milliseconds: 240),
        _persistSessionSettings,
      );
    }
  }

  void _persistSessionSettings() {
    _settingsDirty = true;
    _settingsGeneration++;
    _settingsSaveTimer?.cancel();
    _settingsSaveTimer = Timer(
      const Duration(milliseconds: 240),
      _flushSettings,
    );
  }

  bool get _autoTurnOn => _settings.autoTurnSeconds > 0 && !_sleepFired;

  /// Updates menu prefs, persists them and applies their side
  /// effects (system bars / keep-on timer) immediately.
  void _updateMenuPrefs(ReaderMenuPrefs prefs, {bool forceKeepTimer = false}) {
    if (prefs == _menuPrefs && !forceKeepTimer) return;
    setState(() => _menuPrefs = prefs);
    unawaited(widget.repository.setSetting(readerMenuPrefsKey, prefs.encode()));
    _applySystemBars();
    _restartKeepOnTimer(force: forceKeepTimer);
  }

  /// Shows/hides the system bars per menu state + prefs, framework
  /// SystemChrome only. Loading/error always show both bars.
  void _applySystemBars() {
    if (_disposed) return;
    final showBoth = _loading || _error != null;
    final target = readerSystemUiMode(
      chromeVisible: showBoth || _chromeVisible || _selectionActive,
      prefs: _menuPrefs,
    );
    unawaited(
      SystemChrome.setEnabledSystemUIMode(
        target.mode,
        overlays: target.overlays,
      ),
    );
  }

  /// Single entry for menu visibility so the menu mode (auto-turn
  /// panel vs main menu) and the system bars always follow.
  void _setChromeVisible(bool visible) {
    if (_chromeVisible == visible) {
      _applySystemBars();
      return;
    }
    if (visible && _verticalTurn && _pageController.hasClients) {
      // Opening the menu stops scroll inertia (1.0.30): the
      // physics swap alone left an in-flight ballistic gliding
      // under the menu, adopted on ScrollEnd like an automatic
      // multi-page turn. goIdle at the current fractional
      // offset — scroll rests fractional by design, no snap.
      final position = _pageController.position;
      // ignore: deprecated_member_use
      position.jumpToWithoutSettling(position.pixels);
    }
    setState(() {
      _chromeVisible = visible;
    });
    _applySystemBars();
  }

  /// Timed keep-screen-on (1.0.10): with a minute cap set, the switch
  /// turns itself off when the cap elapses. Restarting is keyed so
  /// unrelated session pushes (brightness drags) never reset it.
  void _restartKeepOnTimer({bool force = false}) {
    final key = '${_settings.keepScreenOn}|${_menuPrefs.keepScreenOnMinutes}';
    if (!force && key == _keepOnTimerKey) return;
    _keepOnTimerKey = key;
    _keepOnTimer?.cancel();
    _keepOnTimer = null;
    final minutes = _menuPrefs.keepScreenOnMinutes;
    if (!_settings.keepScreenOn || minutes <= 0) return;
    _keepOnTimer = Timer(Duration(minutes: minutes), () {
      _keepOnTimerKey = null;
      if (!mounted || !_settings.keepScreenOn) return;
      _applySessionSettings(_settings.copyWith(keepScreenOn: false));
      _toast('常亮定时已到，屏幕常亮已关闭');
    });
  }

  /// Pushes session state to the native channel and (re)arms the
  /// auto-turn / sleep timers. Safe before the native side exists:
  /// every call degrades quietly.
  void _applySessionSideEffects({
    bool restartSleep = true,
    bool forceChannel = false,
  }) {
    // Keep-screen-on / volume-key pushes only on change (1.0.16):
    // brightness drags and unrelated session pushes used to
    // re-send both switches to the native side on every tick.
    if (forceChannel || _lastKeepOnSent != _settings.keepScreenOn) {
      _lastKeepOnSent = _settings.keepScreenOn;
      unawaited(
        _invokeReaderChannel('setKeepScreenOn', {
          'enabled': _settings.keepScreenOn,
        }),
      );
    }
    if (forceChannel || _lastVolumeSent != _settings.volumeKeyTurn) {
      _lastVolumeSent = _settings.volumeKeyTurn;
      unawaited(
        _invokeReaderChannel('setVolumeKeyTurn', {
          'enabled': _settings.volumeKeyTurn,
        }),
      );
    }
    _pushBrightness(force: forceChannel);
    _restartAutoTurn();
    _restartKeepOnTimer();
    if (restartSleep) _restartSleepTimer();
  }

  Future<bool> _invokeReaderChannel(
    String method,
    Map<String, Object?> arguments, {
    bool bounded = false,
  }) async {
    try {
      final call = _readerChannel.invokeMethod<void>(method, arguments);
      // Bounded wait only where the result decides a fallback
      // (manual-brightness probe): a native side that never replies
      // must degrade to the overlay, not hang. Fire-and-forget calls
      // stay unbounded so dispose never leaves timers behind.
      await (bounded ? call.timeout(const Duration(milliseconds: 250)) : call);
      return true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    } on TimeoutException {
      return false;
    } catch (_) {
      return false;
    }
  }

  void _pushBrightness({bool force = false, double? manualValue}) {
    final manual =
        manualValue != null ||
        _settings.brightnessMode == ReaderBrightnessMode.manual;
    final value = manual ? (manualValue ?? _settings.brightnessValue) : -1.0;
    // Dedupe (1.0.16): the same value is never re-sent; the
    // manual probe still runs until availability is known, so
    // the overlay fallback decision is never skipped.
    if (!force &&
        _lastBrightnessSent == value &&
        (!manual || _brightnessChannelAvailable != null)) {
      return;
    }
    _lastBrightnessSent = value;
    unawaited(() async {
      final ok = await _invokeReaderChannel('setBrightness', {
        'value': value,
      }, bounded: manual);
      if (!mounted) return;
      // Only manual mode needs to know: system mode never overlays.
      // A failed probe switches manual brightness to the overlay
      // fallback; a later success (native side landed) switches back.
      if (_brightnessChannelAvailable != ok) {
        setState(() => _brightnessChannelAvailable = ok);
      }
    }());
  }

  /// Brightness slider drag (1.0.16): only the slider row
  /// rebuilds (via [_brightnessDragValue]) and the native push
  /// is throttled to one per 24ms with a trailing send, instead
  /// of a whole-reader setState + three channel pushes per tick.
  /// The first tick still flips 跟随系统→手动 through the normal
  /// session path (icon/overlay/persist semantics unchanged);
  /// settings land once on release in [_onBrightnessDragEnd].
  void _onBrightnessDrag(double value) {
    _brightnessDragValue.value = value;
    if (_settings.brightnessMode != ReaderBrightnessMode.manual) {
      _applySessionSettings(
        _settings.copyWith(
          brightnessMode: ReaderBrightnessMode.manual,
          brightnessValue: value,
        ),
        persist: false,
      );
      _armBrightnessThrottle();
      return;
    }
    if (_brightnessThrottleTimer != null) {
      _brightnessPendingPush = value;
      return;
    }
    _pushBrightness(manualValue: value);
    _armBrightnessThrottle();
  }

  void _armBrightnessThrottle() {
    _brightnessThrottleTimer?.cancel();
    _brightnessThrottleTimer = Timer(const Duration(milliseconds: 24), () {
      _brightnessThrottleTimer = null;
      final pending = _brightnessPendingPush;
      _brightnessPendingPush = null;
      if (_disposed || _backgrounded || pending == null) return;
      _pushBrightness(manualValue: pending);
      _armBrightnessThrottle();
    });
  }

  void _onBrightnessDragEnd(double value) {
    _brightnessThrottleTimer?.cancel();
    _brightnessThrottleTimer = null;
    _brightnessPendingPush = null;
    // Land the final value in settings exactly as before
    // (persist on release), then hand the slider back to the
    // settings value.
    _applySessionSettings(
      _settings.copyWith(
        brightnessMode: ReaderBrightnessMode.manual,
        brightnessValue: value,
      ),
      persist: false,
    );
    _persistSessionSettings();
    _brightnessDragValue.value = null;
  }

  // ---------------------------------------------------------------------------
  // Header/footer info clock + battery (1.0.10)
  // ---------------------------------------------------------------------------

  List<String> get _visibleInfoTemplates => [
    if (_settings.showHeader) ...[
      _settings.headerLeft,
      _settings.headerCenter,
      _settings.headerRight,
    ],
    if (_settings.showFooter) ...[
      _settings.footerLeft,
      _settings.footerCenter,
      _settings.footerRight,
    ],
  ];

  bool get _infoNeedsBattery =>
      _visibleInfoTemplates.any((t) => t.contains('{电量'));
  bool get _infoNeedsClock =>
      _infoNeedsBattery || _visibleInfoTemplates.any((t) => t.contains('{时间}'));

  /// Starts/stops the minute-boundary refresh to match the current
  /// templates: no timer at all when neither {时间} nor {电量图标}
  /// is shown, so a plain page never rebuilds once a minute.
  void _syncInfoClock({bool refreshNow = false}) {
    if (_backgrounded) {
      _infoClockTimer?.cancel();
      _infoClockTimer = null;
      return;
    }
    if (!_infoNeedsClock) {
      _infoClockTimer?.cancel();
      _infoClockTimer = null;
      return;
    }
    if (refreshNow) unawaited(_refreshInfoClock());
    _scheduleInfoClock();
  }

  void _scheduleInfoClock() {
    _infoClockTimer?.cancel();
    _infoClockTimer = null;
    if (_disposed || _backgrounded || !_infoNeedsClock) return;
    final now = DateTime.now();
    // Fire just past the next minute boundary so {时间} never lags
    // a minute behind the status bar.
    final delay = Duration(
      milliseconds: (60 - now.second) * 1000 - now.millisecond + 50,
    );
    _infoClockTimer = Timer(delay, () {
      unawaited(_refreshInfoClock());
      _scheduleInfoClock();
    });
  }

  Future<void> _refreshInfoClock() async {
    int? battery;
    if (_infoNeedsBattery) {
      try {
        battery = await _readerChannel.invokeMethod<int>('batteryPercent');
      } catch (_) {
        // Missing native side / platform error: unknown level, the
        // battery segment renders nothing (never a fake percent).
        battery = null;
      }
      if (battery != null && (battery < 0 || battery > 100)) {
        battery = null;
      }
    }
    if (!mounted || _disposed || _backgrounded) return;
    final now = DateTime.now();
    final previous = _infoClock.value;
    final minuteChanged =
        now.hour != previous.now.hour || now.minute != previous.now.minute;
    if (!minuteChanged && battery == previous.battery) return;
    // Notifier only (1.0.16): header/footer chrome rebuilds,
    // the page subtree does not.
    _infoClock.value = (now: now, battery: battery);
  }

  /// Registers imported custom fonts once settings are loaded
  /// (1.0.10): files copied in a previous session register again,
  /// then [_fontVersion] bumps and the pagination signature clears
  /// so the chapter re-measures with the real glyph metrics while
  /// keeping the reading anchor. Missing files simply stay missing
  /// (the panel marks them); the fallback face keeps reading.
  void _applyRegisteredFontMetrics() {
    if (!mounted || _disposed) return;
    setState(() {
      _fontVersion++;
      _paginatedSignature = null;
      _neighbourSnapshots.clear();
    });
  }

  Future<void> _registerCustomFontsAfterSettingsLoad() async {
    final settings = _settings;
    if (settings.customFonts.isEmpty) return;
    var initialLoadFinished = false;
    var lateRefreshApplied = false;
    void onLateRegistered(String _) {
      // Timely completion is handled once by the awaiting branch below.
      if (!initialLoadFinished || lateRefreshApplied) return;
      lateRefreshApplied = true;
      _applyRegisteredFontMetrics();
    }

    _fontsPending++;
    try {
      await registerAllCustomFonts(
        settings,
        onRegistered: onLateRegistered,
      ).timeout(const Duration(milliseconds: 800), onTimeout: () => <String>[]);
    } finally {
      _fontsPending--;
    }
    initialLoadFinished = true;
    if (!lateRefreshApplied) _applyRegisteredFontMetrics();
  }

  /// Native -> Dart volume-key events. Returns whether the key was
  /// consumed; unconsumed keys fall through to volume adjustment.
  Future<bool> _onReaderChannelCall(MethodCall call) async {
    if (call.method != 'volumeKey') return false;
    if (!mounted || !_settings.volumeKeyTurn || _loading) return false;
    // Menu, selection, any sheet/dialog or a pushed page (search,
    // image viewer, highlights) up: volume keys must not turn pages.
    // Returning false lets native adjust the volume instead.
    if (_turnGesturesBlocked) return false;
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return false;
    final args = call.arguments;
    final direction = switch (args) {
      'next' => 1,
      'prev' => -1,
      Map() => switch (args['direction']) {
        'next' => 1,
        'prev' => -1,
        _ => 0,
      },
      _ => 0,
    };
    if (direction == 0) return false;
    _restartAutoTurn(force: true);
    _submitTurnIntent(direction, haptic: false, source: 'volume');
    return true;
  }

  /// (Re)arms auto-turn. Keyed by interval so unrelated session
  /// pushes (brightness drags) never reset the countdown; changing
  /// the interval starts a full new interval on the current page —
  /// tuning never jumps a page immediately. Manual touches force a
  /// restart (pause), see _onReadingPointerDown.
  void _restartAutoTurn({bool force = false}) {
    if (_backgrounded) {
      _autoTurnTimer?.cancel();
      _autoTurnTimer = null;
      _autoTurnTimerKey = null;
      return;
    }
    final key = '${_settings.autoTurnSeconds}|$_sleepFired';
    if (!force && key == _autoTurnTimerKey && _autoTurnTimer != null) return;
    _autoTurnTimerKey = key;
    _autoTurnTimer?.cancel();
    _autoTurnTimer = null;
    final seconds = _settings.autoTurnSeconds;
    if (seconds <= 0 || _sleepFired) return;
    _autoTurnTimer = Timer.periodic(Duration(seconds: seconds), (_) {
      if (!mounted || _loading || _sleepFired) return;
      // Menu open or selecting text pauses auto-turn; the next tick
      // after closing resumes it. A touch resets the countdown via
      // _onReadingPointerDown, so reading by hand never fights it.
      if (_turnGesturesBlocked || _switchingChapter || _boundaryDragging) {
        return;
      }
      if (_atBookEnd) return;
      _submitTurnIntent(1, haptic: false, source: 'auto');
    });
  }

  void _restartSleepTimer() {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    final minutes = _settings.sleepTimerMinutes;
    if (minutes <= 0 || _sleepFired) return;
    _sleepTimer = Timer(Duration(minutes: minutes), () {
      if (!mounted) return;
      _sleepFired = true;
      _autoTurnTimer?.cancel();
      _autoTurnTimer = null;
      setState(() => _sleepDimAlpha = 0.55);
      _toast('睡眠定时已到，自动翻页已停止');
    });
  }

  // ---------------------------------------------------------------------------
  // Reading statistics, write side (1.0.9)
  // ---------------------------------------------------------------------------

  void _startStats() {
    if (_statsActive) return;
    _statsActive = true;
    _statsSince = _backgrounded ? null : DateTime.now();
    _armStatsTimer();
  }

  /// (Re)arms the 30s statistics flush; a no-op while
  /// backgrounded or already armed (1.0.16 lifecycle split).
  void _armStatsTimer() {
    if (!_statsActive || _backgrounded || _statsTimer != null) return;
    _statsTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      _bankStatsTime();
      unawaited(_flushStats());
    });
  }

  void _bankStatsTime({bool stop = false}) {
    final since = _statsSince;
    if (since == null) return;
    final now = DateTime.now();
    if (now.isAfter(since)) {
      _statsSegments.add((start: since, end: now));
    }
    // Paused/disposed time must not count: stop clears the start
    // stamp until the next resume.
    _statsSince = stop ? null : now;
  }

  Future<void> _flushStats() async {
    if (_statsSegments.isEmpty) return;
    final segments = List.of(_statsSegments);
    _statsSegments.clear();
    // Cut every segment at midnight (1.0.16): seconds before
    // 00:00 book to the old day, seconds after to the new day,
    // all in the same single drift transaction as the total.
    // The 30s flush interval is unchanged.
    final allocation = statsFlushAllocation(segments, _statsRemainderMicros);
    _statsRemainderMicros = allocation.remainderMicros;
    final total = allocation.secondsByDay.values.fold(0, (a, b) => a + b);
    if (total <= 0) return;
    final repo = widget.repository;
    try {
      await repo.incrementSettings({
        ...allocation.secondsByDay,
        statsTotalSecondsKey: total,
        '${statsBookSecondsPrefix}${widget.book.id}': total,
      });
    } catch (_) {
      // Statistics must never break reading; the seconds are dropped
      // rather than retried forever.
    }
  }

  /// Counts this book as finished exactly once: session flag first,
  /// then a per-book persisted guard so re-reading the last page in a
  /// later session does not inflate the count.
  void _maybeCountFinished() {
    if (!_finished || _finishedCounted) return;
    _finishedCounted = true;
    final repo = widget.repository;
    final bookId = widget.book.id;
    unawaited(() async {
      try {
        // Guard + count in one transaction (1.0.16).
        await repo.claimOnceCounter(
          guardKey: 'stats_finished_book_$bookId',
          countKey: statsFinishedBooksKey,
        );
      } catch (_) {
        // Best-effort, like the rest of statistics.
      }
    }());
  }

  Future<LoadedChapterContent> _chapterContent(int index) {
    final cached = _chapterContentCache[index];
    if (cached != null) return cached;
    late final Future<LoadedChapterContent> future;
    future = () async {
      final row = await _chapterRowFor(index);
      if (row == null) throw StateError('找不到第 ${index + 1} 章');
      final loaded = await _loadChapterFor(row);
      // 1.1.0: the entry may have been evicted while this load was in
      // flight (edit/refresh) — then this is the stale answer and must
      // neither register itself nor its byte accounting.
      if (identical(_chapterContentCache[index], future)) {
        _chapterContentValues[index] = loaded;
        _chapterContentBytes[index] = estimateChapterBytes(
          loaded.blocks,
          loaded.assets,
        );
      }
      return loaded;
    }();
    _chapterContentCache[index] = future;
    // A failed load must not poison the cache (1.0.5): every later
    // attempt used to rethrow the same cached failure forever.
    unawaited(
      future.then<void>(
        (_) {},
        onError: (Object _) {
          if (identical(_chapterContentCache[index], future)) {
            _chapterContentCache.remove(index);
            _chapterContentBytes.remove(index);
            _chapterContentValues.remove(index);
          }
        },
      ),
    );
    return future;
  }

  /// Drops cached neighbour chapters past the byte budget and outside
  /// the ±1 window. The current chapter is never evicted.
  void _trimChapterCache(int currentIndex) {
    _chapterContentCache.removeWhere((k, _) => (k - currentIndex).abs() > 1);
    _chapterContentBytes.removeWhere((k, _) => (k - currentIndex).abs() > 1);
    _chapterContentValues.removeWhere((k, _) => (k - currentIndex).abs() > 1);
    _prewarmedChapterKeys.removeWhere((key) {
      final chapter = int.tryParse(key.split('|').first);
      return chapter == null || (chapter - currentIndex).abs() > 1;
    });
    _neighbourSnapshots.removeWhere((k, _) => (k - currentIndex).abs() > 1);
    final sizes = <int, int>{
      for (final entry in _chapterContentBytes.entries)
        if (_chapterContentCache.containsKey(entry.key)) entry.key: entry.value,
    };
    final evicted = evictToByteBudget<int>(
      sizes,
      keepKey: currentIndex,
      bytesOf: (bytes) => bytes,
      budgetBytes: _chapterCacheBudgetBytes,
    );
    for (final key in evicted) {
      _chapterContentCache.remove(key);
      _chapterContentBytes.remove(key);
      _chapterContentValues.remove(key);
    }
  }

  /// 1.1.0: after an edit or a manual refresh the repository is the source
  /// of truth again. Drop every in-memory copy of one chapter — the content
  /// future, its byte accounting, prewarm keys, the prewarmed landing
  /// snapshot and the vertical-scroll splice — so the next _fetchChapterData
  /// really re-reads it instead of handing back the cached future.
  /// In-flight prewarm jobs notice their key is gone and discard their
  /// result (and _chapterContentValues keeps late font work from
  /// overwriting the reloaded chapter).
  void _evictChapterContent(int index) {
    _chapterContentCache.remove(index);
    _chapterContentBytes.remove(index);
    _chapterContentValues.remove(index);
    _prewarmedChapterKeys.removeWhere((key) {
      final chapter = int.tryParse(key.split('|').first);
      return chapter == index;
    });
    _neighbourSnapshots.remove(index);
    _scrollEntries.removeWhere((entry) => entry.index == index);
    if (_liveFetched?.index == index) _liveFetched = null;
    _precachedImageKeys.clear();
    _precacheScheduledKey = null;
    // A manual refresh/edit is also the retry path for a failed
    // chunked pagination (1.1.0).
    _paginationFailureSignature = null;
  }

  /// Removes embedded-font bytes from a cached chapter once the faces
  /// have been attempted: registration copies them into the engine,
  /// keeping multi-MB faces in every cached chapter was pure resident
  /// weight (1.0.5 memory audit).
  void _stripFontBytesFromCache(int index, LoadedChapterContent loaded) {
    // 1.1.0: an edit/refresh replaced the cache entry while the fonts
    // were registering — do not put the old chapter text back.
    if (!identical(_chapterContentValues[index], loaded)) return;
    final referenced = <int>{
      for (final block in loaded.blocks) ...block.referencedAssetIds,
    };
    final fontOnly = <int>{
      for (final font in loaded.fonts)
        if (font.assetIndex != null && !referenced.contains(font.assetIndex))
          font.assetIndex!,
    };
    if (fontOnly.isEmpty || !loaded.assets.keys.any(fontOnly.contains)) {
      return;
    }
    final trimmedAssets = Map<int, Uint8List>.of(loaded.assets)
      ..removeWhere((id, _) => fontOnly.contains(id));
    final trimmed = LoadedChapterContent(
      blocks: loaded.blocks,
      assets: trimmedAssets,
      fonts: loaded.fonts,
      fixedLayout: loaded.fixedLayout,
    );
    _chapterContentCache[index] = Future.value(trimmed);
    _chapterContentValues[index] = trimmed;
    _chapterContentBytes[index] = estimateChapterBytes(
      trimmed.blocks,
      trimmed.assets,
    );
  }

  /// Fetches a chapter WITHOUT mutating live reader state (1.0.6
  /// atomic switch). The old version assigned _blocks/_assets/_chapter
  /// while _chapterIndex still pointed at the outgoing chapter, so an
  /// interleaved build paginated the new chapter under the old index
  /// with the old anchor — wrong page, wrong header, wrong footer.
  Future<_FetchedChapter> _fetchChapterData(int index) async {
    final row = await _chapterRowFor(index);
    if (row == null) throw StateError('找不到第 ${index + 1} 章');
    final loaded = await _chapterContent(index);
    Uint8List? backgroundBytes;
    String? backgroundSvgText;
    // 1.0.22: chapters imported before the artwork reconciliation
    // can carry the same asset as page plate AND foreground image;
    // painting both ghosted cover/production pages. The foreground
    // image (contain, in flow) wins; skip the plate copy.
    final foregroundIds = <int>{
      for (final b in loaded.blocks)
        if (b.type == BlockType.image &&
            b.imageRole != 'background' &&
            b.assetId != null)
          b.assetId!,
    };
    for (final block in loaded.blocks) {
      if (block.type == BlockType.image &&
          block.imageRole == 'background' &&
          !(block.assetId != null && foregroundIds.contains(block.assetId))) {
        if (block.svgText != null) {
          backgroundSvgText = block.svgText;
          break;
        }
        if (block.assetId != null) {
          final bytes = loaded.assets[block.assetId];
          if (bytes != null) {
            backgroundBytes = bytes;
            break;
          }
        }
      }
    }
    var highlights = const <Highlight>[];
    try {
      highlights = await widget.repository.listHighlights(
        widget.book.id,
        chapterIndex: index,
      );
    } catch (_) {
      // Highlights are an enhancement; never block the chapter.
    }
    return _FetchedChapter(
      index: index,
      row: row,
      loaded: loaded,
      backgroundBytes: backgroundBytes,
      backgroundSvgText: backgroundSvgText,
      highlights: highlights,
    );
  }

  /// Applies a fetched chapter to the live fields. Callers wrap this
  /// in the same setState that moves _chapterIndex/_pages/_pageIndex,
  /// so the switch is atomic from the build's point of view.
  void _applyFetchedChapter(_FetchedChapter fetched) {
    _liveFetched = fetched;
    final generation = ++_chapterGeneration;
    // A chunked pagination job for the outgoing chapter must
    // never land on the incoming one (1.0.16 generation guard).
    _paginationJobGeneration++;
    _paginationJobSignature = null;
    _trimChapterCache(fetched.index);
    _fontFamilies = Map.of(
      _fontFamiliesByBook[widget.book.id] ?? _fontFamilies,
    );
    _assets
      ..clear()
      ..addAll(fetched.loaded.assets);
    _chapter = fetched.row;
    _blocks = fetched.loaded.blocks;
    _fixedLayout = fetched.loaded.fixedLayout;
    _backgroundBytes = fetched.backgroundBytes;
    _backgroundSvgText = fetched.backgroundSvgText;
    _precachedImageKeys.clear();
    _precacheScheduledKey = null;
    _chapterHighlights = fetched.highlights;
    _selectionGeometry?.dispose();
    _selectionGeometry = null;
    _lastSelectionBoxes = const [];
    _lastSelectionBoxesKey = null;
    unawaited(_ensureEmbeddedFonts(fetched.loaded, fetched.index, generation));
    _scheduleChapterPrecache(fetched.index, generation);
  }

  Timer? _chapterPrecacheTimer;

  /// 按目录章节预缓存（batch182）：向前/向后各 N 章，
  /// 延后逐章串行落章节缓存（仓库 LRU 封顶，不进阅读器
  /// 本地缓存防内存膨胀）；换章作废。失败静默，打开再拉。
  void _scheduleChapterPrecache(int current, int generation) {
    _chapterPrecacheTimer?.cancel();
    _chapterPrecacheTimer = Timer(const Duration(seconds: 2), () async {
      final indices = precacheChapterIndices(
        isVolume: [for (final m in _metas) m.isVolume],
        current: current,
        settings: playerSettingsCache.value,
      );
      for (final index in indices) {
        if (!mounted || _disposed || generation != _chapterGeneration) {
          return;
        }
        try {
          final row = await _chapterRowFor(index);
          if (row == null) continue;
          await widget.repository.loadChapterContent(widget.book, row);
        } catch (_) {}
      }
    });
  }

  // --- Vertical long-scroll window (1.0.21) ------------------------------

  _ScrollChapterEntry _makeScrollEntry(
    _FetchedChapter fetched,
    List<ReaderPage> pages,
    String signature,
  ) {
    final blocks = fetched.loaded.blocks;
    final texts = [for (final b in blocks) b.text];
    final anchors = [
      for (final h in fetched.highlights)
        validateHighlightAnchor(
          blockTexts: texts,
          startBlock: h.blockIndex,
          startOffset: h.startOffset,
          endBlock: h.endBlockIndex ?? h.blockIndex,
          endOffset: h.endOffset,
          excerpt: h.excerpt,
        ),
    ];
    return _ScrollChapterEntry(
      fetched: fetched,
      pages: pages,
      signature: signature,
      highlightsByBlock: _spansByBlock(blocks, fetched.highlights, anchors),
    );
  }

  /// Ensures the live chapter is spliced into the scroll window
  /// (vertical mode). Called from the surface build; neighbour
  /// loading is kicked off post-frame so build stays pure-ish.
  /// Returns true when the window can drive the PageView.
  bool _syncScrollWindow(_ReaderLayout layout) {
    if (!_verticalTurn) {
      if (_scrollEntries.isNotEmpty) _scrollEntries.clear();
      return false;
    }
    final fetched = _liveFetched;
    if (fetched == null || _pages.isEmpty || fetched.index != _chapterIndex) {
      return false;
    }
    final signature = _paginationSignature(
      _chapterIndex,
      fetched.row.id,
      layout.contentWidth,
      layout.contentHeight,
    );
    final existing = _scrollEntryFor(_chapterIndex);
    if (existing == null || existing.signature != signature) {
      // Layout/settings changed (or first entry): neighbour pages
      // were measured at the old geometry and must not splice.
      _scrollEntries
        ..clear()
        ..add(_makeScrollEntry(fetched, _pages, signature));
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _verticalTurn) _ensureScrollNeighbours();
      });
    } else if (!identical(existing.pages, _pages)) {
      final at = _scrollEntries.indexOf(existing);
      _scrollEntries[at] = _makeScrollEntry(fetched, _pages, signature);
    }
    return true;
  }

  /// Loads prev/next chapters into the scroll window ahead of the
  /// reader reaching the edge, so the splice is already there when
  /// a drag or fling crosses the chapter boundary.
  void _ensureScrollNeighbours() {
    if (!_verticalTurn || _loading || _disposed) return;
    for (final index in [_chapterIndex - 1, _chapterIndex + 1]) {
      if (index < 0 || index >= _metas.length) continue;
      if (_scrollEntryFor(index) != null) continue;
      if (!_scrollNeighbourLoading.add(index)) continue;
      unawaited(_loadScrollNeighbour(index));
    }
  }

  Future<void> _loadScrollNeighbour(int index) async {
    try {
      final layout = _lastLayout;
      if (layout == null) return;
      final fetched = await _fetchChapterData(index);
      if (!mounted || _disposed || !_verticalTurn) return;
      // The window may have moved on (directory jump / mode switch)
      // while loading; only splice chapters still adjacent to live.
      if ((index - _chapterIndex).abs() > 1) return;
      if (_scrollEntryFor(index) != null) return;
      final signature = _paginationSignature(
        index,
        fetched.row.id,
        layout.contentWidth,
        layout.contentHeight,
      );
      final pages = _chapterIsLarge(fetched.loaded.blocks)
          ? await _paginateChapterChunked(
              index,
              fetched.row.id,
              fetched.loaded.blocks,
              layout.contentWidth,
              layout.contentHeight,
              isCancelled: () =>
                  !mounted ||
                  _disposed ||
                  !_verticalTurn ||
                  (index - _chapterIndex).abs() > 1,
            )
          : _paginateChapter(
              index,
              fetched.row.id,
              fetched.loaded.blocks,
              layout.contentWidth,
              layout.contentHeight,
            );
      if (!mounted ||
          _disposed ||
          !_verticalTurn ||
          pages == null ||
          pages.isEmpty ||
          (index - _chapterIndex).abs() > 1 ||
          _scrollEntryFor(index) != null) {
        return;
      }
      // 1.0.27 audit F4: splicing shifts global indices; doing it
      // under a running tap animation invalidates its target.
      while (_pendingTapTarget != null && _turnSettled != null) {
        await _turnSettled!.future;
        if (!mounted || _disposed || !_verticalTurn) return;
        if ((index - _chapterIndex).abs() > 1 ||
            _scrollEntryFor(index) != null) {
          return;
        }
      }
      final entry = _makeScrollEntry(fetched, pages, signature);
      // Prepending shifts every global page index; preserve the
      // exact visual position (fractional page included) across
      // the splice so the text under the finger does not jump.
      final prepended =
          _scrollEntries.isEmpty || index < _scrollEntries.first.index;
      final pageBefore = prepended ? _controllerPage : null;
      setState(() {
        _scrollEntries.add(entry);
        _scrollEntries.sort((a, b) => a.index.compareTo(b.index));
      });
      if (prepended && pageBefore != null) {
        _shiftScrollWindowToPage(pageBefore + pages.length);
      }
    } catch (_) {
      // A neighbour that fails to load simply is not spliced; the
      // boundary overscroll path retries on demand.
    } finally {
      _scrollNeighbourLoading.remove(index);
    }
  }

  /// Adopts a spliced neighbour as the live chapter when scrolling
  /// crosses into it: chrome, progress, anchor and highlights all
  /// follow, the scroll position itself never moves.
  void _adoptScrollEntry(_ScrollChapterEntry entry, int localPage) {
    if (entry.index == _chapterIndex) {
      _applyPageIndex(localPage);
      return;
    }
    final layout = _lastLayout;
    if (_pendingTapTarget == null && _turnQueue.isEmpty) {
      _turnGate.clearDesiredTarget();
    }
    setState(() {
      _chapterIndex = entry.index;
      _applyFetchedChapter(entry.fetched);
      _pages = entry.pages;
      _pageIndex = localPage.clamp(0, entry.pages.length - 1);
      _paginatedSignature = entry.signature;
      if (layout != null) {
        _lastPaginationSettingsKey = _paginationSettingsKey();
        _lastPaginationSizeKey =
            '${layout.contentWidth.toStringAsFixed(2)}x'
            '${layout.contentHeight.toStringAsFixed(2)}';
        _lastPaginationChapterKey =
            '${widget.book.id}|${entry.index}|${entry.fetched.row.id}';
      }
      _pendingLanding = null;
      final page = entry.pages[_pageIndex];
      _anchorBlock = page.startBlockIndex;
      _anchorOffset = page.startOffset;
      _setSelection(null, rebuild: false);
      _recalculatePercent();
    });
    _schedulePersist();
    _ensureScrollNeighbours();
  }

  /// Drops spliced chapters more than one away from live, on
  /// scroll idle only (trimming mid-gesture would shift indices
  /// under the finger). Offset is corrected for prepended trims.
  void _trimScrollWindow() {
    if (!_verticalTurn || _scrollEntries.length <= 3) return;
    if (_pendingTapTarget != null) return; // audit F4, see splice

    final far = _scrollEntries
        .where((e) => (e.index - _chapterIndex).abs() > 1)
        .toList();
    if (far.isEmpty) return;
    final removedBefore = far
        .where((e) => e.index < _chapterIndex)
        .fold(0, (sum, e) => sum + e.pages.length);
    final pageBefore = _controllerPage;
    setState(() {
      _scrollEntries.removeWhere((e) => (e.index - _chapterIndex).abs() > 1);
    });
    if (removedBefore > 0 && pageBefore != null) {
      _shiftScrollWindowToPage(pageBefore - removedBefore);
    }
  }

  /// Repositions the spliced PageView after its item count changed
  /// under the reader (neighbour prepended / far chapters trimmed),
  /// preserving the exact visual page. The jump is synchronous —
  /// before the frame that first paints the new item count — so no
  /// frame ever shows the prepended chapter's first page (or the
  /// shifted trim content) at the old offset. It must not wait for
  /// post-frame: that frame's layout still reports the OLD
  /// maxScrollExtent, so a deferred jump past it is clamped by
  /// PageMetrics to the old last page and onPageChanged would adopt
  /// that page's chapter (opening chapter 2 settled on chapter 1's
  /// page 8). [_programmaticPageJump] therefore stays up across
  /// both jumps — chrome keeps resolving from the live chapter and
  /// onPageChanged cannot adopt the clamped page — and only drops
  /// after the post-frame repair, once layout has caught up with
  /// the new extent and any silently corrected pixels are restored.
  void _shiftScrollWindowToPage(double targetPage) {
    if (!_pageController.hasClients) return;
    final token = ++_pageJumpGeneration;
    _programmaticPageJump = true;
    void jump() {
      final position = _pageController.position;
      final extent =
          position.viewportDimension * _pageController.viewportFraction;
      // ignore: deprecated_member_use
      position.jumpToWithoutSettling(targetPage * extent);
    }

    jump();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || token != _pageJumpGeneration) return;
      if (_pageController.hasClients) {
        final position = _pageController.position;
        final extent =
            position.viewportDimension * _pageController.viewportFraction;
        if ((position.pixels - targetPage * extent).abs() > 0.5) jump();
      }
      _programmaticPageJump = false;
      // Chrome re-resolves from the real scroll position now that
      // the programmatic-jump mask is down.
      _pageMotionTick.value++;
    });
  }

  Future<void> _loadChapterHighlights([
    int? chapterIndex,
    int? generationToken,
  ]) async {
    final generation = generationToken ?? _chapterGeneration;
    try {
      final highlights = await widget.repository.listHighlights(
        widget.book.id,
        chapterIndex: chapterIndex ?? _chapterIndex,
      );
      if (!mounted) return;
      // A newer chapter switch may have superseded this load.
      if (generation != _chapterGeneration) return;
      if (chapterIndex != null &&
          chapterIndex != _chapterIndex &&
          _chapter?.idx != chapterIndex) {
        return;
      }
      setState(() => _chapterHighlights = highlights);
    } catch (_) {
      // Highlights are an enhancement; never block reading on them.
    }
  }

  List<Highlight>? _validatedForHighlights;
  List<ContentBlock>? _validatedForBlocks;
  List<HighlightAnchor> _validatedAnchors = const [];

  /// Anchors validated against their stored excerpt (1.0.5): stale
  /// anchors relocate to the excerpt's current position; excerpts no
  /// longer in the chapter mark the highlight invalid instead of
  /// underlining whatever words now sit at the old offsets.
  List<HighlightAnchor> get _anchors {
    if (identical(_validatedForHighlights, _chapterHighlights) &&
        identical(_validatedForBlocks, _blocks)) {
      return _validatedAnchors;
    }
    final texts = [for (final b in _blocks) b.text];
    _validatedAnchors = [
      for (final h in _chapterHighlights)
        validateHighlightAnchor(
          blockTexts: texts,
          startBlock: h.blockIndex,
          startOffset: h.startOffset,
          endBlock: h.endBlockIndex ?? h.blockIndex,
          endOffset: h.endOffset,
          excerpt: h.excerpt,
        ),
    ];
    _validatedForHighlights = _chapterHighlights;
    _validatedForBlocks = _blocks;
    return _validatedAnchors;
  }

  /// Highlight spans for one block: persisted marks (validated /
  /// relocated, invalid ones skipped) — including ranges that span
  /// across a table block, which the table painter maps into cells.
  /// Precomputed once per (blocks, highlights, anchors) identity into
  /// a block -> spans table (1.0.9): the old per-fragment linear scan
  /// over every highlight in the chapter ran on every build of every
  /// cached page. Build now only looks the block up.
  Map<int, List<HighlightSpan>>? _spansByBlockCache;
  List<ContentBlock>? _spansCacheBlocks;
  List<Highlight>? _spansCacheHighlights;
  List<HighlightAnchor>? _spansCacheAnchors;

  Map<int, List<HighlightSpan>> get _highlightSpansByBlock {
    final anchors = _anchors;
    final cached = _spansByBlockCache;
    if (cached != null &&
        identical(_spansCacheBlocks, _blocks) &&
        identical(_spansCacheHighlights, _chapterHighlights) &&
        identical(_spansCacheAnchors, anchors)) {
      return cached;
    }
    final table = _spansByBlock(_blocks, _chapterHighlights, anchors);
    _spansByBlockCache = table;
    _spansCacheBlocks = _blocks;
    _spansCacheHighlights = _chapterHighlights;
    _spansCacheAnchors = anchors;
    return table;
  }

  List<HighlightSpan> _highlightSpansForBlock(int blockIndex) =>
      _highlightSpansByBlock[blockIndex] ?? const [];

  static Map<int, List<HighlightSpan>> _spansByBlock(
    List<ContentBlock> blocks,
    List<Highlight> highlights,
    List<HighlightAnchor> anchors,
  ) {
    final table = <int, List<HighlightSpan>>{};
    if (blocks.isEmpty) return table;
    for (var i = 0; i < highlights.length && i < anchors.length; i++) {
      final h = highlights[i];
      final anchor = anchors[i];
      if (!anchor.valid) continue;
      final first = anchor.startBlock.clamp(0, blocks.length - 1);
      final last = anchor.endBlock.clamp(0, blocks.length - 1);
      for (var blockIndex = first; blockIndex <= last; blockIndex++) {
        final blockLength = blocks[blockIndex].text.length;
        final start = blockIndex == anchor.startBlock ? anchor.startOffset : 0;
        final end = blockIndex == anchor.endBlock
            ? anchor.endOffset
            : blockLength;
        if (end > start) {
          table
              .putIfAbsent(blockIndex, () => <HighlightSpan>[])
              .add(
                HighlightSpan(
                  start: start,
                  end: end,
                  colorArgb: underlineArgbFor(h.colorArgb),
                  kind: HighlightKind.underline,
                ),
              );
        }
      }
    }
    // The live selection is NOT merged into spans: it is drawn as a
    // geometry overlay (see _selectionBoxes). Span merging could
    // silently drop it (publisher background adaptation, span-reuse
    // cache, pale tint on some palettes) — the reported
    // "sometimes no selection block" bug.
    return {
      for (final entry in table.entries)
        entry.key: List.unmodifiable(entry.value),
    };
  }

  /// Registers the embedded @font-face faces this chapter actually uses,
  /// lazily and cached per book. Any failure (woff2, corrupt face,
  /// platform refusal) degrades that family to the reader font.
  Future<void> _ensureEmbeddedFonts(
    LoadedChapterContent loaded,
    int chapterIndex,
    int generation,
  ) async {
    if (loaded.fonts.isEmpty) return;
    final used = <String>{
      for (final block in loaded.blocks) ...[
        if (block.fontFamily != null) block.fontFamily!,
        for (final span in block.spans)
          if (span.style.fontFamily != null) span.style.fontFamily!,
        for (final row in block.tableRows)
          for (final cell in row.cells)
            for (final span in cell.spans)
              if (span.style.fontFamily != null) span.style.fontFamily!,
      ],
    };
    if (used.isEmpty) {
      _stripFontBytesFromCache(chapterIndex, loaded);
      return;
    }
    _fontsPending++;
    try {
      await _registerEmbeddedFontsInner(loaded, chapterIndex, generation, used);
    } finally {
      _fontsPending--;
      if (mounted && !_disposed) setState(() {});
    }
  }

  Future<void> _registerEmbeddedFontsInner(
    LoadedChapterContent loaded,
    int chapterIndex,
    int generation,
    Set<String> used,
  ) async {
    final bookId = widget.book.id;
    final attempted = _attemptedFontsByBook.putIfAbsent(bookId, () => {});
    final resolved = Map<String, String?>.of(
      _fontFamiliesByBook[bookId] ?? const {},
    );
    var changed = false;
    for (final ParsedFont font in loaded.fonts) {
      if (!used.contains(font.family) || font.assetIndex == null) continue;
      final bytes = loaded.assets[font.assetIndex];
      if (bytes == null || bytes.isEmpty) continue;
      final attemptKey =
          '${font.family}|${font.weight}|${font.italic}|${font.locator}|${bytes.length}';
      if (!attempted.add(attemptKey)) continue;
      final bold = (font.weight ?? 400) >= 600;
      final variantKey = bold && font.italic
          ? '${font.family}#700italic'
          : bold
          ? '${font.family}#700'
          : font.italic
          ? '${font.family}#italic'
          : font.family;
      final registeredName =
          'MoliBook-${bookId.substring(0, math.min(8, bookId.length))}-'
          '${font.family.replaceAll(RegExp(r'[^A-Za-z0-9]+'), '_')}-'
          '${font.weight ?? 400}${font.italic ? 'i' : ''}';
      var ok = true;
      try {
        // EPUB @font-face commonly ships WOFF2. Flutter's FontLoader takes
        // SFNT, so expand the container first (and fall back to the reader
        // font if its tables cannot be decoded safely).
        final sfnt = decodeWoffToSfnt(bytes);
        final loader = FontLoader(registeredName)
          ..addFont(Future.value(ByteData.sublistView(sfnt)));
        await loader.load().timeout(const Duration(milliseconds: 800));
      } on WoffDecodeException {
        ok = false;
      } catch (_) {
        ok = false;
      }
      resolved[variantKey] = ok ? registeredName : null;
      // A lone bold/italic face still serves as the family until (unless)
      // a regular face registers.
      if (ok && !resolved.containsKey(font.family)) {
        resolved[font.family] = registeredName;
      }
      if (!ok && variantKey == font.family) {
        resolved[font.family] = null;
      }
      changed = true;
    }
    // Font bytes are only needed for registration; do not keep a
    // multi-MB face resident in the chapter asset map afterwards.
    final referenced = <int>{
      for (final block in loaded.blocks) ...block.referencedAssetIds,
    };
    if (chapterIndex == _chapterIndex) {
      for (final font in loaded.fonts) {
        final id = font.assetIndex;
        if (id != null && !referenced.contains(id)) _assets.remove(id);
      }
    }
    // Merge into the latest per-book map instead of overwriting it:
    // a slower earlier chapter must not drop faces a newer chapter
    // registered meanwhile (1.0.5 font race).
    final merged = Map<String, String?>.of(
      _fontFamiliesByBook[bookId] ?? const {},
    )..addAll(resolved);
    _fontFamiliesByBook[bookId] = merged;
    _stripFontBytesFromCache(chapterIndex, loaded);
    if (!changed) return;
    // Generation token: this chapter is no longer on screen, so do
    // not re-paginate the visible chapter for its fonts. The merged
    // per-book cache applies on the next chapter load.
    if (generation != _chapterGeneration) return;
    if (!mounted || widget.book.id != bookId) return;
    setState(() {
      _fontFamilies = Map.of(merged);
      _fontVersion++;
      _paginatedSignature = null;
    });
  }

  @override
  void dispose() {
    _disposed = true;
    _tocStore.tocUpdates.removeListener(_onTocUpdated);
    WidgetsBinding.instance.removeObserver(this);
    _persistTimer?.cancel();
    _settingsSaveTimer?.cancel();
    _paginationSizeDebounce?.cancel();
    _adjacentWarmTimer?.cancel();
    _paginationPersistTimer?.cancel();
    _autoTurnTimer?.cancel();
    _infoClockTimer?.cancel();
    _sleepTimer?.cancel();
    _keepOnTimer?.cancel();
    _pendingChapterTimer?.cancel();
    _chapterPrecacheTimer?.cancel();
    _statsTimer?.cancel();
    _sessionPersistTimer?.cancel();
    _brightnessThrottleTimer?.cancel();
    _paginationJobGeneration++;
    _paginationJobSignature = null;
    _detachRouteAnimations();
    MoliAppearance.mode.removeListener(_onAppearanceChanged);
    _seekSliderValue.dispose();
    _brightnessDragValue.dispose();
    _infoClock.dispose();
    _bankStatsTime(stop: true);
    unawaited(_flushStats());
    // Hand the window back exactly as found: system brightness, no
    // keep-screen-on, volume keys back to the system.
    unawaited(_invokeReaderChannel('setBrightness', {'value': -1.0}));
    unawaited(_invokeReaderChannel('setKeepScreenOn', {'enabled': false}));
    unawaited(_invokeReaderChannel('setVolumeKeyTurn', {'enabled': false}));
    // Hand the system bars back edge-to-edge for the shelf.
    unawaited(
      SystemChrome.setEnabledSystemUIMode(
        SystemUiMode.edgeToEdge,
        overlays: SystemUiOverlay.values,
      ),
    );
    _readerChannel.setMethodCallHandler(null);
    _flushProgress();
    _flushSettings();
    _selectionEdgeTimer?.cancel();
    TtsReadingController.instance.removeListener(_onSelectionSpeechChanged);
    if (_selectionSpeechActive &&
        TtsReadingController.instance.isSelectionSpeech) {
      unawaited(TtsReadingController.instance.stop());
    }
    _selectionNotifier.dispose();
    _draggingSelectionNotifier.dispose();
    _selectionMagnifierNotifier.dispose();
    _selectionSpeechChunkNotifier.dispose();
    _selectionGeometry?.dispose();
    _selectionGeometry = null;
    _boundaryAnimController?.dispose();
    _turnAnimController?.dispose();
    _turnAnimController = null;
    _boundaryDispPx.removeListener(_noteBoundaryMotion);
    _boundaryDispPx.dispose();
    _blurResumeTimer?.cancel();
    _blurSuspended.dispose();
    _pageController.removeListener(_notePageMotion);
    _pageController.dispose();
    _chapterSlideController.dispose();
    if (_turnSettled != null && !_turnSettled!.isCompleted) {
      _turnSettled!.complete();
    }
    super.dispose();
  }

  // ---------------------------------------------------------------------------
  // Persistence
  // ---------------------------------------------------------------------------

  void _schedulePersist() {
    _progressDirty = true;
    _progressGeneration++;
    _persistTimer?.cancel();
    _persistTimer = Timer(const Duration(milliseconds: 260), _flushProgress);
  }

  /// Dirty is cleared only after the save succeeds (1.0.5): clearing
  /// it before the async write meant a failed save silently lost the
  /// reading position. Failures retry with backoff (bounded), using
  /// the captured snapshot so a chapter switch cannot corrupt it.
  void _flushProgress({int attempt = 0}) {
    _persistTimer?.cancel();
    if (!_progressDirty) return;
    final chapter = _chapter;
    if (chapter == null) return;
    final generation = _progressGeneration;
    final repository = widget.repository;
    final bookId = widget.book.id;
    final chapterIndex = _chapterIndex;
    final anchorBlock = _anchorBlock;
    final anchorOffset = _anchorOffset;
    final percent = _percent;
    final finished = _finished;
    unawaited(
      repository
          .saveProgress(
            bookId: bookId,
            chapterIndex: chapterIndex,
            blockIndex: anchorBlock,
            charOffset: anchorOffset,
            percent: percent,
            finished: finished,
          )
          .then<void>(
            (_) {
              if (generation == _progressGeneration) {
                _progressDirty = false;
              }
            },
            onError: (Object _) {
              _progressDirty = true;
              // A save still in flight at dispose() completes after
              // the state is gone; re-arming the retry timer then
              // would fire _flushProgress into a disposed state
              // (and leak a pending timer). The exit flush in
              // dispose() is the last attempt by design.
              if (attempt < 5 && mounted) {
                _persistTimer?.cancel();
                _persistTimer = Timer(
                  Duration(milliseconds: 600 << attempt),
                  () => _flushProgress(attempt: attempt + 1),
                );
              }
            },
          ),
    );
  }

  void _applySettings(ReaderSettings next) {
    if (next == _settings) return;
    if (next.pageTurnMode != _settings.pageTurnMode) {
      // 1.0.28 atomic replace: bump generation first so every
      // in-flight continuation from the old mode discards
      // itself, then clear all residual intent in one go before
      // the settings setState below swaps the mode.
      _turnGate.bumpGeneration();
      _modeEpoch++;
      // 1.0.30 atomic switch: an in-flight chapter fetch from
      // the old mode must not land in the new one. Bump the nav
      // generation (the fetch continuations check it) and reset
      // the switching flag they would have cleared.
      _navGeneration++;
      _switchingChapter = false;
      _pendingTapTarget = null;
      _observedGlobalPage = null;
      // The first build in the new mode can clamp pixels and
      // re-fire onPageChanged with a stale page; clear observed
      // again post-frame so a later small swipe's ScrollEnd
      // cannot apply it as a settle jump.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _observedGlobalPage = null;
        // 1.0.31 fail-closed: after a mode switch the pixels
        // must sit on the settled page (non-scroll modes). If
        // anything remounted/clamped them elsewhere, snap back
        // before the first tap can fly across pages.
        if (!mounted || _verticalTurn || _pendingTapTarget != null) {
          return;
        }
        if (!_pageController.hasClients || _pages.isEmpty) return;
        final want = _controllerTargetForLocal(_pageIndex).toDouble();
        final have = _controllerPage;
        if (have != null && (have - want).abs() > 0.01) {
          final position = _pageController.position;
          // ignore: deprecated_member_use
          position.jumpToWithoutSettling(
            want *
                position.viewportDimension *
                _pageController.viewportFraction,
          );
        }
      });
      // Residual gesture state from the old mode (1.0.30).
      _boundaryIncoming = null;
      _boundaryOutgoing = null;
      _longPressPointerId = null;
      _cornerClaimedPointerId = null;
      _pointerSamples.clear();
      // Turn-mode switch (1.0.25): drop every residual turn
      // credit / rapid-tap stamp / in-flight tap animation from
      // the old mode, so the first tap in the new mode turns
      // exactly one page instead of spending a stale credit
      // (偶尔切换翻页方式后连翻两页）.
      _turnQueue.clear();
      _rapidTurnBurst = false;
      _lastTurnRequestWall = null;
      _lastTurnTapStamp = null;
      _lastTurnTapFrameStamp = null;
      _cancelPageTurnAnimation(syncPage: true, settlePixels: true);
      // Leaving scroll mode (1.0.30): scroll rests at fractional
      // pages by design, and _cancelPageTurnAnimation returns
      // early with no pending target, so the fraction survived
      // into the new mode — centre taps then read as a running
      // animation (menu cell turned a page) and side taps
      // travelled >1 page. Snap pixels to the integer page;
      // the fraction is only preserved entering/staying in
      // scroll. _settings is still the old mode here.
      if (_verticalTurn && _pageController.hasClients && _pages.isNotEmpty) {
        final position = _pageController.position;
        // ignore: deprecated_member_use
        position.jumpToWithoutSettling(
          _controllerTargetForLocal(_pageIndex) *
              position.viewportDimension *
              _pageController.viewportFraction,
        );
      }
      _tapDedup.reset();
      // 1.0.27 audit F3: residual intent from the old mode must
      // notland alongside the first tap in the new mode.
      _pendingChapterNav = null;
      _activePointerId = null;
      _tapPointerId = null;
      _manualSwipeActive = false;
      _coverAnchorPage = _pageIndex;
      _noneSwipeDown.clear();
      _pendingViewportFraction = null;
      // Release the old mode's chapter transition: stopping the
      // controller cancels its continuation, which clears the
      // snapshot layers; no old-mode animation survives switch.
      _chapterSlideController.stop();
      _turnFromSnapshot = null;
      _transitionIncoming = null;
      if (_cornerDragActive) _finishCornerDrag(cancelled: true);
      if (_settings.autoTurnSeconds > 0) _restartAutoTurn(force: true);
      if (_boundaryDragging) unawaited(_revertBoundaryDrag());
    }
    // Palette / title-align changes are paint-only: they must not
    // clear the pagination signature and re-measure the chapter
    // (1.0.5). A palette change paints instantly on the next frame;
    // no colour animation runs.
    final layoutChanged = !next.samePaginationLayoutAs(_settings);
    if (layoutChanged) _neighbourSnapshots.clear();
    // Session fields can also change through this path (restore
    // defaults, sheet close): their side effects must follow.
    final sessionChanged =
        next.brightnessMode != _settings.brightnessMode ||
        next.brightnessValue != _settings.brightnessValue ||
        next.keepScreenOn != _settings.keepScreenOn ||
        next.volumeKeyTurn != _settings.volumeKeyTurn ||
        next.autoTurnSeconds != _settings.autoTurnSeconds ||
        next.sleepTimerMinutes != _settings.sleepTimerMinutes;
    final sleepChanged = next.sleepTimerMinutes != _settings.sleepTimerMinutes;
    // Info templates / header-footer switches decide whether the
    // minute clock + battery query run at all (1.0.10).
    final infoChanged =
        next.showHeader != _settings.showHeader ||
        next.showFooter != _settings.showFooter ||
        next.headerLeft != _settings.headerLeft ||
        next.headerCenter != _settings.headerCenter ||
        next.headerRight != _settings.headerRight ||
        next.footerLeft != _settings.footerLeft ||
        next.footerCenter != _settings.footerCenter ||
        next.footerRight != _settings.footerRight;
    setState(() {
      _settings = next;
      _lastSettingsCache = next;
      if (layoutChanged) _paginatedSignature = null;
      if (sleepChanged) {
        _sleepFired = false;
        _sleepDimAlpha = 0;
      }
    });
    if (sessionChanged) {
      _applySessionSideEffects(restartSleep: sleepChanged);
    }
    if (infoChanged) _syncInfoClock(refreshNow: true);
    _settingsDirty = true;
    _settingsGeneration++;
    _settingsSaveTimer?.cancel();
    _settingsSaveTimer = Timer(
      const Duration(milliseconds: 240),
      _flushSettings,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _schedulePersist();
    });
  }

  void _flushSettings({int attempt = 0}) {
    _settingsSaveTimer?.cancel();
    if (!_settingsDirty) return;
    final generation = _settingsGeneration;
    final repository = widget.repository;
    final encoded = _settings.encode();
    unawaited(
      repository
          .setSetting('reader_settings', encoded)
          .then<void>(
            (_) {
              if (generation == _settingsGeneration) _settingsDirty = false;
            },
            onError: (Object _) {
              _settingsDirty = true;
              // Mirror _flushProgress: the dispose() flush is the
              // last attempt; never re-arm a retry timer into a
              // disposed State.
              if (attempt < 5 && mounted && !_disposed) {
                _settingsSaveTimer?.cancel();
                _settingsSaveTimer = Timer(
                  Duration(milliseconds: 600 << attempt),
                  () => _flushSettings(attempt: attempt + 1),
                );
              }
            },
          ),
    );
  }

  // ---------------------------------------------------------------------------
  // Pagination & navigation
  // ---------------------------------------------------------------------------

  int _readableLength(String text) =>
      text.replaceAll(RegExp(r'\s', unicode: true), '').length;

  // Prefix sums of readable length per block for the current chapter.
  // _recalculatePercent runs on every settled page turn; without this it
  // re-ran a regex over every block before the anchor each time, which on
  // a huge single-chapter TXT was a visible hitch per turn.
  List<ContentBlock>? _readablePrefixBlocks;
  List<int> _readablePrefix = const [0];

  List<int> _readablePrefixSums() {
    if (identical(_readablePrefixBlocks, _blocks)) return _readablePrefix;
    final prefix = List<int>.filled(_blocks.length + 1, 0);
    for (var i = 0; i < _blocks.length; i++) {
      final b = _blocks[i];
      prefix[i + 1] = prefix[i] + (b.isText ? _readableLength(b.text) : 0);
    }
    _readablePrefixBlocks = _blocks;
    _readablePrefix = prefix;
    return prefix;
  }

  /// Source-faithful heading for UI chrome: if a section has no title in the
  /// source we show the book title instead of inventing a chapter label.
  String _titleAt(int index) {
    if (index < 0 || index >= _metas.length) return widget.book.title;
    final title = _metas[index].title.trim();
    return title.isEmpty ? widget.book.title : title;
  }

  /// Progress percent for an arbitrary chapter/page/anchor, without
  /// touching live state: each page's footer shows its own percent
  /// while it slides (1.0.6), and snapshots keep theirs.
  double _percentAt({
    required int chapterIndex,
    required List<ContentBlock> blocks,
    required int anchorBlock,
    required int anchorOffset,
    required bool atBookEnd,
  }) {
    final total = widget.book.totalWords;
    if (_metas.isEmpty || chapterIndex < 0 || chapterIndex >= _metas.length) {
      return 0;
    }
    if (atBookEnd) return 1;
    var before = 0;
    for (var i = 0; i < chapterIndex; i++) {
      before += _metas[i].wordCount;
    }
    final chapterTotal = _metas[chapterIndex].wordCount;
    // Readable chars before the anchor inside this chapter. The live
    // chapter uses the cached prefix sums; a neighbour being
    // pre-paginated pays a bounded scan of its own blocks only.
    final bool live = identical(blocks, _blocks);
    final prefix = live ? _readablePrefixSums() : null;
    var inside = 0;
    var chapterChars = 0;
    if (prefix != null) {
      chapterChars = prefix.last;
      inside = prefix[anchorBlock.clamp(0, blocks.length)];
    } else {
      for (var i = 0; i < blocks.length; i++) {
        final len = blocks[i].isText ? _readableLength(blocks[i].text) : 0;
        chapterChars += len;
        if (i < anchorBlock) inside += len;
      }
    }
    if (anchorBlock >= 0 && anchorBlock < blocks.length) {
      final b = blocks[anchorBlock];
      if (b.isText) {
        final cut = anchorOffset.clamp(0, b.text.length);
        inside += _readableLength(b.text.substring(0, cut));
      }
    }
    if (total <= 0) {
      final within = chapterChars > 0
          ? (inside / chapterChars).clamp(0.0, 1.0)
          : 0.0;
      return ((chapterIndex + within) / _metas.length).clamp(0.0, 0.999);
    }
    final withinFraction = chapterTotal > 0
        ? (inside / chapterTotal).clamp(0.0, 1.0)
        : 0.0;
    return ((before + withinFraction * chapterTotal) / total).clamp(0.0, 0.999);
  }

  bool get _atBookEnd =>
      _metas.isNotEmpty &&
      _chapterIndex == _metas.length - 1 &&
      _pages.isNotEmpty &&
      _pageIndex == _pages.length - 1;

  void _recalculatePercent() {
    if (_metas.isEmpty) {
      _percent = 0;
      _finished = false;
      return;
    }
    _finished = _atBookEnd;
    _percent = _percentAt(
      chapterIndex: _chapterIndex,
      blocks: _blocks,
      anchorBlock: _anchorBlock,
      anchorOffset: _anchorOffset,
      atBookEnd: _atBookEnd,
    );
    if (_finished) _maybeCountFinished();
  }

  /// Percent shown in the footer of page [pageIndex] of the live chapter.
  double _percentForPage(int pageIndex) {
    if (_pages.isEmpty) return _percent;
    final i = pageIndex.clamp(0, _pages.length - 1);
    final page = _pages[i];
    return _percentAt(
      chapterIndex: _chapterIndex,
      blocks: _blocks,
      anchorBlock: page.startBlockIndex,
      anchorOffset: page.startOffset,
      atBookEnd: _chapterIndex == _metas.length - 1 && i == _pages.length - 1,
    );
  }

  /// Image long-press (1.0.25): menu with 查看大图 / 保存到相册 /
  /// 保存到文件 (batch52, same choices as the comic container).
  /// Single taps on illustrations belong to the nine-grid tap
  /// state machine like any text tap (the image carries no tap
  /// recognizer any more). Arena priority by deadline: the
  /// simulation corner grab (320ms) wins in corner zones, this
  /// menu (400ms) wins over text selection (500ms) elsewhere.
  void _onImageLongPress(ContentBlock block, Offset globalPosition) {
    if (_turnGesturesBlocked) return;
    final bytes = block.assetId == null ? null : _assets[block.assetId];
    if (bytes == null && block.svgText == null) return;
    HapticFeedback.mediumImpact();
    unawaited(_showImageMenu(block, bytes));
  }

  /// Table long-press (1.0.35): like images, the table carries
  /// a 400ms recognizer — it wins over text selection (500ms),
  /// loses to the simulation corner grab (320ms) in corner
  /// zones, and a swipe past slop rejects it so page turns and
  /// wide-table horizontal scrolling keep working.
  void _onTableLongPress(ContentBlock block, Offset globalPosition) {
    if (_turnGesturesBlocked) return;
    HapticFeedback.mediumImpact();
    unawaited(_showTableMenu(block));
  }

  Future<void> _showTableMenu(ContentBlock block) async {
    final action = await showMoliSheet<String>(
      context: _readerContext,
      builder: (sheetContext) => SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(0, 4, 0, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SheetHeading(overline: 'TABLE', title: '表格'),
              ListTile(
                leading: const Icon(Icons.zoom_in_rounded),
                title: const Text('查看大图'),
                onTap: () => Navigator.of(sheetContext).pop('view'),
              ),
              ListTile(
                leading: const Icon(Icons.download_rounded),
                title: const Text('保存表格图片'),
                onTap: () => Navigator.of(sheetContext).pop('save'),
              ),
              ListTile(
                leading: const Icon(Icons.copy_rounded),
                title: const Text('复制表格文本'),
                onTap: () => Navigator.of(sheetContext).pop('copy'),
              ),
            ],
          ),
        ),
      ),
    );
    if (!mounted || action == null) return;
    switch (action) {
      case 'view':
        await _openTableFullscreen(block);
      case 'save':
        await _saveReaderTable(block);
      case 'copy':
        await Clipboard.setData(ClipboardData(text: block.text))
            .catchError((_) {});
        if (mounted) _toast('表格文本已复制');
    }
  }

  /// Fullscreen table (1.0.35): natural (unshrunk) geometry —
  /// the whole-page compression is a page-fit device, the
  /// viewer starts fit-to-viewport and zooms into real type.
  Future<void> _openTableFullscreen(ContentBlock block) async {
    final styles = ReaderStyles(
      settings: _settings,
      palette: _settings.palette,
      fontFamilies: _fontFamilies,
    );
    final size = MediaQuery.sizeOf(_readerContext);
    final layout = _ReaderLayout.compute(
      size.width,
      size.height,
      settings: _settings,
    );
    final contentWidth = styles.contentWidthFor(block, layout.contentWidth);
    final tableLayout = styles.tableLayout(block, contentWidth);
    final natural = Size(tableLayout.layoutWidth, tableLayout.totalHeight);
    final fragment = PageFragment(
      blockIndex: 0,
      type: block.type,
      start: 0,
      end: block.text.length,
      leadingGap: 0,
      trailingGap: 0,
      height: natural.height,
      tableRowStart: 0,
      tableRowEnd: block.tableRows.length,
    );
    await showReaderTableViewer(
      _readerContext,
      naturalSize: natural,
      caption: _chapterIndex >= 0 && _chapterIndex < _metas.length
          ? _metas[_chapterIndex].title
          : null,
      table: ColoredBox(
        color: _settings.palette.background,
        child: _TableView(
          block: block,
          fragment: fragment,
          styles: styles,
          palette: _settings.palette,
          width: natural.width,
          height: natural.height,
          onLinkTap: (_, _, _) {},
          layoutOverride: tableLayout,
        ),
      ),
    );
  }

  /// Saves a table as a standalone PNG (2026-12-24), the table
  /// counterpart of the illustration's 保存图片 long-press action.
  /// Tables are vector text widgets, so the exported pixels come from
  /// the natural (unshrunk) layout at a bounded resolution rather than
  /// from the tiny whole-page rendering. One export at a time.
  Future<void> _saveReaderTable(ContentBlock block) async {
    if (_savingTableImage) return;
    _savingTableImage = true;
    try {
      final bytes = await _renderReaderTablePng(block);
      if (!mounted) return;
      if (bytes == null || bytes.isEmpty) {
        _toast('表格图片没有生成出来，请先查看大图或复制文字，稍后再试');
        return;
      }
      final status = await saveImageToGallery(
        bytes,
        '茉莉-表格-${DateTime.now().millisecondsSinceEpoch}.png',
        'image/png',
      );
      if (!mounted) return;
      switch (status) {
        case 'saved':
          _toast('表格图片已保存到相册');
        case 'permissionDenied':
          _toast('没有存储权限，图片未能保存；请在系统设置里允许茉莉的存储权限后重试');
        default:
          _toast('保存表格图片失败，请检查存储空间和相册权限后重试');
      }
    } catch (_) {
      if (mounted) _toast('保存表格图片失败，请检查存储空间和相册权限后重试');
    } finally {
      _savingTableImage = false;
    }
  }

  /// Rasterises the full table at its natural (unshrunk) geometry.
  /// The temporary RepaintBoundary lives in an IgnorePointer +
  /// ExcludeSemantics + nearly transparent overlay for one frame,
  /// so it never blocks input, is not announced, and is paint-complete
  /// before toImage reads its layer. The ratio is capped by both edge
  /// length and pixel area so a very long table cannot exhaust memory.
  Future<Uint8List?> _renderReaderTablePng(ContentBlock block) async {
    final styles = ReaderStyles(
      settings: _settings,
      palette: _settings.palette,
      fontFamilies: _fontFamilies,
    );
    final viewport = MediaQuery.sizeOf(_readerContext);
    final chrome = _ReaderLayout.compute(
      viewport.width,
      viewport.height,
      settings: _settings,
    );
    final contentWidth = styles.contentWidthFor(block, chrome.contentWidth);
    final tableLayout = styles.tableLayout(block, contentWidth);
    final natural = Size(tableLayout.layoutWidth, tableLayout.totalHeight);
    final fragment = PageFragment(
      blockIndex: 0,
      type: block.type,
      start: 0,
      end: block.text.length,
      leadingGap: 0,
      trailingGap: 0,
      height: natural.height,
      tableRowStart: 0,
      tableRowEnd: block.tableRows.length,
    );
    final boundaryKey = GlobalKey();
    final overlay = Overlay.of(_readerContext, rootOverlay: true);
    final entry = OverlayEntry(
      builder: (overlayContext) => Positioned(
        left: 0,
        top: 0,
        child: IgnorePointer(
          child: ExcludeSemantics(
            child: Opacity(
              opacity: 0.01,
              child: RepaintBoundary(
                key: boundaryKey,
                child: ColoredBox(
                  color: _settings.palette.background,
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: SizedBox(
                      width: natural.width,
                      height: natural.height,
                      child: _TableView(
                        block: block,
                        fragment: fragment,
                        styles: styles,
                        palette: _settings.palette,
                        width: natural.width,
                        height: natural.height,
                        onLinkTap: (_, _, _) {},
                        layoutOverride: tableLayout,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    overlay.insert(entry);
    WidgetsBinding.instance.scheduleFrame();
    try {
      await WidgetsBinding.instance.endOfFrame;
      await Future<void>.delayed(Duration.zero);
      final boundary = boundaryKey.currentContext?.findRenderObject();
      if (boundary is! RenderRepaintBoundary || !boundary.hasSize) {
        return null;
      }
      final size = boundary.size;
      final area = size.width * size.height;
      if (area <= 0) return null;
      final ratio = math
          .min(
            2.0,
            math.min(
              16000 / math.max(size.width, size.height),
              math.sqrt(12000000 / area),
            ),
          )
          .clamp(0.1, 2.0)
          .toDouble();
      final image = await boundary.toImage(pixelRatio: ratio);
      try {
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        return data?.buffer.asUint8List();
      } finally {
        image.dispose();
      }
    } finally {
      entry.remove();
    }
  }

  Future<void> _showImageMenu(ContentBlock block, Uint8List? bytes) async {
    final action = await showMoliSheet<String>(
      context: _readerContext,
      builder: (sheetContext) => SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(0, 4, 0, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // No ✕ (1.0.33): handle/scrim/back close.
              const SheetHeading(overline: 'IMAGE', title: '图片'),
              ListTile(
                leading: const Icon(Icons.zoom_in_rounded),
                title: const Text('查看大图'),
                onTap: () => Navigator.of(sheetContext).pop('view'),
              ),
              ListTile(
                leading: const Icon(Icons.photo_library_outlined),
                title: const Text('保存到相册'),
                onTap: () => Navigator.of(sheetContext).pop('gallery'),
              ),
              ListTile(
                leading: const Icon(Icons.save_alt_rounded),
                title: const Text('保存到文件'),
                onTap: () => Navigator.of(sheetContext).pop('file'),
              ),
            ],
          ),
        ),
      ),
    );
    if (!mounted || action == null) return;
    switch (action) {
      case 'view':
        await showReaderImageViewer(
          _readerContext,
          bytes: bytes,
          svgText: block.svgText,
          isSvg: block.isSvg || (bytes != null && looksLikeSvgBytes(bytes)),
          caption: block.imageCaption,
          onSaveToGallery: () => _saveReaderImage(block, bytes, gallery: true),
          onSaveToFile: () => _saveReaderImage(block, bytes, gallery: false),
        );
      case 'gallery':
        await _saveReaderImage(block, bytes, gallery: true);
      case 'file':
        await _saveReaderImage(block, bytes, gallery: false);
    }
  }

  /// 保存图片 (1.0.25; batch52 adds 保存到文件 like the comic
  /// container): original bytes to the gallery through the
  /// existing MediaStore path (Android 10+ no permission;
  /// Android <= 9 the native side requests WRITE_EXTERNAL_STORAGE
  /// at save time, same as share-card 存图）, or to a user-picked
  /// file through the native SAF save picker. A missing gallery
  /// channel falls back to the file picker, as in comic save.
  Future<void> _saveReaderImage(
    ContentBlock block,
    Uint8List? bytes, {
    required bool gallery,
  }) async {
    final svgText = block.svgText;
    final data =
        bytes ??
        (svgText == null ? null : Uint8List.fromList(utf8.encode(svgText)));
    if (data == null || data.isEmpty) {
      _toast('图片还没有载入完成，请稍后再试保存');
      return;
    }
    final (mimeType, ext) = readerImageMime(
      mimeType: block.imageMimeType,
      isSvg: block.isSvg,
      bytes: data,
    );
    final name = '茉莉-插图-${DateTime.now().millisecondsSinceEpoch}.$ext';
    if (gallery) {
      final status = await saveImageToGallery(data, name, mimeType);
      if (!mounted) return;
      switch (status) {
        case 'saved':
          _toast('图片已保存到相册');
          return;
        case 'permissionDenied':
          _toast('没有存储权限，图片未能保存；请在系统设置里允许茉莉的存储权限后重试');
          return;
        case null:
          break; // 通道缺失走 SAF 文件保存兜底（同漫画）
        default:
          _toast('保存图片失败，请检查存储空间和相册权限后重试');
          return;
      }
    }
    try {
      final saved = await saveBytesViaNativeSavePicker(
        bytes: data,
        fileName: name,
        mimeType: mimeType,
      );
      if (mounted && saved) _toast('图片已保存');
    } catch (_) {
      if (mounted) _toast('保存图片失败，请检查存储空间后重试');
    }
  }

  /// Resolves volume title page vs chapter title for pagination.
  ///
  /// New imports store volume entries as kind='volume' with no body.
  /// Books imported before 1.0.3 may have the volume name as the
  /// chapter title with the real chapter heading as the first block
  /// (or merged body): those are split at display time — volume page
  /// first, then the chapter with its own title — without touching
  /// stored anchors (the consumed heading block becomes an empty
  /// placeholder at the same index).
  ({List<ContentBlock> blocks, String? chapterTitle, String? volumeTitle})
  _effectivePaginationInputs([int? chapterIndex, List<ContentBlock>? source]) {
    final index = chapterIndex ?? _chapterIndex;
    final sourceBlocks = source ?? _blocks;
    final meta = index >= 0 && index < _metas.length ? _metas[index] : null;
    final rawTitle = meta?.title.trim() ?? '';
    final isVolume = (meta?.isVolume ?? false) || isVolumeTitle(rawTitle);
    if (!isVolume) {
      return (
        blocks: sourceBlocks,
        chapterTitle: rawTitle.isEmpty ? null : rawTitle,
        volumeTitle: null,
      );
    }
    // Body that is only the volume heading itself: title page only.
    final textBlocks = sourceBlocks.where((b) => b.isText).toList();
    final bodyChars = textBlocks.fold<int>(
      0,
      (sum, b) => sum + b.text.trim().length,
    );
    final hasImage = sourceBlocks.any(
      (b) => b.type == BlockType.image && b.imageRole != 'background',
    );
    if (!hasImage && bodyChars <= rawTitle.length + 24) {
      return (blocks: const [], chapterTitle: null, volumeTitle: rawTitle);
    }
    // Legacy merged chapter: find the real chapter heading near the top.
    String? innerTitle;
    var blocks = sourceBlocks;
    for (var i = 0; i < sourceBlocks.length && i < 3; i++) {
      final block = sourceBlocks[i];
      final text = block.text.trim();
      if (text.isEmpty) continue;
      if (isChapterTitleText(text) &&
          (block.type == BlockType.heading ||
              block.type == BlockType.paragraph)) {
        innerTitle = text;
        blocks = List<ContentBlock>.of(sourceBlocks);
        blocks[i] = const ContentBlock.paragraph('');
      }
      break;
    }
    return (blocks: blocks, chapterTitle: innerTitle, volumeTitle: rawTitle);
  }

  // Layout fields come from ReaderSettings.paginationLayoutKey (the
  // single source of truth shared with samePaginationLayoutAs), so a
  // newly added layout field can never silently miss re-pagination.
  // _fontVersion bumps when a custom font finishes registering:
  // same settings, different glyph metrics. Paint-only fields
  // (palette, title alignment, page-turn mode) stay out, so
  // switching them must not re-paginate (1.0.5/1.0.6).
  String _paginationSettingsKey() {
    // Cache key contains every geometry input (1.0.28): layout
    // settings, font registration version AND the resolved
    // family table itself (same version, different mapping =
    // different glyph metrics).
    final families = _fontFamilies.entries.toList()
      ..sort((a, b) => a.key.compareTo(b.key));
    return '${_settings.paginationLayoutKey}|${bubbleRuleConfig.value.signature}|$_fontVersion|'
        '${families.map((e) => '${e.key}=${e.value}').join(',')}';
  }

  /// Fingerprint of every block field that can change fragment
  /// geometry, so a re-imported/edited chapter can never replay
  /// pages measured from different blocks under the same id.
  String _blocksGeometryFingerprint(List<ContentBlock> blocks) {
    // FNV-1a over a canonical field string: stable across runs
    // (Object.hash is not), so the persisted cache key matches
    // after restart. Fields cover geometry-affecting block data.
    var hash = 0x811c9dc5;
    void mix(String value) {
      for (final unit in value.codeUnits) {
        hash ^= unit;
        hash = (hash * 0x01000193) & 0xffffffff;
      }
      hash ^= 0x2c;
      hash = (hash * 0x01000193) & 0xffffffff;
    }

    for (final b in blocks) {
      mix(
        [
          b.type.index,
          b.text,
          b.spans.length,
          for (final span in b.spans)
            '${span.start}:${span.end}:${span.style.fontScale}:${span.style.bold}',
          b.fontScale,
          b.lineHeight,
          b.spaceBeforeEm,
          b.spaceAfterEm,
          b.boxPaddingEm,
          b.boxPaddingHorizontalEm,
          b.boxPaddingTopEm,
          b.boxPaddingRightEm,
          b.boxPaddingBottomEm,
          b.boxPaddingLeftEm,
          b.marginHorizontalEm,
          b.marginTopEm,
          b.marginRightEm,
          b.marginBottomEm,
          b.marginLeftEm,
          b.borderSides
              ?.map(
                (s) =>
                    s == null ? '-' : '${s.colorArgb}/${s.widthEm}/${s.style}',
              )
              .join(','),
          b.boxRadiusEm,
          b.boxBorderWidthEm,
          b.borderStyle,
          b.backgroundArgb,
          b.borderColorArgb,
          b.assetId,
          b.backgroundAssetId,
          b.level,
          b.isListItem,
          b.listDepth,
          b.listMarker,
          b.isTable,
          b.tableRows.length,
          b.preformatted,
          b.align?.index,
          b.firstLineIndentEm,
          b.fontFamily,
          b.columnCount,
          b.floatSide,
          b.widthFraction,
          b.positionMode,
          b.pageBreakBefore,
          b.isFootnote,
          b.imageRole,
          b.verticalText,
          b.imageCaption,
          // 1.0.33 geometry fields: box instance, px offsets,
          // table collapse + per-cell width/scale/padding/span.
          b.boxGroupId,
          b.posTop,
          b.posLeft,
          b.posRight,
          b.posBottom,
          b.posTopEm,
          b.posBottomEm,
          b.tableBorderCollapse,
          for (final row in b.tableRows)
            for (final cell in row.cells)
              '${cell.colSpan}x${cell.rowSpan}:${cell.widthFraction}:'
                  '${cell.fontScale}:${cell.paddingHorizontalEm}:'
                  '${cell.paddingVerticalEm}:${cell.verticalAlign}:'
                  '${cell.fontFamily}:${cell.text.length}',
          for (final span in b.spans)
            '${span.style.fontFamily}:${span.style.rubyText}:'
                '${span.style.baselineShift}:${span.style.letterSpacingEm}',
        ].join(','),
      );
    }
    return hash.toRadixString(16);
  }

  String _paginationSignature(
    int chapterIndex,
    Object? chapterId,
    double contentWidth,
    double contentHeight,
  ) => [
    // Layout geometry version (1.0.27): bump whenever fragment
    // measure/paint geometry changes, so persisted pages from an
    // older build can never be replayed under new geometry.
    // v15 (batch284): paragraph spacing exact, no grid snap.
    'layout-v15-exact-gap',
    // 2026-12-24: whole tables may be measured on a 2x virtual
    // canvas and uniformly scaled; old page caches stay stale.
    'table-fit-v1',
    widget.book.id,
    chapterIndex,
    chapterId,
    '${contentWidth.toStringAsFixed(2)}x${contentHeight.toStringAsFixed(2)}',
    _paginationSettingsKey(),
  ].join('|');

  /// Paginates any chapter (live or neighbour) through the shared LRU
  /// cache. Neighbour pre-pagination (1.0.6) means crossing a chapter
  /// boundary never pays the measure on the turn frame and the target
  /// page is known before anything is revealed.
  List<ReaderPage> _paginateChapter(
    int chapterIndex,
    Object? chapterId,
    List<ContentBlock> blocks,
    double contentWidth,
    double contentHeight,
  ) {
    final signature =
        '${_paginationSignature(chapterIndex, chapterId, contentWidth, contentHeight)}'
        '|${_blocksGeometryFingerprint(blocks)}';
    final effective = _effectivePaginationInputs(chapterIndex, blocks);
    var pages = _takeCachedPagination(signature, effective.blocks);
    if (pages == null) {
      final styles = ReaderStyles(
        settings: _settings,
        palette: _settings.palette,
        fontFamilies: _fontFamilies,
      );
      pages = paginateBlocks(
        blocks: effective.blocks,
        styles: styles,
        maxWidth: contentWidth,
        maxHeight: math.max(80, contentHeight),
        chapterTitle: effective.chapterTitle,
        volumeTitle: effective.volumeTitle,
      );
    }
    _cachePagination(signature, pages);
    return pages;
  }

  /// Returns a trusted in-memory result, or validates a restored entry once
  /// against the effective chapter blocks before using it. A bad entry is
  /// evicted just like a corrupt persisted value would be on the next save.
  List<ReaderPage>? _takeCachedPagination(
    String signature,
    List<ContentBlock> blocks,
  ) {
    final pages = _paginationCache[signature];
    if (pages == null) return null;
    if (_unverifiedPaginationSignatures.remove(signature) &&
        !_persistedPagesMatchBlocks(pages, blocks)) {
      _paginationCache.remove(signature);
      _schedulePaginationCachePersist();
      return null;
    }
    // LRU touch. Both callers reinsert; the synchronous caller also returns
    // the list directly, so there is no window where it can disappear.
    _paginationCache.remove(signature);
    return pages;
  }

  void _cachePagination(String signature, List<ReaderPage> pages) {
    _unverifiedPaginationSignatures.remove(signature);
    _paginationCache.remove(signature);
    _paginationCache[signature] = pages;
    while (_paginationCache.length > 6) {
      final oldest = _paginationCache.keys.first;
      _paginationCache.remove(oldest);
      _unverifiedPaginationSignatures.remove(oldest);
    }
    _schedulePaginationCachePersist();
  }

  /// 1.0.19: pagination results persist across sessions (settings
  /// table, compact JSON, newest 6 signatures) so re-entering a
  /// book at the same layout pays zero measuring. The signature
  /// already encodes book/chapter/size/layout/font version, so a
  /// stale entry can never be applied to different inputs.
  static const String _paginationCacheKey = 'pagination_cache_v11';
  Timer? _paginationPersistTimer;

  void _schedulePaginationCachePersist() {
    _paginationPersistTimer?.cancel();
    _paginationPersistTimer = Timer(const Duration(milliseconds: 800), () {
      final entries = <String, Object?>{};
      for (final entry in _paginationCache.entries) {
        // Special-layout fragments lose layout fields in the
        // compact persisted form; never persist those chapters.
        if (entry.value.any(
          (page) => page.fragments.any((f) => f.isSpecialLayout),
        )) {
          continue;
        }
        entries[entry.key] = [
          for (final page in entry.value)
            {
              if (page.chapterTitle != null) 't': page.chapterTitle,
              if (page.chapterTitleHeight != 0) 'th': page.chapterTitleHeight,
              if (page.volumeTitle != null) 'v': page.volumeTitle,
              if (page.volumeCoverBlockIndex != null)
                'vc': page.volumeCoverBlockIndex,
              'f': [
                for (final f in page.fragments)
                  [
                    f.blockIndex,
                    f.type.index,
                    f.start,
                    f.end,
                    f.leadingGap,
                    f.trailingGap,
                    f.height,
                    f.boxTop ? 1 : 0,
                    f.boxBottom ? 1 : 0,
                    f.tableRowStart,
                    f.tableRowEnd,
                    f.sliceOffset,
                    f.sliceContentHeight,
                    // 1.0.35 whole-table geometry: without these a
                    // restored page would paint the base layout
                    // into the compressed fragment's height.
                    f.entireTable ? 1 : 0,
                    f.tableFontShrink,
                    f.tableFitScale,
                    f.tableCanvasWidth,
                  ],
              ],
            },
        ];
      }
      unawaited(
        widget.repository.setSetting(_paginationCacheKey, jsonEncode(entries)),
      );
    });
  }

  Future<void> _loadPersistedPaginationCache() async {
    if (_persistedPaginationLoaded) return;
    _persistedPaginationLoaded = true;
    try {
      final raw = await widget.repository.getSetting(_paginationCacheKey);
      if (raw == null || raw.isEmpty) return;
      // 大 JSON 解码放后台 isolate，不冻进场转场帧。
      final decoded = raw.length > 65536
          ? await compute(jsonDecode, raw)
          : jsonDecode(raw);
      if (decoded is! Map) return;
      for (final entry in decoded.entries) {
        final signature = entry.key.toString();
        if (_paginationCache.containsKey(signature)) continue;
        final rawPages = entry.value;
        if (rawPages is! List) continue;
        final pages = <ReaderPage>[];
        for (final rawPage in rawPages) {
          final page = _decodePersistedPage(rawPage);
          if (page == null) {
            pages.clear();
            break;
          }
          pages.add(page);
        }
        if (pages.isNotEmpty) {
          _paginationCache[signature] = pages;
          _unverifiedPaginationSignatures.add(signature);
        }
      }
      while (_paginationCache.length > 6) {
        final oldest = _paginationCache.keys.first;
        _paginationCache.remove(oldest);
        _unverifiedPaginationSignatures.remove(oldest);
      }
    } catch (_) {
      // A corrupt cache is a cache miss, never an error.
    }
  }

  /// Very large chapter test (1.0.16): past this, measuring the
  /// whole chapter in one synchronous burst blocks frames, so
  /// pagination goes through the chunked path instead.
  static bool _chapterIsLarge(List<ContentBlock> blocks) {
    // 1.0.19: chunked pagination covers ordinary chapters too —
    // a few thousand chars measured synchronously in build was
    // the enter-transition jank (and the same cost on chapter
    // switch). Only tiny chapters stay synchronous.
    if (blocks.length > 25) return true;
    var chars = 0;
    for (final block in blocks) {
      chars += block.text.length;
      if (chars > 1500) return true;
    }
    return false;
  }

  /// Chunked twin of [_paginateChapter] (1.0.16): same cache,
  /// same pages, measured in ~5ms slices across frames.
  /// Returns null when [isCancelled] fires (superseded job);
  /// the result is then neither cached nor applied.
  Future<List<ReaderPage>?> _paginateChapterChunked(
    int chapterIndex,
    Object? chapterId,
    List<ContentBlock> blocks,
    double contentWidth,
    double contentHeight, {
    bool Function()? isCancelled,
    void Function(List<ReaderPage> partial)? onPartial,
  }) async {
    final signature =
        '${_paginationSignature(chapterIndex, chapterId, contentWidth, contentHeight)}'
        '|${_blocksGeometryFingerprint(blocks)}';
    final effective = _effectivePaginationInputs(chapterIndex, blocks);
    final cached = _takeCachedPagination(signature, effective.blocks);
    if (cached != null) {
      _cachePagination(signature, cached);
      return cached;
    }
    final styles = ReaderStyles(
      settings: _settings,
      palette: _settings.palette,
      fontFamilies: _fontFamilies,
    );
    final pages = await paginateBlocksChunked(
      blocks: effective.blocks,
      styles: styles,
      maxWidth: contentWidth,
      maxHeight: math.max(80, contentHeight),
      chapterTitle: effective.chapterTitle,
      volumeTitle: effective.volumeTitle,
      isCancelled: () => _disposed || (isCancelled?.call() ?? false),
      onPartial: onPartial,
    );
    if (pages == null) return null;
    _cachePagination(signature, pages);
    return pages;
  }

  void _ensurePagination(double contentWidth, double contentHeight) {
    if (_chapter == null || _loading || _error != null) return;
    // 1.0.19: never paginate with fallback metrics while a face
    // is still registering; existing pages stay up meanwhile.
    if (_fontsPending > 0) return;
    final sizeKey =
        '${contentWidth.toStringAsFixed(2)}x${contentHeight.toStringAsFixed(2)}';
    final settingsKey = _paginationSettingsKey();
    final signature =
        '${_paginationSignature(_chapterIndex, _chapter?.id, contentWidth, contentHeight)}'
        '|${_blocksGeometryFingerprint(_blocks)}';
    if (_paginatedSignature == signature) return;
    if (_paginationFailureSignature == signature) return;

    // Size-only changes (rotation, split-screen drag, fold) arrive as
    // a stream of intermediate sizes; paginating synchronously in
    // build for each one janked (1.0.5). Debounce: keep the current
    // pages for ~120ms until the size settles. Settings/chapter
    // changes paginate immediately.
    final chapterKey = '${widget.book.id}|$_chapterIndex|${_chapter?.id}';
    final sizeOnlyChange =
        _pages.isNotEmpty &&
        _paginatedSignature != null &&
        _lastPaginationChapterKey == chapterKey &&
        _lastPaginationSettingsKey == settingsKey &&
        _lastPaginationSizeKey != sizeKey;
    if (sizeOnlyChange && !_paginationSizeReady) {
      _paginationSizeDebounce?.cancel();
      _paginationSizeDebounce = Timer(const Duration(milliseconds: 120), () {
        _paginationSizeReady = true;
        if (mounted && !_disposed) setState(() {});
      });
      return;
    }
    if (sizeOnlyChange) {
      // This size settled and paginated; the next size stream must
      // debounce again.
      _paginationSizeReady = false;
    }

    final needsTrustedPagination =
        !_paginationCache.containsKey(signature) ||
        _unverifiedPaginationSignatures.contains(signature);
    if (needsTrustedPagination && _chapterIsLarge(_blocks)) {
      // Very large current chapter (1.0.16): measure in ~5ms
      // slices across frames instead of one synchronous burst
      // (the 1.0.5 one-frame deferral only moved the jank).
      // Trade-off, chosen deliberately over partial first-screen
      // pages: the whole chapter finishes chunked while the old
      // pages (re-pagination) or the loading indicator (cold
      // open / chapter switch) stay up, so anchor, page count
      // and bottom-edge alignment are exactly the synchronous
      // result — no provisional totals to correct afterwards.
      if (_paginationJobSignature == signature) return;
      final generation = ++_paginationJobGeneration;
      _paginationJobSignature = signature;
      final chapterIndex = _chapterIndex;
      final chapterId = _chapter?.id;
      final blocks = _blocks;
      unawaited(() async {
        try {
          final pages = await _paginateChapterChunked(
            chapterIndex,
            chapterId,
            blocks,
            contentWidth,
            contentHeight,
            isCancelled: () => generation != _paginationJobGeneration,
            onPartial: (partial) {
              // First screen early (1.0.19): only when nothing of
              // this chapter is on screen yet and the provisional
              // pages already cover the landing anchor. The final
              // result replaces them with identical breaks
              // (baseline grid: no justification pass, 1.0.32).
              if (!mounted ||
                  _disposed ||
                  generation != _paginationJobGeneration ||
                  _paginatedSignature == signature) {
                return;
              }
              final landing = _pendingLanding;
              final target = landing != null
                  ? landing.pageIn(partial)
                  : findPageForAnchor(partial, _anchorBlock, _anchorOffset);
              final last = partial.last;
              final coversAnchor =
                  partial.length > target + 1 ||
                  last.fragments.isEmpty ||
                  last.fragments.last.blockIndex > _anchorBlock;
              if (!coversAnchor) return;
              if (_pages.isNotEmpty &&
                  _lastPaginationChapterKey == chapterKey &&
                  _pages.length >= partial.length) {
                return;
              }
              // Chunked slices can run inside build (first slice);
              // applying provisional pages must wait for frame end.
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (!mounted ||
                    _disposed ||
                    generation != _paginationJobGeneration ||
                    _paginatedSignature == signature) {
                  return;
                }
                setState(() {
                  _pages = partial;
                  _pageIndex = target.clamp(0, partial.length - 1);
                  _recalculatePercent();
                });
                if (_pageController.hasClients) {
                  _pageController.jumpToPage(
                    _controllerTargetForLocal(_pageIndex),
                  );
                }
              });
            },
          );
          if (!mounted || _disposed || generation != _paginationJobGeneration) {
            return;
          }
          _paginationJobSignature = null;
          if (pages == null) return;
          setState(() {
            _applyPaginationResult(
              pages,
              signature: signature,
              settingsKey: settingsKey,
              sizeKey: sizeKey,
              chapterKey: chapterKey,
            );
          });
        } catch (error) {
          // 1.1.0 fallback: a throw inside chunked pagination used to leave
          // _paginationJobSignature set forever. _pages stayed empty, the
          // spinner never stopped and every tap was ignored — the reader
          // looked dead until the route was popped. Clear the job, remember
          // the failure (so build does not retry it on every frame) and tell
          // the reader; the refresh button clears the marker and retries.
          if (!mounted || _disposed) return;
          if (generation == _paginationJobGeneration) {
            _paginationJobSignature = null;
            _paginationFailureSignature = signature;
          }
          setState(() {});
          _toast('排版失败，请重试');
          debugPrint('reader pagination failed: $error');
        }
      }());
      return;
    }
    // Synchronous path supersedes any in-flight chunked job for
    // an older signature (settings/size changed back to a small
    // or cached chapter): invalidate it before applying.
    if (_paginationJobSignature != null &&
        _paginationJobSignature != signature) {
      _paginationJobGeneration++;
      _paginationJobSignature = null;
    }
    final pages = _paginateChapter(
      _chapterIndex,
      _chapter?.id,
      _blocks,
      contentWidth,
      contentHeight,
    );
    _applyPaginationResult(
      pages,
      signature: signature,
      settingsKey: settingsKey,
      sizeKey: sizeKey,
      chapterKey: chapterKey,
    );
  }

  /// Applies finished pagination (sync or chunked) to the live
  /// reader: landing/anchor, page index, controller position.
  /// Shared so both paths land identically (1.0.16).
  void _applyPaginationResult(
    List<ReaderPage> pages, {
    required String signature,
    required String settingsKey,
    required String sizeKey,
    required String chapterKey,
  }) {
    // Landing (1.0.6 ⑨⑩): an explicit navigation landing wins;
    // otherwise this is a re-pagination (font/rotation/embedded font)
    // and the anchor keeps the reader where they were — the only two
    // jobs an anchor may do.
    final landing = _pendingLanding;
    _pendingLanding = null;
    final target = landing != null
        ? landing.pageIn(pages)
        : findPageForAnchor(pages, _anchorBlock, _anchorOffset);
    _pages = pages;
    _cancelPageTurnAnimation(syncPage: false, clearQueue: true);
    _pageIndex = target.clamp(0, pages.length - 1);
    if (landing != null && landing.kind != _LandingKind.anchor) {
      _anchorBlock = pages[_pageIndex].startBlockIndex;
      _anchorOffset = pages[_pageIndex].startOffset;
    }
    _paginatedSignature = signature;
    _lastPaginationSettingsKey = settingsKey;
    _lastPaginationSizeKey = sizeKey;
    _lastPaginationChapterKey = chapterKey;
    _recalculatePercent();

    // Reuse the PageController (1.0.5): recreating it (and rekeying
    // the PageView) on every re-pagination tore down the scroll
    // position and page cache. Only before first attach do we swap
    // in a controller with the right initial page (no flash of the
    // saved-progress page); afterwards jump after the frame.
    if (!_pageController.hasClients) {
      final old = _pageController;
      old.removeListener(_notePageMotion);
      _pageController = PageController(initialPage: _pageIndex);
      _pageController.addListener(_notePageMotion);
      WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
    } else {
      final current = _controllerPage;
      final globalTarget = _controllerTargetForLocal(_pageIndex);
      if (current == null || (current - globalTarget).abs() > 0.01) {
        final token = ++_pageJumpGeneration;
        _programmaticPageJump = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          // A newer jump/switch superseded this one: never let a
          // stale post-frame callback move the reader (1.0.6 ⑤).
          if (token != _pageJumpGeneration) return;
          _programmaticPageJump = false;
          if (!mounted || !_pageController.hasClients) return;
          _pageController.jumpToPage(_controllerTargetForLocal(_pageIndex));
        });
      }
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _schedulePersist();
    });
  }

  /// Fractional page, or null when the controller is not attached to
  /// exactly one PageView (reading .page then asserts).
  double? get _controllerPage =>
      _pageController.positions.length == 1 ? _pageController.page : null;

  /// Controller target for a live-chapter local page: the global
  /// spliced index in vertical mode, the local index otherwise.
  int _controllerTargetForLocal(int localPage) => _scrollWindowActive
      ? (_scrollGlobalPage(_chapterIndex, localPage) ?? localPage)
      : localPage;

  /// Swaps the PageController when the splice viewportFraction
  /// changes (mode switch / layout / paragraph gap), preserving
  /// the fractional page. Scheduled post-frame: build never swaps
  /// a controller under the attached PageView.
  void _ensureViewportFraction(double desired) {
    if ((_pageController.viewportFraction - desired).abs() < 0.0001) {
      _pendingViewportFraction = null;
      return;
    }
    if (_pendingViewportFraction == desired) return;
    _pendingViewportFraction = desired;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_pendingViewportFraction != desired) return;
      _pendingViewportFraction = null;
      if (!mounted || _disposed) return;
      final pageBefore = _controllerPage;
      final fraction = pageBefore == null
          ? 0.0
          : pageBefore - pageBefore.roundToDouble();
      final target = _controllerTargetForLocal(_pageIndex) + fraction;
      final old = _pageController;
      old.removeListener(_notePageMotion);
      _pageController = PageController(
        initialPage: target.round().clamp(0, 1 << 30),
        viewportFraction: desired,
      );
      _pageController.addListener(_notePageMotion);
      setState(() {});
      WidgetsBinding.instance.addPostFrameCallback((_) {
        old.dispose();
        if (!mounted || !_pageController.hasClients) return;
        final position = _pageController.position;
        final extent = position.viewportDimension * desired;
        final token = ++_pageJumpGeneration;
        _programmaticPageJump = true;
        // ignore: deprecated_member_use
        position.jumpToWithoutSettling(target * extent);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (token == _pageJumpGeneration) _programmaticPageJump = false;
        });
      });
    });
  }

  void _onPageChanged(int index) {
    // 1.0.28: onPageChanged only SYNCS the observed index; it
    // never issues a command and never mutates the settled page
    // index mid-swipe. The settled index changes exactly once,
    // on settle (ScrollEnd below, or a turn animation landing).
    // While a tap turn animates its absolute target is
    // authoritative; programmatic jumps are applied by caller.
    if (_pendingTapTarget != null || _programmaticPageJump) return;
    if (_turnFromSnapshot != null) return;
    _observedGlobalPage = index;
  }

  /// Settle point for manual swipes: apply the last observed
  /// page exactly once.
  void _applyObservedPageOnSettle() {
    final index = _observedGlobalPage;
    _observedGlobalPage = null;
    if (index == null || _pendingTapTarget != null) return;
    if (_turnFromSnapshot != null) return;
    if (_scrollWindowActive) {
      final located = _scrollLocate(index);
      if (located == null) return;
      _adoptScrollEntry(located.$1, located.$2);
      return;
    }
    if (index < 0 || index >= _pages.length) return;
    if (index != _pageIndex) _applyPageIndex(index);
  }

  void _applyPageIndex(int index) {
    if (index < 0 || index >= _pages.length) return;
    // 1.0.31: a page applied outside the gate (swipe settle,
    // corner/boundary finish, jump) invalidates any desired
    // target it did not reach, so the next tap cannot leap
    // to a stale absolute page. In-flight tap turns keep
    // theirs (pending target set, drain/retarget owns it).
    if (_pendingTapTarget == null &&
        _turnQueue.isEmpty &&
        _turnGate.desiredTarget != null &&
        _turnGate.desiredTarget != index) {
      _turnGate.clearDesiredTarget();
    }
    final page = _pages[index];
    setState(() {
      _pageIndex = index;
      _anchorBlock = page.startBlockIndex;
      _anchorOffset = page.startOffset;
      _recalculatePercent();
    });
    _schedulePersist();
  }

  /// Snapshot of the currently settled page (only the assets that one
  /// page paints), used as the outgoing layer of a chapter transition
  /// and as the boundary-drag incoming layer.
  _ReaderChapterSnapshot _snapshotOf({
    required List<ReaderPage> pages,
    required List<ContentBlock> blocks,
    required Map<int, Uint8List> assets,
    required int pageIndex,
    required String chapterTitle,
    required Uint8List? backgroundBytes,
    required String? backgroundSvgText,
    required double percent,
    List<Highlight> highlights = const [],
  }) {
    final index = pageIndex.clamp(0, pages.length - 1);
    final page = pages[index];
    final snapshotAssets = <int, Uint8List>{};
    for (final f in page.fragments) {
      if (f.blockIndex < 0 || f.blockIndex >= blocks.length) continue;
      final block = blocks[f.blockIndex];
      for (final id in block.referencedAssetIds) {
        final bytes = assets[id];
        if (bytes != null) snapshotAssets[id] = bytes;
      }
    }
    final highlightsByBlock = <int, List<HighlightSpan>>{};
    if (highlights.isNotEmpty) {
      final texts = [for (final b in blocks) b.text];
      final anchors = [
        for (final h in highlights)
          validateHighlightAnchor(
            blockTexts: texts,
            startBlock: h.blockIndex,
            startOffset: h.startOffset,
            endBlock: h.endBlockIndex ?? h.blockIndex,
            endOffset: h.endOffset,
            excerpt: h.excerpt,
          ),
      ];
      final spansByBlock = _spansByBlock(blocks, highlights, anchors);
      for (final f in page.fragments) {
        final spans = spansByBlock[f.blockIndex];
        if (spans != null && spans.isNotEmpty) {
          highlightsByBlock[f.blockIndex] = spans;
        }
      }
    }
    return _ReaderChapterSnapshot(
      pages: pages,
      blocks: blocks,
      assets: snapshotAssets,
      pageIndex: index,
      chapterTitle: chapterTitle,
      backgroundBytes: backgroundBytes,
      backgroundSvgText: backgroundSvgText,
      percent: percent,
      highlightsByBlock: highlightsByBlock,
    );
  }

  _ReaderChapterSnapshot? _snapshotCurrentPage() {
    if (_pages.isEmpty || _chapter == null) return null;
    final index = _pageIndex.clamp(0, _pages.length - 1);
    return _snapshotOf(
      pages: _pages,
      blocks: _blocks,
      assets: _assets,
      pageIndex: index,
      chapterTitle: _metas.isEmpty
          ? widget.book.title
          : _titleAt(_chapterIndex),
      backgroundBytes: _backgroundBytes,
      backgroundSvgText: _backgroundSvgText,
      percent: _percentForPage(index),
      highlights: _chapterHighlights,
    );
  }

  /// Prewarmed landing-page snapshot of a neighbour chapter, or null
  /// when prewarming has not finished / the layout changed since.
  /// The boundary drag uses it so the neighbour page is
  /// already under the finger at the chapter edge (1.0.7).
  _ReaderChapterSnapshot? _neighbourSnapshot(int index) {
    final entry = _neighbourSnapshots[index];
    final layout = _lastLayout;
    if (entry == null || layout == null) return null;
    final signature = _paginationSignature(
      index,
      entry.rowId,
      layout.contentWidth,
      layout.contentHeight,
    );
    return signature == entry.signature ? entry.snapshot : null;
  }

  /// Direct, instant page jump (link/search landing): the PageView
  /// lands exactly on [target] before it is applied.
  void _jumpToReaderPage(int target) {
    if (target < 0 || target >= _pages.length) return;
    _cancelPageTurnAnimation(syncPage: false, clearQueue: true);
    if (_pageController.hasClients) {
      final token = ++_pageJumpGeneration;
      _programmaticPageJump = true;
      _pageController.jumpToPage(_controllerTargetForLocal(target));
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (token == _pageJumpGeneration) _programmaticPageJump = false;
      });
    }
    _applyPageIndex(target);
  }

  /// Animates exactly one slide turn to [target] and completes
  /// when it settles (or is cancelled by a drag/menu).
  /// The queue awaits this, so turns are consumed one page at a time
  /// at animation pace — never merged into a multi-page leap and
  /// never skipped (1.0.6 ⑤). Direction is target vs settled page.
  Future<void> _animateToReaderPage(int target) async {
    if (target < 0 || target >= _pages.length || target == _pageIndex) {
      return;
    }
    // 无动画 (1.0.17): tap/volume/auto turns land instantly.
    if (_turnMode == PageTurnMode.none) {
      _jumpToReaderPage(target);
      return;
    }
    if (!_pageController.hasClients) {
      _jumpToReaderPage(target);
      return;
    }
    await _animateToGlobalPage(_controllerTargetForLocal(target));
  }

  /// Animates to a global PageView index (the spliced long-scroll
  /// index in vertical mode, the local index otherwise) and adopts
  /// whatever chapter it lands in on settle.
  Future<void> _animateToGlobalPage(int target, {Curve? curve}) async {
    final total = _scrollWindowActive ? _scrollTotalPages : _pages.length;
    if (target < 0 || target >= total) return;
    if (!_pageController.hasClients) return;
    // Framework AnimationController drives the page offset
    // (1.0.8). PageController.animateToPage cannot be used here:
    // it runs as a DrivenScrollActivity, and every tap-down makes
    // the Scrollable hold the position, cancelling that activity
    // mid-flight; the ballistic snap then springs back towards
    // the nearest page. Sustained tapping (a tap every ~150ms,
    // inside the 220ms turn) therefore cancelled every turn
    // before arrival — 8 taps turned only ~3 pages, and the
    // re-drive loop restarted the ease-out each time so the page
    // crawled. A plain AnimationController is not a scroll
    // activity: a tap-down hold cannot cancel it, and each tick
    // writes the offset with jumpToWithoutSettling (goIdle +
    // forcePixels, no ballistic spring fighting the animation).
    // Only a real drag cancels: ScrollStart with drag details
    // routes to _cancelPageTurnAnimation, which stops this
    // controller; menu/selection/chapter switch/re-pagination
    // cancel the same way. The drag recognizer itself is
    // unaffected by the per-tick goIdle — it tracks the pointer
    // independently and starts the drag from the current pixels
    // once the slop is crossed.
    _pendingTapTarget = target;
    final generation = _turnGate.generation;
    final settled = Completer<void>();
    _turnSettled = settled;
    var startPage =
        _controllerPage ?? _controllerTargetForLocal(_pageIndex).toDouble();
    // 1.0.31 fail-closed: a tap turn never legitimately starts
    // >2 pages from its target (rapid retarget spans at most
    // ~2). A larger gap means pixels desynced from _pageIndex
    // (remount/clamp); snap to one page before the target and
    // animate exactly that page instead of flying many.
    if ((target - startPage).abs() > 2.01 && _turnQueue.isEmpty) {
      final dir = target > startPage ? 1 : -1;
      startPage = (target - dir).toDouble();
      final position = _pageController.position;
      // ignore: deprecated_member_use
      position.jumpToWithoutSettling(
        startPage *
            position.viewportDimension *
            _pageController.viewportFraction,
      );
    }
    final distance = (target - startPage).abs();
    if (distance < 0.01) {
      _pendingTapTarget = null;
      _applyGlobalPage(target);
      _settleTurn();
      return;
    }
    final controller = AnimationController(vsync: this);
    _turnAnimController?.dispose();
    _turnAnimController = controller;
    final curved = CurvedAnimation(
      parent: controller,
      // Corner-drag release (1.0.24) passes ease-out: the page
      // is already moving with the finger and must not re-ease
      // from rest. Tap turns keep the tap curve.
      curve: curve ?? _turnCurve,
    );
    final pageAnimation = Tween<double>(
      begin: startPage,
      end: target.toDouble(),
    ).animate(curved);
    void tick() {
      if (!mounted ||
          _pendingTapTarget != target ||
          !_turnGate.isCurrent(generation)) {
        return;
      }
      if (!_pageController.hasClients) return;
      final position = _pageController.position;
      // Deprecated but load-bearing: jumpTo ends in goBallistic,
      // whose spring to the nearest page would fight (and, ticking
      // after this controller, overwrite) the animation offset.
      // ignore: deprecated_member_use
      position.jumpToWithoutSettling(
        pageAnimation.value *
            position.viewportDimension *
            _pageController.viewportFraction,
      );
    }

    pageAnimation.addListener(tick);
    try {
      // Rapid taps (1.0.19): queued credits / a tap burst drain
      // at 90ms per page so连击跟手不排队；a single tap keeps the
      // normal 250ms turn.
      final rapid = _turnQueue.isNotEmpty || _rapidTurnBurst;
      final baseMs = rapid ? 90 : _slideTurnDuration.inMilliseconds;
      await controller
          .animateTo(
            1,
            duration: Duration(
              // Per-page pace: a retarget spanning ~2 pages
              // takes ~2 rapid steps, never 2 pages in 90ms.
              milliseconds: (baseMs * distance).clamp(50, baseMs * 2).round(),
            ),
          )
          .orCancel;
      // Land exactly on the target page even if the last tick
      // was coalesced with the completion frame.
      tick();
    } on TickerCanceled {
      // Cancelled by a real drag/menu/selection/switch: the
      // canceller already synced or owns the pixels now.
    } finally {
      pageAnimation.removeListener(tick);
      if (identical(_turnAnimController, controller)) {
        _turnAnimController = null;
        curved.dispose();
        controller.dispose();
      }
      // Otherwise State.dispose already disposed the controller;
      // touching curved (which unregisters from the parent) after
      // that would trip ChangeNotifier's disposed assert.
    }
    // Stale generation (mode switch / cancel mid-flight): the
    // continuation discards itself, page index untouched.
    if (_pendingTapTarget == target &&
        mounted &&
        _turnGate.isCurrent(generation)) {
      _pendingTapTarget = null;
      _applyGlobalPage(target);
      _turnGate.settled(target);
    }
    // A retargeted turn (rapid-tap interrupt, 1.0.25) has
    // already replaced _turnSettled with its own completer;
    // completing that one here would settle the new turn early.
    if (identical(_turnSettled, settled)) {
      _settleTurn();
    } else if (!settled.isCompleted) {
      settled.complete();
    }
  }

  /// Applies a settled global page index (adopting a spliced
  /// neighbour chapter in vertical mode).
  void _applyGlobalPage(int globalPage) {
    if (_scrollWindowActive) {
      final located = _scrollLocate(globalPage);
      if (located != null) _adoptScrollEntry(located.$1, located.$2);
      return;
    }
    _applyPageIndex(globalPage);
  }

  void _settleTurn() {
    final settled = _turnSettled;
    _turnSettled = null;
    if (settled != null && !settled.isCompleted) settled.complete();
  }

  /// Abandons a tap animation (real drag, chapter switch,
  /// re-pagination, menu/selection opening). Stops the driving
  /// [AnimationController]; a mere tap-down hold never reaches
  /// here. With [syncPage], the logical page syncs to the page
  /// the viewport is nearest, so an interrupted turn never
  /// leaves _pageIndex on a page that was only a target. With
  /// [settlePixels] (menu/selection, not a drag — a drag owns
  /// the pixels from where they are) the offset also snaps to
  /// that nearest page instead of freezing mid-turn.
  void _cancelPageTurnAnimation({
    required bool syncPage,
    bool settlePixels = false,
    bool clearQueue = false,
  }) {
    final hadPending = _pendingTapTarget != null;
    _turnGate.bumpGeneration();
    if (clearQueue) _turnQueue.clear();
    _pendingTapTarget = null;
    _turnAnimController?.stop();
    _settleTurn();
    if (!syncPage || !hadPending || !mounted) return;
    if (!_pageController.hasClients || _pages.isEmpty) return;
    final total = _scrollWindowActive ? _scrollTotalPages : _pages.length;
    final nearest =
        (_controllerPage ?? _controllerTargetForLocal(_pageIndex).toDouble())
            .round()
            .clamp(0, total - 1);
    if (settlePixels) {
      final position = _pageController.position;
      // See tick(): no ballistic spring after an interrupted turn.
      // ignore: deprecated_member_use
      position.jumpToWithoutSettling(
        nearest * position.viewportDimension * _pageController.viewportFraction,
      );
    }
    _applyGlobalPage(nearest);
  }

  /// Every turn request adds one timestamped credit; a single
  /// drain loop spends credits in order, one settled page at a
  /// time. Taps during a chapter switch / turn animation only
  /// enqueue (1.0.6 ⑤), and queued credits expire (1.0.8): once
  /// the finger stops, the backlog is void instead of playing
  /// out page after page.
  bool _rapidTurnBurst = false;
  Duration? _lastTurnRequestWall;

  void _submitTurnIntent(
    int direction, {
    bool haptic = true,
    int? intentId,
    String source = 'intent',
  }) {
    if (_loading || direction == 0 || _pages.isEmpty) return;
    if (_turnGesturesBlocked || (_boundaryDragging && !_boundaryFinishing)) {
      return;
    }
    final nowWall = _gestureClock;
    _rapidTurnBurst =
        _lastTurnRequestWall != null &&
        nowWall - _lastTurnRequestWall! < const Duration(milliseconds: 300);
    _lastTurnRequestWall = nowWall;
    // Auto-turn and volume keys turn without buzzing every page.
    if (haptic) HapticFeedback.selectionClick();
    final dir = direction > 0 ? 1 : -1;
    // 1.0.28 single entry: convert to an absolute target once.
    // A duplicate delivery of the same intent id is dropped by
    // the gate; it can never become pending+1 a second time.
    final totalPages = _scrollWindowActive ? _scrollTotalPages : _pages.length;
    final intent = _turnGate.submit(
      intentId: intentId ?? ((++_intentSeq) << 2),
      direction: dir,
      settledPage: _controllerTargetForLocal(_pageIndex),
      pendingTarget: _pendingTapTarget,
      totalPages: totalPages,
      hasBacklog:
          _turnQueue.isNotEmpty ||
          _switchingChapter ||
          _turnFromSnapshot != null,
    );
    if (!intent.accepted) return;
    // Rapid-tap interrupt (1.0.25): a new tap during a tap-turn
    // animation retargets it immediately — current fractional
    // position continues to pending target + direction at the
    // rapid 90ms/page pace — instead of queueing behind the
    // running animation. No tap is dropped: the retargeted
    // page count includes every tap. Durations unchanged
    // (single 250ms, rapid 90ms/page in _animateToGlobalPage).
    final pending = _pendingTapTarget;
    if (pending != null && !_switchingChapter && _turnFromSnapshot == null) {
      final total = totalPages;
      final retarget = intent.target;
      if (retarget >= 0 && retarget < total) {
        _rapidTurnBurst = true;
        if (_turnMode == PageTurnMode.simulation && dir < 0) {
          _curlSlant = -1;
        }
        unawaited(_animateToGlobalPage(retarget));
        return;
      }
      // Retarget crosses the chapter edge: queue the crossing
      // and stop the running animation now so the drain loop
      // crosses immediately instead of after it settles. Apply
      // the pending target synchronously first — the drain loop
      // reads _pageIndex to decide the crossing, and the stopped
      // animation's finally would apply it a microtask too late
      // (the crossing credit then re-turned an early page).
      _pendingTapTarget = null;
      _applyGlobalPage(pending);
      // Sync the pixels to the applied page too: the stopped
      // animation may not have ticked yet (rapid retargets), and
      // the crossing transition / revert would otherwise start
      // from the pre-burst page while _pageIndex says otherwise.
      if (_pageController.hasClients) {
        final position = _pageController.position;
        // ignore: deprecated_member_use
        position.jumpToWithoutSettling(
          pending *
              position.viewportDimension *
              _pageController.viewportFraction,
        );
      }
      if (_turnQueue.length >= _maxQueuedTurns) _turnQueue.removeAt(0);
      _turnQueue.add((
        direction: dir,
        stamp: _tapClock.elapsed,
        // Absolute target from the gate (DS 1.0.29): drain
        // consumes exactly this page once, never re-derives
        // settled+direction at execution time.
        target: intent.target,
        epoch: _modeEpoch,
        chapter: _chapterIndex,
      ));
      _turnAnimController?.stop();
      unawaited(_drainQueuedTurns());
      return;
    }
    if (_turnFromSnapshot != null || _switchingChapter) {
      // Tap during a chapter transition: finish the transition
      // now (snapshot cleared in _runChapterTransition's cancel
      // path) and let the drain loop spend this credit at once.
      if (_turnQueue.length >= _maxQueuedTurns) _turnQueue.removeAt(0);
      _turnQueue.add((
        direction: dir,
        stamp: _tapClock.elapsed,
        target: intent.target,
        epoch: _modeEpoch,
        chapter: _chapterIndex,
      ));
      _chapterSlideController.stop();
      unawaited(_drainQueuedTurns());
      return;
    }
    if (_turnQueue.length >= _maxQueuedTurns) _turnQueue.removeAt(0);
    _turnQueue.add((
      direction: dir,
      stamp: _tapClock.elapsed,
      // Absolute target from the gate (DS 1.0.29): drain
      // consumes exactly this page once, never re-derives
      // settled+direction at execution time.
      target: intent.target,
      epoch: _modeEpoch,
      chapter: _chapterIndex,
    ));
    unawaited(_drainQueuedTurns());
  }

  /// Freshness gate (1.0.8): returns false when nothing may
  /// start now — the queue is empty, or the finger has stopped
  /// (no turn request arrived during the turn that just
  /// finished, i.e. the newest request predates that turn's
  /// start) and the whole backlog is void. The first credit
  /// after idle always passes: its own request is the newest
  /// and postdates any earlier turn's start.
  bool _pruneTurnQueue() {
    // 1.0.30 TTL: EVERY credit older than 900ms expires, any
    // queue length. The old rule kept the newest credit forever
    // (a single credit never expired), so a tap banked during a
    // long chapter fetch played out on landing long after the
    // finger stopped — and the drain wait loop never pruned at
    // all. Rapid taps drain at 90ms/page, so credits in an
    // actively draining burst stay well under the TTL.
    final now = _tapClock.elapsed;
    final before = _turnQueue.length;
    _turnQueue.removeWhere(
      (c) => now - c.stamp > const Duration(milliseconds: 900),
    );
    if (_turnQueue.length != before) {
      // Nothing left to consume the desired target: forget it
      // so the next intent bases on the settled page.
      if (_turnQueue.isEmpty && _pendingTapTarget == null) {
        _turnGate.clearDesiredTarget();
      }
    }
    return _turnQueue.isNotEmpty;
  }

  Future<void> _drainQueuedTurns() async {
    if (_drainingTurns) {
      // Lost-wakeup handoff (1.0.30): remember that a credit
      // arrived while this loop was alive; its finally restarts
      // the drain instead of stranding the credit until the
      // next tap plays both out together.
      _drainWakeRequested = true;
      return;
    }
    _drainingTurns = true;
    _drainWakeRequested = false;
    final token = ++_drainToken;
    final drainEpoch = _modeEpoch;
    var generation = _turnGate.generation;
    try {
      while (_turnQueue.isNotEmpty &&
          mounted &&
          !_loading &&
          _turnGate.isCurrent(generation)) {
        if (_turnGesturesBlocked) {
          _turnQueue.clear();
          _turnGate.clearDesiredTarget();
          break;
        }
        if (_switchingChapter || _boundaryDragging) {
          // Prune INSIDE the wait (1.0.30): credits banked
          // through a long fetch expire instead of playing out
          // on landing.
          if (!_pruneTurnQueue()) break;
          await Future<void>.delayed(const Duration(milliseconds: 16));
          continue;
        }
        if (_pages.isEmpty) break;
        if (!_pruneTurnQueue()) break;
        // Cross-chapter credits are NOT relativised one by one
        // (1.0.30): of the credits submitted against an older
        // chapter only the newest survives, converting once to
        // a single step from the landing page. The rest are
        // dropped — with desiredTarget as the gate base their
        // absolute targets already counted the taps, so
        // converting each would double-count them.
        if (_turnQueue.first.chapter != _chapterIndex) {
          final stale = _turnQueue
              .where((c) => c.chapter != _chapterIndex)
              .toList();
          if (stale.length > 1) {
            _turnQueue.removeWhere(
              (c) => c.chapter != _chapterIndex && !identical(c, stale.last),
            );
          }
        }
        final credit = _turnQueue.removeAt(0);
        if (credit.epoch != _modeEpoch) continue;
        final direction = credit.direction;
        if (_turnMode == PageTurnMode.simulation && direction < 0) {
          // Backward always unrolls from the top-left (1.0.24),
          // including auto/volume turns with no grab zone. The
          // previous turn has settled on an integer here, so
          // re-aiming cannot snap the fold.
          _curlSlant = -1;
        }
        if (_scrollWindowActive) {
          // Absolute global target saved at submit time.
          final global = credit.target;
          if (global >= 0 && global < _scrollTotalPages) {
            await _animateToGlobalPage(global);
            continue;
          }
        }
        // Chapter changed since submit (tap during transition):
        // the saved absolute page belongs to the old chapter, so
        // convert ONCE to a crossing step from the landing page
        // and consume it; never replay it as an old-chapter page
        // number inside the new chapter (跳好多页).
        final staleChapter = credit.chapter != _chapterIndex;
        final target = staleChapter ? _pageIndex + direction : credit.target;
        if (direction > 0) {
          if (target >= 0 && target < _pages.length) {
            await _animateToReaderPage(target);
          } else if (_chapterIndex + 1 >= _metas.length) {
            _turnQueue.clear();
            _turnGate.clearDesiredTarget();
            _toast(_finished ? '全书已读完。去书架挑下一本吧。' : '已经是最后一页了');
            break;
          } else {
            await _goToChapter(
              _chapterIndex + 1,
              landing: const _ChapterLanding.firstPage(),
              resetTurnQueue: false,
            );
            // Chapter switch bumps gen; queued credits were kept
            // deliberately, adopt the new generation. The
            // desired target named an old-chapter page: forget
            // it so the next intent bases on the landing page
            // (surviving credits keep their absolute targets).
            generation = _turnGate.generation;
            _turnGate.clearDesiredTarget();
          }
        } else {
          if (target >= 0 && target < _pages.length) {
            await _animateToReaderPage(target);
          } else if (_chapterIndex <= 0) {
            _turnQueue.clear();
            _turnGate.clearDesiredTarget();
            _toast('已经是第一页了');
            break;
          } else {
            await _goToChapter(
              _chapterIndex - 1,
              landing: const _ChapterLanding.lastPage(),
              resetTurnQueue: false,
            );
            generation = _turnGate.generation;
            _turnGate.clearDesiredTarget();
          }
        }
        if (staleChapter) {
          // The converted step settled on a page the old
          // desired target never named.
          _turnGate.clearDesiredTarget();
        }
      }
    } finally {
      if (token == _drainToken) _drainingTurns = false;
      // Restart when credits remain AND this loop could not
      // have consumed them: a wake arrived during the loop, or
      // the epoch/generation moved under it (mode switch). The
      // old condition required epoch/generation to MATCH, which
      // is exactly when the loop would already have drained
      // everything — stranded credits waited for the next tap.
      if (_turnQueue.isNotEmpty &&
          mounted &&
          !_loading &&
          _pages.isNotEmpty &&
          (_drainWakeRequested ||
              drainEpoch != _modeEpoch ||
              !_turnGate.isCurrent(generation))) {
        unawaited(_drainQueuedTurns());
      }
    }
  }

  /// Atomic chapter switch (1.0.6 ④⑤⑨⑩⑪):
  /// 1. fetch + pre-paginate the incoming chapter off-screen (the
  ///    outgoing page stays fully visible and consistent meanwhile);
  /// 2. position the controller on the landing page BEFORE revealing;
  /// 3. apply chapter/blocks/pages/page/anchor in one setState, with
  ///    the outgoing snapshot layered for the mode's transition.
  /// A failed load leaves the reader exactly where it was. The
  /// landing comes from [landing] alone — never from history.
  Future<void> _goToChapter(
    int index, {
    _ChapterLanding landing = const _ChapterLanding.firstPage(),
    bool resetTurnQueue = true,

    /// Menu chapter controls (上一章/下一章/章节滑条） keep the menu up
    /// after landing; directory/search/bookmark jumps close it.
    bool keepChrome = false,

    /// Finger displacement already travelled when a boundary drag
    /// commits (0..1 of the transition). The transition
    /// continues from here instead of restarting at zero — the
    /// restart was half of the cross-chapter 顿挫 (1.0.7).
    double transitionStart = 0,

    /// Directory/search/bookmark/highlight jumps land directly
    /// with no page-turn animation (user feedback, 1.0.18): the
    /// drawer exit animation still runs, the chapter itself
    /// must not slide/cover/scroll in. Tap/swipe crossings and
    /// menu prev/next keep the turn animation.
    bool directJump = false,
  }) async {
    if (index < 0) {
      _toast('已经是第一页了');
      return;
    }
    if (index >= _metas.length) {
      _toast(_finished ? '全书已读完。去书架挑下一本吧。' : '已经是最后一页了');
      return;
    }
    // The desired target names a page of the outgoing chapter
    // (1.0.30 gate base); forget it so intents submitted during
    // / after the switch base on the landing page. Queued
    // credits keep their own absolute targets.
    _turnGate.clearDesiredTarget();
    if (_switchingChapter) {
      // Latest intent wins; executed when the current switch settles.
      // 占位页标题同步切到最新目标，旧加载结果由 generation 丢弃。
      _pendingChapterNav = (
        index: index,
        landing: landing,
        directJump: directJump,
      );
      setState(() {
        _pendingChapterIndex = index;
        _pendingChapterError = null;
        if (directJump || keepChrome) _pendingChapterVisible = true;
      });
      return;
    }
    // Vertical long scroll (1.0.21): a chapter already spliced
    // into the window is reached by scrolling/jumping within it —
    // tap and menu chapter changes keep working, no transition
    // layer, and the neighbour beyond it loads ahead.
    if (_scrollWindowActive) {
      final entry = _scrollEntryFor(index);
      if (entry != null) {
        _flushProgress();
        if (resetTurnQueue) _turnQueue.clear();
        if (!keepChrome && _chromeVisible) {
          setState(() => _chromeVisible = false);
        }
        final local = landing.pageIn(entry.pages);
        final global = _scrollGlobalPage(index, local)!;
        if (directJump || _turnMode == PageTurnMode.none) {
          if (_pageController.hasClients) {
            final token = ++_pageJumpGeneration;
            _programmaticPageJump = true;
            _pageController.jumpToPage(global);
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (token == _pageJumpGeneration) {
                _programmaticPageJump = false;
              }
            });
          }
          _adoptScrollEntry(entry, local);
        } else {
          await _animateToGlobalPage(global);
        }
        _schedulePersist();
        return;
      }
    }
    _flushProgress();
    unawaited(HapticFeedback.lightImpact());
    final generation = ++_navGeneration;
    final direction = index > _chapterIndex
        ? 1
        : index < _chapterIndex
        ? -1
        : (landing.kind == _LandingKind.lastPage ? -1 : 1);
    final snapshot = _snapshotCurrentPage();
    _chapterSlideDirection = direction;
    _pendingChapterTimer?.cancel();
    final showPlaceholderNow =
        (directJump || keepChrome) && transitionStart <= 0;
    if (!showPlaceholderNow && transitionStart <= 0) {
      _pendingChapterTimer = Timer(const Duration(milliseconds: 140), () {
        if (mounted &&
            _switchingChapter &&
            _pendingChapterIndex == index &&
            !_pendingChapterVisible) {
          setState(() => _pendingChapterVisible = true);
        }
      });
    }
    setState(() {
      _switchingChapter = true;
      _pendingChapterIndex = index;
      _pendingChapterError = null;
      _pendingChapterVisible = showPlaceholderNow;
      _cancelPageTurnAnimation(syncPage: false);
      _chapterSlideController.stop();
      _turnFromSnapshot = null;
      if (resetTurnQueue) _turnQueue.clear();
    });
    try {
      final fetched = await _fetchChapterData(index);
      if (!mounted || generation != _navGeneration) return;
      final layout = _lastLayout;
      List<ReaderPage>? pages;
      int? target;
      if (layout != null) {
        // Large incoming chapter: chunked measure while the
        // outgoing page stays up (1.0.16); small chapters keep
        // the synchronous path. A superseded switch drops out
        // exactly like the fetch check above.
        pages = _chapterIsLarge(fetched.loaded.blocks)
            ? await _paginateChapterChunked(
                index,
                fetched.row.id,
                fetched.loaded.blocks,
                layout.contentWidth,
                layout.contentHeight,
                isCancelled: () => !mounted || generation != _navGeneration,
              )
            : _paginateChapter(
                index,
                fetched.row.id,
                fetched.loaded.blocks,
                layout.contentWidth,
                layout.contentHeight,
              );
        if (!mounted || generation != _navGeneration) return;
        if (pages != null) target = landing.pageIn(pages);
      }
      // Slide layers the outgoing snapshot for the transition; a
      // same-page re-landing does not animate.
      final animate =
          !directJump &&
          _turnMode != PageTurnMode.none &&
          snapshot != null &&
          !(index == _chapterIndex && target == _pageIndex);
      // Boundary commit (1.0.25): the displacement kept moving
      // during the fetch (_continueBoundaryDisp); the transition
      // takes over at the fraction actually reached, not the
      // release fraction, so there is no freeze or rewind.
      var effectiveStart = transitionStart;
      if (transitionStart > 0 && _boundaryDragging) {
        final w = _verticalTurn
            ? (_lastLayout?.height ?? 0)
            : (_lastLayout?.width ?? 0);
        if (w > 0) {
          effectiveStart = (_boundaryDispPx.value / w).clamp(
            transitionStart,
            0.98,
          );
        }
      }
      // Position the controller on the landing page before the new
      // chapter is revealed: no frame ever shows the incoming
      // chapter's first page on a backward crossing (④).
      var landingClamped = false;
      if (target != null && _pageController.hasClients) {
        final token = ++_pageJumpGeneration;
        _programmaticPageJump = true;
        _pageController.jumpToPage(target);
        landingClamped =
            (_controllerPage ?? target.toDouble()) != target.toDouble();
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (token == _pageJumpGeneration) _programmaticPageJump = false;
        });
      }
      setState(() {
        _chapterIndex = index;
        _scrollEntries.clear();
        _applyFetchedChapter(fetched);
        if (pages != null && target != null) {
          _pages = pages;
          _pageIndex = target;
          _paginatedSignature = _paginationSignature(
            index,
            fetched.row.id,
            layout!.contentWidth,
            layout.contentHeight,
          );
          _lastPaginationSettingsKey = _paginationSettingsKey();
          _lastPaginationSizeKey =
              '${layout.contentWidth.toStringAsFixed(2)}x'
              '${layout.contentHeight.toStringAsFixed(2)}';
          _lastPaginationChapterKey =
              '${widget.book.id}|$index|'
              '${fetched.row.id}';
          _pendingLanding = null;
        } else {
          _pages = const [];
          _pageIndex = 0;
          _paginatedSignature = null;
          _pendingLanding = landing;
        }
        if (landing.kind == _LandingKind.anchor) {
          _anchorBlock = landing.block;
          _anchorOffset = landing.offset;
        } else if (pages != null && target != null) {
          _anchorBlock = pages[target].startBlockIndex;
          _anchorOffset = pages[target].startOffset;
        } else {
          _anchorBlock = 0;
          _anchorOffset = 0;
        }
        _setSelection(null, rebuild: false);
        // Landing from directory/search/bookmark: clean page, menu
        // closed (it was open behind the sheet). Menu chapter
        // controls keep it open instead.
        if (!keepChrome) _chromeVisible = false;
        _recalculatePercent();
        _switchingChapter = false;
        _pendingChapterTimer?.cancel();
        _pendingChapterIndex = null;
        _pendingChapterError = null;
        _pendingChapterVisible = false;
        if (animate) {
          _turnFromSnapshot = snapshot;
          _chapterSlideController.value = effectiveStart.clamp(0.0, 0.98);
        }
        // Cover the base with the landing snapshot until the
        // post-frame jump confirms the pixels: a boundary commit
        // (the layer sits exactly where the drag layers were) and
        // a tap crossing whose pre-reveal jump was clamped by the
        // outgoing chapter's extent (backward into a longer
        // chapter) would otherwise paint a wrong incoming page in
        // the revealed strip for one frame (1.0.8 flicker audit).
        // Backward simulation (1.0.24) curls the incoming page
        // itself (double-drawn front+back), which the live
        // PageView cannot do: it needs the incoming snapshot for
        // the whole transition, not only when the landing jump
        // was clamped. Forward simulation curls the outgoing
        // snapshot and reveals the base, so it needs no extra.
        if ((transitionStart > 0 ||
                landingClamped ||
                (animate &&
                    _turnMode == PageTurnMode.simulation &&
                    direction < 0)) &&
            pages != null &&
            target != null) {
          _transitionIncoming =
              _boundaryIncoming ??
              _snapshotOf(
                pages: pages,
                blocks: fetched.loaded.blocks,
                assets: fetched.loaded.assets,
                pageIndex: target,
                chapterTitle: _titleAt(index),
                backgroundBytes: fetched.backgroundBytes,
                backgroundSvgText: fetched.backgroundSvgText,
                percent: _percentForPage(target),
                highlights: fetched.highlights,
              );
        }
        _clearBoundaryDrag(rebuild: false);
      });
      _applySystemBars();
      _schedulePersist();
      if (target != null) {
        // The pre-reveal jumpToPage can be clamped by the outgoing
        // chapter's extent (landing beyond its last page); layout
        // then corrects pixels silently without notifying listeners,
        // leaving chrome/transforms stale. Re-jump once the new
        // itemCount is laid out so every listener sees the landing.
        final landingTarget = target;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || generation != _navGeneration) return;
          if (!_pageController.hasClients) return;
          if ((_controllerPage ?? -1) == landingTarget.toDouble()) {
            // Pixels were silently corrected; a same-page jump does
            // not notify, so rebuild once to refresh chrome/transforms
            // that still hold the clamped value.
            if (mounted) setState(() {});
            return;
          }
          final token = ++_pageJumpGeneration;
          _programmaticPageJump = true;
          _pageController.jumpToPage(landingTarget);
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (token == _pageJumpGeneration) {
              _programmaticPageJump = false;
            }
          });
        });
      }
      if (animate) {
        await _runChapterTransition(generation, snapshot, effectiveStart);
      }
    } catch (error) {
      if (!mounted || generation != _navGeneration) return;
      _pendingChapterTimer?.cancel();
      final message = '这一章打不开，真实错误：$error';
      setState(() {
        _switchingChapter = false;
        _turnFromSnapshot = null;
        if (_pendingChapterVisible && _pendingChapterIndex == index) {
          // 占位页原位报错：重试/返回都在这一页，不跳回旧页。
          _pendingChapterError = message;
        } else {
          _pendingChapterIndex = null;
          _pendingChapterVisible = false;
        }
      });
      if (_boundaryDragging) unawaited(_revertBoundaryDrag());
      if (_pendingChapterError == null) _toast(message);
    } finally {
      if (mounted && generation == _navGeneration) {
        final pending = _pendingChapterNav;
        _pendingChapterNav = null;
        if (pending != null && !_switchingChapter) {
          unawaited(
            _goToChapter(
              pending.index,
              landing: pending.landing,
              directJump: pending.directJump,
            ),
          );
        }
      }
    }
  }

  Future<void> _runChapterTransition(
    int generation,
    _ReaderChapterSnapshot snapshot,
    double start,
  ) async {
    const full = _slideTurnDuration;
    // Floor 40ms (1.0.25): a boundary commit whose displacement
    // already continued to ~full during the fetch must not
    // spend a fixed 80ms crawling the last few percent.
    final remaining = (full.inMilliseconds * (1 - start.clamp(0.0, 1.0)))
        .clamp(40, full.inMilliseconds)
        .round();
    if (_transitionIncoming != null && _turnMode != PageTurnMode.simulation) {
      // One frame at the finger displacement while the post-frame
      // landing jump corrects the PageView pixels; then the base
      // (now on the landing page) takes over seamlessly.
      // Simulation keeps the snapshot for the whole curl
      // (1.0.24): backward it IS the curling page, forward it is
      // the revealed page — swapping to the base mid-curl would
      // risk a one-frame page change under the fold.
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted || generation != _navGeneration) return;
      setState(() => _transitionIncoming = null);
    }
    try {
      await _chapterSlideController
          .animateTo(
            1,
            duration: Duration(milliseconds: remaining),
            // Tap cross-chapter (start 0) matches the in-chapter
            // tap curve; a boundary-drag commit (start > 0) is
            // already moving with the finger and continues on an
            // ease-out instead of re-easing from rest (1.0.14).
            curve: start > 0 ? _easeOutTurnCurve : _turnCurve,
          )
          .orCancel;
    } on TickerCanceled {
      // Interrupted by a rapid tap (1.0.25) or superseded: if
      // this snapshot is still layered, drop it — the base is
      // already the landing page, so clearing lands exactly.
      if (mounted &&
          generation == _navGeneration &&
          _turnFromSnapshot == snapshot) {
        setState(() {
          _turnFromSnapshot = null;
          _transitionIncoming = null;
        });
      }
      return;
    }
    if (mounted &&
        generation == _navGeneration &&
        _turnFromSnapshot == snapshot) {
      setState(() {
        _turnFromSnapshot = null;
        _transitionIncoming = null;
      });
    }
  }

  void _onLinkTap(InlineStyle style, int start, int end) {
    _lastLinkTapFrame = _gestureClock;
    unawaited(_handleLink(style));
  }

  int? _chapterIndexForLinkPath(String path) {
    if (path.isEmpty) return _chapterIndex;
    var normalized = path;
    try {
      normalized = Uri.decodeFull(path);
    } catch (_) {
      // Keep the raw path; matching below is best-effort.
    }
    normalized = normalized.replaceAll('\\', '/');
    while (normalized.startsWith('./')) {
      normalized = normalized.substring(2);
    }
    if (normalized.startsWith('/')) normalized = normalized.substring(1);
    for (var i = 0; i < _metas.length; i++) {
      final locator = _metas[i].locator;
      if (locator == null) continue;
      if (locator == normalized ||
          locator.endsWith('/$normalized') ||
          normalized.endsWith('/$locator')) {
        return i;
      }
    }
    final base = normalized.split('/').last;
    final byBase = <int>[
      for (var i = 0; i < _metas.length; i++)
        if ((_metas[i].locator ?? '').split('/').last == base) i,
    ];
    return byBase.length == 1 ? byBase.single : null;
  }

  int _anchorBlockIndex(List<ContentBlock> blocks, String? anchor) {
    if (anchor != null && anchor.isNotEmpty) {
      final index = blocks.indexWhere((b) => b.anchorId == anchor);
      if (index >= 0) return index;
    }
    return 0;
  }

  /// 正文 HTML 区域（batch252）：占位框点开抽屉渲染扩展
  /// HTML，桥接点击同其它页面（button.tap/openUrl/toast/copy）。
  Future<void> _showHtmlBlock(ExtensionHtmlBlock block) async {
    final ctx = await _tocStore.extensionContextForBook(widget.book.id);
    if (!mounted || ctx == null) return;
    await showMoliSheet<void>(
      context: context,
      builder: (sheetContext) => SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
          child: ExtensionHtmlArea(
            block: block,
            store: _tocStore,
            extension: ctx.ext,
            place: 'reader.content',
            item: ctx.item,
            chapter: ctx.chapter,
          ),
        ),
      ),
    );
  }

  Future<void> _handleLink(InlineStyle style) async {
    final href = style.linkHref;
    if (href == null || href.isEmpty) return;
    if (style.linkKind == htmlBlockLinkKind) {
      final block = htmlBlockFromHref(href);
      if (block != null) await _showHtmlBlock(block);
      return;
    }
    if (style.linkKind == paragraphCommentLinkKind ||
        style.linkKind == commentBoxLinkKind) {
      final ref = paragraphCommentRefFromHref(href);
      if (ref != null) await _showParagraphComments(ref);
      return;
    }
    final lower = href.toLowerCase();
    final external =
        style.linkKind == 'external' ||
        lower.startsWith('http://') ||
        lower.startsWith('https://') ||
        lower.startsWith('mailto:') ||
        lower.startsWith('tel:');
    if (external) {
      await _confirmExternalLink(href);
      return;
    }
    final hash = href.indexOf('#');
    final path = hash < 0 ? href : href.substring(0, hash);
    var anchor = hash < 0 ? null : href.substring(hash + 1);
    if (anchor != null) {
      try {
        anchor = Uri.decodeComponent(anchor);
      } catch (_) {
        // Keep the raw fragment.
      }
    }
    final targetChapter = _chapterIndexForLinkPath(path);
    if (targetChapter == null) {
      _toast('找不到链接指向的章节');
      return;
    }
    if (style.linkKind == 'footnote') {
      await _showFootnote(targetChapter, anchor);
      return;
    }
    if (targetChapter == _chapterIndex) {
      final blockIndex = _anchorBlockIndex(_blocks, anchor);
      if (anchor != null &&
          anchor.isNotEmpty &&
          _blocks.every((b) => b.anchorId != anchor)) {
        _toast('找不到链接指向的位置');
        return;
      }
      _jumpToReaderPage(findPageForAnchor(_pages, blockIndex, 0));
      return;
    }
    // Probe the target chapter for the anchor, then navigate; the chapter
    // load itself reuses the lazy-EPUB cache / database row.
    var blockIndex = 0;
    try {
      final row = await _chapterRowFor(targetChapter);
      if (row != null) {
        final loaded = await _loadChapterFor(row);
        blockIndex = _anchorBlockIndex(loaded.blocks, anchor);
      }
    } catch (_) {
      // Navigation below surfaces any real load error.
    }
    if (!mounted) return;
    await _goToChapter(
      targetChapter,
      landing: _ChapterLanding.anchor(blockIndex, 0),
      directJump: true,
    );
  }

  /// 段评气泡点击：打开方式尊重扩展。评论列表走原生抽屉，
  /// 只有扩展显式 openUrl 才进内置浏览器；提示/复制/不打开
  /// 也按扩展返回执行，普通 url 不触发跳转。
  Future<void> _showParagraphComments(ParagraphCommentRef ref) async {
    final locator = _chapterIndex >= 0 && _chapterIndex < _metas.length
        ? _metas[_chapterIndex].locator
        : null;
    if (locator == null || locator.isEmpty) {
      _toast(ref.isCommentBox ? '本章没有评论来源' : '本章没有段评来源');
      return;
    }
    final future = ExtensionStore(widget.repository)
        .fetchParagraphComments(widget.book.id, locator, ref);
    var actionHandled = false;
    await showMoliSheet<void>(
      context: _readerContext,
      builder: (sheetContext) {
        return SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(0, 4, 0, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // 抽屉内容由扩展控制时软件只给容器，不套标题。
                if (ref.openMode != ParagraphCommentOpenMode.drawer)
                  SheetHeading(
                    title: ref.isCommentBox
                        ? '${ref.title ?? '评论'}'
                              '${ref.count > 0 ? ' ${formatParagraphCommentCount(ref.count)}' : ''}'
                        : '段评 ${formatParagraphCommentCount(ref.count)}',
                  ),
                Flexible(
                  child: FutureBuilder<ParagraphCommentResult>(
                    future: future,
                    builder: (context, snapshot) {
                      if (snapshot.connectionState != ConnectionState.done) {
                        return const Padding(
                          padding: EdgeInsets.symmetric(vertical: 36),
                          child: Center(child: MoliPageSpinner()),
                        );
                      }
                      if (snapshot.hasError) {
                        return Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: MoliSpace.sheetInset,
                            vertical: 24,
                          ),
                          child: Text('${snapshot.error}'),
                        );
                      }
                      final result = snapshot.data!;
                      // 段评/短评网页抽屉内打开（batch177），不跳整页。
                      final isDrawerPage =
                          result.openInDrawer &&
                          ((result.openUrl != null &&
                                  result.openUrl!.isNotEmpty) ||
                              (result.drawerHtml != null &&
                                  result.drawerHtml!.isNotEmpty));
                      final shouldLeaveSheet =
                          (result.openUrl != null && !isDrawerPage) ||
                          (result.comments.isEmpty && !isDrawerPage);
                      if (!actionHandled &&
                          (shouldLeaveSheet ||
                              result.copyText != null ||
                              result.message != null)) {
                        actionHandled = true;
                        WidgetsBinding.instance.addPostFrameCallback((_) async {
                          if (!sheetContext.mounted) return;
                          String? copied;
                          if (result.copyText != null) {
                            copied = await applyExtensionCopyAction({
                              'copyText': result.copyText,
                            });
                          }
                          if (!sheetContext.mounted) return;
                          if (shouldLeaveSheet) {
                            Navigator.of(sheetContext).pop();
                          }
                          if (!mounted) return;
                          if (result.message != null &&
                              result.message!.isNotEmpty) {
                            _toast(result.message!);
                          } else if (copied != null) {
                            _toast('已复制');
                          } else if (shouldLeaveSheet &&
                              result.openUrl == null &&
                              !result.handled) {
                            _toast(ref.isCommentBox ? '暂无评论' : '暂无段评');
                          }
                          if (result.openUrl != null && !isDrawerPage) {
                            await openExtensionUrl(
                              _readerContext,
                              ExtensionOpenUrlRequest(
                                url: result.openUrl!,
                                cookies: result.cookies,
                              ),
                              baseUrl: result.baseUrl,
                            );
                          }
                        });
                      }
                      if (shouldLeaveSheet) {
                        return const Padding(
                          padding: EdgeInsets.symmetric(vertical: 36),
                          child: Center(child: MoliPageSpinner()),
                        );
                      }
                      if (isDrawerPage) {
                        final uri = result.openUrl == null
                            ? null
                            : resolveExtensionOpenUrl(
                                result.openUrl!,
                                baseUrl: result.baseUrl,
                              );
                        return SizedBox(
                          height: MediaQuery.sizeOf(context).height * 0.72,
                          child: uri == null && result.drawerHtml == null
                              ? Center(child: Text('网址无效：${result.openUrl}'))
                              : EmbeddedWebPage(
                                  url: uri?.toString(),
                                  cookies: result.cookies,
                                  html: result.drawerHtml,
                                ),
                        );
                      }
                      if (result.comments.isEmpty) {
                        return Padding(
                          padding: const EdgeInsets.symmetric(vertical: 36),
                          child: Center(
                            child: Text(ref.isCommentBox ? '暂无评论' : '暂无段评'),
                          ),
                        );
                      }
                      return SizedBox(
                        height: MediaQuery.sizeOf(context).height * 0.72,
                        child: ParagraphCommentList(
                          initial: result,
                          onLoadMore: (cursor, page) =>
                              ExtensionStore(widget.repository)
                                  .fetchParagraphComments(
                                    widget.book.id,
                                    locator,
                                    ref,
                                    cursor: cursor,
                                    page: page,
                                  ),
                          onLoadReplies: (comment, cursor, page) =>
                              ExtensionStore(widget.repository)
                                  .fetchParagraphReplies(
                                    widget.book.id,
                                    locator,
                                    comment,
                                    cursor: cursor,
                                    page: page,
                                  ),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Future<void> _confirmExternalLink(String href) async {
    if (!mounted) return;
    final copy = await showMoliDialog<bool>(
      context: _readerContext,
      builder: (dialogContext) => AlertDialog(
        title: const Text('外部链接'),
        content: Text('$href'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('复制链接'),
          ),
        ],
      ),
    );
    if (copy == true) {
      // Do not block the confirmation on the platform clipboard channel.
      unawaited(
        Clipboard.setData(ClipboardData(text: href)).catchError((_) {}),
      );
      if (mounted) _toast('链接已复制');
    }
  }

  /// Footnote/endnote bodies in a bottom sheet; closing returns to the
  /// exact reading position (no navigation happens).
  Future<void> _showFootnote(int chapterIndex, String? anchor) async {
    List<ContentBlock> blocks;
    Map<int, Uint8List> assets;
    if (chapterIndex == _chapterIndex) {
      blocks = _blocks;
      assets = _assets;
    } else {
      try {
        final row = await _chapterRowFor(chapterIndex);
        if (row == null) throw StateError('missing chapter');
        final loaded = await _loadChapterFor(row);
        blocks = loaded.blocks;
        assets = loaded.assets;
      } catch (_) {
        if (mounted) _toast('脚注暂时打不开');
        return;
      }
    }
    if (!mounted) return;
    var start = -1;
    if (anchor != null && anchor.isNotEmpty) {
      start = blocks.indexWhere((b) => b.anchorId == anchor);
    }
    if (start < 0) {
      start = blocks.indexWhere((b) => b.isFootnote);
    }
    if (start < 0) {
      _toast('找不到这条脚注');
      return;
    }
    final noteBlocks = <ContentBlock>[blocks[start]];
    for (var i = start + 1; i < blocks.length; i++) {
      if (!blocks[i].isFootnote) break;
      noteBlocks.add(blocks[i]);
    }
    final palette = _displayPalette ?? _settings.palette;
    final styles = ReaderStyles(
      settings: _settings,
      palette: palette,
      fontFamilies: _fontFamilies,
    );
    await showMoliSheet<void>(
      context: _readerContext,
      builder: (sheetContext) {
        return SafeArea(
          top: false,
          child: Padding(
            // Vertical only: SheetHeading owns the horizontal
            // inset (MoliSpace.sheetInset); the body below pads
            // itself to the same left edge (1.0.9 alignment fix).
            padding: const EdgeInsets.fromLTRB(0, 4, 0, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const SheetHeading(overline: 'FOOTNOTE', title: '脚注'),
                Flexible(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.symmetric(
                      horizontal: MoliSpace.sheetInset,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (final block in noteBlocks)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 10),
                            child: _FootnoteBlockView(
                              block: block,
                              styles: styles,
                              palette: palette,
                              assets: assets,
                              onLinkTap: (linkStyle, _, _) {
                                Navigator.of(sheetContext).pop();
                                unawaited(_handleLink(linkStyle));
                              },
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  void _toast(String message) {
    if (!mounted) return;
    showMoliSnackBar(_readerContext, message);
  }

  /// A table's actions live behind a 400 ms long-press, which is not
  /// discoverable from the glyphs alone. Show one reader-local toast the
  /// first time a settled page actually contains a table, then persist
  /// that acknowledgement so it never nags on later opens or books.
  void _maybeScheduleTableHint() {
    if (_tableHintSeen || _tableHintScheduled || _pages.isEmpty) return;
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return;
    final page = _pages[_pageIndex.clamp(0, _pages.length - 1)];
    final hasTable = page.fragments.any((fragment) {
      if (fragment.blockIndex < 0 || fragment.blockIndex >= _blocks.length) {
        return false;
      }
      return _blocks[fragment.blockIndex].isTable;
    });
    if (!hasTable) return;
    _tableHintScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _disposed || _tableHintSeen) return;
      _tableHintSeen = true;
      unawaited(() async {
        try {
          await widget.repository.setSetting(_tableHintSeenKey, '1');
        } catch (_) {
          // A failed preference write must not turn a tip into an error;
          // the worst case is showing it again on the next launch.
        }
      }());
      _toast('长按表格可查看大图、保存为图片或复制文字');
    });
  }

  /// Tap state machine (1.0.3, direction continuity 1.0.4):
  /// * selection active -> tap only cancels the selection;
  /// * menu open -> tap only closes the menu (never turns a page);
  /// * side zones always turn the page and set the sequence direction;
  /// * centre zone summons the menu, always (1.0.34): a centre
  ///   tap right after a manual turn (swipe or tap, animation
  ///   still running or within the suppression window) is the
  ///   reader reaching for the menu — it must never turn
  ///   another page. The old rapid-sequence continuation made
  ///   手动翻页后点中间又翻一下. Side zones keep full rapid-tap
  ///   sensitivity; only the centre cell is turn-suppressed.
  void _handleTap(
    Offset local,
    double screenWidth, {
    ReaderTapIdentity? fallbackIdentity,
    bool fromFallback = false,
  }) {
    // Idempotent per physical tap (1.0.26, see ReaderTapDedup):
    // detector and raw-pointer fallback deliveries of the same
    // press claim the same pointer identity in either order, so
    // the second copy is dropped here — one tap, one page, even
    // on the first tap after a turn-mode switch remounts the
    // recognizers. Rapid taps carry distinct identities and the
    // interrupt-and-continue turn below is untouched.
    // 1.0.27: a fallback with no identity is a press whose
    // lifecycle was lost; the detector path owns that tap.
    // Processing it here as "untracked" turned one tap into two.
    // Production delivery is fallback-only (single source);
    // claimDetector remains for the dedup unit tests.
    final claimToken = fromFallback
        ? (fallbackIdentity == null
              ? null
              : _tapDedup.claimFallbackToken(fallbackIdentity))
        : _tapDedup.claimDetectorToken(local, stamp: _tapClock.elapsed);
    if (claimToken == null) return;
    if (_selectionActive) {
      _setSelection(null);
      return;
    }
    if (_chromeVisible) {
      _setChromeVisible(false);
      return;
    }
    final x = local.dx;
    // Monotonic stamps only: pointer-event time when it advances,
    // otherwise the gesture clock. (The old wall-clock fallback kept
    // suppressing the menu whenever real time between taps was
    // short even though the animation had long settled.)
    final now = _lastPointerUpStamp;
    final frameNow = _gestureClock;
    final stampDiff = (now != null && _lastTurnTapStamp != null)
        ? now - _lastTurnTapStamp!
        : null;
    final frameDiff = _lastTurnTapFrameStamp == null
        ? null
        : frameNow - _lastTurnTapFrameStamp!;
    // Menu suppression (1.0.6): only while a turn animation is
    // actually running (tap turn, chapter transition, queued
    // credits) or within [_rapidTapWindow] of the last tap-turn.
    // Once the animation settles, a centre tap summons the menu
    // immediately; a manual swipe clears the stamps (see
    // _onScrollNotification) so it never opens a suppression window.
    final fractionalPage = () {
      // Vertical long-scroll rests at fractional offsets by
      // design (1.0.25): that is not a running turn animation,
      // and treating it as one made a centre tap turn to the
      // next integer page (回正) instead of summoning the menu.
      if (_verticalTurn) return false;
      final page = _controllerPage;
      return page != null && (page - page.roundToDouble()).abs() > 0.01;
    }();
    final animationRunning =
        _turnAnimationActive ||
        _turnFromSnapshot != null ||
        _turnQueue.isNotEmpty ||
        _boundaryDragging ||
        fractionalPage ||
        _switchingChapter;
    final rapidSequence =
        animationRunning ||
        (stampDiff != null && stampDiff > Duration.zero
            ? stampDiff < _rapidTapWindow
            : frameDiff != null && frameDiff < _rapidTapWindow);
    void turn(int direction) {
      if (_turnMode == PageTurnMode.simulation && !animationRunning) {
        // Grab-zone slant (1.0.24): right-top/middle/bottom fold
        // at three discrete angles, backward unrolls from the
        // top-left. Latched while a turn is running so a rapid
        // tap on another zone cannot snap the fold mid-animation.
        final h = MediaQuery.sizeOf(context).height;
        _curlSlant = curlSlantForTurn(
          direction: direction,
          yFraction: h <= 0 ? 0.5 : local.dy / h,
        );
      }
      _lastTurnTapStamp = now;
      _lastTurnTapFrameStamp = frameNow;
      _submitTurnIntent(
        direction,
        intentId: (claimToken << 2) | 1,
        source: 'tap',
      );
    }

    // Nine-grid tap zones (1.0.19): 3x3, each cell mapped in
    // settings (default 左/中上上一页、正中菜单、右/中下下一页）.
    // A menu cell tapped mid rapid-sequence continues the turn
    // instead of summoning the menu (连点漂移防误触， 1.0.6).
    final height = MediaQuery.sizeOf(context).height;
    final col = x < screenWidth / 3
        ? 0
        : x > screenWidth * 2 / 3
        ? 2
        : 1;
    final row = local.dy < height / 3
        ? 0
        : local.dy > height * 2 / 3
        ? 2
        : 1;
    // Nine-grid default mapping only (1.0.20: customisation UI
    // and persistence removed per user; mapping itself kept).
    final action = defaultTapZones[row * 3 + col];
    switch (action) {
      case TapAction.prevPage:
        turn(-1);
      case TapAction.nextPage:
        turn(1);
      case TapAction.menu:
        {
          // 250-350ms click suppression (1.0.34): inside the
          // window after a manual turn the centre tap is
          // consumed by the menu alone; queued turn credits
          // are dropped so nothing flips after it either.
          if (rapidSequence) {
            _lastTurnTapStamp = null;
            _lastTurnTapFrameStamp = null;
          }
          // Prior side taps keep their queued credits and the
          // in-flight animation settles to its target behind
          // the menu; cancelling here ate rapid taps (1.0.34
          // acceptance). Centre adds no turn of its own.
          _setChromeVisible(true);
        }
      case TapAction.bookmark:
        unawaited(_toggleBookmark());
      case TapAction.night:
        _toggleNight();
      case TapAction.none:
        break;
    }
  }

  void _closeChrome() => _setChromeVisible(false);

  /// Scroll notifications drive menu-suppression hygiene and the
  /// chapter-boundary finger-follow drag. In-chapter swipe
  /// judgement is entirely the framework
  /// PageView/PageScrollPhysics (1.0.7).
  bool _onScrollNotification(ScrollNotification notification) {
    if (_turnGesturesBlocked) return false;
    if (notification.metrics.axis !=
        (_verticalTurn ? Axis.vertical : Axis.horizontal)) {
      return false;
    }
    if (notification is ScrollStartNotification &&
        notification.dragDetails != null) {
      // A manual swipe supersedes tap turns and queued credits, and
      // clears the rapid-tap stamps: once the swipe settles, a centre
      // tap summons the menu immediately (1.0.6).
      _turnQueue.clear();
      _manualSwipeActive = true;
      _lastTurnTapStamp = null;
      _lastTurnTapFrameStamp = null;
      _cancelPageTurnAnimation(syncPage: true);
      if (_boundaryDragging && _boundaryFinishing) {
        // Re-grabbed during the spring-back: resume the boundary
        // drag from the current displacement, no jump.
        _boundaryAnimController?.stop();
        _boundaryFinishing = false;
        _boundaryOverscrollPx = _boundaryDispPx.value + _boundaryInwardPx();
      }
    }
    if (notification is OverscrollNotification &&
        notification.dragDetails != null) {
      _onBoundaryOverscroll(notification);
    }
    if (notification is ScrollUpdateNotification &&
        notification.dragDetails != null) {
      if (_boundaryDragging) _updateBoundaryDisp();
      if (_turnMode == PageTurnMode.simulation && !_cornerDragActive) {
        // Re-aim the slant only as a drag leaves an integer
        // landing (fade ~0, no snap): backward drags unroll from
        // the top-left, forward drags take the grab zone of the
        // pointer-down height. Mid-interval reversals keep the
        // latched slant and retrace continuously (1.0.24).
        final page = _controllerPage;
        final deltaDx = notification.dragDetails!.delta.dx;
        if (page != null && curlSlantMayChange(page)) {
          final frac = page - page.floor();
          final h = _lastLayout?.height ?? 0;
          final downY = _tapPointerDownPos?.dy;
          if (deltaDx > 0 && frac > 0.98) {
            _curlSlant = -1;
          } else if (deltaDx < 0 && frac < 0.02 && downY != null && h > 0) {
            _curlSlant = curlSlantForGrabY(downY / h);
          }
        }
      }
    }
    if (notification is ScrollEndNotification) {
      // Only a manual swipe's end clears the rapid-tap stamps; a
      // tap-turn animation ending (ScrollEnd with no drag) must not
      // erase the stamp a following centre tap is judged by.
      if (_manualSwipeActive) {
        _manualSwipeActive = false;
        _lastTurnTapStamp = null;
        _lastTurnTapFrameStamp = null;
      }
      // Pointer-up normally finishes the boundary drag; this is the
      // fallback if that event was consumed elsewhere.
      if (_boundaryDragging &&
          !_boundaryFinishing &&
          _activePointerId == null) {
        unawaited(_finishBoundaryDrag(0));
      }
      // Settle: page index changes here, once (1.0.28).
      _applyObservedPageOnSettle();
      // Long-scroll window trim only once scrolling is idle.
      if (_verticalTurn) _trimScrollWindow();
    }
    return false;
  }

  /// Pixels the PageView has moved back into the chapter from the
  /// boundary edge (reversal during a boundary drag).
  double _boundaryInwardPx() {
    if (!_pageController.hasClients) return 0;
    final pos = _pageController.position;
    final inward = _boundaryDirection > 0
        ? pos.maxScrollExtent - pos.pixels
        : pos.pixels - pos.minScrollExtent;
    return inward.clamp(0.0, double.infinity);
  }

  void _updateBoundaryDisp() {
    final raw = math.max(0.0, _boundaryOverscrollPx - _boundaryInwardPx());
    final neighbour = _chapterIndex + _boundaryDirection;
    final hasNeighbour = neighbour >= 0 && neighbour < _metas.length;
    // At the book's edge there is no page to reveal: resist like a
    // rubber band instead of sliding the page into blank space.
    var disp = hasNeighbour ? raw : raw * 0.35;
    if (_turnMode == PageTurnMode.simulation && hasNeighbour) {
      // Curl progress q = disp/width saturates at 1 (page fully
      // turned); capping the displacement there keeps the
      // committing transition continuous instead of clamping
      // transitionStart back from past-the-end (1.0.24).
      final width = _lastLayout?.width ?? 0;
      if (width > 0) disp = math.min(disp, width);
    }
    _boundaryDispPx.value = disp;
  }

  /// Overscroll at a chapter edge: the neighbour page
  /// follows the finger 1:1 instead of the page stopping dead for
  /// 48dp and then restarting a transition from zero (1.0.7 阻隔感）.
  void _onBoundaryOverscroll(OverscrollNotification notification) {
    if (_switchingChapter || _turnFromSnapshot != null || _loading) return;
    if (_pages.isEmpty) return;
    final metrics = notification.metrics;
    final delta = _verticalTurn
        ? notification.dragDetails!.delta.dy
        : notification.dragDetails!.delta.dx;
    final atEnd = metrics.pixels >= metrics.maxScrollExtent - 0.5;
    final atStart = metrics.pixels <= metrics.minScrollExtent + 0.5;
    final int dir;
    if (delta < 0 && atEnd) {
      dir = 1;
    } else if (delta > 0 && atStart) {
      dir = -1;
    } else {
      return;
    }
    if (_verticalTurn) {
      // Spliced long scroll: overscroll at the window edge means
      // the neighbour chapter is not loaded yet (load it; the
      // extent grows under the finger and the same drag continues
      // into it) or the book edge (rubber-band below). A spliced
      // neighbour must never be revealed a second time.
      final neighbour = _chapterIndex + dir;
      if (neighbour >= 0 && neighbour < _metas.length) {
        if (_scrollEntryFor(neighbour) == null) {
          _ensureScrollNeighbours();
        }
        return;
      }
    }
    if (!_boundaryDragging || _boundaryDirection != dir) {
      if (_boundaryDragging && _boundaryOverscrollPx > 0) {
        // Reversing out the other edge of a single-page chapter:
        // unwind the current boundary first.
        _boundaryOverscrollPx = math.max(
          0,
          _boundaryOverscrollPx - delta.abs(),
        );
        _updateBoundaryDisp();
        return;
      }
      _beginBoundaryDrag(dir);
      setState(() {});
    }
    _boundaryOverscrollPx += delta.abs();
    _updateBoundaryDisp();
  }

  /// Starts a boundary finger-follow drag in [dir] (overscroll
  /// swipe or, 1.0.24, a long-press corner free drag at the
  /// chapter edge): neighbour snapshot for the revealed/curling
  /// layer, prewarm if it is not ready yet, and in simulation
  /// mode the curl slant/outgoing snapshot. Caller rebuilds.
  void _beginBoundaryDrag(int dir) {
    // A corner grab during the recoil spring-back takes over
    // the displacement; the recoil must not fight the finger.
    _boundaryAnimController?.stop();
    _boundaryDragging = true;
    _boundaryFinishing = false;
    _boundaryDirection = dir;
    _boundaryOverscrollPx = 0;
    _boundaryDispPx.value = 0;
    _boundaryIncoming = _neighbourSnapshot(_chapterIndex + dir);
    if (_turnMode == PageTurnMode.simulation) {
      // Backward boundary curl unrolls from the top-left
      // (1.0.24); forward keeps the grab-zone slant latched at
      // pointer-down / corner grab. The forward curling page is
      // a snapshot (double-drawn), captured once at the edge.
      if (dir < 0 && !_cornerDragActive) _curlSlant = -1;
      _boundaryOutgoing = dir > 0 ? _snapshotCurrentPage() : null;
    }
    if (_boundaryIncoming == null &&
        _chapterIndex + dir >= 0 &&
        _chapterIndex + dir < _metas.length &&
        _lastLayout != null) {
      _prewarmChapter(
        context,
        _lastLayout!,
        _chapterIndex + dir,
        fromStart: dir > 0,
      );
    }
  }

  void _clearBoundaryDrag({bool rebuild = true}) {
    _boundaryAnimController?.stop();
    _boundaryDragging = false;
    _boundaryFinishing = false;
    _boundaryDirection = 0;
    _boundaryOverscrollPx = 0;
    _boundaryDispPx.value = 0;
    _boundaryIncoming = null;
    _boundaryOutgoing = null;
    if (rebuild && mounted) setState(() {});
  }

  /// Release decision for a boundary drag (boundaryDragCommits,
  /// aligned with in-chapter PageScrollPhysics judgement).
  /// Committing continues the chapter transition from the
  /// finger displacement.
  Future<void> _finishBoundaryDrag(
    double outwardSpeed, {
    bool? forceCommit,
  }) async {
    if (!_boundaryDragging || _boundaryFinishing) return;
    final width = _verticalTurn
        ? (_lastLayout?.height ?? 0)
        : (_lastLayout?.width ?? 0);
    final disp = _boundaryDispPx.value;
    final dir = _boundaryDirection;
    final neighbour = _chapterIndex + dir;
    final hasNeighbour = neighbour >= 0 && neighbour < _metas.length;
    // forceCommit (1.0.24): the corner free drag already judged
    // progress/velocity in curl terms (q>=0.30 or fling), whose
    // threshold differs from the swipe's 18% displacement.
    final commit =
        hasNeighbour &&
        width > 0 &&
        (forceCommit ??
            boundaryDragCommits(
              disp: disp,
              width: width,
              outwardSpeed: outwardSpeed,
            ));
    if (commit) {
      _boundaryFinishing = true;
      // Keep the displacement moving while the chapter fetch /
      // pagination runs (1.0.25): the boundary layers already
      // paint the incoming page, so continuing disp -> width
      // is the same transition the chapter switch then takes
      // over at whatever fraction it has reached. Freezing at
      // the release displacement for the async fetch read as
      // damping. Velocity-aware: a hard fling finishes sooner.
      _continueBoundaryDisp(width, outwardSpeed);
      await _goToChapter(
        neighbour,
        landing: dir > 0
            ? const _ChapterLanding.firstPage()
            : const _ChapterLanding.lastPage(),
        resetTurnQueue: false,
        transitionStart: (disp / width).clamp(0.0, 0.95),
      );
      // Success clears the boundary inside the atomic switch; a
      // failed load reverts in _goToChapter's catch.
      return;
    }
    if (!hasNeighbour && disp > 20) {
      _toast(
        dir > 0 ? (_finished ? '全书已读完。去书架挑下一本吧。' : '已经是最后一页了') : '已经是第一页了',
      );
    }
    await _revertBoundaryDrag();
  }

  /// Animates the boundary displacement to a full page while a
  /// committed chapter switch loads (1.0.25). Stopped by
  /// _clearBoundaryDrag inside the atomic switch, which reads
  /// the reached fraction as the transition start.
  void _continueBoundaryDisp(double width, double outwardSpeed) {
    final from = _boundaryDispPx.value;
    if (width <= 0 || from >= width) return;
    final remainingPx = width - from;
    var ms = (_slideTurnDuration.inMilliseconds * remainingPx / width).clamp(
      80.0,
      _slideTurnDuration.inMilliseconds.toDouble(),
    );
    if (outwardSpeed > 0) {
      final byVelocity = (remainingPx / outwardSpeed * 1500).clamp(80.0, ms);
      ms = byVelocity;
    }
    final controller = AnimationController(vsync: this);
    _boundaryAnimController?.dispose();
    _boundaryAnimController = controller;
    final animation = Tween<double>(
      begin: from,
      end: width,
    ).animate(CurvedAnimation(parent: controller, curve: _easeOutTurnCurve));
    void tick() => _boundaryDispPx.value = animation.value;
    animation.addListener(tick);
    unawaited(
      controller
          .animateTo(1, duration: Duration(milliseconds: ms.round()))
          .orCancel
          .catchError((_) {})
          .whenComplete(() => animation.removeListener(tick)),
    );
  }

  Future<void> _revertBoundaryDrag() async {
    if (!_boundaryDragging) return;
    _boundaryFinishing = true;
    final from = _boundaryDispPx.value;
    if (from <= 0.5) {
      _clearBoundaryDrag();
      return;
    }
    final controller = AnimationController(vsync: this);
    _boundaryAnimController?.dispose();
    _boundaryAnimController = controller;
    final animation = Tween<double>(begin: from, end: 0).animate(
      // Ease-out cubic (1.0.14): emphasizedDecelerate covered
      // ~35% of the recoil in its first frame — a visible jump
      // away from the finger's release point. Ease-out starts at
      // a moderate speed and settles, like the swipe snap.
      CurvedAnimation(parent: controller, curve: _easeOutTurnCurve),
    );
    void tick() => _boundaryDispPx.value = animation.value;
    animation.addListener(tick);
    try {
      await controller
          .animateTo(
            1,
            duration: Duration(
              milliseconds: (from * 0.7).clamp(80, 220).round(),
            ),
          )
          .orCancel;
    } on TickerCanceled {
      // Re-grabbed; the drag owns the displacement again.
      animation.removeListener(tick);
      return;
    }
    animation.removeListener(tick);
    if (identical(_boundaryAnimController, controller)) {
      _clearBoundaryDrag();
    }
  }

  // Raw pointer layer: tap fallback and release-velocity sampling
  // for the boundary drag. In-chapter swipes are the framework
  // PageView's; the chapter-boundary drag is overscroll-driven.
  /// 1.1.0 gesture fallback: forget a pointer whose up/cancel never
  /// arrived. Without this `_activePointerId` stayed latched and every
  /// following pointer-down was ignored as an extra finger — the
  /// reader became tap-dead until it was reopened.
  void _resetPointerTracking() {
    _activePointerId = null;
    _activePointerDownAt = null;
    _tapPointerId = null;
    _tapPointerDownPos = null;
    _tapPointerDownTime = null;
    _tapPointerDownFrame = null;
    _tapPointerDownStamp = null;
    _tapDownPage = null;
    _tapMaxDisplacement = 0;
    _pointerSamples.clear();
    _longPressPointerId = null;
    _cornerClaimedPointerId = null;
    _tapDedup.reset();
  }

  void _onReadingPointerDown(PointerDownEvent event) {
    // Any touch pauses auto-turn (countdown restarts from here) and
    // wakes the sleep-timer dim layer.
    if (_settings.autoTurnSeconds > 0 && !_sleepFired) {
      _restartAutoTurn(force: true);
    }
    if (_sleepDimAlpha > 0 && mounted) {
      setState(() => _sleepDimAlpha = 0);
    }
    // Dedup identity registers for EVERY press, before the
    // single-finger guard: a rapid next tap whose down lands while
    // the previous pointer is still marked active must still get
    // its own identity, or its detector delivery resolves to the
    // previous tap and gets eaten as a duplicate (1.0.26).
    // 1.1.0: recover ownership when the previous pointer's up never
    // arrived (same id reused, or the press is far too old to still
    // be held). Otherwise one lost up silences every later tap.
    if (_activePointerId != null) {
      final activeSince = _activePointerDownAt;
      final lost =
          _activePointerId == event.pointer ||
          activeSince == null ||
          DateTime.now().difference(activeSince) > const Duration(seconds: 3);
      if (lost) _resetPointerTracking();
    }
    // A fresh press always ends the previous long-press marker; on
    // Android every single-finger touch reuses pointer id 0, so a
    // latched marker would otherwise swallow every following tap.
    if (_longPressPointerId == event.pointer) _longPressPointerId = null;
    _tapDedup.pointerDown(event.pointer, event.timeStamp, event.position);
    // A claim whose up never reached the raw layer (recognizer
    // finished after the Listener up) is stale once a new
    // pointer lands.
    if (_cornerClaimedPointerId != event.pointer) {
      _cornerClaimedPointerId = null;
    }
    if (_activePointerId != null) return; // one finger owns gestures
    _activePointerId = event.pointer;
    _activePointerDownAt = DateTime.now();
    _tapPointerId = event.pointer;
    _tapPointerDownPos = event.position;
    _tapPointerDownTime = DateTime.now();
    _tapPointerDownFrame = _gestureClock;
    _tapPointerDownStamp = event.timeStamp;
    _tapDownPage = _controllerPage;
    _tapMaxDisplacement = 0;
    _pointerSamples
      ..clear()
      ..add((pos: event.position, stamp: event.timeStamp));
  }

  /// Release velocity from the last ~100ms of pointer samples
  /// (px/s, x component). Smoothed over the window instead of the
  /// last event pair, whose tiny dt made fling judgement jittery.
  double _pointerVelocityX(PointerEvent up) {
    final samples = [
      ..._pointerSamples,
      (pos: up.position, stamp: up.timeStamp),
    ];
    final cutoff = up.timeStamp - const Duration(milliseconds: 100);
    final recent = samples.where((e) => e.stamp >= cutoff).toList();
    if (recent.length < 2) return 0;
    final dt = (recent.last.stamp - recent.first.stamp).inMicroseconds / 1e6;
    if (dt <= 0) return 0;
    // Velocity along the turn axis: a vertical fling judged by its
    // x component read ~0 and could never commit a boundary drag.
    return _verticalTurn
        ? (recent.last.pos.dy - recent.first.pos.dy) / dt
        : (recent.last.pos.dx - recent.first.pos.dx) / dt;
  }

  void _onReadingPointerMove(PointerMoveEvent event) {
    if (event.pointer != _activePointerId) return;
    // Cross-page selection: after an edge flip the handle's pan
    // recognizer may have been cancelled by the page motion, so
    // route moves here too (idempotent with the handle's own
    // onDrag when both fire) — the endpoint keeps following.
    if (_draggingSelectionNotifier.value && _selection != null) {
      final layout = _selectionDragLayout ?? _lastLayout;
      if (layout != null && _selectionDragPoint != null) {
        _dragSelectionHandle(
          event.position - _selectionDragGrabOffset,
          layout,
          startHandle: _selectionDragMovingStart,
        );
      }
    }
    final downPos = _tapPointerDownPos;
    if (downPos != null) {
      final d = (event.position - downPos).distance;
      if (d > _tapMaxDisplacement) _tapMaxDisplacement = d;
    }
    _pointerSamples.add((pos: event.position, stamp: event.timeStamp));
    if (_pointerSamples.length > 24) _pointerSamples.removeAt(0);
  }

  /// Schedules the raw-pointer tap fallback for this pointer-up.
  /// Runs next frame: if the page GestureDetector already handled
  /// the tap (same position, same gesture clock) or a link claimed
  /// it, this does nothing; otherwise the tap was swallowed by the
  /// scrollable and is handled here exactly once.
  void _maybeRawTap(PointerUpEvent event, ReaderTapIdentity? identity) {
    // Corner-claimed pointer (1.0.30): the grab recognizer
    // already finished the drag and turned (or sprang back)
    // before this up arrived; a 320-350ms held corner press
    // must not ALSO deliver a raw tap.
    if (_cornerClaimedPointerId == event.pointer) {
      _cornerClaimedPointerId = null;
      return;
    }
    if (_tapPointerId != event.pointer) return;
    final downPos = _tapPointerDownPos;
    final downTime = _tapPointerDownTime;
    final downFrame = _tapPointerDownFrame;
    _tapPointerId = null;
    if (downPos == null || downTime == null) return;
    // Net displacement is not enough: a drag that reverses back
    // to its start point is still a drag, not a tap (1.0.27).
    if ((event.position - downPos).distance > 18 || _tapMaxDisplacement > 18) {
      return;
    }
    // Duration by event timestamps (1.0.27): a frame clock
    // freezes while idle, so the first tap after idle measured
    // seconds held and the fallback was wrongly killed.
    final held = _tapPointerDownStamp == null
        ? Duration.zero
        : event.timeStamp - _tapPointerDownStamp!;
    if (held > const Duration(milliseconds: 350) ||
        DateTime.now().difference(downTime) > const Duration(seconds: 2)) {
      return; // long press territory
    }
    // Drag won the arena (1.0.27): a 9-18dp drag on device
    // (touchSlop ~8dp) already ballistic-turns via PageView;
    // the fallback must not turn a second page.
    if (_longPressPointerId == event.pointer) return;
    // Only a drag-sized displacement can have won the arena; a
    // near-zero tap after a swipe is the swallowed-tap rescue
    // this fallback exists for, even while pixels still settle.
    if ((event.position - downPos).distance > 8) {
      if (_manualSwipeActive) return;
      final downPage = _tapDownPage;
      final nowPage = _controllerPage;
      if (downPage != null &&
          nowPage != null &&
          (nowPage - downPage).abs() > 0.02) {
        return;
      }
    }
    final pos = event.position;
    // 1.0.29 single tap source: handle in a microtask — after
    // the gesture arena sweep for this pointer-up (so a link
    // claim is already recorded) but before the next frame, so
    // the turn animation starts without a frame of latency and
    // an idle reader never leaves the tap queued.
    scheduleMicrotask(() {
      if (!mounted || _loading) return;
      if (_lastLinkTapFrame != null &&
          downFrame != null &&
          _lastLinkTapFrame! >= downFrame) {
        return;
      }
      final layout = _lastLayout;
      final width = layout?.width;
      if (layout == null || width == null) return;
      // Link fallback (1.0.32): justified body text spreads
      // glyphs, and a tap landing in the inter-glyph gap of a
      // link span misses the span's TapGestureRecognizer (it
      // hit-tests glyph ink only) and would page-turn instead.
      // Resolve the tap to a text anchor; a link span there
      // claims the tap exactly as the recognizer would.
      if (pos.dx >= layout.left &&
          pos.dx <= layout.left + layout.contentWidth) {
        final anchor = _anchorAt(pos, layout);
        if (anchor != null &&
            anchor.blockIndex >= 0 &&
            anchor.blockIndex < _blocks.length) {
          final anchorBlock = _blocks[anchor.blockIndex];
          // 评论框整框可点：框内空白（标题条数之间/内边距）
          // 不落翻页，点哪都打开评论。
          if (isCommentBoxBlock(anchorBlock) || isHtmlBlockBlock(anchorBlock)) {
            final span = anchorBlock.spans.firstWhere(
              (s) =>
                  s.style.linkKind == commentBoxLinkKind ||
                  s.style.linkKind == htmlBlockLinkKind,
            );
            _onLinkTap(span.style, span.start, span.end);
            return;
          }
          for (final span in anchorBlock.spans) {
            if (span.style.linkHref != null &&
                anchor.offset >= span.start &&
                anchor.offset < span.end) {
              _onLinkTap(span.style, span.start, span.end);
              return;
            }
          }
        }
      }
      _handleTap(pos, width, fallbackIdentity: identity, fromFallback: true);
    });
  }

  void _onReadingPointerUp(PointerUpEvent event) {
    // A selection drag whose handle was remounted by an edge
    // page flip may never see its pan end; the raw pointer up
    // always lands here, so end the drag (menu returns,
    // magnifier hides) instead of leaving it stuck.
    if (_draggingSelectionNotifier.value &&
        (event.pointer == _activePointerId ||
            event.pointer == _longPressPointerId ||
            _activePointerId == null)) {
      _endSelectionDrag();
    }
    if (event.pointer != _activePointerId) {
      _tapDedup.pointerUp(
        event.pointer,
        event.position,
        stamp: _tapClock.elapsed,
      );
      return;
    }
    _activePointerId = null;
    _lastPointerUpStamp = event.timeStamp;
    // Corner free drag release is judged by the corner
    // recognizer's end callback in curl terms
    // (progress/velocity), not by boundary swipe displacement.
    if (_cornerDragActive) {
      _tapDedup.pointerCancel(event.pointer);
      return;
    }
    final velocityX = _pointerVelocityX(event);
    // Retain the completed pointer identity for a late detector
    // delivery (1.0.26); only the down-frame record is cleared.
    final identity = _tapDedup.pointerUp(
      event.pointer,
      event.position,
      stamp: _tapClock.elapsed,
    );
    _maybeRawTap(event, identity);
    // 1.1.0: the long-press marker only guards the press that opened
    // the selection/menu. Android reuses pointer id 0 for every
    // single-finger touch, so leaving it latched made every tap after
    // the first long press hit that marker in _maybeRawTap and vanish
    // (the "epub turns a page or two then taps stop working" report).
    if (_longPressPointerId == event.pointer) _longPressPointerId = null;
    _tapPointerDownFrame = null;
    _tapPointerDownStamp = null;
    _tapDownPage = null;
    _tapPointerDownPos = null;
    _tapPointerDownTime = null;
    if (_boundaryDragging) {
      unawaited(_finishBoundaryDrag(-_boundaryDirection * velocityX));
      return;
    }
    // In-chapter swipes are judged by the framework PageView.
  }

  void _onReadingPointerCancel(PointerCancelEvent event) {
    if (_draggingSelectionNotifier.value &&
        (event.pointer == _activePointerId ||
            event.pointer == _longPressPointerId ||
            _activePointerId == null)) {
      _endSelectionDrag();
    }
    if (_cornerClaimedPointerId == event.pointer) {
      _cornerClaimedPointerId = null;
    }
    _tapDedup.pointerCancel(event.pointer);
    if (_longPressPointerId == event.pointer) _longPressPointerId = null;
    if (event.pointer != _activePointerId) return;
    _activePointerId = null;
    if (_cornerDragActive) return; // recognizer cancel finishes it
    if (_boundaryDragging) {
      unawaited(_revertBoundaryDrag());
    }
  }

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    // Key repeat (held key) must not accumulate turn intents.
    if (event is! KeyDownEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape) {
      if (_selectionActive) {
        _setSelection(null);
        return KeyEventResult.handled;
      }
      if (_chromeVisible) {
        _closeChrome();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (_turnGesturesBlocked) return KeyEventResult.ignored;
    if (key == LogicalKeyboardKey.arrowRight ||
        key == LogicalKeyboardKey.pageDown ||
        key == LogicalKeyboardKey.space) {
      _submitTurnIntent(1, source: 'key');
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.pageUp) {
      _submitTurnIntent(-1, source: 'key');
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  // ---------------------------------------------------------------------------
  // Long-press free-form selection with drag handles (1.0.4)
  //
  // Pages are Text widgets split into pagination fragments, so native
  // SelectableText handles cannot report block offsets. Selection
  // hit-tests the fragment geometry (the same geometry pagination
  // measured) to map a screen point to a (block, offset) anchor, and
  // caret geometry maps anchors back to screen points for the two
  // handles. Long-press seeds the word under the finger; dragging
  // either handle (or continuing the long-press drag) freely extends
  // the span across lines and paragraphs on the page. While
  // selecting, page turns and the menu are disabled; tapping blank
  // text cancels. Cross-page spans are not kept: turning is blocked
  // while a selection is live, so a span never silently loses an end.
  // ---------------------------------------------------------------------------

  ReaderStyles get _selectionStyles => ReaderStyles(
    settings: _settings,
    palette: _displayPalette ?? _settings.palette,
    fontFamilies: _fontFamilies,
  );

  /// Sets the selection, keeping the overlay notifier in sync.
  /// [rebuild] is for create/cancel/expand (page physics and menu
  /// visibility change); drag moves pass false and only the overlay
  /// rebuilds (1.0.5: no full-screen setState per drag event).
  void _setSelection(SelectionSpan? span, {bool rebuild = true}) {
    if (_selectionSpeechActive && span != _selectionSpeechSpan) {
      // Cancelling or changing the selection stops its speech.
      unawaited(_stopSelectionSpeech());
    }
    if (span == null) {
      _selectionEdgeTimer?.cancel();
      _selectionEdgeTimer = null;
      _selectionDragPoint = null;
      _selectionMagnifierNotifier.value = null;
    }
    _selection = span;
    _selectionNotifier.value = span;
    if (rebuild && mounted) {
      setState(() {});
      _applySystemBars();
    }
  }

  void _setDraggingSelection(bool dragging) {
    _draggingSelectionNotifier.value = dragging;
    if (!dragging) {
      _selectionMagnifierNotifier.value = null;
      _selectionEdgeTimer?.cancel();
      _selectionEdgeTimer = null;
      _selectionDragPoint = null;
    }
  }

  /// Shows the magnifier over the moving endpoint.
  void _updateSelectionMagnifier(
    SelectionAnchor anchor,
    _ReaderLayout layout,
    Offset fallback,
  ) {
    final caret = _caretForAnchor(anchor, layout);
    _selectionMagnifierNotifier.value =
        caret ??
        (
          caret: _clampToContent(fallback, layout),
          lineHeight: _settings.fontSize * _settings.lineHeight,
        );
  }

  /// Edge dwell for cross-page selection: holding the finger in
  /// the top/bottom content edge zone flips one page after a
  /// short dwell, then re-arms while the finger stays there.
  void _armSelectionEdgeTurn(
    Offset point,
    _ReaderLayout layout, {
    required bool movingStart,
  }) {
    _selectionDragPoint = point;
    _selectionDragMovingStart = movingStart;
    _selectionDragLayout = layout;
    final top = layout.topPad + layout.headerTotal;
    final bottom = top + layout.contentHeight;
    const edgeZone = 30.0;
    final direction = point.dy >= bottom - edgeZone
        ? 1
        : point.dy <= top + edgeZone
        ? -1
        : 0;
    if (direction == 0 || _selectionPageTurning) {
      if (direction == 0) {
        _selectionEdgeTimer?.cancel();
        _selectionEdgeTimer = null;
      }
      return;
    }
    final target = _pageIndex + direction;
    if (target < 0 || target >= _pages.length) return;
    if (_selectionEdgeTimer?.isActive ?? false) return;
    _selectionEdgeTimer = Timer(
      const Duration(milliseconds: 520),
      () => unawaited(_selectionEdgeTurn(direction)),
    );
  }

  Future<void> _selectionEdgeTurn(int direction) async {
    _selectionEdgeTimer = null;
    if (!mounted ||
        _selection == null ||
        _selectionDragPoint == null ||
        _selectionPageTurning) {
      return;
    }
    final target = _pageIndex + direction;
    if (target < 0 || target >= _pages.length) return;
    _selectionPageTurning = true;
    try {
      await _animateToReaderPage(target);
    } finally {
      _selectionPageTurning = false;
    }
    if (!mounted || _selection == null || _selectionDragPoint == null) {
      return;
    }
    // The moving end lands on the new page's far edge, so the
    // span grows (or retreats) by the whole flipped page; the
    // finger can then drag back into the page to fine-tune, or
    // keep holding the edge to flip again.
    final anchor = _pageEdgeAnchor(forward: direction > 0);
    if (anchor != null) {
      _queueSelectionMove(anchor, _selectionDragMovingStart);
      final layout = _selectionDragLayout;
      if (layout != null) {
        _updateSelectionMagnifier(anchor, layout, _selectionDragPoint!);
        _armSelectionEdgeTurn(
          _selectionDragPoint!,
          layout,
          movingStart: _selectionDragMovingStart,
        );
      }
    }
  }

  /// First (forward=false) or last (forward=true) selectable
  /// anchor on the settled page.
  SelectionAnchor? _pageEdgeAnchor({required bool forward}) {
    if (_pages.isEmpty) return null;
    final fragments = _pages[_pageIndex.clamp(0, _pages.length - 1)].fragments
        .where(_isSelectableFragment)
        .toList();
    if (fragments.isEmpty) return null;
    final fragment = forward ? fragments.last : fragments.first;
    return SelectionAnchor(
      fragment.blockIndex,
      forward ? fragment.end : fragment.start,
    );
  }

  /// Fragment tops on the current page, in screen coordinates. Uses
  /// the settled page only: during a turn animation the pending
  /// target's geometry does not match what is under the finger
  /// (1.0.5), and long-press first cancels the animation (below).
  List<({PageFragment fragment, double top})> _fragmentTops(
    _ReaderLayout layout,
  ) {
    if (_pages.isEmpty) return const [];
    final pageIndex = _pageIndex.clamp(0, _pages.length - 1);
    final page = _pages[pageIndex];
    final result = <({PageFragment fragment, double top})>[];
    var y = layout.topPad + layout.headerTotal + page.chapterTitleHeight;
    if (_verticalTurn && _pageController.hasClients) {
      // Spliced scroll: the live page may rest at an arbitrary
      // offset; fragment tops shift by the intra-page scroll.
      final position = _pageController.position;
      final extent =
          position.viewportDimension * _pageController.viewportFraction;
      final global = _controllerTargetForLocal(_pageIndex);
      y -= position.pixels - global * extent;
    }
    for (final fragment in page.fragments) {
      y += fragment.leadingGap;
      result.add((fragment: fragment, top: y));
      y += fragment.height + fragment.trailingGap;
    }
    return result;
  }

  bool _isSelectableFragment(PageFragment fragment) {
    if (fragment.isImage ||
        fragment.blockIndex < 0 ||
        fragment.blockIndex >= _blocks.length) {
      return false;
    }
    // Vertical / multi-column / overlay / relative-shifted text has
    // no single-column geometry to hit-test against (1.0.21);
    // float-wrap text keeps ordinary geometry plus its indent.
    if (fragment.layout == FragmentLayout.vertical ||
        fragment.layout == FragmentLayout.columns ||
        fragment.layout == FragmentLayout.overlay ||
        fragment.layout == FragmentLayout.spacer) {
      return false;
    }
    final block = _blocks[fragment.blockIndex];
    if (block.positionMode != null || block.verticalText) return false;
    return block.isText && !block.isTable && block.text.trim().isNotEmpty;
  }

  /// Cached per-fragment text geometry for the current page: the
  /// TextPainter/span for each fragment is built once and reused by
  /// hit-testing, caret placement and selection boxes during a drag,
  /// instead of re-laying-out every fragment per pointer event.
  _SelectionGeometryCache _geometryFor(_ReaderLayout layout) {
    final key = [
      _pageIndex,
      _paginatedSignature,
      layout.contentWidth.toStringAsFixed(2),
      layout.contentHeight.toStringAsFixed(2),
      layout.left.toStringAsFixed(2),
      identityHashCode(_blocks),
      _settings.hashCode,
      _fontVersion,
    ].join('|');
    final existing = _selectionGeometry;
    if (existing != null && existing.key == key) return existing;
    existing?.dispose();
    final cache = _SelectionGeometryCache(key);
    _selectionGeometry = cache;
    return cache;
  }

  _SelectionGeometryEntry _geometryEntry(
    _ReaderLayout layout,
    PageFragment fragment,
    double top,
  ) {
    final cache = _geometryFor(layout);
    final index = _pages[_pageIndex.clamp(0, _pages.length - 1)].fragments
        .indexOf(fragment);
    final hit = cache.entries[index];
    if (hit != null && identical(hit.fragment, fragment) && hit.top == top) {
      return hit;
    }
    hit?.dispose();
    final styles = _selectionStyles;
    final block = _blocks[fragment.blockIndex];
    final padTop = fragment.boxTop ? styles.boxPaddingTop(block) : 0.0;
    final list = styles.listMetrics(block);
    final xInset =
        layout.left +
        fragment.indentLeft +
        styles.marginLeft(block) +
        styles.boxGeometry(block).padding.left +
        list.indent +
        list.marker +
        styles.quoteInset(block);
    final built = styles.buildSpan(block, fragment.start, fragment.end);
    final painter = TextPainter(
      text: built.span,
      textAlign: styles.alignFor(block),
      textDirection: styles.directionFor(block),
      textScaler: TextScaler.noScaling,
    );
    if (built.placeholderDimensions.isNotEmpty) {
      painter.setPlaceholderDimensions(built.placeholderDimensions);
    }
    painter.layout(
      maxWidth:
          styles.contentWidthFor(block, layout.contentWidth) -
          fragment.indentLeft -
          fragment.indentRight,
    );
    final entry = _SelectionGeometryEntry(
      fragment: fragment,
      block: block,
      top: top,
      xInset: xInset,
      padTop: padTop,
      built: built,
      painter: painter,
    );
    cache.entries[index] = entry;
    return entry;
  }

  /// Clamps a drag point into the visible content box so an endpoint
  /// can never be dragged off-page (1.0.5).
  Offset _clampToContent(Offset point, _ReaderLayout layout) {
    return Offset(
      point.dx.clamp(layout.left, layout.left + layout.contentWidth),
      point.dy.clamp(
        layout.topPad + layout.headerTotal,
        layout.topPad + layout.headerTotal + layout.contentHeight,
      ),
    );
  }

  /// Maps a screen point to a selection anchor. With [clampToNearest]
  /// (handle dragging) points in gaps, on images, or beyond the page
  /// text clamp to the nearest selectable fragment instead of
  /// returning null, so a drag never drops the endpoint.
  SelectionAnchor? _anchorAt(
    Offset local,
    _ReaderLayout layout, {
    bool clampToNearest = false,
  }) {
    final tops = _fragmentTops(layout)
        .where((e) => _isSelectableFragment(e.fragment))
        .toList();
    if (tops.isEmpty) return null;
    ({PageFragment fragment, double top})? chosen;
    for (final entry in tops) {
      if (local.dy >= entry.top &&
          local.dy <= entry.top + entry.fragment.height) {
        chosen = entry;
        break;
      }
    }
    if (chosen == null) {
      if (!clampToNearest) return null;
      var bestDistance = double.infinity;
      for (final entry in tops) {
        final distance = local.dy < entry.top
            ? entry.top - local.dy
            : local.dy - (entry.top + entry.fragment.height);
        if (distance < bestDistance) {
          bestDistance = distance;
          chosen = entry;
        }
      }
    }
    final fragment = chosen!.fragment;
    final entry = _geometryEntry(layout, fragment, chosen.top);
    final position = entry.painter.getPositionForOffset(
      Offset(local.dx - entry.xInset, local.dy - entry.top - entry.padTop),
    );
    final offset = entry.built
        .textOffsetForDisplay(position.offset)
        .clamp(fragment.start, fragment.end);
    return SelectionAnchor(fragment.blockIndex, offset);
  }

  /// Screen caret rect (x, top, line height) for [anchor] on the
  /// current page, or null when the anchor is not on this page.
  ({Offset caret, double lineHeight})? _caretForAnchor(
    SelectionAnchor anchor,
    _ReaderLayout layout,
  ) {
    for (final entry in _fragmentTops(layout)) {
      final fragment = entry.fragment;
      if (fragment.blockIndex != anchor.blockIndex ||
          anchor.offset < fragment.start ||
          anchor.offset > fragment.end ||
          !_isSelectableFragment(fragment)) {
        continue;
      }
      final block = _blocks[fragment.blockIndex];
      if (anchor.offset == fragment.end && fragment.end < block.text.length) {
        // Prefer the fragment that starts at this anchor on the
        // same page; at a page edge there is none, and the end
        // handle must still show so cross-page drags can land.
        final continuesOnPage = _fragmentTops(layout).any(
          (e) =>
              e.fragment.blockIndex == anchor.blockIndex &&
              e.fragment.start == anchor.offset &&
              _isSelectableFragment(e.fragment),
        );
        if (continuesOnPage) continue;
      }
      final geom = _geometryEntry(layout, fragment, entry.top);
      final displayOffset = geom.built.displayOffsetForText(anchor.offset);
      final caret = geom.painter.getOffsetForCaret(
        TextPosition(offset: displayOffset),
        Rect.zero,
      );
      var lineHeight = _settings.fontSize * _settings.lineHeight;
      for (final line in geom.painter.computeLineMetrics()) {
        if (caret.dy >= line.baseline - line.ascent - 0.5 &&
            caret.dy <= line.baseline + line.descent + 0.5) {
          lineHeight = line.height;
          break;
        }
      }
      return (
        caret: Offset(
          geom.xInset + caret.dx,
          geom.top + geom.padTop + caret.dy,
        ),
        lineHeight: lineHeight,
      );
    }
    return null;
  }

  /// Screen rects of the live selection on the current page, one per
  /// line segment, from cached fragment geometry. Drawn as an overlay
  /// so the selection block always appears in selection state.
  List<Rect> _selectionBoxes(_ReaderLayout layout, SelectionSpan selection) {
    final boxes = <Rect>[];
    for (final entry in _fragmentTops(layout)) {
      final fragment = entry.fragment;
      if (!_isSelectableFragment(fragment)) continue;
      final block = _blocks[fragment.blockIndex];
      final range = selection.rangeInBlock(
        fragment.blockIndex,
        block.text.length,
      );
      if (range == null) continue;
      final start = range.start.clamp(fragment.start, fragment.end);
      final end = range.end.clamp(fragment.start, fragment.end);
      if (end <= start) continue;
      final geom = _geometryEntry(layout, fragment, entry.top);
      final textBoxes = geom.painter.getBoxesForSelection(
        TextSelection(
          baseOffset: geom.built.displayOffsetForText(start),
          extentOffset: geom.built.displayOffsetForText(end),
        ),
      );
      for (final box in textBoxes) {
        boxes.add(
          Rect.fromLTRB(
            geom.xInset + box.left,
            geom.top + geom.padTop + box.top,
            geom.xInset + box.right,
            geom.top + geom.padTop + box.bottom,
          ),
        );
      }
    }
    return sanitizeSelectionBoxes(boxes);
  }

  /// Selection overlay (colour block), the two drag handles and the
  /// action menu, rebuilt from the selection notifier alone so drag
  /// moves never rebuild the page underneath (1.0.5).
  Widget _selectionLayer(
    _ReaderLayout layout,
    ReadingPalette palette,
    double width,
    double height,
  ) {
    return ValueListenableBuilder<SelectionSpan?>(
      valueListenable: _selectionNotifier,
      builder: (context, selection, _) {
        if (selection == null || _loading || _chapter == null) {
          return const SizedBox.shrink();
        }
        return ValueListenableBuilder<bool>(
          valueListenable: _draggingSelectionNotifier,
          builder: (context, dragging, _) {
            var boxes = _selectionBoxes(layout, selection);
            final boxesKey = '$_chapterIndex|$_pageIndex|$_paginatedSignature';
            if (boxes.isNotEmpty) {
              _lastSelectionBoxes = boxes;
              _lastSelectionBoxesKey = boxesKey;
            } else if (_lastSelectionBoxesKey == boxesKey &&
                _lastSelectionBoxes.isNotEmpty) {
              // Geometry momentarily empty mid-drag (re-pagination):
              // keep the previous boxes painted until new geometry
              // is ready — never flash the selection away (1.0.6 ①).
              boxes = _lastSelectionBoxes;
            }
            final startCaret = _caretForAnchor(selection.start, layout);
            final endCaret = _caretForAnchor(selection.end, layout);
            final widgets = <Widget>[
              Positioned.fill(
                child: IgnorePointer(
                  // Own raster layer: drag repaints never re-rasterise
                  // the page beneath (1.0.6 ①).
                  child: RepaintBoundary(
                    child: CustomPaint(
                      key: const ValueKey('selection-overlay'),
                      painter: _SelectionOverlayPainter(
                        boxes: boxes,
                        color: palette.accent.withValues(
                          alpha: palette.isDark ? 0.42 : 0.30,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ];
            // Read-aloud progress: the chunk being spoken paints
            // as a stronger block over the selection.
            widgets.add(
              Positioned.fill(
                child: IgnorePointer(
                  child: ValueListenableBuilder<int?>(
                    valueListenable: _selectionSpeechChunkNotifier,
                    builder: (context, chunkIndex, _) {
                      final span = _selectionSpeechSpan;
                      if (chunkIndex == null ||
                          span == null ||
                          chunkIndex < 0 ||
                          chunkIndex >= _selectionSpeechChunks.length) {
                        return const SizedBox.shrink();
                      }
                      final chunk = _selectionSpeechChunks[chunkIndex];
                      final texts = [for (final b in _blocks) b.text];
                      final chunkSpan = SelectionSpan(
                        anchorForSelectionTextOffset(span, texts, chunk.start),
                        anchorForSelectionTextOffset(span, texts, chunk.end),
                      );
                      return RepaintBoundary(
                        child: CustomPaint(
                          key: const ValueKey('selection-speech-progress'),
                          painter: _SelectionOverlayPainter(
                            boxes: _selectionBoxes(layout, chunkSpan),
                            color: palette.accent.withValues(
                              alpha: palette.isDark ? 0.62 : 0.50,
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),
            );
            Widget handle(
              ({Offset caret, double lineHeight}) caretInfo, {
              required bool isStart,
            }) {
              final left = (caretInfo.caret.dx - 24).clamp(0.0, width - 48);
              // The handle box covers the whole text line plus the
              // knob below it, so the caret line paints exactly
              // lineHeight tall, aligned with the glyphs.
              final handleHeight = caretInfo.lineHeight + 40;
              final top = (caretInfo.caret.dy - 6)
                  .clamp(0.0, math.max(0.0, height - handleHeight))
                  .toDouble();
              return Positioned(
                left: left,
                top: top,
                width: 48,
                height: handleHeight,
                child: _SelectionHandle(
                  key: ValueKey(
                    isStart ? 'selection-handle-start' : 'selection-handle-end',
                  ),
                  color: palette.accent,
                  isStart: isStart,
                  lineHeight: caretInfo.lineHeight,
                  lineTop: caretInfo.caret.dy - top,
                  caret: caretInfo.caret,
                  onDragStart: (grabOffset) {
                    _selectionDragGrabOffset = grabOffset;
                    _selectionDragMovingStart = isStart;
                  },
                  onDrag: (point) =>
                      _dragSelectionHandle(point, layout, startHandle: isStart),
                  onDragEnd: _endSelectionDrag,
                ),
              );
            }

            if (startCaret != null) {
              widgets.add(handle(startCaret, isStart: true));
            }
            if (endCaret != null) {
              widgets.add(handle(endCaret, isStart: false));
            }
            if (dragging) {
              widgets.add(
                ValueListenableBuilder<({Offset caret, double lineHeight})?>(
                  valueListenable: _selectionMagnifierNotifier,
                  builder: (context, info, _) {
                    if (info == null) return const SizedBox.shrink();
                    const magnifierSize = Size(132, 58);
                    final left = (info.caret.dx - magnifierSize.width / 2)
                        .clamp(
                          4.0,
                          math.max(4.0, width - magnifierSize.width - 4),
                        )
                        .toDouble();
                    var top = info.caret.dy - magnifierSize.height - 20;
                    if (top < 4) {
                      top = info.caret.dy + info.lineHeight + 36;
                    }
                    top = top
                        .clamp(
                          4.0,
                          math.max(4.0, height - magnifierSize.height - 4),
                        )
                        .toDouble();
                    final centre = Offset(
                      left + magnifierSize.width / 2,
                      top + magnifierSize.height / 2,
                    );
                    final focal = Offset(
                      info.caret.dx,
                      info.caret.dy + info.lineHeight / 2,
                    );
                    return Positioned(
                      left: left,
                      top: top,
                      width: magnifierSize.width,
                      height: magnifierSize.height,
                      child: IgnorePointer(
                        child: RawMagnifier(
                          key: const ValueKey('selection-magnifier'),
                          size: magnifierSize,
                          magnificationScale: 1.6,
                          focalPointOffset: focal - centre,
                          decoration: MagnifierDecoration(
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(18),
                              side: BorderSide(
                                color: palette.accent.withValues(alpha: 0.65),
                                width: 1.2,
                              ),
                            ),
                            shadows: [
                              BoxShadow(
                                color: Colors.black.withValues(alpha: 0.22),
                                blurRadius: 18,
                                offset: const Offset(0, 6),
                              ),
                            ],
                          ),
                          clipBehavior: Clip.hardEdge,
                          child: Center(
                            child: Container(
                              width: 2,
                              height: 26,
                              decoration: BoxDecoration(
                                color: palette.accent,
                                borderRadius: BorderRadius.circular(2),
                              ),
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              );
            }
            if (!dragging && boxes.isNotEmpty) {
              const menuHeight = 168.0;
              final selTop = boxes.map((b) => b.top).reduce(math.min);
              final selBottom = boxes.map((b) => b.bottom).reduce(math.max);
              final above = selTop - menuHeight - 36 >= 0;
              final top = above
                  ? selTop - menuHeight - 36
                  : math.min(selBottom + 44, height - menuHeight - 12);
              widgets.add(
                Positioned(
                  left: 0,
                  right: 0,
                  top: math.max(8.0, top),
                  child: _SelectionToolbar(
                    palette: palette,
                    text: _selectionText,
                    onCopy: _copySelection,
                    onHighlight: _highlightSelection,
                    onNote: _noteSelection,
                    onReadAloud: _toggleSelectionSpeech,
                    isReadingAloud: _selectionSpeechActive,
                    onDefine: _defineSelection,
                    onSearch: () =>
                        _openBookSearch(initialQuery: _selectionText.trim()),
                    onClose: () => _setSelection(null),
                  ),
                ),
              );
            }
            return Stack(fit: StackFit.expand, children: widgets);
          },
        );
      },
    );
  }

  /// Long-press corner free drag start (1.0.24, simulation
  /// only): right-top/right-bottom corners turn forward,
  /// left-top turns back, and only those corner zones — the
  /// rest of the page keeps long-press text selection. Returns
  /// true when the corner claimed the long-press. At a chapter
  /// edge the drag drives the boundary layers, so crossing a
  /// chapter by corner drag curls exactly like a boundary
  /// swipe commit does.
  bool _tryStartCornerDrag(Offset local, _ReaderLayout layout) {
    if (_turnMode != PageTurnMode.simulation || _selectionActive) {
      return false;
    }
    final corner = curlCornerAt(local, Size(layout.width, layout.height));
    if (corner == null) return false;
    final direction = corner.direction;
    _cornerDragActive = true;
    // Claim the pointer (1.0.30): its release belongs to the
    // corner alone; the raw-tap layer must not turn again.
    _cornerClaimedPointerId = _activePointerId;
    _cornerDragCorner = corner;
    // Grab point sits a little outside the finger so the corner
    // visibly lifts the moment the grab lands (progress ~0.02):
    // the 1.0.24 grab painted nothing until the finger moved,
    // so there was no cue that dragging could start.
    _cornerDragGrab = local + Offset(direction * layout.width * 0.04, 0);
    _cornerDragOriginPage = _pageIndex;
    _cornerDragProgress = 0;
    _cornerDragBoundary = direction > 0
        ? _pageIndex >= _pages.length - 1
        : _pageIndex <= 0;
    _cornerDragSamples
      ..clear()
      ..add((progress: 0, stamp: _tapClock.elapsed));
    _curlSlant = curlCornerDragMapping(
      corner: corner,
      grab: local,
      finger: local,
      size: Size(layout.width, layout.height),
    ).slant;
    HapticFeedback.mediumImpact();
    if (_cornerDragBoundary) {
      _beginBoundaryDrag(direction);
      if (mounted) setState(() {});
    }
    _updateCornerDrag(local, layout);
    return true;
  }

  /// Whether a pointer-down at [global] may enter the arena as
  /// a corner grab (1.0.25): simulation mode, a corner zone,
  /// and nothing else owning the surface. Ineligible pointers
  /// never enter the arena, so selection long-press, tap turns
  /// and PageView swipes elsewhere are completely untouched.
  bool _cornerGrabEligible(Offset global) {
    if (_turnMode != PageTurnMode.simulation ||
        _chromeVisible ||
        _selectionActive ||
        _loading ||
        _pages.isEmpty ||
        _turnFromSnapshot != null ||
        _switchingChapter ||
        _cornerDragActive) {
      return false;
    }
    final layout = _lastLayout;
    if (layout == null) return false;
    return curlCornerAt(global, Size(layout.width, layout.height)) != null;
  }

  /// Corner recognizer won the arena (1.0.25): PageView drag
  /// and selection long-press have been rejected for this
  /// pointer, so moves/ends arrive here until release.
  void _onCornerGrabStart(Offset global) {
    final layout = _lastLayout;
    if (layout == null ||
        _chromeVisible ||
        _turnFromSnapshot != null ||
        _switchingChapter) {
      return;
    }
    if (_boundaryDragging) unawaited(_revertBoundaryDrag());
    _turnQueue.clear();
    _cancelPageTurnAnimation(syncPage: true, settlePixels: true);
    _tryStartCornerDrag(global, layout);
  }

  void _onCornerGrabMove(Offset global) {
    final layout = _lastLayout;
    if (layout != null && _cornerDragActive) {
      _updateCornerDrag(global, layout);
    }
  }

  /// Corner free drag move: progress and slant follow the
  /// finger (curlCornerDragMapping). In-chapter the PageView
  /// pixels are driven to the fractional page so the existing
  /// curl rendering follows; at a chapter edge the boundary
  /// displacement is driven instead. No setState per move —
  /// the page-motion / boundary notifiers rebuild the layers.
  void _updateCornerDrag(Offset local, _ReaderLayout layout) {
    final corner = _cornerDragCorner;
    if (!_cornerDragActive || corner == null) return;
    final mapping = curlCornerDragMapping(
      corner: corner,
      grab: _cornerDragGrab,
      finger: local,
      size: Size(layout.width, layout.height),
    );
    var progress = mapping.progress;
    if (_cornerDragBoundary) {
      final neighbour = _chapterIndex + corner.direction;
      if (neighbour < 0 || neighbour >= _metas.length) {
        // Book edge: the corner lifts a little and resists;
        // there is no page beyond to reveal.
        progress = math.min(progress, 0.10);
      }
    }
    _cornerDragProgress = progress;
    _curlSlant = mapping.slant;
    _cornerDragSamples.add((progress: progress, stamp: _tapClock.elapsed));
    if (_cornerDragSamples.length > 16) _cornerDragSamples.removeAt(0);
    if (_cornerDragBoundary) {
      _boundaryOverscrollPx = progress * layout.width;
      _boundaryDispPx.value = progress * layout.width;
    } else if (_pageController.hasClients) {
      final position = _pageController.position;
      // See _animateToGlobalPage tick(): jumpTo would start a
      // ballistic spring fighting the finger.
      // ignore: deprecated_member_use
      position.jumpToWithoutSettling(
        (_cornerDragOriginPage + corner.direction * progress) *
            position.viewportDimension *
            _pageController.viewportFraction,
      );
    }
    // Slant-only moves (finger travelling vertically) change no
    // pixels/displacement, so tick the layer builders directly.
    _pageMotionTick.value++;
  }

  /// Corner free drag release: complete or spring back by
  /// progress/velocity (curlReleaseCompletes). In-chapter the
  /// fractional page animates ease-out to the target/origin;
  /// at a chapter edge the boundary commit/revert continues
  /// the same curl (transitionStart = progress, same q).
  void _finishCornerDrag({bool cancelled = false}) {
    final corner = _cornerDragCorner;
    if (!_cornerDragActive || corner == null) return;
    final progress = _cornerDragProgress;
    final boundary = _cornerDragBoundary;
    final origin = _cornerDragOriginPage;
    var velocity = 0.0;
    if (_cornerDragSamples.length >= 2) {
      final last = _cornerDragSamples.last;
      // Samples only arrive on moves: a finger that dragged
      // fast then held still must not release as a fling, so
      // the window is anchored at release time, not at the
      // last move (1.0.25).
      final cutoff = _gestureClock - const Duration(milliseconds: 100);
      if (last.stamp < cutoff) {
        _cornerDragSamples.clear();
      }
      final recent = _cornerDragSamples
          .where((e) => e.stamp >= cutoff)
          .toList();
      if (recent.length >= 2) {
        final dt =
            (recent.last.stamp - recent.first.stamp).inMicroseconds / 1e6;
        if (dt > 0) {
          velocity = (recent.last.progress - recent.first.progress) / dt;
        }
      }
    }
    _cornerDragActive = false;
    _cornerDragCorner = null;
    _cornerDragSamples.clear();
    final completes =
        !cancelled &&
        curlReleaseCompletes(progress: progress, velocity: velocity);
    if (boundary) {
      unawaited(_finishBoundaryDrag(0, forceCommit: completes));
      return;
    }
    final target = completes ? origin + corner.direction : origin;
    if (target < 0 || target >= _pages.length) return;
    unawaited(_animateToGlobalPage(target, curve: _easeOutTurnCurve));
  }

  void _handleLongPress(Offset local, _ReaderLayout layout) {
    _longPressPointerId = _activePointerId;
    if (_cornerDragActive) return; // corner grab claimed it (1.0.24)
    if (_loading || _pages.isEmpty || _chromeVisible) return;
    // Mid turn-animation / chapter slide the visible geometry is in
    // motion (1.0.5): settle on the nearest page first, then hit-test
    // against that page; ignore during a chapter slide entirely.
    if (_turnFromSnapshot != null || _switchingChapter) return;
    if (_boundaryDragging) unawaited(_revertBoundaryDrag());
    _turnQueue.clear(); // selecting cancels queued turns
    _cancelPageTurnAnimation(syncPage: true, settlePixels: true);
    // Simulation corner zones grab the page corner instead of
    // selecting text (1.0.24); everywhere else selection is
    // unchanged. The long-press recognizer itself is the gate:
    // a swipe moves before it fires and cancels it, a tap ends
    // before it fires, so neither is stolen.
    if (_tryStartCornerDrag(local, layout)) return;
    final anchor = _anchorAt(local, layout);
    if (anchor == null) return;
    final block = _blocks[anchor.blockIndex];
    final range = wordRangeAt(block.text, anchor.offset);
    if (range.end <= range.start) return;
    HapticFeedback.mediumImpact();
    _setDraggingSelection(true);
    // Route raw pointer moves into the drag immediately
    // (batch171): the long-press recognizer only reports move
    // updates after its post-accept slop, which left the first
    // stretch of finger movement unanswered （不跟手）.
    _selectionDragPoint = local;
    _selectionDragMovingStart = false;
    _selectionDragGrabOffset = Offset(
      0,
      _settings.fontSize * _settings.lineHeight / 2,
    );
    _selectionDragLayout = layout;
    _updateSelectionMagnifier(anchor, layout, local);
    _setSelection(
      SelectionSpan(
        SelectionAnchor(
          anchor.blockIndex,
          snapToGraphemeBoundary(block.text, range.start, forward: false),
        ),
        SelectionAnchor(
          anchor.blockIndex,
          snapToGraphemeBoundary(block.text, range.end, forward: true),
        ),
      ),
    );
  }

  /// Applies a drag move SYNCHRONOUSLY (1.0.6 ①): the old post-frame
  /// coalescing lagged the colour block 1-2 frames behind the finger
  /// and rebuilt geometry mid-frame, which read as flicker. Pointer
  /// events faster than frames simply overwrite the notifier value;
  /// the overlay still rebuilds at most once per frame, with the
  /// latest geometry, and the previous boxes stay painted until the
  /// new ones are computed (see _selectionLayer).
  void _queueSelectionMove(SelectionAnchor anchor, bool movingStart) {
    final selection = _selection;
    if (selection == null) return;
    _setSelection(
      _spanWithMovedEnd(selection, anchor, movingStart: movingStart),
      rebuild: false,
    );
  }

  void _endSelectionDrag() {
    _setDraggingSelection(false);
  }

  /// Continuing the initial long-press drag extends the end anchor,
  /// like the system selection gesture.
  void _handleLongPressMove(Offset local, _ReaderLayout layout) {
    if (_cornerDragActive) {
      _updateCornerDrag(local, layout);
      return;
    }
    if (_selection == null) return;
    // Same path as handle drags (batch171): finger position is
    // the line centre, the drag point is the caret top.
    _dragSelectionHandle(
      local - Offset(0, _settings.fontSize * _settings.lineHeight / 2),
      layout,
      startHandle: false,
    );
  }

  void _handleLongPressEnd() {
    if (_cornerDragActive) {
      _finishCornerDrag();
      return;
    }
    if (_selection == null) return;
    _endSelectionDrag();
  }

  void _handleLongPressCancel() {
    if (_cornerDragActive) {
      _finishCornerDrag(cancelled: true);
      return;
    }
    if (_selection == null) return;
    _endSelectionDrag();
  }

  /// Moves one endpoint to [anchor], crossing over (swapping roles)
  /// when dragged past the other endpoint, keeping >= 1 grapheme
  /// cluster and snapping endpoints to cluster boundaries (1.0.5).
  SelectionSpan _spanWithMovedEnd(
    SelectionSpan span,
    SelectionAnchor anchor, {
    required bool movingStart,
  }) {
    final other = movingStart ? span.end : span.start;
    if (anchor == other) {
      final text = _blocks[other.blockIndex].text;
      final nudged = other.offset < text.length
          ? SelectionAnchor(
              other.blockIndex,
              nextGraphemeOffset(text, other.offset),
            )
          : SelectionAnchor(
              other.blockIndex,
              previousGraphemeOffset(text, other.offset),
            );
      return SelectionSpan(other, nudged);
    }
    // Snap outward so the moved endpoint covers whole clusters.
    final text = _blocks[anchor.blockIndex].text;
    final snapped = SelectionAnchor(
      anchor.blockIndex,
      snapToGraphemeBoundary(text, anchor.offset, forward: anchor > other),
    );
    return SelectionSpan(snapped, other);
  }

  void _dragSelectionHandle(
    Offset point,
    _ReaderLayout layout, {
    required bool startHandle,
  }) {
    if (_selection == null) return;
    // Same move delivered twice (handle Listener + reading
    // Listener cross-page route): process it once (batch171).
    if (_lastSelectionDragPoint == point &&
        _lastSelectionDragStart == startHandle &&
        _draggingSelectionNotifier.value) {
      return;
    }
    _lastSelectionDragPoint = point;
    _lastSelectionDragStart = startHandle;
    // [point] is already grab-offset corrected by the handle, so the
    // endpoint tracks the caret, not where the finger landed (1.0.5).
    // Sample half a line below the caret top (batch171): the top
    // edge itself hit-tests as the previous line, so the endpoint
    // lagged a line behind and jumped when crossing boundaries.
    final sample =
        point + Offset(0, _settings.fontSize * _settings.lineHeight / 2);
    final anchor = _anchorAt(
      _clampToContent(sample, layout),
      layout,
      clampToNearest: true,
    );
    if (anchor == null) return;
    _setDraggingSelection(true);
    _queueSelectionMove(anchor, startHandle);
    _updateSelectionMagnifier(anchor, layout, point);
    _armSelectionEdgeTurn(point, layout, movingStart: startHandle);
  }

  String get _selectionText {
    final selection = _selection;
    if (selection == null) return '';
    return selection.textOf([for (final b in _blocks) b.text]);
  }

  Future<void> _copySelection() async {
    final text = _selectionText.trim();
    if (text.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: text)).catchError((_) {});
    if (!mounted) return;
    _setSelection(null);
    _toast('已复制');
  }

  Future<void> _highlightSelection(int colorArgb, {String? note}) async {
    final selection = _selection;
    final text = _selectionText;
    if (selection == null || text.trim().isEmpty) return;
    try {
      await widget.repository.addHighlight(
        bookId: widget.book.id,
        chapterIndex: _chapterIndex,
        blockIndex: selection.start.blockIndex,
        startOffset: selection.start.offset,
        endBlockIndex: selection.end.blockIndex,
        endOffset: selection.end.offset,
        excerpt: text.trim(),
        colorArgb: colorArgb,
        note: note,
      );
    } catch (error) {
      if (mounted) {
        _toast(userFacingErrorMessage(error, '划线保存失败，请重试。'));
      }
      return;
    }
    if (!mounted) return;
    _setSelection(null);
    await _loadChapterHighlights();
    if (mounted) _toast(note == null ? '已划线' : '划线与笔记已保存');
  }

  Future<void> _noteSelection() async {
    final controller = TextEditingController();
    final note = await showMoliDialog<String>(
      context: _readerContext,
      builder: (dialogContext) => ControllerOwner(
        controllers: [controller],
        child: AlertDialog(
          title: const Text('写笔记'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _selectionText.trim(),
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 13, height: 1.6),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: controller,
                  autofocus: true,
                  minLines: 2,
                  maxLines: null,
                  scrollPhysics: const NeverScrollableScrollPhysics(),
                  decoration: const InputDecoration(
                    hintText: '写下你的想法…',
                    border: OutlineInputBorder(),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () =>
                  Navigator.of(dialogContext).pop(controller.text.trim()),
              child: const Text('保存划线与笔记'),
            ),
          ],
        ),
      ),
    );
    if (note != null && mounted) {
      await _highlightSelection(
        defaultHighlightArgb,
        note: note.isEmpty ? null : note,
      );
    }
  }

  /// 选区朗读: speaks only the selected text in place — no TTS
  /// page, no mini player. The spoken chunk paints as a
  /// stronger block and the page follows it across pages.
  /// Tapping again (停止) or cancelling/changing the selection
  /// stops it.
  Future<void> _toggleSelectionSpeech() async {
    if (_selectionSpeechActive) {
      await _stopSelectionSpeech();
      return;
    }
    final selection = _selection;
    final text = _selectionText;
    if (selection == null || text.trim().isEmpty) return;
    final chunks = splitSelectionSpeechChunks(text);
    if (chunks.isEmpty) return;
    _selectionSpeechSpan = selection;
    _selectionSpeechChunks = chunks;
    _selectionSpeechChunkNotifier.value = 0;
    _followSelectionSpeechChunk(0);
    if (mounted) setState(() {});
    try {
      await TtsReadingController.instance.speakSelectionChunks(
        repository: widget.repository,
        book: widget.book,
        title: _metas.isEmpty ? widget.book.title : _titleAt(_chapterIndex),
        chunks: [for (final c in chunks) c.text],
      );
    } catch (error) {
      if (mounted) {
        _toast(userFacingErrorMessage(error, '朗读暂时不可用'));
      }
      await _stopSelectionSpeech();
    }
  }

  Future<void> _stopSelectionSpeech() async {
    if (!_selectionSpeechActive) return;
    _selectionSpeechSpan = null;
    _selectionSpeechChunks = const [];
    _selectionSpeechChunkNotifier.value = null;
    if (mounted) setState(() {});
    if (TtsReadingController.instance.isSelectionSpeech) {
      await TtsReadingController.instance.stop();
    }
  }

  void _onSelectionSpeechChanged() {
    if (!_selectionSpeechActive || !mounted) return;
    final controller = TtsReadingController.instance;
    if (!controller.isSelectionSpeech) {
      // Stopped elsewhere (or replaced by chapter TTS).
      _selectionSpeechSpan = null;
      _selectionSpeechChunks = const [];
      _selectionSpeechChunkNotifier.value = null;
      setState(() {});
      return;
    }
    if (controller.state == 'completed' || controller.state == 'error') {
      final error = controller.error;
      unawaited(_stopSelectionSpeech());
      if (controller.state == 'error' && error.isNotEmpty) {
        _toast(error);
      }
      return;
    }
    final index = controller.chunkIndex.clamp(
      0,
      _selectionSpeechChunks.length - 1,
    );
    if (_selectionSpeechChunkNotifier.value != index) {
      _selectionSpeechChunkNotifier.value = index;
      _followSelectionSpeechChunk(index);
    }
  }

  /// Flips to the page holding the spoken chunk's start, so a
  /// cross-page selection's progress block stays visible.
  void _followSelectionSpeechChunk(int index) {
    final span = _selectionSpeechSpan;
    if (span == null || index >= _selectionSpeechChunks.length) return;
    final texts = [for (final b in _blocks) b.text];
    final anchor = anchorForSelectionTextOffset(
      span,
      texts,
      _selectionSpeechChunks[index].start,
    );
    for (var i = 0; i < _pages.length; i++) {
      final contains = _pages[i].fragments.any(
        (f) =>
            f.blockIndex == anchor.blockIndex &&
            anchor.offset >= f.start &&
            anchor.offset < f.end,
      );
      if (contains) {
        if (i != _pageIndex) _jumpToReaderPage(i);
        return;
      }
    }
  }

  /// 字典（batch168）：内置必应词典抽屉查词，不再跳转
  /// 系统词典。规则在设置「字典规则」管理。
  Future<void> _defineSelection() async {
    var text = _selectionText.trim();
    if (text.isEmpty) return;
    if (!looksLikeHeadword(text)) {
      final word = wordRangeAt(text, 0, cjkWindow: 6);
      text = text.substring(word.start, word.end);
    }
    await showDictionarySheet(
      _readerContext,
      word: text,
      repository: widget.repository,
    );
  }

  Future<void> _openBookSearch({String initialQuery = ''}) async {
    _selection = null;
    _selectionNotifier.value = null;
    _setChromeVisible(false);
    final hit = await Navigator.of(context).push<BookSearchHit>(
      MoliPageRoute<BookSearchHit>(
        builder: (_) => BookSearchScreen(
          book: widget.book,
          repository: widget.repository,
          initialQuery: initialQuery,
        ),
      ),
    );
    if (!mounted || hit == null) return;
    if (hit.chapterIndex == _chapterIndex) {
      _jumpToReaderPage(
        findPageForAnchor(_pages, hit.blockIndex, hit.startOffset),
      );
      _anchorBlock = hit.blockIndex;
      _anchorOffset = hit.startOffset;
      _schedulePersist();
    } else {
      await _goToChapter(
        hit.chapterIndex,
        landing: _ChapterLanding.anchor(hit.blockIndex, hit.startOffset),
        directJump: true,
      );
    }
  }

  Future<void> _openHighlights() async {
    _closeChrome();
    await Navigator.of(context).push(
      MoliPageRoute<void>(
        builder: (_) => HighlightsScreen(
          repository: widget.repository,
          bookId: widget.book.id,
        ),
      ),
    );
    if (mounted) await _loadChapterHighlights();
  }

  /// Pre-decodes images on the neighbouring pages at display size so
  /// turning onto a pure-image page is as smooth as a text page.
  /// 1.0.4: also precaches the chapter background artwork (the
  /// full-page illustration case, previously never precached) and
  /// prewarms the adjacent chapter near a boundary. Decode is
  /// bounded by both display width and height (fit policy), so a
  /// tall full-page image no longer decodes an oversized bitmap.
  void _precacheAdjacentImages(BuildContext context, _ReaderLayout layout) {
    if (_pages.isEmpty) return;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    // Guard key: chapter + pagination signature + asset + decode size
    // + DPR (1.0.5). Same asset at a new size must re-precache; same
    // everything must not re-request a decode every page turn.
    bool precache(
      String assetKey,
      Uint8List bytes,
      double displayWidth,
      double? displayHeight,
    ) {
      final key = [
        _chapterIndex,
        _paginatedSignature,
        assetKey,
        displayWidth.round(),
        displayHeight?.round(),
        dpr,
      ].join('|');
      if (!_precachedImageKeys.add(key)) return false;
      unawaited(
        precacheImage(
          decodedPageImageProvider(bytes, displayWidth, displayHeight, dpr),
          context,
        ).catchError((_) {
          _precachedImageKeys.remove(key);
        }),
      );
      return true;
    }

    // Chapter background artwork fills the whole screen; decode it
    // ahead at exactly the size the background widget requests, with
    // BOTH dimensions bounded (1.0.9): width-only decoding let a tall
    // background plate decode far taller than the screen — the same
    // full-image-page hitch 1.0.4 fixed for body images.
    final background = _backgroundBytes;
    if (background != null && !looksLikeSvgBytes(background)) {
      precache(
        'background:${background.length}',
        background,
        MediaQuery.sizeOf(context).width,
        MediaQuery.sizeOf(context).height,
      );
    }
    for (final delta in const [-1, 0, 1, 2]) {
      final index = _pageIndex + delta;
      if (index < 0 || index >= _pages.length) continue;
      for (final fragment in _pages[index].fragments) {
        if (!fragment.isImage ||
            fragment.blockIndex < 0 ||
            fragment.blockIndex >= _blocks.length) {
          continue;
        }
        final block = _blocks[fragment.blockIndex];
        final assetId = block.assetId;
        if (assetId == null || block.isSvg || block.svgText != null) {
          continue;
        }
        final bytes = _assets[assetId];
        if (bytes == null || looksLikeSvgBytes(bytes)) continue;
        precache('$assetId', bytes, layout.contentWidth, fragment.height);
      }
    }
    // Near a chapter boundary, warm the neighbouring chapter: its
    // content (DB/zip) and its edge images decode before the turn.
    if (_pageIndex >= _pages.length - 2) {
      _prewarmChapter(context, layout, _chapterIndex + 1, fromStart: true);
    }
    if (_pageIndex <= 1) {
      _prewarmChapter(context, layout, _chapterIndex - 1, fromStart: false);
    }
  }

  void _prewarmChapter(
    BuildContext context,
    _ReaderLayout layout,
    int index, {
    required bool fromStart,
  }) {
    if (index < 0 || index >= _metas.length) return;
    final prewarmKey = [
      index,
      _paginatedSignature,
      layout.contentWidth.round(),
      layout.contentHeight.round(),
    ].join('|');
    if (!_prewarmedChapterKeys.add(prewarmKey)) return;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final screenWidth = MediaQuery.sizeOf(context).width;
    final screenHeight = MediaQuery.sizeOf(context).height;
    unawaited(() async {
      try {
        final fetched = await _fetchChapterData(index);
        final loaded = fetched.loaded;
        if (!mounted) return;
        // 1.1.0: an edit/refresh evicted this prewarm while it was in
        // flight — finish quietly instead of restoring the old chapter.
        if (!_prewarmedChapterKeys.contains(prewarmKey)) return;
        // Pre-paginate the neighbour (1.0.6): crossing the boundary
        // then knows its landing page before revealing anything and
        // never pays the measure on the turn frame. Chunked
        // (1.0.16): prewarming is idle work and must not block a
        // frame of the chapter actually being read; a chapter
        // switch or layout/settings change (signature drift)
        // cancels it and the key is released for a later retry.
        final chapterGeneration = _chapterGeneration;
        final signature = _paginationSignature(
          index,
          fetched.row.id,
          layout.contentWidth,
          layout.contentHeight,
        );
        final pages = await _paginateChapterChunked(
          index,
          fetched.row.id,
          loaded.blocks,
          layout.contentWidth,
          layout.contentHeight,
          isCancelled: () =>
              !mounted ||
              chapterGeneration != _chapterGeneration ||
              signature !=
                  _paginationSignature(
                    index,
                    fetched.row.id,
                    layout.contentWidth,
                    layout.contentHeight,
                  ),
        );
        if (pages == null) {
          _prewarmedChapterKeys.remove(prewarmKey);
          return;
        }
        if (!_prewarmedChapterKeys.contains(prewarmKey)) {
          return;
        }
        // Landing-page snapshot for the boundary finger-follow drag
        // (1.0.7): the neighbour page must
        // already exist before the finger reaches the chapter edge.
        if (pages.isNotEmpty) {
          final landing = fromStart ? 0 : pages.length - 1;
          final snapshot = _snapshotOf(
            pages: pages,
            blocks: loaded.blocks,
            assets: loaded.assets,
            pageIndex: landing,
            chapterTitle: _titleAt(index),
            backgroundBytes: fetched.backgroundBytes,
            backgroundSvgText: fetched.backgroundSvgText,
            highlights: fetched.highlights,
            percent: _percentAt(
              chapterIndex: index,
              blocks: loaded.blocks,
              anchorBlock: pages[landing].startBlockIndex,
              anchorOffset: pages[landing].startOffset,
              atBookEnd:
                  index == _metas.length - 1 && landing == pages.length - 1,
            ),
          );
          _neighbourSnapshots[index] = (
            signature: _paginationSignature(
              index,
              fetched.row.id,
              layout.contentWidth,
              layout.contentHeight,
            ),
            rowId: fetched.row.id,
            snapshot: snapshot,
          );
          if (mounted &&
              _boundaryDragging &&
              _boundaryIncoming == null &&
              _chapterIndex + _boundaryDirection == index) {
            setState(() => _boundaryIncoming = snapshot);
          }
        }
        // Prewarming must respect the resident-byte budget too: a huge
        // neighbour chapter evicts rather than pinning its bytes; its
        // edge images still precache into the bounded image cache.
        _trimChapterCache(_chapterIndex);
        final blocks = fromStart
            ? loaded.blocks.take(8)
            : loaded.blocks.reversed.take(8);
        for (final block in blocks) {
          if (block.type != BlockType.image ||
              block.isSvg ||
              block.svgText != null ||
              block.assetId == null) {
            continue;
          }
          final bytes = loaded.assets[block.assetId];
          if (bytes == null || looksLikeSvgBytes(bytes)) continue;
          final isBackground = block.imageRole == 'background';
          unawaited(
            precacheImage(
              decodedPageImageProvider(
                bytes,
                isBackground ? screenWidth : layout.contentWidth,
                // Background plates are double-bounded too (1.0.9).
                isBackground ? screenHeight : layout.contentHeight,
                dpr,
              ),
              context,
            ).catchError((_) {}),
          );
        }
      } catch (_) {
        _prewarmedChapterKeys.remove(prewarmKey);
      }
    }());
  }

  // ---------------------------------------------------------------------------
  // Sheets
  // ---------------------------------------------------------------------------

  /// 白天/黑夜切换 (1.0.10): there is no dark reading palette any
  /// more （墨夜 removed; 'ink' would normalise back to 素白 and the
  /// button would do nothing), so this toggles the app-wide
  /// appearance and the reader page follows via [readerPaletteFor].
  /// The chosen light palette （素白/月灰/宣纸） is untouched and returns
  /// exactly as left when switching back to 白天.
  void _toggleNight() {
    // Base the toggle on the palette actually painted: during the
    // app-wide theme cross-fade Theme brightness still reports the
    // old endpoint for its first half, which would swallow a quick
    // second tap.
    final isDark =
        _palettePin?.isDark ??
        _displayPalette?.isDark ??
        Theme.of(context).brightness == Brightness.dark;
    final next = isDark ? MoliAppearanceMode.light : MoliAppearanceMode.dark;
    // Setting the mode fires _onAppearanceChanged, which pins the
    // endpoint palette; the whole reader page switches instantly on
    // the next frame while the rest of the app cross-fades.
    MoliAppearance.mode.value = next;
    unawaited(
      widget.repository
          .setSetting(MoliAppearance.settingKey, next.id)
          .catchError((Object _) {
            if (mounted) showMoliSnackBar(context, '外观保存失败，重启后可能恢复');
          }),
    );
  }

  /// 换源（batch87）：跨书籍扩展搜同名同作者，选定后迁移
  /// 进度/书签/划线并以新来源重开阅读器。本地书明确提示。
  Future<void> _openChangeSource() async {
    if (widget.book.format != 'extension' ||
        parseExtensionBookId(widget.book.id) == null) {
      showMoliSnackBar(context, '本地书籍不能换源');
      return;
    }
    ExtensionStore store;
    try {
      store = Provider.of<ExtensionStore>(context, listen: false);
    } catch (_) {
      store = ExtensionStore(widget.repository);
    }
    final result = await showChangeSourceSheet(
      _readerContext,
      store: store,
      repository: widget.repository,
      book: widget.book,
      currentChapterIndex: _chapterIndex,
      currentChapterTitle: _metas.isEmpty ? '' : _titleAt(_chapterIndex),
    );
    if (result == null || !mounted) return;
    final newBook = await widget.repository.getBook(result.bookId);
    if (!mounted) return;
    if (newBook == null) {
      showMoliSnackBar(context, '换源后书籍记录不可用');
      return;
    }
    ReaderScreen.clearBookCaches(widget.book.id);
    await Navigator.of(context).pushReplacement(
      MoliPageRoute<void>(
        builder: (_) => ReaderScreen(
          book: newBook,
          repository: widget.repository,
          initialChapter: result.chapterIndex,
        ),
      ),
    );
  }

  /// Sample of the current page for the typography live preview:
  /// real chapter text, so font/size/spacing changes read exactly as
  /// they will on the page.
  /// 阅读设置面板 (1.0.10): the reading section that used to live on
  /// the shelf settings page, now inside the reader. Bottom-bar 设置
  /// and the auto-turn control panel's 设置 open this same sheet.
  Future<void> _openReaderSettingsSheet() async {
    final autoController = TextEditingController(
      text:
          '${_autoTurnOn ? _settings.autoTurnSeconds : _menuPrefs.lastAutoTurnSeconds}',
    );
    String? autoError;
    await showMoliSheet<void>(
      context: _readerContext,
      builder: (sheetContext) {
        return ControllerOwner(
          controllers: [autoController],
          child: StatefulBuilder(
            builder: (context, setSheetState) {
              final scheme = Theme.of(context).colorScheme;

              void refresh() => setSheetState(() {});

              Widget switchRow({
                required String label,
                String? hint,
                required bool value,
                required ValueChanged<bool> onChanged,
              }) {
                return ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 56),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Text(
                              label,
                              style: MoliType.sans(
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                                color: scheme.onSurface,
                              ),
                            ),
                            if (hint != null) ...[
                              const SizedBox(height: 4),
                              Text(
                                hint,
                                style: MoliType.sans(
                                  fontSize: 12,
                                  height: 1.4,
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      const SizedBox(width: 12),
                      Switch(
                        value: value,
                        onChanged: (v) {
                          onChanged(v);
                          refresh();
                        },
                      ),
                    ],
                  ),
                );
              }

              Widget numberRow({
                required Key fieldKey,
                required TextEditingController controller,
                required String label,
                required String suffix,
                required String? error,
                required VoidCallback onApply,
              }) {
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: TextField(
                        key: fieldKey,
                        controller: controller,
                        keyboardType: TextInputType.number,
                        textInputAction: TextInputAction.done,
                        onSubmitted: (_) => onApply(),
                        decoration: InputDecoration(
                          labelText: label,
                          suffixText: suffix,
                          errorText: error,
                          border: const OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    SizedBox(
                      height: 48,
                      child: FilledButton(
                        onPressed: onApply,
                        child: const Text('确定'),
                      ),
                    ),
                  ],
                );
              }

              void applyAutoSeconds() {
                final seconds = parseAutoTurnSecondsInput(autoController.text);
                if (seconds == null) {
                  setSheetState(
                    () => autoError =
                        '请输入 $minAutoTurnSeconds–$maxAutoTurnSeconds 秒',
                  );
                  return;
                }
                setSheetState(() => autoError = null);
                setState(() {
                  _sleepFired = false;
                  _sleepDimAlpha = 0;
                });
                _applySessionSettings(
                  _settings.copyWith(autoTurnSeconds: seconds),
                );
                _updateMenuPrefs(
                  _menuPrefs.copyWith(lastAutoTurnSeconds: seconds),
                );
                refresh();
              }

              // Drawer spec: min 35% screen height, content-sized up
              // to the shared sheet cap, internal scroll beyond that
              // (showMoliSheet owns the cap/animation).
              return ConstrainedBox(
                constraints: BoxConstraints(
                  minHeight:
                      MediaQuery.sizeOf(context).height *
                      MoliDrawerSpec.minHeightFactor,
                ),
                child: SafeArea(
                  top: false,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const SheetHeading(overline: 'READING', title: '阅读设置'),
                      Flexible(
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.fromLTRB(
                            MoliSpace.sheetInset,
                            0,
                            MoliSpace.sheetInset,
                            24,
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              switchRow(
                                label: '自动翻页',
                                value: _autoTurnOn,
                                onChanged: (on) {
                                  if (on) {
                                    setState(() {
                                      _sleepFired = false;
                                      _sleepDimAlpha = 0;
                                    });
                                    _applySessionSettings(
                                      _settings.copyWith(
                                        autoTurnSeconds:
                                            _menuPrefs.lastAutoTurnSeconds,
                                      ),
                                    );
                                  } else {
                                    _applySessionSettings(
                                      _settings.copyWith(autoTurnSeconds: 0),
                                    );
                                  }
                                },
                              ),
                              if (_autoTurnOn) ...[
                                const SizedBox(height: 12),
                                numberRow(
                                  fieldKey: const ValueKey(
                                    'reader-auto-seconds-input',
                                  ),
                                  controller: autoController,
                                  label: '自定义间隔',
                                  suffix: '秒',
                                  error: autoError,
                                  onApply: applyAutoSeconds,
                                ),
                              ],
                              const _GroupHeading(title: '屏幕与按键'),
                              switchRow(
                                label: '屏幕常亮',
                                value: _settings.keepScreenOn,
                                onChanged: (on) => _applySessionSettings(
                                  _settings.copyWith(keepScreenOn: on),
                                ),
                              ),
                              const SizedBox(height: 8),
                              switchRow(
                                label: '隐藏状态栏',
                                value: _menuPrefs.hideStatusBar,
                                onChanged: (on) => _updateMenuPrefs(
                                  _menuPrefs.copyWith(hideStatusBar: on),
                                ),
                              ),
                              switchRow(
                                label: '音量键翻页',
                                value: _settings.volumeKeyTurn,
                                onChanged: (on) => _applySessionSettings(
                                  _settings.copyWith(volumeKeyTurn: on),
                                ),
                              ),
                              const _GroupHeading(title: '进度条'),
                              Wrap(
                                spacing: 8,
                                runSpacing: 8,
                                children: [
                                  for (final mode
                                      in ReaderProgressBarMode.values)
                                    _TogglePill(
                                      label: mode.label,
                                      selected:
                                          _menuPrefs.progressBarMode == mode,
                                      onTap: () {
                                        _seekSliderValue.value = null;
                                        _updateMenuPrefs(
                                          _menuPrefs.copyWith(
                                            progressBarMode: mode,
                                          ),
                                        );
                                        refresh();
                                      },
                                    ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        );
      },
    );
    if (!mounted) return;
    _applySystemBars();
  }

  /// 界面面板 (1.0.10): ReaderInterfacePanel owns the 「界面」 title
  /// and all appearance/typography controls. Slider drags report
  /// through onChangedDebounced (140ms, so re-pagination does not
  /// chase every tick); discrete changes and slider release report
  /// through onChanged and apply immediately.
  Future<void> _openInterfaceSheet() async {
    var draft = _settings;
    Timer? applyTimer;
    // Immersive layout-slider drag (batch235): one controller
    // shared by this sheet, the panel and its nested sub-sheets
    // so every drawer layer fades while a slider is dragged and
    // only that row floats over the body text. Reference-counted
    // by its holders; never disposed here.
    final immersive = MoliSheetImmersiveController();
    await showMoliSheet<void>(
      context: _readerContext,
      immersiveController: immersive,
      builder: (sheetContext) => ReaderInterfacePanel(
        immersiveController: immersive,
        settings: draft,
        onChanged: (next) {
          applyTimer?.cancel();
          draft = next;
          _applySettings(next);
        },
        onChangedDebounced: (next) {
          draft = next;
          applyTimer?.cancel();
          applyTimer = Timer(const Duration(milliseconds: 140), () {
            if (mounted) _applySettings(draft);
          });
        },
      ),
    );
    // Sheet closed with a debounced slider change still pending: apply it
    // now rather than dropping the reader's last adjustment.
    applyTimer?.cancel();
    if (mounted) _applySettings(draft);
    _flushSettings();
  }

  bool get _currentPageBookmarked => _bookmarks.any(
    (b) =>
        b.chapterIndex == _chapterIndex &&
        b.blockIndex == _anchorBlock &&
        b.charOffset == _anchorOffset,
  );

  Future<void> _toggleBookmark() async {
    final existing = _bookmarks.where(
      (b) =>
          b.chapterIndex == _chapterIndex &&
          b.blockIndex == _anchorBlock &&
          b.charOffset == _anchorOffset,
    );
    try {
      if (existing.isNotEmpty) {
        await widget.repository.deleteBookmark(existing.first.id);
        _toast('已取消书签');
      } else {
        final page = _pages.isEmpty
            ? null
            : _pages[(_pendingTapTarget ?? _pageIndex).clamp(
                0,
                _pages.length - 1,
              )];
        final excerpt = page?.plainText(_blocks, maxChars: 68) ?? '';
        await widget.repository.addBookmark(
          bookId: widget.book.id,
          chapterIndex: _chapterIndex,
          blockIndex: _anchorBlock,
          charOffset: _anchorOffset,
          chapterTitle: _titleAt(_chapterIndex),
          excerpt: excerpt.isEmpty ? '（本页没有文字）' : excerpt,
        );
        _toast('已加入书签');
      }
      _bookmarks = await widget.repository.listBookmarks(widget.book.id);
    } catch (error) {
      if (mounted) {
        _toast(userFacingErrorMessage(error, '书签操作失败，请重试。'));
      }
      return;
    }
    if (mounted) setState(() {});
  }

  Future<void> _showReaderMoreMenu() async {
    final bookmarked = _currentPageBookmarked;
    await showMoliSheet<void>(
      context: _readerContext,
      builder: (sheetContext) {
        Widget action({
          required Key key,
          required IconData icon,
          required String label,
          required VoidCallback onTap,
        }) {
          return ListTile(
            key: key,
            leading: Icon(icon),
            title: Text(label, style: MoliType.sans(fontSize: 15)),
            contentPadding: const EdgeInsets.symmetric(horizontal: 20),
            onTap: () {
              Navigator.of(sheetContext).pop();
              onTap();
            },
          );
        }

        return SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 6, 12, 14),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      '更多功能',
                      style: MoliType.serif(
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
                ExtensionButtonTiles(
                  repository: widget.repository,
                  place: 'reader.menu',
                  bookId: widget.book.id,
                  chapterId: _chapterIndex >= 0 && _chapterIndex < _metas.length
                      ? _metas[_chapterIndex].locator
                      : null,
                ),
                action(
                  key: const ValueKey('reader-open-detail'),
                  icon: Icons.info_outline_rounded,
                  label: '进入详情页',
                  onTap: () => unawaited(
                    openBookDetailPage(
                      _readerContext,
                      book: widget.book,
                      repository: widget.repository,
                    ),
                  ),
                ),
                action(
                  key: const ValueKey('reader-add-bookmark'),
                  icon: bookmarked
                      ? Icons.bookmark_remove_outlined
                      : Icons.bookmark_add_outlined,
                  label: bookmarked ? '取消书签' : '加入书签',
                  onTap: () => unawaited(_toggleBookmark()),
                ),
                action(
                  key: const ValueKey('reader-highlights'),
                  icon: Icons.format_quote_rounded,
                  label: '划线与笔记',
                  onTap: () => unawaited(_openHighlights()),
                ),
                if (widget.book.format == 'extension')
                  action(
                    key: const ValueKey('reader-copy-chapter-url'),
                    icon: Icons.link_rounded,
                    label: '复制章节网址',
                    onTap: () => unawaited(_copyChapterUrl()),
                  ),
                action(
                  key: const ValueKey('reader-edit-content'),
                  icon: Icons.edit_note_rounded,
                  label: '编辑内容',
                  onTap: () => unawaited(_editChapterContent()),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Future<void> _refreshCurrentPage() async {
    if (_refreshingPage) return;
    final landing = _pages.isEmpty
        ? const _ChapterLanding.firstPage()
        : _ChapterLanding.anchor(
            _pages[_pageIndex.clamp(0, _pages.length - 1)].startBlockIndex,
            _pages[_pageIndex.clamp(0, _pages.length - 1)].startOffset,
          );
    setState(() => _refreshingPage = true);
    final started = DateTime.now();
    try {
      // 扩展书：刷新必须重新向扩展拉正文覆盖 DB 缓存，否则只重读
      // 缓存、乱码/旧文刷不掉。拉取失败保留旧正文并明确报错。
      if (widget.book.format == 'extension') {
        try {
          final chapter = await widget.repository.getChapter(
            widget.book.id,
            _chapterIndex,
          );
          if (chapter == null) throw StateError('章节不存在');
          await widget.repository.refreshExtensionChapterContent(
            widget.book,
            chapter,
          );
        } catch (e) {
          if (mounted) _toast('刷新正文失败，已保留原正文：$e');
          return;
        }
      }
      // 1.1.0: a refresh has to re-read the chapter from the repository.
      // Without dropping the content future (and the scroll-window splice)
      // _goToChapter handed back the same cached chapter, so the button
      // looked like it did nothing.
      _evictChapterContent(_chapterIndex);
      await _goToChapter(
        _chapterIndex,
        landing: landing,
        keepChrome: true,
        directJump: true,
      );
      // A local re-read can finish inside one frame; keep the small
      // spinner on screen long enough to register as feedback.
      const minimumVisible = Duration(milliseconds: 360);
      final elapsed = DateTime.now().difference(started);
      if (elapsed < minimumVisible) {
        await Future<void>.delayed(minimumVisible - elapsed);
      }
    } finally {
      if (mounted) setState(() => _refreshingPage = false);
    }
  }

  /// 解析某章原网址：扩展书章节 locator/extra.url 即源站地址，
  /// 先看章节行 locator，再从 ext_book 元数据按 locator 对齐
  /// 取 extra.url 或章节 id。只认 http(s) 地址，其余返回 null
  /// （胶囊不显示、复制提示无网址）。
  Future<String?> _resolveChapterUrl(int chapterIndex) async {
    final chapter = await widget.repository.getChapter(
      widget.book.id,
      chapterIndex,
    );
    String? url;
    final locator = chapter?.locator;
    if (locator != null && locator.startsWith('http')) url = locator;
    if (url == null) {
      var metaChapters = _metaChaptersCache;
      if (metaChapters == null) {
        final raw = await widget.repository.getSetting(
          'ext_book:${widget.book.id}',
        );
        if (raw != null) {
          final meta = (jsonDecode(raw) as Map).cast<String, dynamic>();
          metaChapters = meta['chapters'] as List? ?? const [];
          _metaChaptersCache = metaChapters;
        }
      }
      if (metaChapters != null) {
        for (var i = 0; i < metaChapters.length; i++) {
          final c = metaChapters[i];
          // 正文现取落库后 locator 被清（replaceChapterContent），
          // 此时按章节序号对齐元数据取原网址。
          if (c is Map &&
              (locator != null ? '${c['id']}' == locator : i == chapterIndex)) {
            final extra = c['extra'];
            // 本章 API/原文地址声明优先（extra 任一键）。
            if (extra is Map) {
              for (final key in ['url', 'href', 'link', 'apiUrl', 'api']) {
                final v = extra[key]?.toString();
                if (v != null && v.startsWith('http')) {
                  url = v;
                  break;
                }
              }
            }
            if (url == null && '${c['id']}'.startsWith('http')) {
              url = '${c['id']}';
            }
            break;
          }
        }
      }
    }
    if (url != null && url.startsWith('http')) return url;
    // API 型扩展章节只是 id：显来源地址（homepage/baseUrl +
    // 章节标识），胶囊不空白，与漫画容器一致。
    try {
      final raw = await widget.repository.getSetting(
        'ext_book:${widget.book.id}',
      );
      if (raw != null) {
        final meta = (jsonDecode(raw) as Map).cast<String, dynamic>();
        for (final key in ['homepage', 'baseUrl', 'url']) {
          final base = meta[key]?.toString();
          if (base != null && base.startsWith('http')) {
            final chapterId = (locator != null && locator.isNotEmpty)
                ? locator
                : '${chapterIndex + 1}';
            // API 型无声明地址：拼 homepage + 章节 id。
            return '${base.replaceAll(RegExp(r'/+$'), '')}/${chapterId.replaceAll(RegExp(r'^/+'), '')}';
          }
        }
        final extensionId = meta['extensionId']?.toString();
        if (extensionId != null && extensionId.isNotEmpty) {
          return '$extensionId · 章节 ${locator ?? chapterIndex + 1}';
        }
      }
    } catch (_) {}
    return null;
  }

  /// 按章节缓存的解析 Future（见 [_chapterUrlFuture]）。
  /// [force] 时丢弃缓存重解析——复制动作走这条，刷新章节后
  /// locator 变了也能拿到新地址；胶囊的 FutureBuilder 随之更新。
  Future<String?> _chapterUrlFutureFor(int chapterIndex, {bool force = false}) {
    if (force ||
        _chapterUrlChapter != chapterIndex ||
        _chapterUrlFuture == null) {
      _chapterUrlChapter = chapterIndex;
      _chapterUrlFuture = _resolveChapterUrl(chapterIndex);
    }
    return _chapterUrlFuture!;
  }

  /// 复制章节网址：复制按钮点击直接传已解析的 [knownUrl]；更多菜单
  /// 入口无参，强制重解析当前章。无网址/失败都 toast，不静默。
  Future<void> _copyChapterUrl([String? knownUrl]) async {
    try {
      final url =
          knownUrl ?? await _chapterUrlFutureFor(_chapterIndex, force: true);
      if (url == null || url.isEmpty) {
        if (mounted) _toast('本章没有可复制的网址');
        return;
      }
      await Clipboard.setData(ClipboardData(text: url));
      if (mounted) _toast('章节网址已复制');
    } catch (error) {
      if (mounted) {
        _toast(userFacingErrorMessage(error, '复制失败，请重试。'));
      }
    }
  }

  /// 主菜单顶部栏正下方的章节原网址胶囊：显示当前章原
  /// 网址 + 复制图标，只有复制按钮点击复制，网址可左右
  /// 滑动、点网址框不复制。仅扩展书进树（调用处已判
  /// format），解析不到 http 网址（或解析失败）时占位为零；
  /// 显示/可点与否由外层 chrome 的透明度/IgnorePointer 统一
  /// 控制，即菜单展开才露面。固定 overlay 与 wholePageTurn
  /// 共用同一顶部 Column，两模式都带。
  Widget _buildChapterUrlCapsule(ReadingPalette palette) {
    final light = !palette.isDark;
    final border = light
        ? palette.divider
        : Colors.white.withValues(alpha: 0.16);
    return FutureBuilder<String?>(
      future: widget.book.format == 'extension'
          ? _chapterUrlFutureFor(_chapterIndex)
          : Future<String?>.value(null),
      builder: (context, snapshot) {
        final url = snapshot.data;
        final hasUrl = url != null && url.isNotEmpty;
        return Padding(
          padding: const EdgeInsets.fromLTRB(14, 8, 14, 0),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // 复制图标+原文地址同一胶囊，只有复制按钮
              // 点击复制，网址可左右滑动、点框不复制；
              // 刷新在胶囊右侧（与漫画容器同一行设计）。左侧留
              // 48+8 与顶部返回钮对齐，胶囊左右与顶部书名
              // 胶囊齐平，高 36 与刷新钮同高。
              const SizedBox(width: 48),
              const SizedBox(width: 8),
              Expanded(
                // 高 36，与刷新钮同高。
                child: Padding(
                  padding: EdgeInsets.zero,
                  child: Material(
                    key: const ValueKey('reader-chapter-url'),
                    color: palette.surface,
                    shape: StadiumBorder(
                      side: BorderSide(color: border, width: 0.8),
                    ),
                    elevation: light ? 2 : 0,
                    shadowColor: Colors.black.withValues(alpha: 0.24),
                    clipBehavior: Clip.antiAlias,
                    child: SizedBox(
                      height: 36,
                      child: Row(
                        children: [
                          const SizedBox(width: 4),
                          Semantics(
                            button: true,
                            label: '复制原文地址',
                            child: InkWell(
                              key: const ValueKey('reader-copy-url'),
                              onTap: () => unawaited(_copyChapterUrl(url)),
                              splashColor: palette.text.withValues(alpha: 0.08),
                              highlightColor: palette.text.withValues(
                                alpha: 0.05,
                              ),
                              customBorder: const CircleBorder(),
                              child: SizedBox(
                                width: 38,
                                height: 36,
                                child: Icon(
                                  Icons.content_copy_rounded,
                                  size: 16,
                                  color: palette.secondary,
                                ),
                              ),
                            ),
                          ),
                          Expanded(
                            // 点网址框不复制（吸收点击不关菜单），
                            // 左右滑动看长地址。
                            child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: () {},
                              child: SingleChildScrollView(
                                key: const ValueKey(
                                  'reader-chapter-url-scroll',
                                ),
                                scrollDirection: Axis.horizontal,
                                child: Padding(
                                  padding: const EdgeInsets.only(right: 14),
                                  child: SizedBox(
                                    height: 36,
                                    child: Align(
                                      alignment: Alignment.centerLeft,
                                      child: Text(
                                        hasUrl
                                            ? url
                                            : widget.book.format == 'extension'
                                            ? '原文网址'
                                            : '本地书籍',
                                        maxLines: 1,
                                        softWrap: false,
                                        style: MoliType.sans(
                                          fontSize: 11.5,
                                          color: palette.secondary,
                                          height: 1.15,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                          Semantics(
                            button: true,
                            label: '刷新页面',
                            child: InkWell(
                              key: const ValueKey('reader-refresh'),
                              onTap: _refreshCurrentPage,
                              splashColor: palette.text.withValues(alpha: 0.08),
                              highlightColor: palette.text.withValues(
                                alpha: 0.05,
                              ),
                              customBorder: const CircleBorder(),
                              child: SizedBox(
                                width: 38,
                                height: 36,
                                child: Icon(
                                  Icons.refresh_rounded,
                                  size: 18,
                                  color: palette.secondary,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 4),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              // 右侧 48 位：带登录的扩展显示登录按钮（batch193），
              // 没登录占位同宽，胶囊与顶部书名胶囊齐平不变。
              const SizedBox(width: 8),
              if (widget.book.format == 'extension')
                ExtensionLoginButton(
                  store: _tocStore,
                  bookId: widget.book.id,
                  onSubmitted: () => unawaited(_refreshCurrentPage()),
                )
              else
                const SizedBox(width: 48),
            ],
          ),
        );
      },
    );
  }

  String get _originalTextKey =>
      'chapter_original:${widget.book.id}:$_chapterIndex';

  Future<void> _editChapterContent() async {
    final source = _blocks
        .where(
          (block) =>
              block.type != BlockType.image &&
              block.type != BlockType.divider &&
              !isCommentBoxBlock(block) &&
              !isHtmlBlockBlock(block) &&
              block.text.trim().isNotEmpty,
        )
        .toList(growable: false);
    if (source.isEmpty) {
      _toast('本章没有可编辑的文字');
      return;
    }
    // 1.1.0: the dialog owns its TextEditingController. Disposing it right
    // after the route future resolves crashed while the dialog was still
    // playing its exit transition ("TextEditingController was used after
    // being disposed"), which also aborted the save/reload frame.
    final currentText = source
        .map((block) => stripParagraphCommentBubble(block.text))
        .join('\n');
    // 真原文：首次编辑保存前快照落库，之后恢复恒为该快照，
    // 不是每次打开编辑时的文本。无快照时原文即当前文本。
    final storedOriginal = await widget.repository.getSetting(_originalTextKey);
    if (!mounted) return;
    final result = await showMoliDialog<String>(
      context: _readerContext,
      builder: (_) => _ChapterEditDialog(
        initialText: currentText,
        originalText: storedOriginal ?? currentText,
      ),
    );
    if (!mounted || result == null) return;
    final lines = result
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n')
        .split('\n')
        .where((line) => line.trim().isNotEmpty)
        .toList(growable: false);
    if (lines.isEmpty) {
      _toast('内容不能为空');
      return;
    }
    final edited = <ContentBlock>[];
    var insertedText = false;
    for (final original in _blocks) {
      if (original.type == BlockType.image ||
          original.type == BlockType.divider ||
          isCommentBoxBlock(original) ||
          isHtmlBlockBlock(original)) {
        edited.add(original);
        continue;
      }
      if (insertedText) continue;
      insertedText = true;
      for (var i = 0; i < lines.length; i++) {
        final template = i < source.length ? source[i] : original;
        edited.add(
          reattachParagraphCommentBubble(
            template,
            _editedChapterBlock(template, lines[i]),
          ),
        );
      }
    }
    try {
      if (storedOriginal == null) {
        await widget.repository.setSetting(_originalTextKey, currentText);
      }
      await widget.repository.replaceChapterContent(
        widget.book.id,
        _chapterIndex,
        edited,
        preserveLocator: widget.book.format == 'extension',
      );
      // 1.1.0: the saved text is in the repository but the reader still
      // held the pre-edit content future, so the screen kept showing the
      // old chapter. Evict it before reloading from the repository.
      _evictChapterContent(_chapterIndex);
      await _goToChapter(
        _chapterIndex,
        landing: const _ChapterLanding.firstPage(),
        keepChrome: true,
        directJump: true,
      );
      if (mounted) _toast('内容已保存');
    } catch (error) {
      if (mounted) {
        _toast(userFacingErrorMessage(error, '保存失败，请重试。'));
      }
    }
  }

  ContentBlock _editedChapterBlock(ContentBlock template, String text) {
    if (template.type == BlockType.heading) {
      return ContentBlock.heading(text, level: template.level ?? 2);
    }
    if (template.type == BlockType.quote) {
      return ContentBlock.quote(text);
    }
    return ContentBlock.paragraph(text);
  }

  Future<void> _openTtsScreen() async {
    await Navigator.of(context).push<void>(
      MoliPageRoute<void>(
        builder: (_) => TtsScreen(
          repository: widget.repository,
          book: widget.book,
          chapterIndex: _chapterIndex,
          chapterSource: _buildTtsChapterSource(),
          fromReader: true,
        ),
      ),
    );
  }

  /// Reader-local chapter lookup for TTS: the chapter already on screen is
  /// handed over as parsed blocks so playback starts at once instead of
  /// waiting for a repository read; other chapters load from the local
  /// chapter tables.
  TtsChapterSource _buildTtsChapterSource() {
    final chapters = List<ChapterMeta>.unmodifiable(_metas);
    final currentIndex = _chapterIndex;
    final currentBlocks = List<ContentBlock>.unmodifiable(_blocks);
    return TtsChapterSource(
      chapters: chapters,
      load: (meta) async {
        if (meta.index == currentIndex && currentBlocks.isNotEmpty) {
          return LoadedChapterContent(
            blocks: currentBlocks,
            assets: const {},
            fixedLayout: _fixedLayout,
          );
        }
        final row = await _chapterRowFor(meta.index);
        if (row == null) {
          return const LoadedChapterContent(
            blocks: <ContentBlock>[],
            assets: {},
          );
        }
        return _loadChapterFor(row);
      },
    );
  }

  Future<void> _openChaptersSheet() async {
    // 1.0.17: the shared ContentsSheet (目录|书签|划线|笔记),
    // the exact component the detail page's 目录 capsule opens.
    await showMoliSheet<void>(
      context: _readerContext,
      builder: (sheetContext) => ContentsSheet(
        metas: _metas,
        currentIndex: _chapterIndex,
        repository: widget.repository,
        book: widget.book,
        chapterTitleAt: _titleAt,
        tocDescending: _settings.tocDescending,
        onTocOrderChanged: (descending) =>
            _applySettings(_settings.copyWith(tocDescending: descending)),
        onSelectChapter: (i) => _goToChapter(i, directJump: true),
        onSelectBookmark: (b) => _goToChapter(
          b.chapterIndex,
          landing: _ChapterLanding.anchor(b.blockIndex, b.charOffset),
          directJump: true,
        ),
        onSelectHighlight: (h) => _goToChapter(
          h.chapterIndex,
          landing: _ChapterLanding.anchor(h.blockIndex, h.startOffset),
          directJump: true,
        ),
      ),
    );
    if (!mounted) return;
    try {
      _bookmarks = await widget.repository.listBookmarks(widget.book.id);
    } catch (_) {
      // Bookmark badge refresh is best-effort after the sheet.
      return;
    }
    if (mounted) setState(() {});
  }

  // Build
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    // Instant day/night switch: paint the endpoint palette on the
    // first frame. The app-wide AnimatedTheme still cross-fades
    // other pages for 250ms, interpolating the semantic colours;
    // deriving the reader palette from those would gradient the
    // reading background, so snap to the endpoint semantic set and
    // honour the pin set when the appearance changed.
    final theme = Theme.of(context);
    final semantic = MoliSemanticColors.of(context);
    final endpointSemantic = theme.brightness == Brightness.dark
        ? MoliSemanticColors.dark
        : MoliSemanticColors.light;
    final derived = readerPaletteFor(
      settings: _settings,
      brightness: theme.brightness,
      semantic: endpointSemantic,
    );
    var palette = _palettePin ?? derived;
    if (_palettePin != null &&
        theme.brightness == _palettePin!.brightness &&
        semantic.paper == endpointSemantic.paper &&
        semantic.ink == endpointSemantic.ink) {
      // The theme has reached the pinned endpoint; deriving from it
      // now yields the same colours, so the pin can go.
      _palettePin = null;
      palette = derived;
    }
    _displayPalette = palette;
    return _buildWithPalette(context, palette);
  }

  Widget _buildWithPalette(BuildContext context, ReadingPalette palette) {
    final overlay = palette.isDark
        ? SystemUiOverlayStyle.light
        : SystemUiOverlayStyle.dark;
    // One back, done (1.0.11 iron rule; PopScope deleted 1.0.14):
    // no back interception of any kind lives in the reader — the
    // menu and the text selection are overlays on this page, not
    // routes, so the framework predictive-back gesture (manifest
    // enableOnBackInvokedCallback + PredictiveBackPageTransitions-
    // Builder in the theme) pops straight to the shelf in one
    // swipe whether or not they are open, and dispose() flushes
    // progress/settings. The old canPop:true PopScope only
    // duplicated that flush; removing it leaves exactly one
    // framework path. Drawers/dialogs/pushed pages above the
    // reader are their own routes and each closes with its own
    // single back. The other half of the double-back report was
    // immersiveSticky eating the first swipe — see
    // readerSystemUiMode.
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: overlay.copyWith(
        statusBarColor: Colors.transparent,
        systemNavigationBarColor: Colors.transparent,
        systemNavigationBarDividerColor: Colors.transparent,
        systemNavigationBarContrastEnforced: false,
        systemNavigationBarIconBrightness: palette.isDark
            ? Brightness.light
            : Brightness.dark,
      ),
      // Local Theme matching the effective palette: sheets,
      // 目录 and toasts opened from the reader follow the reading
      // brightness instead of staying light at night (or dark by
      // day) when it differs from the global appearance.
      child: Theme(
        // Cached ThemeData (1.0.11): constructing one per build
        // (every menu setState, every palette-animation frame)
        // also churned every Theme dependent in the subtree.
        data: palette.isDark ? _readerDarkTheme : _readerLightTheme,
        child: Scaffold(
          key: _scaffoldKey,
          // The reader itself has no text field; sheets pad for
          // the keyboard themselves (showMoliSheet). Resizing
          // here would change the page geometry — and re-paginate
          // — whenever a sheet keyboard opens (1.0.11).
          resizeToAvoidBottomInset: false,
          backgroundColor: palette.background,
          body: Focus(
            autofocus: true,
            onKeyEvent: _handleKey,
            child: _buildBody(context, palette),
          ),
        ),
      ),
    );
  }

  Widget _pageChrome(
    _ReaderLayout layout,
    ReadingPalette palette, {
    required String chapterTitle,
    required int pageIndex,
    required int pageCount,
    required double percent,
  }) {
    return ExcludeSemantics(
      child: IgnorePointer(
        // Only this chrome rebuilds on the minute tick (1.0.16).
        child: ValueListenableBuilder<({DateTime now, int? battery})>(
          valueListenable: _infoClock,
          builder: (context, info, _) => _ReaderPageChrome(
            layout: layout,
            palette: palette,
            book: widget.book,
            chapterTitle: chapterTitle,
            settings: _settings,
            pageIndex: pageIndex,
            pageCount: pageCount,
            percent: percent,
            batteryPercent: info.battery,
            now: info.now,
          ),
        ),
      ),
    );
  }

  /// Header/footer layer (1.0.18; whole-page slide 1.0.22): ONE
  /// fixed layer for 滚动/无动画 only — 滑动/覆盖 pages carry
  /// their own header/footer and travel as complete pages. Its
  /// information (chapter
  /// title / page / percent) follows the real scroll position
  /// live: the page nearest the viewport centre owns the chrome,
  /// so crossing a page or chapter boundary updates it mid-scroll,
  /// not on settle. (Before, each page carried its own chrome
  /// travelling with it: duplicated headers/footers mid-cover and
  /// chrome sliding away in vertical mode — user device reports.)
  Widget _chromeOverlay(
    _ReaderLayout layout,
    ReadingPalette palette,
    double width,
  ) {
    if (_pages.isEmpty) return const SizedBox.shrink();
    return AnimatedBuilder(
      animation: Listenable.merge([
        _pageMotionTick,
        _chapterSlideController,
        _boundaryDispPx,
      ]),
      builder: (context, _) {
        // Resolve whose page the viewport centre is on right now.
        final snapshot = _turnFromSnapshot;
        ({
          String chapterTitle,
          int pageIndex,
          int pageCount,
          double percent,
          bool isVolume,
        })
        info;
        if (snapshot != null) {
          // Chapter transition: t is the eased travel fraction;
          // past halfway the incoming chapter owns the centre.
          final t = _chapterSlideController.value;
          info = t >= 0.5
              ? (
                  chapterTitle: _titleAt(_chapterIndex),
                  pageIndex: _pageIndex,
                  pageCount: _pages.length,
                  percent: _percentForPage(_pageIndex),
                  isVolume: _pages[_pageIndex.clamp(0, _pages.length - 1)]
                      .isVolumePage,
                )
              : (
                  chapterTitle: snapshot.chapterTitle,
                  pageIndex: snapshot.pageIndex,
                  pageCount: snapshot.pages.length,
                  percent: snapshot.percent,
                  isVolume: snapshot.page.isVolumePage,
                );
        } else if (_boundaryDragging && _boundaryIncoming != null) {
          final incoming = _boundaryIncoming!;
          final extent = _verticalTurn ? layout.height : width;
          final pastHalf = _boundaryDispPx.value >= extent / 2;
          final edgeIndex = _boundaryDirection > 0 ? _pages.length - 1 : 0;
          info = pastHalf
              ? (
                  chapterTitle: incoming.chapterTitle,
                  pageIndex: incoming.pageIndex,
                  pageCount: incoming.pages.length,
                  percent: incoming.percent,
                  isVolume: incoming.page.isVolumePage,
                )
              : (
                  chapterTitle: _titleAt(_chapterIndex),
                  pageIndex: edgeIndex,
                  pageCount: _pages.length,
                  percent: _percentForPage(edgeIndex),
                  isVolume: _pages[edgeIndex].isVolumePage,
                );
        } else if (_scrollWindowActive) {
          // Long scroll: the page nearest the viewport centre may
          // belong to a spliced neighbour chapter; chrome follows
          // it live, before adoption settles.
          final p = _programmaticPageJump
              ? _controllerTargetForLocal(_pageIndex).toDouble()
              : (_controllerPage ??
                    _controllerTargetForLocal(_pageIndex).toDouble());
          final located = _scrollLocate(
            p.round().clamp(0, _scrollTotalPages - 1),
          );
          if (located == null) {
            info = (
              chapterTitle: _titleAt(_chapterIndex),
              pageIndex: _pageIndex,
              pageCount: _pages.length,
              percent: _percentForPage(_pageIndex),
              isVolume: false,
            );
          } else {
            final (entry, local) = located;
            final page = entry.pages[local];
            info = (
              chapterTitle: _titleAt(entry.index),
              pageIndex: local,
              pageCount: entry.pages.length,
              percent: _percentAt(
                chapterIndex: entry.index,
                blocks: entry.fetched.loaded.blocks,
                anchorBlock: page.startBlockIndex,
                anchorOffset: page.startOffset,
                atBookEnd:
                    entry.index == _metas.length - 1 &&
                    local == entry.pages.length - 1,
              ),
              isVolume: page.isVolumePage,
            );
          }
        } else {
          // In-chapter: nearest page to the live controller
          // position (programmatic jumps land authoritatively).
          final p = _programmaticPageJump
              ? _pageIndex.toDouble()
              : (_controllerPage ?? _pageIndex.toDouble());
          final i = p.round().clamp(0, _pages.length - 1);
          info = (
            chapterTitle: _titleAt(_chapterIndex),
            pageIndex: i,
            pageCount: _pages.length,
            percent: _percentForPage(i),
            isVolume: _pages[i].isVolumePage,
          );
        }
        if (info.isVolume) return const SizedBox.shrink();
        final chrome = _pageChrome(
          layout,
          palette,
          chapterTitle: info.chapterTitle,
          pageIndex: info.pageIndex,
          pageCount: info.pageCount,
          percent: info.percent,
        );
        if (!_verticalTurn) return chrome;
        // 上下滚动 (1.0.19): header/footer zones are opaque —
        // body text scrolling beneath must never show through
        // them; only the middle band scrolls visibly.
        return Stack(
          fit: StackFit.expand,
          children: [
            // IgnorePointer (1.0.30): the opaque bands paint
            // only; they used to swallow top/bottom taps, so a
            // menu-close tap there did nothing and the user
            // tapped again — extra physical taps the turn queue
            // could later兑现. Header/footer are already
            // IgnorePointer; the bands now match.
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              height: layout.topPad + layout.headerTotal,
              child: IgnorePointer(
                child: ColoredBox(color: palette.background),
              ),
            ),
            Positioned(
              bottom: 0,
              left: 0,
              right: 0,
              height: layout.bottomPad + layout.footerTotal,
              child: IgnorePointer(
                child: ColoredBox(color: palette.background),
              ),
            ),
            Positioned.fill(child: chrome),
          ],
        );
      },
    );
  }

  Widget _readerPage(
    _ReaderLayout layout,
    ReadingPalette palette,
    ReaderStyles styles, {
    required ReaderPage page,
    required List<ContentBlock> blocks,
    required Map<int, Uint8List> assets,
    required Uint8List? backgroundBytes,
    required String? backgroundSvgText,
    required List<HighlightSpan> Function(int) highlightsForBlock,
    required double width,
    bool interactive = true,
  }) {
    return _ReaderPageView(
      layout: layout,
      palette: palette,
      page: page,
      blocks: blocks,
      styles: styles,
      settings: _settings,
      assets: assets,
      backgroundBytes: backgroundBytes,
      backgroundSvgText: backgroundSvgText,
      onLinkTap: _onLinkTap,
      onImageLongPress: interactive ? _onImageLongPress : null,
      onTableLongPress: interactive ? _onTableLongPress : null,
      highlightsForBlock: highlightsForBlock,
      onLongPress: interactive
          ? (local) => _handleLongPress(local, layout)
          : (_) {},
      onLongPressMove: interactive
          ? (local) => _handleLongPressMove(local, layout)
          : null,
      onLongPressEnd: interactive ? _handleLongPressEnd : null,
      onLongPressCancel: interactive ? _handleLongPressCancel : null,
      splice: _verticalTurn,
    );
  }

  Widget _snapshotView(
    _ReaderLayout layout,
    ReadingPalette palette,
    ReaderStyles styles,
    _ReaderChapterSnapshot snapshot,
    double width,
  ) {
    final page = _readerPage(
      layout,
      palette,
      styles,
      page: snapshot.page,
      blocks: snapshot.blocks,
      assets: snapshot.assets,
      backgroundBytes: snapshot.backgroundBytes,
      backgroundSvgText: snapshot.backgroundSvgText,
      highlightsForBlock: (block) =>
          snapshot.highlightsByBlock[block] ?? const [],
      width: width,
      interactive: false,
    );
    if (_verticalTurn) {
      // Align the spliced snapshot content with the padded
      // viewport's content top (1.0.21).
      return Padding(
        padding: EdgeInsets.only(
          top: layout.topPad + layout.headerTotal,
          bottom: layout.bottomPad + layout.footerTotal,
        ),
        child: page,
      );
    }
    if (!_wholePageTurn || snapshot.page.isVolumePage) {
      return page;
    }
    // Whole-page chapter transition （滑动/覆盖）: the snapshot is
    // a complete page too — background + its own header/footer.
    return Stack(
      fit: StackFit.expand,
      children: [
        Positioned.fill(
          child: ReaderBackgroundLayer(settings: _settings, palette: palette),
        ),
        page,
        Positioned.fill(
          child: _pageChrome(
            layout,
            palette,
            chapterTitle: snapshot.chapterTitle,
            pageIndex: snapshot.pageIndex,
            pageCount: snapshot.pages.length,
            percent: snapshot.percent,
          ),
        ),
      ],
    );
  }

  /// The paged surface: the framework PageView with the
  /// Horizontal page turns use the reader's lighter, critically damped
  /// pager. PageView must not wrap it in another PageScrollPhysics:
  /// with `pageSnapping: false` the supplied snapping physics drives
  /// the settle directly. Vertical rolling still uses plain clamping.
  Widget _pagedSurface(
    BuildContext context,
    _ReaderLayout layout,
    ReadingPalette palette,
    ReaderStyles styles,
    double width,
  ) {
    final mode = _turnMode;
    // Vertical long scroll (1.0.21): prev/current/next chapters
    // spliced into one PageView, item extent = content height +
    // one paragraph gap (viewportFraction > 1 over the padded
    // content-height viewport), so pages join like paragraphs and
    // scrolling crosses chapters in the same gesture.
    final windowActive = _syncScrollWindow(layout);
    final desiredFraction = _verticalTurn
        ? (layout.contentHeight + _scrollPageGap) / layout.contentHeight
        : 1.0;
    _ensureViewportFraction(desiredFraction);
    final pageView = PageView.builder(
      key: const ValueKey('reader-pages'),
      allowImplicitScrolling: _adjacentWarm,
      scrollCacheExtent: ScrollCacheExtent.viewport(_adjacentWarm ? 1.0 : 0.0),
      controller: _pageController,
      itemCount: windowActive ? _scrollTotalPages : _pages.length,
      onPageChanged: _onPageChanged,
      // 上下滚动 (1.0.17): same PageView, vertical axis, same
      // framework physics; page height/margins unchanged.
      scrollDirection: _verticalTurn ? Axis.vertical : Axis.horizontal,
      // Horizontal pages snap through MoliPageScrollPhysics itself.
      // Vertical rolling is a continuous scroll and must not snap.
      pageSnapping: false,
      dragStartBehavior: DragStartBehavior.down,
      physics: _turnGesturesBlocked || mode == PageTurnMode.none
          ? const NeverScrollableScrollPhysics()
          : _verticalTurn
          ? const ClampingScrollPhysics()
          : const MoliPageScrollPhysics(),
      itemBuilder: (context, index) {
        if (windowActive) {
          final located = _scrollLocate(index);
          if (located == null) return const SizedBox.shrink();
          final (entry, localPage) = located;
          return ExcludeSemantics(
            excluding: entry.index != _chapterIndex || localPage != _pageIndex,
            child: RepaintBoundary(
              key: ValueKey('scroll-page-${entry.index}-$localPage'),
              child: _readerPage(
                layout,
                palette,
                styles,
                page: entry.pages[localPage],
                blocks: entry.fetched.loaded.blocks,
                assets: entry.fetched.loaded.assets,
                backgroundBytes: entry.fetched.backgroundBytes,
                backgroundSvgText: entry.fetched.backgroundSvgText,
                highlightsForBlock: (block) =>
                    entry.highlightsByBlock[block] ?? const [],
                width: width,
              ),
            ),
          );
        }
        final page = ExcludeSemantics(
          excluding: index != _pageIndex,
          child: RepaintBoundary(
            child: _cachedReaderPage(layout, palette, styles, width, index),
          ),
        );
        if (mode != PageTurnMode.cover &&
            mode != PageTurnMode.slide &&
            mode != PageTurnMode.simulation) {
          return page;
        }
        // 滑动/覆盖 whole page (1.0.22): background, body, header
        // and footer travel together as one complete page. Slide
        // needs no extra offset — the PageView moves both pages;
        // cover re-offsets below so the incoming page slides over
        // a stationary outgoing one.
        // 覆盖 (1.0.17; whole-page semantics fixed 1.0.18): the
        // incoming page covers the outgoing one as a whole page —
        // background included — sliding over a stationary old
        // page. Each cover page therefore carries its own opaque
        // full-page background (ReaderBackgroundLayer: palette
        // ground + custom image when active); without it only the
        // text layer travelled and both pages' text double-exposed
        // (user device screenshot). The PageView still owns
        // gesture/snap (framework physics, 1:1 finger, framework
        // spring); this only re-offsets the already-built page
        // layers — layout untouched.
        // 覆盖整页 (1.0.19 user semantics): the incoming page is
        // a COMPLETE page — background, body, header and footer —
        // covering the current page as it slides in. Each cover
        // page therefore carries its own chrome for its own page
        // index, and the fixed chrome overlay is hidden in cover
        // mode (no fixed single layer).
        final wholePage = Stack(
          fit: StackFit.expand,
          children: [
            Positioned.fill(
              child: ReaderBackgroundLayer(
                settings: _settings,
                palette: palette,
              ),
            ),
            page,
            if (!_pages[index].isVolumePage)
              Positioned.fill(
                child: _pageChrome(
                  layout,
                  palette,
                  chapterTitle: _titleAt(_chapterIndex),
                  pageIndex: index,
                  pageCount: _pages.length,
                  percent: _percentForPage(index),
                ),
              ),
          ],
        );
        if (mode == PageTurnMode.slide) return wholePage;
        if (mode == PageTurnMode.simulation) {
          // 仿真 (1.0.23): interval [n, n+1] at progress q — page
          // n curls away (flat front + mirrored paper back), page
          // n+1 is revealed right of the fold. Both are re-offset
          // to the viewport origin and clipped to disjoint
          // regions, so paint order cannot double-expose. The
          // same rendering serves both drag directions; reversing
          // mid-drag retraces with no snap. Cross-chapter turns
          // curl through the snapshot layer stack below (1.0.24),
          // never the slide geometry.
          return AnimatedBuilder(
            // Motion tick included (1.0.24): a corner free drag
            // moving only vertically changes slant without
            // moving page pixels, and must still rebuild.
            animation: Listenable.merge([_pageController, _pageMotionTick]),
            builder: (context, child) {
              final p = _controllerPage ?? _pageIndex.toDouble();
              final n = p.floor();
              final q = (p - n).clamp(0.0, 1.0);
              final geometry = PageCurlGeometry(
                size: Size(width, layout.height),
                progress: q,
                slant: _curlSlant,
              );
              final toViewport = Transform.translate(
                offset: Offset((p - index) * width, 0),
                child: child,
              );
              if (q < 0.001) {
                // Adjacent pages stay mounted at their natural
                // offscreen position so cacheExtent prebuilds
                // them; shrinking them made the first drag frame
                // mount the next whole page (acceptance 1.0.23).
                return index == n ? toViewport : wholePage;
              }
              if (index == n) {
                return Transform.translate(
                  offset: Offset((p - index) * width, 0),
                  child: CurlingPage(
                    page: wholePage,
                    geometry: geometry,
                    paperColor: palette.background,
                  ),
                );
              }
              if (index == n + 1) {
                return Transform.translate(
                  offset: Offset((p - index) * width, 0),
                  child: CurlRevealedClip(geometry: geometry, child: wholePage),
                );
              }
              return const SizedBox.shrink();
            },
            child: wholePage,
          );
        }
        return AnimatedBuilder(
          animation: _pageController,
          builder: (context, child) {
            final p = _controllerPage ?? _pageIndex.toDouble();
            if (_coverForwardFor(p)) {
              // Forward cover (1.0.22): the current page slides
              // away (natural PageView travel) revealing the next
              // page already in place beneath — stationary at the
              // viewport, clipped to the revealed strip so it
              // never paints over the departing page.
              if (index == p.ceil() && p != p.roundToDouble()) {
                return Transform.translate(
                  offset: Offset((p - index) * width, 0),
                  child: ClipRect(
                    clipper: _RevealClipper((index - p) * width),
                    child: child,
                  ),
                );
              }
              return child!;
            }
            // Backward cover (unchanged): the previous page is
            // stationary beneath, the current page slides right
            // over it — 上一页整页滑入盖住 in effect.
            final extra = index < p ? (p - index) * width : 0.0;
            return Transform.translate(offset: Offset(extra, 0), child: child);
          },
          child: wholePage,
        );
      },
    );
    // 1.0.31 ROOT CAUSE (切换后首击连翻/飞多页): the wrapper
    // tree used to differ per mode (bare PageView / Listener /
    // Padding). A ValueKey does not preserve the element across
    // different parents, so switching mode remounted the
    // Scrollable and its pixels reset to controller.initialPage
    // while _pageIndex stayed — the first tap then animated
    // from initialPage to _pageIndex+1, flying many pages.
    // The wrapper is now IDENTICAL in every mode (Padding +
    // Listener, values/handlers switch inside), so the
    // PageView element and its position survive mode switches.
    return Padding(
      padding: EdgeInsets.only(
        top: _verticalTurn ? layout.topPad + layout.headerTotal : 0,
        bottom: _verticalTurn ? layout.bottomPad + layout.footerTotal : 0,
      ),
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: (event) {
          if (mode == PageTurnMode.none) {
            _noneSwipeDown[event.pointer] = (
              pos: event.position,
              stamp: event.timeStamp,
            );
            return;
          }
          if (mode != PageTurnMode.simulation) return;
          // Simulation grab slant (1.0.24): passive, rest only.
          if (_boundaryDragging ||
              _cornerDragActive ||
              _turnFromSnapshot != null ||
              _switchingChapter) {
            return;
          }
          final p = _controllerPage;
          if (p != null && !curlSlantMayChange(p)) return;
          final v = layout.height <= 0
              ? 0.5
              : (event.localPosition.dy / layout.height).clamp(0.0, 1.0);
          _curlSlant = curlSlantForGrabY(v);
        },
        onPointerUp: (event) {
          if (mode != PageTurnMode.none) return;
          final down = _noneSwipeDown.remove(event.pointer);
          if (down == null || _turnGesturesBlocked) return;
          final delta = event.position - down.pos;
          final elapsed = event.timeStamp - down.stamp;
          if (delta.dx.abs() > 48 &&
              delta.dx.abs() > delta.dy.abs() * 1.5 &&
              elapsed < const Duration(milliseconds: 600)) {
            _submitTurnIntent(delta.dx < 0 ? 1 : -1, source: 'noneSwipe');
          }
        },
        onPointerCancel: (event) {
          _noneSwipeDown.remove(event.pointer);
        },
        child: pageView,
      ),
    );
  }

  Widget _cachedReaderPage(
    _ReaderLayout layout,
    ReadingPalette palette,
    ReaderStyles styles,
    double width,
    int index,
  ) {
    final token = (
      identityHashCode(_pages),
      identityHashCode(_blocks),
      identityHashCode(_chapterHighlights),
      identityHashCode(_settings),
      identityHashCode(_fontFamilies),
      _fontVersion,
      identityHashCode(_backgroundBytes),
      _backgroundSvgText,
      // Palette identity + ink: day/night and palette changes paint
      // instantly, so a switch changes these once and cached pages
      // rebuild exactly once with the endpoint colours.
      palette.id,
      palette.brightness,
      palette.text,
      layout.width,
      layout.height,
      layout.contentWidth,
      layout.contentHeight,
      layout.left,
      layout.right,
      layout.topPad,
      layout.bottomPad,
      layout.headerTotal,
      layout.footerTotal,
      width,
    );
    if (token != _pageWidgetCacheToken) {
      _pageWidgetCacheToken = token;
      _pageWidgetCache.clear();
    }
    final cached = _pageWidgetCache[index];
    if (cached != null) return cached;
    final built = _readerPage(
      layout,
      palette,
      styles,
      page: _pages[index],
      blocks: _blocks,
      assets: _assets,
      backgroundBytes: _backgroundBytes,
      backgroundSvgText: _backgroundSvgText,
      highlightsForBlock: _highlightSpansForBlock,
      width: width,
    );
    _pageWidgetCache[index] = built;
    // Bound residency: keep the neighbourhood a turn can reach.
    if (_pageWidgetCache.length > 7) {
      _pageWidgetCache.removeWhere((i, _) => (i - index).abs() > 3);
    }
    return built;
  }

  /// Menu progress + brightness capsule (1.0.10): the slider adjusts
  /// chapter pages or chapters per ReaderMenuPrefs.progressBarMode,
  /// flanked by 上一章/下一章 buttons; the slider label previews the
  /// target while dragging, release lands there and the menu stays
  /// up (the 第x/x页 + chapter-name row that used to sit above the
  /// slider was deleted in 1.0.15 per user request, no placeholder
  /// left). The brightness slider switches to manual on first drag;
  /// 跟随系统/手动 toggles on the clickable brightness icon beside
  /// it (1.0.15).
  Widget _chromeSeekBar(ReadingPalette palette, {bool embedded = false}) {
    // Only this bar rebuilds while the seek slider drags (1.0.11).
    return ValueListenableBuilder<double?>(
      valueListenable: _seekSliderValue,
      builder: (context, seekValue, _) =>
          _buildSeekBar(palette, seekValue, embedded: embedded),
    );
  }

  Widget _buildSeekBar(
    ReadingPalette palette,
    double? seekValue, {
    bool embedded = false,
  }) {
    final mode = _menuPrefs.progressBarMode;
    final chapterMode = mode == ReaderProgressBarMode.chapter;
    final maxIndex = chapterMode
        ? (_metas.length - 1).clamp(0, 1 << 30)
        : (_pages.length - 1).clamp(0, 1 << 30);
    final currentIndex = chapterMode ? _chapterIndex : _pageIndex;
    final value = (seekValue ?? (maxIndex == 0 ? 0.0 : currentIndex / maxIndex))
        .clamp(0.0, 1.0);
    final targetIndex = (value * maxIndex).round().clamp(0, maxIndex);
    return _ReaderSeekBar(
      palette: palette,
      embedded: embedded,
      sliderValue: value,
      divisions: maxIndex > 0 ? maxIndex : null,
      sliderLabel: chapterMode
          ? '${_titleAt(targetIndex)}，第 ${targetIndex + 1}/${_metas.length} 章'
          : '第 ${targetIndex + 1}/${_pages.length} 页',
      canPrevChapter: _chapterIndex > 0,
      canNextChapter: _chapterIndex < _metas.length - 1,
      onPrevChapter: () {
        // Menu chapter turns curl too (1.0.24): backward unrolls
        // from the top-left, forward takes the bottom zone the
        // menu itself sits in.
        if (_turnMode == PageTurnMode.simulation) _curlSlant = -1;
        unawaited(_goToChapter(_chapterIndex - 1, keepChrome: true));
      },
      onNextChapter: () {
        if (_turnMode == PageTurnMode.simulation) _curlSlant = 1;
        unawaited(_goToChapter(_chapterIndex + 1, keepChrome: true));
      },
      brightnessMode: _settings.brightnessMode,
      brightnessValue: _settings.brightnessValue,
      brightnessDragValue: _brightnessDragValue,
      onSeekChanged: (v) => _seekSliderValue.value = v,
      onSeekEnd: (v) {
        _seekSliderValue.value = null;
        final target = (v * maxIndex).round().clamp(0, maxIndex);
        if (chapterMode) {
          if (target != _chapterIndex) {
            if (_turnMode == PageTurnMode.simulation) {
              _curlSlant = target < _chapterIndex ? -1 : 1;
            }
            unawaited(_goToChapter(target, keepChrome: true));
          }
        } else if (target != _pageIndex) {
          _jumpToReaderPage(target);
        }
      },
      onBrightnessChanged: _onBrightnessDrag,
      onBrightnessEnd: _onBrightnessDragEnd,
      onBrightnessModeToggle: () => _applySessionSettings(
        _settings.copyWith(
          brightnessMode:
              _settings.brightnessMode == ReaderBrightnessMode.manual
              ? ReaderBrightnessMode.system
              : ReaderBrightnessMode.manual,
        ),
      ),
    );
  }

  Widget _buildBody(BuildContext context, ReadingPalette palette) {
    if (_error != null) {
      return _ReaderError(
        palette: palette,
        message: _error!,
        onBack: () => Navigator.of(context).pop(),
        onReselect: widget.onReselectSource == null
            ? null
            : () async {
                final message = await widget.onReselectSource!();
                if (!context.mounted) return;
                if (message == null) {
                  _toast('已恢复，请重新打开这本书');
                  Navigator.of(context).pop();
                } else {
                  _toast(sanitizeUserMessage(message, '恢复失败，请重试。'));
                }
              },
      );
    }
    // [context] here is above the reader-local palette Theme, so
    // this is the global appearance brightness — the same source
    // _toggleNight reads. The day/night button must follow it, not
    // palette.isDark: with a custom background the palette stays a
    // light built-in even in global 黑夜, which inverted the button
    // label against its action (1.0.11).
    final globalBrightness = Theme.of(context).brightness;
    final chromePalette = palette;
    // Never feed live system-bar padding into the layout: bars
    // show/hide with the menu and the padding change re-paginated
    // the page (1.0.11, see readerStableInsets).
    final stableInsets = readerStableInsets(
      padding: MediaQuery.paddingOf(context),
      viewPadding: MediaQuery.viewPaddingOf(context),
      previous: _stableInsets,
    );
    _stableInsets = stableInsets;
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final height = constraints.maxHeight;
        final layout = _ReaderLayout.compute(
          width,
          height,
          settings: _settings,
          topInset: stableInsets.top,
          bottomInset: stableInsets.bottom,
        );
        _lastLayout = layout;
        final ready = !_loading && _chapter != null;
        if (ready) {
          _ensurePagination(layout.contentWidth, layout.contentHeight);
          _maybeScheduleTableHint();
          final precacheKey =
              '$_chapterIndex|$_pageIndex|$_paginatedSignature|'
              '${layout.contentWidth.round()}x${layout.contentHeight.round()}';
          if (_precacheScheduledKey != precacheKey) {
            _precacheScheduledKey = precacheKey;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) _precacheAdjacentImages(context, layout);
            });
          }
        }
        final styles = ReaderStyles(
          settings: _settings,
          palette: palette,
          fontFamilies: _fontFamilies,
        );

        return RepaintBoundary(
          child: Stack(
            fit: StackFit.expand,
            children: [
              // Page background bottom layer (1.0.10): palette
              // colour + the active custom background image. The
              // page layers above stay opaque palette while no
              // custom image is active, and go
              // transparent over a custom image so it shows through
              // fixed while pages slide over it.
              Positioned.fill(
                child: ReaderBackgroundLayer(
                  settings: _settings,
                  palette: palette,
                ),
              ),
              Positioned.fill(
                child: Semantics(
                  container: true,
                  label: ready && _pages.isNotEmpty
                      ? '${_metas.isEmpty ? widget.book.title : _titleAt(_chapterIndex)}，'
                            '第 ${_pageIndex + 1}/${_pages.length} 页'
                      : widget.book.title,
                  customSemanticsActions: _turnGesturesBlocked
                      ? null
                      : {
                          const CustomSemanticsAction(label: '下一页'): () =>
                              _submitTurnIntent(1, source: 'semantics'),
                          const CustomSemanticsAction(label: '上一页'): () =>
                              _submitTurnIntent(-1, source: 'semantics'),
                          const CustomSemanticsAction(label: '打开菜单'): () {
                            _turnQueue.clear();
                            _setChromeVisible(true);
                          },
                        },
                  child: RawGestureDetector(
                    // Corner grab recognizer (1.0.25) on this
                    // stable outer layer: it never remounts when
                    // the curl restructures the PageView item,
                    // and winning the arena rejects the PageView
                    // drag + selection long-press for the pointer.
                    behavior: HitTestBehavior.translucent,
                    excludeFromSemantics: true,
                    gestures: {
                      _CornerGrabGestureRecognizer:
                          GestureRecognizerFactoryWithHandlers<
                            _CornerGrabGestureRecognizer
                          >(
                            () => _CornerGrabGestureRecognizer(
                              isEligible: _cornerGrabEligible,
                            ),
                            (recognizer) {
                              recognizer.onLongPressStart = (details) =>
                                  _onCornerGrabStart(details.globalPosition);
                              recognizer.onLongPressMoveUpdate = (details) =>
                                  _onCornerGrabMove(details.globalPosition);
                              recognizer.onLongPressEnd = (_) =>
                                  _finishCornerDrag();
                              recognizer.onLongPressCancel = () =>
                                  _finishCornerDrag(cancelled: true);
                            },
                          ),
                    },
                    child: Listener(
                      behavior: HitTestBehavior.translucent,
                      onPointerDown: _onReadingPointerDown,
                      onPointerMove: _onReadingPointerMove,
                      onPointerUp: _onReadingPointerUp,
                      onPointerCancel: _onReadingPointerCancel,
                      child: Builder(
                        builder: (context) {
                          // Cold start goes straight to the saved page:
                          // no spinner at all unless opening is slow
                          // enough to need one (1.0.9).
                          final Widget base = !ready
                              ? (_error != null
                                    ? MoliLoadingPlaceholder(
                                        key: const ValueKey(
                                          'reader-open-error',
                                        ),
                                        title: widget.book.title,
                                        error: _error,
                                        onRetry: () {
                                          setState(() {
                                            _error = null;
                                            _loading = true;
                                          });
                                          _bootstrap();
                                        },
                                      )
                                    : MoliLoadingPlaceholder(
                                        key: const ValueKey(
                                          'reader-open-loading',
                                        ),
                                        title: widget.book.title,
                                        message: '正在打开…',
                                      ))
                              : NotificationListener<ScrollNotification>(
                                  onNotification: _onScrollNotification,
                                  child: ScrollConfiguration(
                                    behavior: ScrollConfiguration.of(context)
                                        .copyWith(
                                          dragDevices: const {
                                            PointerDeviceKind.touch,
                                            PointerDeviceKind.mouse,
                                            PointerDeviceKind.stylus,
                                            PointerDeviceKind.trackpad,
                                            PointerDeviceKind.invertedStylus,
                                            PointerDeviceKind.unknown,
                                          },
                                          scrollbars: false,
                                          // No stretch/glow overscroll:
                                          // it distorts the page at the
                                          // chapter edge and would double
                                          // the boundary-drag displacement.
                                          overscroll: false,
                                          multitouchDragStrategy:
                                              MultitouchDragStrategy
                                                  .sumAllPointers,
                                        ),
                                    child: _pagedSurface(
                                      context,
                                      layout,
                                      palette,
                                      styles,
                                      width,
                                    ),
                                  ),
                                );
                          // Fixed layer stack (1.0.6): the base
                          // surface NEVER changes tree position, so
                          // its PageView position survives transition
                          // start/end. Layers: [outgoing, base,
                          // transition-incoming, boundary-incoming].
                          // Slide geometry for 滑动/覆盖： the incoming
                          // page's leading edge is always exactly the
                          // outgoing page's trailing edge — no overlap,
                          // no blank strip (1.0.8 flicker audit).
                          // Simulation (1.0.24) curls in place instead:
                          // front/flap/revealed regions are disjoint
                          // by construction (page_curl.dart).
                          // Snapshot pages cached across transition
                          // ticks (1.0.11): only their translation
                          // changes per frame; rebuilding the whole
                          // page widget subtree each tick (fragments,
                          // styles, highlight lookup) was per-frame
                          // waste during chapter turns/boundary drags.
                          final snapshotCache = <Object, Widget>{};
                          Widget cachedSnapshot(
                            _ReaderChapterSnapshot snapshot,
                          ) => snapshotCache.putIfAbsent(
                            snapshot,
                            () => _snapshotView(
                              layout,
                              palette,
                              styles,
                              snapshot,
                              width,
                            ),
                          );
                          // Static-geometry stack cache (1.0.14): an
                          // in-chapter turn notifies _pageController
                          // every frame, but with no chapter snapshot
                          // and no boundary drag the layer geometry
                          // never changes — returning the identical
                          // Stack skips reconciling the whole layer
                          // subtree on every 120Hz tick. The cache
                          // lives in this Builder scope, so any
                          // _buildBody rebuild (layout/palette/menu)
                          // starts fresh.
                          Widget? staticLayerStack;
                          return AnimatedBuilder(
                            animation: Listenable.merge([
                              _chapterSlideController,
                              _boundaryDispPx,
                              _pageMotionTick,
                            ]),
                            builder: (context, _) {
                              if (_turnFromSnapshot == null &&
                                  !_boundaryDragging &&
                                  _transitionIncoming == null &&
                                  staticLayerStack != null) {
                                return staticLayerStack!;
                              }
                              // Whole-page transitions （滑动/覆盖）:
                              // each layer is opaque (it carries its
                              // own background) or the page beneath
                              // double-exposes through it. Other modes
                              // keep the fixed custom background
                              // showing through.
                              final pageLayerColor =
                                  _wholePageTurn ||
                                      _settings.customBackground == null ||
                                      palette.isDark
                                  ? palette.background
                                  : Colors.transparent;
                              final snapshot = _turnFromSnapshot;
                              final dir = _chapterSlideDirection;
                              // animateTo applied the framework curve.
                              final t = snapshot == null
                                  ? 1.0
                                  : _chapterSlideController.value;
                              // Cover semantics (1.0.22): backward, the
                              // incoming page slides over a stationary
                              // outgoing page; forward, the current
                              // page slides away revealing the next
                              // page already in place beneath (clipped
                              // to the revealed strip). Boundary drags
                              // follow the same rule.
                              final cover = _turnMode == PageTurnMode.cover;
                              final coverForward = cover && dir > 0;
                              final boundaryCoverForward =
                                  cover && _boundaryDirection > 0;
                              // Simulation cross-chapter curl (1.0.24):
                              // no layer ever slides. Forward the
                              // outgoing snapshot curls away revealing
                              // the incoming page; backward the
                              // incoming snapshot unrolls from the
                              // top-left over the outgoing page. The
                              // boundary finger-follow drag uses the
                              // identical plan at disp/width, so
                              // commit continues at the same q.
                              final simulation =
                                  _turnMode == PageTurnMode.simulation;
                              final chapterPlan = curlChapterPlan(
                                direction: dir,
                                transition: t,
                              );
                              final chapterGeometry = PageCurlGeometry(
                                size: Size(width, layout.height),
                                progress: chapterPlan.progress,
                                slant: _curlSlant,
                              );
                              final boundaryPlan = curlBoundaryPlan(
                                direction: _boundaryDirection,
                                dispFraction: width <= 0
                                    ? 0
                                    : _boundaryDispPx.value / width,
                              );
                              final boundaryGeometry = PageCurlGeometry(
                                size: Size(width, layout.height),
                                progress: boundaryPlan.progress,
                                slant: _curlSlant,
                              );
                              Widget snapshotPage(
                                _ReaderChapterSnapshot snap,
                              ) => ExcludeSemantics(
                                child: IgnorePointer(
                                  child: RepaintBoundary(
                                    child: ColoredBox(
                                      color: pageLayerColor,
                                      child: cachedSnapshot(snap),
                                    ),
                                  ),
                                ),
                              );
                              Widget curling(
                                Widget page,
                                PageCurlGeometry geometry,
                              ) => CurlingPage(
                                page: page,
                                geometry: geometry,
                                paperColor: palette.background,
                              );
                              var baseOffsetPx = 0.0;
                              if (simulation) {
                                // Curl layers are stationary; only
                                // the fold travels.
                                baseOffsetPx = 0;
                              } else if (snapshot != null) {
                                baseOffsetPx = coverForward
                                    ? 0.0
                                    : dir *
                                          (1 - t) *
                                          (_verticalTurn
                                              ? layout.height
                                              : width);
                              } else if (_boundaryDragging &&
                                  (!cover || boundaryCoverForward)) {
                                baseOffsetPx =
                                    -_boundaryDirection *
                                    (_boundaryDispPx.value +
                                        _boundaryInwardPx());
                              }
                              Widget outgoingLayer = const SizedBox.shrink();
                              if (snapshot != null) {
                                if (simulation && dir > 0) {
                                  // Old chapter's last page curls
                                  // away (front + mirrored back).
                                  outgoingLayer = curling(
                                    snapshotPage(snapshot),
                                    chapterGeometry,
                                  );
                                } else if (simulation &&
                                    _transitionIncoming != null) {
                                  // Revealed beneath the unrolling
                                  // incoming page: paint only right
                                  // of the fold.
                                  outgoingLayer = CurlRevealedClip(
                                    geometry: chapterGeometry,
                                    child: snapshotPage(snapshot),
                                  );
                                } else if (simulation) {
                                  // No incoming snapshot to curl
                                  // (layout not ready): hold the
                                  // outgoing page flat rather than
                                  // sliding or blanking.
                                  outgoingLayer = snapshotPage(snapshot);
                                } else {
                                  outgoingLayer = Transform.translate(
                                    offset: cover && !coverForward
                                        ? Offset.zero
                                        : _fractionOffset(
                                            -dir * t,
                                            width,
                                            layout.height,
                                          ),
                                    child: snapshotPage(snapshot),
                                  );
                                }
                              } else if (simulation &&
                                  _boundaryDragging &&
                                  _boundaryDirection > 0) {
                                // Forward boundary drag: the
                                // incoming first page sits revealed
                                // beneath the curling edge page
                                // (boundary layer, above). Before
                                // prewarm lands it is blank paper,
                                // same as the slide strip was.
                                outgoingLayer = CurlRevealedClip(
                                  geometry: boundaryGeometry,
                                  child: _boundaryIncoming == null
                                      ? ColoredBox(color: palette.background)
                                      : snapshotPage(_boundaryIncoming!),
                                );
                              }
                              // Neighbour page revealed by a boundary drag.
                              Widget boundaryLayer = const SizedBox.shrink();
                              final incomingSnap = _boundaryIncoming;
                              if (simulation && _boundaryDragging) {
                                if (_boundaryDirection > 0) {
                                  // Current last page curls away
                                  // under the finger; the snapshot
                                  // double-draws front+back while
                                  // the live base stays invisible
                                  // but gesture-alive below.
                                  final outgoingSnap = _boundaryOutgoing;
                                  if (outgoingSnap != null) {
                                    boundaryLayer = curling(
                                      snapshotPage(outgoingSnap),
                                      boundaryGeometry,
                                    );
                                  }
                                } else if (incomingSnap != null) {
                                  // Previous chapter's last page
                                  // unrolls from the top-left over
                                  // the revealed current page.
                                  boundaryLayer = curling(
                                    snapshotPage(incomingSnap),
                                    boundaryGeometry,
                                  );
                                } else if (_chapterIndex + _boundaryDirection <
                                    0) {
                                  // Book edge: a blank paper flap
                                  // lifts and resists; no page
                                  // exists beyond to unroll.
                                  boundaryLayer = curling(
                                    ColoredBox(color: palette.background),
                                    boundaryGeometry,
                                  );
                                }
                                // Neighbour exists but prewarm has
                                // not landed: no flap yet and the
                                // base stays unclipped below, so
                                // nothing blanks while waiting.
                              } else if (_boundaryDragging &&
                                  incomingSnap != null) {
                                final boundaryChild = snapshotPage(
                                  incomingSnap,
                                );
                                boundaryLayer = boundaryCoverForward
                                    ? ClipRect(
                                        clipper: _RevealClipper(
                                          width - _boundaryDispPx.value,
                                        ),
                                        child: boundaryChild,
                                      )
                                    : Transform.translate(
                                        offset: _axisOffset(
                                          _boundaryDirection *
                                              ((_verticalTurn
                                                      ? layout.height
                                                      : width) -
                                                  _boundaryDispPx.value),
                                        ),
                                        child: boundaryChild,
                                      );
                              }
                              // Base clip is an always-present
                              // ClipPath whose path alone changes
                              // (1.0.24): inserting/removing a clip
                              // wrapper around the base remounts
                              // the PageView subtree — killing the
                              // live boundary-drag recognizer
                              // mid-gesture (backward simulation
                              // boundary) and recreating the scroll
                              // position at page 0 (backward
                              // chapter landing on a later page).
                              Path? baseClipPath;
                              if (snapshot != null && coverForward) {
                                // Next chapter already in place
                                // beneath the departing page: paint
                                // only the revealed strip.
                                baseClipPath = Path()
                                  ..addRect(
                                    Rect.fromLTRB(
                                      (1 - t) * width,
                                      0,
                                      width,
                                      layout.height,
                                    ),
                                  );
                              } else if (simulation &&
                                  snapshot != null &&
                                  dir > 0) {
                                // Incoming first page revealed
                                // right of the fold (single draw).
                                baseClipPath = chapterGeometry.revealedPath;
                              } else if (simulation &&
                                  _boundaryDragging &&
                                  _boundaryDirection < 0 &&
                                  (incomingSnap != null ||
                                      _chapterIndex + _boundaryDirection < 0)) {
                                // Current first page revealed right
                                // of the fold while the previous
                                // chapter's last page unrolls.
                                baseClipPath = boundaryGeometry.revealedPath;
                              }
                              Widget baseLayer = ClipPath(
                                clipper: _BaseLayerClipper(baseClipPath),
                                clipBehavior: baseClipPath == null
                                    ? Clip.none
                                    : Clip.antiAlias,
                                child: Transform.translate(
                                  offset: _axisOffset(baseOffsetPx),
                                  child: RepaintBoundary(
                                    child: ColoredBox(
                                      color: pageLayerColor,
                                      child: base,
                                    ),
                                  ),
                                ),
                              );
                              Widget transitionIncomingLayer =
                                  const SizedBox.shrink();
                              final transIncoming = _transitionIncoming;
                              if (snapshot != null && transIncoming != null) {
                                final transChild = snapshotPage(transIncoming);
                                if (simulation && dir > 0) {
                                  // Landing snapshot is the revealed
                                  // page for the whole curl.
                                  transitionIncomingLayer = CurlRevealedClip(
                                    geometry: chapterGeometry,
                                    child: transChild,
                                  );
                                } else if (simulation) {
                                  // Incoming last page unrolls over
                                  // the outgoing first page.
                                  transitionIncomingLayer = curling(
                                    transChild,
                                    chapterGeometry,
                                  );
                                } else {
                                  transitionIncomingLayer = coverForward
                                      ? ClipRect(
                                          clipper: _RevealClipper(
                                            (1 - t) * width,
                                          ),
                                          child: transChild,
                                        )
                                      : Transform.translate(
                                          offset: _fractionOffset(
                                            dir * (1 - t),
                                            width,
                                            layout.height,
                                          ),
                                          child: transChild,
                                        );
                                }
                              }
                              // Always the same wrapper type + stable
                              // layer keys below: sibling layers appear
                              // / vanish during transitions, and unkeyed
                              // reconciliation would remount the base
                              // PageView (position recreated at page 0)
                              // for a frame.
                              final boundaryCurlForward =
                                  simulation &&
                                  _boundaryDragging &&
                                  _boundaryDirection > 0 &&
                                  snapshot == null;
                              final effectiveBase = Offstage(
                                offstage:
                                    (transIncoming != null &&
                                        snapshot != null) ||
                                    (simulation &&
                                        snapshot != null &&
                                        dir < 0 &&
                                        transIncoming == null),
                                // Forward boundary curl: the snapshot
                                // paints the page, so the base must
                                // not paint — but it must stay
                                // hit-testable or the PageView drag
                                // driving the overscroll dies.
                                // Opacity 0 keeps gestures alive;
                                // Offstage would not. The wrapper is
                                // always present so the base subtree
                                // never remounts on drag start/end.
                                child: Opacity(
                                  opacity: boundaryCurlForward ? 0 : 1,
                                  child: baseLayer,
                                ),
                              );
                              final outgoingKeyed = KeyedSubtree(
                                key: const ValueKey('layer-outgoing'),
                                child: outgoingLayer,
                              );
                              final baseKeyed = KeyedSubtree(
                                key: const ValueKey('layer-base'),
                                child: effectiveBase,
                              );
                              final transKeyed = KeyedSubtree(
                                key: const ValueKey('layer-trans'),
                                child: transitionIncomingLayer,
                              );
                              final aboveKeyed = KeyedSubtree(
                                key: const ValueKey('layer-above'),
                                child: boundaryLayer,
                              );
                              final stack = Stack(
                                fit: StackFit.expand,
                                clipBehavior: Clip.hardEdge,
                                // Forward simulation chapter turn:
                                // the curling outgoing page paints
                                // above the revealed incoming page
                                // so its fold shadow lands on it.
                                // Keyed layers reorder without
                                // remounting the base PageView.
                                children:
                                    simulation && snapshot != null && dir > 0
                                    ? [
                                        baseKeyed,
                                        transKeyed,
                                        outgoingKeyed,
                                        aboveKeyed,
                                      ]
                                    : [
                                        outgoingKeyed,
                                        baseKeyed,
                                        transKeyed,
                                        aboveKeyed,
                                      ],
                              );
                              if (snapshot == null &&
                                  !_boundaryDragging &&
                                  transIncoming == null) {
                                staticLayerStack = stack;
                              }
                              return stack;
                            },
                          );
                        },
                      ),
                    ),
                  ),
                ),
              ),
              // During a chapter transition neither layer reliably
              // receives taps; forward them to the same state
              // machine so rapid turns are queued, not lost. Same
              // while the boundary commit displacement is still
              // travelling / the chapter fetch is in flight
              // (1.0.25): the base has slid away and the incoming
              // snapshot is IgnorePointer, so a rapid tap there
              // hit nothing at all and was dropped.
              if (_turnFromSnapshot != null ||
                  _switchingChapter ||
                  (_boundaryDragging && _boundaryFinishing))
                Positioned.fill(
                  // 1.0.29: forward RAW pointers to the same
                  // handlers as the base Listener (this overlay
                  // sits outside it). No GestureDetector tap:
                  // one physical tap, one identity, one request.
                  child: Listener(
                    behavior: HitTestBehavior.opaque,
                    onPointerDown: _onReadingPointerDown,
                    onPointerMove: _onReadingPointerMove,
                    onPointerUp: _onReadingPointerUp,
                    onPointerCancel: _onReadingPointerCancel,
                  ),
                ),
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                // The band ends at the header divider (1.0.32):
                // it used to melt 48dp into the body, tinting the
                // first lines — with body top margin 0 the text
                // sits tight under the divider and must not be
                // covered by a colour block. No extension into
                // the body at any margin.
                height:
                    layout.topPad +
                    layout.headerTotal -
                    _settings.effectiveMarginTop,
                // 1.0.17: edge blur only while the menu is up;
                // pure reading has no bands at all (backdrop
                // passes also off, not just invisible).
                child: AnimatedOpacity(
                  opacity: _chromeVisible ? 1 : 0,
                  duration: MoliMotion.normal,
                  curve: MoliMotion.curve,
                  child: ValueListenableBuilder<bool>(
                    valueListenable: _blurSuspended,
                    builder: (context, suspended, _) => EdgeBlurBand(
                      fromTop: true,
                      tint: palette.background,
                      isDark: palette.isDark,
                      blurEnabled: !suspended && _chromeVisible,
                    ),
                  ),
                ),
              ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                height:
                    layout.bottomPad +
                    layout.footerTotal -
                    _settings.effectiveMarginBottom,
                // 1.0.17: edge blur only while the menu is up;
                // pure reading has no bands at all (backdrop
                // passes also off, not just invisible).
                child: AnimatedOpacity(
                  opacity: _chromeVisible ? 1 : 0,
                  duration: MoliMotion.normal,
                  curve: MoliMotion.curve,
                  child: ValueListenableBuilder<bool>(
                    valueListenable: _blurSuspended,
                    builder: (context, suspended, _) => EdgeBlurBand(
                      fromTop: false,
                      tint: palette.background,
                      isDark: palette.isDark,
                      blurEnabled: !suspended && _chromeVisible,
                    ),
                  ),
                ),
              ),
              // Whole-page modes （滑动/覆盖） carry their own
              // chrome per page; the fixed overlay serves
              // 滚动/无动画 only (1.0.22).
              if (ready && !_wholePageTurn)
                Positioned.fill(child: _chromeOverlay(layout, palette, width)),
              if (ready)
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: ExcludeSemantics(
                    excluding: !_chromeVisible,
                    child: IgnorePointer(
                      ignoring: !_chromeVisible,
                      child: AnimatedSlide(
                        offset: _chromeVisible
                            ? Offset.zero
                            : const Offset(0, -0.22),
                        duration: MoliMotion.normal,
                        curve: MoliMotion.curve,
                        child: AnimatedOpacity(
                          opacity: _chromeVisible ? 1 : 0,
                          duration: MoliMotion.normal,
                          curve: MoliMotion.curve,
                          // Cached raster for the slide/fade (1.0.11):
                          // the floating plates' shadows are not
                          // re-rasterised on every animation frame.
                          child: RepaintBoundary(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                _ReaderTopBar(
                                  palette: chromePalette,
                                  book: widget.book,
                                  chapterTitle: _metas.isEmpty
                                      ? widget.book.title
                                      : _titleAt(_chapterIndex),
                                  // Explicit back always leaves the book
                                  // and never routes through
                                  // layer-closing logic.
                                  onBack: () => Navigator.of(context).pop(),
                                  onMore: _showReaderMoreMenu,
                                ),
                                // 复制 | 原文网址 | 刷新 一行：顶部栏正下方，
                                // 仅扩展书且解析到 http 网址时
                                // 露面（见 _buildChapterUrlCapsule）。
                                _buildChapterUrlCapsule(chromePalette),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              if (ready)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: ExcludeSemantics(
                    excluding: !_chromeVisible,
                    child: IgnorePointer(
                      ignoring: !_chromeVisible,
                      child: AnimatedSlide(
                        // Fraction of the taller seek+bar column
                        // (1.0.9): 0.22 pushed the bar off-screen
                        // for the whole slide-in on short viewports.
                        offset: _chromeVisible
                            ? Offset.zero
                            : const Offset(0, 0.1),
                        duration: MoliMotion.normal,
                        curve: MoliMotion.curve,
                        child: AnimatedOpacity(
                          opacity: _chromeVisible ? 1 : 0,
                          duration: MoliMotion.normal,
                          curve: MoliMotion.curve,
                          child: RepaintBoundary(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                // Quick actions float above the
                                // bottom menu panel (1.0.15, user
                                // layout): a separate plate over
                                // the panel, not inside it; the
                                // old top-of-screen plate is gone.
                                Padding(
                                  padding: const EdgeInsets.only(right: 16),
                                  child: Align(
                                    alignment: Alignment.centerRight,
                                    child: _ReaderQuickActions(
                                      palette: chromePalette,
                                      onSearch: () => _openBookSearch(),
                                      onTts: _openTtsScreen,
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 8),
                                AnimatedSwitcher(
                                  duration: MoliMotion.fast,
                                  switchInCurve: MoliMotion.curve,
                                  switchOutCurve: MoliMotion.curve,
                                  child: _ReaderBottomBar(
                                    key: const ValueKey('reader-bottom-bar'),
                                    palette: chromePalette,
                                    onContents: _openChaptersSheet,
                                    isNight:
                                        globalBrightness == Brightness.dark,
                                    onToggleNight: _toggleNight,
                                    onChangeSource: _openChangeSource,
                                    onInterface: _openInterfaceSheet,
                                    onSettings: _openReaderSettingsSheet,
                                    controls: _chromeSeekBar(
                                      chromePalette,
                                      embedded: true,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              // Manual-brightness overlay fallback (1.0.9): only when
              // the native window-brightness channel is unavailable.
              // Never intercepts touches. 1.0.11: not in the tree at
              // all while the native channel works — a permanent
              // full-screen alpha-0 layer still composites on every
              // frame a page slides underneath it.
              if (_brightnessChannelAvailable == false)
                Positioned.fill(
                  child: IgnorePointer(
                    // Follows the drag notifier so the fallback
                    // dims live without a whole-reader rebuild.
                    child: ValueListenableBuilder<double?>(
                      valueListenable: _brightnessDragValue,
                      builder: (context, drag, _) => AnimatedContainer(
                        duration: MoliMotion.fast,
                        curve: MoliMotion.curve,
                        color: Colors.black.withValues(
                          alpha: drag == null
                              ? brightnessOverlayAlpha(_settings)
                              : ((1 - drag) * 0.72).clamp(0.0, 0.72),
                        ),
                      ),
                    ),
                  ),
                ),
              // Sleep-timer dim (1.0.9): gradual framework fade; any
              // touch wakes it (see _onReadingPointerDown). Same
              // 1.0.11 rule: TweenAnimationBuilder collapses to
              // nothing at alpha 0 instead of keeping a full-screen
              // opacity layer alive while reading.
              Positioned.fill(
                child: IgnorePointer(
                  child: TweenAnimationBuilder<double>(
                    tween: Tween(end: _sleepDimAlpha),
                    duration: Durations.medium1,
                    curve: MoliMotion.curve,
                    builder: (context, alpha, _) => alpha <= 0
                        ? const SizedBox.shrink()
                        : ColoredBox(
                            color: Colors.black.withValues(alpha: alpha),
                          ),
                  ),
                ),
              ),
              Positioned.fill(
                // The selection layer sits outside the reading
                // Listener; wrap it so a handle drag whose pan
                // recognizer was cancelled by an edge page flip
                // still gets its move/up routed (cross-page
                // selection keeps following and always ends).
                child: Listener(
                  behavior: HitTestBehavior.translucent,
                  onPointerMove: _onReadingPointerMove,
                  onPointerUp: _onReadingPointerUp,
                  onPointerCancel: _onReadingPointerCancel,
                  child: _selectionLayer(layout, palette, width, height),
                ),
              ),
              // Spinner only when there is no current page to keep
              // showing while the next chapter loads, or while a
              // very large chapter paginates in slices (1.0.16).
              if ((_switchingChapter || _paginationJobSignature != null) &&
                  _pages.isEmpty &&
                  _turnFromSnapshot == null)
                Positioned.fill(
                  child: ColoredBox(
                    color: palette.background.withValues(alpha: 0.78),
                    child: Center(child: const MoliPageSpinner()),
                  ),
                ),
              if (_pendingChapterVisible && _pendingChapterIndex != null)
                Positioned.fill(
                  child: ColoredBox(
                    color: palette.background,
                    child: MoliLoadingPlaceholder(
                      key: const ValueKey('reader-chapter-placeholder'),
                      title: _titleAt(_pendingChapterIndex!),
                      message: '正在加载这一章…',
                      error: _pendingChapterError,
                      onRetry: () {
                        final target = _pendingChapterIndex!;
                        setState(() => _pendingChapterError = null);
                        unawaited(_goToChapter(target, directJump: true));
                      },
                      onBack: () => setState(() {
                        _pendingChapterIndex = null;
                        _pendingChapterError = null;
                        _pendingChapterVisible = false;
                      }),
                    ),
                  ),
                ),
              if (_refreshingPage)
                Positioned.fill(
                  child: IgnorePointer(
                    child: Center(
                      child: ReaderPageRefreshIndicator(
                        key: const ValueKey('reader-page-refreshing'),
                        palette: palette,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

/// One fragment's cached selection geometry (1.0.5).
class _SelectionGeometryEntry {
  _SelectionGeometryEntry({
    required this.fragment,
    required this.block,
    required this.top,
    required this.xInset,
    required this.padTop,
    required this.built,
    required this.painter,
  });

  final PageFragment fragment;
  final ContentBlock block;
  final double top;
  final double xInset;
  final double padTop;
  final BuiltSpan built;
  final TextPainter painter;

  void dispose() {
    painter.dispose();
    built.disposeRecognizers();
  }
}

/// Per-page selection geometry cache; disposed when page/layout/
/// typography changes. Bounded to one page's fragments.
class _SelectionGeometryCache {
  _SelectionGeometryCache(this.key);

  final String key;
  final Map<int, _SelectionGeometryEntry> entries = {};

  void dispose() {
    for (final entry in entries.values) {
      entry.dispose();
    }
    entries.clear();
  }
}

/// Reader page layout: a thin delegate over [ReaderChromeGeometry]
/// (pagination.dart, 1.0.10) so the content box pagination measures
/// and the chrome rectangles painted here come from one calculation
/// and can never drift apart. Defaults reproduce the pre-1.0.10
/// layout exactly, so upgrading does not re-paginate anyone who
/// never opens the interface panel.
class _ReaderLayout {
  const _ReaderLayout({
    required this.width,
    required this.height,
    required this.contentWidth,
    required this.contentHeight,
    required this.left,
    required this.right,
    required this.topPad,
    required this.bottomPad,
    required this.headerHeight,
    required this.footerHeight,
    required this.headerTotal,
    required this.footerTotal,
    required this.headerLeft,
    required this.headerRight,
    required this.footerLeft,
    required this.footerRight,
    required this.headerDividerGap,
    required this.footerDividerGap,
    required this.headerTopOffset,
    required this.footerBottomOffset,
    required this.compact,
  });

  final double width;
  final double height;
  final double contentWidth;
  final double contentHeight;
  final double left;
  final double right;
  final double topPad;
  final double bottomPad;
  final double headerHeight;
  final double footerHeight;

  /// Header/footer block heights including margins, divider and the
  /// body top/bottom margin. The page reserves this space; the text
  /// itself is drawn in a fixed layer above the edge blur bands.
  final double headerTotal;
  final double footerTotal;

  /// Header/footer side margins (explicit settings values, or the
  /// body side margins while unset).
  final double headerLeft;
  final double headerRight;
  final double footerLeft;
  final double footerRight;

  /// Header/footer divider gaps incl. baseline-grid remainder
  /// halves (1.0.32); body margins stay exactly as declared.
  final double headerDividerGap;
  final double footerDividerGap;
  final double headerTopOffset;
  final double footerBottomOffset;
  final bool compact;

  static _ReaderLayout compute(
    double width,
    double height, {
    required ReaderSettings settings,
    double topInset = 0,
    double bottomInset = 0,
  }) {
    final geometry = ReaderChromeGeometry.compute(
      width,
      height,
      settings: settings,
      topInset: topInset,
      bottomInset: bottomInset,
    );
    return _ReaderLayout(
      width: geometry.width,
      height: geometry.height,
      contentWidth: geometry.contentWidth,
      contentHeight: geometry.contentHeight,
      left: geometry.left,
      right: geometry.right,
      topPad: geometry.topPad,
      bottomPad: geometry.bottomPad,
      headerHeight: geometry.headerHeight,
      footerHeight: geometry.footerHeight,
      headerTotal: geometry.headerTotal,
      footerTotal: geometry.footerTotal,
      headerLeft: geometry.headerLeft,
      headerRight: geometry.headerRight,
      footerLeft: geometry.footerLeft,
      footerRight: geometry.footerRight,
      headerDividerGap: geometry.headerDividerGap,
      footerDividerGap: geometry.footerDividerGap,
      headerTopOffset: geometry.headerTopOffset,
      footerBottomOffset: geometry.footerBottomOffset,
      compact: geometry.compact,
    );
  }
}

/// Fixed page header/footer, layered above the always-on edge blur
/// bands so the text stays crisp while the body fades underneath.
/// Left/center/right slots render the user's info templates
/// ([ReaderSettings.headerLeft] etc., 1.0.10) against an
/// [InfoTemplateContext]: {章节} {时间} {电量图标}/{电量}
/// {页码}/{总页数} {书名} {阅读进度}. Font sizes, text/divider
/// colours, per-side divider switches and header/footer margins all
/// come from settings; the rectangles come from [_ReaderLayout]
/// (ReaderChromeGeometry), the same numbers pagination reserved.
class _ReaderPageChrome extends StatelessWidget {
  const _ReaderPageChrome({
    required this.layout,
    required this.palette,
    required this.book,
    required this.chapterTitle,
    required this.settings,
    required this.pageIndex,
    required this.pageCount,
    required this.percent,
    required this.batteryPercent,
    required this.now,
  });

  final _ReaderLayout layout;
  final ReadingPalette palette;
  final Book book;
  final String chapterTitle;
  final ReaderSettings settings;
  final int pageIndex;
  final int pageCount;
  final double percent;

  /// Battery level 0..100, or null when unknown: the {电量图标}
  /// segment then renders nothing.
  final int? batteryPercent;
  final DateTime now;

  static IconData _batteryIcon(int level) => switch (level) {
    >= 95 => Icons.battery_full,
    >= 80 => Icons.battery_6_bar,
    >= 65 => Icons.battery_5_bar,
    >= 50 => Icons.battery_4_bar,
    >= 35 => Icons.battery_3_bar,
    >= 20 => Icons.battery_2_bar,
    >= 10 => Icons.battery_1_bar,
    _ => Icons.battery_0_bar,
  };

  /// One template slot. Plain templates (and a battery segment with
  /// an unknown level) render as a single [Text]; a known level
  /// renders the real battery glyph + percent inline.
  Widget _slot(
    String template,
    TextStyle style,
    TextAlign align,
    InfoTemplateContext ctx,
  ) {
    final segments = parseInfoTemplate(template, ctx);
    final level = ctx.batteryPercent;
    final hasBattery = segments.any((segment) => segment.isBatteryIcon);
    if (!hasBattery || level == null) {
      var text = segments.map((segment) => segment.text).join();
      if (hasBattery) {
        // The battery segment rendered empty: do not leave the
        // separator spaces that surrounded it behind.
        text = text.replaceAll(RegExp(r'\s+'), ' ').trim();
      }
      // Header and footer keep their configured font size
      // (batch237): a long chapter title used to shrink inside
      // its slot while short footer text stayed full size, so
      // the two rows looked like different sizes. Overflow now
      // ellipsizes at the same size instead of scaling down.
      return Align(
        alignment: align == TextAlign.left
            ? Alignment.centerLeft
            : align == TextAlign.right
            ? Alignment.centerRight
            : Alignment.center,
        child: Text(
          text,
          maxLines: 1,
          softWrap: false,
          overflow: TextOverflow.ellipsis,
          textAlign: align,
          style: style,
          textScaler: TextScaler.noScaling,
        ),
      );
    }
    return Align(
      alignment: align == TextAlign.left
          ? Alignment.centerLeft
          : align == TextAlign.right
          ? Alignment.centerRight
          : Alignment.center,
      child: Text.rich(
        TextSpan(
          style: style,
          children: [
            for (final segment in segments)
              if (segment.isBatteryIcon)
                WidgetSpan(
                  alignment: PlaceholderAlignment.middle,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // Horizontal battery, cap on the right,
                      // fill left-to-right, like the system
                      // status bar. The Material battery_* glyphs
                      // are VERTICAL (cap on top, fill bottom-up;
                      // 1.0.18 wrongly shipped them as-is, user
                      // device check), so rotate 90° clockwise:
                      // cap top->right, fill bottom-up becomes
                      // left-to-right (1.0.20). The layout box is
                      // trimmed to the rotated glyph (wide, short)
                      // so it aligns with the percent text.
                      SizedBox(
                        width: (style.fontSize ?? 11) * 1.3,
                        height: (style.fontSize ?? 11) * 1.3 * 0.72,
                        child: OverflowBox(
                          maxWidth: (style.fontSize ?? 11) * 1.3,
                          maxHeight: (style.fontSize ?? 11) * 1.3,
                          child: RotatedBox(
                            quarterTurns: 1,
                            child: Icon(
                              _batteryIcon(level),
                              size: (style.fontSize ?? 11) * 1.3,
                              color: style.color,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 2),
                      Text(
                        '${level.clamp(0, 100)}%',
                        style: style,
                        textScaler: TextScaler.noScaling,
                      ),
                    ],
                  ),
                )
              else if (segment.text.isNotEmpty)
                TextSpan(text: segment.text),
          ],
        ),
        maxLines: 1,
        softWrap: false,
        overflow: TextOverflow.ellipsis,
        textAlign: align,
        textScaler: TextScaler.noScaling,
      ),
    );
  }

  double _slotIntrinsicWidth(
    String template,
    TextStyle style,
    InfoTemplateContext ctx,
  ) {
    final segments = parseInfoTemplate(template, ctx);
    final level = ctx.batteryPercent;
    var width = 0.0;
    for (final segment in segments) {
      if (segment.isBatteryIcon) {
        if (level == null) continue;
        width += (style.fontSize ?? 11) * 1.3 + 2;
        width += _textWidth('${level.clamp(0, 100)}%', style);
      } else {
        width += _textWidth(segment.text, style);
      }
    }
    return width;
  }

  double _textWidth(String text, TextStyle style) {
    if (text.isEmpty) return 0;
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      maxLines: 1,
      textDirection: TextDirection.ltr,
      textScaler: TextScaler.noScaling,
    )..layout();
    return painter.width;
  }

  Widget _row(
    String left,
    String center,
    String right,
    TextStyle style,
    InfoTemplateContext ctx, {
    bool leftPriority = false,
  }) {
    if (!leftPriority) {
      return Row(
        children: [
          Expanded(flex: 4, child: _slot(left, style, TextAlign.left, ctx)),
          Expanded(flex: 3, child: _slot(center, style, TextAlign.center, ctx)),
          Expanded(flex: 4, child: _slot(right, style, TextAlign.right, ctx)),
        ],
      );
    }
    // Header (batch237 follow-up): a long chapter title extends
    // right at full size instead of ellipsizing inside its old
    // 4/11 slot, but only into empty space: centre/right info
    // keep their full width and the title stops before them,
    // never overlapping.
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        if (!width.isFinite || width <= 0) {
          return _slot(left, style, TextAlign.left, ctx);
        }
        const gap = 8.0;
        final leftNeed = _slotIntrinsicWidth(left, style, ctx);
        final centerNeed = _slotIntrinsicWidth(center, style, ctx);
        final rightNeed = _slotIntrinsicWidth(right, style, ctx);
        if (leftNeed <= width * 4 / 11 &&
            centerNeed <= width * 3 / 11 &&
            rightNeed <= width * 4 / 11) {
          return Row(
            children: [
              Expanded(flex: 4, child: _slot(left, style, TextAlign.left, ctx)),
              Expanded(
                flex: 3,
                child: _slot(center, style, TextAlign.center, ctx),
              ),
              Expanded(
                flex: 4,
                child: _slot(right, style, TextAlign.right, ctx),
              ),
            ],
          );
        }
        final centerGap = centerNeed > 0 ? gap : 0.0;
        final rightGap = rightNeed > 0 ? gap : 0.0;
        final reserved = centerNeed + centerGap + rightNeed + rightGap;
        final leftWidth = math.min(leftNeed, math.max(0.0, width - reserved));
        final centerWidth = centerNeed;
        final rightWidth = rightNeed;
        return Row(
          children: [
            SizedBox(
              width: leftWidth,
              child: _slot(left, style, TextAlign.left, ctx),
            ),
            if (centerWidth > 0) ...[
              SizedBox(width: centerGap),
              SizedBox(
                width: centerWidth,
                child: _slot(center, style, TextAlign.center, ctx),
              ),
            ],
            const Spacer(),
            if (rightWidth > 0) ...[
              SizedBox(width: rightGap),
              SizedBox(
                width: rightWidth,
                child: _slot(right, style, TextAlign.right, ctx),
              ),
            ],
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    // Custom info colours win; the defaults follow the palette,
    // blended toward the body ink with no alpha (1.0.5
    // contrast rule) — the same derivation as
    // ReaderSettings.effectiveInfoTextColor on the target palette.
    // 黑夜 ignores user-picked info colours too (1.0.13): one
    // dedicated night ink/divider, always readable.
    // Derive from the palette actually being painted. Custom info
    // colours apply on a light palette only, just as before.
    final animated = palette.isDark;
    final defaultInfoColor = Color.lerp(palette.secondary, palette.text, 0.38)!;
    final infoColor = !animated && settings.infoTextColorArgb != null
        ? Color(settings.infoTextColorArgb!)
        : defaultInfoColor;
    final dividerColor = !animated && settings.infoDividerColorArgb != null
        ? Color(settings.infoDividerColorArgb!)
        : palette.divider;
    final headerStyle = MoliType.sans(
      fontSize: settings.headerFontSize,
      letterSpacing: 0.4,
      color: infoColor,
      fontWeight: FontWeight.w500,
      height: 1.2,
    );
    final footerStyle = MoliType.sans(
      fontSize: settings.footerFontSize,
      letterSpacing: 0.4,
      color: infoColor,
      fontWeight: FontWeight.w500,
      height: 1.2,
    );
    final ctx = InfoTemplateContext(
      chapterTitle: convertChineseText(
        chapterTitle,
        settings.chineseConversion,
      ),
      bookTitle: convertChineseText(book.title, settings.chineseConversion),
      page: pageIndex + 1,
      totalPages: pageCount < 1 ? 1 : pageCount,
      progress: percent,
      time: now,
      batteryPercent: batteryPercent,
    );
    Widget rule() => DecoratedBox(
      decoration: BoxDecoration(color: dividerColor),
      child: const SizedBox(height: 1, width: double.infinity),
    );
    return Stack(
      fit: StackFit.expand,
      children: [
        if (settings.showHeader)
          Positioned(
            top: layout.topPad + layout.headerTopOffset,
            left: layout.headerLeft,
            right: layout.headerRight,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  height: layout.headerHeight,
                  child: _row(
                    settings.headerLeft,
                    settings.headerCenter,
                    settings.headerRight,
                    headerStyle,
                    ctx,
                    leftPriority: true,
                  ),
                ),
                SizedBox(height: layout.headerDividerGap),
                if (settings.showHeaderDivider) rule(),
              ],
            ),
          ),
        if (settings.showFooter)
          Positioned(
            bottom: layout.bottomPad + layout.footerBottomOffset,
            left: layout.footerLeft,
            right: layout.footerRight,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (settings.showFooterDivider) rule(),
                SizedBox(height: layout.footerDividerGap),
                SizedBox(
                  height: layout.footerHeight,
                  child: _row(
                    settings.footerLeft,
                    settings.footerCenter,
                    settings.footerRight,
                    footerStyle,
                    ctx,
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

/// One owned [ui.Image] shared by every cache key and mounted SVG widget
/// that refers to it. The image is disposed exactly once, after it has
/// left the raster cache and every widget lease has been returned.
class _RasterCacheEntry {
  _RasterCacheEntry(this.image);

  final ui.Image image;
  int cacheKeys = 0;
  int leases = 0;
  bool _disposed = false;
  bool _disposeScheduled = false;

  bool get isDisposed => _disposed;

  _RasterLease acquire() {
    assert(!_disposed, 'SVG raster acquired after disposal');
    leases++;
    return _RasterLease(this);
  }

  void _releaseLease() {
    assert(leases > 0);
    leases--;
    _disposeIfUnused();
  }

  void _disposeIfUnused() {
    if (_disposed || cacheKeys > 0 || leases > 0 || _disposeScheduled) return;
    _disposeScheduled = true;
    // A FutureBuilder may have been handed this image during the current
    // frame but not built yet. Let that frame acquire its widget lease first;
    // a lease keeps the image alive for as long as RawImage can paint it.
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _disposeScheduled = false;
      if (_disposed || cacheKeys > 0 || leases > 0) return;
      _disposed = true;
      _liveRasterEntries.remove(this);
      image.dispose();
    });
    SchedulerBinding.instance.scheduleFrame();
  }
}

class _RasterLease {
  _RasterLease(this.entry);

  final _RasterCacheEntry entry;
  bool _released = false;

  void release() {
    if (_released) return;
    _released = true;
    entry._releaseLease();
  }
}

final List<_RasterCacheEntry> _liveRasterEntries = <_RasterCacheEntry>[];

/// SVG artwork with a pre-rasterized cache (1.0.16, reader heat
/// fix): full-screen chapter backgrounds and body SVGs used to
/// re-parse/re-rasterize through [SvgPicture] on every rebuild
/// and page turn. Now the parsed picture is cached by content
/// hash and rasterized once per display-size bucket (64dp grid
/// + device-pixel-ratio bucket) into a [ui.Image]; repeat builds
/// paint the cached bitmap. Both caches are capacity-bounded
/// LRU (12 rasters / 8 parsed pictures). Cover art is not part
/// of this cache (shelf side owns it).
class ReaderCachedSvgPicture extends StatefulWidget {
  const ReaderCachedSvgPicture({
    super.key,
    this.svgText,
    this.bytes,
    this.fit = BoxFit.contain,
    required this.placeholder,
    required this.error,
  }) : assert(svgText != null || bytes != null);

  final String? svgText;
  final Uint8List? bytes;
  final BoxFit fit;
  final Widget placeholder;
  final Widget error;

  static const _maxRasters = 12;
  static const _maxPictures = 8;
  static final Map<String, Future<_RasterCacheEntry?>> _rasters = {};

  /// Completed rasters by the same key, so a repeat build paints
  /// the bitmap synchronously instead of flashing the placeholder
  /// for the one frame a [FutureBuilder] needs to resubscribe.
  static final Map<String, _RasterCacheEntry> _rasterImages = {};
  static final Map<String, Future<PictureInfo>> _pictures = {};

  /// Identity-keyed content hashes for byte sources: hashing a
  /// multi-MB SVG on every build would defeat the cache; the
  /// same bytes instance (assets map) hashes once. Strings
  /// cannot key an [Expando], so text sources memoize in the
  /// widget state instead (same instance from the chapter
  /// background field on every rebuild).
  static final Expando<String> _hashByIdentity = Expando<String>();

  @visibleForTesting
  static int get debugRasterCacheEntries => _rasters.length;

  @visibleForTesting
  static int get debugResidentRasterImages => _rasterImages.length;

  @visibleForTesting
  static int get debugLiveRasterImageCount => _liveRasterEntries.length;

  @visibleForTesting
  static List<ui.Image> get debugRasterImages => [
    for (final entry in _rasterImages.values) entry.image,
  ];

  @visibleForTesting
  static void debugClearCaches() {
    for (final entry in _rasterImages.values) {
      entry.cacheKeys = 0;
      entry._disposeIfUnused();
    }
    _rasters.clear();
    _rasterImages.clear();
    _pictures.clear();
  }

  static String _fnvHash(int length, int Function(int) byteAt) {
    // Dual FNV-1a 32-bit (JS-safe for web) over full content + length.
    var h1 = 0x811c9dc5;
    var h2 = 0x01000193 ^ 0x811c9dc5;
    for (var i = 0; i < length; i++) {
      final b = byteAt(i) & 0xff;
      h1 = ((h1 ^ b) * 0x01000193) & 0xffffffff;
      h2 = ((h2 ^ (b + i & 0xff)) * 0x01000193) & 0xffffffff;
    }
    return '${length.toRadixString(16)}-${h1.toRadixString(16)}-${h2.toRadixString(16)}';
  }

  String _computeHash() {
    final text = svgText;
    if (text != null) return _fnvHash(text.length, text.codeUnitAt);
    final data = bytes!;
    final cached = _hashByIdentity[data];
    if (cached != null) return cached;
    final key = _fnvHash(data.length, (i) => data[i]);
    _hashByIdentity[data] = key;
    return key;
  }

  BytesLoader get _loader {
    final text = svgText;
    return text != null ? SvgStringLoader(text) : SvgBytesLoader(bytes!);
  }

  static void _trim<K, V>(Map<K, V> cache, int capacity) {
    while (cache.length > capacity) {
      cache.remove(cache.keys.first);
    }
  }

  /// Registers the single owned entry for [image]. Identity, rather than
  /// equality or a cache key, decides ownership so aliases can never cause
  /// the same [ui.Image] handle to be disposed twice.
  static _RasterCacheEntry _entryForImage(ui.Image image) {
    for (final entry in _liveRasterEntries) {
      if (!entry.isDisposed && identical(entry.image, image)) return entry;
    }
    final entry = _RasterCacheEntry(image);
    _liveRasterEntries.add(entry);
    return entry;
  }

  static void _putRasterEntry(String key, _RasterCacheEntry entry) {
    final previous = _rasterImages[key];
    if (identical(previous, entry)) return;
    if (previous != null) _removeRasterKey(key);
    _rasterImages[key] = entry;
    entry.cacheKeys++;
  }

  static void _removeRasterKey(String key) {
    final entry = _rasterImages.remove(key);
    if (entry == null) return;
    assert(entry.cacheKeys > 0);
    entry.cacheKeys--;
    entry._disposeIfUnused();
  }

  /// Bounds both completed images and in-flight/raster-placeholder entries.
  /// Evicting an in-flight future only drops the cache's reference: its
  /// result becomes widget-owned, or is disposed if nobody consumes it.
  static void _trimRasters() {
    while (_rasters.length > _maxRasters) {
      final key = _rasters.keys.first;
      _rasters.remove(key);
      _removeRasterKey(key);
    }
  }

  Future<PictureInfo> _picture(String hash) {
    final cached = _pictures.remove(hash);
    if (cached != null) {
      _pictures[hash] = cached; // LRU touch
      return cached;
    }
    final future = vg.loadPicture(_loader, null);
    _pictures[hash] = future;
    _trim(_pictures, _maxPictures);
    // A failed parse must not poison the cache.
    unawaited(
      future.then<void>(
        (_) {},
        onError: (Object _) {
          if (identical(_pictures[hash], future)) _pictures.remove(hash);
        },
      ),
    );
    return future;
  }

  String _rasterKey(String hash, Size logical, double dpr) {
    // Size bucket: 64dp grid so small layout jitter (menu bars,
    // split-screen drags) reuses one raster; DPR bucketed to
    // half-steps for the same reason.
    final bucketW = math.max(64, (logical.width / 64).ceil() * 64);
    final bucketH = math.max(64, (logical.height / 64).ceil() * 64);
    final dprBucket = (dpr * 2).round() / 2;
    return '$hash|${bucketW}x$bucketH|${fit.name}|$dprBucket';
  }

  Future<_RasterCacheEntry?> _raster(String hash, Size logical, double dpr) {
    final bucketW = math.max(64, (logical.width / 64).ceil() * 64);
    final bucketH = math.max(64, (logical.height / 64).ceil() * 64);
    final dprBucket = (dpr * 2).round() / 2;
    final key = _rasterKey(hash, logical, dpr);
    final cached = _rasters.remove(key);
    if (cached != null) {
      _rasters[key] = cached; // LRU touch
      return cached;
    }
    final future = () async {
      final info = await _picture(hash);
      final intrinsic = info.size;
      if (intrinsic.width <= 0 || intrinsic.height <= 0) return null;
      final scaleX = bucketW / intrinsic.width;
      final scaleY = bucketH / intrinsic.height;
      final (sx, sy) = switch (fit) {
        BoxFit.cover => (math.max(scaleX, scaleY), math.max(scaleX, scaleY)),
        BoxFit.fill => (scaleX, scaleY),
        BoxFit.fitWidth => (scaleX, scaleX),
        BoxFit.fitHeight => (scaleY, scaleY),
        BoxFit.none => (1.0, 1.0),
        BoxFit.scaleDown => (
          math.min(1.0, math.min(scaleX, scaleY)),
          math.min(1.0, math.min(scaleX, scaleY)),
        ),
        _ => (math.min(scaleX, scaleY), math.min(scaleX, scaleY)),
      };
      var rasterW = intrinsic.width * sx * dprBucket;
      var rasterH = intrinsic.height * sy * dprBucket;
      // Bound resident bitmap size (~16MB RGBA worst case).
      const maxPixels = 4 * 1024 * 1024;
      if (rasterW * rasterH > maxPixels) {
        final shrink = math.sqrt(maxPixels / (rasterW * rasterH));
        rasterW *= shrink;
        rasterH *= shrink;
      }
      final widthPx = math.max(1, rasterW.round());
      final heightPx = math.max(1, rasterH.round());
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder)
        ..scale(widthPx / intrinsic.width, heightPx / intrinsic.height);
      canvas.drawPicture(info.picture);
      final picture = recorder.endRecording();
      try {
        final image = await picture.toImage(widthPx, heightPx);
        return _entryForImage(image);
      } finally {
        picture.dispose();
      }
    }();
    _rasters[key] = future;
    _trimRasters();
    unawaited(
      future.then<void>(
        (entry) {
          if (entry == null) {
            if (identical(_rasters[key], future)) _rasters.remove(key);
            return;
          }
          if (identical(_rasters[key], future)) {
            _putRasterEntry(key, entry);
          } else {
            // The future was evicted while in flight. A FutureBuilder may
            // still claim the result during the next frame; if not, the
            // scheduled check disposes this otherwise unreferenced handle.
            entry._disposeIfUnused();
          }
        },
        onError: (Object _) {
          if (identical(_rasters[key], future)) _rasters.remove(key);
        },
      ),
    );
    return future;
  }

  @override
  State<ReaderCachedSvgPicture> createState() => _ReaderCachedSvgPictureState();
}

class _ReaderCachedSvgPictureState extends State<ReaderCachedSvgPicture> {
  Future<_RasterCacheEntry?>? _future;
  String? _futureKey;
  Object? _hashSource;
  String? _hash;
  _RasterLease? _rasterLease;

  String get _contentHash {
    final source = widget.svgText ?? widget.bytes!;
    if (!identical(source, _hashSource) || _hash == null) {
      _hashSource = source;
      _hash = widget._computeHash();
    }
    return _hash!;
  }

  /// Holds an image lease for exactly as long as this widget may still
  /// paint it. Cache eviction can then safely drop its own reference.
  ui.Image _holdRaster(_RasterCacheEntry entry) {
    if (!identical(_rasterLease?.entry, entry)) {
      final previous = _rasterLease;
      _rasterLease = entry.acquire();
      _releaseRasterAfterFrame(previous);
    }
    return entry.image;
  }

  void _dropRaster() {
    final previous = _rasterLease;
    if (previous == null) return;
    _rasterLease = null;
    _releaseRasterAfterFrame(previous);
  }

  void _releaseRasterAfterFrame(_RasterLease? lease) {
    if (lease == null) return;
    // RawImage still refers to the previous handle until the replacement
    // widget has been mounted. Return the lease after that frame.
    WidgetsBinding.instance.addPostFrameCallback((_) => lease.release());
  }

  @override
  void dispose() {
    _dropRaster();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final height = constraints.maxHeight;
        if (!width.isFinite || !height.isFinite || width <= 0 || height <= 0) {
          // Unbounded slot: fall back to the vector widget, which
          // sizes itself from the viewBox.
          _dropRaster();
          final text = widget.svgText;
          return text != null
              ? SvgPicture.string(
                  text,
                  fit: widget.fit,
                  placeholderBuilder: (_) => widget.placeholder,
                  errorBuilder: (_, _, _) => widget.error,
                )
              : SvgPicture.memory(
                  widget.bytes!,
                  fit: widget.fit,
                  placeholderBuilder: (_) => widget.placeholder,
                  errorBuilder: (_, _, _) => widget.error,
                );
        }
        final dpr = MediaQuery.devicePixelRatioOf(context);
        final hash = _contentHash;
        final size = Size(width, height);
        final key = widget._rasterKey(hash, size, dpr);
        final ready = ReaderCachedSvgPicture._rasterImages[key];
        if (ready != null) {
          return RawImage(
            image: _holdRaster(ready),
            fit: widget.fit,
            alignment: Alignment.center,
            filterQuality: FilterQuality.medium,
          );
        }
        if (key != _futureKey) {
          _futureKey = key;
          _future = widget._raster(hash, size, dpr);
        }
        return FutureBuilder<_RasterCacheEntry?>(
          future: _future,
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              _dropRaster();
              return widget.error;
            }
            final entry = snapshot.data;
            if (entry == null) {
              _dropRaster();
              return widget.placeholder;
            }
            return RawImage(
              image: _holdRaster(entry),
              fit: widget.fit,
              alignment: Alignment.center,
              filterQuality: FilterQuality.medium,
            );
          },
        );
      },
    );
  }
}

/// Clips a stationary whole page to the strip revealed by the
/// departing page in forward cover turns (1.0.22): only
/// x >= [left] paints, so the next page appears already in
/// place beneath while the current page slides away over it.
/// Clip for the live base layer: [path] when a transition
/// reveals only part of the base, full rect otherwise. The
/// ClipPath wrapper itself never appears/disappears (1.0.24) —
/// see the layer stack for why remounting the base is fatal
/// to boundary drags and landing positions.
class _BaseLayerClipper extends CustomClipper<Path> {
  const _BaseLayerClipper(this.path);

  final Path? path;

  @override
  Path getClip(Size size) => path ?? (Path()..addRect(Offset.zero & size));

  @override
  bool shouldReclip(_BaseLayerClipper oldClipper) => oldClipper.path != path;
}

class _RevealClipper extends CustomClipper<Rect> {
  const _RevealClipper(this.left);

  final double left;

  @override
  Rect getClip(Size size) =>
      Rect.fromLTRB(left.clamp(0.0, size.width), 0, size.width, size.height);

  @override
  bool shouldReclip(_RevealClipper oldClipper) => oldClipper.left != left;
}

/// Long-press recognizer for the simulation corner grab
/// (1.0.25). Only corner-zone pointers in simulation mode may
/// enter the arena ([isEligible]); every other pointer is
/// refused at pointer-down, so text selection, tap turns and
/// PageView swipes never compete with it. 320ms (vs framework
/// 500ms): long enough to stay distinct from a tap, short
/// enough that a natural hold-then-drag has already grabbed
/// before the finger travels. 40dp pre-accept drift tolerance
/// (vs framework 18dp): a real finger settling/rolling at the
/// screen edge drifts further than a synthetic one; a fast
/// horizontal swipe still loses to the PageView drag, which
/// accepts at 18dp horizontal long before the deadline.
class _CornerGrabGestureRecognizer extends LongPressGestureRecognizer {
  _CornerGrabGestureRecognizer({required this.isEligible})
    : super(duration: const Duration(milliseconds: 320));

  final bool Function(Offset globalPosition) isEligible;

  @override
  double? get preAcceptSlopTolerance => 40;

  @override
  bool isPointerAllowed(PointerDownEvent event) =>
      super.isPointerAllowed(event) && isEligible(event.position);
}

class _ReaderPageView extends StatelessWidget {
  const _ReaderPageView({
    required this.layout,
    required this.palette,
    required this.page,
    required this.blocks,
    required this.styles,
    required this.settings,
    required this.assets,
    required this.backgroundBytes,
    required this.backgroundSvgText,
    required this.onLinkTap,
    this.onImageLongPress,
    this.onTableLongPress,
    required this.highlightsForBlock,
    required this.onLongPress,
    this.onLongPressMove,
    this.onLongPressEnd,
    this.onLongPressCancel,
    this.splice = false,
  });

  final _ReaderLayout layout;
  final ReadingPalette palette;
  final ReaderPage page;
  final List<ContentBlock> blocks;
  final ReaderStyles styles;
  final ReaderSettings settings;
  final Map<int, Uint8List> assets;
  final Uint8List? backgroundBytes;
  final String? backgroundSvgText;
  final LinkTapCallback onLinkTap;

  /// Tap on an illustration (block + global position); null on
  /// snapshot layers, which are never interactive.
  final void Function(ContentBlock block, Offset globalPosition)?
  onImageLongPress;
  final void Function(ContentBlock block, Offset globalPosition)?
  onTableLongPress;
  final List<HighlightSpan> Function(int blockIndex) highlightsForBlock;
  final ValueChanged<Offset> onLongPress;
  final ValueChanged<Offset>? onLongPressMove;
  final VoidCallback? onLongPressEnd;
  final VoidCallback? onLongPressCancel;

  /// Vertical long-scroll splice (1.0.21): the page carries no
  /// header/footer placeholder — pages join at paragraph gap, the
  /// fixed chrome bands occlude the zones above/below the viewport.
  final bool splice;

  @override
  Widget build(BuildContext context) {
    // Global (screen) coordinates, never page-local (1.0.6): during a
    // turn animation the page is translated, so a left-edge tap's
    // page-local x lands in the centre/right zone and turned the
    // wrong way / summoned nothing; in scroll mode the item-local y
    // likewise broke selection geometry. Zones and selection are
    // screen-space concepts.
    // 1.0.29 single tap source: NO onTapUp here. The raw-pointer
    // Listener is the one and only tap delivery (identity-tracked);
    // a second detector copy was the double/triple-delivery root
    // cause of 连翻/跳多页. Long-press selection stays.
    // 1.1.0 — full-page (fixedPage) illustration: paint it edge to edge.
    // Pagination sizes it to the text column (contentWidth x contentHeight),
    // so the page margins plus the header/footer bands left a sandwich of
    // empty background on all four sides around what the book declares as a
    // whole-screen plate. A page that is only that image is now drawn at the
    // real page size. An isolated plate covers the viewport (BoxFit.cover);
    // otherwise a non-page-shaped illustration leaves the paper colour bars at
    // its edges. Pages that share the plate with text/caption keep the normal
    // contain layout so that no lettering is cropped away.
    // 卷首图全屏（batch108）：卷扉页有卷首图时整屏铺满显示
    // （无边距、无页眉页脚，chrome 已对卷页隐藏），图上自带
    // 卷名书法，不再叠居中卷名。滚动拼接同样占一整屏高。
    final volumeCoverIndex = page.volumeCoverBlockIndex;
    if (page.isVolumePage &&
        volumeCoverIndex != null &&
        volumeCoverIndex >= 0 &&
        volumeCoverIndex < blocks.length) {
      final coverBlock = blocks[volumeCoverIndex];
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onLongPressStart: (details) {
          final handler = onImageLongPress;
          if (handler != null) {
            handler(coverBlock, details.globalPosition);
          } else {
            onLongPress(details.globalPosition);
          }
        },
        child: SizedBox(
          width: layout.width,
          height: layout.height,
          child: RepaintBoundary(
            child: _BlockImage(
              block: coverBlock,
              assets: assets,
              palette: palette,
              displayWidth: layout.width,
              displayHeight: layout.height,
              fit: BoxFit.cover,
            ),
          ),
        ),
      );
    }
    final singleFragment = page.fragments.length == 1
        ? page.fragments.single
        : null;
    final fullBleedImagePage =
        !splice &&
        page.chapterTitle == null &&
        singleFragment != null &&
        singleFragment.isImage &&
        singleFragment.layout == FragmentLayout.fixedPage &&
        singleFragment.blockIndex >= 0 &&
        singleFragment.blockIndex < blocks.length &&
        // A declared small width (title-page logo) never bleeds:
        // cover-cropping it filled the screen with a blurred crop.
        (blocks[singleFragment.blockIndex].widthFraction == null ||
            blocks[singleFragment.blockIndex].widthFraction! >= 0.85) &&
        (blocks[singleFragment.blockIndex].imageCaption?.trim() ?? '').isEmpty;
    // CSS artwork covers (rather than being book-content illustrations) live
    // on a background-role block. The importer marks these blocks fixedPage
    // when the chapter is a designed page/plate. They are still painted only
    // by the background layer below — never as a paginated image fragment —
    // and must fill the viewport instead of appearing as a small contain-fit
    // inset over another copy of themselves.
    final fixedPageBackground = blocks.any(
      (block) =>
          block.type == BlockType.image &&
          block.imageRole == 'background' &&
          block.fixedPage,
    );
    // A chapter whose only content is a CSS full-page artwork (for example a
    // badge or plain full-screen plate) paginates to an empty fallback page.
    // Render that page as the artwork itself; a TOC-derived chapter title is
    // metadata here, not lettering printed over the image.
    final backgroundOnlyPage =
        !splice &&
        page.fragments.isEmpty &&
        page.volumeTitle == null &&
        fixedPageBackground;
    final Widget content;
    if (fullBleedImagePage) {
      content = _FragmentView(
        block: blocks[singleFragment.blockIndex],
        fragment: PageFragment(
          blockIndex: singleFragment.blockIndex,
          type: singleFragment.type,
          start: singleFragment.start,
          end: singleFragment.end,
          leadingGap: 0,
          trailingGap: 0,
          height: layout.height,
          layout: FragmentLayout.fixedPage,
          visualHeight: layout.height,
          visualWidthFraction: 1,
        ),
        styles: styles,
        palette: palette,
        assets: assets,
        width: layout.width,
        visualTop: true,
        visualBottom: true,
        onLinkTap: onLinkTap,
        onImageLongPress: onImageLongPress,
        onTableLongPress: onTableLongPress,
        highlights: highlightsForBlock(singleFragment.blockIndex),
        pageHeight: layout.height,
        bleedImage: true,
      );
    } else {
      content = GestureDetector(
        behavior: HitTestBehavior.opaque,
        onLongPressStart: (details) => onLongPress(details.globalPosition),
        onLongPressMoveUpdate: onLongPressMove == null
            ? null
            : (details) => onLongPressMove!(details.globalPosition),
        onLongPressEnd: onLongPressEnd == null
            ? null
            : (_) => onLongPressEnd!(),
        onLongPressCancel: onLongPressCancel,
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            layout.left,
            splice ? 0 : layout.topPad,
            layout.right,
            splice ? 0 : layout.bottomPad,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (!splice) SizedBox(height: layout.headerTotal),
              SizedBox(
                height: layout.contentHeight,
                width: layout.contentWidth,
                child: ClipRect(
                  child: _PageContent(
                    // Scroll splice joins pages continuously: a box
                    // crossing the splice must stay open there.
                    // Paged modes close the frame at the page edge.
                    closeBoxAtPageEdges: !splice,
                    page: page,
                    blocks: blocks,
                    styles: styles,
                    highlightsForBlock: highlightsForBlock,
                    palette: palette,
                    assets: assets,
                    onLinkTap: onLinkTap,
                    onImageLongPress: onImageLongPress,
                    onTableLongPress: onTableLongPress,
                  ),
                ),
              ),
              if (!splice) SizedBox(height: layout.footerTotal),
            ],
          ),
        ),
      );
    }
    // 页眉装饰图（batch111 pageBg）：只在第一页标题区背后
    // 右上绘制（原 background-position: right top / 390x190），
    // 不占正文流；夜间用 _dark 变体图。
    Widget? pageHeaderWidget;
    final headerIndex = blocks.indexWhere(
      (b) => b.type == BlockType.image && b.imageRole == 'pageHeader',
    );
    if (headerIndex >= 0 &&
        !page.isVolumePage &&
        page.fragments.isNotEmpty &&
        page.fragments.first.blockIndex <= headerIndex + 1) {
      final header = blocks[headerIndex];
      final headerAssetId =
          palette.isDark && header.darkBackgroundAssetId != null
          ? header.darkBackgroundAssetId
          : header.assetId;
      final headerBytes = headerAssetId == null ? null : assets[headerAssetId];
      // 下载落资产失败时按 URL 网络兜底（batch113）：此前只有
      // 资产字节才画，下载一失败页眉图整张消失且无任何提示。
      final headerUrl = palette.isDark
          ? (header.darkBackgroundImageUrl ?? header.imageUrl)
          : header.imageUrl;
      if (headerBytes != null || (headerUrl?.isNotEmpty ?? false)) {
        final aspect = header.aspectRatio ?? 390 / 190;
        pageHeaderWidget = Positioned(
          top: 0,
          right: 0,
          width: layout.width,
          height: layout.width / aspect,
          child: IgnorePointer(
            child: headerBytes != null
                ? Image(
                    image: decodedPageImageProvider(
                      headerBytes,
                      layout.width,
                      layout.width / aspect,
                      MediaQuery.devicePixelRatioOf(context),
                    ),
                    fit: BoxFit.cover,
                    alignment: Alignment.topRight,
                    gaplessPlayback: true,
                    filterQuality: FilterQuality.medium,
                    errorBuilder: (_, _, _) => const SizedBox.shrink(),
                  )
                : Image.network(
                    headerUrl!,
                    cacheWidth:
                        (layout.width * MediaQuery.devicePixelRatioOf(context))
                            .round()
                            .clamp(320, 1920),
                    fit: BoxFit.cover,
                    alignment: Alignment.topRight,
                    gaplessPlayback: true,
                    filterQuality: FilterQuality.medium,
                    errorBuilder: (_, _, _) => const SizedBox.shrink(),
                  ),
          ),
        );
      }
    }
    final background = backgroundBytes;
    final backgroundSvg = backgroundSvgText;
    if (fullBleedImagePage) {
      final plate = blocks[singleFragment.blockIndex];
      final plateBytes = plate.assetId == null ? null : assets[plate.assetId];
      final samePlate = backgroundSvg != null
          ? backgroundSvg == plate.svgText
          : identical(background, plateBytes);
      // Some chapters declare the same artwork as both the CSS page background
      // and an inline plate. The paginator keeps only the inline fragment;
      // painting the background too would duplicate it. Draw that sole
      // fragment at full bleed instead.
      if (samePlate) return content;
    }
    // 1.1.0: EPUB chapter artwork is painted in BOTH palettes, in
    // its original colours. 1.0.13 skipped the plate at night (a
    // light plate under night ink was ~1.2:1), but that made the
    // same book's illustrations visibly differ between day and
    // night. The artwork now keeps its own colours everywhere; the
    // reader adds no tint, brightness or inversion to it.
    if (background == null && backgroundSvg == null) {
      if (pageHeaderWidget == null) return content;
      return Stack(
        fit: StackFit.expand,
        children: [
          pageHeaderWidget,
          Positioned.fill(child: content),
        ],
      );
    }
    Widget backgroundWidget;
    if (backgroundSvg != null) {
      backgroundWidget = ReaderCachedSvgPicture(
        svgText: backgroundSvg,
        // 1.0.22: page plates contain-fit whole — cover
        // cropped decorative artwork and overflowed the page.
        fit: fullBleedImagePage || fixedPageBackground
            ? BoxFit.cover
            : BoxFit.contain,
        placeholder: ColoredBox(color: palette.background),
        error: ColoredBox(color: palette.background),
      );
    } else if (looksLikeSvgBytes(background!)) {
      backgroundWidget = ReaderCachedSvgPicture(
        bytes: background,
        // 1.0.22: page plates contain-fit whole — cover
        // cropped decorative artwork and overflowed the page.
        fit: fullBleedImagePage || fixedPageBackground
            ? BoxFit.cover
            : BoxFit.contain,
        placeholder: ColoredBox(color: palette.background),
        error: ColoredBox(color: palette.background),
      );
    } else {
      backgroundWidget = Image(
        // Same double-bounded provider the precache requests
        // (1.0.9): width AND height capped, fit policy keeps aspect.
        image: decodedPageImageProvider(
          background,
          MediaQuery.sizeOf(context).width,
          MediaQuery.sizeOf(context).height,
          MediaQuery.devicePixelRatioOf(context),
        ),
        // 1.0.22: page plates contain-fit whole — cover
        // cropped decorative artwork and overflowed the page.
        fit: fullBleedImagePage || fixedPageBackground
            ? BoxFit.cover
            : BoxFit.contain,
        alignment: Alignment.center,
        gaplessPlayback: true,
        filterQuality: FilterQuality.medium,
        errorBuilder: (_, _, _) => ColoredBox(color: palette.background),
      );
    }
    if (backgroundOnlyPage) {
      return SizedBox.expand(child: backgroundWidget);
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        Positioned.fill(child: backgroundWidget),
        ?pageHeaderWidget,
        Positioned.fill(child: content),
      ],
    );
  }
}

class _PageContent extends StatelessWidget {
  const _PageContent({
    this.closeBoxAtPageEdges = true,
    required this.page,
    required this.blocks,
    required this.styles,
    required this.palette,
    required this.assets,
    required this.onLinkTap,
    this.onImageLongPress,
    this.onTableLongPress,
    required this.highlightsForBlock,
  });

  /// Close a continuing box frame at the page top/bottom edge
  /// (1.0.31): paged modes show each page as a complete frame
  /// segment instead of side lines ending open at the page
  /// tail. Scroll splice passes false (pages join seamlessly).
  final bool closeBoxAtPageEdges;
  final ReaderPage page;
  final List<ContentBlock> blocks;
  final ReaderStyles styles;
  final ReadingPalette palette;
  final Map<int, Uint8List> assets;
  final LinkTapCallback onLinkTap;
  final void Function(ContentBlock block, Offset globalPosition)?
  onImageLongPress;
  final void Function(ContentBlock block, Offset globalPosition)?
  onTableLongPress;
  final List<HighlightSpan> Function(int blockIndex) highlightsForBlock;

  bool _sameBox(ContentBlock a, ContentBlock b) {
    final signature = styles.boxSignature(a);
    return signature != null && signature == styles.boxSignature(b);
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final children = <Widget>[];
        // Volume title page （卷扉页）: one centred page, no body, no
        // chapter header. Restrained ornament: hairlines + diamond.
        if (page.isVolumePage) {
          final coverIndex = page.volumeCoverBlockIndex;
          if (coverIndex != null &&
              coverIndex >= 0 &&
              coverIndex < blocks.length) {
            return SizedBox(
              height: constraints.maxHeight,
              width: width,
              child: _BlockImage(
                block: blocks[coverIndex],
                assets: assets,
                palette: palette,
                displayWidth: width,
                displayHeight: constraints.maxHeight,
                fit: BoxFit.cover,
              ),
            );
          }
          final em = styles.settings.fontSize;
          Widget ornament() => Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 44,
                height: 1,
                color: palette.secondary.withValues(alpha: 0.55),
              ),
              const SizedBox(width: 10),
              Transform.rotate(
                angle: math.pi / 4,
                child: Container(
                  width: 6,
                  height: 6,
                  color: palette.secondary.withValues(alpha: 0.8),
                ),
              ),
              const SizedBox(width: 10),
              Container(
                width: 44,
                height: 1,
                color: palette.secondary.withValues(alpha: 0.55),
              ),
            ],
          );
          return SizedBox(
            height: constraints.maxHeight,
            width: width,
            child: Center(
              // A very long volume title scales down instead of
              // clipping (1.0.5).
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: SizedBox(
                  width: width,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      ornament(),
                      SizedBox(height: em * 1.1),
                      Text(
                        convertChineseText(
                          page.volumeTitle!,
                          styles.settings.chineseConversion,
                        ),
                        textAlign: TextAlign.center,
                        style: styles.volumeTitleStyle,
                        textScaler: TextScaler.noScaling,
                      ),
                      SizedBox(height: em * 1.1),
                      ornament(),
                    ],
                  ),
                ),
              ),
            ),
          );
        }
        // Chapter title block (1.0.3): painted inside the exact height
        // pagination reserved, larger/bolder than body, with a short
        // accent rule separating it from the first body line. The
        // top/bottom margins and 简繁 conversion are the same
        // settings values pagination measured with (1.0.10:
        // effectiveTitleMarginTop/Bottom + convertChineseText), so
        // reserved space and painted space cannot drift apart; a
        // hidden title reserves 0 and never reaches here.
        if (page.chapterTitle != null && page.chapterTitleHeight > 0) {
          final em = styles.settings.fontSize;
          final titleMarginBottom = styles.settings.effectiveTitleMarginBottom;
          // The accent rule sits inside the bottom margin: legacy
          // 0.5em below the title, clamped so a small custom margin
          // still contains rule + gap exactly.
          final ruleGap = math.min(
            em * 0.5,
            math.max(0.0, titleMarginBottom - 2),
          );
          children.add(
            SizedBox(
              height: page.chapterTitleHeight,
              // Pagination clamps the reserve to one page; scale the
              // title block down into it so nothing clips (1.0.5).
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: switch (styles.settings.titleAlign) {
                  'center' => Alignment.topCenter,
                  'right' => Alignment.topRight,
                  _ => Alignment.topLeft,
                },
                child: SizedBox(
                  width: width,
                  child: Column(
                    crossAxisAlignment: switch (styles.settings.titleAlign) {
                      'center' => CrossAxisAlignment.center,
                      'right' => CrossAxisAlignment.end,
                      _ => CrossAxisAlignment.start,
                    },
                    children: [
                      SizedBox(height: styles.settings.effectiveTitleMarginTop),
                      Text(
                        convertChineseText(
                          page.chapterTitle!,
                          styles.settings.chineseConversion,
                        ),
                        style: styles.chapterTitleStyle,
                        textAlign: switch (styles.settings.titleAlign) {
                          'center' => TextAlign.center,
                          'right' => TextAlign.right,
                          _ => TextAlign.left,
                        },
                        textScaler: TextScaler.noScaling,
                      ),
                      SizedBox(height: ruleGap),
                      Container(
                        width: 34,
                        height: 2,
                        decoration: BoxDecoration(
                          color: palette.secondary.withValues(alpha: 0.75),
                          borderRadius: BorderRadius.circular(99),
                        ),
                      ),
                      SizedBox(
                        height: math.max(0.0, titleMarginBottom - ruleGap - 2),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        }
        final fragments = page.fragments;
        final overlays = <PageFragment>[];
        // 1.0.22: assets already painted as foreground image or
        // page plate — block-box copies of them stay unpainted.
        final suppressBackgroundIds = <int>{
          for (final b in blocks)
            if (b.type == BlockType.image && b.assetId != null) b.assetId!,
        };
        final flowHeight =
            page.chapterTitleHeight +
            fragments.fold<double>(
              0,
              (sum, f) => sum + f.leadingGap + f.height + f.trailingGap,
            );
        final pageHeight = constraints.maxHeight.isFinite
            ? constraints.maxHeight
            : flowHeight;
        // Flow content is placed at the paginator's exact y offsets.
        // These can decrease at a negative CSS margin, which a Column
        // cannot model; the Stack keeps paint geometry and hit-testing
        // geometry aligned with ReaderStyles.gapBetween.
        final flowChildren = <Widget>[];
        var flowY = page.chapterTitleHeight;
        for (var i = 0; i < fragments.length; i++) {
          final fragment = fragments[i];
          if (fragment.blockIndex < 0 || fragment.blockIndex >= blocks.length) {
            continue;
          }
          // position:absolute/fixed fragments paint in the overlay
          // layer below, not in the flow column (1.0.21).
          if (fragment.isOverlay) {
            overlays.add(fragment);
            continue;
          }
          final block = blocks[fragment.blockIndex];
          final previous = i > 0 && fragments[i - 1].blockIndex < blocks.length
              ? blocks[fragments[i - 1].blockIndex]
              : null;
          final next =
              i + 1 < fragments.length &&
                  fragments[i + 1].blockIndex < blocks.length
              ? blocks[fragments[i + 1].blockIndex]
              : null;
          // Top edge and top padding share ONE judgement (1.0.26):
          // the paginator's boxTop. The renderer used to re-derive
          // visualTop from the previous fragment alone, so the two
          // could disagree and a top border landed with zero top
          // padding, pressing into the title glyphs.
          // Corner radius only on the merged frame's outer
          // edges (1.0.31): boxTop/boxBottom also mark band
          // padding inside the frame (blue title strip), whose
          // corners must stay square against the side borders.
          // Previous/next FLOW block (1.0.33): an overlay pill
          // between two frames is not the previous box member —
          // its stamped border used to suppress the new frame's
          // top radius, and a title overlay between same-
          // signature frames marks a new box on old books.
          ContentBlock? previousFlow;
          var crossedTitleBefore = false;
          for (var j = i - 1; j >= 0; j--) {
            final f = fragments[j];
            if (f.blockIndex < 0 || f.blockIndex >= blocks.length) continue;
            if (f.isOverlay) {
              final ob = blocks[f.blockIndex];
              if ((ob.posTopEm ?? 0) < 0 || (ob.posTop ?? 1) <= 0) {
                crossedTitleBefore = true;
              }
              continue;
            }
            previousFlow = blocks[f.blockIndex];
            break;
          }
          ContentBlock? nextFlow;
          var crossedTitleAfter = false;
          for (var j = i + 1; j < fragments.length; j++) {
            final f = fragments[j];
            if (f.blockIndex < 0 || f.blockIndex >= blocks.length) continue;
            if (f.isOverlay) {
              final ob = blocks[f.blockIndex];
              if ((ob.posTopEm ?? 0) < 0 || (ob.posTop ?? 1) <= 0) {
                crossedTitleAfter = true;
              }
              continue;
            }
            nextFlow = blocks[f.blockIndex];
            break;
          }
          final visualTop =
              fragment.boxTop &&
              !(previousFlow != null &&
                  _sameBox(previousFlow, block) &&
                  !crossedTitleBefore);
          final visualBottom =
              fragment.boxBottom &&
              !(nextFlow != null &&
                  _sameBox(block, nextFlow) &&
                  !crossedTitleAfter);
          Widget gap(double height, bool insideBox) {
            if (height <= 0) return const SizedBox.shrink();
            if (!insideBox) {
              return SizedBox(height: height, width: double.infinity);
            }
            return _BoxGap(block: block, styles: styles, height: height);
          }

          // Leading gap precedes the fragment. A negative gap is not a
          // widget: it pulls this fragment upward instead (no overlap
          // placeholder), so the following content is laid out exactly
          // as the paginator's margin-collapsed spacing.
          final leading = fragment.leadingGap;
          flowY += leading;
          if (leading > 0) {
            flowChildren.add(
              Positioned(
                left: 0,
                top: flowY - leading,
                width: width,
                child: gap(
                  leading,
                  previous != null && _sameBox(previous, block),
                ),
              ),
            );
          }
          final flexRow = fragment.flexWidth > 0;
          Widget fragmentView = _FragmentView(
            key: ValueKey(
              'frag-${fragment.blockIndex}-${fragment.start}-${fragment.end}-${fragment.tableRowStart}',
            ),
            block: block,
            fragment: fragment,
            styles: styles,
            palette: palette,
            assets: assets,
            width: flexRow ? width * fragment.flexWidth : width,
            visualTop: visualTop,
            visualBottom: visualBottom,
            onLinkTap: onLinkTap,
            onImageLongPress: onImageLongPress,
            onTableLongPress: onTableLongPress,
            highlights: highlightsForBlock(fragment.blockIndex),
            pageHeight: pageHeight,
            suppressBackgroundIds: suppressBackgroundIds,
          );
          final transform = block.transform;
          if (transform != null && !transform.isIdentity) {
            final em = styles.settings.fontSize;
            fragmentView = Transform.translate(
              offset: Offset(
                transform.translateXEm * em,
                transform.translateYEm * em,
              ),
              child: Transform.rotate(
                angle: transform.rotateDeg * 3.141592653589793 / 180,
                child: fragmentView,
              ),
            );
          }
          flowChildren.add(
            Positioned(
              left: flexRow ? width * fragment.flexLeft : 0,
              top: flowY + fragment.flexTopOffset,
              width: flexRow ? width * fragment.flexWidth : width,
              child: fragmentView,
            ),
          );
          flowY += fragment.height;
          final trailing = fragment.trailingGap;
          if (trailing > 0) {
            flowChildren.add(
              Positioned(
                left: 0,
                top: flowY,
                width: width,
                child: gap(trailing, next != null && _sameBox(block, next)),
              ),
            );
          }
          flowY += trailing;
        }
        final flow = Stack(
          clipBehavior: Clip.none,
          children: [
            SizedBox(width: width, height: flowHeight),
            ...children,
            ...flowChildren,
          ],
        );
        // 1.0.28 one fragment-run, one box, one rect: merged box
        // borders are painted ONCE as a whole rect over the run
        // (fragments + internal gaps), never per fragment and
        // never patched through gaps — per-fragment stroking is
        // what broke the side borders into dashed segments.
        final boxRunPainters = <Widget>[];
        {
          // First/last flow fragment indices, for page-edge
          // frame closure (1.0.31).
          var firstFlow = -1;
          var lastFlow = -1;
          for (var i = 0; i < fragments.length; i++) {
            if (fragments[i].isOverlay) continue;
            if (firstFlow < 0) firstFlow = i;
            lastFlow = i;
          }
          var y = page.chapterTitleHeight;
          var runStart = -1;
          var runLast = -1;
          var runTop = 0.0;
          var runBottom = 0.0;
          void flushRun(int endExclusive) {
            if (runStart < 0) return;
            final first = fragments[runStart];
            // runLast, not endExclusive-1 (1.0.30): overlay
            // fragments between run members are skipped without
            // flushing, so the fragment before the flush point
            // may be a zero-height overlay whose boxBottom
            // would wrongly close (or open) the frame.
            final last = fragments[runLast];
            final block = blocks[first.blockIndex];
            // Every run incl. single-fragment (cross-page lone
            // fragment, image/divider box) paints here once.
            if (styles.hasVisibleBorder(block)) {
              final geo = styles.boxGeometry(block);
              final borderEdges = _boxBorderEdges(styles, block);
              // frameRect (DS 1.0.29): the SAME boxGeometry that
              // pagination used. Text fragment height already
              // contains geo.padding top/bottom when boxTop/
              // boxBottom; image/divider fragments do not, so
              // their frame expands by the vertical inset.
              // Continuation edges (cross-page) expand into the
              // adjacent gap for glyph safety, and the whole
              // rect expands by stroke/2 so the stroke never
              // paints over glyphs.
              final topStroke = borderEdges[0]?.width ?? 0;
              final rightStroke = borderEdges[1]?.width ?? 0;
              final bottomStroke = borderEdges[2]?.width ?? 0;
              final leftStroke = borderEdges[3]?.width ?? 0;
              var frameTop = runTop - topStroke / 2;
              var frameBottom = runBottom + bottomStroke / 2;
              // Page-edge closure (1.0.31): a box continuing
              // past the page tail (or from the previous page)
              // still closes its frame on THIS page — side
              // lines must not end open at the page edge
              // (device screenshot: bottom border missing).
              // Closure edges are square; only the box's true
              // outer edges keep the corner radius. Scroll
              // splice disables this (seamless join).
              final closeTop = closeBoxAtPageEdges && runStart == firstFlow;
              final closeBottom = closeBoxAtPageEdges && runLast == lastFlow;
              final paintTop = first.boxTop || closeTop;
              final paintBottom = last.boxBottom || closeBottom;
              var topExtension = 0.0;
              var bottomExtension = 0.0;
              if (!first.boxTop) {
                topExtension = math.min(
                  first.leadingGap,
                  geo.padding.top * 0.5,
                );
                frameTop -= topExtension;
              }
              if (!last.boxBottom) {
                bottomExtension = math.min(
                  last.trailingGap,
                  geo.padding.bottom * 0.5,
                );
                if (closeBottom) {
                  // Extend the closing edge into the page slack
                  // (up to the box's bottom padding) so it does
                  // not sit on the last line's descenders.
                  final slack = math.max(0.0, pageHeight - flowHeight);
                  bottomExtension = math.max(
                    bottomExtension,
                    math.min(slack, geo.padding.bottom),
                  );
                }
                frameBottom += bottomExtension;
              }
              // Background strip behind a page-edge extension,
              // so the closed frame segment reads as box
              // interior, not bare page.
              final lastBlock = blocks[last.blockIndex];
              if (bottomExtension > 0.5 && closeBottom) {
                boxRunPainters.add(
                  Positioned(
                    left: geo.marginLeft,
                    top: runBottom,
                    width: math.max(
                      0.0,
                      width - geo.marginLeft - geo.marginRight,
                    ),
                    height: bottomExtension,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: styles.boxBackgroundColor(lastBlock),
                      ),
                    ),
                  ),
                );
              }
              // Margin-0定版 (1.0.32): clamp the frame rect
              // inside the content box so the stroke is never
              // half-clipped at a screen edge — with side
              // margins 0 the frame's outer edge sits exactly
              // on the screen edge, fully painted.
              final frameLeft = math.max(0.0, geo.marginLeft - leftStroke / 2);
              final frameRight = math.min(
                width,
                width - geo.marginRight + rightStroke / 2,
              );
              final clampedTop = math.max(0.0, frameTop);
              final clampedBottom = math.min(pageHeight, frameBottom);
              if (frameRight > frameLeft && clampedBottom > clampedTop) {
                boxRunPainters.add(
                  Positioned(
                    left: frameLeft,
                    top: clampedTop,
                    width: frameRight - frameLeft,
                    height: clampedBottom - clampedTop,
                    child: CustomPaint(
                      foregroundPainter: _BoxBorderPainter(
                        edges: borderEdges,
                        radius: geo.radius,
                        visualTop: paintTop,
                        visualBottom: paintBottom,
                        roundTop: first.boxTop,
                        roundBottom: last.boxBottom,
                      ),
                    ),
                  ),
                );
              }
            }
            runStart = -1;
            runLast = -1;
          }

          var crossedTitleOverlay = false;
          for (var i = 0; i < fragments.length; i++) {
            final fragment = fragments[i];
            // Overlay fragments never cut a box run (1.0.30):
            // pagination judged the surrounding fragments one
            // continuing box (boxTop/boxBottom false), so
            // flushing here painted side borders with an open
            // gap and no horizontal edge on either side — the
            // device screenshot's broken frame. Overlay height
            // and gaps are zero, so y is unaffected by skipping.
            if (fragment.isOverlay) {
              if (fragment.blockIndex >= 0 &&
                  fragment.blockIndex < blocks.length) {
                final ob = blocks[fragment.blockIndex];
                if ((ob.posTopEm ?? 0) < 0 || (ob.posTop ?? 1) <= 0) {
                  crossedTitleOverlay = true;
                }
              }
              continue;
            }
            if (fragment.blockIndex < 0 ||
                fragment.blockIndex >= blocks.length) {
              flushRun(i);
              continue;
            }
            final block = blocks[fragment.blockIndex];
            final top = y + fragment.leadingGap;
            final bottom = top + fragment.height;
            final inBox = styles.hasVisibleBorder(block);
            if (!inBox) {
              flushRun(i);
            } else if (runStart >= 0 &&
                _sameBox(blocks[fragments[runStart].blockIndex], block) &&
                // New source box (1.0.33): boxTop after a title
                // overlay flushes the run so each frame paints
                // its own top/bottom border — old books without
                // boxGroupId included. A background band inside
                // one frame (boxTop, no title overlay) still
                // continues the run.
                !(fragment.boxTop && crossedTitleOverlay)) {
              runBottom = bottom;
              runLast = i;
            } else {
              flushRun(i);
              runStart = i;
              runLast = i;
              runTop = top;
              runBottom = bottom;
            }
            crossedTitleOverlay = false;
            y = bottom + fragment.trailingGap;
          }
          flushRun(fragments.length);
        }
        final flowWithBoxes = boxRunPainters.isEmpty
            ? flow
            // Box borders are allowed to close at the page edge: on a
            // continued box the bottom stroke sits below the last text
            // flow extent (up to the page bottom). The default
            // Clip.hardEdge clipped exactly that closing stroke, so
            // some pages showed a bottom border and others did not.
            : Stack(
                clipBehavior: Clip.none,
                children: [flow, ...boxRunPainters],
              );
        if (overlays.isEmpty) return flowWithBoxes;
        // Overlay layer (1.0.21): absolute/fixed blocks positioned by
        // their pos* page fractions, clamped on-page. Decorative
        // watermark glyphs paint BEHIND the flow (1.0.22: they are
        // title-page plates, not annotations over the title);
        // ordinary overlays stay above it.
        bool isWatermark(PageFragment f) =>
            f.blockIndex >= 0 &&
            f.blockIndex < blocks.length &&
            isDecorativeWatermarkBlock(blocks[f.blockIndex]);
        final orderedOverlays = [
          ...overlays.where(isWatermark),
          ...overlays.where((f) => !isWatermark(f)),
        ];
        final watermarkCount = overlays.where(isWatermark).length;
        // DOM flow Y of each overlay (1.0.31): absolute pills
        // anchor to their containing box top (their DOM spot),
        // not the page top. posTop fraction is of nominal
        // 800px (parser), so top:-13px => -13dp from box top.
        // When the box itself starts right after the pill
        // (next flow fragment carries boxTop), the frame top
        // sits below that fragment's leading gap — anchor
        // there (1.0.32), or the pill floats a full paragraph
        // gap above the border it should straddle.
        final overlayFlowY = <PageFragment, double>{};
        {
          var fy = page.chapterTitleHeight;
          for (var i = 0; i < fragments.length; i++) {
            final f = fragments[i];
            if (f.isOverlay) {
              var anchor = fy;
              for (var j = i + 1; j < fragments.length; j++) {
                final next = fragments[j];
                if (next.isOverlay) continue;
                if (next.boxTop) anchor = fy + next.leadingGap;
                break;
              }
              overlayFlowY[f] = anchor;
            } else {
              fy += f.leadingGap + f.height + f.trailingGap;
            }
          }
        }
        Widget overlayWidget(PageFragment fragment) {
          final w = width * fragment.visualWidthFraction;
          final h = math.min(fragment.visualHeight, pageHeight);
          final left =
              (fragment.posLeft != null
                      ? fragment.posLeft! * width
                      : fragment.posRight != null
                      ? width - fragment.posRight! * width - w
                      : (width - w) / 2)
                  .clamp(0.0, math.max(0.0, width - w))
                  .toDouble();
          final anchorY = overlayFlowY[fragment] ?? 0.0;
          // px offsets convert like padding (1.0.33): stored em
          // x reader font size, so top:-13px sits -15.4dp from
          // the frame top at fontSize 19 (was a flat -13dp).
          // Old books: a negative fraction is px-encoded
          // (px/800), converted the same way; percentages keep
          // page-fraction semantics.
          final em = styles.settings.fontSize;
          final top =
              (fragment.posTopEm != null
                      ? anchorY + fragment.posTopEm! * em
                      : fragment.posTop != null
                      ? (fragment.posTop! < 0
                            ? anchorY + fragment.posTop! * 800 / 16 * em
                            : fragment.posTop! <= 0.05
                            ? anchorY + fragment.posTop! * 800
                            : fragment.posTop! * pageHeight)
                      : fragment.posBottomEm != null
                      ? pageHeight - fragment.posBottomEm! * em - h
                      : fragment.posBottom != null
                      ? pageHeight - fragment.posBottom! * pageHeight - h
                      : anchorY)
                  .clamp(0.0, math.max(0.0, pageHeight - h))
                  .toDouble();
          return Positioned(
            left: left,
            top: top,
            width: w,
            height: h,
            child: _FragmentView(
              key: ValueKey('overlay-${fragment.blockIndex}-${fragment.start}'),
              block: blocks[fragment.blockIndex],
              fragment: fragment,
              styles: styles,
              palette: palette,
              assets: assets,
              width: w,
              visualTop: true,
              visualBottom: true,
              onLinkTap: onLinkTap,
              onImageLongPress: onImageLongPress,
              onTableLongPress: onTableLongPress,
              highlights: highlightsForBlock(fragment.blockIndex),
              pageHeight: pageHeight,
              suppressBackgroundIds: suppressBackgroundIds,
            ),
          );
        }

        return SizedBox(
          width: width,
          height: pageHeight,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              for (final fragment in orderedOverlays.take(watermarkCount))
                overlayWidget(fragment),
              Positioned(left: 0, top: 0, width: width, child: flowWithBoxes),
              for (final fragment in orderedOverlays.skip(watermarkCount))
                overlayWidget(fragment),
            ],
          ),
        );
      },
    );
  }
}

/// Paints one page fragment at exactly [PageFragment.height], using the
/// same styles/geometry the paginator measured with.
class _FragmentView extends StatelessWidget {
  const _FragmentView({
    super.key,
    required this.block,
    required this.fragment,
    required this.styles,
    required this.palette,
    required this.assets,
    required this.width,
    required this.visualTop,
    required this.visualBottom,
    required this.onLinkTap,
    this.onImageLongPress,
    this.onTableLongPress,
    this.highlights = const [],
    this.pageHeight = 0,
    this.suppressBackgroundIds = const {},
    this.bleedImage = false,
  });

  final ContentBlock block;
  final PageFragment fragment;
  final ReaderStyles styles;
  final ReadingPalette palette;
  final Map<int, Uint8List> assets;
  final double width;
  final bool visualTop;
  final bool visualBottom;
  final LinkTapCallback onLinkTap;
  final void Function(ContentBlock block, Offset globalPosition)?
  onImageLongPress;
  final void Function(ContentBlock block, Offset globalPosition)?
  onTableLongPress;
  final List<HighlightSpan> highlights;

  /// Page content height, for `position:relative` vertical offsets
  /// (pos* fractions are of the page, not the fragment). 0 = unknown,
  /// vertical relative shift degrades to none.
  final double pageHeight;

  /// Asset ids already painted as foreground image / page plate in
  /// this chapter (1.0.22): a block-box background referencing one
  /// must not paint the same artwork again (stored chapters from
  /// before the importer reconciliation).
  final Set<int> suppressBackgroundIds;
  final bool bleedImage;

  bool get _suppressBoxArtwork =>
      block.backgroundAssetId != null &&
      (suppressBackgroundIds.contains(block.backgroundAssetId) ||
          // Continuation of a merged box: non-repeat artwork paints
          // once at the box top, not behind every paragraph.
          (!visualTop && !fragment.boxTop && block.backgroundRepeat != true));

  /// `position:relative` (1.0.21): in-flow fragment translated by
  /// its pos* page fractions, clamped to half a page so the block
  /// can never be shifted entirely out of reach.
  Widget _relativeWrap(Widget child) {
    if (block.positionMode != 'relative') return child;
    final dx =
        ((block.posLeft ?? 0) - (block.posRight ?? 0)).clamp(-0.5, 0.5) * width;
    final dy = (block.posTopEm != null || block.posBottomEm != null)
        ? ((block.posTopEm ?? 0) - (block.posBottomEm ?? 0)) *
              styles.settings.fontSize
        : ((block.posTop ?? 0) - (block.posBottom ?? 0)).clamp(-0.5, 0.5) *
              pageHeight;
    if (dx == 0 && dy == 0) return child;
    return Transform.translate(offset: Offset(dx, dy), child: child);
  }

  /// Floated text (chat bubble): paint the same text/box pipeline at its
  /// natural width while reserving zero height in the flow. Following
  /// floatWrap fragments already carry the side indent from pagination.
  Widget _buildFloatText() {
    final floatWidth = (fragment.visualWidthFraction * width).clamp(1.0, width);
    final painted = fragment.copyWith(
      height: fragment.visualHeight,
      boxTop: true,
      boxBottom: true,
      layout: FragmentLayout.normal,
    );
    return SizedBox(
      height: 0,
      child: OverflowBox(
        alignment: fragment.floatSide == 'right'
            ? Alignment.topRight
            : Alignment.topLeft,
        minWidth: 0,
        maxWidth: width,
        minHeight: 0,
        maxHeight: fragment.visualHeight,
        child: SizedBox(
          width: floatWidth,
          height: fragment.visualHeight,
          child: _FragmentView(
            block: block,
            fragment: painted,
            styles: styles,
            palette: palette,
            assets: assets,
            width: floatWidth,
            visualTop: true,
            visualBottom: true,
            onLinkTap: onLinkTap,
            onImageLongPress: onImageLongPress,
            onTableLongPress: onTableLongPress,
            highlights: highlights,
            pageHeight: pageHeight,
            suppressBackgroundIds: suppressBackgroundIds,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (fragment.layout == FragmentLayout.floatText) return _buildFloatText();
    if (fragment.layout == FragmentLayout.spacer) {
      return SizedBox(height: fragment.height);
    }
    if (fragment.isOverlay && !fragment.isImage) {
      return _buildOverlayText(context);
    }
    if (fragment.isImage) return _relativeWrap(_buildImage(context));
    if (block.type == BlockType.divider) {
      return _relativeWrap(
        SizedBox(
          height: fragment.height,
          child: Center(
            child: Container(
              width: width * (block.colorArgb == null ? 0.34 : 0.58),
              height: block.colorArgb == null ? 1 : 1.6,
              decoration: BoxDecoration(
                color: styles.dividerColor(block),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
        ),
      );
    }
    final padTop = fragment.boxTop ? styles.boxPaddingTop(block) : 0.0;
    final padBottom = fragment.boxBottom ? styles.boxPaddingBottom(block) : 0.0;
    final innerHeight = math.max(0.0, fragment.height - padTop - padBottom);
    Widget inner;
    if (fragment.layout == FragmentLayout.vertical) {
      inner = _buildVertical(innerHeight);
    } else if (fragment.layout == FragmentLayout.columns) {
      inner = _buildColumns(innerHeight);
    } else if (block.isTable) {
      inner = _TableView(
        block: block,
        fragment: fragment,
        styles: styles,
        palette: palette,
        width: styles.contentWidthFor(block, width),
        height: innerHeight,
        onLinkTap: onLinkTap,
        onTableLongPress: onTableLongPress,
        highlights: highlights,
      );
    } else {
      inner = _RichText(
        block: block,
        start: fragment.start,
        end: fragment.end,
        styles: styles,
        assets: assets,
        onLinkTap: onLinkTap,
        highlights: highlights,
      );
      if (block.isListItem) {
        final metrics = styles.listMetrics(block);
        inner = Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: metrics.indent + metrics.marker,
              child: Padding(
                padding: EdgeInsets.only(right: metrics.marker * 0.28),
                child: Text(
                  block.listMarker ?? '',
                  style: styles.listMarkerStyle(block),
                  textAlign: TextAlign.end,
                  textScaler: TextScaler.noScaling,
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.clip,
                ),
              ),
            ),
            Expanded(child: inner),
          ],
        );
      } else if (block.type == BlockType.quote) {
        final inset = styles.quoteInset(block);
        inner = IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                width: 3,
                decoration: BoxDecoration(
                  color:
                      styles.borderColor(block) ??
                      palette.secondary.withValues(alpha: 0.45),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              SizedBox(width: math.max(0.0, inset - 3)),
              Expanded(child: inner),
            ],
          ),
        );
      }
    }
    if (fragment.layout == FragmentLayout.floatWrap &&
        (fragment.indentLeft > 0 || fragment.indentRight > 0)) {
      // Text beside the float: pad exactly the reserve pagination
      // subtracted when measuring this fragment narrow.
      inner = Padding(
        padding: EdgeInsets.only(
          left: fragment.indentLeft,
          right: fragment.indentRight,
        ),
        child: inner,
      );
    }
    return _relativeWrap(
      _BoxWrap(
        block: block,
        styles: styles,
        palette: palette,
        assets: assets,
        height: fragment.height,
        padTop: padTop,
        padBottom: padBottom,
        visualTop: visualTop,
        visualBottom: visualBottom,
        suppressBackgroundArtwork: _suppressBoxArtwork,
        child: inner,
      ),
    );
  }

  /// Vertical writing (1.0.21): columns right-to-left (first column
  /// rightmost), glyphs top-to-bottom, split with the exact capacity
  /// pagination reserved. Inline span styling degrades to the block
  /// style; the full text stays available to semantics.
  Widget _buildVertical(double innerHeight) {
    final ranges = styles.verticalColumnRanges(
      block,
      fragment.start,
      fragment.end,
      fragment.charsPerColumn,
    );
    final columnWidth = styles.verticalColumnWidthFor(block);
    final style = styles.styleFor(block);
    Widget column((int, int) range) {
      final raw = block.text.substring(
        range.$1.clamp(0, block.text.length),
        range.$2.clamp(0, block.text.length),
      );
      final converted = convertChineseText(
        raw.replaceAll(RegExp(r'[\r\n]'), ''),
        styles.settings.chineseConversion,
      );
      return SizedBox(
        width: columnWidth,
        child: Text(
          converted.runes.map(String.fromCharCode).join('\n'),
          style: style,
          textAlign: TextAlign.center,
          textScaler: TextScaler.noScaling,
          softWrap: false,
          overflow: TextOverflow.clip,
        ),
      );
    }

    return Semantics(
      label: block.text.substring(
        fragment.start.clamp(0, block.text.length),
        fragment.end.clamp(0, block.text.length),
      ),
      child: ExcludeSemantics(
        child: SizedBox(
          height: innerHeight,
          child: ClipRect(
            child: Padding(
              padding: EdgeInsets.only(left: styles.quoteInset(block)),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [for (final range in ranges.reversed) column(range)],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Multi-column text (1.0.21): balanced columns with a gutter,
  /// left column first, split by the shared columnRanges measure.
  Widget _buildColumns(double innerHeight) {
    final count = math.max(2, fragment.columnCount);
    final ranges = styles.columnRanges(
      block,
      fragment.start,
      fragment.end,
      width,
      count,
    );
    final columnWidth = styles.columnWidthFor(block, width, count);
    final gap = styles.columnGapFor(block);
    return SizedBox(
      height: innerHeight,
      child: ClipRect(
        child: Padding(
          padding: EdgeInsets.only(left: styles.quoteInset(block)),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (var i = 0; i < ranges.length; i++) ...[
                if (i > 0) SizedBox(width: gap),
                SizedBox(
                  width: columnWidth,
                  child: _RichText(
                    block: block,
                    start: ranges[i].$1,
                    end: ranges[i].$2,
                    styles: styles,
                    assets: assets,
                    onLinkTap: onLinkTap,
                    highlights: highlights,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// Overlay text/table (1.0.21): painted at the visual size
  /// pagination measured, positioned by _PageContent's overlay layer.
  Widget _buildOverlayText(BuildContext context) {
    final height = pageHeight > 0
        ? math.min(fragment.visualHeight, pageHeight)
        : fragment.visualHeight;
    final Widget inner;
    if (block.isTable) {
      inner = _TableView(
        block: block,
        fragment: fragment,
        styles: styles,
        palette: palette,
        width: styles.contentWidthFor(block, width),
        height: height,
        onLinkTap: onLinkTap,
        onTableLongPress: onTableLongPress,
        highlights: highlights,
      );
    } else {
      // No ClipRect (1.0.31): line-height:100% pills overflow
      // their line box; clipping cut glyph tops (blue title).
      inner = _RichText(
        block: block,
        start: fragment.start,
        end: fragment.end,
        styles: styles,
        assets: assets,
        onLinkTap: onLinkTap,
        highlights: highlights,
      );
    }
    final geo = styles.hasBox(block) ? styles.boxGeometry(block) : null;
    return _BoxWrap(
      block: block,
      styles: styles,
      palette: palette,
      assets: assets,
      height: height,
      padTop: geo?.padding.top ?? 0,
      padBottom: geo?.padding.bottom ?? 0,
      visualTop: true,
      visualBottom: true,
      suppressBackgroundArtwork: _suppressBoxArtwork,
      paintBorder: true,
      child: inner,
    );
  }

  /// Illustrations (1.0.25): single tap is the reader's
  /// nine-grid gesture (no tap recognizer here, so page-turn /
  /// menu taps work on plates too); long-press opens the
  /// 查看大图 / 保存图片 menu. The 400ms deadline sits between
  /// the simulation corner grab (320ms, wins in corner zones)
  /// and text selection (500ms, loses on illustrations).
  /// Swipes still belong to the PageView: a drag past slop
  /// rejects the long-press before its deadline.
  Widget _imageLongPressTarget(BuildContext context, Widget child) {
    final onImageLongPress = this.onImageLongPress;
    final hasImage =
        block.svgText != null ||
        (block.assetId != null && assets[block.assetId] != null);
    if (onImageLongPress == null || !hasImage) return child;
    return Semantics(
      container: true,
      label: '图片，长按查看大图或保存',
      child: RawGestureDetector(
        behavior: HitTestBehavior.opaque,
        excludeFromSemantics: true,
        gestures: {
          LongPressGestureRecognizer:
              GestureRecognizerFactoryWithHandlers<LongPressGestureRecognizer>(
                () => LongPressGestureRecognizer(
                  duration: const Duration(milliseconds: 400),
                ),
                (recognizer) {
                  recognizer.onLongPressStart = (details) =>
                      onImageLongPress(block, details.globalPosition);
                },
              ),
        },
        child: child,
      ),
    );
  }

  Widget _buildImage(BuildContext context) {
    final caption = block.imageCaption?.trim();
    // Special image layouts (1.0.21): float (zero flow height,
    // painted overflowing beside the wrapping text), fixed page
    // (contain, whole page) and overlay (absolute/fixed). `width`
    // is the page content width, except overlay where _PageContent
    // already sized it to the visual width.
    final isFloat = fragment.layout == FragmentLayout.floatImage;
    final isFixed = fragment.layout == FragmentLayout.fixedPage;
    final imageWidth = isFloat
        ? width * fragment.visualWidthFraction
        : isFixed || fragment.isOverlay
        ? width
        : styles.imageWidthFor(block, width);
    final captionHeight = styles.captionHeightFor(
      block,
      isFloat ? imageWidth : width,
    );
    // Sliced image+caption (1.0.5): paint the full column translated
    // by the slice offset inside this fragment's clip window.
    final contentHeight = fragment.isSlice
        ? fragment.sliceContentHeight
        : isFloat
        ? fragment.visualHeight
        : fragment.isOverlay
        ? (pageHeight > 0
              ? math.min(fragment.visualHeight, pageHeight)
              : fragment.visualHeight)
        : fragment.height;
    // Boxed image vertical insets live inside fragment height
    // (pagination reserved them); paint pads around the column.
    final imageGeo = styles.hasBox(block) && !isFloat && !isFixed
        ? styles.boxGeometry(block)
        : null;
    final imageHeight = math.max(
      0.0,
      contentHeight - captionHeight - (imageGeo?.padding.vertical ?? 0),
    );
    Widget content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Align(
          alignment: switch (isFloat ? fragment.floatSide : block.floatSide) {
            'left' => Alignment.centerLeft,
            'right' => Alignment.centerRight,
            _ => Alignment.center,
          },
          child: SizedBox(
            height: imageHeight,
            width: imageWidth,
            // Isolate the image layer so page-turn compositing never
            // repaints the decoded bitmap (pure-image page smoothness).
            // Isolated full-page illustrations cover the viewport; every
            // other image keeps _BlockImage's default contain fit.
            child: RepaintBoundary(
              child: _imageLongPressTarget(
                context,
                _BlockImage(
                  block: block,
                  assets: assets,
                  palette: palette,
                  displayWidth: imageWidth,
                  displayHeight: imageHeight,
                  fit: bleedImage ? BoxFit.cover : BoxFit.contain,
                ),
              ),
            ),
          ),
        ),
        if (caption != null && caption.isNotEmpty)
          Padding(
            padding: EdgeInsets.only(top: styles.settings.fontSize * 0.38),
            child: Text(
              caption,
              style: styles.captionStyle,
              textAlign: TextAlign.center,
              textScaler: TextScaler.noScaling,
            ),
          ),
      ],
    );
    if (imageGeo != null) {
      content = Padding(
        padding: EdgeInsets.only(
          top: imageGeo.padding.top,
          bottom: imageGeo.padding.bottom,
        ),
        child: content,
      );
    }
    final background = styles.boxBackgroundColor(block);
    final imageShadows = styles.boxShadowsFor(block);
    if (background != null || imageShadows != null) {
      content = DecoratedBox(
        decoration: BoxDecoration(
          color: background,
          borderRadius: BorderRadius.circular(styles.boxGeometry(block).radius),
          boxShadow: imageShadows,
        ),
        child: content,
      );
    }
    if (fragment.isSlice) {
      content = ClipRect(
        child: Transform.translate(
          offset: Offset(0, -fragment.sliceOffset),
          child: SizedBox(height: contentHeight, child: content),
        ),
      );
    }
    if (isFloat) {
      // Zero flow height: the image overflows downward from its
      // slot while the following floatWrap fragments pad past it.
      return SizedBox(
        height: 0,
        child: OverflowBox(
          alignment: fragment.floatSide == 'right'
              ? Alignment.topRight
              : Alignment.topLeft,
          minWidth: 0,
          maxWidth: width,
          minHeight: 0,
          maxHeight: contentHeight,
          child: SizedBox(
            width: imageWidth,
            height: contentHeight,
            child: content,
          ),
        ),
      );
    }
    return SizedBox(
      height: fragment.isOverlay ? contentHeight : fragment.height,
      child: content,
    );
  }
}

/// Raster or SVG image for a block, with a muted surface placeholder so
/// decoding never flashes white (especially on the night palette).
class _BlockImage extends StatelessWidget {
  const _BlockImage({
    required this.block,
    required this.assets,
    required this.palette,
    this.displayWidth,
    this.displayHeight,
    this.fit = BoxFit.contain,
  });

  final ContentBlock block;
  final Map<int, Uint8List> assets;
  final ReadingPalette palette;

  /// Layout width the image will occupy; decode is capped to this
  /// width in physical pixels (see imageDecodeWidth).
  final double? displayWidth;
  final double? displayHeight;
  final BoxFit fit;

  Widget _placeholder() => ColoredBox(
    color: palette.surface.withValues(alpha: 0.55),
    child: Center(
      child: Icon(
        Icons.image_outlined,
        size: 22,
        color: palette.secondary.withValues(alpha: 0.55),
      ),
    ),
  );

  Widget _fallback(String message) => Center(
    child: Text(
      block.text.trim().isNotEmpty ? block.text.trim() : message,
      style: MoliType.sans(fontSize: 12, color: palette.secondary),
      textAlign: TextAlign.center,
    ),
  );

  @override
  Widget build(BuildContext context) {
    final svgText = block.svgText;
    if (svgText != null) {
      return ReaderCachedSvgPicture(
        svgText: svgText,
        fit: fit,
        placeholder: _placeholder(),
        error: _fallback('[ SVG 暂不支持 ]'),
      );
    }
    final bytes = block.assetId == null ? null : assets[block.assetId];
    if (bytes == null) {
      // 扩展正文远程图（batch106）：正常已下载落资产，下载失败/
      // 旧缓存只有 imageUrl 时网络兜底渲染，不再显示纯文本链接。
      final url = block.imageUrl;
      if (url != null && url.isNotEmpty) {
        return Image.network(
          url,
          // 网络兜底图限解码宽，防原图位图占内存（batch182）。
          cacheWidth:
              ((displayWidth ?? MediaQuery.sizeOf(context).width) *
                      MediaQuery.devicePixelRatioOf(context))
                  .round()
                  .clamp(320, 1920),
          fit: fit,
          alignment: Alignment.center,
          filterQuality: FilterQuality.medium,
          gaplessPlayback: true,
          frameBuilder: (context, child, frame, wasSynchronouslyLoaded) =>
              frame == null && !wasSynchronouslyLoaded ? _placeholder() : child,
          loadingBuilder: (context, child, progress) =>
              progress == null ? child : _placeholder(),
          errorBuilder: (_, _, _) => _fallback('[ 图片未能载入 ]'),
        );
      }
      return _fallback('[ 图片未能载入 ]');
    }
    if (block.isSvg || looksLikeSvgBytes(bytes)) {
      return ReaderCachedSvgPicture(
        bytes: bytes,
        fit: fit,
        placeholder: _placeholder(),
        error: _fallback('[ SVG 暂不支持 ]'),
      );
    }
    return Image(
      image: decodedPageImageProvider(
        bytes,
        displayWidth ?? MediaQuery.sizeOf(context).width,
        displayHeight,
        MediaQuery.devicePixelRatioOf(context),
      ),
      fit: fit,
      alignment: Alignment.center,
      filterQuality: FilterQuality.medium,
      gaplessPlayback: true,
      frameBuilder: (context, child, frame, wasSynchronouslyLoaded) =>
          frame == null && !wasSynchronouslyLoaded ? _placeholder() : child,
      errorBuilder: (_, _, _) => _fallback('[ 图片格式暂不支持 ]'),
    );
  }
}

/// Rich text for `block.text[start..end]`; owns the link recognizers of
/// the span tree it paints.
class _RichText extends StatefulWidget {
  const _RichText({
    required this.block,
    required this.start,
    required this.end,
    required this.styles,
    required this.assets,
    required this.onLinkTap,
    this.highlights = const [],
  });

  final ContentBlock block;
  final int start;
  final int end;
  final ReaderStyles styles;
  final Map<int, Uint8List> assets;
  final LinkTapCallback onLinkTap;
  final List<HighlightSpan> highlights;

  @override
  State<_RichText> createState() => _RichTextState();
}

class _RichTextState extends State<_RichText> {
  BuiltSpan? _built;

  BuiltSpan _build() => widget.styles.buildSpan(
    widget.block,
    widget.start,
    widget.end,
    onLinkTap: widget.onLinkTap,
    highlights: widget.highlights,
    inlineImageBuilder: _inlineImage,
  );

  Widget _inlineImage(InlineImageData data, TextStyle style, Size size) {
    return _BlockImage(
      block: ContentBlock.image(
        data.assetId,
        text: data.alt ?? '',
        imageMimeType: data.imageMimeType,
        svgText: data.svgText,
        aspectRatio: data.aspectRatio,
      ),
      assets: widget.assets,
      palette: widget.styles.palette,
      displayWidth: size.width,
      displayHeight: size.height,
    );
  }

  bool _sameHighlights(List<HighlightSpan> a, List<HighlightSpan> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  @override
  void initState() {
    super.initState();
    _built = _build();
  }

  @override
  void didUpdateWidget(covariant _RichText oldWidget) {
    super.didUpdateWidget(oldWidget);
    // ReaderStyles is recreated on every parent build; rebuilding the
    // span tree (and its link recognizers) for every fragment on every
    // frame was pure waste during page turns. Only rebuild when the
    // content, typography, palette or highlights actually changed.
    final unchanged =
        identical(oldWidget.block, widget.block) &&
        oldWidget.start == widget.start &&
        oldWidget.end == widget.end &&
        oldWidget.styles.settings == widget.styles.settings &&
        oldWidget.styles.palette.id == widget.styles.palette.id &&
        // Colour values too: palettes sharing an id (custom
        // backgrounds, accent swaps) can still paint differently.
        oldWidget.styles.palette.text == widget.styles.palette.text &&
        oldWidget.styles.palette.background ==
            widget.styles.palette.background &&
        oldWidget.styles.palette.surface == widget.styles.palette.surface &&
        oldWidget.styles.palette.secondary == widget.styles.palette.secondary &&
        _sameHighlights(oldWidget.highlights, widget.highlights);
    if (unchanged) return;
    _built?.disposeRecognizers();
    _built = _build();
  }

  @override
  void dispose() {
    _built?.disposeRecognizers();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final block = widget.block;
    return Text.rich(
      _built!.span,
      style: widget.styles.styleFor(block),
      textAlign: widget.styles.alignFor(block),
      textDirection: widget.styles.directionFor(block),
      textScaler: TextScaler.noScaling,
      // Absolute pills are max-content (1.0.34): never wrap a
      // shrink-to-fit label into a second line pressing the
      // body text; pagination measured its intrinsic width.
      softWrap: !ReaderStyles.isOverlayPositionBlock(block),
      overflow: TextOverflow.clip,
    );
  }
}

/// Table grid painted from the paginator's [TableLayout]: header rows
/// repeat on continuation pages, col/row spans position cells on the
/// measured grid, wide tables already carry their font shrink.
/// The layout comes from the shared cache and the built cell widgets
/// are cached in state, so a rebuild does not re-measure/rebuild the
/// whole table (1.0.5). Sliced rows translate under the repeated
/// header; saved highlights spanning the table paint inside cells.
class _TableView extends StatefulWidget {
  const _TableView({
    required this.block,
    required this.fragment,
    required this.styles,
    required this.palette,
    required this.width,
    required this.height,
    required this.onLinkTap,
    this.onTableLongPress,
    this.highlights = const [],
    this.layoutOverride,
  });

  final ContentBlock block;
  final PageFragment fragment;
  final ReaderStyles styles;
  final ReadingPalette palette;
  final double width;
  final double height;
  final LinkTapCallback onLinkTap;

  /// Long-press menu entry (1.0.35); null in the fullscreen
  /// viewer / footnote sheet, where it must not recurse.
  final void Function(ContentBlock block, Offset globalPosition)?
  onTableLongPress;
  final List<HighlightSpan> highlights;

  /// Exact geometry to paint (fullscreen natural size, where
  /// [width] is the layout width, not the content width the
  /// base solve expects). Null = resolve from the fragment:
  /// whole-table fragments replay their solved shrink.
  final TableLayout? layoutOverride;

  TableLayout resolveLayout() {
    if (layoutOverride != null) return layoutOverride!;
    if (!fragment.entireTable) return styles.tableLayout(block, width);
    // 2026-12-24: a whole-page table can be re-flowed on a wider
    // virtual canvas, then uniformly scaled by the painter to fit the
    // page. Replay that exact raw solve here (width is the page width,
    // not the canvas width).
    if (fragment.tableCanvasWidth > 0) {
      return styles
          .tableLayoutWhole(
            block,
            fragment.tableCanvasWidth,
            fragment.tableFontShrink,
          )
          .copyWith(fitScale: fragment.tableFitScale);
    }
    return styles.tableLayoutWhole(block, width, fragment.tableFontShrink);
  }

  @override
  State<_TableView> createState() => _TableViewState();
}

class _TableViewState extends State<_TableView> {
  final List<BuiltSpan> _builtCells = [];
  String? _childrenKey;
  List<Widget>? _cachedChildren;

  void _disposeBuilt() {
    for (final built in _builtCells) {
      built.disposeRecognizers();
    }
    _builtCells.clear();
  }

  @override
  void dispose() {
    _disposeBuilt();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final block = widget.block;
    final styles = widget.styles;
    final fragment = widget.fragment;
    final key = [
      identityHashCode(block),
      fragment.tableRowStart,
      fragment.tableRowEnd,
      fragment.sliceOffset,
      fragment.entireTable,
      fragment.tableFontShrink,
      fragment.tableFitScale,
      fragment.tableCanvasWidth,
      widget.layoutOverride?.fontShrink,
      widget.layoutOverride?.layoutWidth,
      widget.layoutOverride?.fitScale,
      widget.width.toStringAsFixed(2),
      widget.height.toStringAsFixed(2),
      styles.settings.hashCode,
      styles.palette.id,
      // Lerped colours during the night-switch animation (1.0.9).
      argbOfColor(styles.palette.text),
      argbOfColor(styles.palette.background),
      identityHashCode(styles.fontFamilies),
      widget.highlights
          .map((h) => '${h.start}-${h.end}-${h.colorArgb}-${h.kind}')
          .join(','),
    ].join('|');
    if (_childrenKey == key && _cachedChildren != null) {
      return _longPressWrap(
        _scrollWrap(widget.resolveLayout(), _cachedChildren!),
      );
    }
    _disposeBuilt();
    final layout = widget.resolveLayout();
    final columnsOf = tableCellColumns(block);
    final cellOffsets = tableCellTextOffsets(block);
    final borderColor = styles.borderColor(block) ?? widget.palette.divider;
    final children = <Widget>[];

    List<HighlightSpan> cellHighlights(int rowIndex, int cellIndex) {
      if (widget.highlights.isEmpty) return const [];
      final cell = block.tableRows[rowIndex].cells[cellIndex];
      final cellStart = cellOffsets[rowIndex][cellIndex];
      final cellEnd = cellStart + cell.text.length;
      return [
        for (final h in widget.highlights)
          if (h.end > cellStart && h.start < cellEnd)
            HighlightSpan(
              start: (h.start - cellStart).clamp(0, cell.text.length),
              end: (h.end - cellStart).clamp(0, cell.text.length),
              colorArgb: h.colorArgb,
              kind: h.kind,
            ),
      ];
    }

    // Whether the repeated header actually paints on this
    // fragment (dropped for sliced rows it would swallow).
    final headerPainted =
        fragment.tableRowStart > 0 &&
        (!fragment.isSlice ||
            fragment.sliceContentHeight >
                layout.headerHeight +
                    layout.rowHeights[fragment.tableRowStart] -
                    0.5);
    final headerY = headerPainted ? layout.headerHeight : 0.0;
    // Slice cut at the fragment bottom (1.0.33): no horizontal
    // border on the cut edge — a full line there read as a
    // frame edge pressing through the glyphs.
    final cutBottom =
        fragment.isSlice &&
        fragment.sliceOffset + widget.height <
            fragment.sliceContentHeight - 0.5;
    final cutTop = fragment.isSlice && fragment.sliceOffset > 0.5;

    void addCell(int rowIndex, int i, double y) {
      final cell = block.tableRows[rowIndex].cells[i];
      final column = columnsOf[rowIndex][i];
      final cellWidth = layout.columnsWidth(column, cell.colSpan);
      final cellHeight = layout.rowsHeight(rowIndex, cell.rowSpan);
      final built = styles.buildCellSpan(
        block,
        cell,
        layout.fontShrink,
        onLinkTap: widget.onLinkTap,
        highlights: cellHighlights(rowIndex, i),
      );
      _builtCells.add(built);
      final align = styles.cellAlign(cell);
      final pad = styles.cellPaddingFor(cell, layout.fontShrink);
      // A span crossing this fragment's edge anchors its text
      // at the cell top (1.0.33): middle alignment in the full
      // span height parked short cells pages away from where
      // the reader was (blank columns), and re-centring per
      // page would repeat the same middle lines. Top anchor +
      // clip = text flows continuously across pages, border
      // visible on every page the span touches.
      final crossesFragment =
          rowIndex < fragment.tableRowStart ||
          rowIndex + cell.rowSpan > fragment.tableRowEnd ||
          (fragment.isSlice && rowIndex == fragment.tableRowStart);
      final vertical = crossesFragment ? 'top' : cell.verticalAlign;
      // Border sides (1.0.33): border-collapse paints each
      // shared edge once (right/bottom per cell, left/top only
      // on the outer edge); slice cuts paint no horizontal
      // edge. Non-collapse keeps per-cell borders minus cuts.
      final collapse = block.tableBorderCollapse;
      final side = BorderSide(color: borderColor, width: 0.6);
      final showTop =
          y >= -0.5 &&
          !(cutTop && rowIndex == fragment.tableRowStart) &&
          (!collapse || rowIndex == 0 || (!headerPainted && y <= 0.5));
      final showBottom =
          y + cellHeight <= widget.height + 0.5 &&
          !(cutBottom && rowIndex == fragment.tableRowStart);
      final showLeft = !collapse || column == 0;
      children.add(
        Positioned(
          left: layout.columnX(column),
          top: y,
          width: cellWidth,
          height: cellHeight,
          child: Container(
            decoration: BoxDecoration(
              color: Color(styles.cellBackgroundArgb(block, cell)),
              border: Border(
                top: showTop ? side : BorderSide.none,
                bottom: showBottom ? side : BorderSide.none,
                left: showLeft ? side : BorderSide.none,
                right: side,
              ),
            ),
            padding: EdgeInsets.symmetric(horizontal: pad.h, vertical: pad.v),
            alignment: switch ((vertical, align)) {
              ('top', TextAlign.center) => Alignment.topCenter,
              ('top', TextAlign.end) => Alignment.topRight,
              ('top', _) => Alignment.topLeft,
              ('bottom', TextAlign.center) => Alignment.bottomCenter,
              ('bottom', TextAlign.end) => Alignment.bottomRight,
              ('bottom', _) => Alignment.bottomLeft,
              // null/'middle': HTML table default (1.0.33).
              (_, TextAlign.center) => Alignment.center,
              (_, TextAlign.end) => Alignment.centerRight,
              _ => Alignment.centerLeft,
            },
            child: Text.rich(
              built.span,
              style: styles.cellStyle(block, cell, layout.fontShrink),
              textAlign: align,
              textDirection: styles.directionFor(block),
              textScaler: TextScaler.noScaling,
              softWrap: true,
              overflow: TextOverflow.clip,
            ),
          ),
        ),
      );
    }

    void addRow(int rowIndex, double y) {
      final row = block.tableRows[rowIndex];
      for (var i = 0; i < row.cells.length; i++) {
        addCell(rowIndex, i, y);
      }
    }

    var y = 0.0;
    if (headerPainted) {
      for (var r = 0; r < layout.headerRowCount; r++) {
        addRow(r, y);
        y += layout.rowHeights[r];
      }
    }
    // Rowspan cells that started before this fragment redraw
    // here (1.0.33): border + text continuation on every page
    // the span touches, instead of vanishing after page one.
    for (var r = 0; r < fragment.tableRowStart; r++) {
      if (headerPainted && r < layout.headerRowCount) continue;
      final row = block.tableRows[r];
      for (var i = 0; i < row.cells.length; i++) {
        final cell = row.cells[i];
        if (r + cell.rowSpan <= fragment.tableRowStart) continue;
        var offsetY = headerY;
        for (var k = r; k < fragment.tableRowStart; k++) {
          offsetY -= layout.rowHeights[k];
        }
        addCell(r, i, offsetY);
      }
    }
    for (
      var r = fragment.tableRowStart;
      r < fragment.tableRowEnd && r < block.tableRows.length;
      r++
    ) {
      // Sliced row: translate up by the slice offset under the header.
      addRow(r, y - (r == fragment.tableRowStart ? fragment.sliceOffset : 0));
      y += layout.rowHeights[r];
    }
    _childrenKey = key;
    _cachedChildren = children;
    return _longPressWrap(_scrollWrap(layout, children));
  }

  /// Table long-press (1.0.35), same arena contract as images:
  /// 400ms wins over page-level text selection (500ms), a drag
  /// past slop rejects it (page turn / horizontal scroll win),
  /// taps pass through untouched (nine-grid + cell links).
  Widget _longPressWrap(Widget child) {
    final onTableLongPress = widget.onTableLongPress;
    if (onTableLongPress == null) return child;
    return Semantics(
      container: true,
      label: '表格，长按查看大图',
      child: RawGestureDetector(
        behavior: HitTestBehavior.opaque,
        excludeFromSemantics: true,
        gestures: {
          LongPressGestureRecognizer:
              GestureRecognizerFactoryWithHandlers<LongPressGestureRecognizer>(
                () => LongPressGestureRecognizer(
                  duration: const Duration(milliseconds: 400),
                ),
                (recognizer) {
                  recognizer.onLongPressStart = (details) =>
                      onTableLongPress(widget.block, details.globalPosition);
                },
              ),
        },
        child: child,
      ),
    );
  }

  /// Wide tables scroll horizontally (1.0.34) instead of
  /// shrinking below readability: the measured layout may be
  /// wider than the content box, proportions and merged cells
  /// intact. Narrow tables paint exactly as before.
  ///
  /// Whole-page fit tables (2026-12-24) are the one exception: their
  /// raw layout was solved wider, and [TableLayout.fitScale] is the
  /// uniform scale that makes it fit. Scale both axes together (never
  /// stretch a row or clip a column); the scaled canvas is the hit-test
  /// target too, so long-press and links keep the same coordinates.
  Widget _scrollWrap(TableLayout layout, List<Widget> children) {
    if (layout.fitScale < 1.0 - 1e-6) {
      return SizedBox(
        height: widget.height,
        width: widget.width,
        child: FittedBox(
          fit: BoxFit.contain,
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: layout.layoutWidth,
            height: layout.totalHeight,
            child: ClipRect(child: Stack(children: children)),
          ),
        ),
      );
    }
    final table = SizedBox(
      height: widget.height,
      width: math.max(widget.width, layout.layoutWidth),
      child: ClipRect(child: Stack(children: children)),
    );
    if (layout.layoutWidth <= widget.width + 0.5) return table;
    return SizedBox(
      height: widget.height,
      width: widget.width,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: table,
      ),
    );
  }
}

/// Colour-box wrapper: adapted background, outer-edge radius/border only
/// (merged runs stay seamless), optional background image under a
/// readability scrim, dashed/dotted/double borders via a painter.
Alignment _backgroundAlignment(String? position) {
  if (position == null) return Alignment.center;
  final p = position.toLowerCase();
  final x = p.contains('left')
      ? -1.0
      : p.contains('right')
      ? 1.0
      : 0.0;
  final y = p.contains('top')
      ? -1.0
      : p.contains('bottom')
      ? 1.0
      : 0.0;
  return Alignment(x, y);
}

/// Wrap a box with independent CSS left/right margins. Positive
/// margins shrink the box; negative margins let it bleed past the
/// content column, exactly as the paginator measured it. Padding
/// cannot take negative values, hence the overflow-based path.
Widget _withHorizontalMargins(Widget child, double left, double right) {
  if (left >= 0 && right >= 0) {
    return Padding(
      padding: EdgeInsets.only(left: left, right: right),
      child: child,
    );
  }
  return LayoutBuilder(
    builder: (context, constraints) {
      final available = constraints.maxWidth;
      if (!available.isFinite) return child;
      final width = math.max(0.0, available - left - right);
      return OverflowBox(
        alignment: Alignment.topCenter,
        minWidth: width,
        maxWidth: width,
        child: Transform.translate(
          offset: Offset((left - right) / 2, 0),
          child: child,
        ),
      );
    },
  );
}

class _BoxWrap extends StatelessWidget {
  const _BoxWrap({
    required this.block,
    required this.styles,
    required this.palette,
    required this.assets,
    required this.height,
    required this.padTop,
    required this.padBottom,
    required this.visualTop,
    required this.visualBottom,
    required this.child,
    this.suppressBackgroundArtwork = false,
    this.paintBorder = false,
  });

  final ContentBlock block;
  final ReaderStyles styles;
  final ReadingPalette palette;
  final Map<int, Uint8List> assets;
  final double? height;
  final double padTop;
  final double padBottom;
  final bool visualTop;
  final bool visualBottom;
  final Widget child;

  /// Same artwork already painted elsewhere on the page (1.0.22).
  final bool suppressBackgroundArtwork;

  /// Overlay/footnote single boxes only; flow boxes are stroked
  /// once by the run overlay in _PageContent.
  final bool paintBorder;

  @override
  Widget build(BuildContext context) {
    final geo = styles.boxGeometry(block);
    final padding = EdgeInsets.fromLTRB(
      geo.padding.left,
      padTop,
      geo.padding.right,
      padBottom,
    );
    if (!styles.hasBox(block)) {
      // No box to paint, but horizontal CSS margins still inset
      // (or, when negative, widen) the text. Pagination already
      // subtracted the signed margins from the content width.
      return SizedBox(
        height: height,
        child: _withHorizontalMargins(
          Padding(
            padding: EdgeInsets.only(top: padTop, bottom: padBottom),
            child: child,
          ),
          geo.marginLeft,
          geo.marginRight,
        ),
      );
    }
    final radius = geo.radius;
    final borderRadius = BorderRadius.only(
      topLeft: visualTop ? Radius.circular(radius) : Radius.zero,
      topRight: visualTop ? Radius.circular(radius) : Radius.zero,
      bottomLeft: visualBottom ? Radius.circular(radius) : Radius.zero,
      bottomRight: visualBottom ? Radius.circular(radius) : Radius.zero,
    );
    final borderEdges = _boxBorderEdges(styles, block);
    // 夜间变体背景图（batch111）：暗色调色板优先 _dark 图。
    final backgroundAssetId =
        palette.isDark && block.darkBackgroundAssetId != null
        ? block.darkBackgroundAssetId
        : block.backgroundAssetId;
    final backgroundBytes =
        backgroundAssetId == null || suppressBackgroundArtwork
        ? null
        : assets[backgroundAssetId];
    // 下载落资产失败时按 URL 网络兜底（batch113 标题竖线图）。
    final backgroundUrl = suppressBackgroundArtwork
        ? null
        : (palette.isDark
              ? (block.darkBackgroundImageUrl ?? block.backgroundImageUrl)
              : block.backgroundImageUrl);
    Widget content = Padding(padding: padding, child: child);
    if (backgroundBytes != null ||
        (backgroundUrl != null && backgroundUrl.isNotEmpty)) {
      content = Stack(
        fit: StackFit.expand,
        children: [
          // Only the artwork layer is clipped to the radius;
          // text is never inside a ClipRRect (1.0.28 裁字治本).
          Positioned.fill(
            child: ClipRRect(
              borderRadius: borderRadius,
              child: backgroundBytes == null
                  ? Image.network(
                      backgroundUrl!,
                      cacheWidth:
                          (MediaQuery.sizeOf(context).width *
                                  MediaQuery.devicePixelRatioOf(context))
                              .round()
                              .clamp(320, 1920),
                      fit: block.backgroundSize == 'cover'
                          ? BoxFit.cover
                          : BoxFit.contain,
                      repeat: block.backgroundRepeat == true
                          ? ImageRepeat.repeat
                          : ImageRepeat.noRepeat,
                      alignment: _backgroundAlignment(block.backgroundPosition),
                      gaplessPlayback: true,
                      errorBuilder: (_, _, _) =>
                          ColoredBox(color: palette.surface),
                    )
                  : looksLikeSvgBytes(backgroundBytes)
                  ? ReaderCachedSvgPicture(
                      bytes: backgroundBytes,
                      // 1.0.22: undeclared size contains whole;
                      // only an explicit cover crops.
                      fit: block.backgroundSize == 'cover'
                          ? BoxFit.cover
                          : BoxFit.contain,
                      placeholder: ColoredBox(color: palette.surface),
                      error: ColoredBox(color: palette.surface),
                    )
                  : Image(
                      // Double-bounded decode (1.0.9), like page images:
                      // a colour-box plate must not decode unbounded.
                      image: decodedPageImageProvider(
                        backgroundBytes,
                        MediaQuery.sizeOf(context).width,
                        height ?? MediaQuery.sizeOf(context).height,
                        MediaQuery.devicePixelRatioOf(context),
                      ),
                      // 1.0.22: undeclared size contains whole;
                      // only an explicit cover crops.
                      fit: block.backgroundSize == 'cover'
                          ? BoxFit.cover
                          : BoxFit.contain,
                      repeat: block.backgroundRepeat == true
                          ? ImageRepeat.repeat
                          : ImageRepeat.noRepeat,
                      alignment: _backgroundAlignment(block.backgroundPosition),
                      gaplessPlayback: true,
                      errorBuilder: (_, _, _) =>
                          ColoredBox(color: palette.surface),
                    ),
            ),
          ),
          // Scrim keeps text readable over artwork. 1.1.0: the
          // strength is identical in day and night (it used to be
          // 0.62 / 0.68), so the artwork does not change contrast
          // when the palette switches — only the tint of the
          // veil follows the page, as text does.
          // Designed heading artwork (batch111 titleBg 竖线) is
          // decoration beside the glyphs, not a plate under body
          // text: the readability scrim would wash it out.
          if (block.type != BlockType.heading)
            Positioned.fill(
              child: ColoredBox(
                color: palette.background.withValues(alpha: 0.62),
              ),
            ),
          content,
        ],
      );
    }
    Widget box = DecoratedBox(
      decoration: BoxDecoration(
        color: styles.boxBackgroundColor(block),
        borderRadius: borderRadius,
        // Shadows belong to a complete box; a page-spanning run is split
        // into fragments, so only paint when both outer edges are here.
        boxShadow: visualTop && visualBottom
            ? styles.boxShadowsFor(block)
            : null,
      ),
      child: content,
    );
    // One fragment, one box, one whole-rect stroke. Merged runs
    // (visualTop/visualBottom not both true) are stroked once by
    // the run overlay in _PageContent — never per fragment.
    if (paintBorder && styles.hasVisibleBorder(block)) {
      box = CustomPaint(
        foregroundPainter: _BoxBorderPainter(
          edges: borderEdges,
          radius: radius,
          visualTop: true,
          visualBottom: true,
        ),
        child: box,
      );
    }
    // Horizontal margins sit OUTSIDE the border. They can be
    // negative (e.g. grouped headings with hanging indents).
    box = _withHorizontalMargins(box, geo.marginLeft, geo.marginRight);
    return SizedBox(height: height, child: box);
  }
}

/// The paragraph gap between two fragments of one merged box
/// (1.0.26): paints the box background and continues the left/right
/// border lines through the gap, so the merged box reads as one
/// continuous frame instead of a stack of bordered segments. The
/// gap height itself is pagination's leading/trailing gap — this
/// widget only paints, it does not change layout.
class _BoxGap extends StatelessWidget {
  const _BoxGap({
    required this.block,
    required this.styles,
    required this.height,
  });

  final ContentBlock block;
  final ReaderStyles styles;
  final double height;

  @override
  Widget build(BuildContext context) {
    // Background only (1.0.28): the run's border is one whole
    // rect painted by _PageContent; gap-level side-border
    // patching （虚线补） is deleted.
    Widget box = DecoratedBox(
      decoration: BoxDecoration(color: styles.boxBackgroundColor(block)),
      child: SizedBox(height: height, width: double.infinity),
    );
    return _withHorizontalMargins(
      box,
      styles.marginLeft(block),
      styles.marginRight(block),
    );
  }
}

class _BoxBorderEdge {
  const _BoxBorderEdge({
    required this.color,
    required this.width,
    required this.style,
  });

  final Color color;
  final double width;
  final String style;
}

/// Resolve all four CSS border sides independently. Index order is
/// top, right, bottom, left; a null side means that side is absent.
List<_BoxBorderEdge?> _boxBorderEdges(ReaderStyles styles, ContentBlock block) {
  final result = <_BoxBorderEdge?>[];
  for (var i = 0; i < 4; i++) {
    final color = styles.borderColorForSide(block, i);
    final width = styles.borderWidthForSide(block, i);
    if (color == null || width <= 0) {
      result.add(null);
      continue;
    }
    result.add(
      _BoxBorderEdge(
        color: color,
        width: width,
        style:
            styles.borderSideAt(block, i)?.style ??
            block.borderStyle ??
            'solid',
      ),
    );
  }
  return result;
}

bool _sameBorderEdge(_BoxBorderEdge? a, _BoxBorderEdge? b) {
  if (identical(a, b)) return true;
  if (a == null || b == null) return false;
  return a.color == b.color && a.width == b.width && a.style == b.style;
}

class _BoxBorderPainter extends CustomPainter {
  const _BoxBorderPainter({
    required this.edges,
    required this.radius,
    required this.visualTop,
    required this.visualBottom,
    this.roundTop = true,
    this.roundBottom = true,
  });

  /// Top, right, bottom, left. Each edge carries its own CSS colour,
  /// width and style (the reference book uses a bottom-only h2 rule
  /// and a left-only pull-quote rule).
  final List<_BoxBorderEdge?> edges;
  final double radius;
  final bool visualTop;
  final bool visualBottom;

  /// Corner radius applies only to the box's true outer
  /// edges; a page-edge closure edge (1.0.31) is square.
  final bool roundTop;
  final bool roundBottom;

  void _strokeEdge(Canvas canvas, Path path, Paint paint, String style) {
    // Only dashed/dotted break the stroke (1.0.30): solid (and
    // double/groove/ridge/inset/outset, approximated solid)
    // used to fall into the 6/4 dash branch, so every ordinary
    // solid frame painted as a dashed one.
    if (style != 'dashed' && style != 'dotted') {
      canvas.drawPath(path, paint);
      return;
    }
    final dash = style == 'dotted' ? 0.1 : 6.0;
    final gap = 4.0;
    for (final metric in path.computeMetrics()) {
      var distance = 0.0;
      while (distance < metric.length) {
        final end = math.min(distance + dash, metric.length);
        canvas.drawPath(metric.extractPath(distance, end), paint);
        distance = end + gap;
      }
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;
    final first = edges.isEmpty ? null : edges[0];
    final uniform =
        first != null &&
        edges.length == 4 &&
        edges.every((edge) => _sameBorderEdge(edge, first));
    if (uniform) {
      // One whole-rect path, stroked once (1.0.28): dash phase is
      // continuous around the perimeter; corners are rounded only
      // on the run's outer edges (page-break runs stay open).
      final paint = Paint()
        ..color = first.color
        ..style = PaintingStyle.stroke
        ..strokeWidth = first.width
        ..strokeCap = first.style == 'dotted'
            ? StrokeCap.round
            : StrokeCap.butt;
      final width = first.width;
      final inset = width / 2;
      final rect = Rect.fromLTWH(
        inset,
        inset,
        size.width - width,
        size.height - width,
      );
      if (rect.width <= 0 || rect.height <= 0) return;
      Path wholePath(Rect r, double rad) {
        final topR = visualTop && roundTop ? rad : 0.0;
        final bottomR = visualBottom && roundBottom ? rad : 0.0;
        if (visualTop && visualBottom) {
          return Path()
            ..moveTo(r.left + topR, r.top)
            ..lineTo(r.right - topR, r.top)
            ..arcToPoint(
              Offset(r.right, r.top + topR),
              radius: Radius.circular(topR),
            )
            ..lineTo(r.right, r.bottom - bottomR)
            ..arcToPoint(
              Offset(r.right - bottomR, r.bottom),
              radius: Radius.circular(bottomR),
            )
            ..lineTo(r.left + bottomR, r.bottom)
            ..arcToPoint(
              Offset(r.left, r.bottom - bottomR),
              radius: Radius.circular(bottomR),
            )
            ..lineTo(r.left, r.top + topR)
            ..arcToPoint(
              Offset(r.left + topR, r.top),
              radius: Radius.circular(topR),
            )
            ..close();
        }
        // Cross-page run: open at the page edge — sides plus only
        // the horizontal edge that exists on this page.
        final path = Path()
          ..moveTo(r.left, r.bottom)
          ..lineTo(r.left, r.top + topR);
        if (visualTop) {
          path
            ..arcToPoint(
              Offset(r.left + topR, r.top),
              radius: Radius.circular(topR),
            )
            ..lineTo(r.right - topR, r.top)
            ..arcToPoint(
              Offset(r.right, r.top + topR),
              radius: Radius.circular(topR),
            );
        } else {
          path.moveTo(r.right, r.top);
        }
        path.lineTo(r.right, r.bottom - bottomR);
        if (visualBottom) {
          path
            ..arcToPoint(
              Offset(r.right - bottomR, r.bottom),
              radius: Radius.circular(bottomR),
            )
            ..lineTo(r.left + bottomR, r.bottom)
            ..arcToPoint(
              Offset(r.left, r.bottom - bottomR),
              radius: Radius.circular(bottomR),
            );
        }
        return path;
      }

      _strokeEdge(canvas, wholePath(rect, radius), paint, first.style);
      if (first.style == 'double') {
        _strokeEdge(
          canvas,
          wholePath(rect.deflate(3), math.max(0, radius - 3)),
          paint,
          first.style,
        );
      }
      return;
    }

    // Mixed borders: draw only the sides the CSS actually declares.
    // Top/bottom are suppressed when a merged box continues across
    // a page boundary; side strokes continue through the break.
    final topActive = edges.isNotEmpty && edges[0] != null && visualTop;
    final rightActive = edges.length > 1 && edges[1] != null;
    final bottomActive = edges.length > 2 && edges[2] != null && visualBottom;
    final leftActive = edges.length > 3 && edges[3] != null;
    final topInset = edges.isNotEmpty ? (edges[0]?.width ?? 0) / 2 : 0.0;
    final rightInset = edges.length > 1 ? (edges[1]?.width ?? 0) / 2 : 0.0;
    final bottomInset = edges.length > 2 ? (edges[2]?.width ?? 0) / 2 : 0.0;
    final leftInset = edges.length > 3 ? (edges[3]?.width ?? 0) / 2 : 0.0;
    final rect = Rect.fromLTRB(
      leftInset,
      topInset,
      size.width - rightInset,
      size.height - bottomInset,
    );
    if (rect.width <= 0 || rect.height <= 0) return;
    Path topPath(Rect r, double rad) {
      final rr = topActive ? rad : 0.0;
      final p = Path()
        ..moveTo(r.left + rr, r.top)
        ..lineTo(r.right - rr, r.top);
      if (rr > 0) {
        p.arcToPoint(Offset(r.right, r.top + rr), radius: Radius.circular(rr));
      }
      return p;
    }

    Path bottomPath(Rect r, double rad) {
      final rr = bottomActive ? rad : 0.0;
      final p = Path()..moveTo(r.left, r.bottom - rr);
      if (rr > 0) {
        p.arcToPoint(
          Offset(r.left + rr, r.bottom),
          radius: Radius.circular(rr),
        );
      }
      p.lineTo(r.right - rr, r.bottom);
      if (rr > 0) {
        p.arcToPoint(
          Offset(r.right, r.bottom - rr),
          radius: Radius.circular(rr),
        );
      }
      return p;
    }

    Path leftPath(Rect r, double rad) {
      final rr = topActive ? rad : 0.0;
      final br = bottomActive ? rad : 0.0;
      return Path()
        ..moveTo(r.left, r.bottom - br)
        ..lineTo(r.left, r.top + rr);
    }

    Path rightPath(Rect r, double rad) {
      final rr = topActive ? rad : 0.0;
      final br = bottomActive ? rad : 0.0;
      return Path()
        ..moveTo(r.right, r.bottom - br)
        ..lineTo(r.right, r.top + rr);
    }

    void strokeSide(
      _BoxBorderEdge? edge,
      Path Function(Rect rect, double rad) buildPath,
    ) {
      if (edge == null) return;
      final paint = Paint()
        ..color = edge.color
        ..style = PaintingStyle.stroke
        ..strokeWidth = edge.width
        ..strokeCap = edge.style == 'dotted' ? StrokeCap.round : StrokeCap.butt;
      _strokeEdge(canvas, buildPath(rect, radius), paint, edge.style);
      if (edge.style == 'double') {
        _strokeEdge(
          canvas,
          buildPath(rect.deflate(3), math.max(0, radius - 3)),
          paint,
          edge.style,
        );
      }
    }

    if (topActive) strokeSide(edges[0], topPath);
    if (rightActive) strokeSide(edges[1], rightPath);
    if (bottomActive) strokeSide(edges[2], bottomPath);
    if (leftActive) strokeSide(edges[3], leftPath);
  }

  @override
  bool shouldRepaint(covariant _BoxBorderPainter oldDelegate) {
    if (oldDelegate.radius != radius ||
        oldDelegate.visualTop != visualTop ||
        oldDelegate.visualBottom != visualBottom ||
        oldDelegate.roundTop != roundTop ||
        oldDelegate.roundBottom != roundBottom ||
        oldDelegate.edges.length != edges.length) {
      return true;
    }
    for (var i = 0; i < edges.length; i++) {
      if (!_sameBorderEdge(oldDelegate.edges[i], edges[i])) return true;
    }
    return false;
  }
}

/// One footnote block in the bottom sheet (auto height, rich text).
class _FootnoteBlockView extends StatelessWidget {
  const _FootnoteBlockView({
    required this.block,
    required this.styles,
    required this.palette,
    required this.assets,
    required this.onLinkTap,
  });

  final ContentBlock block;
  final ReaderStyles styles;
  final ReadingPalette palette;
  final Map<int, Uint8List> assets;
  final LinkTapCallback onLinkTap;

  @override
  Widget build(BuildContext context) {
    if (block.type == BlockType.image) {
      return SizedBox(
        height: 180,
        child: _BlockImage(block: block, assets: assets, palette: palette),
      );
    }
    if (block.isTable) {
      return LayoutBuilder(
        builder: (context, constraints) {
          final width = styles.contentWidthFor(block, constraints.maxWidth);
          final layout = styles.tableLayout(block, width);
          return _TableView(
            block: block,
            fragment: PageFragment(
              blockIndex: 0,
              type: block.type,
              start: 0,
              end: block.text.length,
              leadingGap: 0,
              trailingGap: 0,
              height: layout.totalHeight,
              tableRowStart: 0,
              tableRowEnd: block.tableRows.length,
            ),
            styles: styles,
            palette: palette,
            width: width,
            height: layout.totalHeight,
            onLinkTap: onLinkTap,
          );
        },
      );
    }
    Widget inner = _RichText(
      block: block,
      start: 0,
      end: block.text.length,
      styles: styles,
      assets: assets,
      onLinkTap: onLinkTap,
    );
    if (block.isListItem) {
      final metrics = styles.listMetrics(block);
      inner = Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: metrics.indent + metrics.marker,
            child: Padding(
              padding: EdgeInsets.only(right: metrics.marker * 0.28),
              child: Text(
                block.listMarker ?? '',
                style: styles.listMarkerStyle(block),
                textAlign: TextAlign.end,
                textScaler: TextScaler.noScaling,
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.clip,
              ),
            ),
          ),
          Expanded(child: inner),
        ],
      );
    }
    final padTop = styles.boxPaddingTop(block);
    final padBottom = styles.boxPaddingBottom(block);
    return _BoxWrap(
      block: block,
      styles: styles,
      palette: palette,
      assets: assets,
      height: null,
      padTop: padTop,
      padBottom: padBottom,
      visualTop: true,
      visualBottom: true,
      paintBorder: true,
      child: inner,
    );
  }
}

/// Selection colour-block overlay: one rounded rect per selected
/// line segment. Geometry-drawn (not span backgrounds) so it always
/// appears in selection state.
class _SelectionOverlayPainter extends CustomPainter {
  const _SelectionOverlayPainter({required this.boxes, required this.color});

  final List<Rect> boxes;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = color;
    for (final box in boxes) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(box.inflate(1), const Radius.circular(3)),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _SelectionOverlayPainter old) =>
      old.color != color || !listEquals(old.boxes, boxes);
}

/// One selection drag handle: a caret line with a droplet knob below
/// (茉莉蓝, solid floating style), 48dp hit area. The grab offset
/// (finger position relative to the caret) is captured on pan start
/// and subtracted throughout, so the endpoint does not jump to
/// wherever inside the 48dp target the finger landed (1.0.5).
class _SelectionHandle extends StatefulWidget {
  const _SelectionHandle({
    super.key,
    required this.color,
    required this.isStart,
    required this.lineHeight,
    required this.lineTop,
    required this.caret,
    required this.onDragStart,
    required this.onDrag,
    required this.onDragEnd,
  });

  /// Semantic accent from the effective palette (1.0.11); the
  /// handle and the selection overlay share it, so day/night and
  /// custom-background selection chrome cannot drift apart.
  final Color color;
  final bool isStart;
  final double lineHeight;

  /// Y of the text line's top inside this handle's box; the
  /// caret line paints from here for exactly [lineHeight].
  final double lineTop;

  /// Caret position in reader (global) coordinates.
  final Offset caret;
  final ValueChanged<Offset> onDragStart;
  final ValueChanged<Offset> onDrag;
  final VoidCallback onDragEnd;

  @override
  State<_SelectionHandle> createState() => _SelectionHandleState();
}

class _SelectionHandleState extends State<_SelectionHandle> {
  Offset _grabOffset = Offset.zero;
  int? _pointerId;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: widget.isStart ? '选区起点手柄' : '选区终点手柄',
      // Raw pointer events, not a pan recognizer (batch171): a
      // pan only starts after the finger crosses the touch slop,
      // and the grab offset was captured at that late position,
      // so the endpoint trailed the finger by the whole slop
      // distance for the entire drag （不跟手）. A Listener
      // reports down/move immediately, so the caret tracks the
      // finger 1:1 from the first pixel. Selection already
      // blocks page-turn gestures, so no arena contest is lost.
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: (event) {
          if (_pointerId != null) return;
          _pointerId = event.pointer;
          _grabOffset = event.position - widget.caret;
          widget.onDragStart(_grabOffset);
          // Show the magnifier on touch, endpoint unmoved.
          widget.onDrag(widget.caret);
        },
        onPointerMove: (event) {
          if (event.pointer != _pointerId) return;
          widget.onDrag(event.position - _grabOffset);
        },
        onPointerUp: (event) {
          if (event.pointer != _pointerId) return;
          _pointerId = null;
          widget.onDragEnd();
        },
        onPointerCancel: (event) {
          if (event.pointer != _pointerId) return;
          _pointerId = null;
          widget.onDragEnd();
        },
        child: CustomPaint(
          painter: _SelectionHandlePainter(
            isStart: widget.isStart,
            lineHeight: widget.lineHeight,
            lineTop: widget.lineTop,
            color: widget.color,
          ),
        ),
      ),
    );
  }
}

class _SelectionHandlePainter extends CustomPainter {
  const _SelectionHandlePainter({
    required this.isStart,
    required this.lineHeight,
    required this.lineTop,
    required this.color,
  });

  final bool isStart;
  final double lineHeight;
  final double lineTop;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = color;
    final cx = size.width / 2;
    // Caret line: exactly the text line's height, aligned with
    // the glyphs (previously a fixed 20dp stub).
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTRB(cx - 1.1, lineTop, cx + 1.1, lineTop + lineHeight),
        const Radius.circular(2),
      ),
      paint,
    );
    // Droplet knob below the line, offset outward like system handles.
    final knobCenter = Offset(
      cx + (isStart ? -5 : 5),
      lineTop + lineHeight + 13,
    );
    canvas.drawCircle(knobCenter, 10, paint);
    canvas.drawCircle(
      knobCenter,
      10,
      Paint()
        ..color = Colors.white.withValues(alpha: 0.9)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6,
    );
    canvas.drawCircle(knobCenter, 3.2, Paint()..color = Colors.white);
  }

  @override
  bool shouldRepaint(covariant _SelectionHandlePainter old) =>
      old.isStart != isStart ||
      old.lineHeight != lineHeight ||
      old.lineTop != lineTop ||
      old.color != color;
}

/// Floating selection menu (1.0.4 redesign): primary actions first
/// （复制/笔记/朗读/搜本书/字典， horizontally scrollable), then
/// the five 划线 line colours with
/// Range is adjusted with the drag handles only (1.0.5 removed the
/// 整句/整段 expansion buttons).
class _SelectionToolbar extends StatelessWidget {
  const _SelectionToolbar({
    required this.palette,
    required this.text,
    required this.onCopy,
    required this.onHighlight,
    required this.onNote,
    required this.onReadAloud,
    required this.isReadingAloud,
    required this.onDefine,
    required this.onSearch,
    required this.onClose,
  });

  final ReadingPalette palette;
  final String text;
  final VoidCallback onCopy;
  final ValueChanged<int> onHighlight;
  final VoidCallback onNote;
  final VoidCallback onReadAloud;
  final bool isReadingAloud;
  final VoidCallback onDefine;
  final VoidCallback onSearch;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final light = !palette.isDark;
    Widget action(IconData icon, String label, VoidCallback onTap) {
      return Tooltip(
        message: label,
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(18),
            onTap: onTap,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 52, minHeight: 52),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(icon, size: 20, color: palette.text),
                  const SizedBox(height: 2),
                  Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: MoliType.sans(
                      fontSize: 10.5,
                      color: palette.secondary,
                      height: 1.1,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(26),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: light ? 0.12 : 0.38),
                  blurRadius: 24,
                  spreadRadius: -4,
                  offset: const Offset(0, 8),
                ),
              ],
            ),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: palette.surface,
                borderRadius: BorderRadius.circular(26),
                border: Border.all(
                  color: light
                      ? palette.divider
                      : Colors.white.withValues(alpha: 0.16),
                  width: 0.8,
                ),
              ),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 8, 14, 8),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            text.trim(),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: MoliType.serif(
                              fontSize: 13,
                              height: 1.5,
                              color: palette.text,
                            ),
                          ),
                        ),
                        IconButton(
                          tooltip: '取消选文',
                          onPressed: onClose,
                          icon: Icon(
                            Icons.close_rounded,
                            size: 19,
                            color: palette.secondary,
                          ),
                          constraints: const BoxConstraints(
                            minWidth: 48,
                            minHeight: 48,
                          ),
                        ),
                      ],
                    ),
                    SingleChildScrollView(
                      key: const ValueKey('selection-toolbar-actions'),
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          SizedBox(
                            width: 76,
                            child: action(
                              Icons.content_copy_rounded,
                              '复制',
                              onCopy,
                            ),
                          ),
                          SizedBox(
                            width: 76,
                            child: action(
                              Icons.edit_note_rounded,
                              '笔记',
                              onNote,
                            ),
                          ),
                          SizedBox(
                            width: 76,
                            child: action(
                              isReadingAloud
                                  ? Icons.stop_circle_rounded
                                  : Icons.volume_up_rounded,
                              isReadingAloud ? '停止' : '朗读',
                              onReadAloud,
                            ),
                          ),
                          SizedBox(
                            width: 76,
                            child: action(
                              Icons.search_rounded,
                              '搜本书',
                              onSearch,
                            ),
                          ),
                          SizedBox(
                            width: 76,
                            child: action(
                              Icons.menu_book_rounded,
                              '字典',
                              onDefine,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Flexible(
                          child: Text(
                            '划线',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: MoliType.sans(
                              fontSize: 11,
                              color: palette.secondary,
                            ),
                          ),
                        ),
                        const SizedBox(width: 4),
                        for (final c in highlightColors)
                          Tooltip(
                            message: '划线 · ${c.name}',
                            child: InkWell(
                              customBorder: const CircleBorder(),
                              onTap: () => onHighlight(c.argb),
                              // 48dp touch target (1.0.9; was 38x44
                              // and FittedBox could shrink it more).
                              child: SizedBox(
                                width: 48,
                                height: 48,
                                child: Center(
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Container(
                                        width: 24,
                                        height: 24,
                                        decoration: BoxDecoration(
                                          color: c.color,
                                          shape: BoxShape.circle,
                                          border: Border.all(
                                            color: palette.divider,
                                          ),
                                        ),
                                      ),
                                      Container(
                                        width: 24,
                                        height: 2.6,
                                        margin: const EdgeInsets.only(top: 2),
                                        decoration: BoxDecoration(
                                          color: c.underlineColor,
                                          borderRadius: BorderRadius.circular(
                                            99,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        Tooltip(
                          message: '划线 · 自定义',
                          child: InkWell(
                            customBorder: const CircleBorder(),
                            onTap: () async {
                              final picked = await showMoliColorPicker(
                                context,
                                initialColor: const Color(defaultHighlightArgb),
                                title: '自定义划线颜色',
                              );
                              if (picked != null) {
                                onHighlight(picked.toARGB32());
                              }
                            },
                            child: const SizedBox(
                              width: 48,
                              height: 48,
                              child: Center(
                                child: Icon(Icons.colorize_outlined, size: 24),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 正文刷新指示：与页面加载同一套 MoliPageSpinner
/// （大小/线宽/颜色/动画一致），只多一层悬浮胶囊底。
class ReaderPageRefreshIndicator extends StatelessWidget {
  const ReaderPageRefreshIndicator({super.key, required this.palette});

  final ReadingPalette palette;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: '正在刷新正文',
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: MoliRadius.pillBorder,
          boxShadow: MoliShadow.floating(Theme.of(context).brightness),
        ),
        child: Material(
          color: palette.surface,
          shape: RoundedRectangleBorder(
            borderRadius: MoliRadius.pillBorder,
            side: BorderSide(color: palette.divider, width: 0.8),
          ),
          clipBehavior: Clip.antiAlias,
          child: const SizedBox(
            width: 52,
            height: 52,
            child: Center(
              child: MoliPageSpinner(key: ValueKey('reader-refresh-spinner')),
            ),
          ),
        ),
      ),
    );
  }
}

class _ReaderTopBar extends StatelessWidget {
  const _ReaderTopBar({
    required this.palette,
    required this.book,
    required this.chapterTitle,
    required this.onBack,
    required this.onMore,
  });

  final ReadingPalette palette;
  final Book book;
  final String chapterTitle;
  final VoidCallback onBack;
  final VoidCallback onMore;

  @override
  Widget build(BuildContext context) {
    final light = !palette.isDark;
    final border = light
        ? palette.divider
        : Colors.white.withValues(alpha: 0.16);
    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.3,
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 8, 14, 0),
          child: Row(
            children: [
              MoliFloatingButton(
                icon: Icons.arrow_back_rounded,
                tooltip: '返回书架',
                onPressed: onBack,
                background: palette.surface,
                foreground: palette.text,
                borderColor: border,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: MoliFloatingCapsule(
                  key: const ValueKey('reader-title-capsule'),
                  background: palette.surface,
                  borderColor: border,
                  alignment: Alignment.center,
                  // 书名下章节行在原胶囊内，按胶囊内宽居中
                  // （不按书名宽度），长名各自左右滑。
                  child: LayoutBuilder(
                    builder: (context, constraints) => Column(
                      mainAxisSize: MainAxisSize.min,
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        SingleChildScrollView(
                          key: const ValueKey('reader-title-scroll'),
                          scrollDirection: Axis.horizontal,
                          physics: const BouncingScrollPhysics(),
                          child: ConstrainedBox(
                            constraints: BoxConstraints(
                              minWidth: constraints.maxWidth,
                            ),
                            child: Text(
                              book.title,
                              maxLines: 1,
                              softWrap: false,
                              textAlign: TextAlign.center,
                              style: MoliType.serif(
                                fontSize: 14.5,
                                fontWeight: FontWeight.w700,
                                color: palette.text,
                                height: 1.15,
                                letterSpacing: 0.5,
                              ),
                            ),
                          ),
                        ),
                        if (chapterTitle != book.title)
                          SingleChildScrollView(
                            key: const ValueKey('reader-chapter-scroll'),
                            scrollDirection: Axis.horizontal,
                            physics: const BouncingScrollPhysics(),
                            child: ConstrainedBox(
                              constraints: BoxConstraints(
                                minWidth: constraints.maxWidth,
                              ),
                              child: Text(
                                chapterTitle,
                                maxLines: 1,
                                softWrap: false,
                                textAlign: TextAlign.center,
                                style: MoliType.sans(
                                  fontSize: 10,
                                  color: palette.secondary,
                                  letterSpacing: 0.4,
                                  height: 1.15,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              MoliFloatingButton(
                key: const ValueKey('reader-more'),
                icon: Icons.more_vert_rounded,
                tooltip: '更多功能',
                onPressed: onMore,
                background: palette.surface,
                foreground: palette.text,
                borderColor: border,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Search and read-aloud shortcuts float independently at the right.
class _ReaderQuickActions extends StatelessWidget {
  const _ReaderQuickActions({
    required this.palette,
    required this.onSearch,
    required this.onTts,
  });

  final ReadingPalette palette;
  final VoidCallback onSearch;
  final VoidCallback onTts;

  @override
  Widget build(BuildContext context) {
    final light = !palette.isDark;
    Widget pill({
      required Key key,
      required IconData icon,
      required String label,
      required String tooltip,
      required VoidCallback onTap,
    }) {
      return Tooltip(
        message: tooltip,
        child: Semantics(
          button: true,
          label: label,
          child: Material(
            key: key,
            color: palette.surface,
            shape: StadiumBorder(
              side: BorderSide(
                color: light
                    ? palette.divider
                    : Colors.white.withValues(alpha: 0.16),
                width: 0.8,
              ),
            ),
            elevation: light ? 2 : 0,
            shadowColor: Colors.black.withValues(alpha: 0.24),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onTap,
              splashColor: palette.text.withValues(alpha: 0.08),
              highlightColor: palette.text.withValues(alpha: 0.05),
              child: SizedBox(
                height: 48,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(icon, size: 19, color: palette.text),
                      const SizedBox(width: 5),
                      Text(
                        label,
                        style: MoliType.sans(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: palette.text,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.3,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          pill(
            key: const ValueKey('reader-search'),
            icon: Icons.search_rounded,
            label: '搜索',
            tooltip: '搜索本书',
            onTap: onSearch,
          ),
          const SizedBox(height: 8),
          pill(
            key: const ValueKey('reader-tts'),
            icon: Icons.record_voice_over_rounded,
            label: '朗读',
            tooltip: '朗读本书',
            onTap: onTts,
          ),
        ],
      ),
    );
  }
}

class _ReaderBottomBar extends StatelessWidget {
  const _ReaderBottomBar({
    super.key,
    required this.palette,
    required this.onContents,
    required this.isNight,
    required this.onToggleNight,
    required this.onChangeSource,
    required this.onInterface,
    required this.onSettings,
    required this.controls,
  });

  final ReadingPalette palette;
  final VoidCallback onContents;
  final bool isNight;
  final VoidCallback onToggleNight;
  final VoidCallback onChangeSource;
  final VoidCallback onInterface;
  final VoidCallback onSettings;
  final Widget controls;

  @override
  Widget build(BuildContext context) {
    final light = !palette.isDark;
    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.3,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Align(
            alignment: Alignment.bottomCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  controls,
                  const SizedBox(height: 6),
                  DecoratedBox(
                    decoration: BoxDecoration(
                      color: palette.surface,
                      borderRadius: BorderRadius.circular(28),
                      border: Border.all(
                        color: light
                            ? palette.divider
                            : Colors.white.withValues(alpha: 0.16),
                        width: 0.8,
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(
                            alpha: light ? 0.075 : 0.30,
                          ),
                          blurRadius: 22,
                          spreadRadius: -4,
                          offset: const Offset(0, 6),
                        ),
                      ],
                    ),
                    child: SizedBox(
                      height: 56,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: Row(
                          children: [
                            Expanded(
                              child: _ReaderAction(
                                palette: palette,
                                icon: Icons.format_list_bulleted_rounded,
                                label: '目录',
                                tooltip: '章节目录',
                                onTap: onContents,
                              ),
                            ),
                            // 界面与日夜换位（batch87），换源图标
                            // 夹在两者之间：目录|界面|换源|日夜|设置。
                            Expanded(
                              child: _ReaderAction(
                                palette: palette,
                                icon: Icons.text_fields_rounded,
                                label: '界面',
                                tooltip: '界面与排版',
                                onTap: onInterface,
                              ),
                            ),
                            Expanded(
                              child: _ReaderAction(
                                palette: palette,
                                icon: Icons.swap_horiz_rounded,
                                label: '换源',
                                tooltip: '换源',
                                onTap: onChangeSource,
                              ),
                            ),
                            Expanded(
                              child: SizedBox(
                                key: const ValueKey('reader-day-night'),
                                child: _ReaderAction(
                                  palette: palette,
                                  icon: isNight
                                      ? Icons.light_mode_outlined
                                      : Icons.dark_mode_outlined,
                                  label: isNight ? '日间' : '夜间',
                                  tooltip: isNight ? '切换到日间模式' : '切换到夜间模式',
                                  onTap: onToggleNight,
                                ),
                              ),
                            ),
                            Expanded(
                              child: _ReaderAction(
                                palette: palette,
                                icon: Icons.settings_outlined,
                                label: '设置',
                                tooltip: '阅读设置',
                                onTap: onSettings,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ReaderSeekBar extends StatelessWidget {
  const _ReaderSeekBar({
    required this.palette,
    required this.sliderValue,
    required this.divisions,
    required this.sliderLabel,
    required this.canPrevChapter,
    required this.canNextChapter,
    required this.onPrevChapter,
    required this.onNextChapter,
    required this.brightnessMode,
    required this.brightnessValue,
    required this.brightnessDragValue,
    required this.onSeekChanged,
    required this.onSeekEnd,
    required this.onBrightnessChanged,
    required this.onBrightnessEnd,
    required this.onBrightnessModeToggle,
    this.embedded = false,
  });

  final ReadingPalette palette;
  final bool embedded;
  final double sliderValue;
  final int? divisions;
  final String sliderLabel;
  final bool canPrevChapter;
  final bool canNextChapter;
  final VoidCallback onPrevChapter;
  final VoidCallback onNextChapter;
  final ReaderBrightnessMode brightnessMode;
  final double brightnessValue;
  final ValueNotifier<double?> brightnessDragValue;
  final ValueChanged<double> onSeekChanged;
  final ValueChanged<double> onSeekEnd;
  final ValueChanged<double> onBrightnessChanged;
  final ValueChanged<double> onBrightnessEnd;
  final VoidCallback onBrightnessModeToggle;

  Widget _chapterButton({
    required IconData icon,
    required String label,
    required bool enabled,
    required VoidCallback onTap,
  }) {
    final color = enabled ? palette.text : palette.secondary;
    return Tooltip(
      message: label,
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(16),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: enabled ? onTap : null,
          child: SizedBox(
            width: 44,
            height: 48,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon, size: 20, color: color),
                const SizedBox(height: 2),
                Text(
                  label,
                  maxLines: 1,
                  style: MoliType.sans(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w500,
                    color: color,
                    height: 1.2,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _brightnessModeButton({required bool manual}) {
    final label = manual ? '手动亮度，点按切换为跟随系统' : '跟随系统亮度，点按切换为手动';
    return Tooltip(
      message: label,
      child: Semantics(
        button: true,
        selected: manual,
        label: label,
        child: Material(
          color: manual
              ? palette.text.withValues(alpha: 0.08)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(16),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            key: const ValueKey('reader-brightness-mode'),
            onTap: onBrightnessModeToggle,
            child: SizedBox(
              width: 44,
              height: 48,
              child: Icon(
                manual
                    ? Icons.brightness_medium_rounded
                    : Icons.brightness_auto_rounded,
                size: 20,
                color: manual ? palette.text : palette.secondary,
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final light = !palette.isDark;
    final manual = brightnessMode == ReaderBrightnessMode.manual;
    final card = DecoratedBox(
      key: const ValueKey('reader-menu-progress'),
      decoration: BoxDecoration(
        color: palette.surface,
        borderRadius: BorderRadius.circular(embedded ? 22 : 24),
        border: Border.all(
          color: light ? palette.divider : Colors.white.withValues(alpha: 0.16),
          width: 0.8,
        ),
        boxShadow: embedded
            ? null
            : [
                BoxShadow(
                  color: Colors.black.withValues(alpha: light ? 0.075 : 0.30),
                  blurRadius: 22,
                  spreadRadius: -4,
                  offset: const Offset(0, 6),
                ),
              ],
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 4, 10, 2),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                _chapterButton(
                  icon: Icons.chevron_left_rounded,
                  label: '上一章',
                  enabled: canPrevChapter,
                  onTap: onPrevChapter,
                ),
                Expanded(
                  child: SizedBox(
                    height: 44,
                    child: Slider(
                      key: const ValueKey('reader-progress-slider'),
                      value: sliderValue,
                      min: 0,
                      max: 1,
                      divisions: divisions,
                      label: sliderLabel,
                      onChanged: divisions == null ? null : onSeekChanged,
                      onChangeEnd: divisions == null ? null : onSeekEnd,
                    ),
                  ),
                ),
                _chapterButton(
                  icon: Icons.chevron_right_rounded,
                  label: '下一章',
                  enabled: canNextChapter,
                  onTap: onNextChapter,
                ),
              ],
            ),
            ValueListenableBuilder<double?>(
              valueListenable: brightnessDragValue,
              builder: (context, drag, _) {
                final shown = (drag ?? brightnessValue).clamp(0.0, 1.0);
                final shownManual = manual || drag != null;
                return Row(
                  children: [
                    _brightnessModeButton(manual: shownManual),
                    Expanded(
                      child: SizedBox(
                        height: 44,
                        child: Slider(
                          key: const ValueKey('reader-brightness-slider'),
                          value: shown,
                          min: 0,
                          max: 1,
                          label: shownManual
                              ? '亮度 ${(shown * 100).round()}%'
                              : '拖动切换为手动亮度',
                          onChanged: onBrightnessChanged,
                          onChangeEnd: onBrightnessEnd,
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.3,
      child: embedded
          ? card
          : Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Align(
                alignment: Alignment.bottomCenter,
                heightFactor: 1,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 520),
                  child: card,
                ),
              ),
            ),
    );
  }
}

class _ReaderAction extends StatelessWidget {
  const _ReaderAction({
    required this.palette,
    required this.icon,
    required this.label,
    required this.tooltip,
    required this.onTap,
  });

  final ReadingPalette palette;
  final IconData icon;
  final String label;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final foreground = palette.text;
    return Tooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        label: label,
        child: AnimatedContainer(
          duration: MoliMotion.fast,
          curve: MoliMotion.curve,
          decoration: BoxDecoration(
            color: Colors.transparent,
            borderRadius: BorderRadius.circular(24),
          ),
          child: Material(
            color: Colors.transparent,
            borderRadius: BorderRadius.circular(24),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onTap,
              splashColor: foreground.withValues(alpha: 0.08),
              highlightColor: foreground.withValues(alpha: 0.05),
              child: SizedBox(
                height: 48,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    vertical: 4,
                    horizontal: 4,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(icon, size: 20, color: foreground),
                      const SizedBox(height: 4),
                      Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: MoliType.sans(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w500,
                          color: foreground.withValues(alpha: 0.92),
                          letterSpacing: 0.4,
                          height: 1.2,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Typography sheet group heading (1.0.9): groups are expressed by
/// spacing — larger gap above than below — not divider lines.
class _GroupHeading extends StatelessWidget {
  const _GroupHeading({required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 24, bottom: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: [
          Text(
            title,
            style: MoliType.sans(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: scheme.onSurface,
              letterSpacing: 0.4,
            ),
          ),
        ],
      ),
    );
  }
}

class _TogglePill extends StatelessWidget {
  const _TogglePill({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: Material(
        color: selected ? scheme.primary : Colors.transparent,
        shape: StadiumBorder(
          side: BorderSide(
            color: selected ? scheme.primary : scheme.outlineVariant,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: ConstrainedBox(
            // 48dp minimum touch height (1.0.9; was ~43dp).
            constraints: const BoxConstraints(minHeight: 48),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              child: Center(
                widthFactor: 1,
                child: Text(
                  label,
                  style: MoliType.sans(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                    color: selected
                        ? scheme.onPrimary
                        : scheme.onSurfaceVariant,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ReaderError extends StatelessWidget {
  const _ReaderError({
    required this.palette,
    required this.message,
    required this.onBack,
    this.onReselect,
  });

  final ReadingPalette palette;
  final String message;
  final VoidCallback onBack;
  final VoidCallback? onReselect;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.menu_book_outlined, size: 38, color: palette.secondary),
            const SizedBox(height: 18),
            Text(
              '这一页没能打开',
              style: MoliType.serif(
                fontSize: 24,
                fontWeight: FontWeight.w700,
                color: palette.text,
              ),
            ),
            const SizedBox(height: 10),
            SelectableText(
              message,
              textAlign: TextAlign.center,
              style: MoliType.sans(
                fontSize: 13,
                height: 1.6,
                color: palette.secondary,
              ),
            ),
            const SizedBox(height: 22),
            if (onReselect != null) ...[
              FilledButton(onPressed: onReselect, child: const Text('重新选择文件')),
              const SizedBox(height: 10),
            ],
            OutlinedButton(
              onPressed: onBack,
              style: OutlinedButton.styleFrom(
                foregroundColor: palette.text,
                side: BorderSide(color: palette.divider),
              ),
              child: const Text('返回书架'),
            ),
          ],
        ),
      ),
    );
  }
}

/// Chapter list sheet. Owns its [ScrollController] (created once, disposed

/// 1.1.0: modal editor for one chapter's text. It owns the
/// [TextEditingController] so the controller outlives the dialog's exit
/// transition; the previous inline controller was disposed the moment
/// `showMoliDialog` resolved and was then still built by the fading route.
class _ChapterEditDialog extends StatefulWidget {
  const _ChapterEditDialog({
    required this.initialText,
    required this.originalText,
  });

  final String initialText;

  /// 真原文（首次编辑前快照），恢复恒回到这里。
  final String originalText;

  @override
  State<_ChapterEditDialog> createState() => _ChapterEditDialogState();
}

class _ChapterEditDialogState extends State<_ChapterEditDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialText,
  );

  @override
  void initState() {
    super.initState();
    _controller.addListener(_onChanged);
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _controller.removeListener(_onChanged);
    _controller.dispose();
    super.dispose();
  }

  /// 恢复原文：二次确认防误触，确认后丢弃全部修改。
  Future<void> _restoreOriginal() async {
    final confirmed = await showMoliDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('恢复原文？'),
        content: const Text('当前修改将被丢弃，正文恢复为原始正文。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const ValueKey('reader-edit-restore-confirm'),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('恢复原文'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    _controller.value = TextEditingValue(
      text: widget.originalText,
      selection: TextSelection.collapsed(offset: widget.originalText.length),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('编辑内容'),
      content: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.6,
        ),
        child: SingleChildScrollView(
          child: SizedBox(
            width: double.maxFinite,
            child: TextField(
              key: const ValueKey('reader-edit-field'),
              controller: _controller,
              autofocus: false,
              minLines: 10,
              maxLines: null,
              scrollPhysics: const NeverScrollableScrollPhysics(),
              keyboardType: TextInputType.multiline,
              textInputAction: TextInputAction.newline,
              decoration: const InputDecoration(hintText: '章节正文'),
            ),
          ),
        ),
      ),
      actionsPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      actions: [
        TextButton(
          key: const ValueKey('reader-edit-restore'),
          // 常驻可点击（不随是否改动变灰），点击先二次确认。
          onPressed: _restoreOriginal,
          style: TextButton.styleFrom(minimumSize: const Size(0, 48)),
          child: const Text('恢复原文'),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          style: TextButton.styleFrom(minimumSize: const Size(0, 48)),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const ValueKey('reader-edit-save'),
          onPressed: () => Navigator.of(context).pop(_controller.text),
          style: FilledButton.styleFrom(minimumSize: const Size(0, 48)),
          child: const Text('保存'),
        ),
      ],
    );
  }
}
