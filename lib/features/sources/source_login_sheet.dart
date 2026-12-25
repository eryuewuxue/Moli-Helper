import 'dart:convert';

import 'package:flutter/material.dart';

import '../../core/app_theme.dart';
import '../../widgets/moli_sheet.dart';
import '../../widgets/moli_snackbar.dart';
import 'book_source.dart';
import 'source_http.dart';

/// One statically declared input from a source's Legado `loginUi`.
class SourceLoginField {
  const SourceLoginField({
    required this.id,
    required this.label,
    required this.initialValue,
    required this.hint,
    required this.obscure,
  });

  final String id;
  final String label;
  final String initialValue;
  final String hint;
  final bool obscure;
}

class SourceLoginPanel {
  const SourceLoginPanel({required this.fields, required this.submitLabel});

  final List<SourceLoginField> fields;
  final String submitLabel;
}

/// Parses the static text/password inputs Legado sources commonly declare in
/// `loginUi` (and the older `loginUiConfig` wrapper). Dynamic UI/JS forms are
/// intentionally not guessed at: the drawer says so instead of rendering an
/// unusable pretend login.
SourceLoginPanel parseSourceLoginPanel(BookSource source) {
  final fields = <SourceLoginField>[];
  final seen = <String>{};
  var submitLabel = '登录';

  void addField(Map<dynamic, dynamic> raw) {
    final type = (raw['type'] ?? '').toString().trim().toLowerCase();
    final name = (raw['name'] ?? raw['label'] ?? raw['title'] ?? '')
        .toString()
        .trim();
    final id = (raw['id'] ?? raw['key'] ?? name).toString().trim();
    if (type == 'button' || type == 'submit') {
      if (name.isNotEmpty) submitLabel = name;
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
    final initial = (raw['default'] ?? raw['value'] ?? '').toString();
    final hint = (raw['hint'] ?? raw['placeholder'] ?? '').toString();
    fields.add(
      SourceLoginField(
        id: id,
        label: name.isEmpty ? id : name,
        initialValue: initial,
        hint: hint,
        obscure: type == 'password',
      ),
    );
    seen.add(id);
  }

  void collect(Object? node) {
    if (node is List) {
      for (final item in node) {
        if (item is Map) addField(item);
      }
      return;
    }
    if (node is! Map) return;
    if (node.containsKey('type') && node.containsKey('name')) {
      // A v2 config may put its fields directly under `body`.
      if (!node.containsKey('fields')) addField(node);
    }
    for (final key in const ['fields', 'body', 'items', 'elements', 'ui']) {
      collect(node[key]);
    }
    final buttons = node['buttons'];
    if (buttons is List) {
      for (final button in buttons) {
        if (button is Map) addField(button);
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
  return SourceLoginPanel(fields: fields, submitLabel: submitLabel);
}

/// Opens the source's login panel in the app's standard bottom drawer.
Future<void> showSourceLoginSheet(
  BuildContext context,
  BookSource source,
) async {
  final submitted = await showMoliSheet<bool>(
    context: context,
    builder: (_) => SourceLoginSheet(source: source),
  );
  if (submitted == true && context.mounted) {
    showMoliSnackBar(context, '已提交登录信息，请重新搜索或切换发现分类');
  }
}

/// A drawer adapter for a source-authored login panel. Inputs keep the names
/// and defaults declared by the source. Submitting posts an ordinary HTML form
/// to an HTTP(S) `loginUrl`; session cookies are kept by [SourceHttp] for the
/// current app run. Dynamic JS/WebView-only login flows are reported clearly.
class SourceLoginSheet extends StatefulWidget {
  const SourceLoginSheet({super.key, required this.source});

  final BookSource source;

  @override
  State<SourceLoginSheet> createState() => _SourceLoginSheetState();
}

class _SourceLoginSheetState extends State<SourceLoginSheet> {
  late final SourceLoginPanel _panel;
  final Map<String, TextEditingController> _controllers = {};
  bool _submitting = false;
  String? _status;

  @override
  void initState() {
    super.initState();
    _panel = parseSourceLoginPanel(widget.source);
    for (final field in _panel.fields) {
      _controllers[field.id] = TextEditingController(text: field.initialValue);
    }
  }

  @override
  void dispose() {
    for (final controller in _controllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _submit() async {
    if (_submitting) return;
    final url = widget.source.loginUrl;
    final uri = Uri.tryParse(url);
    if (uri == null || !uri.hasScheme || !uri.hasAuthority) {
      setState(() => _status = '该书源没有可直接提交的 HTTP 登录地址，当前版本无法完成该登录流程。');
      return;
    }
    if (uri.scheme != 'http' && uri.scheme != 'https') {
      setState(() => _status = '该书源使用动态登录流程（JavaScript / 网页登录），当前版本还不能执行。');
      return;
    }
    if (_panel.fields.isEmpty) {
      setState(() => _status = '没有识别到该书源的登录输入项，当前版本无法提交这个登录面板。');
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _submitting = true;
      _status = null;
    });
    try {
      final body = <String, String>{
        for (final field in _panel.fields)
          field.id: (_controllers[field.id]?.text ?? '').trim(),
      };
      final result = await SourceHttp.request(
        url,
        method: 'POST',
        body: Uri(queryParameters: body).query,
        headers: {
          ...widget.source.header,
          'content-type': 'application/x-www-form-urlencoded',
          if (widget.source.bookSourceUrl.isNotEmpty)
            'referer': widget.source.bookSourceUrl,
        },
      );
      if (!mounted) return;
      if (result.isOk) {
        Navigator.of(context).pop(true);
        return;
      }
      setState(() {
        _submitting = false;
        _status = '登录提交失败（HTTP ${result.statusCode}），请检查书源或账号信息。';
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _status = '登录提交失败：$error';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final name = widget.source.bookSourceName.isEmpty
        ? '书源登录'
        : '${widget.source.bookSourceName} · 登录';
    final unsupported = _panel.fields.isEmpty && !_hasDirectHttpLogin;
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
        child: Column(
          key: const ValueKey('source-login-sheet'),
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              name,
              style: MoliType.serif(
                fontSize: 22,
                fontWeight: FontWeight.w700,
                color: scheme.onSurface,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              '登录面板来自该书源的定义，信息只用于本次登录提交。',
              style: MoliType.sans(
                fontSize: 13,
                height: 1.5,
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 18),
            if (unsupported)
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: scheme.outlineVariant),
                ),
                child: Text(
                  widget.source.supportsLogin
                      ? '该书源声明了动态登录面板或网页登录流程，当前版本还不能在抽屉中运行它。'
                      : '该书源没有声明登录面板。',
                  style: MoliType.sans(
                    fontSize: 13.5,
                    height: 1.55,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              )
            else
              for (final field in _panel.fields) ...[
                TextField(
                  key: ValueKey('source-login-field-${field.id}'),
                  controller: _controllers[field.id],
                  obscureText: field.obscure,
                  enableSuggestions: !field.obscure,
                  autocorrect: false,
                  decoration: InputDecoration(
                    labelText: field.label,
                    hintText: field.hint.isEmpty ? null : field.hint,
                    border: const OutlineInputBorder(),
                  ),
                  textInputAction: TextInputAction.next,
                ),
                const SizedBox(height: 12),
              ],
            if (!unsupported || _hasDirectHttpLogin) ...[
              const SizedBox(height: 6),
              FilledButton(
                key: const ValueKey('source-login-submit'),
                onPressed: _submitting ? null : _submit,
                child: _submitting
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Text(_panel.submitLabel),
              ),
            ],
            if (_status != null) ...[
              const SizedBox(height: 12),
              Text(
                _status!,
                key: const ValueKey('source-login-status'),
                style: MoliType.sans(
                  fontSize: 13,
                  height: 1.5,
                  color: scheme.error,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  bool get _hasDirectHttpLogin {
    final uri = Uri.tryParse(widget.source.loginUrl);
    return uri != null &&
        (uri.scheme == 'http' || uri.scheme == 'https') &&
        uri.hasAuthority;
  }
}
