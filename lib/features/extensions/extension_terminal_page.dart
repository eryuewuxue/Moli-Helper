import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/app_theme.dart';
import '../../widgets/moli_snackbar.dart';
import 'extension_models.dart';
import 'extension_store.dart';

/// 扩展终端页：全链调试面板 + 源码编辑。
/// 调试跑搜索→发现→详情→目录→正文，过程与错误逐行显示、可复制，
/// 重新调试先清面板；默认调试词「我的」，可随时改。
/// 源码可编辑，保存前沙盒校验 config，失败报错不落库。
class ExtensionTerminalPage extends StatefulWidget {
  const ExtensionTerminalPage({
    super.key,
    required this.extension,
    required this.store,
  });

  final InstalledExtension extension;
  final ExtensionStore store;

  @override
  State<ExtensionTerminalPage> createState() => _ExtensionTerminalPageState();
}

class _ExtensionTerminalPageState extends State<ExtensionTerminalPage> {
  late InstalledExtension _extension;
  final _keywordController = TextEditingController(text: '我的');
  late final TextEditingController _sourceController;
  final _panelScroll = ScrollController();
  final List<String> _lines = [];
  bool _running = false;
  bool _saving = false;
  String? _saveError;
  bool _sourceDirty = false;

  @override
  void initState() {
    super.initState();
    _extension = widget.extension;
    _sourceController = TextEditingController(text: _extension.script);
    _sourceController.addListener(() {
      final dirty = _sourceController.text != _extension.script;
      if (dirty != _sourceDirty && mounted) {
        setState(() => _sourceDirty = dirty);
      }
    });
  }

  @override
  void dispose() {
    _keywordController.dispose();
    _sourceController.dispose();
    _panelScroll.dispose();
    super.dispose();
  }

  void _appendLine(String line) {
    if (!mounted) return;
    setState(() => _lines.add(line));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_panelScroll.hasClients) {
        _panelScroll.jumpTo(_panelScroll.position.maxScrollExtent);
      }
    });
  }

  Future<void> _runDebug() async {
    if (_running) return;
    final keyword = _keywordController.text.trim();
    if (keyword.isEmpty) {
      showMoliSnackBar(context, '先输入调试词');
      return;
    }
    setState(() {
      _running = true;
      _lines.clear(); // 重新调试先清面板
    });
    try {
      await widget.store.debugExtension(
        _extension,
        keyword,
        onLine: _appendLine,
      );
    } catch (e) {
      _appendLine('✗ 调试中断：$e');
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  Future<void> _copyPanel() async {
    if (_lines.isEmpty) {
      showMoliSnackBar(context, '面板暂无内容');
      return;
    }
    await Clipboard.setData(ClipboardData(text: _lines.join('\n')));
    if (mounted) showMoliSnackBar(context, '调试记录已复制');
  }

  Future<void> _saveSource() async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _saveError = null;
    });
    try {
      final updated = await widget.store.updateScript(
        _extension.config.id,
        _sourceController.text,
      );
      if (!mounted) return;
      setState(() {
        _extension = updated;
        _sourceDirty = false;
      });
      showMoliSnackBar(context, '源码已保存，立即生效');
    } catch (e) {
      // 校验失败不落库，错误原文显示在编辑器上方。
      if (mounted) setState(() => _saveError = '$e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final mono = TextStyle(
      fontFamily: 'monospace',
      fontSize: 12.5,
      height: 1.45,
      color: scheme.onSurface,
    );
    return Scaffold(
      backgroundColor: scheme.surface,
      appBar: AppBar(
        title: Text('${_extension.config.name} 终端'),
        centerTitle: true,
      ),
      body: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      key: const ValueKey('extension-terminal-keyword'),
                      controller: _keywordController,
                      textInputAction: TextInputAction.search,
                      onSubmitted: (_) => _runDebug(),
                      decoration: InputDecoration(
                        labelText: '调试词',
                        isDense: true,
                        filled: true,
                        fillColor: scheme.surfaceContainerHighest.withValues(
                          alpha: 0.66,
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                          borderSide: BorderSide.none,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton.icon(
                    key: const ValueKey('extension-terminal-run'),
                    onPressed: _running ? null : _runDebug,
                    icon: _running
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.play_arrow_rounded, size: 19),
                    label: Text(_running ? '调试中' : '开始调试'),
                  ),
                  IconButton(
                    key: const ValueKey('extension-terminal-copy'),
                    tooltip: '复制调试记录',
                    onPressed: _copyPanel,
                    icon: const Icon(Icons.content_copy_rounded),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Expanded(
                flex: 4,
                child: Container(
                  key: const ValueKey('extension-terminal-panel'),
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainerLow.withValues(alpha: 0.9),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: scheme.outlineVariant.withValues(alpha: 0.6),
                    ),
                  ),
                  child: _lines.isEmpty
                      ? Center(
                          child: Text(
                            '点「开始调试」跑搜索→发现→详情→目录→正文全链',
                            style: MoliType.sans(
                              fontSize: 13,
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        )
                      : SingleChildScrollView(
                          controller: _panelScroll,
                          padding: const EdgeInsets.all(12),
                          child: SelectableText(
                            _lines.join('\n'),
                            key: const ValueKey(
                              'extension-terminal-panel-text',
                            ),
                            style: mono,
                          ),
                        ),
                ),
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  Text(
                    '扩展源码',
                    style: MoliType.serif(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: scheme.onSurface,
                    ),
                  ),
                  if (_sourceDirty) ...[
                    const SizedBox(width: 8),
                    Text(
                      '未保存',
                      style: MoliType.sans(fontSize: 12, color: scheme.primary),
                    ),
                  ],
                  const Spacer(),
                  FilledButton.icon(
                    key: const ValueKey('extension-terminal-save'),
                    onPressed: _saving ? null : _saveSource,
                    icon: const Icon(Icons.save_rounded, size: 18),
                    label: Text(_saving ? '保存中' : '保存源码'),
                  ),
                ],
              ),
              if (_saveError != null) ...[
                const SizedBox(height: 8),
                Text(
                  _saveError!,
                  key: const ValueKey('extension-terminal-save-error'),
                  style: MoliType.sans(fontSize: 13, color: scheme.error),
                ),
              ],
              const SizedBox(height: 8),
              Expanded(
                flex: 5,
                child: TextField(
                  key: const ValueKey('extension-terminal-source'),
                  controller: _sourceController,
                  expands: true,
                  maxLines: null,
                  minLines: null,
                  textAlignVertical: TextAlignVertical.top,
                  style: mono,
                  decoration: InputDecoration(
                    filled: true,
                    fillColor: scheme.surfaceContainerLow.withValues(
                      alpha: 0.9,
                    ),
                    contentPadding: const EdgeInsets.all(12),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide(
                        color: scheme.outlineVariant.withValues(alpha: 0.6),
                      ),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide(
                        color: scheme.outlineVariant.withValues(alpha: 0.6),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
