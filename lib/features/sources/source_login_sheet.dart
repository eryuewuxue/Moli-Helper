import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/app_theme.dart';
import '../../widgets/floating_button.dart';
import '../../widgets/moli_sheet.dart';
import '../../widgets/moli_snackbar.dart';
import '../browser/moli_browser_screen.dart';
import '../library/library_controller.dart';
import 'book_source.dart';
import 'source_http.dart';
import 'source_service.dart';
import 'source_store.dart';

/// One row of a source's Legado `loginUi`: a text/password input
/// or a button whose [action] is a JS call into the functions
/// the source defines in `loginUrl` (script form) / jsLib.
/// [basisPercent] mirrors the source `style` weight
/// (`layout_flexBasisPercent`): inputs default full width,
/// buttons default half width (two per row), as in Sigma.
class SourceLoginRow {
  const SourceLoginRow({
    required this.id,
    required this.label,
    required this.isButton,
    this.initialValue = '',
    this.hint = '',
    this.obscure = false,
    this.action = '',
    this.basisPercent,
  });

  final String id;
  final String label;
  final bool isButton;
  final String initialValue;
  final String hint;
  final bool obscure;
  final String action;
  final double? basisPercent;

  double get widthFraction {
    final basis = basisPercent;
    if (basis != null && basis > 0) return basis.clamp(0.1, 1.0);
    return isButton ? 0.5 : 1.0;
  }
}

/// Back-compat view of one input row.
typedef SourceLoginField = SourceLoginRow;

class SourceLoginPanel {
  const SourceLoginPanel({required this.rows, required this.submitLabel});

  final List<SourceLoginRow> rows;
  final String submitLabel;

  List<SourceLoginRow> get fields =>
      rows.where((r) => !r.isButton).toList(growable: false);
  List<SourceLoginRow> get buttons =>
      rows.where((r) => r.isButton).toList(growable: false);
}

/// Parses Legado `loginUi` (and the older `loginUiConfig`
/// wrapper): an array of {name, type, action?, style?} rows.
/// A JS-string loginUi (dynamic dialog) is not guessed at.
SourceLoginPanel parseSourceLoginPanel(BookSource source) {
  final rows = <SourceLoginRow>[];
  final seen = <String>{};
  var submitLabel = '登录';

  double? basisOf(Map<dynamic, dynamic> raw) {
    final style = raw['style'];
    if (style is! Map) return null;
    final v = style['layout_flexBasisPercent'];
    if (v is num) return v.toDouble();
    return double.tryParse((v ?? '').toString());
  }

  void addRow(Map<dynamic, dynamic> raw) {
    final type = (raw['type'] ?? '').toString().trim().toLowerCase();
    final name = (raw['name'] ?? raw['label'] ?? raw['title'] ?? '')
        .toString()
        .trim();
    final id = (raw['id'] ?? raw['key'] ?? name).toString().trim();
    if (type == 'button' || type == 'submit') {
      if (name.isEmpty) return;
      final action = (raw['action'] ?? '').toString().trim();
      rows.add(
        SourceLoginRow(
          id: 'button:$name',
          label: name,
          isButton: true,
          action: action,
          basisPercent: basisOf(raw),
        ),
      );
      if (action.isEmpty) submitLabel = name;
      return;
    }
    const inputTypes = {
      'text',
      'password',
      'email',
      'number',
      'tel',
      'url',
      'search',
    };
    if (!inputTypes.contains(type) || id.isEmpty || seen.contains(id)) return;
    seen.add(id);
    rows.add(
      SourceLoginRow(
        id: id,
        label: name.isEmpty ? id : name,
        isButton: false,
        initialValue: (raw['default'] ?? raw['value'] ?? '').toString(),
        hint: (raw['hint'] ?? raw['placeholder'] ?? '').toString(),
        obscure: type == 'password',
        basisPercent: basisOf(raw),
      ),
    );
  }

  void collect(Object? node) {
    if (node is List) {
      for (final item in node) {
        if (item is Map) addRow(item);
      }
      return;
    }
    if (node is! Map) return;
    if (node.containsKey('type') &&
        node.containsKey('name') &&
        !node.containsKey('fields')) {
      addRow(node);
    }
    for (final key in const ['fields', 'body', 'items', 'elements', 'ui']) {
      collect(node[key]);
    }
    final buttons = node['buttons'];
    if (buttons is List) {
      for (final button in buttons) {
        if (button is Map) addRow(button);
      }
    }
  }

  void tryDecode(String text) {
    if (text.trim().isEmpty) return;
    try {
      collect(jsonDecode(text));
    } catch (_) {
      // A JavaScript/dynamic loginUi is not static JSON.
    }
  }

  tryDecode(source.loginUiConfig);
  tryDecode(source.loginUi);
  return SourceLoginPanel(rows: rows, submitLabel: submitLabel);
}

/// Opens the source's login panel in the standard bottom drawer.
/// Returns true when a login action/submit completed, so the
/// caller (discover) can refresh with the new session.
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

/// Login drawer aligned with Legado/Sigma behaviour:
/// * loginUi rows render in source order with style weights;
///   saved loginInfo prefills the inputs.
/// * A button with an `action` saves the form as loginInfo and
///   runs the action JS (loginUrl script + jsLib) through the
///   engine — java.ajax / cookie / source.getLoginInfoMap and
///   java.longToast feedback all work there.
/// * The plain confirm button saves loginInfo and runs the
///   script's `login()` when loginUrl is a script, or posts the
///   form to a web loginUrl.
/// * A web loginUrl with no panel opens the built-in browser
///   and harvests cookies into the source jar (WebView login).
class SourceLoginSheet extends StatefulWidget {
  const SourceLoginSheet({super.key, required this.source, this.actionRunner});

  final BookSource source;

  /// Test seam: runs a login action, returns toast messages.
  final Future<List<String>> Function(
    String action,
    Map<String, String> loginInfo,
  )?
  actionRunner;

  @override
  State<SourceLoginSheet> createState() => _SourceLoginSheetState();
}

class _SourceLoginSheetState extends State<SourceLoginSheet> {
  late final SourceLoginPanel _panel;
  final Map<String, TextEditingController> _controllers = {};
  bool _busy = false;
  String? _status;

  @override
  void initState() {
    super.initState();
    _panel = parseSourceLoginPanel(widget.source);
    final saved = _savedInfo();
    for (final field in _panel.fields) {
      _controllers[field.id] = TextEditingController(
        text: saved[field.id] ?? field.initialValue,
      );
    }
  }

  Map<String, String> _savedInfo() {
    final raw = BookSourceStore.instance.loginInfo(widget.source.bookSourceUrl);
    if (raw == null || raw.trim().isEmpty) return const {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return {
          for (final e in decoded.entries) e.key.toString(): e.value.toString(),
        };
      }
    } catch (_) {}
    return const {};
  }

  @override
  void dispose() {
    for (final controller in _controllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  Map<String, String> _formValues() => <String, String>{
    for (final field in _panel.fields)
      field.id: (_controllers[field.id]?.text ?? '').trim(),
  };

  Future<void> _saveInfo(Map<String, String> values) => BookSourceStore.instance
      .setLoginInfo(widget.source.bookSourceUrl, jsonEncode(values));

  Future<List<String>> _runAction(
    String action,
    Map<String, String> values,
  ) async {
    final runner = widget.actionRunner;
    if (runner != null) return runner(action, values);
    final service = SourceService.instanceFor(
      context.read<LibraryController>().repository,
    );
    return service.runLoginAction(widget.source, action, loginInfo: values);
  }

  Future<void> _pressButton(SourceLoginRow button) async {
    if (_busy) return;
    if (button.action.isEmpty) {
      await _confirm();
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _status = null;
    });
    try {
      final values = _formValues();
      await _saveInfo(values);
      final toasts = await _runAction(button.action, values);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _status = toasts.isEmpty ? '已执行「${button.label}」' : toasts.last;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _status = '执行失败：$error';
      });
    }
  }

  Future<void> _confirm() async {
    if (_busy) return;
    final source = widget.source;
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _status = null;
    });
    try {
      final values = _formValues();
      await _saveInfo(values);
      if (source.loginUrlIsScript) {
        final toasts = await _runAction('', values);
        if (!mounted) return;
        if (toasts.isNotEmpty) {
          setState(() {
            _busy = false;
            _status = toasts.last;
          });
          return;
        }
        Navigator.of(context).pop(true);
        return;
      }
      if (source.loginUrlIsWebPage && _panel.fields.isNotEmpty) {
        final result = await SourceHttp.request(
          source.loginUrl,
          method: 'POST',
          body: Uri(queryParameters: values).query,
          headers: {
            ...source.header,
            'content-type': 'application/x-www-form-urlencoded',
            if (source.bookSourceUrl.isNotEmpty)
              'referer': source.bookSourceUrl,
          },
          useCookieJar: source.enabledCookieJar,
        );
        if (!mounted) return;
        if (result.isOk) {
          Navigator.of(context).pop(true);
          return;
        }
        setState(() {
          _busy = false;
          _status = '登录提交失败（HTTP ${result.statusCode}），请检查账号信息。';
        });
        return;
      }
      // Saved only (panel without a runnable login): Sigma's
      // confirm just persists loginInfo in that case.
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _status = '登录失败：$error';
      });
    }
  }

  Future<void> _openWebLogin() async {
    final source = widget.source;
    await openMoliBrowser(
      context,
      url: source.loginUrl,
      title: '${source.bookSourceName} · 登录',
      harvestCookies: source.enabledCookieJar,
    );
    if (!mounted) return;
    Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final source = widget.source;
    final name = source.bookSourceName.isEmpty
        ? '书源登录'
        : '${source.bookSourceName} · 登录';
    final hasPanel = _panel.rows.isNotEmpty;
    final webLogin = source.loginUrlIsWebPage;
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
              '登录面板来自该书源的定义，填写内容会保存，下次自动填好。',
              textAlign: TextAlign.center,
              style: MoliType.sans(
                fontSize: 13,
                height: 1.5,
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 18),
            if (!hasPanel && !webLogin)
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(14),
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
            else if (hasPanel)
              LayoutBuilder(
                builder: (context, constraints) {
                  const gap = 10.0;
                  return Wrap(
                    spacing: gap,
                    runSpacing: 12,
                    children: [
                      for (final row in _panel.rows)
                        SizedBox(
                          width:
                              (constraints.maxWidth - gap) * row.widthFraction -
                              (row.widthFraction < 1 ? gap / 2 : 0),
                          child: row.isButton
                              ? OutlinedButton(
                                  key: ValueKey(
                                    'source-login-button-${row.label}',
                                  ),
                                  onPressed: _busy
                                      ? null
                                      : () => _pressButton(row),
                                  child: Text(row.label),
                                )
                              : TextField(
                                  key: ValueKey('source-login-field-${row.id}'),
                                  controller: _controllers[row.id],
                                  obscureText: row.obscure,
                                  enableSuggestions: !row.obscure,
                                  autocorrect: false,
                                  decoration: InputDecoration(
                                    labelText: row.label,
                                    hintText: row.hint.isEmpty
                                        ? null
                                        : row.hint,
                                    border: const OutlineInputBorder(),
                                  ),
                                  textInputAction: TextInputAction.next,
                                ),
                        ),
                    ],
                  );
                },
              ),
            const SizedBox(height: 16),
            if (hasPanel)
              FilledButton(
                key: const ValueKey('source-login-submit'),
                onPressed: _busy ? null : _confirm,
                child: _busy
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Text(_panel.submitLabel),
              ),
            if (webLogin) ...[
              const SizedBox(height: 10),
              OutlinedButton.icon(
                key: const ValueKey('source-login-web'),
                onPressed: _busy ? null : _openWebLogin,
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
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
