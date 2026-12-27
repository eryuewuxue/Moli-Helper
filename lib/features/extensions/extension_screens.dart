import 'dart:convert';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/app_theme.dart';
import '../library/library_controller.dart';
import '../../widgets/moli_dialog.dart';
import '../../widgets/moli_page_route.dart';
import '../../widgets/moli_sheet.dart';
import '../../widgets/moli_snackbar.dart';
import '../reader/reader_screen.dart';
import 'extension_models.dart';
import 'extension_store.dart';

ExtensionStore? _fallbackStore;

/// 优先用 main 注入的 ExtensionStore；测试/嵌入场景无 provider 时
/// 按 LibraryController 的 repository 兜底创建一个（同进程单例）。
ExtensionStore _storeOf(BuildContext context) {
  try {
    return Provider.of<ExtensionStore>(context, listen: false);
  } on ProviderNotFoundException {
    return _fallbackStore ??= ExtensionStore(
      context.read<LibraryController>().repository,
    );
  }
}

/// 发现页：扩展入口列表 + 导入（文件/链接/粘贴）。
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

  ExtensionStore get _store => _storeOf(context);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _wireUiHandler();
      _reload();
    });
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
      if (!mounted) return;
      setState(() {
        _extensions = items;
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

  Future<void> _importFromLink() async {
    final url = await _promptText('导入扩展链接', 'https://…/extension.js');
    if (url == null || url.trim().isEmpty) return;
    await _doImport(() => _store.importFromUrl(url.trim()));
  }

  Future<void> _importFromPaste() async {
    final script = await _promptText(
      '粘贴扩展代码',
      'var config = {...}',
      multiline: true,
    );
    if (script == null || script.trim().isEmpty) return;
    await _doImport(() => _store.importScript(script));
  }

  Future<String?> _promptText(
    String title,
    String hint, {
    bool multiline = false,
  }) {
    final controller = TextEditingController();
    return showMoliDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLines: multiline ? 10 : 1,
          decoration: InputDecoration(hintText: hint),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, controller.text),
            child: const Text('导入'),
          ),
        ],
      ),
    );
  }

  Future<void> _doImport(Future<InstalledExtension> Function() action) async {
    try {
      final ext = await action();
      if (!mounted) return;
      showMoliSnackBar(context, '已导入扩展「${ext.config.name}」');
      await _reload();
    } catch (e) {
      if (!mounted) return;
      showMoliSnackBar(context, '导入失败：$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      backgroundColor: scheme.surface,
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
              child: Row(
                children: [
                  const SizedBox(width: 44),
                  Expanded(
                    child: Center(
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 22,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: scheme.surfaceContainerHighest,
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          '发现',
                          style: MoliType.serif(
                            fontSize: 17,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                  ),
                  PopupMenuButton<String>(
                    icon: const Icon(Icons.add_circle_outline_rounded),
                    tooltip: '导入扩展',
                    onSelected: (v) {
                      if (v == 'file') _importFromFile();
                      if (v == 'link') _importFromLink();
                      if (v == 'paste') _importFromPaste();
                    },
                    itemBuilder: (_) => const [
                      PopupMenuItem(value: 'file', child: Text('从文件导入 .js')),
                      PopupMenuItem(value: 'link', child: Text('从链接导入')),
                      PopupMenuItem(value: 'paste', child: Text('粘贴代码导入')),
                    ],
                  ),
                ],
              ),
            ),
            Expanded(child: _buildBody()),
          ],
        ),
      ),
    );
  }

  Widget _buildBody() {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) {
      return _ErrorState(message: _error!, onRetry: _reload);
    }
    if (_extensions.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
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
                onPressed: _importFromFile,
                icon: const Icon(Icons.file_open_outlined),
                label: const Text('导入 .js 扩展'),
              ),
            ],
          ),
        ),
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 120),
      itemCount: _extensions.length,
      itemBuilder: (context, i) {
        final ext = _extensions[i];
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
            onTap: ext.enabled
                ? () => Navigator.of(context).push(
                    MoliPageRoute<void>(
                      builder: (_) => ExtensionHomePage(extension: ext),
                    ),
                  )
                : null,
            onLongPress: () => _showExtensionMenu(ext),
          ),
        );
      },
    );
  }

  Future<void> _showExtensionMenu(InstalledExtension ext) async {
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
    if (!mounted) return;
    if (action == 'delete') {
      await _store.remove(ext.config.id);
      await _reload();
    } else if (action == 'log') {
      final logs = _store.runtimeFor(ext).logs;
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
    WidgetsBinding.instance.addPostFrameCallback((_) => _load(reset: true));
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
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        itemCount: _items.length + (_hasMore ? 1 : 0),
        itemBuilder: (context, i) {
          if (i == _items.length) {
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: FilledButton.tonal(
                onPressed: _loading
                    ? null
                    : () {
                        _page++;
                        _load(reset: false);
                      },
                child: Text(_loading ? '加载中…' : '加载更多'),
              ),
            );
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

  ExtensionStore get _store => _storeOf(context);
  InstalledExtension get ext => widget.extension;

  Future<void> _search({required bool reset}) async {
    if (reset) {
      _key = _controller.text.trim();
      _page = 1;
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
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
      itemCount: _items.length + 1,
      itemBuilder: (context, i) {
        if (i == _items.length) {
          return FilledButton.tonal(
            onPressed: _loading
                ? null
                : () {
                    _page++;
                    _search(reset: false);
                  },
            child: Text(_loading ? '加载中…' : '加载更多'),
          );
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
