import 'dart:convert';

import 'book_source.dart';

/// The row kinds Legado's `RowUi` uses. Unknown input types degrade to text.
/// [label] is Legado Max's static-text row: it carries no value
/// and must never render as an input field.
enum SourceLoginRowKind { input, select, button, toggle, label }

/// Saved loginInfo wins over the row default, which wins over the first
/// entry in Legado's `chars` list. Values not offered by the current row
/// are ignored, so a changed book source cannot leave a dropdown/toggle
/// stuck on a value the user cannot see.
String resolveSourceLoginValue({
  required List<String> values,
  String? saved,
  required String defaultValue,
}) {
  if (values.isEmpty) return saved ?? defaultValue;
  if (saved != null && values.contains(saved)) return saved;
  if (values.contains(defaultValue)) return defaultValue;
  return values.first;
}

/// Next state of a Legado toggle row. Toggles cycle through their `chars`
/// list rather than opening a nested group of rows.
String nextSourceLoginValue({
  required List<String> values,
  required String current,
}) {
  if (values.isEmpty) return current;
  final index = values.indexOf(current);
  return values[(index + 1) % values.length];
}

class SourceLoginOption {
  const SourceLoginOption({required this.value, required this.label});

  final String value;
  final String label;
}

/// A single login dialog row. [id] is only a stable renderer key; the value
/// is always read/written under [name], exactly as Legado's `RowUi.name`.
class SourceLoginRow {
  const SourceLoginRow({
    required this.id,
    required this.name,
    required this.label,
    required this.isButton,
    this.kind = SourceLoginRowKind.input,
    this.inputType = 'text',
    this.initialValue = '',
    this.hint = '',
    this.obscure = false,
    this.action = '',
    this.basisPercent,
    this.options = const [],
    this.chars = const [],
  });

  final String id;
  final String name;
  final String label;
  final bool isButton;
  final SourceLoginRowKind kind;
  final String inputType;
  final String initialValue;
  final String hint;
  final bool obscure;
  final String action;
  final double? basisPercent;
  final List<SourceLoginOption> options;

  /// Legado `RowUi.chars`: a list, not a regex string. For select rows each
  /// non-null entry is both the displayed label and the submitted value;
  /// for toggle rows the list is the cycle of values. Null entries are kept
  /// as placeholders in this raw list and ignored when building choices.
  final List<String?> chars;

  List<String> get charValues =>
      chars.whereType<String>().toList(growable: false);

  bool get isInput => kind == SourceLoginRowKind.input;
  bool get isSelect => kind == SourceLoginRowKind.select;
  bool get isToggle => kind == SourceLoginRowKind.toggle;

  /// Static text row (Max `type: "label"`): display only, excluded
  /// from [SourceLoginPanel.fields] and never an input.
  bool get isLabel => kind == SourceLoginRowKind.label;
  bool get isCode => isInput && inputType == 'code';

  /// `layout_flexBasisPercent` is a percentage in Legado (50 means half a
  /// row), while a few exported sources store a 0..1 fraction.
  double get widthFraction {
    final basis = basisPercent;
    if (basis != null && basis > 0) {
      final fraction = basis > 1 ? basis / 100 : basis;
      return fraction.clamp(0.1, 1.0).toDouble();
    }
    return isButton ? 0.5 : 1.0;
  }
}

typedef SourceLoginField = SourceLoginRow;

class SourceLoginPanel {
  const SourceLoginPanel({
    required this.rows,
    required this.submitLabel,
    this.dynamicExpression = '',
  });

  final List<SourceLoginRow> rows;
  final String submitLabel;

  /// A non-JSON `loginUi` expression. The drawer evaluates it through the
  /// engine and replaces the rows without losing the current text fields.
  final String dynamicExpression;

  bool get isDynamic => dynamicExpression.trim().isNotEmpty;
  List<SourceLoginRow> get fields => rows
      .where((r) => r.isInput || r.isSelect || r.isToggle)
      .toList(growable: false);
  List<SourceLoginRow> get inputs =>
      rows.where((r) => r.isInput).toList(growable: false);
  List<SourceLoginRow> get buttons =>
      rows.where((r) => r.isButton).toList(growable: false);
}

List<String?> _charsOf(Object? value) {
  if (value is List) {
    return List<String?>.unmodifiable([
      for (final item in value) item?.toString(),
    ]);
  }
  // Be tolerant of older exports that serialised the list as JSON text,
  // but never turn a List.toString() value into fake options.
  if (value is String) {
    final trimmed = value.trim();
    if (trimmed.startsWith('[') && trimmed.endsWith(']')) {
      try {
        final decoded = jsonDecode(trimmed);
        if (decoded is List) {
          return List<String?>.unmodifiable([
            for (final item in decoded) item?.toString(),
          ]);
        }
      } catch (_) {}
    }
  }
  return const <String?>[];
}

/// Legado Max v1 `options`: the candidate list for select/toggle
/// rows, taking priority over `chars` when present and non-empty.
/// Tolerated shapes: a list of scalars (value == label), a list of
/// `{value, label|title|name|text}` maps, a `{value: label}` map,
/// or any of those JSON-encoded as a string. Returns null when the
/// row declares no usable options, so callers fall back to chars.
List<SourceLoginOption>? _optionsOf(Object? value) {
  Object? node = value;
  if (node is String) {
    final trimmed = node.trim();
    if (trimmed.isEmpty) return null;
    try {
      node = jsonDecode(trimmed);
    } catch (_) {
      return null;
    }
  }
  final out = <SourceLoginOption>[];
  if (node is Map) {
    for (final entry in node.entries) {
      final optionValue = entry.key.toString();
      final label = (entry.value ?? '').toString();
      if (optionValue.isEmpty && label.isEmpty) continue;
      out.add(
        SourceLoginOption(
          value: optionValue,
          label: label.isEmpty ? optionValue : label,
        ),
      );
    }
  } else if (node is List) {
    for (final item in node) {
      if (item == null) continue;
      if (item is Map) {
        final optionValue =
            (item['value'] ??
                    item['name'] ??
                    item['title'] ??
                    item['label'] ??
                    item['text'] ??
                    '')
                .toString();
        final label =
            (item['label'] ??
                    item['title'] ??
                    item['name'] ??
                    item['text'] ??
                    optionValue)
                .toString();
        if (optionValue.isEmpty && label.isEmpty) continue;
        out.add(
          SourceLoginOption(
            value: optionValue.isEmpty ? label : optionValue,
            label: label.isEmpty ? optionValue : label,
          ),
        );
      } else {
        final text = item.toString();
        if (text.isEmpty) continue;
        out.add(SourceLoginOption(value: text, label: text));
      }
    }
  }
  return out.isEmpty ? null : List.unmodifiable(out);
}

double? _basisOf(Map<dynamic, dynamic> raw) {
  final style = raw['style'];
  if (style is! Map) return null;
  final value = style['layout_flexBasisPercent'];
  if (value is num) return value.toDouble();
  return double.tryParse((value ?? '').toString());
}

List<SourceLoginRow> _rowsFrom(Object? node) {
  final rows = <SourceLoginRow>[];

  void add(Map<dynamic, dynamic> raw, {int depth = 0}) {
    if (depth > 12) return;
    final rawType = raw['type'];
    final type = (rawType ?? 'text').toString().trim().toLowerCase();
    final typeDefault = type == 'submit' ? 'button' : type;
    final rawName =
        raw['name'] ?? raw['title'] ?? raw['label'] ?? raw['id'] ?? raw['key'];
    final name = (rawName ?? '').toString();
    if (name.trim().isEmpty) return;
    final id = (raw['id'] ?? raw['key'] ?? name).toString();
    final basis = _basisOf(raw);
    final rawViewName = raw['viewName'];
    final viewName = rawViewName == null ? '' : rawViewName.toString().trim();
    final label = viewName.isNotEmpty ? viewName : name;
    final chars = _charsOf(raw['chars']);
    final usableChars = chars.whereType<String>().toList(growable: false);
    // Max v1: a declared `options` list is the candidate set for
    // select/toggle rows and wins over `chars`.
    final declaredOptions = _optionsOf(raw['options']);
    final candidateValues = declaredOptions != null
        ? declaredOptions.map((o) => o.value).toList(growable: false)
        : usableChars;
    // Toggle rendering cycles through charValues, so when options
    // win, chars mirrors the option values to stay in sync.
    final effectiveChars = declaredOptions != null
        ? List<String?>.unmodifiable(candidateValues)
        : chars;

    if (typeDefault == 'label') {
      // Static text only: marked [SourceLoginRowKind.label] so it
      // is excluded from fields/inputs; the renderer shows the
      // label text instead of a text field.
      rows.add(
        SourceLoginRow(
          id: 'label:$id',
          name: name,
          label: label,
          isButton: false,
          kind: SourceLoginRowKind.label,
          inputType: 'label',
          initialValue: (raw['default'] ?? raw['value'] ?? '').toString(),
          basisPercent: basis,
        ),
      );
      return;
    }

    if (typeDefault == 'toggle') {
      final rawDefault = raw['default'];
      final defaultText = rawDefault == null ? '' : rawDefault.toString();
      rows.add(
        SourceLoginRow(
          id: 'toggle:$id',
          name: name,
          label: label,
          isButton: false,
          kind: SourceLoginRowKind.toggle,
          inputType: 'toggle',
          initialValue: defaultText.isNotEmpty
              ? defaultText
              : (candidateValues.isEmpty ? '' : candidateValues.first),
          action: (raw['action'] ?? '').toString(),
          basisPercent: basis,
          options: declaredOptions ?? const [],
          chars: effectiveChars,
        ),
      );
      return;
    }

    if (typeDefault == 'button') {
      rows.add(
        SourceLoginRow(
          id: 'button:$id',
          name: name,
          label: label,
          isButton: true,
          kind: SourceLoginRowKind.button,
          action: (raw['action'] ?? '').toString(),
          basisPercent: basis,
        ),
      );
      return;
    }

    if (typeDefault == 'select') {
      // Classic Legado select rows are self-describing: chars is
      // the complete list of choices. Max v1 rows may instead
      // declare `options`, which then wins over chars.
      final options =
          declaredOptions ??
          [
            for (final value in usableChars)
              SourceLoginOption(value: value, label: value),
          ];
      final rawDefault = raw['default'];
      final defaultText = rawDefault == null ? '' : rawDefault.toString();
      final initial = defaultText.isNotEmpty
          ? defaultText
          : (candidateValues.isEmpty ? '' : candidateValues.first);
      rows.add(
        SourceLoginRow(
          id: id,
          name: name,
          label: label,
          isButton: false,
          kind: SourceLoginRowKind.select,
          inputType: 'select',
          initialValue: initial.isNotEmpty
              ? initial
              : (options.isEmpty ? '' : options.first.value),
          hint: (raw['hint'] ?? raw['placeholder'] ?? '').toString(),
          action: (raw['action'] ?? '').toString(),
          basisPercent: basis,
          options: List.unmodifiable(options),
          chars: effectiveChars,
        ),
      );
      return;
    }

    // Legado falls back to a plain text row for unknown types. Keeping that
    // behaviour is preferable to silently dropping an account field.
    final isPassword = typeDefault == 'password';
    final obscureValue = raw['obscure'];
    rows.add(
      SourceLoginRow(
        id: id,
        name: name,
        label: label,
        isButton: false,
        kind: SourceLoginRowKind.input,
        inputType: typeDefault.isEmpty ? 'text' : typeDefault,
        initialValue:
            (raw['defaultValue'] ?? raw['default'] ?? raw['value'] ?? '')
                .toString(),
        hint: (raw['hint'] ?? raw['placeholder'] ?? raw['tip'] ?? '')
            .toString(),
        obscure: obscureValue is bool ? obscureValue : isPassword,
        action: (raw['action'] ?? '').toString(),
        basisPercent: basis,
        chars: chars,
      ),
    );
  }

  void collect(Object? value, {int depth = 0}) {
    if (depth > 16) return;
    if (value is String) {
      try {
        collect(jsonDecode(value), depth: depth + 1);
      } catch (_) {}
      return;
    }
    if (value is List) {
      for (final item in value) {
        if (item is Map) add(item);
      }
      return;
    }
    if (value is! Map) return;
    final hasOwnType = value.containsKey('type');
    final hasNested =
        value.containsKey('fields') ||
        value.containsKey('rows') ||
        value.containsKey('items') ||
        value.containsKey('ui');
    if (hasOwnType && !hasNested) add(value);
    for (final key in const [
      'fields',
      'rows',
      'body',
      'items',
      'elements',
      'ui',
    ]) {
      collect(value[key], depth: depth + 1);
    }
    final buttons = value['buttons'];
    if (buttons is List) {
      for (final button in buttons) {
        if (button is Map) add(button);
      }
    }
  }

  collect(node);
  return rows;
}

SourceLoginPanel _panelFromValue(
  Object? value, {
  required String submitLabel,
  String dynamicExpression = '',
  bool legacyFields = false,
}) {
  var rows = _rowsFrom(value);
  final emptyActionLabels = rows
      .where((r) => r.isButton && r.action.trim().isEmpty)
      .map((r) => r.label)
      .toList();
  var label = submitLabel;
  if (legacyFields && emptyActionLabels.isNotEmpty) {
    // Moli's pre-Legado loginUiConfig used an action-less button as the
    // confirm button. Keep those existing sources usable; real Legado
    // `loginUi` rows with an empty action below stay visible but disabled.
    label = emptyActionLabels.first;
    rows = rows
        .where((r) => !(r.isButton && r.action.trim().isEmpty))
        .toList(growable: false);
  }
  return SourceLoginPanel(
    rows: List.unmodifiable(rows),
    submitLabel: label,
    dynamicExpression: dynamicExpression,
  );
}

/// Parses a value returned by a dynamic `@js:` loginUi expression.
SourceLoginPanel parseSourceLoginPanelValue(Object? value) =>
    _panelFromValue(value, submitLabel: '登录');

/// Parses the static JSON forms of Legado's `loginUiConfig` / `loginUi`.
/// A non-JSON `loginUi` is reported through [SourceLoginPanel.dynamicExpression]
/// so the drawer can evaluate it with the engine.
SourceLoginPanel parseSourceLoginPanel(BookSource source) {
  Object? parsed;
  var found = false;
  var legacyFields = false;
  for (final text in [source.loginUiConfig, source.loginUi]) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) continue;
    try {
      parsed = jsonDecode(trimmed);
      found = true;
      legacyFields =
          text == source.loginUiConfig &&
          source.loginUiConfig.trim().isNotEmpty;
      break;
    } catch (_) {
      // Keep looking for a valid legacy config before treating it as JS.
    }
  }
  if (found) {
    return _panelFromValue(
      parsed,
      submitLabel: '登录',
      legacyFields: legacyFields,
    );
  }
  final dynamicExpression = source.loginUi.trim().isNotEmpty
      ? source.loginUi.trim()
      : (source.loginUiConfig.trim().isNotEmpty
            ? source.loginUiConfig.trim()
            : '');
  return _panelFromValue(
    null,
    submitLabel: '登录',
    dynamicExpression: dynamicExpression,
  );
}
