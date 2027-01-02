import 'dart:convert';
import 'dart:math' as math;

/// The normalized content model shared by local importers and the reader.
///
/// TXT and EPUB content both end up as a list of these blocks. Keeping the
/// reader independent from raw HTML makes typography, pagination and theming
/// deterministic on every platform.
///
/// Rich-text extension (EPUB rendering upgrade): a block still carries one
/// plain [ContentBlock.text] string — pagination, progress anchors, search
/// and word counts keep working on exactly the offsets they always used —
/// plus optional presentation data layered on top:
///
/// * [ContentBlock.spans]: styled ranges over `text` (colour, highlight,
///   bold/italic/underline/strike, sub/superscript, relative size, links).
/// * Block-level style: [ContentBlock.colorArgb] /
///   [ContentBlock.backgroundArgb] / [ContentBlock.borderColorArgb] (the
///   "colour box" case), [ContentBlock.align],
///   [ContentBlock.firstLineIndentEm], [ContentBlock.fontScale].
/// * Structure hints that reuse [BlockType.paragraph] so older readers
///   degrade to readable plain text instead of failing: list items carry
///   [ContentBlock.listKind]/[ContentBlock.listMarker]/…, a table is one
///   paragraph block whose `text` is tab/newline-joined cells and whose
///   [ContentBlock.tableRows] holds the real grid.
/// * SVG is an [BlockType.image] block: a `.svg` file entry arrives through
///   the normal asset pipeline with [ContentBlock.imageMimeType] set to
///   `image/svg+xml`; inline `<svg>` markup (sanitised by the importer) is
///   carried in [ContentBlock.svgText] with no asset id.
///
/// Colours are 32-bit ARGB ints (`0xAARRGGBB`, the same layout Flutter's
/// `Color(int)` takes) so this file stays free of Flutter imports; the
/// reader wraps them in `Color(...)` and decides how they adapt to the
/// reading theme (e.g. dark-mode remapping is a rendering decision, the
/// data keeps the publisher's colour verbatim).
///
/// JSON compatibility: every new field is optional and omitted when it
/// holds its default, so a plain block serialises byte-identically to the
/// original format (`{"t":"paragraph","x":"…"}`) and old stored books
/// decode with sensible defaults. Unknown block types (written by a newer
/// build) decode as paragraphs instead of throwing away the chapter.
enum BlockType { paragraph, heading, image, divider, quote }

const _copyUnset = Object();

/// Block alignment requested by the source. `null` on a block means "no
/// source opinion" — the reader applies its own defaults (settings-driven
/// justify/indent for paragraphs, centred divider, …).
enum ContentTextAlign { start, center, end, justify }

enum ListKind { unordered, ordered }

/// Style of one inline run. All fields default to "inherit the block /
/// reader style", so [isPlain] runs need no span at all.
/// One CSS shadow, in em relative to the run's font size.
/// Kept transport-safe: the content model never imports Flutter.
class CssShadow {
  const CssShadow({
    required this.dxEm,
    required this.dyEm,
    this.blurEm = 0,
    this.spreadEm = 0,
    this.colorArgb = 0xFF000000,
  });

  final double dxEm;
  final double dyEm;
  final double blurEm;
  final double spreadEm;
  final int colorArgb;

  List<Object> toJson() => [dxEm, dyEm, blurEm, spreadEm, colorArgb];

  factory CssShadow.fromJson(Object? raw) {
    final a = raw is List ? raw : const <Object>[];
    double n(int i) => a.length > i ? _asDouble(a[i]) ?? 0 : 0;
    return CssShadow(
      dxEm: n(0),
      dyEm: n(1),
      blurEm: n(2),
      spreadEm: n(3),
      colorArgb: a.length > 4 ? _asInt(a[4]) ?? 0xFF000000 : 0xFF000000,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is CssShadow &&
      other.dxEm == dxEm &&
      other.dyEm == dyEm &&
      other.blurEm == blurEm &&
      other.spreadEm == spreadEm &&
      other.colorArgb == colorArgb;

  @override
  int get hashCode => Object.hash(dxEm, dyEm, blurEm, spreadEm, colorArgb);

  @override
  String toString() =>
      'CssShadow($dxEm,$dyEm,$blurEm,$spreadEm,#${colorArgb.toRadixString(16)})';
}

bool _sameCssShadowList(List<CssShadow>? a, List<CssShadow>? b) {
  if (identical(a, b)) return true;
  if (a == null || b == null || a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

List<CssShadow>? _decodeCssShadows(Object? raw) {
  if (raw is! List) return null;
  return List<CssShadow>.unmodifiable(raw.map(CssShadow.fromJson));
}

/// An image that sits inside a text run without splitting the paragraph.
/// The character at the run is U+FFFC; [widthFraction] is the publisher's
/// width against the nominal 24em text column (same scale as block images).
class InlineImageData {
  const InlineImageData({
    this.assetId,
    this.svgText,
    this.imageMimeType,
    this.alt,
    this.widthFraction,
    this.aspectRatio,
    this.marginLeftEm,
    this.marginRightEm,
  });

  final int? assetId;
  final String? svgText;
  final String? imageMimeType;
  final String? alt;
  final double? widthFraction;
  final double? aspectRatio;

  /// Inline replaced-element margins, in em of the run. Negative left
  /// margins are used by chat avatars to hang outside the text column; they
  /// still occupy layout space (the advance shrinks, the artwork does not).
  final double? marginLeftEm;
  final double? marginRightEm;

  bool get isRenderable => assetId != null || svgText != null;

  Map<String, dynamic> toJson() => {
    if (assetId != null) 'a': assetId,
    if (svgText != null) 's': svgText,
    if (imageMimeType != null) 'm': imageMimeType,
    if (alt != null) 't': alt,
    if (widthFraction != null) 'w': widthFraction,
    if (aspectRatio != null) 'r': aspectRatio,
    if (marginLeftEm != null) 'ml': marginLeftEm,
    if (marginRightEm != null) 'mr': marginRightEm,
  };

  factory InlineImageData.fromJson(Map<String, dynamic> json) =>
      InlineImageData(
        assetId: _asInt(json['a']),
        svgText: json['s'] as String?,
        imageMimeType: json['m'] as String?,
        alt: json['t'] as String?,
        widthFraction: _asDouble(json['w']),
        aspectRatio: _asDouble(json['r']),
        marginLeftEm: _asDouble(json['ml']),
        marginRightEm: _asDouble(json['mr']),
      );

  @override
  bool operator ==(Object other) =>
      other is InlineImageData &&
      other.assetId == assetId &&
      other.svgText == svgText &&
      other.imageMimeType == imageMimeType &&
      other.alt == alt &&
      other.widthFraction == widthFraction &&
      other.aspectRatio == aspectRatio &&
      other.marginLeftEm == marginLeftEm &&
      other.marginRightEm == marginRightEm;

  @override
  int get hashCode => Object.hashAll([
    assetId,
    svgText,
    imageMimeType,
    alt,
    widthFraction,
    aspectRatio,
    marginLeftEm,
    marginRightEm,
  ]);
}

class InlineStyle {
  const InlineStyle({
    this.colorArgb,
    this.backgroundArgb,
    this.underlineArgb,
    this.bold = false,
    this.italic = false,
    this.underline = false,
    this.strikethrough = false,
    this.monospace = false,
    this.fontScale,
    this.baselineShift = 0,
    this.linkHref,
    this.linkKind,
    this.fontFamily,
    this.letterSpacingEm,
    this.rubyText,
    this.verticalAlign,
    this.textShadows,
    this.boxShadows,
    this.inlineImage,
    this.darkColorArgb,
    this.darkBackgroundArgb,
  });

  /// Foreground colour override, ARGB. Null inherits the block colour.
  final int? colorArgb;

  /// Highlight colour behind this run only, ARGB.
  final int? backgroundArgb;

  /// Saved-highlight underline colour (1.0.4: 划线 is a real line
  /// under the text, not a background block). Render-only, set by
  /// highlight merging; never serialised into stored blocks.
  final int? underlineArgb;
  final bool bold;
  final bool italic;
  final bool underline;
  final bool strikethrough;
  final bool monospace;

  /// Size relative to the block's font size (1.0 = same). Null = 1.0.
  /// Importers clamp this to a readable range.
  final double? fontScale;

  /// -1 = subscript, +1 = superscript, 0 = normal baseline. The reader is
  /// expected to also shrink the run (conventionally ~0.72×) unless
  /// [fontScale] already says otherwise.
  final int baselineShift;

  /// Link target. External URLs are verbatim; internal EPUB references
  /// are resolved by the importer to a container path plus fragment
  /// (`OEBPS/ch2.xhtml#note1`), or a bare `#note1` for same-document
  /// links. The renderer maps the path to a chapter via each chapter's
  /// locator, then finds [ContentBlock.anchorId] inside it.
  final String? linkHref;

  /// `footnote` (noteref/endnote reference: show the note, offer return),
  /// `internal` (jump within the book) or `external`. Null when not a link.
  final String? linkKind;

  /// Requested font family name (embedded @font-face family or a named
  /// system font). Null = reader font. Registration/fallback is the
  /// renderer's job; see ParsedBook fonts.
  final String? fontFamily;

  /// Extra letter spacing in em.
  final double? letterSpacingEm;

  /// Ruby annotation (furigana/pinyin) for this run, from `<rt>`.
  /// Renderers without ruby layout degrade to base text only, never
  /// dropping the base text.
  final String? rubyText;

  /// CSS vertical-align keyword for this run (middle/top/bottom/text-top/
  /// text-bottom). super/sub continue to use [baselineShift].
  final String? verticalAlign;

  /// CSS text-shadow list. An empty list explicitly clears an inherited
  /// shadow (the source's `none`).
  final List<CssShadow>? textShadows;

  /// CSS box-shadow list on an inline run (carried through to its block).
  final List<CssShadow>? boxShadows;

  /// Present on the U+FFFC placeholder run for an inline image.
  final InlineImageData? inlineImage;
  final int? darkColorArgb;
  final int? darkBackgroundArgb;

  bool get isPlain =>
      colorArgb == null &&
      backgroundArgb == null &&
      underlineArgb == null &&
      !bold &&
      !italic &&
      !underline &&
      !strikethrough &&
      !monospace &&
      (fontScale == null || fontScale == 1.0) &&
      baselineShift == 0 &&
      linkHref == null &&
      fontFamily == null &&
      letterSpacingEm == null &&
      rubyText == null &&
      verticalAlign == null &&
      (textShadows == null || textShadows!.isEmpty) &&
      (boxShadows == null || boxShadows!.isEmpty) &&
      inlineImage == null &&
      darkColorArgb == null &&
      darkBackgroundArgb == null;

  InlineStyle copyWith({
    int? colorArgb,
    int? backgroundArgb,
    int? underlineArgb,
    bool? bold,
    bool? italic,
    bool? underline,
    bool? strikethrough,
    bool? monospace,
    double? fontScale,
    int? baselineShift,
    String? linkHref,
    String? linkKind,
    String? fontFamily,
    double? letterSpacingEm,
    String? rubyText,
    String? verticalAlign,
    List<CssShadow>? textShadows,
    List<CssShadow>? boxShadows,
    InlineImageData? inlineImage,
    int? darkColorArgb,
    int? darkBackgroundArgb,
  }) {
    return InlineStyle(
      colorArgb: colorArgb ?? this.colorArgb,
      backgroundArgb: backgroundArgb ?? this.backgroundArgb,
      underlineArgb: underlineArgb ?? this.underlineArgb,
      bold: bold ?? this.bold,
      italic: italic ?? this.italic,
      underline: underline ?? this.underline,
      strikethrough: strikethrough ?? this.strikethrough,
      monospace: monospace ?? this.monospace,
      fontScale: fontScale ?? this.fontScale,
      baselineShift: baselineShift ?? this.baselineShift,
      linkHref: linkHref ?? this.linkHref,
      linkKind: linkKind ?? this.linkKind,
      fontFamily: fontFamily ?? this.fontFamily,
      letterSpacingEm: letterSpacingEm ?? this.letterSpacingEm,
      rubyText: rubyText ?? this.rubyText,
      verticalAlign: verticalAlign ?? this.verticalAlign,
      textShadows: textShadows ?? this.textShadows,
      boxShadows: boxShadows ?? this.boxShadows,
      inlineImage: inlineImage ?? this.inlineImage,
      darkColorArgb: darkColorArgb ?? this.darkColorArgb,
      darkBackgroundArgb: darkBackgroundArgb ?? this.darkBackgroundArgb,
    );
  }

  // Compact JSON: flags bitmask 1=bold 2=italic 4=underline 8=strike
  // 16=monospace; c=colour g=background z=fontScale v=baseline h=href.
  Map<String, dynamic> toJson() {
    final flags =
        (bold ? 1 : 0) |
        (italic ? 2 : 0) |
        (underline ? 4 : 0) |
        (strikethrough ? 8 : 0) |
        (monospace ? 16 : 0);
    return {
      if (colorArgb != null) 'c': colorArgb,
      if (backgroundArgb != null) 'g': backgroundArgb,
      if (flags != 0) 'f': flags,
      if (fontScale != null && fontScale != 1.0) 'z': fontScale,
      if (baselineShift != 0) 'v': baselineShift,
      if (linkHref != null) 'h': linkHref,
      if (linkKind != null) 'lk': linkKind,
      if (fontFamily != null) 'ff': fontFamily,
      if (letterSpacingEm != null) 'ls': letterSpacingEm,
      if (rubyText != null) 'rb': rubyText,
      if (verticalAlign != null) 'va': verticalAlign,
      if (textShadows != null && textShadows!.isNotEmpty)
        'ts': textShadows!.map((s) => s.toJson()).toList(),
      if (boxShadows != null && boxShadows!.isNotEmpty)
        'bs': boxShadows!.map((s) => s.toJson()).toList(),
      if (inlineImage != null) 'ii': inlineImage!.toJson(),
      if (darkColorArgb != null) 'dc': darkColorArgb,
      if (darkBackgroundArgb != null) 'dg': darkBackgroundArgb,
    };
  }

  factory InlineStyle.fromJson(Map<String, dynamic> json) {
    final flags = _asInt(json['f']) ?? 0;
    return InlineStyle(
      colorArgb: _asInt(json['c']),
      backgroundArgb: _asInt(json['g']),
      bold: flags & 1 != 0,
      italic: flags & 2 != 0,
      underline: flags & 4 != 0,
      strikethrough: flags & 8 != 0,
      monospace: flags & 16 != 0,
      fontScale: _asDouble(json['z']),
      baselineShift: (_asInt(json['v']) ?? 0).clamp(-1, 1),
      linkHref: json['h'] as String?,
      linkKind: json['lk'] as String?,
      fontFamily: json['ff'] as String?,
      letterSpacingEm: _asDouble(json['ls']),
      rubyText: json['rb'] as String?,
      verticalAlign: json['va'] as String?,
      textShadows: _decodeCssShadows(json['ts']),
      boxShadows: _decodeCssShadows(json['bs']),
      darkColorArgb: _asInt(json['dc']),
      darkBackgroundArgb: _asInt(json['dg']),
      inlineImage: json['ii'] is Map
          ? InlineImageData.fromJson(
              Map<String, dynamic>.from(json['ii'] as Map),
            )
          : null,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is InlineStyle &&
      other.colorArgb == colorArgb &&
      other.backgroundArgb == backgroundArgb &&
      other.underlineArgb == underlineArgb &&
      other.bold == bold &&
      other.italic == italic &&
      other.underline == underline &&
      other.strikethrough == strikethrough &&
      other.monospace == monospace &&
      other.fontScale == fontScale &&
      other.baselineShift == baselineShift &&
      other.linkHref == linkHref &&
      other.linkKind == linkKind &&
      other.fontFamily == fontFamily &&
      other.letterSpacingEm == letterSpacingEm &&
      other.rubyText == rubyText &&
      other.verticalAlign == verticalAlign &&
      _sameCssShadowList(other.textShadows, textShadows) &&
      _sameCssShadowList(other.boxShadows, boxShadows) &&
      other.inlineImage == inlineImage &&
      other.darkColorArgb == darkColorArgb &&
      other.darkBackgroundArgb == darkBackgroundArgb;

  @override
  int get hashCode => Object.hashAll([
    colorArgb,
    backgroundArgb,
    underlineArgb,
    bold,
    italic,
    underline,
    strikethrough,
    monospace,
    fontScale,
    baselineShift,
    linkHref,
    linkKind,
    fontFamily,
    letterSpacingEm,
    rubyText,
    verticalAlign,
    Object.hashAll(textShadows ?? const []),
    Object.hashAll(boxShadows ?? const []),
    inlineImage,
    darkColorArgb,
    darkBackgroundArgb,
  ]);

  @override
  String toString() => 'InlineStyle(${toJson()})';
}

/// A styled range of [ContentBlock.text]: UTF-16 offsets, half-open
/// `[start, end)`, the same offset space pagination fragments use.
class InlineSpanData {
  const InlineSpanData({
    required this.start,
    required this.end,
    required this.style,
  });

  final int start;
  final int end;
  final InlineStyle style;

  /// This span clipped to `[rangeStart, rangeEnd)`, or null when it does
  /// not intersect — what the reader needs to style one page fragment.
  InlineSpanData? clippedTo(int rangeStart, int rangeEnd) {
    final s = start < rangeStart ? rangeStart : start;
    final e = end > rangeEnd ? rangeEnd : end;
    if (e <= s) return null;
    return InlineSpanData(start: s, end: e, style: style);
  }

  Map<String, dynamic> toJson() => {'b': start, 'e': end, ...style.toJson()};

  factory InlineSpanData.fromJson(Map<String, dynamic> json) {
    return InlineSpanData(
      start: _asInt(json['b']) ?? 0,
      end: _asInt(json['e']) ?? 0,
      style: InlineStyle.fromJson(json),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is InlineSpanData &&
      other.start == start &&
      other.end == end &&
      other.style == style;

  @override
  int get hashCode => Object.hash(start, end, style);

  @override
  String toString() => 'InlineSpanData($start..$end, $style)';
}

/// One table cell. [spans] offsets are into this cell's [text].
class TableCellData {
  const TableCellData({
    required this.text,
    this.spans = const [],
    this.header = false,
    this.colSpan = 1,
    this.rowSpan = 1,
    this.align,
    this.colorArgb,
    this.backgroundArgb,
    this.fontScale,
    this.widthFraction,
    this.verticalAlign,
    this.paddingHorizontalEm,
    this.paddingVerticalEm,
    this.fontFamily,
  });

  final String text;
  final List<InlineSpanData> spans;

  /// `<th>` cell: header emphasis (bold/centred by default in renderers).
  final bool header;
  final int colSpan;
  final int rowSpan;
  final ContentTextAlign? align;
  final int? colorArgb;
  final int? backgroundArgb;

  /// Cell font size relative to the table's. Null = 1.0.
  final double? fontScale;

  /// Declared column width as a fraction of table width
  /// (`<col style="width:30%">` / cell width), null = auto.
  final double? widthFraction;

  /// `top`/`middle`/`bottom` from CSS vertical-align (1.0.33:
  /// null = middle, the HTML table default; the parser stores
  /// explicit top/bottom/middle, old books with null render
  /// middle exactly as the painter always did).
  final String? verticalAlign;

  /// Declared cell padding in em (CSS td/th padding, 1.0.33),
  /// relative to the reader base size like box padding. Null =
  /// renderer default. Scaled with the whole-table shrink.
  final double? paddingHorizontalEm;
  final double? paddingVerticalEm;

  /// Cell font family (CSS th{font-family:ht}, 1.0.33). Null =
  /// table/block family.
  final String? fontFamily;

  Map<String, dynamic> toJson() => {
    if (text.isNotEmpty) 'x': text,
    if (spans.isNotEmpty) 's': spans.map((s) => s.toJson()).toList(),
    if (header) 'th': true,
    if (colSpan != 1) 'cs': colSpan,
    if (rowSpan != 1) 'rs': rowSpan,
    if (align != null) 'al': align!.name,
    if (colorArgb != null) 'c': colorArgb,
    if (backgroundArgb != null) 'g': backgroundArgb,
    if (fontScale != null && fontScale != 1.0) 'z': fontScale,
    if (widthFraction != null) 'wf': widthFraction,
    if (verticalAlign != null) 'va': verticalAlign,
    if (paddingHorizontalEm != null) 'ph': paddingHorizontalEm,
    if (paddingVerticalEm != null) 'pv': paddingVerticalEm,
    if (fontFamily != null) 'ff': fontFamily,
  };

  factory TableCellData.fromJson(Map<String, dynamic> json) {
    return TableCellData(
      text: (json['x'] as String?) ?? '',
      spans: _decodeSpans(json['s']),
      header: json['th'] == true,
      colSpan: (_asInt(json['cs']) ?? 1).clamp(1, 64),
      rowSpan: (_asInt(json['rs']) ?? 1).clamp(1, 256),
      align: _alignFromName(json['al']),
      colorArgb: _asInt(json['c']),
      backgroundArgb: _asInt(json['g']),
      fontScale: _asDouble(json['z']),
      widthFraction: _asDouble(json['wf']),
      verticalAlign: json['va'] as String?,
      paddingHorizontalEm: _asDouble(json['ph']),
      paddingVerticalEm: _asDouble(json['pv']),
      fontFamily: json['ff'] as String?,
    );
  }

  @override
  String toString() => 'TableCellData($text)';
}

class TableRowData {
  const TableRowData(this.cells, {this.header = false});

  final List<TableCellData> cells;

  /// Row came from `<thead>`: renderers splitting a table across pages
  /// should repeat header rows.
  final bool header;

  Map<String, dynamic> toJson() => {
    'c': cells.map((c) => c.toJson()).toList(),
    if (header) 'h': true,
  };

  factory TableRowData.fromJson(Map<String, dynamic> json) {
    final raw = json['c'];
    return TableRowData(
      header: json['h'] == true,
      raw is List
          ? raw
                .whereType<Map>()
                .map(
                  (e) => TableCellData.fromJson(Map<String, dynamic>.from(e)),
                )
                .toList(growable: false)
          : const [],
    );
  }
}

/// One physical side of a CSS border. Null entries inside
/// [ContentBlock.borderSides] mean that side has no border; an explicit
/// CSS `none` is stored as [style] == 'none' so it can cancel an inherited
/// edge. Colours are ARGB like the legacy uniform border fields.
class BlockBorderSide {
  const BlockBorderSide({this.colorArgb, this.widthEm, this.style});

  final int? colorArgb;
  final double? widthEm;
  final String? style;

  bool get isVisible =>
      style != 'none' && colorArgb != null && (widthEm == null || widthEm! > 0);

  Map<String, dynamic> toJson() => {
    if (colorArgb != null) 'c': colorArgb,
    if (widthEm != null) 'w': widthEm,
    if (style != null) 's': style,
  };

  factory BlockBorderSide.fromJson(Map<String, dynamic> json) =>
      BlockBorderSide(
        colorArgb: _asInt(json['c']),
        widthEm: _asDouble(json['w'])?.clamp(0.0, 1.0),
        style: json['s'] as String?,
      );
}

/// CSS flex container membership stamped on every block produced by a
/// flex item (EPUB flex subset): direction row/column, justify/align
/// keywords, gap in em, container height as page fraction and/or em,
/// and the item's flex-grow / flex-basis fraction.
class FlexData {
  const FlexData({
    required this.groupId,
    required this.itemIndex,
    this.direction = 'row',
    this.justify = 'flex-start',
    this.align = 'stretch',
    this.gapEm = 0,
    this.heightFraction,
    this.heightEm,
    this.grow = 0,
    this.basisFraction,
  });
  final int groupId;
  final int itemIndex;
  final String direction;
  final String justify;
  final String align;
  final double gapEm;
  final double? heightFraction;
  final double? heightEm;
  final double grow;
  final double? basisFraction;
  Map<String, dynamic> toJson() => {
    'g': groupId,
    'i': itemIndex,
    if (direction != 'row') 'd': direction,
    if (justify != 'flex-start') 'j': justify,
    if (align != 'stretch') 'a': align,
    if (gapEm != 0) 'gap': gapEm,
    if (heightFraction != null) 'hf': heightFraction,
    if (heightEm != null) 'he': heightEm,
    if (grow != 0) 'gr': grow,
    if (basisFraction != null) 'bf': basisFraction,
  };
  factory FlexData.fromJson(Map<String, dynamic> j) => FlexData(
    groupId: _asInt(j['g']) ?? 0,
    itemIndex: _asInt(j['i']) ?? 0,
    direction: j['d'] == 'column' ? 'column' : 'row',
    justify: j['j'] as String? ?? 'flex-start',
    align: j['a'] as String? ?? 'stretch',
    gapEm: _asDouble(j['gap']) ?? 0,
    heightFraction: _asDouble(j['hf']),
    heightEm: _asDouble(j['he']),
    grow: _asDouble(j['gr']) ?? 0,
    basisFraction: _asDouble(j['bf']),
  );
}

/// CSS transform subset (rotate/scale/translate) on a block. Uniform
/// scale is folded into font/width at import; this carries the visual
/// remainder the painter applies.
class TransformData {
  const TransformData({
    this.rotateDeg = 0,
    this.scaleX = 1,
    this.scaleY = 1,
    this.translateXEm = 0,
    this.translateYEm = 0,
  });
  final double rotateDeg;
  final double scaleX;
  final double scaleY;
  final double translateXEm;
  final double translateYEm;
  bool get isIdentity =>
      rotateDeg == 0 &&
      scaleX == 1 &&
      scaleY == 1 &&
      translateXEm == 0 &&
      translateYEm == 0;
  Map<String, dynamic> toJson() => {
    if (rotateDeg != 0) 'r': rotateDeg,
    if (scaleX != 1) 'sx': scaleX,
    if (scaleY != 1) 'sy': scaleY,
    if (translateXEm != 0) 'tx': translateXEm,
    if (translateYEm != 0) 'ty': translateYEm,
  };
  factory TransformData.fromJson(Map<String, dynamic> j) => TransformData(
    rotateDeg: _asDouble(j['r']) ?? 0,
    scaleX: _asDouble(j['sx']) ?? 1,
    scaleY: _asDouble(j['sy']) ?? 1,
    translateXEm: _asDouble(j['tx']) ?? 0,
    translateYEm: _asDouble(j['ty']) ?? 0,
  );
}

class ContentBlock {
  const ContentBlock.paragraph(
    this.text, {
    this.spans = const [],
    this.align,
    this.colorArgb,
    this.backgroundArgb,
    this.borderColorArgb,
    this.borderSides,
    this.boxShadows,
    this.marginTopEm,
    this.marginRightEm,
    this.marginBottomEm,
    this.marginLeftEm,
    this.boxPaddingEm,
    this.boxPaddingHorizontalEm,
    this.boxPaddingTopEm,
    this.boxPaddingRightEm,
    this.boxPaddingBottomEm,
    this.boxPaddingLeftEm,
    this.marginHorizontalEm,
    this.boxRadiusEm,
    this.boxBorderWidthEm,
    this.borderStyle,
    this.lineHeight,
    this.fontFamily,
    this.backgroundAssetId,
    this.backgroundImageUrl,
    this.darkBackgroundImageUrl,
    this.darkBackgroundAssetId,
    this.isFootnote = false,
    this.verticalText = false,
    this.rtl = false,
    this.pageBreakBefore = false,
    this.fontScale,
    this.firstLineIndentEm,
    this.preformatted = false,
    this.codeLanguage,
    this.anchorId,
    this.spaceBeforeEm,
    this.spaceAfterEm,
    this.backgroundSize,
    this.backgroundRepeat,
    this.backgroundPosition,
    this.markerColorArgb,
    this.floatSide,
    this.widthFraction,
    this.columnCount,
    this.positionMode,
    this.posTop,
    this.posLeft,
    this.posRight,
    this.posBottom,
    this.posTopEm,
    this.posBottomEm,
    this.boxGroupId,
    this.keepTogetherGroupId,
    this.tableBorderCollapse = false,
    this.fixedPage = false,
    this.cssClear,
    this.flex,
    this.transform,
    this.darkColorArgb,
    this.darkBackgroundArgb,
  }) : type = BlockType.paragraph,
       assetId = null,
       level = null,
       imageRole = 'inline',
       listKind = null,
       listDepth = null,
       listMarker = null,
       listIndex = null,
       tableRows = const [],
       imageMimeType = null,
       svgText = null,
       aspectRatio = null,
       imageCaption = null,
       imageUrl = null;

  const ContentBlock.quote(
    this.text, {
    this.spans = const [],
    this.align,
    this.colorArgb,
    this.backgroundArgb,
    this.borderColorArgb,
    this.borderSides,
    this.boxShadows,
    this.marginTopEm,
    this.marginRightEm,
    this.marginBottomEm,
    this.marginLeftEm,
    this.boxPaddingEm,
    this.boxPaddingHorizontalEm,
    this.boxPaddingTopEm,
    this.boxPaddingRightEm,
    this.boxPaddingBottomEm,
    this.boxPaddingLeftEm,
    this.marginHorizontalEm,
    this.boxRadiusEm,
    this.boxBorderWidthEm,
    this.borderStyle,
    this.lineHeight,
    this.fontFamily,
    this.backgroundAssetId,
    this.backgroundImageUrl,
    this.darkBackgroundImageUrl,
    this.darkBackgroundAssetId,
    this.isFootnote = false,
    this.verticalText = false,
    this.rtl = false,
    this.pageBreakBefore = false,
    this.fontScale,
    this.firstLineIndentEm,
    this.anchorId,
    this.spaceBeforeEm,
    this.spaceAfterEm,
    this.backgroundSize,
    this.backgroundRepeat,
    this.backgroundPosition,
    this.markerColorArgb,
    this.floatSide,
    this.widthFraction,
    this.columnCount,
    this.positionMode,
    this.posTop,
    this.posLeft,
    this.posRight,
    this.posBottom,
    this.posTopEm,
    this.posBottomEm,
    this.boxGroupId,
    this.keepTogetherGroupId,
    this.tableBorderCollapse = false,
    this.fixedPage = false,
    this.cssClear,
    this.flex,
    this.transform,
    this.darkColorArgb,
    this.darkBackgroundArgb,
  }) : type = BlockType.quote,
       assetId = null,
       level = null,
       imageRole = 'inline',
       preformatted = false,
       listKind = null,
       listDepth = null,
       listMarker = null,
       listIndex = null,
       tableRows = const [],
       imageMimeType = null,
       svgText = null,
       aspectRatio = null,
       codeLanguage = null,
       imageCaption = null,
       imageUrl = null;

  const ContentBlock.heading(
    this.text, {
    this.level = 2,
    this.spans = const [],
    this.align,
    this.colorArgb,
    this.backgroundArgb,
    this.borderColorArgb,
    this.borderSides,
    this.boxShadows,
    this.marginTopEm,
    this.marginRightEm,
    this.marginBottomEm,
    this.marginLeftEm,
    this.boxPaddingEm,
    this.boxPaddingHorizontalEm,
    this.boxPaddingTopEm,
    this.boxPaddingRightEm,
    this.boxPaddingBottomEm,
    this.boxPaddingLeftEm,
    this.marginHorizontalEm,
    this.boxRadiusEm,
    this.boxBorderWidthEm,
    this.borderStyle,
    this.lineHeight,
    this.fontFamily,
    this.backgroundAssetId,
    this.backgroundImageUrl,
    this.darkBackgroundImageUrl,
    this.darkBackgroundAssetId,
    this.isFootnote = false,
    this.verticalText = false,
    this.rtl = false,
    this.pageBreakBefore = false,
    this.fontScale,
    this.anchorId,
    this.spaceBeforeEm,
    this.spaceAfterEm,
    this.backgroundSize,
    this.backgroundRepeat,
    this.backgroundPosition,
    this.markerColorArgb,
    this.floatSide,
    this.widthFraction,
    this.columnCount,
    this.positionMode,
    this.posTop,
    this.posLeft,
    this.posRight,
    this.posBottom,
    this.posTopEm,
    this.posBottomEm,
    this.boxGroupId,
    this.keepTogetherGroupId,
    this.tableBorderCollapse = false,
    this.fixedPage = false,
    this.cssClear,
    this.flex,
    this.transform,
    this.darkColorArgb,
    this.darkBackgroundArgb,
  }) : type = BlockType.heading,
       assetId = null,
       imageRole = 'inline',
       firstLineIndentEm = null,
       preformatted = false,
       listKind = null,
       listDepth = null,
       listMarker = null,
       listIndex = null,
       tableRows = const [],
       imageMimeType = null,
       svgText = null,
       aspectRatio = null,
       codeLanguage = null,
       imageCaption = null,
       imageUrl = null;

  const ContentBlock.image(
    this.assetId, {
    this.text = '',
    this.imageRole = 'inline',
    this.imageMimeType,
    this.svgText,
    this.aspectRatio,
    this.backgroundArgb,
    this.imageCaption,
    this.imageUrl,
    this.backgroundImageUrl,
    this.darkBackgroundImageUrl,
    this.darkBackgroundAssetId,
    this.anchorId,
    this.floatSide,
    this.widthFraction,
    this.spaceBeforeEm,
    this.spaceAfterEm,
    this.columnCount,
    this.positionMode,
    this.posTop,
    this.posLeft,
    this.posRight,
    this.posBottom,
    this.posTopEm,
    this.posBottomEm,
    this.boxGroupId,
    this.keepTogetherGroupId,
    this.tableBorderCollapse = false,
    this.fixedPage = false,
    this.cssClear,
    this.flex,
    this.transform,
    this.darkColorArgb,
    this.darkBackgroundArgb,
    this.borderSides,
    this.boxShadows,
    this.marginTopEm,
    this.marginRightEm,
    this.marginBottomEm,
    this.marginLeftEm,
       this.backgroundSize,
       this.backgroundRepeat,
       this.backgroundPosition,
  }) : type = BlockType.image,
       markerColorArgb = null,
       level = null,
       spans = const [],
       align = null,
       colorArgb = null,
       borderColorArgb = null,
       boxPaddingEm = null,
       boxPaddingHorizontalEm = null,
       boxPaddingTopEm = null,
       boxPaddingRightEm = null,
       boxPaddingBottomEm = null,
       boxPaddingLeftEm = null,
       marginHorizontalEm = null,
       boxRadiusEm = null,
       boxBorderWidthEm = null,
       borderStyle = null,
       lineHeight = null,
       fontFamily = null,
       backgroundAssetId = null,
       isFootnote = false,
       verticalText = false,
       rtl = false,
       pageBreakBefore = false,
       codeLanguage = null,
       fontScale = null,
       firstLineIndentEm = null,
       preformatted = false,
       listKind = null,
       listDepth = null,
       listMarker = null,
       listIndex = null,
       tableRows = const [];

  const ContentBlock.divider({
    this.colorArgb,
    this.anchorId,
    this.pageBreakBefore = false,
    this.columnCount,
    this.positionMode,
    this.posTop,
    this.posLeft,
    this.posRight,
    this.posBottom,
    this.posTopEm,
    this.posBottomEm,
    this.boxGroupId,
    this.keepTogetherGroupId,
    this.tableBorderCollapse = false,
    this.fixedPage = false,
    this.cssClear,
    this.flex,
    this.transform,
    this.darkColorArgb,
    this.darkBackgroundArgb,
    this.borderSides,
    this.boxShadows,
    this.marginTopEm,
    this.marginRightEm,
    this.marginBottomEm,
    this.marginLeftEm,
  }) : type = BlockType.divider,
       text = '',
       assetId = null,
       level = null,
       imageRole = 'inline',
       spans = const [],
       align = null,
       backgroundArgb = null,
       borderColorArgb = null,
       boxPaddingEm = null,
       boxPaddingHorizontalEm = null,
       boxPaddingTopEm = null,
       boxPaddingRightEm = null,
       boxPaddingBottomEm = null,
       boxPaddingLeftEm = null,
       marginHorizontalEm = null,
       boxRadiusEm = null,
       boxBorderWidthEm = null,
       borderStyle = null,
       lineHeight = null,
       fontFamily = null,
       backgroundAssetId = null,
       backgroundImageUrl = null,
       darkBackgroundImageUrl = null,
       darkBackgroundAssetId = null,
       isFootnote = false,
       verticalText = false,
       rtl = false,
       codeLanguage = null,
       imageCaption = null,
       imageUrl = null,
       fontScale = null,
       firstLineIndentEm = null,
       preformatted = false,
       listKind = null,
       listDepth = null,
       listMarker = null,
       listIndex = null,
       tableRows = const [],
       imageMimeType = null,
       svgText = null,
       aspectRatio = null,
       floatSide = null,
       widthFraction = null,
       spaceBeforeEm = null,
       spaceAfterEm = null,
       backgroundSize = null,
       backgroundRepeat = null,
       backgroundPosition = null,
       markerColorArgb = null;

  /// One list item. Stored as a paragraph so pagination/progress treat it
  /// as ordinary text; [listMarker] is the rendered bullet/number
  /// (`•`, `3.`, `iv.`, …) and is *not* part of [text].
  const ContentBlock.listItem(
    this.text, {
    required ListKind kind,
    int depth = 0,
    String? marker,
    int? index,
    this.spans = const [],
    this.align,
    this.colorArgb,
    this.backgroundArgb,
    this.borderColorArgb,
    this.borderSides,
    this.boxShadows,
    this.marginTopEm,
    this.marginRightEm,
    this.marginBottomEm,
    this.marginLeftEm,
    this.boxPaddingEm,
    this.boxPaddingHorizontalEm,
    this.boxPaddingTopEm,
    this.boxPaddingRightEm,
    this.boxPaddingBottomEm,
    this.boxPaddingLeftEm,
    this.marginHorizontalEm,
    this.boxRadiusEm,
    this.boxBorderWidthEm,
    this.borderStyle,
    this.lineHeight,
    this.fontFamily,
    this.backgroundAssetId,
    this.backgroundImageUrl,
    this.darkBackgroundImageUrl,
    this.darkBackgroundAssetId,
    this.isFootnote = false,
    this.verticalText = false,
    this.rtl = false,
    this.pageBreakBefore = false,
    this.fontScale,
    this.anchorId,
    this.spaceBeforeEm,
    this.spaceAfterEm,
    this.backgroundSize,
    this.backgroundRepeat,
    this.backgroundPosition,
    this.markerColorArgb,
    this.floatSide,
    this.widthFraction,
    this.columnCount,
    this.positionMode,
    this.posTop,
    this.posLeft,
    this.posRight,
    this.posBottom,
    this.posTopEm,
    this.posBottomEm,
    this.boxGroupId,
    this.keepTogetherGroupId,
    this.tableBorderCollapse = false,
    this.fixedPage = false,
    this.cssClear,
    this.flex,
    this.transform,
    this.darkColorArgb,
    this.darkBackgroundArgb,
  }) : type = BlockType.paragraph,
       assetId = null,
       level = null,
       imageRole = 'inline',
       firstLineIndentEm = null,
       preformatted = false,
       listKind = kind,
       listDepth = depth,
       listMarker = marker,
       listIndex = index,
       tableRows = const [],
       imageMimeType = null,
       svgText = null,
       aspectRatio = null,
       codeLanguage = null,
       imageCaption = null,
       imageUrl = null;

  /// A whole table as one block. [text] is the plain-text fallback (cells
  /// tab-joined, rows newline-joined) so word counts, search, bookmarks
  /// and old renderers keep working; [tableRows] is the real grid.
  ContentBlock.table(
    List<TableRowData> rows, {
    this.colorArgb,
    this.backgroundArgb,
    this.borderColorArgb,
    this.borderSides,
    this.boxShadows,
    this.marginTopEm,
    this.marginRightEm,
    this.marginBottomEm,
    this.marginLeftEm,
    this.boxPaddingEm,
    this.boxPaddingHorizontalEm,
    this.boxPaddingTopEm,
    this.boxPaddingRightEm,
    this.boxPaddingBottomEm,
    this.boxPaddingLeftEm,
    this.marginHorizontalEm,
    this.boxRadiusEm,
    this.boxBorderWidthEm,
    this.borderStyle,
    this.lineHeight,
    this.fontFamily,
    this.backgroundAssetId,
    this.backgroundImageUrl,
    this.darkBackgroundImageUrl,
    this.darkBackgroundAssetId,
    this.isFootnote = false,
    this.verticalText = false,
    this.rtl = false,
    this.pageBreakBefore = false,
    this.fontScale,
    this.anchorId,
    this.spaceBeforeEm,
    this.spaceAfterEm,
    this.backgroundSize,
    this.backgroundRepeat,
    this.backgroundPosition,
    this.markerColorArgb,
    this.columnCount,
    this.positionMode,
    this.posTop,
    this.posLeft,
    this.posRight,
    this.posBottom,
    this.posTopEm,
    this.posBottomEm,
    this.boxGroupId,
    this.keepTogetherGroupId,
    this.tableBorderCollapse = false,
    this.fixedPage = false,
    this.cssClear,
    this.flex,
    this.transform,
    this.darkColorArgb,
    this.darkBackgroundArgb,
  }) : type = BlockType.paragraph,
       floatSide = null,
       widthFraction = null,
       text = rows.map((r) => r.cells.map((c) => c.text).join('\t')).join('\n'),
       assetId = null,
       level = null,
       imageRole = 'inline',
       spans = const [],
       align = null,
       firstLineIndentEm = null,
       preformatted = false,
       listKind = null,
       listDepth = null,
       listMarker = null,
       listIndex = null,
       tableRows = List.unmodifiable(rows),
       imageMimeType = null,
       svgText = null,
       aspectRatio = null,
       codeLanguage = null,
       imageCaption = null,
       imageUrl = null;

  const ContentBlock._({
    required this.type,
    required this.text,
    required this.assetId,
    required this.level,
    this.imageRole = 'inline',
    this.spans = const [],
    this.align,
    this.colorArgb,
    this.backgroundArgb,
    this.borderColorArgb,
    this.borderSides,
    this.boxShadows,
    this.marginTopEm,
    this.marginRightEm,
    this.marginBottomEm,
    this.marginLeftEm,
    this.boxPaddingEm,
    this.boxPaddingHorizontalEm,
    this.boxPaddingTopEm,
    this.boxPaddingRightEm,
    this.boxPaddingBottomEm,
    this.boxPaddingLeftEm,
    this.marginHorizontalEm,
    this.boxRadiusEm,
    this.boxBorderWidthEm,
    this.borderStyle,
    this.lineHeight,
    this.fontFamily,
    this.backgroundAssetId,
    this.backgroundImageUrl,
    this.darkBackgroundImageUrl,
    this.darkBackgroundAssetId,
    this.isFootnote = false,
    this.verticalText = false,
    this.rtl = false,
    this.pageBreakBefore = false,
    this.fontScale,
    this.firstLineIndentEm,
    this.preformatted = false,
    this.listKind,
    this.listDepth,
    this.listMarker,
    this.listIndex,
    this.tableRows = const [],
    this.imageMimeType,
    this.svgText,
    this.aspectRatio,
    this.anchorId,
    this.codeLanguage,
    this.imageCaption,
    this.imageUrl,
    this.floatSide,
    this.widthFraction,
    this.spaceBeforeEm,
    this.spaceAfterEm,
    this.backgroundSize,
    this.backgroundRepeat,
    this.backgroundPosition,
    this.markerColorArgb,
    this.columnCount,
    this.positionMode,
    this.posTop,
    this.posLeft,
    this.posRight,
    this.posBottom,
    this.posTopEm,
    this.posBottomEm,
    this.boxGroupId,
    this.keepTogetherGroupId,
    this.tableBorderCollapse = false,
    this.fixedPage = false,
    this.cssClear,
    this.flex,
    this.transform,
    this.darkColorArgb,
    this.darkBackgroundArgb,
  });

  final BlockType type;
  final String text;

  /// Local index into the book's asset list while parsing. The repository
  /// rewrites this to the database asset id before the blocks are persisted.
  /// Null for inline SVG ([svgText] carries the markup instead).
  final int? assetId;

  /// Heading level (1 = largest). Only set for [BlockType.heading].
  final int? level;

  /// Image presentation hint. `background` is a source stylesheet background
  /// (volume title / world-view pages) intended to be shown page-sized;
  /// ordinary inline content images use `inline`.
  final String imageRole;

  /// Styled ranges over [text], sorted, non-overlapping, plain runs omitted.
  final List<InlineSpanData> spans;

  /// Every asset id this block paints: a top-level image, a box background,
  /// and inline images stored on its styled spans. Hydration, cache trimming,
  /// chapter fingerprints and page snapshots must use this complete set so a
  /// small inline image is not lost when its id differs from [assetId].
  Set<int> get referencedAssetIds => {
    if (assetId != null) assetId!,
    if (backgroundAssetId != null) backgroundAssetId!,
    if (darkBackgroundAssetId != null) darkBackgroundAssetId!,
    for (final span in spans)
      if (span.style.inlineImage?.assetId != null)
        span.style.inlineImage!.assetId!,
  };

  /// Source-requested alignment; null = reader default.
  final ContentTextAlign? align;

  /// Block foreground colour (ARGB) from the element or an ancestor, e.g.
  /// `<div style="color:#c00"><p>…`. Span colours override it.
  final int? colorArgb;

  /// Block background colour (ARGB): the colour-box case. When set, the
  /// reader should paint the block's box (with some padding) in this
  /// colour; consecutive blocks sharing a background came from one box.
  final int? backgroundArgb;

  /// Border colour (ARGB) when the source box/quote/table had a visible
  /// border. Width/style are not modelled; a hairline is intended.
  final int? borderColorArgb;

  /// Colour-box vertical inner padding in em, from CSS `padding`
  /// (top/bottom) on the box or the block itself. Null = renderer
  /// default (suggested ~0.75em). Consecutive blocks sharing one box
  /// background carry the same value; the renderer applies it to the
  /// outer edges of the run, not between every paragraph. (Before
  /// 1.0.26 this single value was the shorthand's first token used
  /// for every side, so `padding: 0 1em` stored 0 and the border
  /// painted over the text.)
  final double? boxPaddingEm;

  /// Colour-box horizontal inner padding in em, from CSS `padding`
  /// (left/right) / `padding-left` / `padding-right` (1.0.26).
  /// Null = fall back to [boxPaddingEm] (books stored before the
  /// split keep their uniform padding).
  final double? boxPaddingHorizontalEm;

  /// Per-side CSS padding (1.0.28): exact top/right/bottom/left
  /// values; null falls back to the axis values above (books
  /// stored before per-side padding existed).
  final double? boxPaddingTopEm;
  final double? boxPaddingRightEm;
  final double? boxPaddingBottomEm;
  final double? boxPaddingLeftEm;

  /// Horizontal CSS margin in em (`margin` left/right,
  /// `margin-left`/`margin-right`, 1.0.26): insets the whole block
  /// box from the page edges, outside any border. Null = none.
  final double? marginHorizontalEm;

  /// Colour-box corner radius in em, from CSS `border-radius`.
  /// Null = renderer default (suggested ~0.5em, outer corners only).
  final double? boxRadiusEm;

  /// Colour-box border width in em / style (`solid`, `dashed`, `dotted`,
  /// `double`). Null width with a border colour = hairline.
  final double? boxBorderWidthEm;
  final String? borderStyle;

  /// Per-side border styles from CSS (top, right, bottom, left). Null list =
  /// legacy uniform [borderColorArgb]/[boxBorderWidthEm]/[borderStyle]; a
  /// non-null list is authoritative, with null entries meaning no edge.
  /// Keeping both representations lets old stored books render unchanged.
  final List<BlockBorderSide?>? borderSides;

  /// CSS `box-shadow` on the block's box (parsed to em offsets/blur,
  /// so theme font-size scaling applies). Null or empty means none.
  final List<CssShadow>? boxShadows;

  /// Per-side CSS margins in em (negative values are meaningful). Horizontal
  /// sides fall back to [marginHorizontalEm]; vertical sides default to 0 in
  /// addition to the legacy [spaceBeforeEm]/[spaceAfterEm] block gaps.
  final double? marginTopEm;
  final double? marginRightEm;
  final double? marginBottomEm;
  final double? marginLeftEm;

  /// Source line-height as a multiple of the font size. Null = reader
  /// setting; renderers clamp to a readable range (suggested 1.0-2.5).
  final double? lineHeight;

  /// Block font family name; span families override it.
  final String? fontFamily;

  /// Asset id of a CSS background-image for this block's box, same id
  /// space as [assetId] (repository remaps both via [remapAssetIds]).
  final int? backgroundAssetId;

  /// Remote CSS background-image URL (batch111, extension HTML
  /// chapters): the host downloads it into [backgroundAssetId]
  /// through the extension channel; the URL stays for re-download
  /// after cache cleanup. [darkBackgroundImageUrl] /
  /// [darkBackgroundAssetId] are the `@media (prefers-color-scheme:
  /// dark)` variant the reader swaps in on dark palettes. On a
  /// pageHeader image block the dark pair carries that artwork's
  /// night variant.
  final String? backgroundImageUrl;
  final String? darkBackgroundImageUrl;
  final int? darkBackgroundAssetId;

  /// Block is footnote/endnote body text (target of a noteref link).
  final bool isFootnote;

  /// Source requested vertical writing. Horizontal renderers degrade by
  /// laying out normally; the flag is preserved for a vertical engine.
  final bool verticalText;

  /// Right-to-left direction (`dir=rtl` / CSS `direction: rtl`).
  final bool rtl;

  /// Source requested a page break before this block.
  final bool pageBreakBefore;

  /// `<pre>` code language from a `language-*` class, when present.
  final String? codeLanguage;

  /// Figure caption belonging to this image block.
  final String? imageCaption;

  /// Remote image URL for extension chapters (batch106). The host
  /// downloads it through the extension channel into [assetId] when
  /// possible; the URL stays as the reader's network fallback and
  /// for re-download after cache cleanup.
  final String? imageUrl;

  /// CSS float side for image blocks (`left`/`right`), null = in-flow.
  /// The reader side-aligns and scales the image; true text wrap
  /// around the float is degraded (text follows below).
  final String? floatSide;

  /// Declared width as a fraction of the text column (CSS width %),
  /// mainly for images. Null = reader default sizing.
  final double? widthFraction;

  /// CSS margin-top/bottom in em, added to the reader's block gaps.
  final double? spaceBeforeEm;
  final double? spaceAfterEm;

  /// CSS background-size for the colour-box artwork
  /// (`cover`/`contain`), null = contain (1.0.22: undeclared size
  /// must not crop decorative artwork; explicit cover still crops).
  final String? backgroundSize;

  /// CSS background-repeat: true = tile, false = single.
  final bool? backgroundRepeat;

  /// CSS background-position keyword pair (e.g. `left top`).
  final String? backgroundPosition;

  /// ::marker colour for list items.
  final int? markerColorArgb;

  /// CSS multi-column count (`column-count` / `columns`) declared on
  /// this block or an ancestor container. Null = single column flow.
  /// Values are >= 2 (a declared 1 is stored as null by the importer).
  final int? columnCount;

  /// CSS `position`: `absolute`, `relative` or `fixed`. Null = static
  /// in-flow layout (the ordinary case).
  final String? positionMode;

  /// CSS `top`/`left`/`right`/`bottom` offsets as fractions of the
  /// nominal page (height for top/bottom, width for left/right):
  /// percentages divide by 100, px/em are converted against a nominal
  /// 800x400 page by the importer and clamped to -0.2..1. Null = auto.
  final double? posTop;
  final double? posLeft;
  final double? posRight;
  final double? posBottom;

  /// CSS px/em `top`/`bottom` offsets in em (1.0.33): px values
  /// convert exactly like padding (px/16 em, painted x reader
  /// font size), so `top:-13px` is -15.4dp at fontSize 19, not
  /// a flat -13dp. Percentage offsets keep using [posTop]/
  /// [posBottom] fractions; when this is set it wins. Null on
  /// books stored before 1.0.33 (reader falls back to the
  /// px-encoded fraction conversion for negative offsets).
  final double? posTopEm;
  final double? posBottomEm;

  /// Source container instance identity (1.0.33): every bordered/
  /// background container element gets its own id at import, so
  /// 23 identical `div.cha` frames are 23 boxes, never one merged
  /// run. Absolute children carry their containing box's id.
  /// Null on books stored before 1.0.33 (pagination falls back to
  /// title-overlay boundaries to split same-signature boxes).
  final int? boxGroupId;

  /// CSS `break-inside: avoid` / `page-break-inside: avoid`
  /// container identity (1.0.34): every block emitted inside
  /// such a container (chat bubble `div.others`/`div.me`)
  /// shares one id, and pagination keeps the group on one page
  /// when it fits a page. Null on older books (pagination
  /// falls back to the avatar+name+bubble shape heuristic).
  final int? keepTogetherGroupId;

  /// CSS `border-collapse: collapse` on a table block (1.0.33):
  /// adjacent cell borders paint as one shared line.
  final bool tableBorderCollapse;

  /// This block belongs to a fixed-layout page (pre-paginated book,
  /// viewport/body fixed-size chapter, or a single-image whole page):
  /// renderers should scale/place it as a page, not reflow it.
  final bool fixedPage;

  /// CSS `clear` declared by the source element that starts here:
  /// `left`, `right` or `both`. Set by the EPUB importer when a
  /// `<div class="clear">` marker sits between two blocks (the marker is
  /// folded into the following block, not kept as an empty paragraph).
  /// Pagination must end an active float before placing this block so the
  /// next member's name starts below the previous chat bubble instead of
  /// wrapping beside it. Null = no clearing request.
  final String? cssClear;

  /// Flex container membership (see [FlexData]); null = ordinary flow.
  final FlexData? flex;

  /// CSS transform subset; null = none.
  final TransformData? transform;

  /// `@media (prefers-color-scheme: dark)` colour/background overrides.
  /// Null = same as [colorArgb]/[backgroundArgb] in dark mode.
  final int? darkColorArgb;
  final int? darkBackgroundArgb;

  /// Block font size relative to the reader's base size for this block
  /// type. Null = 1.0.
  final double? fontScale;

  /// Source first-line indent in em. Null = reader setting; 0 explicitly
  /// means "no indent" (centred lines, captions, …) and should win over
  /// the reader setting.
  final double? firstLineIndentEm;

  /// `<pre>`: whitespace/newlines in [text] are significant.
  final bool preformatted;

  /// Non-null when this paragraph is a list item.
  final ListKind? listKind;

  /// Nesting depth of a list item, 0 = outermost.
  final int? listDepth;

  /// Rendered marker (`•`, `3.`, `a)`…); empty string = markerless item
  /// (`list-style:none`). Not included in [text].
  final String? listMarker;

  /// 1-based position for ordered items (after `start`/`value`/`reversed`).
  final int? listIndex;

  /// Non-empty when this block is a table; see [ContentBlock.table].
  final List<TableRowData> tableRows;

  /// MIME type of the image asset when known, notably `image/svg+xml`:
  /// asset bytes for SVG are UTF-8 markup, not a raster `Image.memory`
  /// can decode.
  final String? imageMimeType;

  /// Sanitised inline `<svg>` markup (no script/handlers/external refs),
  /// ready for an SVG renderer. [text] holds its title/alt text.
  final String? svgText;

  /// Width/height ratio from the SVG viewBox or width/height attributes,
  /// when known, so pagination can reserve the right height.
  final double? aspectRatio;

  /// Source element `id`, the target of `#anchorId` links.
  final String? anchorId;

  bool get isListItem => listKind != null;
  bool get isTable => tableRows.isNotEmpty;
  bool get isSvg => svgText != null || imageMimeType == 'image/svg+xml';

  /// Spans intersecting `[start, end)`, clipped to that range — the
  /// per-fragment view the reader paints.
  List<InlineSpanData> spansInRange(int start, int end) {
    if (spans.isEmpty) return const [];
    final out = <InlineSpanData>[];
    for (final span in spans) {
      final clipped = span.clippedTo(start, end);
      if (clipped != null) out.add(clipped);
    }
    return out;
  }

  // JSON keys: t=type x=text a=assetId l=level k=imageRole (original set),
  // s=spans al=align fg/bg/bd=colours pd/pdh=box padding vertical/horizontal mh=horizontal margin rd=radius fs=fontScale in=indentEm pre=pre,
  // lk/ld/lm/li=list, tb=tableRows mt=mime svg=svgText ar=aspect id=anchor.
  Map<String, dynamic> toJson() => {
    't': type.name,
    if (text.isNotEmpty) 'x': text,
    if (assetId != null) 'a': assetId,
    if (level != null) 'l': level,
    if (imageRole != 'inline') 'k': imageRole,
    if (spans.isNotEmpty) 's': spans.map((s) => s.toJson()).toList(),
    if (align != null) 'al': align!.name,
    if (colorArgb != null) 'fg': colorArgb,
    if (backgroundArgb != null) 'bg': backgroundArgb,
    if (borderColorArgb != null) 'bd': borderColorArgb,
    if (boxPaddingEm != null) 'pd': boxPaddingEm,
    if (boxPaddingHorizontalEm != null) 'pdh': boxPaddingHorizontalEm,
    if (boxPaddingTopEm != null) 'pdt': boxPaddingTopEm,
    if (boxPaddingRightEm != null) 'pdr': boxPaddingRightEm,
    if (boxPaddingBottomEm != null) 'pdb': boxPaddingBottomEm,
    if (boxPaddingLeftEm != null) 'pdl': boxPaddingLeftEm,
    if (marginHorizontalEm != null) 'mh': marginHorizontalEm,
    if (boxRadiusEm != null) 'rd': boxRadiusEm,
    if (fontScale != null && fontScale != 1.0) 'fs': fontScale,
    if (firstLineIndentEm != null) 'in': firstLineIndentEm,
    if (preformatted) 'pre': true,
    if (listKind != null) 'lk': listKind!.name,
    if (listDepth != null && listDepth != 0) 'ld': listDepth,
    if (listMarker != null) 'lm': listMarker,
    if (listIndex != null) 'li': listIndex,
    if (tableRows.isNotEmpty) 'tb': tableRows.map((r) => r.toJson()).toList(),
    if (imageMimeType != null) 'mt': imageMimeType,
    if (svgText != null) 'svg': svgText,
    if (aspectRatio != null) 'ar': aspectRatio,
    if (anchorId != null) 'id': anchorId,
    if (boxBorderWidthEm != null) 'bw': boxBorderWidthEm,
    if (borderStyle != null) 'bs': borderStyle,
    if (borderSides != null)
      'bxs': borderSides!.map((s) => s?.toJson()).toList(),
    if (boxShadows != null && boxShadows!.isNotEmpty)
      'shd': boxShadows!.map((s) => s.toJson()).toList(),
    if (marginTopEm != null) 'mtm': marginTopEm,
    if (marginRightEm != null) 'mrm': marginRightEm,
    if (marginBottomEm != null) 'mbm': marginBottomEm,
    if (marginLeftEm != null) 'mlm': marginLeftEm,
    if (lineHeight != null) 'lh': lineHeight,
    if (fontFamily != null) 'ff': fontFamily,
    if (backgroundAssetId != null) 'ba': backgroundAssetId,
    if (backgroundImageUrl != null) 'biu': backgroundImageUrl,
    if (darkBackgroundImageUrl != null) 'dbiu': darkBackgroundImageUrl,
    if (darkBackgroundAssetId != null) 'dba': darkBackgroundAssetId,
    if (isFootnote) 'fn': true,
    if (verticalText) 'vt': true,
    if (rtl) 'rtl': true,
    // 'pb' is overloaded by type: bool true = pageBreakBefore (the
    // original key), a number = posBottom. When both are set the
    // number wins 'pb' and pageBreakBefore rides along as 'pbb'.
    if (pageBreakBefore && posBottom == null) 'pb': true,
    if (pageBreakBefore && posBottom != null) 'pbb': true,
    if (codeLanguage != null) 'lang': codeLanguage,
    if (imageCaption != null) 'cap': imageCaption,
    if (imageUrl != null) 'iu': imageUrl,
    if (floatSide != null) 'fl': floatSide,
    if (widthFraction != null) 'wf': widthFraction,
    if (spaceBeforeEm != null) 'sb': spaceBeforeEm,
    if (spaceAfterEm != null) 'sa': spaceAfterEm,
    if (backgroundSize != null) 'bgs': backgroundSize,
    if (backgroundRepeat != null) 'bgr': backgroundRepeat,
    if (backgroundPosition != null) 'bgp': backgroundPosition,
    if (markerColorArgb != null) 'mkc': markerColorArgb,
    if (columnCount != null) 'cc': columnCount,
    if (positionMode != null) 'pm': positionMode,
    if (posTop != null) 'pt': posTop,
    if (posLeft != null) 'pl': posLeft,
    if (posRight != null) 'pr': posRight,
    if (posBottom != null) 'pb': posBottom,
    if (posTopEm != null) 'pte': posTopEm,
    if (posBottomEm != null) 'pbe': posBottomEm,
    if (boxGroupId != null) 'bgid': boxGroupId,
    if (keepTogetherGroupId != null) 'ktg': keepTogetherGroupId,
    if (tableBorderCollapse) 'tbc': true,
    if (fixedPage) 'fx': true,
    if (cssClear != null) 'clr': cssClear,
    if (flex != null) 'fxl': flex!.toJson(),
    if (transform != null && !transform!.isIdentity) 'trf': transform!.toJson(),
    if (darkColorArgb != null) 'dfg': darkColorArgb,
    if (darkBackgroundArgb != null) 'dbg': darkBackgroundArgb,
  };

  factory ContentBlock.fromJson(Map<String, dynamic> json) {
    final typeName = json['t'] as String?;
    final type = BlockType.values.where((t) => t.name == typeName).firstOrNull;
    final listKindName = json['lk'] as String?;
    final rawTable = json['tb'];
    return ContentBlock._(
      // Unknown/future block types degrade to paragraphs (their text is
      // still readable) instead of failing the whole chapter decode.
      type: type ?? BlockType.paragraph,
      text: (json['x'] as String?) ?? '',
      assetId: _asInt(json['a']),
      level: _asInt(json['l']),
      imageRole: (json['k'] as String?) ?? 'inline',
      spans: _decodeSpans(json['s']),
      align: _alignFromName(json['al']),
      colorArgb: _asInt(json['fg']),
      backgroundArgb: _asInt(json['bg']),
      borderColorArgb: _asInt(json['bd']),
      boxPaddingEm: _asDouble(json['pd']),
      boxPaddingHorizontalEm: _asDouble(json['pdh']),
      boxPaddingTopEm: _asDouble(json['pdt']),
      boxPaddingRightEm: _asDouble(json['pdr']),
      boxPaddingBottomEm: _asDouble(json['pdb']),
      boxPaddingLeftEm: _asDouble(json['pdl']),
      marginHorizontalEm: _asDouble(json['mh']),
      boxRadiusEm: _asDouble(json['rd']),
      fontScale: _asDouble(json['fs']),
      firstLineIndentEm: _asDouble(json['in']),
      preformatted: json['pre'] == true,
      listKind: ListKind.values
          .where((k) => k.name == listKindName)
          .firstOrNull,
      listDepth: _asInt(json['ld']) ?? (listKindName == null ? null : 0),
      listMarker: json['lm'] as String?,
      listIndex: _asInt(json['li']),
      tableRows: rawTable is List
          ? rawTable
                .whereType<Map>()
                .map((e) => TableRowData.fromJson(Map<String, dynamic>.from(e)))
                .toList(growable: false)
          : const [],
      imageMimeType: json['mt'] as String?,
      svgText: json['svg'] as String?,
      aspectRatio: _asDouble(json['ar']),
      anchorId: json['id'] as String?,
      boxBorderWidthEm: _asDouble(json['bw']),
      borderStyle: json['bs'] as String?,
      borderSides: _decodeBorderSides(json['bxs']),
      boxShadows: _decodeCssShadows(json['shd']),
      marginTopEm: _asDouble(json['mtm']),
      marginRightEm: _asDouble(json['mrm']),
      marginBottomEm: _asDouble(json['mbm']),
      marginLeftEm: _asDouble(json['mlm']),
      lineHeight: _asDouble(json['lh']),
      fontFamily: json['ff'] as String?,
      backgroundAssetId: _asInt(json['ba']),
      backgroundImageUrl: json['biu'] as String?,
      darkBackgroundImageUrl: json['dbiu'] as String?,
      darkBackgroundAssetId: _asInt(json['dba']),
      isFootnote: json['fn'] == true,
      verticalText: json['vt'] == true,
      rtl: json['rtl'] == true,
      pageBreakBefore: json['pb'] == true || json['pbb'] == true,
      codeLanguage: json['lang'] as String?,
      imageCaption: json['cap'] as String?,
      imageUrl: json['iu'] as String?,
      floatSide: json['fl'] as String?,
      widthFraction: _asDouble(json['wf']),
      spaceBeforeEm: _asDouble(json['sb']),
      spaceAfterEm: _asDouble(json['sa']),
      backgroundSize: json['bgs'] as String?,
      backgroundRepeat: json['bgr'] as bool?,
      backgroundPosition: json['bgp'] as String?,
      markerColorArgb: _asInt(json['mkc']),
      columnCount: _columnCountFromJson(json['cc']),
      positionMode: _positionModeFromJson(json['pm']),
      posTop: _posFromJson(json['pt']),
      posLeft: _posFromJson(json['pl']),
      posRight: _posFromJson(json['pr']),
      // Numeric 'pb' is posBottom; bool 'pb' is the legacy
      // pageBreakBefore flag handled above.
      posBottom: _posFromJson(json['pb']),
      posTopEm: _asDouble(json['pte'])?.clamp(-4.0, 8.0),
      posBottomEm: _asDouble(json['pbe'])?.clamp(-4.0, 8.0),
      boxGroupId: _asInt(json['bgid']),
      keepTogetherGroupId: _asInt(json['ktg']),
      tableBorderCollapse: json['tbc'] == true,
      fixedPage: json['fx'] == true,
      cssClear: json['clr'] as String?,
      flex: json['fxl'] is Map
          ? FlexData.fromJson(Map<String, dynamic>.from(json['fxl'] as Map))
          : null,
      transform: json['trf'] is Map
          ? TransformData.fromJson(
              Map<String, dynamic>.from(json['trf'] as Map),
            )
          : null,
      darkColorArgb: _asInt(json['dfg']),
      darkBackgroundArgb: _asInt(json['dbg']),
    );
  }

  /// Copy with every asset reference remapped through [map] — what the
  /// repository should use when local parse-time asset indexes become
  /// database ids (block images, CSS backgrounds and inline images alike).
  ContentBlock remapAssetIds(int? Function(int) map) {
    final newAsset = assetId == null ? null : map(assetId!);
    final newBackground = backgroundAssetId == null
        ? null
        : map(backgroundAssetId!);
    // Inline images live inside styled text spans rather than in a top-level
    // [assetId]. Missing this mapping leaves their old parse-time ids in the
    // stored block: the reader then looks up a different/missing DB asset and
    // degrades to the alt text (e.g. chat avatars disappearing).
    List<InlineSpanData>? remappedSpans;
    for (var i = 0; i < spans.length; i++) {
      final span = spans[i];
      final image = span.style.inlineImage;
      final oldId = image?.assetId;
      if (image == null || oldId == null) continue;
      final mappedId = map(oldId);
      if (mappedId == oldId) continue;
      remappedSpans ??= List<InlineSpanData>.of(spans);
      remappedSpans[i] = InlineSpanData(
        start: span.start,
        end: span.end,
        style: span.style.copyWith(
          inlineImage: InlineImageData(
            assetId: mappedId,
            svgText: image.svgText,
            imageMimeType: image.imageMimeType,
            alt: image.alt,
            widthFraction: image.widthFraction,
            aspectRatio: image.aspectRatio,
            marginLeftEm: image.marginLeftEm,
            marginRightEm: image.marginRightEm,
          ),
        ),
      );
    }
    if (newAsset == assetId &&
        newBackground == backgroundAssetId &&
        remappedSpans == null) {
      return this;
    }
    return _copy(
      assetId: newAsset,
      backgroundAssetId: newBackground,
      spans: remappedSpans,
    );
  }

  ContentBlock withImageRole(String role) {
    if (role == imageRole) return this;
    return ContentBlock._(
      type: type,
      text: text,
      assetId: assetId,
      level: level,
      imageRole: role,
      spans: spans,
      align: align,
      colorArgb: colorArgb,
      backgroundArgb: backgroundArgb,
      borderColorArgb: borderColorArgb,
      boxPaddingEm: boxPaddingEm,
      boxPaddingHorizontalEm: boxPaddingHorizontalEm,
      boxPaddingTopEm: boxPaddingTopEm,
      boxPaddingRightEm: boxPaddingRightEm,
      boxPaddingBottomEm: boxPaddingBottomEm,
      boxPaddingLeftEm: boxPaddingLeftEm,
      marginHorizontalEm: marginHorizontalEm,
      boxRadiusEm: boxRadiusEm,
      boxBorderWidthEm: boxBorderWidthEm,
      borderStyle: borderStyle,
      borderSides: borderSides,
      boxShadows: boxShadows,
      marginTopEm: marginTopEm,
      marginRightEm: marginRightEm,
      marginBottomEm: marginBottomEm,
      marginLeftEm: marginLeftEm,
      lineHeight: lineHeight,
      fontFamily: fontFamily,
      backgroundAssetId: backgroundAssetId,
      backgroundImageUrl: backgroundImageUrl,
      darkBackgroundImageUrl: darkBackgroundImageUrl,
      darkBackgroundAssetId: darkBackgroundAssetId,
      isFootnote: isFootnote,
      verticalText: verticalText,
      rtl: rtl,
      pageBreakBefore: pageBreakBefore,
      codeLanguage: codeLanguage,
      imageCaption: imageCaption,
      imageUrl: imageUrl,
      floatSide: floatSide,
      widthFraction: widthFraction,
      spaceBeforeEm: spaceBeforeEm,
      spaceAfterEm: spaceAfterEm,
      backgroundSize: backgroundSize,
      backgroundRepeat: backgroundRepeat,
      backgroundPosition: backgroundPosition,
      markerColorArgb: markerColorArgb,
      columnCount: columnCount,
      positionMode: positionMode,
      posTop: posTop,
      posLeft: posLeft,
      posRight: posRight,
      posBottom: posBottom,
      posTopEm: posTopEm,
      posBottomEm: posBottomEm,
      boxGroupId: boxGroupId,
      keepTogetherGroupId: keepTogetherGroupId,
      tableBorderCollapse: tableBorderCollapse,
      fixedPage: fixedPage,
      cssClear: cssClear,
      flex: flex,
      transform: transform,
      darkColorArgb: darkColorArgb,
      darkBackgroundArgb: darkBackgroundArgb,
      fontScale: fontScale,
      firstLineIndentEm: firstLineIndentEm,
      preformatted: preformatted,
      listKind: listKind,
      listDepth: listDepth,
      listMarker: listMarker,
      listIndex: listIndex,
      tableRows: tableRows,
      imageMimeType: imageMimeType,
      svgText: svgText,
      aspectRatio: aspectRatio,
      anchorId: anchorId,
    );
  }

  ContentBlock withCaption(String? caption) {
    if (caption == imageCaption) return this;
    return _copy(imageCaption: caption);
  }

  /// Remote extension image downloaded into the book asset table:
  /// keep [imageUrl] for fallback, point [assetId] at the bytes.
  ContentBlock withDownloadedImage(int downloadedAssetId, double? aspect) =>
      _copy(
        assetId: downloadedAssetId,
        aspectRatioOverride: aspect ?? aspectRatio,
      );

  /// Remote CSS background downloaded into the asset table
  /// (batch111): light variant into [backgroundAssetId], dark
  /// variant into [darkBackgroundAssetId]; URLs stay for fallback.
  ContentBlock withDownloadedBackground(int downloadedAssetId) =>
      _copy(backgroundAssetId: downloadedAssetId);

  ContentBlock withDownloadedDarkBackground(int downloadedAssetId) =>
      _copy(darkBackgroundAssetId: downloadedAssetId);

  /// Copy with [ContentBlock.fixedPage] set — used when the importer
  /// promotes a single-image chapter to a whole fixed page after the
  /// block was already built.
  ContentBlock withFixedPage(bool value) {
    if (value == fixedPage) return this;
    return _copy(fixedPage: value);
  }

  /// Copy with artwork/position fields replaced (1.0.22): the EPUB
  /// importer's chapter reconciliation strips duplicate background
  /// artwork and demotes decorative watermark overlays after the
  /// walk, when the whole chapter is known. Sentinel defaults keep
  /// "leave unchanged" distinct from "clear to null".
  ContentBlock copyWith({
    Object? backgroundAssetId = _copyUnset,
    Object? darkBackgroundAssetId = _copyUnset,
    Object? backgroundImageUrl = _copyUnset,
    Object? darkBackgroundImageUrl = _copyUnset,
    Object? backgroundSize = _copyUnset,
    Object? backgroundRepeat = _copyUnset,
    Object? backgroundPosition = _copyUnset,
    Object? positionMode = _copyUnset,
    Object? posTop = _copyUnset,
    Object? posLeft = _copyUnset,
    Object? posRight = _copyUnset,
    Object? posBottom = _copyUnset,
    Object? fontScale = _copyUnset,
    Object? borderSides = _copyUnset,
    Object? marginTopEm = _copyUnset,
    Object? marginRightEm = _copyUnset,
    Object? marginBottomEm = _copyUnset,
    Object? marginLeftEm = _copyUnset,
    Object? floatSide = _copyUnset,
    Object? widthFraction = _copyUnset,
    Object? cssClear = _copyUnset,
    Object? flex = _copyUnset,
    List<InlineSpanData>? spans,
    String? text,
    Object? aspectRatio = _copyUnset,
  }) {
    return _copy(
      backgroundAssetId: backgroundAssetId,
      darkBackgroundAssetId: darkBackgroundAssetId,
      backgroundImageUrl: backgroundImageUrl,
      darkBackgroundImageUrl: darkBackgroundImageUrl,
      backgroundSize: backgroundSize,
      backgroundRepeat: backgroundRepeat,
      backgroundPosition: backgroundPosition,
      positionMode: positionMode,
      posTop: posTop,
      posLeft: posLeft,
      posRight: posRight,
      posBottom: posBottom,
      fontScale: fontScale,
      borderSides: borderSides,
      marginTopEm: marginTopEm,
      marginRightEm: marginRightEm,
      marginBottomEm: marginBottomEm,
      marginLeftEm: marginLeftEm,
      floatSide: floatSide,
      widthFraction: widthFraction,
      cssClear: cssClear,
      flex: flex,
      spans: spans,
      text: text,
    );
  }

  ContentBlock _copy({
    Object? assetId = _copyUnset,
    Object? backgroundAssetId = _copyUnset,
    Object? darkBackgroundAssetId = _copyUnset,
    Object? backgroundImageUrl = _copyUnset,
    Object? darkBackgroundImageUrl = _copyUnset,
    Object? imageCaption = _copyUnset,
    bool? fixedPage,
    Object? backgroundSize = _copyUnset,
    Object? backgroundRepeat = _copyUnset,
    Object? backgroundPosition = _copyUnset,
    Object? positionMode = _copyUnset,
    Object? posTop = _copyUnset,
    Object? posLeft = _copyUnset,
    Object? posRight = _copyUnset,
    Object? posBottom = _copyUnset,
    Object? fontScale = _copyUnset,
    Object? borderSides = _copyUnset,
    Object? marginTopEm = _copyUnset,
    Object? marginRightEm = _copyUnset,
    Object? marginBottomEm = _copyUnset,
    Object? marginLeftEm = _copyUnset,
    Object? floatSide = _copyUnset,
    Object? widthFraction = _copyUnset,
    Object? cssClear = _copyUnset,
    Object? flex = _copyUnset,
    List<InlineSpanData>? spans,
    String? text,
    Object? aspectRatioOverride = _copyUnset,
  }) {
    return ContentBlock._(
      type: type,
      text: text ?? this.text,
      assetId: identical(assetId, _copyUnset) ? this.assetId : assetId as int?,
      level: level,
      imageRole: imageRole,
      spans: spans ?? this.spans,
      align: align,
      colorArgb: colorArgb,
      backgroundArgb: backgroundArgb,
      borderColorArgb: borderColorArgb,
      boxPaddingEm: boxPaddingEm,
      boxPaddingHorizontalEm: boxPaddingHorizontalEm,
      boxPaddingTopEm: boxPaddingTopEm,
      boxPaddingRightEm: boxPaddingRightEm,
      boxPaddingBottomEm: boxPaddingBottomEm,
      boxPaddingLeftEm: boxPaddingLeftEm,
      marginHorizontalEm: marginHorizontalEm,
      boxRadiusEm: boxRadiusEm,
      boxBorderWidthEm: boxBorderWidthEm,
      borderStyle: borderStyle,
      borderSides: identical(borderSides, _copyUnset)
          ? this.borderSides
          : borderSides as List<BlockBorderSide?>?,
      boxShadows: boxShadows,
      marginTopEm: identical(marginTopEm, _copyUnset)
          ? this.marginTopEm
          : marginTopEm as double?,
      marginRightEm: identical(marginRightEm, _copyUnset)
          ? this.marginRightEm
          : marginRightEm as double?,
      marginBottomEm: identical(marginBottomEm, _copyUnset)
          ? this.marginBottomEm
          : marginBottomEm as double?,
      marginLeftEm: identical(marginLeftEm, _copyUnset)
          ? this.marginLeftEm
          : marginLeftEm as double?,
      lineHeight: lineHeight,
      fontFamily: fontFamily,
      backgroundAssetId: identical(backgroundAssetId, _copyUnset)
          ? this.backgroundAssetId
          : backgroundAssetId as int?,
      backgroundImageUrl: identical(backgroundImageUrl, _copyUnset)
          ? this.backgroundImageUrl
          : backgroundImageUrl as String?,
      darkBackgroundImageUrl: identical(darkBackgroundImageUrl, _copyUnset)
          ? this.darkBackgroundImageUrl
          : darkBackgroundImageUrl as String?,
      darkBackgroundAssetId: identical(darkBackgroundAssetId, _copyUnset)
          ? this.darkBackgroundAssetId
          : darkBackgroundAssetId as int?,
      isFootnote: isFootnote,
      verticalText: verticalText,
      rtl: rtl,
      pageBreakBefore: pageBreakBefore,
      codeLanguage: codeLanguage,
      floatSide: identical(floatSide, _copyUnset)
          ? this.floatSide
          : floatSide as String?,
      widthFraction: identical(widthFraction, _copyUnset)
          ? this.widthFraction
          : widthFraction as double?,
      spaceBeforeEm: spaceBeforeEm,
      spaceAfterEm: spaceAfterEm,
      backgroundSize: identical(backgroundSize, _copyUnset)
          ? this.backgroundSize
          : backgroundSize as String?,
      backgroundRepeat: identical(backgroundRepeat, _copyUnset)
          ? this.backgroundRepeat
          : backgroundRepeat as bool?,
      backgroundPosition: identical(backgroundPosition, _copyUnset)
          ? this.backgroundPosition
          : backgroundPosition as String?,
      markerColorArgb: markerColorArgb,
      columnCount: columnCount,
      positionMode: identical(positionMode, _copyUnset)
          ? this.positionMode
          : positionMode as String?,
      posTop: identical(posTop, _copyUnset) ? this.posTop : posTop as double?,
      posLeft: identical(posLeft, _copyUnset)
          ? this.posLeft
          : posLeft as double?,
      posRight: identical(posRight, _copyUnset)
          ? this.posRight
          : posRight as double?,
      posBottom: identical(posBottom, _copyUnset)
          ? this.posBottom
          : posBottom as double?,
      posTopEm: posTopEm,
      posBottomEm: posBottomEm,
      boxGroupId: boxGroupId,
      keepTogetherGroupId: keepTogetherGroupId,
      tableBorderCollapse: tableBorderCollapse,
      fixedPage: fixedPage ?? this.fixedPage,
      cssClear: identical(cssClear, _copyUnset)
          ? this.cssClear
          : cssClear as String?,
      flex: identical(flex, _copyUnset) ? this.flex : flex as FlexData?,
      transform: transform,
      darkColorArgb: darkColorArgb,
      darkBackgroundArgb: darkBackgroundArgb,
      imageCaption: identical(imageCaption, _copyUnset)
          ? this.imageCaption
          : imageCaption as String?,
      fontScale: identical(fontScale, _copyUnset)
          ? this.fontScale
          : fontScale as double?,
      firstLineIndentEm: firstLineIndentEm,
      preformatted: preformatted,
      listKind: listKind,
      listDepth: listDepth,
      listMarker: listMarker,
      listIndex: listIndex,
      tableRows: tableRows,
      imageMimeType: imageMimeType,
      svgText: svgText,
      aspectRatio: identical(aspectRatioOverride, _copyUnset)
          ? aspectRatio
          : aspectRatioOverride as double?,
      anchorId: anchorId,
      imageUrl: imageUrl,
    );
  }

  /// Whether this block contributes visible text to the reading flow.
  bool get isText =>
      type == BlockType.paragraph ||
      type == BlockType.heading ||
      type == BlockType.quote ||
      type == BlockType.divider;

  @override
  String toString() =>
      'ContentBlock(${type.name}, ${text.length > 24 ? '${text.substring(0, 24)}…' : text})';
}

int? _asInt(Object? value) =>
    value is int ? value : (value is num ? value.toInt() : null);

double? _asDouble(Object? value) => value is num ? value.toDouble() : null;

ContentTextAlign? _alignFromName(Object? name) =>
    ContentTextAlign.values.where((a) => a.name == name).firstOrNull;

int? _columnCountFromJson(Object? value) {
  final n = _asInt(value);
  if (n == null || n < 2) return null;
  return n.clamp(2, 12);
}

String? _positionModeFromJson(Object? value) =>
    const {'absolute', 'relative', 'fixed'}.contains(value)
    ? value as String
    : null;

double? _posFromJson(Object? value) =>
    value is num ? value.toDouble().clamp(-0.2, 1.0) : null;

List<BlockBorderSide?>? _decodeBorderSides(Object? raw) {
  if (raw is! List || raw.length != 4) return null;
  final out = <BlockBorderSide?>[];
  for (final value in raw) {
    out.add(
      value is Map
          ? BlockBorderSide.fromJson(Map<String, dynamic>.from(value))
          : null,
    );
  }
  return out;
}

List<InlineSpanData> _decodeSpans(Object? raw) {
  if (raw is! List) return const [];
  return raw
      .whereType<Map>()
      .map((e) => InlineSpanData.fromJson(Map<String, dynamic>.from(e)))
      .where((s) => s.end > s.start && !s.style.isPlain)
      .toList(growable: false);
}

List<ContentBlock> decodeBlocks(String encoded) {
  final raw = jsonDecode(encoded);
  if (raw is! List) return const [];
  return raw
      .whereType<Map>()
      .map((e) => ContentBlock.fromJson(Map<String, dynamic>.from(e)))
      .toList(growable: false);
}

String encodeBlocks(List<ContentBlock> blocks) {
  return jsonEncode(blocks.map((b) => b.toJson()).toList(growable: false));
}

/// Counts readable characters (whitespace excluded), which is used for word
/// counters and reading-progress estimates.
int countReadableCharacters(Iterable<ContentBlock> blocks) {
  final whitespace = RegExp(r'\s', unicode: true);
  var count = 0;
  for (final block in blocks) {
    if (!block.isText) continue;
    // 评论框（batch248）是入口不是正文，不计字数。
    if (block.spans.any((s) => s.style.linkKind == 'commentBox')) continue;
    count += block.text.replaceAll(whitespace, '').length;
  }
  return count;
}

// --- Colour readability helpers (theme adaptation) --------------------------
//
// Publisher colours are stored verbatim; whether they stay readable on the
// reader's page (especially dark/night themes) is decided at render time
// with these primitives. Suggested policy for the renderer:
//
// * Span/block foreground on the page background: pass it through
//   [adaptArgbForBackground] against the page colour (minContrast 4.5 for
//   body text, 3.0 for large/bold headings). Colours that already pass —
//   most intentional accent colours — are returned unchanged; near-black
//   text on a dark page is lightened just enough, preserving hue.
// * Colour box (foreground + background pair): adapt the pair together.
//   If the box background is near-white while the theme is dark, first
//   blend the background toward the theme surface (e.g. 75% surface) so
//   the box does not glare, then adapt the foreground against the blended
//   background. If only a background is given, adapt the theme text colour
//   against it (or blend the background toward the surface the same way).
// * Highlight (span background): in dark themes blend the highlight
//   toward the page background / lower its alpha, then ensure the text
//   colour still contrasts with the result.
// * Borders/dividers are decorative: minContrast ~1.6 against the page is
//   enough; do not force them to text contrast.

double _linearChannel(int channel) {
  final c = channel / 255;
  return c <= 0.03928
      ? c / 12.92
      : math.pow((c + 0.055) / 1.055, 2.4).toDouble();
}

/// WCAG relative luminance (0 = black, 1 = white) of an ARGB colour.
/// Alpha is ignored; composite translucent colours first if it matters.
double argbLuminance(int argb) {
  final r = _linearChannel((argb >> 16) & 0xFF);
  final g = _linearChannel((argb >> 8) & 0xFF);
  final b = _linearChannel(argb & 0xFF);
  return 0.2126 * r + 0.7152 * g + 0.0722 * b;
}

/// WCAG contrast ratio (1..21) between two ARGB colours.
double argbContrastRatio(int a, int b) {
  final la = argbLuminance(a);
  final lb = argbLuminance(b);
  final lighter = la > lb ? la : lb;
  final darker = la > lb ? lb : la;
  return (lighter + 0.05) / (darker + 0.05);
}

/// Blends [argb] toward [target] by [amount] (0..1), keeping [argb]'s
/// alpha. Hue is approximately preserved when target is black/white.
int blendArgbToward(int argb, int target, double amount) {
  final t = amount.clamp(0.0, 1.0);
  int channel(int shift) {
    final from = (argb >> shift) & 0xFF;
    final to = (target >> shift) & 0xFF;
    return (from + (to - from) * t).round().clamp(0, 255);
  }

  return (argb & 0xFF000000) |
      (channel(16) << 16) |
      (channel(8) << 8) |
      channel(0);
}

/// Returns [foreground] unchanged when it already contrasts with
/// [background] at [minContrast]; otherwise blends it toward black or
/// white (whichever can contrast more with the background) by the
/// smallest amount that reaches the ratio. This is what keeps a
/// publisher's `#000`/`#333` body colour readable on a night theme and
/// `#fff` readable on a light theme, without washing out accent colours
/// that were already legible.
int adaptArgbForBackground(
  int foreground,
  int background, {
  double minContrast = 4.5,
}) {
  if (argbContrastRatio(foreground, background) >= minContrast) {
    return foreground;
  }
  final towardWhite =
      argbContrastRatio(0xFFFFFFFF, background) >=
      argbContrastRatio(0xFF000000, background);
  final target = towardWhite ? 0xFFFFFFFF : 0xFF000000;
  var lo = 0.0;
  var hi = 1.0;
  for (var i = 0; i < 24; i++) {
    final mid = (lo + hi) / 2;
    final candidate = blendArgbToward(foreground, target, mid);
    if (argbContrastRatio(candidate, background) >= minContrast) {
      hi = mid;
    } else {
      lo = mid;
    }
  }
  return blendArgbToward(foreground, target, hi);
}

/// Decorative watermark overlay (1.0.22): a short, very large,
/// faint (light or translucent) absolutely-positioned text block —
/// the title-page plate glyphs publishers park behind the title.
/// It is decoration, not reading matter: the importer demotes it to
/// clamped in-flow text when the chapter has real in-flow text and
/// no foreground artwork, and the reader paints any surviving one
/// behind the flow without contrast-boosting its faint colour.
/// Ordinary absolute annotations (normal size, readable colour) and
/// dark display titles do not match.
bool isDecorativeWatermarkBlock(ContentBlock block) {
  if (block.positionMode != 'absolute' && block.positionMode != 'fixed') {
    return false;
  }
  if (block.type == BlockType.image || block.type == BlockType.divider) {
    return false;
  }
  final text = block.text.trim();
  if (text.isEmpty || text.length > 16) return false;
  var spanScale = 1.0;
  int? color = block.colorArgb;
  for (final span in block.spans) {
    final s = span.style.fontScale;
    if (s != null && s > spanScale) spanScale = s;
    color ??= span.style.colorArgb;
  }
  final scale = (block.fontScale ?? 1.0) * spanScale;
  if (scale < 1.8) return false;
  if (color == null) return false;
  final alpha = (color >> 24) & 0xFF;
  return alpha < 166 || argbLuminance(color) > 0.5;
}

/// 扩展正文图片段（batch106）：扩展 getContent 返回纯文本时，
/// Markdown 图片 `![alt](url)`、HTML `<img src>`、整段裸图片链接
/// 都转成图片块由阅读器渲染，不再把链接当文字显示。段内混排
/// 图片按出现顺序拆段；普通链接/文字原样保留。
final _mdImageRe = RegExp(r'!\[([^\]]*)\]\(\s*([^)\s]+)(?:\s+"[^"]*")?\s*\)');
final _htmlImageRe = RegExp(
  r'''<img\b[^>]*?\b(?:src|data-src|data-original)\s*=\s*["']([^"']+)["'][^>]*>''',
  caseSensitive: false,
);
final _bareImageUrlRe = RegExp(
  r'^https?://[^\s]+\.(?:png|jpe?g|gif|webp|bmp|avif)(?:\?[^\s]*)?$',
  caseSensitive: false,
);

bool _isRemoteImageUrl(String url) =>
    url.startsWith('http://') || url.startsWith('https://');

ContentBlock _remoteImageBlock(String url, String alt) {
  final a = alt.trim();
  // 卷首图（batch108）：alt 标明卷首图的图片归卷扉页全屏显示，
  // 不再混在卷首章正文里小图重复出现。
  final isVolumeCover =
      a == '卷首图' || a.toLowerCase() == 'volume cover' || a == 'volumeCover';
  return ContentBlock.image(
    null,
    text: a,
    imageUrl: url.trim(),
    imageRole: isVolumeCover ? 'volumeCover' : 'inline',
    imageCaption: a.isEmpty || a == '图片' || isVolumeCover ? null : a,
  );
}

/// 一段扩展正文 → blocks（图片段拆出，其余文字成段）。
List<ContentBlock> extensionParagraphToBlocks(String paragraph) {
  final p = paragraph.trim();
  if (p.isEmpty) return const [];
  if (_bareImageUrlRe.hasMatch(p)) return [_remoteImageBlock(p, '')];
  final matches = <(int, int, String, String)>[
    for (final m in _mdImageRe.allMatches(p))
      if (_isRemoteImageUrl(m.group(2)!))
        (m.start, m.end, m.group(2)!, m.group(1) ?? ''),
    for (final m in _htmlImageRe.allMatches(p))
      if (_isRemoteImageUrl(m.group(1)!)) (m.start, m.end, m.group(1)!, ''),
  ]..sort((a, b) => a.$1.compareTo(b.$1));
  if (matches.isEmpty) return [ContentBlock.paragraph(p)];
  final out = <ContentBlock>[];
  var cursor = 0;
  for (final (start, end, url, alt) in matches) {
    if (start < cursor) continue;
    final before = p.substring(cursor, start).trim();
    if (before.isNotEmpty) out.add(ContentBlock.paragraph(before));
    out.add(_remoteImageBlock(url, alt));
    cursor = end;
  }
  final after = p.substring(cursor).trim();
  if (after.isNotEmpty) out.add(ContentBlock.paragraph(after));
  return out;
}

/// 扩展正文纯文本 → 阅读器 blocks（按行切段，图片段渲染成图）。
List<ContentBlock> extensionTextToContentBlocks(String text) {
  final paragraphs = text
      .split(RegExp(r'\n\s*\n|\n'))
      .map((p) => p.trim())
      .where((p) => p.isNotEmpty);
  final out = [for (final p in paragraphs) ...extensionParagraphToBlocks(p)];
  return out.isEmpty ? const [ContentBlock.paragraph('（本章暂无正文）')] : out;
}
