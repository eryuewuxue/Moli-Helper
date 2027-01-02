import 'dart:async' show unawaited;
import 'dart:convert';
import 'dart:typed_data' show Uint8List;

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../widgets/moli_sheet.dart';
import '../../widgets/moli_snackbar.dart';
import '../../widgets/moli_spinner.dart';
import 'extension_models.dart';
import 'extension_open_url.dart';
import 'extension_panels.dart';
import 'extension_store.dart';

/// 扩展是否声明了登录面板（config.login 非空）。
bool extensionHasLogin(InstalledExtension ext) {
  final login = ext.config.login;
  return login != null && login.isNotEmpty;
}

/// 打开扩展登录抽屉；提交成功返回 true。
Future<bool?> showExtensionLoginSheet(
  BuildContext context, {
  required ExtensionStore store,
  required InstalledExtension extension,
}) {
  return showMoliSheet<bool>(
    context: context,
    builder: (_) => ExtensionLoginSheet(store: store, extension: extension),
  );
}

/// 网址复制/刷新行右侧的登录按钮（batch193）：当前书的扩展
/// 声明了登录才显示，点击打开同一登录抽屉；没声明时占
/// [placeholderWidth] 保持行对齐（音频传 0 不占位）。
class ExtensionLoginButton extends StatefulWidget {
  const ExtensionLoginButton({
    super.key,
    required this.store,
    required this.bookId,
    this.width = 48,
    this.placeholderWidth = 48,
    this.onSubmitted,
  });

  final ExtensionStore store;
  final String bookId;
  final double width;
  final double placeholderWidth;

  /// 登录提交成功后回调（容器刷新当前章）。
  final VoidCallback? onSubmitted;

  @override
  State<ExtensionLoginButton> createState() => _ExtensionLoginButtonState();
}

class _ExtensionLoginButtonState extends State<ExtensionLoginButton> {
  late Future<InstalledExtension?> _future = _resolve();

  @override
  void didUpdateWidget(ExtensionLoginButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 换书/换源复用同一 State 时按新 bookId 重解析，
    // 不把上一本书的登录按钮带过来。
    if (oldWidget.bookId != widget.bookId || oldWidget.store != widget.store) {
      _future = _resolve();
    }
  }

  Future<InstalledExtension?> _resolve() async {
    final bookId = widget.bookId;
    if (!bookId.startsWith('ext:')) return null;
    final rest = bookId.substring(4);
    final colon = rest.indexOf(':');
    if (colon <= 0) return null;
    final extensionId = rest.substring(0, colon);
    try {
      final exts = await widget.store.list();
      for (final ext in exts) {
        if (ext.config.id == extensionId) {
          return extensionHasLogin(ext) ? ext : null;
        }
      }
    } catch (_) {
      // 解析失败不显示按钮，不挡阅读。
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<InstalledExtension?>(
      future: _future,
      builder: (context, snapshot) {
        final ext = snapshot.data;
        if (ext == null) return SizedBox(width: widget.placeholderWidth);
        final scheme = Theme.of(context).colorScheme;
        return Material(
          color: scheme.primary,
          borderRadius: BorderRadius.circular(18),
          elevation: 2,
          shadowColor: scheme.primary.withValues(alpha: 0.38),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            key: const ValueKey('extension-login-button'),
            onTap: () async {
              final submitted = await showExtensionLoginSheet(
                context,
                store: widget.store,
                extension: ext,
              );
              if (submitted == true) widget.onSubmitted?.call();
            },
            child: SizedBox(
              width: widget.width,
              height: 36,
              child: Center(
                child: Text(
                  '登录',
                  maxLines: 1,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: scheme.onPrimary,
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// 登录抽屉：渲染 config.login.fields 基本字段，提交 emit 'login.submit'
/// （字段值同时放在 fields/values 与顶层，兼容两种 handler 写法）。
/// 结果不静默：成功/失败/无响应都 toast，失败保留抽屉可重试。
class ExtensionLoginSheet extends StatefulWidget {
  const ExtensionLoginSheet({
    super.key,
    required this.store,
    required this.extension,
  });
  final ExtensionStore store;
  final InstalledExtension extension;

  @override
  State<ExtensionLoginSheet> createState() => ExtensionLoginSheetState();
}

class ExtensionLoginSheetState extends State<ExtensionLoginSheet> {
  final _controllers = <String, TextEditingController>{};
  final _checks = <String, bool>{};
  final _selects = <String, String?>{};

  /// batch250 新组件值（batch251 接通登录）：rating/slider 存
  /// number、chips 存 string[]、segmented 存 string，与筛选
  /// values 同口径进 _values/持久化，不落文本框。
  final _panelValues = <String, dynamic>{};
  final _captchaBytes = <String, Uint8List?>{};
  final _captchaErrors = <String, String>{};
  ({bool loggedIn, String? username})? _status;
  bool _busy = false;
  String? _busyButtonId;
  bool _restored = false;

  String get _persistKey =>
      ExtensionStore.loginValuesKey(widget.extension.config.id);

  Map<String, dynamic> get _login => widget.extension.config.login ?? const {};

  List<Map<String, dynamic>>? _fieldsOverride;

  List<Map<String, dynamic>> get _fields =>
      _fieldsOverride ??
      [
        for (final f in (_login['fields'] as List? ?? const []))
          if (f is Map) f.cast<String, dynamic>(),
      ];

  String _keyOf(Map<String, dynamic> f, int i) =>
      '${f['id'] ?? f['name'] ?? f['key'] ?? f['label'] ?? 'field$i'}';
  String _labelOf(Map<String, dynamic> f) =>
      '${f['label'] ?? f['title'] ?? f['name'] ?? f['id'] ?? ''}';
  String _typeOf(Map<String, dynamic> f) =>
      '${f['type'] ?? 'text'}'.toLowerCase();

  /// 展示无值类型：不进 _values/持久化（同筛选 isValueless）。
  static const _valuelessTypes = {
    'button',
    'label',
    'divider',
    'image',
    'text-block',
    'display',
    'textblock',
    'progress',
  };

  /// 新组件有值类型：值存 _panelValues。
  static const _panelValueTypes = {
    'rating',
    'stars',
    'slider',
    'range',
    'chips',
    'segmented',
  };

  /// 解析为面板字段；登录字段可只写 label 不写 id，补上
  /// _keyOf 的键作 id，网格回传与 _values 键才对得上
  /// （tryFromJson 无 id/name/key 直接丢字段）。
  ExtensionPanelField? _parsedField(Map<String, dynamic> f, int i) {
    final id = '${f['id'] ?? f['name'] ?? f['key'] ?? ''}';
    return ExtensionPanelField.tryFromJson(
      id.isEmpty ? {...f, 'id': _keyOf(f, i)} : f,
    );
  }

  @override
  void initState() {
    super.initState();
    final fields = _fields;
    for (var i = 0; i < fields.length; i++) {
      final f = fields[i];
      final key = _keyOf(f, i);
      switch (_typeOf(f)) {
        case 'checkbox' || 'switch' || 'bool':
          _checks[key] = f['default'] == true || f['value'] == true;
        case 'select' || 'dropdown':
          _selects[key] = (f['default'] ?? f['value'])?.toString();
        case 'rating' ||
            'stars' ||
            'slider' ||
            'range' ||
            'chips' ||
            'segmented':
          // 默认值按组件口径归一（number 钳制吸附、chips
          // string[]、segmented 失效回首项），同筛选 initialValue。
          _panelValues[key] = _parsedField(f, i)?.initialValue;
        case 'button' ||
            'label' ||
            'divider' ||
            'image' ||
            'text-block' ||
            'display' ||
            'textblock' ||
            'progress' ||
            'html' ||
            'html-block':
          break;
        case 'captcha':
          _controllers[key] = TextEditingController();
          WidgetsBinding.instance.addPostFrameCallback(
            (_) => _refreshCaptcha(f),
          );
        default:
          _controllers[key] = TextEditingController(
            text: '${f['default'] ?? f['value'] ?? ''}',
          );
      }
    }
    for (final c in _controllers.values) {
      c.addListener(_persistValues);
    }
    _initPanel();
    _restoreValues();
  }

  Future<void> _restoreValues() async {
    try {
      final raw = await widget.store.repository.getSetting(_persistKey);
      if (!mounted || raw == null) {
        _restored = true;
        return;
      }
      final saved = (jsonDecode(raw) as Map).cast<String, dynamic>();
      // 新组件恢复按字段表 reconcile 归一：rating/slider 回
      // number（旧文本框时期存的数字字符串一并迁移）、chips
      // 过滤失效项回 string[]、segmented 失效回首项；展示型
      // 旧存值不在任何值表里，下次持久化自然清掉。
      final fields = _fields;
      final panelFields = <String, ExtensionPanelField>{};
      for (var i = 0; i < fields.length; i++) {
        if (!_panelValueTypes.contains(_typeOf(fields[i]))) continue;
        final parsed = _parsedField(fields[i], i);
        if (parsed != null) panelFields[_keyOf(fields[i], i)] = parsed;
      }
      setState(() {
        saved.forEach((key, value) {
          final c = _controllers[key];
          if (c != null && c.text.isEmpty) c.text = '$value';
          if (_checks.containsKey(key)) _checks[key] = value == true;
          if (_selects.containsKey(key)) _selects[key] = value?.toString();
          final panelField = panelFields[key];
          if (panelField != null && _panelValues.containsKey(key)) {
            _panelValues[key] = ExtensionPanelField.reconcile(
              [panelField],
              {key: value},
            )[key];
          }
        });
      });
    } catch (_) {}
    _restored = true;
  }

  void _persistValues() {
    if (!_restored) return;
    final values = _values();
    unawaited(
      widget.store.repository.setSetting(_persistKey, jsonEncode(values)),
    );
  }

  void _initPanel() {
    widget.store
        .loginStatus(widget.extension)
        .then((status) {
          if (mounted && status != null) setState(() => _status = status);
        })
        .catchError((_) {});
  }

  /// 动态验证码：点图/刷新钮重新向扩展取图（带本源 Cookie），
  /// 失败在图位明示原因，可重试，不静默。
  Future<void> _refreshCaptcha(Map<String, dynamic> f) async {
    final key = _keyOf(f, 0);
    try {
      final bytes = await widget.store.getCaptcha(
        widget.extension,
        f,
        _values(),
      );
      if (!mounted) return;
      setState(() {
        _captchaBytes[key] = bytes;
        _captchaErrors.remove(key);
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _captchaErrors[key] = '$e');
    }
  }

  Future<void> _logout() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final result = await widget.store.logout(widget.extension);
      if (!mounted) return;
      final message = result is Map && result['message'] != null
          ? '${result['message']}'
          : '已登出';
      showMoliSnackBar(context, message);
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      showMoliSnackBar(context, '登出失败：$e');
      setState(() {
        _busy = false;
        _busyButtonId = null;
      });
    }
  }

  @override
  void dispose() {
    for (final c in _controllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  /// rating/slider 当前值：恒 number（钳制吸附同网格口径），
  /// 值表缺失/坏值回字段默认值，不回字符串。
  num _panelNumber(Map<String, dynamic> f, int i, String key) {
    final parsed = _parsedField(f, i);
    final stored = extensionNumOrNull(_panelValues[key]);
    if (parsed == null) return stored ?? 0;
    return stored == null
        ? parsed.initialValue as num
        : parsed.normalizeNumber(stored);
  }

  Map<String, dynamic> _values() {
    final values = <String, dynamic>{};
    final fields = _fields;
    for (var i = 0; i < fields.length; i++) {
      final f = fields[i];
      final key = _keyOf(f, i);
      final type = _typeOf(f);
      if (_valuelessTypes.contains(type)) continue;
      values[key] = switch (type) {
        'checkbox' || 'switch' || 'bool' => _checks[key] ?? false,
        // dropdown 同 select 存 _selects（旧实现漏了它，网格选了
        // 值却回传空串）。
        'select' || 'dropdown' => _selects[key],
        'rating' || 'stars' || 'slider' || 'range' => _panelNumber(f, i, key),
        'chips' => [
          for (final e in (_panelValues[key] as List? ?? const [])) '$e',
        ],
        'segmented' =>
          _panelValues[key]?.toString() ??
              _parsedField(f, i)?.initialValue?.toString(),
        'number' =>
          num.tryParse(_controllers[key]?.text.trim() ?? '') ??
              _controllers[key]?.text.trim(),
        _ => _controllers[key]?.text ?? '',
      };
    }
    return values;
  }

  /// 登录面板按钮（注册/退出/切换线路等）：emit button.tap
  /// （或字段声明 event），ctx.fields 为当前全部字段值。
  /// handler 返回 {success:true,message} 关闭抽屉；
  /// {fields:[...]} 换字段表；{message} 仅提示。
  Future<void> _tapLoginButton(Map<String, dynamic> f, [int index = 0]) async {
    if (_busy) {
      showMoliSnackBar(context, '正在执行${_busyButtonId ?? ''}，稍等一下');
      return;
    }
    // image 可点同 button 走此路（event/openUrl 声明时网格才可点）。
    final field = _parsedField(f, index);
    if (field == null) return;
    _persistValues();
    setState(() {
      _busy = true;
      _busyButtonId = field.title;
    });
    try {
      final result = await widget.store.panelButtonTap(
        widget.extension,
        field,
        _values(),
        place: 'login',
      );
      if (!mounted) return;
      if (result is Map) {
        // 网页按钮（用户后台/注册/打赏/发布页）：handler 返回
        // {openUrl} 用内置浏览器打开，不把网址当提示文字显示；
        // 带扩展 Cookie jar + 显式 cookies，打开即登录态。
        final copied = await applyExtensionCopyAction(result);
        if (!mounted) return;
        final openUrl = extensionOpenUrlRequestOf(result);
        if (openUrl != null) {
          await openExtensionUrl(
            context,
            openUrl,
            baseUrl: extensionBaseUrlOf(widget.extension.config),
            cookieProvider: (uri) => widget.store
                .runtimeFor(widget.extension)
                .cookieHeaderForUrl(uri.toString()),
            cookieSink: widget.store
                .runtimeFor(widget.extension)
                .syncBrowserCookies,
          );
          if (!mounted) return;
          setState(() {
            _busy = false;
            _busyButtonId = null;
          });
          return;
        }
        if ('${result['message'] ?? ''}'.trim().isNotEmpty) {
          showMoliSnackBar(context, '${result['message']}');
        } else if (copied != null) {
          showMoliSnackBar(context, '已复制');
        }
        if (result['fields'] is List) {
          setState(() {
            _fieldsOverride = [
              for (final e in result['fields'] as List)
                if (e is Map) e.cast<String, dynamic>(),
            ];
            for (var i = 0; i < _fields.length; i++) {
              final nf = _fields[i];
              final key = _keyOf(nf, i);
              final type = _typeOf(nf);
              if (type == 'dropdown' || type == 'select') {
                _selects[key] ??= (nf['default'] ?? nf['value'])?.toString();
              } else if (_panelValueTypes.contains(type)) {
                // 动态新组件：同键保留用户已选，新键按声明默认
                // 归一入值表（number/string[]/string），不建文本框；
                // 旧值与新选项表对不齐时 reconcile 回合法值。
                final parsed = _parsedField(nf, i);
                if (parsed != null) {
                  _panelValues[key] = _panelValues.containsKey(key)
                      ? ExtensionPanelField.reconcile(
                          [parsed],
                          {key: _panelValues[key]},
                        )[key]
                      : parsed.initialValue;
                }
              } else if (!_valuelessTypes.contains(type) &&
                  !const {'switch', 'checkbox', 'bool'}.contains(type)) {
                // 动态文本字段补持久化监听（旧实现漏挂，编辑不落盘）。
                _controllers.putIfAbsent(key, () {
                  final c = TextEditingController(
                    text: '${nf['default'] ?? nf['value'] ?? ''}',
                  );
                  c.addListener(_persistValues);
                  return c;
                });
              }
            }
          });
        }
        if (result['success'] == true) {
          Navigator.of(context).pop(true);
          return;
        }
      }
      setState(() {
        _busy = false;
        _busyButtonId = null;
      });
    } catch (e) {
      if (!mounted) return;
      showMoliSnackBar(context, '按钮执行失败：$e');
      setState(() {
        _busy = false;
        _busyButtonId = null;
      });
    }
  }

  Future<void> _submit() async {
    if (_busy) return;
    final values = _values();
    final fields = _fields;
    for (var i = 0; i < fields.length; i++) {
      final f = fields[i];
      final value = values[_keyOf(f, i)];
      // chips 空数组算未填（'[]' 字符串判空会漏）；number 0
      // 是合法值不算未填。
      final empty =
          value == null ||
          (value is List && value.isEmpty) ||
          (value is String && value.trim().isEmpty);
      if (f['required'] == true && values.containsKey(_keyOf(f, i)) && empty) {
        showMoliSnackBar(context, '请填写${_labelOf(f)}');
        return;
      }
    }
    setState(() => _busy = true);
    try {
      final result = await widget.store.runtimeFor(widget.extension).emit(
        'login.submit',
        {'fields': values, 'values': values, ...values},
      );
      if (!mounted) return;
      if (result == false || (result is Map && result['success'] == false)) {
        final message = result is Map
            ? '${result['message'] ?? '登录失败'}'
            : '登录失败';
        showMoliSnackBar(context, message);
        setState(() {
          _busy = false;
          _busyButtonId = null;
        });
        // 登录失败动态码多半已失效，自动换一张。
        for (final f in _fields) {
          if (_typeOf(f) == 'captcha') _refreshCaptcha(f);
        }
        return;
      }
      final message = result is Map && result['message'] != null
          ? '${result['message']}'
          : '登录已提交';
      showMoliSnackBar(context, message);
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      showMoliSnackBar(context, '登录失败：$e');
      setState(() {
        _busy = false;
        _busyButtonId = null;
      });
    }
  }

  Widget _fieldWidget(
    Map<String, dynamic> f,
    int i,
    Map<String, dynamic> values,
  ) {
    final key = _keyOf(f, i);
    final label = _labelOf(f);
    final type = _typeOf(f);
    switch (type) {
      case 'button' ||
          'label' ||
          'divider' ||
          'dropdown' ||
          'rating' ||
          'stars' ||
          'slider' ||
          'range' ||
          'chips' ||
          'segmented' ||
          'image' ||
          'text-block' ||
          'display' ||
          'textblock' ||
          'progress':
        // 与筛选同一网格：灰色圆角块、row/weight 分宽、下拉
        // 标签+值+箭头；batch250 新组件同路（rating/slider
        // number、chips string[]、segmented string 入值表
        // 持久化，image/text-block/progress 展示无值，
        // image 声明 event 时点击走按钮事件）。
        final parsed = _parsedField(f, i);
        if (parsed == null) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.fromLTRB(0, 6, 0, 6),
          child: ExtensionPanelGrid(
            fields: [parsed],
            values: values,
            keyPrefix: 'extension-login',
            onValueChanged: (field, v) {
              setState(() {
                if (_panelValueTypes.contains(type)) {
                  _panelValues[field.id] = v;
                } else {
                  _selects[field.id] = v?.toString();
                }
              });
              _persistValues();
            },
            onButton: (_) => _tapLoginButton(f, i),
            store: widget.store,
            extension: widget.extension,
            place: 'login',
          ),
        );
      case 'checkbox' || 'switch' || 'bool':
        return SwitchListTile(
          key: ValueKey('extension-login-field-$key'),
          contentPadding: EdgeInsets.zero,
          title: Text(label),
          value: _checks[key] ?? false,
          onChanged: (v) {
            setState(() => _checks[key] = v);
            _persistValues();
          },
        );
      case 'select':
        final options = [
          for (final o in (f['options'] as List? ?? const []))
            if (o is Map)
              (
                value: '${o['value'] ?? o['id'] ?? o['label']}',
                label: '${o['label'] ?? o['title'] ?? o['value']}',
              )
            else
              (value: '$o', label: '$o'),
        ];
        return Padding(
          padding: const EdgeInsets.fromLTRB(0, 6, 0, 6),
          child: DropdownButtonFormField<String>(
            key: ValueKey('extension-login-field-$key'),
            initialValue: options.any((o) => o.value == _selects[key])
                ? _selects[key]
                : null,
            decoration: InputDecoration(labelText: label),
            items: [
              for (final o in options)
                DropdownMenuItem(value: o.value, child: Text(o.label)),
            ],
            onChanged: (v) {
              setState(() => _selects[key] = v);
              _persistValues();
            },
          ),
        );
      case 'captcha':
        final bytes = _captchaBytes[key];
        final error = _captchaErrors[key];
        return Padding(
          padding: const EdgeInsets.fromLTRB(0, 6, 0, 6),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                // 验证码行权重：输入框:图片缺省 2:1，
                // 字段可声明 inputWeight/imageWeight 覆盖。
                flex:
                    (((extensionNumOrNull(f['inputWeight'])?.toDouble() ?? 2) *
                            100))
                        .round()
                        .clamp(1, 100000),
                child: TextField(
                  key: ValueKey('extension-login-field-$key'),
                  controller: _controllers[key],
                  decoration: InputDecoration(
                    labelText: label.isEmpty ? '验证码' : label,
                    hintText: (f['placeholder'] ?? f['hint'])?.toString(),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                flex:
                    (((extensionNumOrNull(f['imageWeight'])?.toDouble() ?? 1) *
                            100))
                        .round()
                        .clamp(1, 100000),
                child: InkWell(
                  key: ValueKey('extension-login-captcha-$key'),
                  onTap: () => _refreshCaptcha(f),
                  child: Container(
                    width: double.infinity,
                    height: 52,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      border: Border.all(
                        color: Theme.of(context).colorScheme.outlineVariant,
                      ),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: bytes != null
                        ? (String.fromCharCodes(bytes.take(256))
                                  .contains('<svg')
                              ? SvgPicture.memory(
                                  bytes,
                                  width: double.infinity,
                                  height: 52,
                                  fit: BoxFit.contain,
                                )
                              : Image.memory(
                                  bytes,
                                  width: double.infinity,
                                  height: 52,
                                  fit: BoxFit.contain,
                                  gaplessPlayback: true,
                                ))
                        : Padding(
                            padding: const EdgeInsets.all(4),
                            child: Text(
                              error ?? '加载中…',
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.center,
                              style: const TextStyle(fontSize: 11),
                            ),
                          ),
                  ),
                ),
              ),
            ],
          ),
        );
      default:
        final labelColor = extensionPanelColor(f['labelColor']);
        final field = TextField(
          key: ValueKey('extension-login-field-$key'),
          controller: _controllers[key],
          obscureText: type == 'password',
          keyboardType: switch (type) {
            'number' => TextInputType.number,
            'email' => TextInputType.emailAddress,
            'tel' || 'phone' => TextInputType.phone,
            'textarea' => TextInputType.multiline,
            _ => TextInputType.text,
          },
          minLines: type == 'textarea' ? 3 : 1,
          maxLines: type == 'textarea' ? null : 1,
          scrollPhysics: type == 'textarea'
              ? const NeverScrollableScrollPhysics()
              : null,
          decoration: InputDecoration(
            labelText: labelColor == null ? label : null,
            hintText: (f['placeholder'] ?? f['hint'])?.toString(),
          ),
        );
        return Padding(
          padding: const EdgeInsets.fromLTRB(0, 6, 0, 6),
          child: labelColor == null
              ? field
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // 海阔式红字小标签在输入框上方（labelColor 声明）。
                    Padding(
                      padding: const EdgeInsets.only(left: 4, bottom: 4),
                      child: Text(
                        label,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: labelColor,
                        ),
                      ),
                    ),
                    field,
                  ],
                ),
        );
    }
  }

  /// 横向展开的新组件默认独占整行（同筛选 rows 的 wide 口径）：
  /// slider/image/text-block/progress 恒整行，chips/segmented
  /// 选项多于两个整行；rating 星级半宽够放照常并排。
  /// 显式写同一 row 时仍尊重声明并排。
  bool _isWideField(Map<String, dynamic> f) {
    final type = _typeOf(f);
    if (const {
      'slider',
      'range',
      'image',
      'text-block',
      'display',
      'textblock',
      'progress',
    }.contains(type)) {
      return true;
    }
    if (type == 'chips' || type == 'segmented') {
      return (f['options'] as List? ?? const []).length > 2;
    }
    return false;
  }

  /// 登录字段分行与筛选面板同规则：没写 row/weight 默认两个
  /// 一行等宽、落单占满一行；写了 row 同 row 一行按 weight 分宽。
  List<List<Map<String, dynamic>>> _fieldRows(
    List<Map<String, dynamic>> fields,
  ) {
    final out = <List<Map<String, dynamic>>>[];
    for (final f in fields) {
      final row = f['row']?.toString();
      final last = out.isEmpty ? null : out.last;
      if (row != null && last != null && last.first['row']?.toString() == row) {
        last.add(f);
      } else if (row == null &&
          !f.containsKey('weight') &&
          !_isWideField(f) &&
          last != null &&
          last.length == 1 &&
          last.first['row'] == null &&
          !last.first.containsKey('weight') &&
          !_isWideField(last.first)) {
        last.add(f);
      } else {
        out.add([f]);
      }
    }
    return out;
  }

  double _bodyHeight(BuildContext context, List<Map<String, dynamic>> fields) {
    final maxBody = MediaQuery.sizeOf(context).height * 0.85 - 72 - 80;
    if (fields.isEmpty) return 32;
    var estimated = 0.0;
    for (final row in _fieldRows(fields)) {
      var rowHeight = 68.0;
      for (final f in row) {
        final type = _typeOf(f);
        // 新组件估高同筛选：图片按声明高、文本块按行数、
        // chips 按选项行数，其余标题+控件约 96；估低了抽屉
        // 只开一小截、组件挤在滚动区里。
        final h = switch (type) {
          'textarea' => 132.0,
          'button' || 'label' || 'divider' || 'dropdown' => 68.0,
          'image' =>
            (extensionNumOrNull(f['height'])?.toDouble() ?? 180)
                    .clamp(48, 480)
                    .toDouble() +
                56,
          'text-block' || 'display' || 'textblock' => () {
            final text = '${f['text'] ?? f['content'] ?? f['title'] ?? ''}';
            final lines = text
                .split('\n')
                .fold<int>(0, (sum, line) => sum + (line.length / 24).ceil());
            return 56.0 + (lines < 1 ? 1 : lines) * 22.0;
          }(),
          'chips' =>
            76.0 +
                (((f['options'] as List? ?? const []).length / 3).ceil()) *
                    44.0,
          'rating' ||
          'stars' ||
          'slider' ||
          'range' ||
          'segmented' ||
          'progress' => 96.0,
          _ => 76.0,
        };
        if (h > rowHeight) rowHeight = h;
      }
      estimated += rowHeight;
    }
    return estimated < maxBody ? estimated : maxBody;
  }

  @override
  Widget build(BuildContext context) {
    final fields = _fields;
    final rows = _fieldRows(fields);
    final values = _values();
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.85,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SheetHeading(title: '${_login['title'] ?? '登录'}'),
            if (_status?.loggedIn == true)
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
                child: Row(
                  children: [
                    Expanded(
                      // 长用户名单行左右滑动（batch269）：不换行
                      // 不省略，登出按钮位置不变。
                      child: SingleChildScrollView(
                        key: const ValueKey(
                          'extension-login-username-scroll',
                        ),
                        scrollDirection: Axis.horizontal,
                        child: Text(
                          '已登录${_status!.username != null ? '：${_status!.username}' : ''}',
                          maxLines: 1,
                          softWrap: false,
                        ),
                      ),
                    ),
                    TextButton(
                      key: const ValueKey('extension-login-logout'),
                      onPressed: _busy ? null : _logout,
                      child: const Text('登出'),
                    ),
                  ],
                ),
              ),
            // 懒构建：字段多时（光遇登录面板 34 项）旧实现
            // SingleChildScrollView+Column 转场首帧全构建掉帧；
            // ListView.builder 只建可见行，高度估算封顶。
            SizedBox(
              height: _bodyHeight(context, fields),
              child: fields.isEmpty
                  ? const Padding(
                      padding: EdgeInsets.fromLTRB(24, 0, 24, 8),
                      child: Text('该扩展未声明登录字段'),
                    )
                  : ListView.builder(
                      scrollCacheExtent: const ScrollCacheExtent.pixels(240),
                      itemCount: rows.length,
                      itemBuilder: (context, rowIndex) {
                        final row = rows[rowIndex];
                        // 行权重：没写 row/weight 默认两个一行等宽、
                        // 落单占满；写了 row 同 row 一行按 weight 分宽。
                        return Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 24),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              for (var i = 0; i < row.length; i++) ...[
                                if (i > 0) const SizedBox(width: 12),
                                Expanded(
                                  flex:
                                      (((extensionNumOrNull(row[i]['weight'])
                                                      ?.toDouble() ??
                                                  1) *
                                              100))
                                          .round()
                                          .clamp(1, 100000),
                                  child: _fieldWidget(
                                    row[i],
                                    fields.indexOf(row[i]),
                                    values,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        );
                      },
                    ),
            ),
            if (_login['submitText'] != null ||
                !fields.any((f) => _typeOf(f) == 'button'))
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 14, 24, 16),
                child: FilledButton(
                  key: const ValueKey('extension-login-submit'),
                  onPressed: _busy ? null : _submit,
                  style: FilledButton.styleFrom(minimumSize: const Size(0, 50)),
                  child: _busy
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: MoliSpinner(size: 20, strokeWidth: 2),
                        )
                      : Text(
                          '${_login['submitText'] ?? _login['buttonText'] ?? '登录'}',
                        ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
