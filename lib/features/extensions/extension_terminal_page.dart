import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/app_theme.dart';
import '../../widgets/floating_button.dart';
import '../../widgets/moli_floating_page.dart';
import '../../widgets/moli_page_route.dart';
import '../../widgets/moli_sheet.dart';
import '../../widgets/moli_snackbar.dart';
import 'extension_models.dart';
import 'extension_store.dart';

/// 扩展终端入口页：调试与编辑源码分开为两个二级页面。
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
  late InstalledExtension _extension = widget.extension;

  /// 右上三点多功能抽屉（单这个源）：清除 Cookie。
  Future<void> _showMore() async {
    final action = await showMoliSheet<String>(
      context: context,
      builder: (ctx) => MoliMenuSheet(
        title: _extension.config.name,
        items: [
          MoliMenuItem(
            icon: Icons.cookie_outlined,
            label: '清除 Cookie',
            onTap: () => Navigator.pop(ctx, 'clearCookies'),
          ),
        ],
      ),
    );
    if (!mounted || action != 'clearCookies') return;
    try {
      final count = await widget.store.clearCookies(_extension.config.id);
      if (!mounted) return;
      showMoliSnackBar(
        context,
        count > 0
            ? '已清除「${_extension.config.name}」的 Cookie（$count 个站点）'
            : '「${_extension.config.name}」没有可清除的 Cookie',
      );
    } catch (e) {
      if (mounted) showMoliSnackBar(context, '清除 Cookie 失败：$e');
    }
  }

  Future<void> _openDebug() async {
    await Navigator.of(context).push(
      MoliPageRoute<void>(
        builder: (_) =>
            ExtensionDebugPage(extension: _extension, store: widget.store),
      ),
    );
  }

  Future<void> _openEdit() async {
    await Navigator.of(context).push(
      MoliPageRoute<void>(
        builder: (_) =>
            ExtensionSourceEditPage(extension: _extension, store: widget.store),
      ),
    );
    // 编辑页可能已保存新源码，返回后从 store 重读，避免调试用旧脚本。
    final items = await widget.store.list();
    if (!mounted) return;
    for (final e in items) {
      if (e.config.id == _extension.config.id) {
        setState(() => _extension = e);
        break;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final config = _extension.config;
    Widget entry({
      required Key key,
      required IconData icon,
      required String title,
      required VoidCallback onTap,
    }) {
      return Card(
        key: key,
        margin: const EdgeInsets.only(bottom: 12),
        child: ListTile(
          leading: CircleAvatar(
            backgroundColor: scheme.primaryContainer,
            child: Icon(icon, color: scheme.onPrimaryContainer),
          ),
          title: Text(
            title,
            style: MoliType.serif(fontSize: 17, fontWeight: FontWeight.w700),
          ),
          trailing: const Icon(Icons.chevron_right_rounded),
          onTap: onTap,
        ),
      );
    }

    return MoliFloatingScaffold(
      title: '${config.name} 终端',
      trailing: [
        MoliFloatingButton(
          key: const ValueKey('extension-terminal-more'),
          icon: Icons.more_vert_rounded,
          tooltip: '多功能',
          onPressed: _showMore,
        ),
      ],
      body: ListView(
        padding: EdgeInsets.fromLTRB(
          18,
          MoliFloatingScaffold.topPadding(context) + 8,
          18,
          MoliFloatingScaffold.bottomPadding(context),
        ),
        children: [
          Text(
            '${config.name} · v${config.version}',
            style: MoliType.serif(
              fontSize: 22,
              fontWeight: FontWeight.w700,
              color: scheme.onSurface,
            ),
          ),
          const SizedBox(height: 18),
          entry(
            key: const ValueKey('extension-terminal-open-debug'),
            icon: Icons.terminal_rounded,
            title: '调试扩展',
            onTap: _openDebug,
          ),
          entry(
            key: const ValueKey('extension-terminal-open-edit'),
            icon: Icons.code_rounded,
            title: '编辑源码',
            onTap: _openEdit,
          ),
        ],
      ),
    );
  }
}

/// 调试二级页：跑搜索→发现→详情→目录→正文全链，面板逐行显示、
/// 可上下滚动、可复制，重新调试先清面板；默认调试词「我的」可改。
class ExtensionDebugPage extends StatefulWidget {
  const ExtensionDebugPage({
    super.key,
    required this.extension,
    required this.store,
  });

  final InstalledExtension extension;
  final ExtensionStore store;

  @override
  State<ExtensionDebugPage> createState() => _ExtensionDebugPageState();
}

class _ExtensionDebugPageState extends State<ExtensionDebugPage> {
  final _keywordController = TextEditingController(text: '我的');
  final _panelScroll = ScrollController();
  final List<String> _lines = [];
  bool _running = false;

  /// 自动滚到底：默认开；用户手动上滑查看时自动关，滑回底部自动开。
  bool _autoScroll = true;
  bool _programmaticScroll = false;

  @override
  void initState() {
    super.initState();
    _panelScroll.addListener(_onPanelScroll);
  }

  @override
  void dispose() {
    _keywordController.dispose();
    _panelScroll.dispose();
    super.dispose();
  }

  void _onPanelScroll() {
    if (_programmaticScroll || !_panelScroll.hasClients) return;
    final pos = _panelScroll.position;
    final atBottom = pos.pixels >= pos.maxScrollExtent - 40;
    if (atBottom != _autoScroll && mounted) {
      setState(() => _autoScroll = atBottom);
    }
  }

  void _appendLine(String line) {
    if (!mounted) return;
    setState(() => _lines.add(line));
    if (!_autoScroll) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_panelScroll.hasClients) return;
      _programmaticScroll = true;
      _panelScroll
          .animateTo(
            _panelScroll.position.maxScrollExtent,
            duration: const Duration(milliseconds: 120),
            curve: Curves.easeOut,
          )
          .whenComplete(() => _programmaticScroll = false);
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
      _autoScroll = true;
    });
    try {
      await widget.store.debugExtension(
        widget.extension,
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

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final mono = TextStyle(
      fontFamily: 'monospace',
      fontSize: 12.5,
      height: 1.45,
      color: scheme.onSurface,
    );
    return MoliFloatingScaffold(
      title: '调试扩展',
      trailing: [
        MoliFloatingButton(
          key: const ValueKey('extension-terminal-copy'),
          icon: Icons.content_copy_rounded,
          tooltip: '复制调试记录',
          onPressed: _copyPanel,
        ),
      ],
      body: Padding(
        padding: EdgeInsets.fromLTRB(
          16,
          MoliFloatingScaffold.topPadding(context),
          16,
          MoliFloatingScaffold.bottomPadding(context),
        ),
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
              ],
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                Text(
                  '自动滚动',
                  style: MoliType.sans(
                    fontSize: 12.5,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                Switch(
                  key: const ValueKey('extension-terminal-autoscroll'),
                  value: _autoScroll,
                  onChanged: (v) {
                    setState(() => _autoScroll = v);
                    if (v && _panelScroll.hasClients) {
                      _programmaticScroll = true;
                      _panelScroll
                          .animateTo(
                            _panelScroll.position.maxScrollExtent,
                            duration: const Duration(milliseconds: 200),
                            curve: Curves.easeOut,
                          )
                          .whenComplete(() => _programmaticScroll = false);
                    }
                  },
                ),
                const Spacer(),
                if (_lines.isNotEmpty)
                  Text(
                    '${_lines.length} 行',
                    style: MoliType.sans(
                      fontSize: 12.5,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            Expanded(
              child: Container(
                key: const ValueKey('extension-terminal-panel'),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerLow.withValues(alpha: 0.9),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: scheme.outlineVariant.withValues(alpha: 0.6),
                  ),
                ),
                clipBehavior: Clip.antiAlias,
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
                    // 逐行 ListView：长日志可上下滚动（旧 SelectableText
                    // 整块会抢走拖动手势导致面板滑不动）；复制走右上按钮，
                    // 长按单行也可复制该行。
                    : Scrollbar(
                        controller: _panelScroll,
                        child: ListView.builder(
                          key: const ValueKey('extension-terminal-panel-text'),
                          controller: _panelScroll,
                          physics: const AlwaysScrollableScrollPhysics(),
                          padding: const EdgeInsets.all(12),
                          itemCount: _lines.length,
                          itemBuilder: (context, i) => GestureDetector(
                            onLongPress: () async {
                              await Clipboard.setData(
                                ClipboardData(text: _lines[i]),
                              );
                              if (context.mounted) {
                                showMoliSnackBar(context, '已复制该行');
                              }
                            },
                            child: Text(_lines[i], style: mono),
                          ),
                        ),
                      ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 编辑源码二级页：保存前沙盒校验 config，失败报错不落库，
/// 保存成功立即生效并把新扩展回传终端入口页。
class ExtensionSourceEditPage extends StatefulWidget {
  const ExtensionSourceEditPage({
    super.key,
    required this.extension,
    required this.store,
  });

  final InstalledExtension extension;
  final ExtensionStore store;

  @override
  State<ExtensionSourceEditPage> createState() =>
      _ExtensionSourceEditPageState();
}

class _ExtensionSourceEditPageState extends State<ExtensionSourceEditPage> {
  late InstalledExtension _extension;
  late final TextEditingController _sourceController;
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
    _sourceController.dispose();
    super.dispose();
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
    return MoliFloatingScaffold(
      title: '编辑源码',
      trailing: [
        MoliFloatingButton(
          key: const ValueKey('extension-terminal-save'),
          icon: Icons.save_rounded,
          tooltip: '保存源码',
          label: _saving ? '保存中' : '保存',
          background: scheme.primary,
          foreground: scheme.onPrimary,
          onPressed: _saving ? null : _saveSource,
        ),
      ],
      body: Padding(
        padding: EdgeInsets.fromLTRB(
          16,
          MoliFloatingScaffold.topPadding(context),
          16,
          MoliFloatingScaffold.bottomPadding(context),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Text(
                  '${_extension.config.name} · v${_extension.config.version}',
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
                  fillColor: scheme.surfaceContainerLow.withValues(alpha: 0.9),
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
    );
  }
}
