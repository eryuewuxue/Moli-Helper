import 'dart:convert';

import 'book_source.dart';

/// The row kinds Legado's `RowUi` uses. Unknown input types degrade to text.
enum SourceLoginRowKind { input, select, button, toggle }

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
              : (usableChars.isEmpty ? '' : usableChars.first),
          action: (raw['action'] ?? '').toString(),
          basisPercent: basis,
          chars: chars,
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
      // Select rows are self-describing in Legado: chars is the complete
      // list of choices (there is no options/items object schema).
      final options = [
        for (final value in usableChars)
          SourceLoginOption(value: value, label: value),
      ];
      final rawDefault = raw['default'];
      final defaultText = rawDefault == null ? '' : rawDefault.toString();
      final initial = defaultText.isNotEmpty
          ? defaultText
          : (usableChars.isEmpty ? '' : usableChars.first);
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
          chars: chars,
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
