import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import '../../widgets/moli_spinner.dart';

import 'package:provider/provider.dart';

import '../../core/app_theme.dart';
import '../../widgets/floating_button.dart';
import '../../widgets/moli_sheet.dart';
import '../../widgets/moli_snackbar.dart';
import '../browser/moli_browser_screen.dart';
import '../library/library_controller.dart';
import 'book_source.dart';
import 'source_login_model.dart';
import 'source_service.dart';
import 'source_store.dart';

export 'source_login_model.dart';

/// Opens the source's login panel in the standard bottom drawer.
/// Returns true only after an explicit confirmed login or a normal
/// return from the source's login()/button action. Opening and dismissing
/// a WebView is never a success by itself.
Future<bool> showSourceLoginSheet(
  BuildContext context,
  BookSource source,
) async {
  final submitted = await showMoliSheet<bool>(
    context: context,
    builder: (_) => SourceLoginSheet(source: source),
  );
  if (submitted == true && context.mounted) {
    showMoliSnackBar(context, '登录已提交，正在刷新');
  }
  return submitted == true;
}

/// Neutral grey pill fill shared by every row in the login panel, matching
/// the reference app's light (#E4E4E4) and dark grey controls.
Color _neutralPillFill(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark
    ? const Color(0xFF2A3446)
    : const Color(0xFFE7E9ED);

/// M3 login drawer that follows Legado's dynamic login dialog contract:
/// inputs/selects/code fields, buttons with actions, RowUi groups and
/// dynamic `loginUi` expressions. Values are keyed by `RowUi.name` and are
/// saved before such actions, without trimming user input silently.
class SourceLoginSheet extends StatefulWidget {
  const SourceLoginSheet({
    super.key,
    required this.source,
    this.actionRunner,
    this.dynamicUiLoader,
    this.externalUrlOpener,
  });

  final BookSource source;

  /// Back-compatible test seam: runs an action and returns toast messages.
  final Future<List<String>> Function(
    String action,
    Map<String, String> loginInfo,
  )?
  actionRunner;

  /// Optional engine seam for hosts that expose dynamic `loginUi` plus
  /// `java.upLoginData/reLoginView`. The default evaluator uses
  /// `LegadoEngine.evaluate('@js: ...')`.
  final Future<Object?> Function(
    String expression,
    Map<String, String> loginInfo,
  )?
  dynamicUiLoader;

  /// Optional system-browser seam. When absent an absolute URL is opened in
  /// the built-in browser instead of being evaluated as JavaScript.
  final Future<void> Function(BuildContext context, Uri uri)? externalUrlOpener;

  @override
  State<SourceLoginSheet> createState() => _SourceLoginSheetState();
}

class _SourceLoginSheetState extends State<SourceLoginSheet> {
  late SourceLoginPanel _panel;
  final Map<String, TextEditingController> _controllers = {};
  final Map<String, String> _selected = {};
  final Map<String, bool> _obscured = {};
  bool _busy = false;
  bool _loadingPanel = false;
  bool _dynamicFailed = false;
  String? _status;
  bool _statusIsError = false;

  @override
  void initState() {
    super.initState();
    _panel = parseSourceLoginPanel(widget.source);
    _loadingPanel = _panel.isDynamic;
    _syncRows();
    if (_panel.isDynamic) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _loadDynamicPanel());
    }
  }

  Map<String, String> _savedInfo() {
    final raw = BookSourceStore.instance.loginInfo(widget.source.bookSourceUrl);
    if (raw == null || raw.trim().isEmpty) return const {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return {
          for (final entry in decoded.entries)
            entry.key.toString(): entry.value.toString(),
        };
      }
    } catch (_) {}
    return const {};
  }

  Timer? _inputActionTimer;

  /// `java.reLoginView()`/`java.reUiView()`/`java.upLoginData()` calls reported
  /// by the engine while a login action ran. They are applied once the action
  /// finishes, mirroring Legado's `reUiView`/`handleUpUiData` callbacks.
  bool _reLoginViewPending = false;
  bool _reLoginViewDelta = false;
  bool _upLoginDataPending = false;

  /// Create/reconcile controllers without clearing text that the user has
  /// already entered (important when a dynamic panel reloads its rows).
  /// [refreshValues] re-reads saved loginInfo after an action
  /// (`java.upLoginData` / `source.putLoginInfo`) so the panel mirrors it.
  void _syncRows({bool refreshValues = false}) {
    final inputs = _panel.inputs;
    final wanted = {for (final row in inputs) row.id};
    final removed = _controllers.keys
        .where((id) => !wanted.contains(id))
        .toList();
    for (final id in removed) {
      _controllers.remove(id)?.dispose();
    }
    final saved = _savedInfo();
    for (final row in inputs) {
      final savedText = saved[row.name] ?? row.initialValue;
      final existing = _controllers[row.id];
      if (existing == null) {
        _controllers[row.id] = TextEditingController(text: savedText);
      } else if (refreshValues && existing.text != savedText) {
        existing.text = savedText;
      }
      _obscured.putIfAbsent(row.id, () => row.obscure);
    }
    for (final row in _panel.fields.where((r) => r.isSelect || r.isToggle)) {
      final values = row.isSelect
          ? row.options.map((o) => o.value).toList(growable: false)
          : row.charValues;
      if (refreshValues) {
        // Saved loginInfo always wins. For a fresh form the row default wins,
        // then the first entry of Legado's chars list.
        _selected[row.id] = resolveSourceLoginValue(
          values: values,
          saved: saved[row.name],
          defaultValue: row.initialValue,
        );
      } else if (values.isEmpty) {
        _selected.putIfAbsent(row.id, () => saved[row.name] ?? '');
      } else if (!_selected.containsKey(row.id)) {
        _selected[row.id] = resolveSourceLoginValue(
          values: values,
          saved: saved[row.name],
          defaultValue: row.initialValue,
        );
      }
    }
  }

  @override
  void dispose() {
    _inputActionTimer?.cancel();
    for (final controller in _controllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  Map<String, String> _formValues() => <String, String>{
    for (final row in _panel.fields)
      row.name: row.isInput
          ? (_controllers[row.id]?.text ?? '')
          : (_selected[row.id] ?? row.initialValue),
  };

  Future<void> _saveInfo(Map<String, String> values) => BookSourceStore.instance
      .setLoginInfo(widget.source.bookSourceUrl, jsonEncode(values));

  Future<Object?> _evaluateDynamic(
    String expression,
    Map<String, String> saved,
  ) {
    final loader = widget.dynamicUiLoader;
    if (loader != null) return loader(expression, saved);
    final service = SourceService.instanceFor(
      context.read<LibraryController>().repository,
    );
    var script = expression.trim();
    if (script.startsWith('@js:')) {
      script = script.substring(4).trim();
    } else if (script.startsWith('<js>') && script.endsWith('</js>')) {
      script = script.substring(4, script.length - 5).trim();
    }
    return Future<Object?>.sync(
      () => service
          .engineFor(widget.source)
          .evaluate(
            '@js: $script',
            extra: {
              'loginInfo': saved,
              'book': null,
              'chapter': null,
              'isLongClick': false,
            },
          ),
    );
  }

  Future<void> _loadDynamicPanel({bool refreshValues = false}) async {
    if (!mounted) return;
    final saved = _savedInfo();
    try {
      final value = await _evaluateDynamic(_panel.dynamicExpression, saved);
      if (!mounted) return;
      final next = parseSourceLoginPanelValue(value);
      if (next.rows.isEmpty) {
        throw const FormatException('动态 loginUi 没有返回任何可渲染字段');
      }
      setState(() {
        // Keep the dynamic expression: reLoginView()/refreshExplore() must
        // still know this panel is re-evaluated rather than static.
        _panel = SourceLoginPanel(
          rows: next.rows,
          submitLabel: next.submitLabel,
          dynamicExpression: _panel.dynamicExpression,
        );
        _syncRows(refreshValues: refreshValues);
        _loadingPanel = false;
        _dynamicFailed = false;
        _statusIsError = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loadingPanel = false;
        _dynamicFailed = true;
        _status = '动态登录面板加载失败：$error';
        _statusIsError = true;
      });
    }
  }

  Future<void> _applyPendingUiHooks() async {
    final reload = _reLoginViewPending;
    final delta = _reLoginViewDelta;
    final refresh = _upLoginDataPending;
    _reLoginViewPending = false;
    _reLoginViewDelta = false;
    _upLoginDataPending = false;
    if (!mounted || (!reload && !refresh)) return;
    if (reload && _panel.isDynamic) {
      await _loadDynamicPanel(refreshValues: refresh || !delta);
      return;
    }
    if (refresh || reload) {
      setState(() => _syncRows(refreshValues: true));
    }
  }

  Future<List<String>> _runAction(
    String action,
    Map<String, String> values,
  ) async {
    final runner = widget.actionRunner;
    if (runner != null) return runner(action, values);
    final service = SourceService.instanceFor(
      context.read<LibraryController>().repository,
    );
    final engine = service.engineFor(widget.source);
    // Binding through the engine keeps the action values scoped to this
    // evaluation. `throwOnError` distinguishes a thrown JS error (or an
    // undefined login()) from a successful call that merely printed a toast.
    final toasts = await engine.runLoginAction(
      action,
      loginInfo: values,
      throwOnError: true,
      bindings: <String, dynamic>{
        'result': values,
        'book': null,
        'chapter': null,
        'isLongClick': false,
      },
    );
    if (engine.js.reLoginViewRequested) {
      _reLoginViewPending = true;
      _reLoginViewDelta = engine.js.reLoginViewDelta;
    }
    if (engine.js.upLoginDataRequested) _upLoginDataPending = true;
    return toasts;
  }

  /// Runs a row's inline `action` (text field debounce, select change, toggle
  /// tap) the Legado way: save the form first so `result`/`loginInfo` and
  /// `source.getLoginInfo()` are current, execute, then apply UI callbacks.
  Future<void> _runRowAction(SourceLoginRow row) async {
    final action = row.action.trim();
    if (action.isEmpty || _busy) return;
    _inputActionTimer?.cancel();
    final values = _formValues();
    await _saveInfo(values);
    if (!mounted) return;
    if (_isAbsoluteHttpUrl(action)) {
      await _openAbsoluteAction(row);
      return;
    }
    setState(() {
      _busy = true;
      _status = null;
      _statusIsError = false;
    });
    try {
      final toasts = await _runAction(action, values);
      if (!mounted) return;
      setState(() {
        _busy = false;
        if (toasts.isNotEmpty) _status = toasts.last;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _status = '执行失败：$error';
        _statusIsError = true;
      });
    }
    await _applyPendingUiHooks();
  }

  bool _isAbsoluteHttpUrl(String value) {
    final uri = Uri.tryParse(value.trim());
    return uri != null &&
        (uri.scheme == 'http' || uri.scheme == 'https') &&
        uri.hasAuthority;
  }

  Future<void> _openAbsoluteAction(SourceLoginRow button) async {
    final uri = Uri.tryParse(button.action.trim());
    if (uri == null) return;
    final opener = widget.externalUrlOpener;
    if (opener != null) {
      await opener(context, uri);
      return;
    }
    await openMoliBrowser(
      context,
      url: uri.toString(),
      title: button.label.isEmpty ? '书源登录' : button.label,
    );
  }

  Future<void> _pressButton(SourceLoginRow button) async {
    if (_busy || button.action.trim().isEmpty) return;
    FocusScope.of(context).unfocus();
    _inputActionTimer?.cancel();
    setState(() {
      _busy = true;
      _status = null;
      _statusIsError = false;
    });
    try {
      final values = _formValues();
      await _saveInfo(values);
      if (_isAbsoluteHttpUrl(button.action)) {
        await _openAbsoluteAction(button);
        if (!mounted) return;
        setState(() {
          _busy = false;
          _status = '已打开登录页面';
        });
        return;
      }
      final toasts = await _runAction(button.action, values);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _status = toasts.isEmpty ? '已执行「${button.label}」' : toasts.last;
        _statusIsError = false;
      });
      await _applyPendingUiHooks();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _status = '执行失败：$error';
        _statusIsError = true;
      });
    }
  }

  Future<void> _openWebLogin() async {
    final source = widget.source;
    final confirmed = await openMoliBrowser(
      context,
      url: source.loginUrl,
      title: '${source.bookSourceName} · 登录',
      harvestCookies: source.enabledCookieJar,
      loginMode: true,
      initialHeaders: source.header,
    );
    if (!mounted) return;
    if (confirmed) {
      Navigator.of(context).pop(true);
    } else {
      setState(() {
        _status = '尚未确认登录，可重新打开网页登录';
        _statusIsError = false;
      });
    }
  }

  Future<void> _confirm() async {
    if (_busy) return;
    _inputActionTimer?.cancel();
    final source = widget.source;
    final webLogin = source.loginUrlIsWebPage;
    // A loginUrl page is always handled by the login WebView. Legado does
    // not guess a form POST endpoint or treat an HTTP success as login.
    if (webLogin) {
      await _openWebLogin();
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _status = null;
      _statusIsError = false;
    });
    try {
      final values = _formValues();
      await _saveInfo(values);
      if (source.loginUrlIsScript) {
        // Unlike the old engine fallback, an absent login() is an explicit
        // failure. A thrown JS error also reaches this catch and never pops.
        final toasts = await _runAction(
          "if (typeof login !== 'function') throw new Error('书源未定义 login()');\n"
          'login();',
          values,
        );
        if (!mounted) return;
        if (toasts.isNotEmpty) {
          // Toasts are informational messages, not a failure/success switch.
          // The script returned normally, so login completed.
        }
        Navigator.of(context).pop(true);
        return;
      }
      // No runnable login script: saving the form values is the whole
      // action, matching Legado's manual-login data sources.
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _status = '登录失败：$error';
        _statusIsError = true;
      });
    }
  }

  Widget _buildInput(SourceLoginRow row, ColorScheme scheme) {
    final isCode = row.isCode;
    final isNumber =
        row.inputType == 'number' ||
        row.inputType == 'tel' ||
        row.inputType == 'phone';
    return TextField(
      key: ValueKey('source-login-field-${row.id}'),
      controller: _controllers[row.id],
      obscureText: _obscured[row.id] ?? row.obscure,
      enableSuggestions: !(_obscured[row.id] ?? row.obscure),
      autocorrect: false,
      keyboardType: isNumber
          ? TextInputType.phone
          : row.inputType == 'email'
          ? TextInputType.emailAddress
          : row.inputType == 'url'
          ? TextInputType.url
          : isCode
          ? TextInputType.number
          : TextInputType.text,
      textInputAction: TextInputAction.next,
      onChanged: (_) {
        if (_status != null) setState(() => _status = null);
        // Legado runs a text row's action 600ms after the last edit.
        if (row.action.trim().isEmpty) return;
        _inputActionTimer?.cancel();
        _inputActionTimer = Timer(const Duration(milliseconds: 600), () {
          if (!mounted) return;
          _runRowAction(row);
        });
      },
      decoration: InputDecoration(
        labelText: row.label,
        hintText: row.hint.isEmpty ? null : row.hint,
        prefixIcon: isCode
            ? const Icon(Icons.verified_user_outlined, size: 19)
            : null,
        suffixIcon: row.obscure
            ? IconButton(
                tooltip: (_obscured[row.id] ?? true) ? '显示' : '隐藏',
                icon: Icon(
                  (_obscured[row.id] ?? true)
                      ? Icons.visibility_off_rounded
                      : Icons.visibility_rounded,
                  size: 19,
                ),
                onPressed: () {
                  setState(() {
                    _obscured[row.id] = !(_obscured[row.id] ?? true);
                  });
                },
              )
            : null,
        floatingLabelBehavior: FloatingLabelBehavior.always,
        labelStyle: MoliType.sans(
          fontSize: 12.5,
          fontWeight: FontWeight.w600,
          color: scheme.primary,
        ),
        border: InputBorder.none,
        enabledBorder: InputBorder.none,
        focusedBorder: InputBorder.none,
        filled: false,
        isDense: true,
        contentPadding: const EdgeInsets.fromLTRB(0, 6, 0, 8),
      ),
      style: MoliType.sans(
        fontSize: 18,
        fontWeight: FontWeight.w500,
        color: scheme.onSurface,
      ),
    );
  }

  Widget _buildSelect(SourceLoginRow row, ColorScheme scheme) {
    final options = row.options;
    final current = _selected[row.id] ?? row.initialValue;
    final valid = options.any((o) => o.value == current) ? current : null;
    return DropdownButtonFormField<String>(
      key: ValueKey('source-login-field-${row.id}'),
      initialValue: valid,
      isExpanded: true,
      items: [
        for (final option in options)
          DropdownMenuItem<String>(
            value: option.value,
            child: Text(option.label, overflow: TextOverflow.ellipsis),
          ),
      ],
      onChanged: _busy || options.isEmpty
          ? null
          : (value) {
              if (value == null) return;
              setState(() => _selected[row.id] = value);
              // Legado runs a select row's action immediately on selection.
              if (row.action.trim().isNotEmpty) _runRowAction(row);
            },
      decoration: InputDecoration(
        labelText: row.label,
        floatingLabelBehavior: FloatingLabelBehavior.always,
        labelStyle: MoliType.sans(
          fontSize: 12.5,
          fontWeight: FontWeight.w600,
          color: scheme.primary,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(24),
          borderSide: BorderSide.none,
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(24),
          borderSide: BorderSide.none,
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(24),
          borderSide: BorderSide(color: scheme.primary, width: 1.2),
        ),
        filled: true,
        fillColor: _neutralPillFill(context),
        isDense: true,
        contentPadding: const EdgeInsets.fromLTRB(16, 8, 12, 8),
      ),
      style: MoliType.sans(
        fontSize: 15,
        fontWeight: FontWeight.w500,
        color: scheme.onSurface,
      ),
    );
  }

  /// Neutral grey pills matching the reference login panel (never the
  /// accent-filled tonal buttons that turned every row blue and clipped
  /// labels to one character).
  Widget _buildToggle(SourceLoginRow row, ColorScheme scheme) {
    final values = row.charValues;
    final current = _selected[row.id] ?? row.initialValue;
    final enabled = !_busy && values.isNotEmpty;
    final foreground = scheme.onSurface;
    return Material(
      color: _neutralPillFill(context),
      shape: const StadiumBorder(),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: ValueKey('source-login-toggle-${row.id}'),
        onTap: enabled
            ? () {
                setState(() {
                  _selected[row.id] = nextSourceLoginValue(
                    values: values,
                    current: current,
                  );
                });
                // Legado toggles the value and then runs the row action.
                if (row.action.trim().isNotEmpty) _runRowAction(row);
              }
            : null,
        child: SizedBox(
          height: 48,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Flexible(
                  child: Text(
                    current.isEmpty ? row.label : '${row.label}：',
                    maxLines: 1,
                    softWrap: false,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: MoliType.sans(
                      fontSize: 15,
                      fontWeight: FontWeight.w500,
                      color: foreground,
                      height: 1.2,
                    ),
                  ),
                ),
                if (current.isNotEmpty)
                  Text(
                    current,
                    key: ValueKey('source-login-toggle-value-${row.id}'),
                    maxLines: 1,
                    softWrap: false,
                    style: MoliType.sans(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: foreground,
                      height: 1.2,
                    ),
                  ),
                const SizedBox(width: 6),
                Icon(
                  Icons.swap_horiz_rounded,
                  size: 16,
                  color: scheme.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildButton(SourceLoginRow row, ColorScheme scheme) {
    final enabled = !_busy && row.action.trim().isNotEmpty;
    return Material(
      color: _neutralPillFill(context),
      shape: const StadiumBorder(),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: ValueKey('source-login-button-${row.label}'),
        onTap: enabled ? () => _pressButton(row) : null,
        child: SizedBox(
          height: 48,
          child: Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Text(
                row.label,
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: MoliType.sans(
                  fontSize: 15,
                  fontWeight: FontWeight.w500,
                  color: scheme.onSurface,
                  height: 1.2,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final source = widget.source;
    final name = source.bookSourceName.isEmpty
        ? '书源登录'
        : '${source.bookSourceName} · 登录';
    final webLogin = source.loginUrlIsWebPage;
    final canConfirm =
        _panel.rows.isNotEmpty &&
        (_panel.fields.isNotEmpty || source.loginUrlIsScript || !webLogin);
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
        child: Column(
          key: const ValueKey('source-login-sheet'),
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: MoliFloatingCapsule(
                hugWidth: true,
                alignment: Alignment.center,
                child: Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: MoliType.sans(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: scheme.onSurface,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 10),
            Text(
              webLogin ? '登录信息仅保存在本机；网页登录完成后请回到这里确认。' : '登录信息仅保存在本机，下次自动填好。',
              textAlign: TextAlign.center,
              style: MoliType.sans(
                fontSize: 13,
                height: 1.5,
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 18),
            if (_loadingPanel)
              Center(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 18),
                  child: Column(
                    children: [
                      const SizedBox(
                        width: 22,
                        height: 22,
                        child: MoliSpinner(strokeWidth: 2),
                      ),
                      const SizedBox(height: 10),
                      Text(
                        '正在准备登录面板…',
                        style: MoliType.sans(
                          fontSize: 13,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              )
            else if (_panel.rows.isEmpty && !webLogin && !_dynamicFailed)
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: scheme.outlineVariant),
                ),
                child: Text(
                  source.supportsLogin
                      ? '该书源的登录在脚本里完成，搜索或发现时会自动执行登录校验。'
                      : '该书源没有声明登录面板。',
                  style: MoliType.sans(
                    fontSize: 13.5,
                    height: 1.55,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              )
            else if (_panel.rows.isNotEmpty)
              LayoutBuilder(
                builder: (context, constraints) {
                  const gap = 12.0;
                  final width = constraints.maxWidth;
                  return Wrap(
                    spacing: gap,
                    runSpacing: 12,
                    children: [
                      for (final row in _panel.rows)
                        SizedBox(
                          width: row.widthFraction >= 1
                              ? width
                              : (width - gap) * row.widthFraction - gap / 2,
                          child: row.isToggle
                              ? _buildToggle(row, scheme)
                              : row.isButton
                              ? _buildButton(row, scheme)
                              : row.isSelect
                              ? _buildSelect(row, scheme)
                              : _buildInput(row, scheme),
                        ),
                    ],
                  );
                },
              ),
            if (_dynamicFailed) ...[
              const SizedBox(height: 12),
              Center(
                child: MoliFloatingCapsule(
                  hugWidth: true,
                  child: TextButton.icon(
                    key: const ValueKey('source-login-retry'),
                    onPressed: _busy
                        ? null
                        : () {
                            setState(() {
                              _loadingPanel = true;
                              _dynamicFailed = false;
                              _status = null;
                            });
                            _loadDynamicPanel();
                          },
                    icon: const Icon(Icons.refresh_rounded, size: 18),
                    label: const Text('重试加载登录面板'),
                  ),
                ),
              ),
            ],
            const SizedBox(height: 16),
            if (canConfirm && !_loadingPanel)
              FilledButton(
                key: const ValueKey('source-login-submit'),
                onPressed: _busy ? null : _confirm,
                child: _busy
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: MoliSpinner(strokeWidth: 2),
                      )
                    : Text(_panel.submitLabel),
              ),
            if (webLogin) ...[
              if (canConfirm && !_loadingPanel) const SizedBox(height: 10),
              OutlinedButton.icon(
                key: const ValueKey('source-login-web'),
                onPressed: _busy
                    ? null
                    : () {
                        FocusScope.of(context).unfocus();
                        _openWebLogin();
                      },
                icon: const Icon(Icons.public_rounded, size: 18),
                label: const Text('网页登录'),
              ),
            ],
            if (_status != null) ...[
              const SizedBox(height: 12),
              Text(
                _status!,
                key: const ValueKey('source-login-status'),
                textAlign: TextAlign.center,
                style: MoliType.sans(
                  fontSize: 13,
                  height: 1.5,
                  color: _statusIsError
                      ? scheme.error
                      : scheme.onSurfaceVariant,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
