import 'package:flutter/material.dart';

/// Highlight colour choices for long-press 划线. Stored as ARGB ints in
/// the database; the reader adapts them for dark palettes at paint
/// time (see ReaderStyles highlight handling).
class HighlightColor {
  const HighlightColor(this.name, this.argb, this.underlineArgb);
  final String name;

  /// Pastel swatch colour (menu/list chip).
  final int argb;

  /// Saturated line colour actually drawn under the text: the pastel
  /// swatch would be nearly invisible as a 2px line.
  final int underlineArgb;
  Color get color => Color(argb);
  Color get underlineColor => Color(underlineArgb);
}

/// Line colour for a stored highlight [argb] (old rows included).
int underlineArgbFor(int argb) {
  for (final c in highlightColors) {
    if (c.argb == argb) return c.underlineArgb;
  }
  return argb;
}

const highlightColors = <HighlightColor>[
  HighlightColor('茉莉黄', 0xFFFFE082, 0xFFF2A93B),
  HighlightColor('薄荷绿', 0xFFA5D6A7, 0xFF43A047),
  HighlightColor('天空蓝', 0xFF90CAF9, 0xFF1E88E5),
  HighlightColor('樱花粉', 0xFFF8BBD0, 0xFFEC407A),
  HighlightColor('葡萄紫', 0xFFCE93D8, 0xFF8E24AA),
];

const defaultHighlightArgb = 0xFFFFE082;

/// Live-selection tint (not persisted): a soft blue that reads as
/// "selected" on both light and dark pages.
const selectionHighlightArgb = 0xFF5EA9E6;
