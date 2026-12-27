import 'dart:convert';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/app_theme.dart';
import '../library/library_controller.dart';
import '../../widgets/edge_blur_band.dart';
import '../../widgets/moli_dialog.dart';
import '../../widgets/moli_page_route.dart';
import '../../widgets/moli_sheet.dart';
import '../../widgets/moli_snackbar.dart';
import '../reader/reader_screen.dart';
import 'extension_aggregate.dart';
import 'extension_models.dart';
import 'extension_store.dart';

ExtensionStore? _fallbackStore;

/// 优先用 main 注入的 ExtensionStore；测试/嵌入场景无 provider 时
/// 按 LibraryController 的 repository 兜底创建一个（同进程单例）。
/// 供书架搜索等页面取同一 ExtensionStore。
ExtensionStore extensionStoreOf(BuildContext context) => _storeOf(context);

ExtensionStore _storeOf(BuildContext context) {
  try {
    return Provider.of<ExtensionStore>(context, listen: false);
  } on ProviderNotFoundException {
    return _fallbackStore ??= ExtensionStore(
      context.read<LibraryController>().repository,
    );
  }
}

/// 扩展页（底栏「扩展」）：我的扩展 + 聚合搜索入口 + 多功能抽屉。
/// 顶部与「我的/统计/设置」对齐（insets.top+74、serif 31/36 标题），
/// 上下模糊带高度与「我的」页一致（top+150 / bottom+110）。
class ExtensionDiscoverPage extends StatefulWidget {
  const ExtensionDiscoverPage({super.key, this.active = true});
  final bool active;

  @override
  State<ExtensionDiscoverPage> createState() => _ExtensionDiscoverPageState();
}

class _ExtensionDiscoverPageState extends State<ExtensionDiscoverPage> {
  List<InstalledExtension> _extensions = const [];
  bool _loading = true;
  String? _error;
  String _layout = 'list';
  bool _groupByType = false;
  final _scrollController = ScrollController();
  final _scrolling = ValueNotifier<bool>(false);

  ExtensionStore get _store => _storeOf(context);

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _wireUiHandler();
      _reload();
    });
  }

  @override
  void dispose() {
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _scrolling.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scrolling.value) _scrolling.value = true;
  }

  bool _onScrollNotification(ScrollNotification n) {
    if (n is ScrollEndNotification && _scrolling.value) {
      _scrolling.value = false;
    }
    return false;
  }

  void _wireUiHandler() {
    _store.uiHandler = (action, payload) async {
      if (!mounted) throw const ExtensionException('界面未就绪');
      switch (action) {
        case 'ui.toast':
          showMoliSnackBar(context, '${payload['message'] ?? ''}');
          return true;
        case 'ui.confirm':
          return await showMoliDialog<bool>(
                context: context,
                builder: (ctx) => AlertDialog(
                  title: Text('${payload['title'] ?? '确认'}'),
                  content: Text('${payload['message'] ?? ''}'),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(ctx, false),
                      child: Text('${payload['cancelText'] ?? '取消'}'),
                    ),
                    FilledButton(
                      onPressed: () => Navigator.pop(ctx, true),
                      child: Text('${payload['confirmText'] ?? '确定'}'),
                    ),
                  ],
                ),
              ) ??
              false;
        case 'ui.prompt':
          final controller = TextEditingController(
            text: '${payload['initial'] ?? ''}',
          );
          final result = await showMoliDialog<String>(
            context: context,
            builder: (ctx) => AlertDialog(
              title: Text('${payload['title'] ?? '输入'}'),
              content: TextField(
                controller: controller,
                autofocus: true,
                decoration: InputDecoration(
                  hintText: '${payload['placeholder'] ?? ''}',
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('取消'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(ctx, controller.text),
                  child: const Text('确定'),
                ),
              ],
            ),
          );
          return result;
        case 'ui.select':
          final options = (payload['options'] as List? ?? const [])
              .whereType<Map>()
              .toList();
          return showMoliSheet<dynamic>(
            context: context,
            builder: (ctx) => SafeArea(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ListTile(title: Text('${payload['title'] ?? '请选择'}')),
                  for (final o in options)
                    ListTile(
                      title: Text('${o['title'] ?? o['id']}'),
                      onTap: () => Navigator.pop(ctx, o['id']),
                    ),
                ],
              ),
            ),
          );
        default:
          throw ExtensionException('不支持的界面指令 $action');
      }
    };
  }

  Future<void> _reload() async {
    try {
      final items = await _store.list();
      final layout = await _store.layout();
      final group = await _store.groupByType();
      if (!mounted) return;
      setState(() {
        _extensions = items;
        _layout = layout;
        _groupByType = group;
        _loading = false;
        _error = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '$e';
      });
    }
  }

  Future<void> _openImport() async {
    final imported = await Navigator.of(context).push<bool>(
      MoliPageRoute<bool>(builder: (_) => const ExtensionImportPage()),
    );
    if (imported == true) await _reload();
  }

  void _openAggregate() {
    Navigator.of(context).push(
      MoliPageRoute<void>(builder: (_) => const ExtensionAggregateSearchPage()),
    );
  }

  /// 右上角 + 多功能抽屉：导入 / 扩展管理 / 扩展布局 / 扩展分类。
  Future<void> _openDrawer() async {
    final action = await showMoliSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const ListTile(title: Text('扩展')),
            ListTile(
              leading: const Icon(Icons.file_open_outlined),
              title: const Text('导入 JS 扩展'),
              subtitle: const Text('文件 / 链接 / 粘贴代码'),
              onTap: () => Navigator.pop(ctx, 'import'),
            ),
            ListTile(
              leading: const Icon(Icons.tune_rounded),
              title: const Text('扩展管理'),
              subtitle: const Text('启停、删除、调试日志'),
              onTap: () => Navigator.pop(ctx, 'manage'),
            ),
            ListTile(
              leading: const Icon(Icons.grid_view_rounded),
              title: const Text('扩展布局'),
              subtitle: Text(_layout == 'grid' ? '当前：网格' : '当前：列表'),
              onTap: () => Navigator.pop(ctx, 'layout'),
            ),
            ListTile(
              leading: const Icon(Icons.category_outlined),
              title: const Text('扩展分类'),
              subtitle: Text(_groupByType ? '当前：按类型分组' : '当前：全部平铺'),
              onTap: () => Navigator.pop(ctx, 'category'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || action == null) return;
    switch (action) {
      case 'import':
        await _openImport();
      case 'manage':
        await Navigator.of(context).push(
          MoliPageRoute<void>(builder: (_) => const ExtensionManagePage()),
        );
        await _reload();
      case 'layout':
        await _pickLayout();
      case 'category':
        await _pickCategory();
    }
  }

  Future<void> _pickLayout() async {
    final picked = await showMoliSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const ListTile(title: Text('扩展布局')),
            ListTile(
              leading: const Icon(Icons.view_list_rounded),
              title: const Text('列表'),
              trailing: _layout == 'list'
                  ? const Icon(Icons.check_rounded)
                  : null,
              onTap: () => Navigator.pop(ctx, 'list'),
            ),
            ListTile(
              leading: const Icon(Icons.grid_view_rounded),
              title: const Text('网格'),
              trailing: _layout == 'grid'
                  ? const Icon(Icons.check_rounded)
                  : null,
              onTap: () => Navigator.pop(ctx, 'grid'),
            ),
          ],
        ),
      ),
    );
    if (picked == null || !mounted) return;
    await _store.setLayout(picked);
    if (mounted) setState(() => _layout = picked);
  }

  Future<void> _pickCategory() async {
    final picked = await showMoliSheet<bool>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const ListTile(title: Text('扩展分类')),
            ListTile(
              leading: const Icon(Icons.all_inclusive_rounded),
              title: const Text('全部平铺'),
              trailing: !_groupByType ? const Icon(Icons.check_rounded) : null,
              onTap: () => Navigator.pop(ctx, false),
            ),
            ListTile(
              leading: const Icon(Icons.category_outlined),
              title: const Text('按类型分组'),
              subtitle: const Text('书籍 / 漫画 / 音频 / 视频'),
              trailing: _groupByType ? const Icon(Icons.check_rounded) : null,
              onTap: () => Navigator.pop(ctx, true),
            ),
          ],
        ),
      ),
    );
    if (picked == null || !mounted) return;
    await _store.setGroupByType(picked);
    if (mounted) setState(() => _groupByType = picked);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final insets = MediaQuery.paddingOf(context);
    final width = MediaQuery.sizeOf(context).width;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Scaffold(
      backgroundColor: scheme.surface,
      body: Stack(
        children: [
          NotificationListener<ScrollNotification>(
            onNotification: _onScrollNotification,
            child: CustomScrollView(
              controller: _scrollController,
              physics: const AlwaysScrollableScrollPhysics(),
              slivers: [
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(
                    18,
                    insets.top + 74,
                    18,
                    insets.bottom + 120,
                  ),
                  sliver: SliverMainAxisGroup(
                    slivers: [
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: const EdgeInsets.only(top: 4, bottom: 8),
                          child: Row(
                            children: [
                              Expanded(
                                child: Semantics(
                                  header: true,
                                  child: Text(
                                    '我的扩展',
                                    style: MoliType.serif(
                                      fontSize: width < 560 ? 31 : 36,
                                      fontWeight: FontWeight.w700,
                                      height: 1.2,
                                      letterSpacing: 1.2,
                                      color: scheme.onSurface,
                                    ),
                                  ),
                                ),
                              ),
                              IconButton(
                                key: const ValueKey('extension-search'),
                                icon: const Icon(Icons.search_rounded),
                                tooltip: '聚合搜索',
                                onPressed: _openAggregate,
                              ),
                              IconButton(
                                key: const ValueKey('extension-plus'),
                                icon: const Icon(Icons.add_rounded),
                                tooltip: '扩展功能',
                                onPressed: _openDrawer,
                              ),
                            ],
                          ),
                        ),
                      ),
                      SliverToBoxAdapter(child: _buildBody()),
                    ],
                  ),
                ),
              ],
            ),
          ),
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: insets.top + 150,
            child: ValueListenableBuilder<bool>(
              valueListenable: _scrolling,
              builder: (context, scrolling, _) => EdgeBlurBand(
                fromTop: true,
                tint: scheme.surface,
                isDark: isDark,
                blurEnabled: !scrolling && widget.active,
              ),
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: insets.bottom + 110,
            child: ValueListenableBuilder<bool>(
              valueListenable: _scrolling,
              builder: (context, scrolling, _) => EdgeBlurBand(
                fromTop: false,
                tint: scheme.surface,
                isDark: isDark,
                blurEnabled: !scrolling && widget.active,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBody() {
    if (_loading) {
      return const Padding(
        padding: EdgeInsets.only(top: 80),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    if (_error != null) {
      return _ErrorState(message: _error!, onRetry: _reload);
    }
    if (_extensions.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.only(top: 64),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.extension_outlined, size: 56),
              const SizedBox(height: 16),
              Text(
                '还没有扩展',
                style: MoliType.serif(
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 8),
              const Text(
                '导入一个纯 JS 扩展文件，书籍内容会出现在这里。',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 20),
              FilledButton.icon(
                onPressed: _openImport,
                icon: const Icon(Icons.file_open_outlined),
                label: const Text('导入 .js 扩展'),
              ),
            ],
          ),
        ),
      );
    }
    if (_groupByType) {
      const labels = {
        'book': '书籍',
        'comic': '漫画',
        'audio': '音频',
        'video': '视频',
      };
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final type in labels.keys)
            if (_extensions.any((e) => e.config.type == type)) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(2, 16, 2, 8),
                child: Text(
                  labels[type]!,
                  style: MoliType.serif(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              _extensionCollection(
                _extensions.where((e) => e.config.type == type).toList(),
              ),
            ],
        ],
      );
    }
    return _extensionCollection(_extensions);
  }

  Widget _extensionCollection(List<InstalledExtension> items) {
    if (_layout == 'grid') {
      return GridView.builder(
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: 3,
          mainAxisSpacing: 12,
          crossAxisSpacing: 12,
          childAspectRatio: 0.82,
        ),
        itemCount: items.length,
        itemBuilder: (context, i) => _extensionGridCard(items[i]),
      );
    }
    return Column(children: [for (final ext in items) _extensionListCard(ext)]);
  }

  void _openExtension(InstalledExtension ext) {
    if (!ext.enabled) return;
    Navigator.of(context).push(
      MoliPageRoute<void>(builder: (_) => ExtensionHomePage(extension: ext)),
    );
  }

  Widget _extensionListCard(InstalledExtension ext) {
    final config = ext.config;
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: ListTile(
        leading: CircleAvatar(
          child: Text(
            (config.icon != null && config.icon!.length <= 2)
                ? config.icon!
                : config.name.characters.first,
          ),
        ),
        title: Text(config.name),
        subtitle: Text(
          [
            '书籍',
            if (config.description != null) config.description!,
            'v${config.version}',
          ].join(' · '),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        trailing: Switch(
          value: ext.enabled,
          onChanged: (v) async {
            await _store.setEnabled(config.id, v);
            await _reload();
          },
        ),
        onTap: ext.enabled ? () => _openExtension(ext) : null,
        onLongPress: () => showExtensionMenu(context, _store, ext, _reload),
      ),
    );
  }

  Widget _extensionGridCard(InstalledExtension ext) {
    final config = ext.config;
    return Card(
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: ext.enabled ? () => _openExtension(ext) : null,
        onLongPress: () => showExtensionMenu(context, _store, ext, _reload),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              CircleAvatar(
                radius: 24,
                child: Text(
                  (config.icon != null && config.icon!.length <= 2)
                      ? config.icon!
                      : config.name.characters.first,
                ),
              ),
              const SizedBox(height: 10),
              Text(
                config.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
              ),
              Text(
                ext.enabled ? '书籍 · v${config.version}' : '已停用',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 扩展长按菜单：调试日志 / 删除（扩展页与管理页共用）。
Future<void> showExtensionMenu(
  BuildContext context,
  ExtensionStore store,
  InstalledExtension ext,
  Future<void> Function() onChanged,
) async {
  final action = await showMoliSheet<String>(
    context: context,
    builder: (ctx) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(title: Text(ext.config.name)),
          ListTile(
            leading: const Icon(Icons.terminal_outlined),
            title: const Text('调试日志'),
            onTap: () => Navigator.pop(ctx, 'log'),
          ),
          ListTile(
            leading: const Icon(Icons.delete_outline),
            title: const Text('删除扩展'),
            onTap: () => Navigator.pop(ctx, 'delete'),
          ),
        ],
      ),
    ),
  );
  if (!context.mounted) return;
  if (action == 'delete') {
    await store.remove(ext.config.id);
    await onChanged();
  } else if (action == 'log') {
    final logs = store.runtimeFor(ext).logs;
    await showMoliDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('${ext.config.name} 调试日志'),
        content: SizedBox(
          width: double.maxFinite,
          child: SingleChildScrollView(
            child: SelectableText(
              logs.isEmpty ? '暂无日志' : logs.join('\n'),
              style: const TextStyle(fontSize: 12),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }
}

/// 扩展管理页：启停 / 删除 / 调试日志。
class ExtensionManagePage extends StatefulWidget {
  const ExtensionManagePage({super.key});
  @override
  State<ExtensionManagePage> createState() => _ExtensionManagePageState();
}

class _ExtensionManagePageState extends State<ExtensionManagePage> {
  List<InstalledExtension> _extensions = const [];
  bool _loading = true;
  ExtensionStore get _store => _storeOf(context);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _reload());
  }

  Future<void> _reload() async {
    final items = await _store.list();
    if (mounted) {
      setState(() {
        _extensions = items;
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('扩展管理'), centerTitle: true),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _extensions.isEmpty
          ? const Center(child: Text('还没有扩展'))
          : ListView.builder(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
              itemCount: _extensions.length,
              itemBuilder: (context, i) {
                final ext = _extensions[i];
                return Card(
                  margin: const EdgeInsets.only(bottom: 12),
                  child: ListTile(
                    title: Text(ext.config.name),
                    subtitle: Text(
                      '书籍 · v${ext.config.version} · ${ext.config.id}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          icon: const Icon(Icons.terminal_outlined),
                          tooltip: '调试日志',
                          onPressed: () =>
                              showExtensionMenu(context, _store, ext, _reload),
                        ),
                        Switch(
                          value: ext.enabled,
                          onChanged: (v) async {
                            await _store.setEnabled(ext.config.id, v);
                            await _reload();
                          },
                        ),
                      ],
                    ),
                    onLongPress: () =>
                        showExtensionMenu(context, _store, ext, _reload),
                  ),
                );
              },
            ),
    );
  }
}

/// 导入 JS 扩展页：文件 / 链接 / 粘贴代码（书架 + 与扩展页共用）。
class ExtensionImportPage extends StatefulWidget {
  const ExtensionImportPage({super.key});
  @override
  State<ExtensionImportPage> createState() => _ExtensionImportPageState();
}

class _ExtensionImportPageState extends State<ExtensionImportPage> {
  final _linkController = TextEditingController();
  final _pasteController = TextEditingController();
  bool _busy = false;
  ExtensionStore get _store => _storeOf(context);

  @override
  void dispose() {
    _linkController.dispose();
    _pasteController.dispose();
    super.dispose();
  }

  Future<void> _doImport(Future<InstalledExtension> Function() action) async {
    setState(() => _busy = true);
    try {
      final ext = await action();
      if (!mounted) return;
      showMoliSnackBar(context, '已导入扩展「${ext.config.name}」');
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      showMoliSnackBar(context, '导入失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _importFromFile() async {
    final file = await openFile(
      acceptedTypeGroups: const [
        XTypeGroup(label: 'JS 扩展', extensions: ['js']),
      ],
    );
    if (file == null) return;
    final script = await file.readAsString();
    await _doImport(() => _store.importScript(script));
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      backgroundColor: scheme.surface,
      appBar: AppBar(title: const Text('导入 JS 扩展'), centerTitle: true),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(18, 12, 18, 40),
        children: [
          Card(
            child: ListTile(
              leading: const Icon(Icons.file_open_outlined),
              title: const Text('从文件导入 .js'),
              subtitle: const Text('选择扩展文件'),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: _busy ? null : _importFromFile,
            ),
          ),
          const SizedBox(height: 20),
          Text(
            '从链接导入',
            style: MoliType.serif(fontSize: 16, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _linkController,
            decoration: const InputDecoration(
              hintText: 'https://…/extension.js',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 10),
          FilledButton.tonal(
            onPressed: _busy
                ? null
                : () {
                    final url = _linkController.text.trim();
                    if (url.isEmpty) return;
                    _doImport(() => _store.importFromUrl(url));
                  },
            child: const Text('下载并导入'),
          ),
          const SizedBox(height: 24),
          Text(
            '粘贴代码导入',
            style: MoliType.serif(fontSize: 16, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _pasteController,
            maxLines: 8,
            decoration: const InputDecoration(
              hintText: 'var config = {...}',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 10),
          FilledButton.tonal(
            onPressed: _busy
                ? null
                : () {
                    final script = _pasteController.text.trim();
                    if (script.isEmpty) return;
                    _doImport(() => _store.importScript(script));
                  },
            child: const Text('导入粘贴的代码'),
          ),
          if (_busy) ...[
            const SizedBox(height: 20),
            const Center(child: CircularProgressIndicator()),
          ],
        ],
      ),
    );
  }
}

/// 聚合搜索页：跨扩展同时搜，谁快谁先出，最佳匹配合并列表。
class ExtensionAggregateSearchPage extends StatefulWidget {
  const ExtensionAggregateSearchPage({super.key, this.initialQuery = ''});
  final String initialQuery;
  @override
  State<ExtensionAggregateSearchPage> createState() =>
      _ExtensionAggregateSearchPageState();
}

class _ExtensionAggregateSearchPageState
    extends State<ExtensionAggregateSearchPage> {
  late final _controller = TextEditingController(text: widget.initialQuery);
  final _scrollController = ScrollController();
  List<AggregateEntry> _entries = const [];
  final List<String> _errors = [];
  bool _searching = false;
  int _pending = 0;
  String _key = '';
  int _page = 1;
  bool _hasMore = false;
  AggregateMerger? _merger;
  int _runId = 0;

  ExtensionStore get _store => _storeOf(context);

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    if (widget.initialQuery.trim().isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _search(reset: true));
    }
  }

  @override
  void dispose() {
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_hasMore || _searching) return;
    final pos = _scrollController.position;
    if (pos.pixels >= pos.maxScrollExtent - 320) {
      _page++;
      _search(reset: false);
    }
  }

  Future<void> _search({required bool reset}) async {
    if (reset) {
      _key = _controller.text.trim();
      _page = 1;
      _merger = AggregateMerger(_key);
      _errors.clear();
      _entries = const [];
    }
    if (_key.isEmpty) return;
    final run = ++_runId;
    setState(() {
      _searching = true;
      _hasMore = true;
    });
    final before = _merger!.length;
    await _store.aggregateSearch(
      _key,
      _page,
      merger: _merger,
      onUpdate: (entries, pending) {
        if (!mounted || run != _runId) return;
        setState(() {
          _entries = entries;
          _pending = pending;
        });
      },
      onError: (name, error) {
        if (!mounted || run != _runId) return;
        setState(() => _errors.add('$name：$error'));
      },
    );
    if (!mounted || run != _runId) return;
    setState(() {
      _searching = false;
      _pending = 0;
      // 本页没有新增合并条目视为到底，停止自动加载。
      _hasMore = _merger!.length > before;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: TextField(
          controller: _controller,
          autofocus: widget.initialQuery.isEmpty,
          textInputAction: TextInputAction.search,
          decoration: const InputDecoration(
            hintText: '聚合搜索所有扩展',
            border: InputBorder.none,
          ),
          onSubmitted: (_) => _search(reset: true),
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.search_rounded),
            tooltip: '聚合搜索',
            onPressed: () => _search(reset: true),
          ),
        ],
      ),
      body: _buildBody(),
    );
  }

  Widget _buildBody() {
    if (_key.isEmpty) {
      return const Center(child: Text('输入关键词，跨所有已启用扩展搜索'));
    }
    if (_searching && _entries.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    return ListView.builder(
      controller: _scrollController,
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
      itemCount: _entries.length + 1,
      itemBuilder: (context, i) {
        if (i == _entries.length) {
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Column(
              children: [
                if (_searching)
                  Text('正在搜索…还剩 $_pending 个扩展')
                else if (!_hasMore && _entries.isNotEmpty)
                  const Text('没有更多了'),
                for (final e in _errors)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      e,
                      style: TextStyle(
                        fontSize: 12,
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ),
              ],
            ),
          );
        }
        final entry = _entries[i];
        return AggregateEntryTile(
          entry: entry,
          onTapSource: (source) => Navigator.of(context).push(
            MoliPageRoute<void>(
              builder: (_) => ExtensionDetailPage(
                extension: source.extension,
                item: source.item,
              ),
            ),
          ),
        );
      },
    );
  }
}

/// 聚合条目：主来源信息 + 全部来源 chips（同书去重合并）。
class AggregateEntryTile extends StatelessWidget {
  const AggregateEntryTile({
    super.key,
    required this.entry,
    required this.onTapSource,
  });
  final AggregateEntry entry;
  final void Function(AggregateSource source) onTapSource;

  @override
  Widget build(BuildContext context) {
    final item = entry.item;
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => onTapSource(entry.primary),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 44,
                height: 60,
                child: item.cover == null
                    ? const ColoredBox(
                        color: Color(0xFFE8E2D5),
                        child: Icon(Icons.menu_book_outlined),
                      )
                    : Image.network(
                        item.cover!,
                        fit: BoxFit.cover,
                        errorBuilder: (_, _, _) => const ColoredBox(
                          color: Color(0xFFE8E2D5),
                          child: Icon(Icons.menu_book_outlined),
                        ),
                      ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      [
                        if (item.author != null) item.author!,
                        if (item.kind != null) item.kind!,
                        if (item.latest != null) item.latest!,
                      ].join(' · '),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final source in entry.sources)
                          ActionChip(
                            label: Text(source.extension.config.name),
                            visualDensity: VisualDensity.compact,
                            onPressed: () => onTapSource(source),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ErrorState extends StatelessWidget {
  const _ErrorState({required this.message, required this.onRetry});
  final String message;
  final VoidCallback onRetry;
  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.error_outline, size: 44),
          const SizedBox(height: 12),
          Text(message, textAlign: TextAlign.center),
          const SizedBox(height: 16),
          FilledButton(onPressed: onRetry, child: const Text('重试')),
        ],
      ),
    ),
  );
}

class ExtensionItemTile extends StatelessWidget {
  const ExtensionItemTile({super.key, required this.item, required this.onTap});
  final ExtensionItem item;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: ListTile(
        leading: SizedBox(
          width: 44,
          height: 60,
          child: item.cover == null
              ? const ColoredBox(
                  color: Color(0xFFE8E2D5),
                  child: Icon(Icons.menu_book_outlined),
                )
              : Image.network(
                  item.cover!,
                  fit: BoxFit.cover,
                  errorBuilder: (_, _, _) => const ColoredBox(
                    color: Color(0xFFE8E2D5),
                    child: Icon(Icons.menu_book_outlined),
                  ),
                ),
        ),
        title: Text(item.title, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: Text(
          [
            if (item.author != null) item.author!,
            if (item.kind != null) item.kind!,
            if (item.latest != null) item.latest!,
          ].join(' · '),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        onTap: onTap,
      ),
    );
  }
}

/// 自动加载页脚：滚动到底自动下一页，无手动按钮。
class AutoLoadFooter extends StatelessWidget {
  const AutoLoadFooter({
    super.key,
    required this.loading,
    required this.hasMore,
  });
  final bool loading;
  final bool hasMore;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 16),
    child: Center(
      child: loading
          ? const SizedBox(
              width: 22,
              height: 22,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : Text(hasMore ? '' : '没有更多了'),
    ),
  );
}

bool nearScrollBottom(ScrollController c) =>
    c.hasClients && c.position.pixels >= c.position.maxScrollExtent - 320;

/// 扩展首页：分类浏览（explore）+ 搜索入口。
class ExtensionHomePage extends StatefulWidget {
  const ExtensionHomePage({super.key, required this.extension});
  final InstalledExtension extension;

  @override
  State<ExtensionHomePage> createState() => _ExtensionHomePageState();
}

class _ExtensionHomePageState extends State<ExtensionHomePage> {
  List<ExtensionItem> _items = const [];
  bool _loading = true;
  String? _error;
  int _page = 1;
  bool _hasMore = true;
  final _scrollController = ScrollController();
  ({ExtensionCategory category, String path})? _selected;

  ExtensionStore get _store => _storeOf(context);
  InstalledExtension get ext => widget.extension;

  List<({ExtensionCategory category, String path})> get _leaves => [
    for (final c in ext.config.categories) ...c.leaves,
  ];

  @override
  void initState() {
    super.initState();
    final leaves = _leaves;
    if (leaves.isNotEmpty) _selected = leaves.first;
    _scrollController.addListener(_onScroll);
    WidgetsBinding.instance.addPostFrameCallback((_) => _load(reset: true));
  }

  @override
  void dispose() {
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (_loading || !_hasMore) return;
    if (nearScrollBottom(_scrollController)) {
      _page++;
      _load(reset: false);
    }
  }

  Future<void> _load({required bool reset}) async {
    if (reset) {
      _page = 1;
      _hasMore = true;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final selected = _selected;
      final items = selected == null
          ? await _store.search(ext, '', _page)
          : await _store.explore(
              ext,
              selected.category.id,
              selected.category.defaultFilters,
              _page,
            );
      if (!mounted) return;
      setState(() {
        _items = reset ? items : [..._items, ...items];
        _hasMore = items.isNotEmpty;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '$e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      backgroundColor: scheme.surface,
      appBar: AppBar(
        title: Text(ext.config.name),
        centerTitle: true,
        actions: [
          IconButton(
            icon: const Icon(Icons.search_rounded),
            tooltip: '搜索',
            onPressed: () => Navigator.of(context).push(
              MoliPageRoute<void>(
                builder: (_) => ExtensionSearchPage(extension: ext),
              ),
            ),
          ),
        ],
      ),
      body: Column(
        children: [
          if (_leaves.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
              child: InkWell(
                borderRadius: BorderRadius.circular(999),
                onTap: _pickCategory,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 18,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text('切换分类 · ${_selected?.path ?? ''}'),
                      const Icon(Icons.keyboard_arrow_down_rounded),
                    ],
                  ),
                ),
              ),
            ),
          Expanded(child: _buildList()),
        ],
      ),
    );
  }

  Future<void> _pickCategory() async {
    final picked =
        await showMoliSheet<({ExtensionCategory category, String path})>(
          context: context,
          builder: (ctx) => SafeArea(
            child: ListView(
              shrinkWrap: true,
              children: [
                for (final leaf in _leaves)
                  ListTile(
                    title: Text(leaf.path),
                    trailing: leaf.category.id == _selected?.category.id
                        ? const Icon(Icons.check_rounded)
                        : null,
                    onTap: () => Navigator.pop(ctx, leaf),
                  ),
              ],
            ),
          ),
        );
    if (picked != null && mounted) {
      setState(() => _selected = picked);
      await _load(reset: true);
    }
  }

  Widget _buildList() {
    if (_loading && _items.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null && _items.isEmpty) {
      return _ErrorState(message: _error!, onRetry: () => _load(reset: true));
    }
    if (_items.isEmpty) {
      return const Center(child: Text('该分类暂无内容'));
    }
    return RefreshIndicator(
      onRefresh: () => _load(reset: true),
      child: ListView.builder(
        controller: _scrollController,
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        itemCount: _items.length + 1,
        itemBuilder: (context, i) {
          if (i == _items.length) {
            return AutoLoadFooter(loading: _loading, hasMore: _hasMore);
          }
          final item = _items[i];
          return ExtensionItemTile(
            item: item,
            onTap: () => Navigator.of(context).push(
              MoliPageRoute<void>(
                builder: (_) => ExtensionDetailPage(extension: ext, item: item),
              ),
            ),
          );
        },
      ),
    );
  }
}

/// 单扩展搜索页。
class ExtensionSearchPage extends StatefulWidget {
  const ExtensionSearchPage({super.key, required this.extension});
  final InstalledExtension extension;

  @override
  State<ExtensionSearchPage> createState() => _ExtensionSearchPageState();
}

class _ExtensionSearchPageState extends State<ExtensionSearchPage> {
  final _controller = TextEditingController();
  List<ExtensionItem> _items = const [];
  bool _loading = false;
  String? _error;
  String _key = '';
  int _page = 1;
  bool _hasMore = true;
  final _scrollController = ScrollController();

  ExtensionStore get _store => _storeOf(context);
  InstalledExtension get ext => widget.extension;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
  }

  @override
  void dispose() {
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (_loading || !_hasMore || _items.isEmpty) return;
    if (nearScrollBottom(_scrollController)) {
      _page++;
      _search(reset: false);
    }
  }

  Future<void> _search({required bool reset}) async {
    if (reset) {
      _key = _controller.text.trim();
      _page = 1;
      _hasMore = true;
    }
    if (_key.isEmpty) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final items = await _store.search(ext, _key, _page);
      if (!mounted) return;
      setState(() {
        _items = reset ? items : [..._items, ...items];
        _hasMore = items.isNotEmpty;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '$e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: TextField(
          controller: _controller,
          autofocus: true,
          textInputAction: TextInputAction.search,
          decoration: InputDecoration(
            hintText: ext.config.searchPlaceholder ?? '搜书名或作者',
            border: InputBorder.none,
          ),
          onSubmitted: (_) => _search(reset: true),
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.search_rounded),
            onPressed: () => _search(reset: true),
          ),
        ],
      ),
      body: _buildBody(),
    );
  }

  Widget _buildBody() {
    if (_loading && _items.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null && _items.isEmpty) {
      return _ErrorState(message: _error!, onRetry: () => _search(reset: true));
    }
    if (_items.isEmpty) {
      final hot = ext.config.hotKeywords;
      return ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (hot.isNotEmpty) ...[
            const Text('热门搜索'),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              children: [
                for (final k in hot)
                  ActionChip(
                    label: Text(k),
                    onPressed: () {
                      _controller.text = k;
                      _search(reset: true);
                    },
                  ),
              ],
            ),
          ] else
            const Center(child: Text('输入关键词搜索')),
        ],
      );
    }
    return ListView.builder(
      controller: _scrollController,
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
      itemCount: _items.length + 1,
      itemBuilder: (context, i) {
        if (i == _items.length) {
          return AutoLoadFooter(loading: _loading, hasMore: _hasMore);
        }
        final item = _items[i];
        return ExtensionItemTile(
          item: item,
          onTap: () => Navigator.of(context).push(
            MoliPageRoute<void>(
              builder: (_) => ExtensionDetailPage(extension: ext, item: item),
            ),
          ),
        );
      },
    );
  }
}

/// 详情页骨架（软件统一排）+ 扩展按钮 + 目录懒加载列表。
class ExtensionDetailPage extends StatefulWidget {
  const ExtensionDetailPage({
    super.key,
    required this.extension,
    required this.item,
  });
  final InstalledExtension extension;
  final ExtensionItem item;

  @override
  State<ExtensionDetailPage> createState() => _ExtensionDetailPageState();
}

class _ExtensionDetailPageState extends State<ExtensionDetailPage> {
  late ExtensionItem _item;
  List<ExtensionChapter> _chapters = const [];
  bool _loadingDetail = true;
  bool _loadingChapters = true;
  String? _detailError;
  String? _chaptersError;
  bool _onShelf = false;
  bool _busy = false;

  ExtensionStore get _store => _storeOf(context);
  InstalledExtension get ext => widget.extension;

  @override
  void initState() {
    super.initState();
    _item = widget.item;
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    final runtime = _store.runtimeFor(ext);
    await runtime.emit('detail.open', {'item': _item.toJson()});
    try {
      final detail = await _store.getDetail(ext, _item);
      if (mounted) {
        setState(() {
          _item = detail;
          _loadingDetail = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _loadingDetail = false;
          _detailError = '$e';
        });
      }
    }
    await _loadChapters();
    final onShelf = await _store.isOnShelf(ext.config.id, _item.id);
    if (mounted) setState(() => _onShelf = onShelf);
  }

  Future<void> _loadChapters() async {
    setState(() {
      _loadingChapters = true;
      _chaptersError = null;
    });
    try {
      final chapters = await _store.getChapters(ext, _item);
      if (!mounted) return;
      setState(() {
        _chapters = chapters;
        _loadingChapters = false;
      });
      await _store.runtimeFor(ext).emit('chapters.loaded', {
        'item': _item.toJson(),
        'count': chapters.length,
        'complete': true,
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadingChapters = false;
        _chaptersError = '$e';
      });
    }
  }

  Future<String?> _ensureShelf() async {
    if (_chapters.isEmpty) {
      showMoliSnackBar(context, '目录还没加载出来');
      return null;
    }
    setState(() => _busy = true);
    try {
      final bookId = await _store.addToShelf(ext, _item, _chapters);
      if (mounted) setState(() => _onShelf = true);
      return bookId;
    } catch (e) {
      if (mounted) showMoliSnackBar(context, '加入书架失败：$e');
      return null;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openReader({int chapterIndex = 0}) async {
    final bookId = await _ensureShelf();
    if (bookId == null || !mounted) return;
    final repository = context.read<LibraryController>().repository;
    final book = await repository.getBook(bookId);
    if (book == null || !mounted) return;
    await Navigator.of(context).push(
      MoliPageRoute<void>(
        builder: (_) => ReaderScreen(
          book: book,
          repository: repository,
          initialChapter: chapterIndex,
        ),
      ),
    );
  }

  Future<void> _tapButton(ExtensionButton button) async {
    final result = await _store.runtimeFor(ext).emit('button.tap', {
      'buttonId': button.id,
      'item': _item.toJson(),
    });
    if (!mounted) return;
    if (result is Map) {
      if (result['toast'] != null) {
        showMoliSnackBar(context, '${result['toast']}');
      }
      if (result['refresh'] == true) await _loadChapters();
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final buttons = _store
        .runtimeFor(ext)
        .buttons
        .where((b) => b.place == 'detail.actions')
        .toList();
    return Scaffold(
      backgroundColor: scheme.surface,
      appBar: AppBar(title: const Text('详情'), centerTitle: true),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 96,
                height: 132,
                child: _item.cover == null
                    ? const ColoredBox(
                        color: Color(0xFFE8E2D5),
                        child: Icon(Icons.menu_book_outlined, size: 40),
                      )
                    : Image.network(
                        _item.cover!,
                        fit: BoxFit.cover,
                        errorBuilder: (_, _, _) => const ColoredBox(
                          color: Color(0xFFE8E2D5),
                          child: Icon(Icons.menu_book_outlined, size: 40),
                        ),
                      ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _item.title,
                      style: MoliType.serif(
                        fontSize: 21,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      [
                        if (_item.author != null) _item.author!,
                        if (_item.kind != null) _item.kind!,
                        if (_item.wordCount != null)
                          '${(_item.wordCount! / 10000).toStringAsFixed(1)}万字',
                        if (_item.score != null) '${_item.score}分',
                      ].join(' · '),
                    ),
                    if (_item.latest != null) ...[
                      const SizedBox(height: 6),
                      Text('最新：${_item.latest}'),
                    ],
                    const SizedBox(height: 6),
                    Text(
                      '来源：${ext.config.name}',
                      style: TextStyle(color: scheme.outline),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (_loadingDetail) ...[
            const SizedBox(height: 16),
            const LinearProgressIndicator(),
          ],
          if (_detailError != null) ...[
            const SizedBox(height: 16),
            Text('详情补全失败：$_detailError', style: TextStyle(color: scheme.error)),
          ],
          if (_item.intro != null && _item.intro!.isNotEmpty) ...[
            const SizedBox(height: 16),
            Text(_item.intro!, style: const TextStyle(height: 1.6)),
          ],
          const SizedBox(height: 20),
          Row(
            children: [
              Expanded(
                child: FilledButton.tonal(
                  onPressed: _busy
                      ? null
                      : () async {
                          final id = await _ensureShelf();
                          if (id != null && mounted) {
                            showMoliSnackBar(context, '已加入书架');
                          }
                        },
                  child: Text(_onShelf ? '已在书架' : '加入书架'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FilledButton(
                  onPressed: _busy ? null : () => _openReader(),
                  child: const Text('开始阅读'),
                ),
              ),
            ],
          ),
          if (buttons.isNotEmpty) ...[
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              children: [
                for (final b in buttons)
                  OutlinedButton(
                    onPressed: () => _tapButton(b),
                    child: Text(b.label),
                  ),
              ],
            ),
          ],
          for (final section in _item.sections) ...[
            const SizedBox(height: 24),
            Text(
              section.title,
              style: MoliType.serif(fontSize: 16, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 8),
            for (final item in section.items)
              ExtensionItemTile(
                item: item,
                onTap: () => Navigator.of(context).push(
                  MoliPageRoute<void>(
                    builder: (_) =>
                        ExtensionDetailPage(extension: ext, item: item),
                  ),
                ),
              ),
          ],
          const SizedBox(height: 24),
          Row(
            children: [
              Text(
                '目录${_chapters.isEmpty ? '' : ' · 共 ${_chapters.length} 章'}',
                style: MoliType.serif(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const Spacer(),
              IconButton(
                icon: const Icon(Icons.refresh_rounded),
                tooltip: '刷新目录',
                onPressed: _loadingChapters ? null : _loadChapters,
              ),
            ],
          ),
          if (_loadingChapters)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 24),
              child: Center(child: CircularProgressIndicator()),
            )
          else if (_chaptersError != null)
            _ErrorState(message: _chaptersError!, onRetry: _loadChapters)
          else if (_chapters.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 24),
              child: Center(child: Text('暂无目录')),
            )
          else
            // 虚拟化渲染：大目录只构建可见行（懒加载呈现）
            ListView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: _chapters.length,
              itemBuilder: (context, i) {
                final chapter = _chapters[i];
                if (chapter.isVolume) {
                  return ListTile(
                    title: Text(
                      chapter.title,
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                  );
                }
                return ListTile(
                  dense: true,
                  title: Text(
                    chapter.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: chapter.isVip
                      ? const Chip(
                          label: Text('VIP'),
                          visualDensity: VisualDensity.compact,
                        )
                      : null,
                  onTap: () => _openReader(chapterIndex: i),
                );
              },
            ),
        ],
      ),
    );
  }
}

// 供调试/测试序列化检查
String debugEncodeItem(ExtensionItem item) => jsonEncode(item.toJson());
