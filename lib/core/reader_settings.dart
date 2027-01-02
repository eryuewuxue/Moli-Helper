import 'dart:convert';

import 'package:flutter/material.dart';

import 'app_theme.dart' show MoliColors;

// Persisted numbers are untrusted input: JSON can carry a non-finite double,
// and `clamp` alone lets NaN through. Keep all recovery paths finite first.
double _finiteClamp(Object? value, double fallback, double min, double max) {
  if (value is! num) return fallback;
  final d = value.toDouble();
  if (!d.isFinite) return fallback;
  return d.clamp(min, max).toDouble();
}

double? _finiteOptionalClamp(Object? value, double min, double max) {
  if (value is! num) return null;
  final d = value.toDouble();
  if (!d.isFinite) return null;
  return d.clamp(min, max).toDouble();
}

int _boundedInt(Object? value, int fallback, int min, int max) {
  if (value is! num) return fallback;
  final d = value.toDouble();
  if (!d.isFinite) return fallback;
  if (d <= min) return min;
  if (d >= max) return max;
  return d.floor();
}

int? _argbOrNull(Object? value) {
  if (value is! num) return null;
  final d = value.toDouble();
  if (!d.isFinite || d < 0 || d > 0xFFFFFFFF) return null;
  return d.floor();
}

/// Reading palettes stay deliberately quiet: ink, paper and mist.
/// The default is pure white + black to match the app's monochrome identity.
///
/// 1.0.10: only three built-in text/background pairs remain （素白 /
/// 月灰 / 宣纸）. The old 墨夜 ('ink') palette is removed; a stored
/// 'ink' (or any unknown id) degrades to 素白 in [normalizePaletteId]
/// so upgrading never strands a reader on a palette that no longer
/// exists. Dark reading surfaces now come from a custom background
/// image with its own text colour (see [CustomReaderBackground]).
class ReadingPalette {
  const ReadingPalette({
    required this.id,
    required this.name,
    required this.description,
    required this.background,
    required this.surface,
    required this.text,
    required this.secondary,
    required this.divider,
    this.accent = MoliColors.accent,
    required this.brightness,
    this.usesResolvedInk = false,
  });

  final String id;
  final String name;
  final String description;
  final Color background;
  final Color surface;
  final Color text;
  final Color secondary;
  final Color divider;

  /// Semantic accent for selection overlay/handles (1.0.11): the
  /// built-in light palettes take the 白天 accent; readerPaletteFor
  /// swaps in the 黑夜 accent whenever the global appearance is
  /// dark, so selection chrome never hard-codes its own blue.
  final Color accent;
  final Brightness brightness;

  /// True when [text] and [secondary] already are the effective ink
  /// for this palette (a resolved custom background). Raw light
  /// palettes leave this false so callers
  /// keep consulting [ReaderSettings.effectiveTextColor].
  ///
  /// This is deliberately UI state, not a persisted setting: the
  /// stored palette remains the three built-in light choices.
  final bool usesResolvedInk;

  bool get isDark => brightness == Brightness.dark;

  ReadingPalette copyWith({
    Color? background,
    Color? surface,
    Color? accent,
    Color? text,
    Color? secondary,
    Color? divider,
    Brightness? brightness,
    bool? usesResolvedInk,
  }) => ReadingPalette(
    id: id,
    name: name,
    description: description,
    background: background ?? this.background,
    surface: surface ?? this.surface,
    text: text ?? this.text,
    secondary: secondary ?? this.secondary,
    divider: divider ?? this.divider,
    accent: accent ?? this.accent,
    brightness: brightness ?? this.brightness,
    usesResolvedInk: usesResolvedInk ?? this.usesResolvedInk,
  );
}

const readingPalettes = <ReadingPalette>[
  ReadingPalette(
    id: 'snow',
    name: '素白',
    description: '白纸黑字，干净克制',
    background: Color(0xFFFCFCFA),
    surface: Color(0xFFFFFFFF),
    text: Color(0xFF161616),
    secondary: Color(0xFF6E6E6E),
    divider: Color(0xFFE7E7E4),
    brightness: Brightness.light,
  ),
  ReadingPalette(
    id: 'mist',
    name: '月灰',
    description: '低对比灰调，适合夜里开灯',
    background: Color(0xFFECEDEA),
    surface: Color(0xFFF4F5F2),
    text: Color(0xFF1C1E1D),
    secondary: Color(0xFF5F635F),
    divider: Color(0xFFD5D8D4),
    brightness: Brightness.light,
  ),
  ReadingPalette(
    id: 'paper',
    name: '宣纸',
    description: '微暖纸色，像一本旧书',
    background: Color(0xFFF3EDE2),
    surface: Color(0xFFF9F4EA),
    text: Color(0xFF2A251E),
    secondary: Color(0xFF6B5F4C),
    divider: Color(0xFFE0D6C5),
    brightness: Brightness.light,
  ),
];

/// Normalises a stored palette id. 'ink' （墨夜， removed in 1.0.10)
/// and any unknown value degrade to 素白.
String normalizePaletteId(String? id) {
  for (final palette in readingPalettes) {
    if (palette.id == id) return palette.id;
  }
  return readingPalettes.first.id;
}

ReadingPalette readingPaletteById(String id) {
  return readingPalettes.firstWhere(
    (p) => p.id == id,
    orElse: () => readingPalettes.first,
  );
}

class ReaderFontOption {
  const ReaderFontOption({
    required this.id,
    required this.name,
    required this.sample,
    required this.fontFamily,
    required this.fallback,
  });

  final String id;
  final String name;
  final String sample;

  /// Bundled/registered family name, or null to use the platform
  /// system font (with [fallback] naming the CJK face each platform
  /// ships).
  final String? fontFamily;
  final List<String> fallback;
}

/// Serif is the one bundled CJK face; the only other built-in choice
/// is the platform system font (1.0.6: the old 黑体 button implied a
/// bundled sans that was removed in 1.0.2, so it is gone — the option
/// is now honestly labelled 系统）. 1.0.10 adds user-imported font
/// files (ttf/otf) on top; see [CustomReaderFont]. Pagination
/// measures with the same [ReaderFontOption] it paints with, so
/// anchors stay exact.
const readerFontOptions = <ReaderFontOption>[
  ReaderFontOption(
    id: 'serif',
    name: '宋体',
    sample: '书卷',
    fontFamily: 'Noto Serif SC',
    fallback: [
      'Noto Serif CJK SC',
      'Source Han Serif SC',
      'Songti SC',
      'STSong',
      'SimSun',
      'FangSong',
      'serif',
    ],
  ),
  ReaderFontOption(
    id: 'system',
    name: '系统',
    sample: '清读',
    // Null family = platform system font; fallback supplies its CJK face.
    fontFamily: null,
    fallback: [
      'Noto Sans CJK SC',
      'PingFang SC',
      'Microsoft YaHei',
      'Helvetica Neue',
      'sans-serif',
    ],
  ),
];

/// Prefix of a user-imported font id: `custom:<id>`, where `<id>` is
/// the [CustomReaderFont.id] of the imported file.
const customFontIdPrefix = 'custom:';

bool isCustomFontId(String? id) =>
    id != null &&
    id.startsWith(customFontIdPrefix) &&
    id.length > customFontIdPrefix.length;

/// The FontLoader family name a custom font registers under. Derived
/// deterministically from the id so pagination/painting can reference
/// it before/without the import service, and so re-registering the
/// same file after a restart lands on the same family.
String customFontFamilyName(String customFontId) {
  final raw = customFontId.startsWith(customFontIdPrefix)
      ? customFontId.substring(customFontIdPrefix.length)
      : customFontId;
  return 'MoliCustomFont-${raw.replaceAll(RegExp(r'[^A-Za-z0-9_-]+'), '_')}';
}

/// A user-imported font file (1.0.10). The file itself lives in the
/// app documents directory (`reader_fonts/<fileName>`, managed by
/// custom_font_import.dart); only this record persists inside the
/// reader settings JSON, so backups carry the record but not the
/// font file — after restoring onto another device the record shows
/// in the panel, registration finds no file, and text falls back to
/// the serif stack until the font is re-imported.
class CustomReaderFont {
  const CustomReaderFont({
    required this.id,
    required this.name,
    required this.fileName,
    this.variableWeight = false,
  });

  /// Stable id (also the file stem), e.g. a timestamp/hash slug.
  final String id;

  /// Display name, defaults to the picked file's base name.
  final String name;

  /// File name inside the reader_fonts directory, e.g. `abc.ttf`.
  final String fileName;

  /// True when the file is a variable font (has an `fvar` table),
  /// so 细/中/粗 can really change weight. A single-weight file
  /// renders every weight the same; the panel greys 细/粗 out with
  /// a hint instead of letting it look broken (WorkBuddy 参谋）.
  final bool variableWeight;

  String get fontId => '$customFontIdPrefix$id';
  String get familyName => customFontFamilyName(id);

  CustomReaderFont copyWith({String? name}) => CustomReaderFont(
    id: id,
    name: name ?? this.name,
    fileName: fileName,
    variableWeight: variableWeight,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'fileName': fileName,
    'variableWeight': variableWeight,
  };

  static CustomReaderFont? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final fileName = raw['fileName'];
    if (id is! String || id.isEmpty) return null;
    if (fileName is! String || fileName.isEmpty) return null;
    // Never let a hand-edited backup point outside reader_fonts/.
    if (fileName.contains('/') || fileName.contains(r'\')) return null;
    final name = raw['name'];
    return CustomReaderFont(
      id: id,
      name: name is String && name.isNotEmpty ? name : id,
      fileName: fileName,
      variableWeight: raw['variableWeight'] == true,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is CustomReaderFont &&
      other.id == id &&
      other.name == name &&
      other.fileName == fileName &&
      other.variableWeight == variableWeight;

  @override
  int get hashCode => Object.hash(id, name, fileName, variableWeight);
}

/// Normalises a stored font id. Legacy values from before 1.0.6
/// ('sans', the removed 黑体 option) degrade safely to the system
/// font — which is what that option always rendered with — custom
/// ids pass through, and any other unknown value falls back to the
/// bundled serif.
String normalizeReaderFontId(String? id) {
  switch (id) {
    case 'serif':
      return 'serif';
    case 'system':
    case 'sans':
    case 'hei':
    case '黑体':
      return 'system';
    default:
      if (isCustomFontId(id)) return id!;
      return 'serif';
  }
}

ReaderFontOption readerFontById(String id) {
  final normalized = normalizeReaderFontId(id);
  if (isCustomFontId(normalized)) {
    // The display name lives in ReaderSettings.customFonts; here we
    // only need the registered family + a safe fallback stack for
    // glyphs the imported face lacks (or the file being absent).
    return ReaderFontOption(
      id: normalized,
      name: '自定义字体',
      sample: '书卷',
      fontFamily: customFontFamilyName(normalized),
      fallback: readerFontOptions.first.fallback,
    );
  }
  return readerFontOptions.firstWhere(
    (f) => f.id == normalized,
    orElse: () => readerFontOptions.first,
  );
}

/// Body text weight （中/粗/细， 1.0.10). 中 is the regular face the
/// reader has always used; 粗/细 shift the base weight pagination
/// measures and paints with. The bundled serif variable font spans
/// wght 400–800, so 细 on 宋体 clamps to its lightest real face;
/// system/custom faces use whatever light face they ship.
enum ReaderFontWeightMode {
  thin('thin', '细', FontWeight.w300),
  medium('medium', '中', FontWeight.w400),
  bold('bold', '粗', FontWeight.w700);

  const ReaderFontWeightMode(this.id, this.label, this.weight);

  final String id;
  final String label;
  final FontWeight weight;

  static ReaderFontWeightMode fromId(String? id) {
    for (final mode in ReaderFontWeightMode.values) {
      if (mode.id == id) return mode;
    }
    return ReaderFontWeightMode.medium;
  }
}

/// Simplified/traditional conversion （简/繁， 1.0.10). Conversion is
/// a local single-character table (see convertChineseText in
/// pagination.dart): every character maps to exactly one character,
/// so converted text has identical length and every offset —
/// pagination anchors, selection, highlights, search hits — stays
/// valid without remapping.
enum ChineseConversion {
  off('off', '关闭'),
  traditionalToSimplified('t2s', '繁体转简体'),
  simplifiedToTraditional('s2t', '简体转繁体');

  const ChineseConversion(this.id, this.label);

  final String id;
  final String label;

  static ChineseConversion fromId(String? id) {
    for (final mode in ChineseConversion.values) {
      if (mode.id == id) return mode;
    }
    return ChineseConversion.off;
  }
}

/// A user-imported background image (1.0.10, long-press 自定义 on
/// the background row). The image file lives in the app documents
/// directory (`reader_backgrounds/<fileName>`, managed by
/// custom_background.dart); only this record persists in settings,
/// so a backup restored elsewhere keeps the record but the image
/// must be re-imported (the layer then paints the plain palette).
class CustomReaderBackground {
  const CustomReaderBackground({
    required this.id,
    required this.name,
    required this.fileName,
    this.opacity = 1.0,
    this.textColorArgb,
    this.averageLuminance,
    this.averageColorArgb,
  });

  final String id;

  /// User-editable display name.
  final String name;

  /// File name inside the reader_backgrounds directory.
  final String fileName;

  /// Image opacity over the palette background, 0.1–1. Lower values
  /// wash the image toward the palette colour for readability.
  /// Imported images default to 1.0 (fully opaque, batch203); a
  /// stored opacity is always respected.
  final double opacity;

  /// Body text colour (ARGB) while this background is active; null
  /// follows the palette. Needed when the image is dark.
  final int? textColorArgb;

  /// Mean image luminance 0..1 sampled at import (null = unknown).
  /// Drives contrast protection: dark images default to light text,
  /// mid-tone images get an extra palette scrim in the background
  /// layer so body text stays readable.
  final double? averageLuminance;

  /// Mean image colour (ARGB) sampled at import (batch210,
  /// null on records imported before it existed). Painted as
  /// the first-frame placeholder while the image file resolves
  /// and decodes, so entering the reader shows the image's own
  /// tone instead of flashing the plain palette first.
  final int? averageColorArgb;

  CustomReaderBackground copyWith({
    String? name,
    double? opacity,
    int? textColorArgb,
    bool clearTextColor = false,
  }) {
    return CustomReaderBackground(
      id: id,
      name: name ?? this.name,
      fileName: fileName,
      opacity: _finiteClamp(opacity ?? this.opacity, 1.0, 0.1, 1.0),
      textColorArgb: clearTextColor
          ? null
          : (textColorArgb ?? this.textColorArgb),
      averageLuminance: averageLuminance,
      averageColorArgb: averageColorArgb,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'fileName': fileName,
    'opacity': opacity,
    'textColorArgb': textColorArgb,
    'averageLuminance': averageLuminance,
    'averageColorArgb': averageColorArgb,
  };

  static CustomReaderBackground? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final fileName = raw['fileName'];
    if (id is! String || id.isEmpty) return null;
    if (fileName is! String || fileName.isEmpty) return null;
    if (fileName.contains('/') || fileName.contains(r'\')) return null;
    final name = raw['name'];
    final opacity = raw['opacity'];
    final textColor = raw['textColorArgb'];
    return CustomReaderBackground(
      id: id,
      name: name is String && name.isNotEmpty ? name : '自定义背景',
      fileName: fileName,
      opacity: _finiteClamp(opacity, 1.0, 0.1, 1.0),
      textColorArgb: _argbOrNull(textColor),
      averageLuminance: _finiteOptionalClamp(raw['averageLuminance'], 0.0, 1.0),
      averageColorArgb: _argbOrNull(raw['averageColorArgb']),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is CustomReaderBackground &&
      other.id == id &&
      other.name == name &&
      other.fileName == fileName &&
      other.opacity == opacity &&
      other.textColorArgb == textColorArgb &&
      other.averageLuminance == averageLuminance &&
      other.averageColorArgb == averageColorArgb;

  @override
  int get hashCode => Object.hash(
    id,
    name,
    fileName,
    opacity,
    textColorArgb,
    averageLuminance,
    averageColorArgb,
  );
}

/// Header/footer content template tokens （信息， 1.0.10). A template
/// is free text with these placeholders, e.g. `{页码}/{总页数}`.
/// `{电量}` and `{电量图标}` are the same battery placeholder (icon +
/// percent segment); both spellings are offered and both parse, so
/// a hand-typed template works whichever name the user remembers.
const infoTemplateTokens = <String>[
  '{章节}',
  '{时间}',
  '{电量}',
  '{电量图标}',
  '{页码}',
  '{总页数}',
  '{书名}',
  '{阅读进度}',
];

/// Values a header/footer template renders against. [batteryPercent]
/// null = unknown (the icon segment then renders empty).
class InfoTemplateContext {
  const InfoTemplateContext({
    this.chapterTitle = '',
    this.bookTitle = '',
    this.page = 1,
    this.totalPages = 1,
    this.progress = 0,
    this.time,
    this.batteryPercent,
  });

  final String chapterTitle;
  final String bookTitle;

  /// 1-based page within the chapter.
  final int page;
  final int totalPages;

  /// Whole-book progress 0..1.
  final double progress;
  final DateTime? time;
  final int? batteryPercent;
}

/// One piece of a parsed template: literal [text], or the battery
/// icon placeholder ([isBatteryIcon]) which the painter renders as
/// an icon + percent so it can use a real battery glyph.
class InfoTemplateSegment {
  const InfoTemplateSegment.text(this.text) : isBatteryIcon = false;
  const InfoTemplateSegment.batteryIcon() : text = '', isBatteryIcon = true;

  final String text;
  final bool isBatteryIcon;
}

String _infoTokenValue(String token, InfoTemplateContext ctx) {
  switch (token) {
    case '{章节}':
      return ctx.chapterTitle;
    case '{书名}':
      return ctx.bookTitle;
    case '{页码}':
      return '${ctx.page}';
    case '{总页数}':
      return '${ctx.totalPages}';
    case '{阅读进度}':
      return '${(ctx.progress.clamp(0.0, 1.0) * 100).round()}%';
    case '{时间}':
      final t = ctx.time ?? DateTime.now();
      return '${t.hour.toString().padLeft(2, '0')}:'
          '${t.minute.toString().padLeft(2, '0')}';
    default:
      return token;
  }
}

/// Parses [template] into segments, substituting every token except
/// {电量}/{电量图标} (kept as a segment for icon rendering). Unknown
/// `{...}` text passes through literally.
List<InfoTemplateSegment> parseInfoTemplate(
  String template,
  InfoTemplateContext ctx,
) {
  final segments = <InfoTemplateSegment>[];
  final buffer = StringBuffer();
  var i = 0;
  void flush() {
    if (buffer.isNotEmpty) {
      segments.add(InfoTemplateSegment.text(buffer.toString()));
      buffer.clear();
    }
  }

  while (i < template.length) {
    String? matched;
    for (final token in infoTemplateTokens) {
      if (template.startsWith(token, i)) {
        matched = token;
        break;
      }
    }
    if (matched == null) {
      buffer.write(template[i]);
      i++;
    } else if (matched == '{电量}' || matched == '{电量图标}') {
      flush();
      segments.add(const InfoTemplateSegment.batteryIcon());
      i += matched.length;
    } else {
      buffer.write(_infoTokenValue(matched, ctx));
      i += matched.length;
    }
  }
  flush();
  return segments;
}

/// Plain-text rendering of a template ({电量图标} becomes e.g.
/// `80%`, or empty when the level is unknown). For painters that do
/// not draw a real icon, and for tests.
String renderInfoTemplate(String template, InfoTemplateContext ctx) {
  final buffer = StringBuffer();
  for (final segment in parseInfoTemplate(template, ctx)) {
    if (segment.isBatteryIcon) {
      final level = ctx.batteryPercent;
      if (level != null) buffer.write('${level.clamp(0, 100)}%');
    } else {
      buffer.write(segment.text);
    }
  }
  return buffer.toString();
}

/// Page-turn styles: 滑动/覆盖/滚动/仿真 in one panel row
/// plus 无动画 on its own row below (1.0.26; 仿真 page curl
/// since 1.0.23). Persisted by [id];
/// any stored id that is not a current value — an old backup
/// naming a removed style, or an unknown id from a newer
/// version — degrades to [slide] in [fromId], so upgrading
/// never strands a reader in a style that no longer exists.
enum PageTurnMode {
  slide('slide', '滑动'),
  cover('cover', '覆盖'),
  vertical('vertical', '滚动'),
  none('none', '无动画'),

  /// 仿真 page curl (1.0.23): corner-curl with mirrored paper
  /// back, rendered in Dart (see page_curl.dart for the audit
  /// that rejected the native OpenGL candidates). Fourth chip
  /// in the panel's animated row since 1.0.26.
  simulation('simulation', '仿真');

  const PageTurnMode(this.id, this.label);

  final String id;
  final String label;

  static PageTurnMode fromId(String? id) {
    for (final mode in PageTurnMode.values) {
      if (mode.id == id) return mode;
    }
    return PageTurnMode.slide;
  }
}

/// Nine-grid tap-zone action (1.0.19): what tapping one of the
/// nine screen zones does (fixed default mapping; the 1.0.19
/// customisation UI/persistence was removed in 1.0.20).
enum TapAction {
  prevPage('prev', '上一页'),
  nextPage('next', '下一页'),
  menu('menu', '菜单'),
  bookmark('bookmark', '书签'),
  night('night', '夜间'),
  none('none', '无操作');

  const TapAction(this.id, this.label);
  final String id;
  final String label;

  static TapAction fromId(String? id) {
    for (final action in TapAction.values) {
      if (action.id == id) return action;
    }
    return TapAction.none;
  }
}

/// Default nine-grid mapping (row-major, user call 1.0.19):
/// 左上上一页/中上上一页/右上下一页；左中上一页/正中菜单/右中下一页；
/// 左下上一页/中下下一页/右下下一页.
const defaultTapZones = <TapAction>[
  TapAction.prevPage,
  TapAction.prevPage,
  TapAction.nextPage,
  TapAction.prevPage,
  TapAction.menu,
  TapAction.nextPage,
  TapAction.prevPage,
  TapAction.nextPage,
  TapAction.nextPage,
];

/// Reader brightness source (1.0.9): follow the system brightness,
/// or pin a manual value ([ReaderSettings.brightnessValue]) while
/// reading. Persisted by [id]; unknown/legacy values degrade to
/// [system] in [fromId], same contract as [PageTurnMode].
enum ReaderBrightnessMode {
  system('system', '跟随系统'),
  manual('manual', '手动');

  const ReaderBrightnessMode(this.id, this.label);

  final String id;
  final String label;

  static ReaderBrightnessMode fromId(String? id) {
    for (final mode in ReaderBrightnessMode.values) {
      if (mode.id == id) return mode;
    }
    return ReaderBrightnessMode.system;
  }
}

class ReaderSettings {
  const ReaderSettings({
    this.paletteId = 'snow',
    this.fontId = 'serif',
    this.fontSize = 19,
    this.lineHeight = 1.9,
    // batch322: on the 0.1 slider grid (was 0.25, readout
    // showed 0.3 while storage held 0.25).
    this.letterSpacing = 0.3,
    // Chinese book typography defaults to indentation only (no extra gap
    // between paragraphs). A zero gap also keeps every full text page on the
    // same line grid: the bottom baseline stays fixed from page to page.
    this.paragraphSpacing = 0.0,
    this.firstLineIndent = 2,
    this.justify = false,
    this.showHeader = true,
    this.showFooter = true,
    this.showDividers = false,
    this.marginTop,
    this.marginBottom,
    this.marginLeft,
    this.marginRight,
    this.titleAlign = 'left',
    this.titleFontSize,
    this.pageTurnMode = PageTurnMode.slide,
    this.brightnessMode = ReaderBrightnessMode.system,
    this.brightnessValue = 0.5,
    this.keepScreenOn = true,
    this.volumeKeyTurn = false,
    this.autoTurnSeconds = 0,
    this.sleepTimerMinutes = 0,
    // --- 1.0.10 interface-panel fields ---
    this.fontWeightMode = ReaderFontWeightMode.medium,
    this.chineseConversion = ChineseConversion.off,
    this.customFonts = const [],
    this.customBackgrounds = const [],
    this.customBackgroundId,
    this.showHeaderDivider = false,
    this.showFooterDivider = false,
    this.headerMarginTop = -8,
    this.headerMarginBottom = 6,
    this.headerMarginLeft,
    this.headerMarginRight,
    this.footerMarginTop = 6,
    this.footerMarginBottom = -8,
    this.footerMarginLeft,
    this.footerMarginRight,
    this.titleMarginTop,
    this.titleMarginBottom,
    this.headerLeft = '{章节}',
    this.headerCenter = '',
    this.headerRight = '{时间} {电量图标}',
    this.footerLeft = '{页码}/{总页数}',
    this.footerCenter = '{书名}',
    this.footerRight = '{阅读进度}',
    this.headerFontSize = 12,
    this.footerFontSize = 12,
    this.infoTextColorArgb,
    this.infoDividerColorArgb,
    this.customPaletteColorArgb,
    this.tocDescending = false,
  });

  final String paletteId;
  final String fontId;
  final double fontSize;
  final double lineHeight;
  final double letterSpacing;

  /// Extra gap after each paragraph, in em (fontSize multiplier).
  final double paragraphSpacing;

  /// Full-width spaces injected at a paragraph's first line
  /// (0–4 since 1.0.10; 无/一/二/三/四字符缩进）.
  final int firstLineIndent;
  final bool justify;
  final bool showHeader;
  final bool showFooter;

  /// Legacy combined divider switch (pre-1.0.10). Kept in sync with
  /// [showHeaderDivider]/[showFooterDivider] (true only when both
  /// are on) so old painters and old backups keep working; new code
  /// should read the per-side switches.
  final bool showDividers;

  /// Body page margins in dp, each independently adjustable (1.0.4).
  /// Null = automatic (screen-size based default). Top/bottom are
  /// measured from the header/footer divider line to the content
  /// box edge: 0 means the content touches the divider without
  /// overlapping it. Left/right are measured from the screen edge
  /// to the content box. All pages share the one content box.
  final double? marginTop;
  final double? marginBottom;
  final double? marginLeft;
  final double? marginRight;

  /// Chapter title alignment: 'left' | 'center' | 'hidden' | 'right'
  /// ('hidden' added in 1.0.10: no title block is reserved or drawn).
  final String titleAlign;

  /// Chapter title font size; null = fontSize * 1.42 (legacy look).
  final double? titleFontSize;

  /// Page-turn style (see [PageTurnMode]); paint/gesture only,
  /// never pagination. Slide only since 1.0.8.
  final PageTurnMode pageTurnMode;

  // --- 1.0.9 reader-session fields (consumed by the reader) ---
  // None of these affect pagination; all persist inside the same
  // reader_settings JSON, so backups carry them and old backups
  // without them degrade to the defaults below.

  /// Brightness source while reading (see [ReaderBrightnessMode]).
  final ReaderBrightnessMode brightnessMode;

  /// Manual brightness 0..1, applied only when [brightnessMode] is
  /// [ReaderBrightnessMode.manual].
  final double brightnessValue;

  /// Keep the screen awake while the reader is open.
  final bool keepScreenOn;

  /// Volume keys turn pages while the reader is open.
  final bool volumeKeyTurn;

  /// Auto page-turn interval in seconds; 0 = off.
  final int autoTurnSeconds;

  /// Sleep timer in minutes; 0 = off.
  final int sleepTimerMinutes;

  // --- 1.0.10 interface-panel fields ---
  // All persist inside the same reader_settings JSON: backups carry
  // them automatically (backup.dart whitelists the whole
  // reader_settings string) and old backups without them degrade
  // per-field to the defaults below.

  /// Body text weight （细/中/粗）; affects pagination measurement.
  final ReaderFontWeightMode fontWeightMode;

  /// 简繁 conversion; 1:1 character mapping, offsets unchanged.
  final ChineseConversion chineseConversion;

  /// Imported font records (files live outside the settings JSON).
  final List<CustomReaderFont> customFonts;

  /// Imported background records (files live outside the JSON).
  final List<CustomReaderBackground> customBackgrounds;

  /// Active custom background id, or null for the plain palette.
  /// Selecting a built-in palette in the panel clears this; the
  /// palette still supplies the base colour under the image.
  final String? customBackgroundId;

  /// Per-side divider switches （边距页眉/页脚「显示分隔线」).
  /// Default off (batch203): a fresh reader shows no header/footer
  /// divider lines. Stored values are explicit choices and are
  /// never overwritten by the new default.
  final bool showHeaderDivider;
  final bool showFooterDivider;

  /// Header margins in dp. Top/bottom are extra space beyond the
  /// safe-area pad / before the divider (defaults reproduce the
  /// batch237 chrome: -8 above, 6 below). Left/right null = follow
  /// the body side margins so header, body and footer share one
  /// alignment line until the user separates them.
  final double headerMarginTop;
  final double headerMarginBottom;
  final double? headerMarginLeft;
  final double? headerMarginRight;

  /// Footer margins in dp, mirror of the header margins (defaults:
  /// 6 above the footer text, -8 below).
  final double footerMarginTop;
  final double footerMarginBottom;
  final double? footerMarginLeft;
  final double? footerMarginRight;

  /// Chapter-title block margins in dp; null = the legacy em-based
  /// spacing (see [effectiveTitleMarginTop]/[effectiveTitleMarginBottom]).
  /// Bottom covers everything below the title text (gap + accent
  /// rule + gap to the first body line).
  final double? titleMarginTop;
  final double? titleMarginBottom;

  /// Header/footer left/center/right content templates
  /// (see [infoTemplateTokens]).
  final String headerLeft;
  final String headerCenter;
  final String headerRight;
  final String footerLeft;
  final String footerCenter;
  final String footerRight;

  /// Header/footer font sizes in dp.
  final double headerFontSize;
  final double footerFontSize;

  /// Header/footer text colour (ARGB); null = 跟随内容 (derived
  /// from the palette / custom-background text colour).
  final int? infoTextColorArgb;

  /// Header/footer divider colour (ARGB); null = 默认 (palette
  /// divider).
  final int? infoDividerColorArgb;

  /// Custom page background colour (ARGB, batch314); null = preset palette.
  final int? customPaletteColorArgb;

  /// 目录 order (1.0.33): false = 正序 (chapter 1 first),
  /// true = 倒序 (latest chapter first). Persisted with the
  /// reader settings; paint/list only, never pagination.
  final bool tocDescending;

  ReadingPalette get palette {
    final base = readingPaletteById(paletteId);
    final argb = customPaletteColorArgb;
    if (argb == null) return base;
    final bg = Color(argb);
    final dark = bg.computeLuminance() < 0.35;
    final text = dark ? const Color(0xFFF2EFE6) : const Color(0xFF26241F);
    return base.copyWith(
      background: bg,
      surface: Color.lerp(bg, text, 0.06),
      text: text,
      secondary: Color.lerp(bg, text, 0.55),
      divider: Color.lerp(bg, text, 0.18),
      brightness: dark ? Brightness.dark : Brightness.light,
    );
  }

  ReaderFontOption get font => readerFontById(fontId);

  /// Display name of the active font, resolving custom records.
  String get fontDisplayName {
    if (isCustomFontId(fontId)) {
      for (final custom in customFonts) {
        if (custom.fontId == fontId) return custom.name;
      }
      return '自定义字体';
    }
    return font.name;
  }

  /// The active custom background record, if any (and still present
  /// in [customBackgrounds]).
  CustomReaderBackground? get customBackground {
    final id = customBackgroundId;
    if (id == null) return null;
    for (final background in customBackgrounds) {
      if (background.id == id) return background;
    }
    return null;
  }

  /// Body text colour actually painted: a custom background's own
  /// text colour wins over the palette.
  Color get effectiveTextColor {
    final background = customBackground;
    final argb = background?.textColorArgb;
    if (argb != null) return Color(argb);
    // Contrast protection: a dark imported image with no explicit
    // text colour would swallow the palette's dark ink.
    final luminance = background?.averageLuminance;
    if (luminance != null && luminance < 0.35) {
      return const Color(0xFFF2EFE6);
    }
    return palette.text;
  }

  /// Whether the active custom font can really vary weight
  /// (built-in/system faces always can, via variable axes or
  /// platform synthesis; a single-weight imported file cannot).
  bool get fontWeightAdjustable {
    if (!isCustomFontId(fontId)) return true;
    for (final custom in customFonts) {
      if (custom.fontId == fontId) return custom.variableWeight;
    }
    return false;
  }

  /// 恢复默认 for the interface panel: every interface field back
  /// to its default, while reader-session fields （亮度/常亮/音量键/
  /// 自动翻页/睡眠定时） and the imported font/background records
  /// survive (the records are user files, not settings taste).
  ReaderSettings resetInterfaceDefaults() {
    const defaults = ReaderSettings();
    return ReaderSettings(
      brightnessMode: brightnessMode,
      brightnessValue: brightnessValue,
      keepScreenOn: keepScreenOn,
      volumeKeyTurn: volumeKeyTurn,
      autoTurnSeconds: autoTurnSeconds,
      sleepTimerMinutes: sleepTimerMinutes,
      customFonts: customFonts,
      customBackgrounds: customBackgrounds,
      pageTurnMode: defaults.pageTurnMode,
      tocDescending: tocDescending,
    );
  }

  /// Header/footer text colour actually painted.
  Color get effectiveInfoTextColor {
    final argb = infoTextColorArgb;
    if (argb != null) return Color(argb);
    // 跟随内容： muted blend of the body text colour, no alpha
    // (1.0.5 contrast rule).
    return Color.lerp(palette.secondary, effectiveTextColor, 0.38)!;
  }

  /// Header/footer divider colour actually painted.
  Color get effectiveInfoDividerColor {
    final argb = infoDividerColorArgb;
    return argb == null ? palette.divider : Color(argb);
  }

  static const minFontSize = 14.0;
  static const maxFontSize = 32.0;
  static const minLineHeight = 1.4;
  static const maxLineHeight = 2.4;
  static const maxParagraphSpacing = 1.5;
  static const maxLetterSpacing = 2.0;
  static const minLetterSpacing = -0.2;

  /// Letter spacing snapped to the 0.1 slider grid (batch322),
  /// so readout, thumb, steppers and stored value always agree.
  /// Legacy stored 0.25 loads as 0.3.
  static double snapLetterSpacing(double value) =>
      ((value * 10).round() / 10).clamp(minLetterSpacing, maxLetterSpacing);
  static const maxMargin = 64.0;

  /// Body top/bottom margins may go further (batch321) for
  /// larger vertical whitespace; side and header/footer
  /// margins keep [maxMargin].
  static const maxBodyVerticalMargin = 128.0;

  /// Header top / footer bottom may go negative (batch236) to
  /// eat into the fixed safe-area pad, so the header can move
  /// further up and the footer further down, right to the
  /// screen edge. Geometry clamps the painted position at the
  /// edge, so the most negative value never pushes text off
  /// screen on a device with a smaller inset. Storage floor
  /// only (batch322): the sliders stop at the device's real
  /// limit, ReaderChromeGeometry.minHeaderMarginTopFor /
  /// minFooterMarginBottomFor, so no dead zone is offered.
  static const minEdgeMargin = -48.0;
  static const minTitleFontSize = 16.0;
  static const maxTitleFontSize = 48.0;
  static const maxTitleMargin = 96.0;
  static const minInfoFontSize = 8.0;
  static const maxInfoFontSize = 20.0;
  static const maxAutoTurnSeconds = 120;
  static const maxSleepTimerMinutes = 240;

  /// Interval the settings page offers first when auto-turn is
  /// switched on from off.
  static const defaultAutoTurnSeconds = 30;

  /// Automatic side margin for a screen width (the pre-1.0.4 layout).
  static double autoSideMargin(double width) => width >= 1000
      ? (width - (width - 120 > 720 ? 720 : width - 120)) / 2
      : width >= 700
      ? 56.0
      : width >= 430
      ? 34.0
      : width >= 370
      ? 24.0
      : 20.0;

  double effectiveMarginLeft(double width) =>
      marginLeft ?? autoSideMargin(width);
  double effectiveMarginRight(double width) =>
      marginRight ?? autoSideMargin(width);
  double get effectiveMarginTop => marginTop ?? 10;
  double get effectiveMarginBottom => marginBottom ?? 10;
  double effectiveHeaderMarginLeft(double width) =>
      headerMarginLeft ?? effectiveMarginLeft(width);
  double effectiveHeaderMarginRight(double width) =>
      headerMarginRight ?? effectiveMarginRight(width);
  double effectiveFooterMarginLeft(double width) =>
      footerMarginLeft ?? effectiveMarginLeft(width);
  double effectiveFooterMarginRight(double width) =>
      footerMarginRight ?? effectiveMarginRight(width);
  double get effectiveTitleFontSize => titleFontSize ?? fontSize * 1.42;
  double get effectiveTitleMarginTop => titleMarginTop ?? fontSize * 0.55;
  double get effectiveTitleMarginBottom =>
      titleMarginBottom ?? fontSize * 1.35 + 2;
  bool get titleHidden => titleAlign == 'hidden';

  /// Margin independence (1.0.33): the first time the body left
  /// margin is adjusted, same-side followers (header/footer
  /// left, still null = 跟随正文) freeze at their current
  /// effective value, so from then on the three left margins
  /// move independently — 调一个只动一个. Followers already
  /// explicit are untouched; the other side/top/bottom/title
  /// are never touched. Users who never adjust keep the
  /// automatic alignment across rotations/screen widths.
  ReaderSettings adjustBodyMarginLeft(double value, double width) => copyWith(
    marginLeft: value,
    headerMarginLeft: headerMarginLeft ?? effectiveHeaderMarginLeft(width),
    footerMarginLeft: footerMarginLeft ?? effectiveFooterMarginLeft(width),
  );

  /// Right-side mirror of [adjustBodyMarginLeft].
  ReaderSettings adjustBodyMarginRight(double value, double width) => copyWith(
    marginRight: value,
    headerMarginRight: headerMarginRight ?? effectiveHeaderMarginRight(width),
    footerMarginRight: footerMarginRight ?? effectiveFooterMarginRight(width),
  );

  /// 边距恢复自动 (1.0.33): all twelve margins on the margin
  /// page back to automatic/default — body four + header/footer
  /// sides return to null (auto/跟随正文）, header/footer
  /// top/bottom return to their -8/6 defaults. Title margins
  /// live on the info page and are not touched here.
  ReaderSettings resetMarginsToAuto() => copyWith(
    clearMargins: true,
    clearHeaderSideMargins: true,
    clearFooterSideMargins: true,
    headerMarginTop: -8,
    headerMarginBottom: 6,
    footerMarginTop: 6,
    footerMarginBottom: -8,
  );

  /// Whether [other] paginates identically to this (1.0.5): palette
  /// (colour only) and title alignment (paint only) deliberately do
  /// not affect pagination, so changing them must not clear the
  /// pagination signature and re-measure the chapter. The effective
  /// title size does affect it (chapter-title reserve height).
  ///
  /// 1.0.10 additions that DO affect the content box / measurement:
  /// font weight, 简繁 conversion (glyphs change), header/footer
  /// margins + divider switches + info font sizes (chrome height),
  /// title hidden/margins. Paint-only and excluded: palette, custom
  /// background/opacity/colours, templates, font/background records.
  bool samePaginationLayoutAs(ReaderSettings other) =>
      other.font.id == font.id &&
      other.fontSize == fontSize &&
      other.lineHeight == lineHeight &&
      other.letterSpacing == letterSpacing &&
      other.paragraphSpacing == paragraphSpacing &&
      other.firstLineIndent == firstLineIndent &&
      other.justify == justify &&
      other.showHeader == showHeader &&
      other.showFooter == showFooter &&
      other.showHeaderDivider == showHeaderDivider &&
      other.showFooterDivider == showFooterDivider &&
      other.marginTop == marginTop &&
      other.marginBottom == marginBottom &&
      other.marginLeft == marginLeft &&
      other.marginRight == marginRight &&
      other.headerMarginTop == headerMarginTop &&
      other.headerMarginBottom == headerMarginBottom &&
      other.headerMarginLeft == headerMarginLeft &&
      other.headerMarginRight == headerMarginRight &&
      other.footerMarginTop == footerMarginTop &&
      other.footerMarginBottom == footerMarginBottom &&
      other.footerMarginLeft == footerMarginLeft &&
      other.footerMarginRight == footerMarginRight &&
      other.headerFontSize == headerFontSize &&
      other.footerFontSize == footerFontSize &&
      other.fontWeightMode == fontWeightMode &&
      other.chineseConversion == chineseConversion &&
      other.titleHidden == titleHidden &&
      other.effectiveTitleMarginTop == effectiveTitleMarginTop &&
      other.effectiveTitleMarginBottom == effectiveTitleMarginBottom &&
      other.effectiveTitleFontSize == effectiveTitleFontSize;

  /// String form of [samePaginationLayoutAs] for cache signatures:
  /// two settings paginate identically iff their keys are equal.
  /// Integration (B group): the reader's pagination signature must
  /// include this key (plus chapter + content-box size) instead of
  /// hand-listing fields — a hand list silently goes stale when a
  /// layout field is added, which is exactly how 字重/简繁/标题边距
  /// would fail to re-paginate. Paint-only fields (palette, custom
  /// background, templates, info colours, title alignment except
  /// hidden) are deliberately absent.
  String get paginationLayoutKey => [
    font.id,
    fontSize,
    lineHeight,
    letterSpacing,
    paragraphSpacing,
    firstLineIndent,
    justify,
    showHeader,
    showFooter,
    showHeaderDivider,
    showFooterDivider,
    marginTop,
    marginBottom,
    marginLeft,
    marginRight,
    headerMarginTop,
    headerMarginBottom,
    headerMarginLeft,
    headerMarginRight,
    footerMarginTop,
    footerMarginBottom,
    footerMarginLeft,
    footerMarginRight,
    headerFontSize,
    footerFontSize,
    fontWeightMode.id,
    chineseConversion.id,
    titleHidden,
    effectiveTitleMarginTop,
    effectiveTitleMarginBottom,
    effectiveTitleFontSize,
  ].join('|');

  ReaderSettings copyWith({
    String? paletteId,
    String? fontId,
    double? fontSize,
    double? lineHeight,
    double? letterSpacing,
    double? paragraphSpacing,
    int? firstLineIndent,
    bool? justify,
    bool? showHeader,
    bool? showFooter,
    bool? showDividers,
    double? marginTop,
    double? marginBottom,
    double? marginLeft,
    double? marginRight,
    String? titleAlign,
    double? titleFontSize,
    PageTurnMode? pageTurnMode,
    ReaderBrightnessMode? brightnessMode,
    double? brightnessValue,
    bool? keepScreenOn,
    bool? volumeKeyTurn,
    int? autoTurnSeconds,
    int? sleepTimerMinutes,
    ReaderFontWeightMode? fontWeightMode,
    ChineseConversion? chineseConversion,
    List<CustomReaderFont>? customFonts,
    List<CustomReaderBackground>? customBackgrounds,
    String? customBackgroundId,
    bool? showHeaderDivider,
    bool? showFooterDivider,
    double? headerMarginTop,
    double? headerMarginBottom,
    double? headerMarginLeft,
    double? headerMarginRight,
    double? footerMarginTop,
    double? footerMarginBottom,
    double? footerMarginLeft,
    double? footerMarginRight,
    double? titleMarginTop,
    double? titleMarginBottom,
    String? headerLeft,
    String? headerCenter,
    String? headerRight,
    String? footerLeft,
    String? footerCenter,
    String? footerRight,
    double? headerFontSize,
    double? footerFontSize,
    int? infoTextColorArgb,
    int? infoDividerColorArgb,
    int? customPaletteColorArgb,
    bool? tocDescending,
    bool clearMargins = false,
    bool clearMarginTop = false,
    bool clearMarginBottom = false,
    bool clearMarginLeft = false,
    bool clearMarginRight = false,
    bool clearHeaderMarginLeft = false,
    bool clearHeaderMarginRight = false,
    bool clearFooterMarginLeft = false,
    bool clearFooterMarginRight = false,
    bool clearTitleMarginTop = false,
    bool clearTitleMarginBottom = false,
    bool clearTitleFontSize = false,
    bool clearCustomBackgroundId = false,
    bool clearTitleMargins = false,
    bool clearInfoTextColor = false,
    bool clearInfoDividerColor = false,
    bool clearCustomPaletteColor = false,
    bool clearHeaderSideMargins = false,
    bool clearFooterSideMargins = false,
  }) {
    // Divider sync: the legacy combined switch drives both sides;
    // a per-side switch recomputes the combined value.
    final nextHeaderDivider =
        showHeaderDivider ?? showDividers ?? this.showHeaderDivider;
    final nextFooterDivider =
        showFooterDivider ?? showDividers ?? this.showFooterDivider;
    // A custom background id that no longer has a record (deleted,
    // or a backup from a device that had it) clears itself.
    final nextBackgrounds = customBackgrounds ?? this.customBackgrounds;
    const defaults = ReaderSettings();
    var nextBackgroundId = clearCustomBackgroundId
        ? null
        : (customBackgroundId ?? this.customBackgroundId);
    if (nextBackgroundId != null &&
        !nextBackgrounds.any((b) => b.id == nextBackgroundId)) {
      nextBackgroundId = null;
    }
    return ReaderSettings(
      paletteId: normalizePaletteId(paletteId ?? this.paletteId),
      fontId: normalizeReaderFontId(fontId ?? this.fontId),
      fontSize: _finiteClamp(
        fontSize ?? this.fontSize,
        defaults.fontSize,
        minFontSize,
        maxFontSize,
      ),
      lineHeight: _finiteClamp(
        lineHeight ?? this.lineHeight,
        defaults.lineHeight,
        minLineHeight,
        maxLineHeight,
      ),
      letterSpacing: snapLetterSpacing(
        _finiteClamp(
          letterSpacing ?? this.letterSpacing,
          defaults.letterSpacing,
          minLetterSpacing,
          maxLetterSpacing,
        ),
      ),
      paragraphSpacing: _finiteClamp(
        paragraphSpacing ?? this.paragraphSpacing,
        defaults.paragraphSpacing,
        0.0,
        maxParagraphSpacing,
      ),
      firstLineIndent: _boundedInt(
        firstLineIndent ?? this.firstLineIndent,
        defaults.firstLineIndent,
        0,
        4,
      ),
      justify: justify ?? this.justify,
      showHeader: showHeader ?? this.showHeader,
      showFooter: showFooter ?? this.showFooter,
      showDividers: nextHeaderDivider && nextFooterDivider,
      marginTop: clearMargins || clearMarginTop
          ? null
          : _finiteOptionalClamp(
              marginTop ?? this.marginTop,
              0.0,
              maxBodyVerticalMargin,
            ),
      marginBottom: clearMargins || clearMarginBottom
          ? null
          : _finiteOptionalClamp(
              marginBottom ?? this.marginBottom,
              0.0,
              maxBodyVerticalMargin,
            ),
      marginLeft: clearMargins || clearMarginLeft
          ? null
          : _finiteOptionalClamp(marginLeft ?? this.marginLeft, 0.0, maxMargin),
      marginRight: clearMargins || clearMarginRight
          ? null
          : _finiteOptionalClamp(
              marginRight ?? this.marginRight,
              0.0,
              maxMargin,
            ),
      titleAlign:
          const ['left', 'center', 'hidden', 'right'].contains(titleAlign)
          ? titleAlign!
          : this.titleAlign,
      titleFontSize: clearTitleFontSize
          ? null
          : _finiteOptionalClamp(
              titleFontSize ?? this.titleFontSize,
              minTitleFontSize,
              maxTitleFontSize,
            ),
      pageTurnMode: pageTurnMode ?? this.pageTurnMode,
      brightnessMode: brightnessMode ?? this.brightnessMode,
      brightnessValue: _finiteClamp(
        brightnessValue ?? this.brightnessValue,
        defaults.brightnessValue,
        0.0,
        1.0,
      ),
      keepScreenOn: keepScreenOn ?? this.keepScreenOn,
      volumeKeyTurn: volumeKeyTurn ?? this.volumeKeyTurn,
      autoTurnSeconds: _boundedInt(
        autoTurnSeconds ?? this.autoTurnSeconds,
        defaults.autoTurnSeconds,
        0,
        maxAutoTurnSeconds,
      ),
      sleepTimerMinutes: 0,
      fontWeightMode: fontWeightMode ?? this.fontWeightMode,
      chineseConversion: chineseConversion ?? this.chineseConversion,
      customFonts: customFonts ?? this.customFonts,
      customBackgrounds: nextBackgrounds,
      customBackgroundId: nextBackgroundId,
      showHeaderDivider: nextHeaderDivider,
      showFooterDivider: nextFooterDivider,
      headerMarginTop: _finiteClamp(
        headerMarginTop ?? this.headerMarginTop,
        defaults.headerMarginTop,
        minEdgeMargin,
        maxMargin,
      ),
      headerMarginBottom: _finiteClamp(
        headerMarginBottom ?? this.headerMarginBottom,
        defaults.headerMarginBottom,
        0.0,
        maxMargin,
      ),
      headerMarginLeft: clearHeaderSideMargins || clearHeaderMarginLeft
          ? null
          : _finiteOptionalClamp(
              headerMarginLeft ?? this.headerMarginLeft,
              0.0,
              maxMargin,
            ),
      headerMarginRight: clearHeaderSideMargins || clearHeaderMarginRight
          ? null
          : _finiteOptionalClamp(
              headerMarginRight ?? this.headerMarginRight,
              0.0,
              maxMargin,
            ),
      footerMarginTop: _finiteClamp(
        footerMarginTop ?? this.footerMarginTop,
        defaults.footerMarginTop,
        0.0,
        maxMargin,
      ),
      footerMarginBottom: _finiteClamp(
        footerMarginBottom ?? this.footerMarginBottom,
        defaults.footerMarginBottom,
        minEdgeMargin,
        maxMargin,
      ),
      footerMarginLeft: clearFooterSideMargins || clearFooterMarginLeft
          ? null
          : _finiteOptionalClamp(
              footerMarginLeft ?? this.footerMarginLeft,
              0.0,
              maxMargin,
            ),
      footerMarginRight: clearFooterSideMargins || clearFooterMarginRight
          ? null
          : _finiteOptionalClamp(
              footerMarginRight ?? this.footerMarginRight,
              0.0,
              maxMargin,
            ),
      titleMarginTop: clearTitleMargins || clearTitleMarginTop
          ? null
          : _finiteOptionalClamp(
              titleMarginTop ?? this.titleMarginTop,
              0.0,
              maxTitleMargin,
            ),
      titleMarginBottom: clearTitleMargins || clearTitleMarginBottom
          ? null
          : _finiteOptionalClamp(
              titleMarginBottom ?? this.titleMarginBottom,
              0.0,
              maxTitleMargin,
            ),
      headerLeft: headerLeft ?? this.headerLeft,
      headerCenter: headerCenter ?? this.headerCenter,
      headerRight: headerRight ?? this.headerRight,
      footerLeft: footerLeft ?? this.footerLeft,
      footerCenter: footerCenter ?? this.footerCenter,
      footerRight: footerRight ?? this.footerRight,
      headerFontSize: _finiteClamp(
        headerFontSize ?? this.headerFontSize,
        defaults.headerFontSize,
        minInfoFontSize,
        maxInfoFontSize,
      ),
      footerFontSize: _finiteClamp(
        footerFontSize ?? this.footerFontSize,
        defaults.footerFontSize,
        minInfoFontSize,
        maxInfoFontSize,
      ),
      infoTextColorArgb: clearInfoTextColor
          ? null
          : _argbOrNull(infoTextColorArgb ?? this.infoTextColorArgb),
      infoDividerColorArgb: clearInfoDividerColor
          ? null
          : _argbOrNull(infoDividerColorArgb ?? this.infoDividerColorArgb),
      customPaletteColorArgb: clearCustomPaletteColor
          ? null
          : _argbOrNull(customPaletteColorArgb ?? this.customPaletteColorArgb),
      tocDescending: tocDescending ?? this.tocDescending,
    );
  }

  Map<String, dynamic> toJson() => {
    '_v': 3,
    'paletteId': paletteId,
    'fontId': fontId,
    'fontSize': fontSize,
    'lineHeight': lineHeight,
    'letterSpacing': letterSpacing,
    'paragraphSpacing': paragraphSpacing,
    'firstLineIndent': firstLineIndent,
    'justify': justify,
    'showHeader': showHeader,
    'showFooter': showFooter,
    'showDividers': showDividers,
    'marginTop': marginTop,
    'marginBottom': marginBottom,
    'marginLeft': marginLeft,
    'marginRight': marginRight,
    'titleAlign': titleAlign,
    'titleFontSize': titleFontSize,
    'pageTurnMode': pageTurnMode.id,
    'brightnessMode': brightnessMode.id,
    'brightnessValue': brightnessValue,
    'keepScreenOn': keepScreenOn,
    'volumeKeyTurn': volumeKeyTurn,
    'autoTurnSeconds': autoTurnSeconds,
    'sleepTimerMinutes': 0,
    // 1.0.10 interface-panel fields.
    'fontWeightMode': fontWeightMode.id,
    'chineseConversion': chineseConversion.id,
    'customFonts': [for (final f in customFonts) f.toJson()],
    'customBackgrounds': [for (final b in customBackgrounds) b.toJson()],
    'customBackgroundId': customBackgroundId,
    'showHeaderDivider': showHeaderDivider,
    'showFooterDivider': showFooterDivider,
    'headerMarginTop': headerMarginTop,
    'headerMarginBottom': headerMarginBottom,
    'headerMarginLeft': headerMarginLeft,
    'headerMarginRight': headerMarginRight,
    'footerMarginTop': footerMarginTop,
    'footerMarginBottom': footerMarginBottom,
    'footerMarginLeft': footerMarginLeft,
    'footerMarginRight': footerMarginRight,
    'titleMarginTop': titleMarginTop,
    'titleMarginBottom': titleMarginBottom,
    'headerLeft': headerLeft,
    'headerCenter': headerCenter,
    'headerRight': headerRight,
    'footerLeft': footerLeft,
    'footerCenter': footerCenter,
    'footerRight': footerRight,
    'headerFontSize': headerFontSize,
    'footerFontSize': footerFontSize,
    'infoTextColorArgb': infoTextColorArgb,
    'infoDividerColorArgb': infoDividerColorArgb,
    'customPaletteColorArgb': customPaletteColorArgb,
    'tocDescending': tocDescending,
  };

  factory ReaderSettings.fromJson(Map<String, dynamic> json) {
    const defaults = ReaderSettings();
    final legacy = json['_v'] == null;
    double? numOrNull(Object? v) {
      if (v is! num) return null;
      final d = v.toDouble();
      return d.isFinite ? d : null;
    }

    double numOr(Object? v, double fallback) {
      final d = numOrNull(v);
      return d ?? fallback;
    }

    bool boolOr(Object? v, bool fallback) => v is bool ? v : fallback;
    String stringOr(Object? v, String fallback) => v is String ? v : fallback;
    // Pre-1.0.10 backups only carry the combined divider switch;
    // it seeds both per-side switches.
    final legacyDividers = boolOr(json['showDividers'], defaults.showDividers);
    final customFonts = <CustomReaderFont>[
      if (json['customFonts'] is List)
        for (final raw in json['customFonts'] as List)
          ?CustomReaderFont.fromJson(raw),
    ];
    final customBackgrounds = <CustomReaderBackground>[
      if (json['customBackgrounds'] is List)
        for (final raw in json['customBackgrounds'] as List)
          ?CustomReaderBackground.fromJson(raw),
    ];
    // batch237: header/footer font defaults used to differ
    // (11/10) and were persisted as explicit values, so raising
    // the defaults to 12/12 never reached existing installs.
    // Migrate exactly that old default pair; any other saved
    // sizes are explicit choices and stay untouched.
    final savedHeaderFontSize = numOr(
      json['headerFontSize'],
      defaults.headerFontSize,
    );
    final savedFooterFontSize = numOr(
      json['footerFontSize'],
      defaults.footerFontSize,
    );
    final oldInfoFontDefaults =
        savedHeaderFontSize == 11 && savedFooterFontSize == 10;
    return ReaderSettings(
      // 'ink' （墨夜， removed) and unknown ids degrade to 素白.
      paletteId: normalizePaletteId(
        json['paletteId'] is String ? json['paletteId'] as String : null,
      ),
      fontId: normalizeReaderFontId(
        json['fontId'] is String ? json['fontId'] as String : null,
      ),
      fontSize: numOr(json['fontSize'], defaults.fontSize),
      lineHeight: numOr(json['lineHeight'], defaults.lineHeight),
      letterSpacing: snapLetterSpacing(
        numOr(json['letterSpacing'], defaults.letterSpacing),
      ),
      // v1 silently defaulted to 0.42em gaps, which made the last line sit at
      // a different height on nearly every page. Migrate old saved settings
      // to the line-grid default; a later explicit choice still persists.
      paragraphSpacing: legacy
          ? defaults.paragraphSpacing
          : numOr(json['paragraphSpacing'], defaults.paragraphSpacing),
      firstLineIndent: _boundedInt(
        json['firstLineIndent'],
        defaults.firstLineIndent,
        0,
        4,
      ),
      justify: boolOr(json['justify'], defaults.justify),
      showHeader: boolOr(json['showHeader'], defaults.showHeader),
      showFooter: boolOr(json['showFooter'], defaults.showFooter),
      showDividers: legacyDividers,
      marginTop: numOrNull(json['marginTop']),
      marginBottom: numOrNull(json['marginBottom']),
      marginLeft: numOrNull(json['marginLeft']),
      marginRight: numOrNull(json['marginRight']),
      titleAlign:
          const [
            'left',
            'center',
            'hidden',
            'right',
          ].contains(json['titleAlign'])
          ? json['titleAlign'] as String
          : defaults.titleAlign,
      titleFontSize: numOrNull(json['titleFontSize']),
      // No pageTurnMode, or a removed style's id: degrade to 滑动.
      pageTurnMode: PageTurnMode.fromId(
        json['pageTurnMode'] is String ? json['pageTurnMode'] as String : null,
      ),
      // 1.0.9/1.0.10 fields: absent in old backups, and a
      // wrong-typed value (hand-edited or from a newer version)
      // degrades per-field to the default instead of failing the
      // whole settings decode. Ranges are clamped by copyWith().
      brightnessMode: ReaderBrightnessMode.fromId(
        json['brightnessMode'] is String
            ? json['brightnessMode'] as String
            : null,
      ),
      brightnessValue: numOr(json['brightnessValue'], defaults.brightnessValue),
      keepScreenOn: boolOr(json['keepScreenOn'], defaults.keepScreenOn),
      volumeKeyTurn: boolOr(json['volumeKeyTurn'], defaults.volumeKeyTurn),
      autoTurnSeconds: _boundedInt(
        json['autoTurnSeconds'],
        defaults.autoTurnSeconds,
        0,
        maxAutoTurnSeconds,
      ),
      sleepTimerMinutes: 0,
      fontWeightMode: ReaderFontWeightMode.fromId(
        json['fontWeightMode'] is String
            ? json['fontWeightMode'] as String
            : null,
      ),
      chineseConversion: ChineseConversion.fromId(
        json['chineseConversion'] is String
            ? json['chineseConversion'] as String
            : null,
      ),
      customFonts: customFonts,
      customBackgrounds: customBackgrounds,
      customBackgroundId: json['customBackgroundId'] is String
          ? json['customBackgroundId'] as String
          : null,
      showHeaderDivider: boolOr(json['showHeaderDivider'], legacyDividers),
      showFooterDivider: boolOr(json['showFooterDivider'], legacyDividers),
      headerMarginTop: numOr(json['headerMarginTop'], defaults.headerMarginTop),
      headerMarginBottom: numOr(
        json['headerMarginBottom'],
        defaults.headerMarginBottom,
      ),
      headerMarginLeft: numOrNull(json['headerMarginLeft']),
      headerMarginRight: numOrNull(json['headerMarginRight']),
      footerMarginTop: numOr(json['footerMarginTop'], defaults.footerMarginTop),
      footerMarginBottom: numOr(
        json['footerMarginBottom'],
        defaults.footerMarginBottom,
      ),
      footerMarginLeft: numOrNull(json['footerMarginLeft']),
      footerMarginRight: numOrNull(json['footerMarginRight']),
      titleMarginTop: numOrNull(json['titleMarginTop']),
      titleMarginBottom: numOrNull(json['titleMarginBottom']),
      headerLeft: stringOr(json['headerLeft'], defaults.headerLeft),
      headerCenter: stringOr(json['headerCenter'], defaults.headerCenter),
      headerRight: stringOr(json['headerRight'], defaults.headerRight),
      footerLeft: stringOr(json['footerLeft'], defaults.footerLeft),
      footerCenter: stringOr(json['footerCenter'], defaults.footerCenter),
      footerRight: stringOr(json['footerRight'], defaults.footerRight),
      headerFontSize: oldInfoFontDefaults
          ? defaults.headerFontSize
          : savedHeaderFontSize,
      footerFontSize: oldInfoFontDefaults
          ? defaults.footerFontSize
          : savedFooterFontSize,
      infoTextColorArgb: _argbOrNull(json['infoTextColorArgb']),
      infoDividerColorArgb: _argbOrNull(json['infoDividerColorArgb']),
      customPaletteColorArgb: _argbOrNull(json['customPaletteColorArgb']),
      tocDescending: boolOr(json['tocDescending'], defaults.tocDescending),
    ).copyWith();
  }

  String encode() => jsonEncode(toJson());

  static ReaderSettings decode(String? encoded) {
    if (encoded == null || encoded.isEmpty) return const ReaderSettings();
    try {
      final raw = jsonDecode(encoded);
      if (raw is Map<String, dynamic>) return ReaderSettings.fromJson(raw);
      if (raw is Map) {
        return ReaderSettings.fromJson(Map<String, dynamic>.from(raw));
      }
    } catch (_) {
      // Corrupt preferences should never stop someone from reading.
    }
    return const ReaderSettings();
  }

  @override
  bool operator ==(Object other) {
    return other is ReaderSettings &&
        other.paletteId == paletteId &&
        other.fontId == fontId &&
        other.fontSize == fontSize &&
        other.lineHeight == lineHeight &&
        other.letterSpacing == letterSpacing &&
        other.paragraphSpacing == paragraphSpacing &&
        other.firstLineIndent == firstLineIndent &&
        other.justify == justify &&
        other.showHeader == showHeader &&
        other.showFooter == showFooter &&
        other.showDividers == showDividers &&
        other.marginTop == marginTop &&
        other.marginBottom == marginBottom &&
        other.marginLeft == marginLeft &&
        other.marginRight == marginRight &&
        other.titleAlign == titleAlign &&
        other.titleFontSize == titleFontSize &&
        other.pageTurnMode == pageTurnMode &&
        other.brightnessMode == brightnessMode &&
        other.brightnessValue == brightnessValue &&
        other.keepScreenOn == keepScreenOn &&
        other.volumeKeyTurn == volumeKeyTurn &&
        other.autoTurnSeconds == autoTurnSeconds &&
        other.sleepTimerMinutes == sleepTimerMinutes &&
        other.fontWeightMode == fontWeightMode &&
        other.chineseConversion == chineseConversion &&
        _listEquals(other.customFonts, customFonts) &&
        _listEquals(other.customBackgrounds, customBackgrounds) &&
        other.customBackgroundId == customBackgroundId &&
        other.showHeaderDivider == showHeaderDivider &&
        other.showFooterDivider == showFooterDivider &&
        other.headerMarginTop == headerMarginTop &&
        other.headerMarginBottom == headerMarginBottom &&
        other.headerMarginLeft == headerMarginLeft &&
        other.headerMarginRight == headerMarginRight &&
        other.footerMarginTop == footerMarginTop &&
        other.footerMarginBottom == footerMarginBottom &&
        other.footerMarginLeft == footerMarginLeft &&
        other.footerMarginRight == footerMarginRight &&
        other.titleMarginTop == titleMarginTop &&
        other.titleMarginBottom == titleMarginBottom &&
        other.headerLeft == headerLeft &&
        other.headerCenter == headerCenter &&
        other.headerRight == headerRight &&
        other.footerLeft == footerLeft &&
        other.footerCenter == footerCenter &&
        other.footerRight == footerRight &&
        other.headerFontSize == headerFontSize &&
        other.footerFontSize == footerFontSize &&
        other.infoTextColorArgb == infoTextColorArgb &&
        other.infoDividerColorArgb == infoDividerColorArgb &&
        other.customPaletteColorArgb == customPaletteColorArgb &&
        other.tocDescending == tocDescending;
  }

  static bool _listEquals<T>(List<T> a, List<T> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hashAll([
    paletteId,
    fontId,
    fontSize,
    lineHeight,
    letterSpacing,
    paragraphSpacing,
    firstLineIndent,
    justify,
    showHeader,
    showFooter,
    showDividers,
    marginTop,
    marginBottom,
    marginLeft,
    marginRight,
    titleAlign,
    titleFontSize,
    pageTurnMode,
    brightnessMode,
    brightnessValue,
    keepScreenOn,
    volumeKeyTurn,
    autoTurnSeconds,
    sleepTimerMinutes,
    fontWeightMode,
    chineseConversion,
    Object.hashAll(customFonts),
    Object.hashAll(customBackgrounds),
    customBackgroundId,
    showHeaderDivider,
    showFooterDivider,
    headerMarginTop,
    headerMarginBottom,
    headerMarginLeft,
    headerMarginRight,
    footerMarginTop,
    footerMarginBottom,
    footerMarginLeft,
    footerMarginRight,
    titleMarginTop,
    titleMarginBottom,
    headerLeft,
    headerCenter,
    headerRight,
    footerLeft,
    footerCenter,
    footerRight,
    headerFontSize,
    footerFontSize,
    infoTextColorArgb,
    infoDividerColorArgb,
    customPaletteColorArgb,
    tocDescending,
  ]);
}
