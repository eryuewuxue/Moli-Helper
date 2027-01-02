import 'dart:async' show Timer, unawaited;
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../core/app_theme.dart';
import '../../core/picker_filters.dart';
import '../../core/reader_settings.dart';
import '../../data/browse_history.dart';
import '../../data/library_repository.dart' show Book;
import '../library/book_detail_screen.dart';
import '../library/library_controller.dart';
import '../library/search_history.dart';
import '../library/shelf_tools.dart' show ShelfRoundAction;
import '../../widgets/book_cover.dart';
import '../../widgets/export_text.dart' show saveImageToGallery, saveTextFile;
import '../../widgets/moli_spinner.dart';
import '../../widgets/moli_refresh_indicator.dart';
import '../../widgets/edge_blur_band.dart';
import '../../widgets/floating_button.dart';
import '../../widgets/moli_dialog.dart';
import '../../widgets/moli_group_row.dart';
import '../../widgets/moli_floating_page.dart';
import '../../widgets/moli_loading.dart';
import '../../widgets/moli_page_route.dart';
import '../../widgets/moli_sheet.dart';
import '../../widgets/moli_snackbar.dart';
import '../browser/embedded_web_page.dart';
import '../browser/webview_cookies.dart' show BrowserCookieSink;
import '../reader/change_source.dart';
import '../reader/contents_sheet.dart';
import '../reader/player_settings.dart' show playerSettingsCache;
import '../reader/comic_reader_screen.dart';
import 'extension_aggregate.dart';
import 'extension_buttons.dart';
import 'extension_cover_image.dart';
import 'extension_detail_cards.dart';
import 'extension_ecosystem.dart';
import 'extension_html_area.dart';
import 'extension_export.dart';
import 'extension_login_sheet.dart';
import 'extension_models.dart';
import 'extension_open_url.dart';
import 'extension_panels.dart';
import 'extension_runtime.dart';
import 'extension_store.dart';
import 'extension_terminal_page.dart';
import 'online_media_import.dart';

ExtensionStore? _fallbackStore;

/// 「我的」页与扩展页共用的 + 导入抽屉：导入本地文件 /
/// 导入在线音视频（单入口自动识别）/ 导入 JS 扩展。
/// 返回 true 表示刚导入了 JS 扩展（调用方刷新扩展列表）。
Future<bool> showMoliImportDrawer(
  BuildContext context, {
  required Future<void> Function() onImportBook,
}) async {
  final action = await showMoliSheet<String>(
    context: context,
    builder: (ctx) => MoliMenuSheet(
      title: '导入',
      items: [
        MoliMenuItem(
          icon: Icons.folder_open_outlined,
          label: '导入本地文件',
          onTap: () => Navigator.pop(ctx, 'book'),
        ),
        MoliMenuItem(
          icon: Icons.link_rounded,
          label: '导入在线音视频',
          onTap: () => Navigator.pop(ctx, 'online-media'),
        ),
        MoliMenuItem(
          icon: Icons.extension_outlined,
          label: '导入 JS 扩展',
          onTap: () => Navigator.pop(ctx, 'extension'),
        ),
      ],
    ),
  );
  if (!context.mounted || action == null) return false;
  if (action == 'book') {
    await onImportBook();
    return false;
  }
  if (action == 'online-media') {
    final result = await Navigator.of(context).push<OnlineMediaImportResult>(
      MoliPageRoute<OnlineMediaImportResult>(
        builder: (_) => const OnlineMediaImportPage(),
      ),
    );
    if (result == null || !context.mounted) return false;
    // 落书架后直接进对应播放器（重复链接打开已有条目）。
    final controller = context.read<LibraryController>();
    await controller.reload();
    final book = await controller.repository.getBook(result.bookId);
    if (book == null || !context.mounted) return false;
    await Navigator.of(context).push(
      MoliPageRoute<void>(
        builder: (_) =>
            ReaderContainer(book: book, repository: controller.repository),
      ),
    );
    if (context.mounted) await controller.reload();
    return false;
  }
  final imported = await Navigator.of(context).push<bool>(
    MoliPageRoute<bool>(builder: (_) => const ExtensionImportPage()),
  );
  return imported == true;
}

/// 拆合集（单个就是一条）并逐个沙盒校验 config。
Future<({List<String> scripts, List<ExtensionConfig> configs})>
decodeAndExtractExtensions(String script) async {
  final scripts = decodeExtensionBundle(script) ?? [script];
  return (
    scripts: scripts,
    configs: [
      for (final item in scripts) await ExtensionRuntime.extractConfig(item),
    ],
  );
}

/// 只导入勾选的几条（逆序导入保住合集内原顺序在列表最前），
/// 返回按勾选原顺序排列的已装扩展。
Future<List<InstalledExtension>> importSelectedExtensionScripts(
  ExtensionStore store,
  List<String> scripts,
  List<int> selected,
) async {
  final byIndex = <int, InstalledExtension>{};
  for (final i in selected.reversed) {
    byIndex[i] = (await store.importScriptAll(scripts[i])).first;
  }
  return [for (final i in selected) byIndex[i]!];
}

/// 导入候选与已装扩展的对照结果（batch256）。
enum ExtensionImportStatus {
  /// 未装过（或自动生成 id 与已装不同名撞车、导入时会加后缀另装）。
  newExtension,

  /// 同 id 且脚本逐字相同：无更新，默认不勾选。
  unchanged,

  /// 同 id 且脚本有任何差异：有更新，默认勾选并显示「更新」。
  updated,

  /// 同 id 已锁定且脚本不同：覆盖导入会被拦截，默认不勾选。
  locked,
}

/// 按 id 对照已装扩展、脚本逐字对比（String 相等，空白差异也算
/// 更新；不看版本号）。scripts/installed 缺省时全部按新扩展。
List<ExtensionImportStatus> extensionImportStatuses({
  required List<ExtensionConfig> configs,
  List<String>? scripts,
  List<InstalledExtension>? installed,
}) {
  if (scripts == null || installed == null) {
    return List.filled(configs.length, ExtensionImportStatus.newExtension);
  }
  final byId = {for (final e in installed) e.config.id: e};
  return [
    for (var i = 0; i < configs.length; i++)
      () {
        final old = byId[configs[i].id];
        if (old == null) return ExtensionImportStatus.newExtension;
        // 自动生成 id 与已装的另一扩展撞车（同 id 不同名）时导入
        // 会加后缀另装一个，不是对它的更新（同 importScriptAll）。
        if (configs[i].idGenerated && old.config.name != configs[i].name) {
          return ExtensionImportStatus.newExtension;
        }
        if (i >= scripts.length || old.script == scripts[i]) {
          return ExtensionImportStatus.unchanged;
        }
        return old.locked
            ? ExtensionImportStatus.locked
            : ExtensionImportStatus.updated;
      }(),
  ];
}

/// 导入确认勾选框（batch228）：单个与合集一致；新扩展与有更新
/// 的默认勾选，同 id 无更新（脚本逐字相同）与已锁定默认不勾选
/// （batch256），手动仍可改勾；「全选」勾点击变全不选、再点击
/// 全选。返回勾选下标（原顺序），取消返回 null。
Future<List<int>?> showExtensionImportSelectDialog(
  BuildContext context, {
  required List<ExtensionConfig> configs,
  List<String>? scripts,
  List<InstalledExtension>? installed,
}) {
  final statuses = extensionImportStatuses(
    configs: configs,
    scripts: scripts,
    installed: installed,
  );
  final selected = {
    for (var i = 0; i < configs.length; i++)
      if (statuses[i] == ExtensionImportStatus.newExtension ||
          statuses[i] == ExtensionImportStatus.updated)
        i,
  };
  final isBundle = configs.length > 1;
  return showMoliDialog<List<int>>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) {
        final allSelected = selected.length == configs.length;
        return AlertDialog(
          title: Text(
            isBundle ? '导入扩展合集？' : (configs.first.plus ? '导入扩展+？' : '导入扩展？'),
          ),
          content: SizedBox(
            width: double.maxFinite,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  isBundle ? '合集含 ${configs.length} 个扩展，勾选要导入的：' : '勾选要导入的扩展：',
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                CheckboxListTile(
                  key: const ValueKey('extension-import-select-all'),
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  tristate: true,
                  tileColor: Colors.transparent,
                  selectedTileColor: Colors.transparent,
                  title: const Text('全选'),
                  value: allSelected ? true : (selected.isEmpty ? false : null),
                  onChanged: (_) => setState(() {
                    if (allSelected) {
                      selected.clear();
                    } else {
                      selected
                        ..clear()
                        ..addAll([for (var i = 0; i < configs.length; i++) i]);
                    }
                  }),
                ),
                const Divider(height: 1),
                Flexible(
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (var i = 0; i < configs.length; i++)
                          CheckboxListTile(
                            key: ValueKey('extension-import-select-$i'),
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            controlAffinity: ListTileControlAffinity.leading,
                            tileColor: Colors.transparent,
                            selectedTileColor: Colors.transparent,
                            title: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    '${configs[i].icon ?? '🧩'} ${configs[i].name}',
                                  ),
                                ),
                                if (statuses[i] !=
                                    ExtensionImportStatus.newExtension)
                                  Text(
                                    switch (statuses[i]) {
                                      ExtensionImportStatus.updated => '更新',
                                      ExtensionImportStatus.unchanged => '无更新',
                                      ExtensionImportStatus.locked => '已锁定',
                                      ExtensionImportStatus.newExtension => '',
                                    },
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w700,
                                      color:
                                          statuses[i] ==
                                              ExtensionImportStatus.updated
                                          ? Theme.of(ctx).colorScheme.primary
                                          : Theme.of(ctx)
                                                .colorScheme
                                                .onSurfaceVariant,
                                    ),
                                  ),
                              ],
                            ),
                            value: selected.contains(i),
                            onChanged: (v) => setState(() {
                              if (v == true) {
                                selected.add(i);
                              } else {
                                selected.remove(i);
                              }
                            }),
                          ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
            FilledButton(
              key: const ValueKey('extension-import-select-confirm'),
              onPressed: selected.isEmpty
                  ? null
                  : () {
                      FocusManager.instance.primaryFocus?.unfocus();
                      Navigator.pop(ctx, selected.toList()..sort());
                    },
              child: const Text('确认导入'),
            ),
          ],
        );
      },
    ),
  );
}

/// 第三方打开 .js/.mjs/.javascript 的导入确认：先沙盒校验 config（导入阶段
/// 禁网络），单个与合集都出勾选框（同 id 无更新默认不勾、有更新勾选
/// 并标「更新」），用户确认才安装勾选的；
/// 取消或校验失败都不导入。合集文件（batch227）先拆开逐个校验，
/// 此前整包当单个扩展校验必然缺顶层 var config。
/// 返回 true 表示已导入。
Future<bool> showIncomingExtensionConfirm(
  BuildContext context, {
  required String fileName,
  required String script,
}) async {
  final store = extensionStoreOf(context);
  final ({List<String> scripts, List<ExtensionConfig> configs}) decoded;
  try {
    decoded = await decodeAndExtractExtensions(script);
  } catch (e) {
    if (context.mounted) {
      showMoliSnackBar(context, '扩展文件「$fileName」校验失败：$e');
    }
    return false;
  }
  if (!context.mounted) return false;
  final installed = await store.list();
  if (!context.mounted) return false;
  final selected = await showExtensionImportSelectDialog(
    context,
    configs: decoded.configs,
    scripts: decoded.scripts,
    installed: installed,
  );
  if (selected == null || selected.isEmpty || !context.mounted) return false;
  try {
    final installed = await importSelectedExtensionScripts(
      store,
      decoded.scripts,
      selected,
    );
    if (context.mounted) {
      showMoliSnackBar(
        context,
        decoded.configs.length > 1
            ? '已导入成功 ${installed.length}/${selected.length} 个扩展'
            : '已导入${installed.first.config.plus ? '扩展+' : '扩展'}'
                  '「${installed.first.config.name}」',
      );
    }
    return true;
  } catch (e) {
    if (context.mounted) showMoliSnackBar(context, '导入失败：$e');
    return false;
  }
}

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

/// 扩展页（底栏「扩展」）：我的扩展。搜索与 + 与「我的」页同一个
/// 搜索页面、同一个导入抽屉（由外壳注入回调）；标题行右上角
/// 「扩展工具」（位置、高度、图标与「我的工具」一致）打开抽屉：
/// 扩展管理（新页面，多选功能同旧多选并加移动分组）/ 扩展分组
/// （同「我的分组」：固定分类与自建分组同一行，拖动+开关）；
/// 卡片拖动手柄换位置并持久化，终端图标进调试+源码编辑页。
/// 顶部与「我的/统计/设置」对齐（insets.top+74、serif 31/36 标题），
/// 上下模糊带高度与「我的」页一致（top+150 / bottom+110）。
class ExtensionDiscoverPage extends StatefulWidget {
  const ExtensionDiscoverPage({
    super.key,
    this.active = true,
    this.blurEnabled = true,
    this.onSearch,
    this.onPlus,
    this.plusOnly = false,
  });
  final bool active;

  /// 扩展+板块（batch184）：设计与扩展页一样，只显增强扩展
  /// （config.plus 声明）；普通扩展页不显它们。
  final bool plusOnly;

  /// Shell blur gate (batch142), same contract as stats/settings:
  /// false while another root shows, the root fade runs, or a
  /// pushed page transitions over the shell.
  final bool blurEnabled;

  /// 与「我的」页同一个搜索页面（外壳注入）。
  final Future<void> Function()? onSearch;

  /// 与「我的」页同一个 + 导入抽屉（外壳注入）。
  final Future<void> Function()? onPlus;

  @override
  State<ExtensionDiscoverPage> createState() => _ExtensionDiscoverPageState();
}

class _ExtensionDiscoverPageState extends State<ExtensionDiscoverPage> {
  List<InstalledExtension> _extensions = const [];
  bool _loading = true;
  String? _error;

  /// Unified group row (batch135), same as 我的宝藏： fixed
  /// categories （全部/小说/漫画/音频/视频/聚合，默认顺序同我的宝藏） and
  /// user groups in ONE row, custom appended behind. One
  /// selection: `fixed:<type>` or `custom:<groupId>`.
  String _selectedGroupKey = 'fixed:all';
  List<ExtensionGroup> _customGroups = const [];
  Map<String, String> _extensionGroupIds = const {};
  List<String> _groupRowOrder = ExtensionStore.fixedGroupKeys;
  Set<String> _groupRowHidden = const {};
  static const _fixedGroups = [
    ('all', '全部', Icons.apps_rounded),
    ('book', '小说', Icons.menu_book_rounded),
    ('comic', '漫画', Icons.photo_library_rounded),
    ('audio', '音频', Icons.headphones_rounded),
    ('video', '视频', Icons.play_circle_rounded),
    ('aggregate', '聚合', Icons.hub_outlined),
  ];

  bool _inFixedGroup(InstalledExtension ext, String group) {
    final config = ext.config;
    return switch (group) {
      'all' => true,
      'aggregate' => config.isAggregate,
      // 聚合扩展只进聚合组，不按声明类型重复进小说/漫画/音频/视频。
      _ => !config.isAggregate && config.type == group,
    };
  }

  bool _inBoard(InstalledExtension ext) =>
      ExtensionStore.isPlus(ext) == widget.plusOnly;

  List<InstalledExtension> get _boardExtensions => [
    for (final e in _extensions)
      if (_inBoard(e)) e,
  ];

  bool _isVisible(InstalledExtension ext) {
    if (!_inBoard(ext)) return false;
    final key = _selectedGroupKey;
    if (key.startsWith('custom:')) {
      return _extensionGroupIds[ext.config.id] == key.substring(7);
    }
    return _inFixedGroup(ext, key.substring(6));
  }

  List<MoliGroupEntry> get _groupEntries => [
    for (final key in _groupRowOrder)
      if (key.startsWith('custom:'))
        MoliGroupEntry(
          key: key,
          label:
              _customGroups
                  .where((g) => g.id == key.substring(7))
                  .firstOrNull
                  ?.name ??
              key.substring(7),
          count: _customGroupCount(key.substring(7)),
          icon: Icons.folder_outlined,
          fixed: false,
          visible: !_groupRowHidden.contains(key),
        )
      else
        () {
          final (group, label, icon) = _fixedGroups.firstWhere(
            (e) => 'fixed:${e.$1}' == key,
          );
          return MoliGroupEntry(
            key: key,
            label: label,
            count: _boardExtensions
                .where((e) => _inFixedGroup(e, group))
                .length,
            icon: icon,
            fixed: true,
            visible: !_groupRowHidden.contains(key),
          );
        }(),
  ];

  List<MoliGroupEntry> get _visibleGroupEntries {
    final visible = [
      for (final e in _groupEntries)
        if (e.visible) e,
    ];
    return visible.isEmpty ? _groupEntries : visible;
  }

  List<InstalledExtension> get _visibleExtensions => [
    for (final e in _extensions)
      if (_isVisible(e)) e,
  ];

  int _customGroupCount(String groupId) => _boardExtensions
      .where((e) => _extensionGroupIds[e.config.id] == groupId)
      .length;
  final _scrollController = ScrollController();
  final _scrolling = ValueNotifier<bool>(false);

  ExtensionStore get _store => _storeOf(context);

  /// 已订阅列表变更广播的 store（dispose 时退订）。
  ExtensionStore? _listenedStore;
  bool _reloading = false;
  bool _reloadQueued = false;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _wireUiHandler();
      // 导入成功当刻刷新：本页常驻底栏不重建，从「我的」页 +
      // 或第三方打开导入时没人通知就会延迟出现，靠广播补上。
      _listenedStore = _store;
      _listenedStore!.listRevision.addListener(_onListRevision);
      // batch142: inactive root does not preload at cold start;
      // becoming active reloads (didUpdateWidget).
      if (widget.active) _reload();
    });
  }

  @override
  void didUpdateWidget(ExtensionDiscoverPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 切回扩展页兜底刷新（备份恢复等绕过 store 直接写列表的路径）。
    if (!oldWidget.active && widget.active) _reload();
  }

  void _onListRevision() {
    // batch142: imports while inactive reload on becoming
    // active instead of rebuilding a hidden root page.
    if (mounted && widget.active) _reload();
  }

  @override
  void dispose() {
    _listenedStore?.listRevision.removeListener(_onListRevision);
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
        case 'ui.openUrl':
          // 内置浏览器打开网页（用户后台等）；地址无效明确抛错回 JS。
          final opened = await openExtensionUrl(
            context,
            ExtensionOpenUrlRequest(
              url: '${payload['url'] ?? ''}',
              cookies: '${payload['cookies'] ?? ''}'.trim().isEmpty
                  ? null
                  : '${payload['cookies']}',
            ),
            cookieSink: payload['__cookieSink'] as BrowserCookieSink?,
          );
          if (!opened) {
            throw ExtensionException('网址无效：${payload['url'] ?? ''}');
          }
          return true;
        case 'ui.copyText':
          await Clipboard.setData(
            ClipboardData(text: '${payload['text'] ?? ''}'),
          );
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
            builder: (ctx) => MoliMenuSheet(
              title: '${payload['title'] ?? '请选择'}',
              items: [
                for (final o in options)
                  MoliMenuItem(
                    label: '${o['title'] ?? o['id']}',
                    onTap: () => Navigator.pop(ctx, o['id']),
                  ),
              ],
            ),
          );
        default:
          throw ExtensionException('不支持的界面指令 $action');
      }
    };
  }

  static String _listSignature(
    List<InstalledExtension> items,
    List<ExtensionGroup> groups,
    Map<String, String> members,
    (List<String>, Set<String>) row,
  ) => [
    for (final e in items)
      // 脚本指纹入签名（batch164）：同名同版本重导新脚本时
      // 页面必须换上新对象（分类/筛选随脚本变），否则顶着
      // 旧分类打开失败、退出重进才正常。
      '${e.config.id}|${e.config.name}|${e.config.version}|'
          '${e.config.icon}|${e.enabled}|'
          '${ExtensionStore.scriptFingerprint(e.script)}',
    for (final g in groups) 'g:${g.id}|${g.name}',
    for (final entry in members.entries) 'm:${entry.key}|${entry.value}',
    'row:${row.$1.join(',')}|${(row.$2.toList()..sort()).join(',')}',
  ].join(';');

  Future<void> _reload() async {
    // 广播与返回刷新可能同刻触发：合并成一轮，期间再来排队一轮。
    if (_reloading) {
      _reloadQueued = true;
      return;
    }
    _reloading = true;
    try {
      do {
        _reloadQueued = false;
        try {
          final items = await _store.list();
          final groups = await _store.groups(plus: widget.plusOnly);
          final members = await _store.extensionGroupIds(plus: widget.plusOnly);
          final row = await _store.groupRow(plus: widget.plusOnly);
          if (!mounted) return;
          // 内容没变不重建（排序落库广播等），防列表闪动。
          if (!_loading &&
              _error == null &&
              _listSignature(items, groups, members, row) ==
                  _listSignature(
                    _extensions,
                    _customGroups,
                    _extensionGroupIds,
                    (_groupRowOrder, _groupRowHidden),
                  )) {
            continue;
          }
          setState(() {
            _extensions = items;
            _customGroups = groups;
            _extensionGroupIds = members;
            _groupRowOrder = row.$1;
            _groupRowHidden = row.$2;
            // Selection stays on a visible entry.
            final visible = _visibleGroupEntries;
            if (!visible.any((e) => e.key == _selectedGroupKey)) {
              _selectedGroupKey = visible.first.key;
            }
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
      } while (_reloadQueued && mounted);
    } finally {
      _reloading = false;
    }
  }

  Future<void> _openImport() async {
    final imported = await Navigator.of(context).push<bool>(
      MoliPageRoute<bool>(builder: (_) => const ExtensionImportPage()),
    );
    if (imported == true) await _reload();
  }

  /// 右上角「扩展工具」抽屉（同「我的工具」位置高度）：扩展页
  /// 只留扩展管理/扩展分组，扩展+页只留扩展+管理/扩展+分组
  /// （batch211，两套入口与分组数据完全分开）。
  Future<void> _openExtensionTools() async {
    final plus = widget.plusOnly;
    final tool = await showMoliSheet<String>(
      context: context,
      builder: (sheetContext) => MoliMenuSheet(
        title: plus ? '扩展+工具' : '扩展工具',
        items: [
          MoliMenuItem(
            icon: Icons.bookmarks_outlined,
            label: plus ? '扩展+管理' : '扩展管理',
            onTap: () => Navigator.pop(sheetContext, 'manage'),
          ),
          MoliMenuItem(
            icon: Icons.folder_outlined,
            label: plus ? '扩展+分组' : '扩展分组',
            onTap: () => Navigator.pop(sheetContext, 'groups'),
          ),
        ],
      ),
    );
    if (tool == null || !mounted) return;
    if (tool == 'manage') {
      await Navigator.of(context).push(
        MoliPageRoute<void>(
          builder: (_) => ExtensionManagePage(store: _store, plusOnly: plus),
        ),
      );
    } else {
      await Navigator.of(context).push(
        MoliPageRoute<void>(
          builder: (_) => ExtensionGroupsPage(
            store: _store,
            plusOnly: plus,
            selectedGroupKey: _selectedGroupKey,
            onSelect: (key) {
              if (mounted) setState(() => _selectedGroupKey = key);
            },
          ),
        ),
      );
    }
    if (mounted) await _reload();
  }

  Future<void> _onReorder(int oldIndex, int newIndex) async {
    // onReorderItem 的 newIndex 已按移除旧项调整过，索引是当前
    // 可见列表（当前分组）的。原地放下不重排。
    if (oldIndex == newIndex) return;
    final visible = _visibleExtensions;
    final nextVisibleIds = [for (final e in visible) e.config.id];
    final moved = nextVisibleIds.removeAt(oldIndex);
    nextVisibleIds.insert(newIndex, moved);
    // 可见项新顺序写回它们在全列表占的位置，其它位置不动。
    final byId = {for (final e in _extensions) e.config.id: e};
    final next = List.of(_extensions);
    var slot = 0;
    for (var i = 0; i < next.length; i++) {
      if (_isVisible(next[i])) {
        next[i] = byId[nextVisibleIds[slot++]]!;
      }
    }
    setState(() => _extensions = next);
    await _store.reorder([for (final e in next) e.config.id]);
  }

  Future<void> _openTerminal(InstalledExtension ext) async {
    await Navigator.of(context).push(
      MoliPageRoute<void>(
        builder: (_) => ExtensionTerminalPage(extension: ext, store: _store),
      ),
    );
    if (mounted) await _reload();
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
                              Semantics(
                                header: true,
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      widget.plusOnly ? '扩展+' : '我的扩展',
                                      style: MoliType.serif(
                                        fontSize: width < 560 ? 31 : 36,
                                        fontWeight: FontWeight.w700,
                                        height: 1.2,
                                        letterSpacing: 1.2,
                                        color: scheme.onSurface,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const Spacer(),
                              // 扩展列表不放搜索框（batch183）：输入框
                              // 搜索只在单个扩展发现页支持。
                              ShelfRoundAction(
                                key: const ValueKey('extension-tools'),
                                tooltip: '扩展工具',
                                icon: Icons.widgets_rounded,
                                onTap: _openExtensionTools,
                              ),
                            ],
                          ),
                        ),
                      ),
                      if (!_loading &&
                          _error == null &&
                          _boardExtensions.isNotEmpty)
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: const EdgeInsets.only(bottom: 14),
                            child: MoliGroupRow(
                              key: const ValueKey('extension-group-row'),
                              entries: _visibleGroupEntries,
                              selectedKey: _selectedGroupKey,
                              onSelect: (key) =>
                                  setState(() => _selectedGroupKey = key),
                              pillKeyOf: (entry) => entry.fixed
                                  ? ValueKey(
                                      'extension-group-${entry.key.substring(6)}',
                                    )
                                  : ValueKey(
                                      'extension-custom-group-${entry.key.substring(7)}',
                                    ),
                            ),
                          ),
                        ),
                      _buildBodySliver(),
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
                blurEnabled: !scrolling && widget.active && widget.blurEnabled,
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
                blurEnabled: !scrolling && widget.active && widget.blurEnabled,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBodySliver() {
    if (_loading) {
      // 固定高度加载圈槽：位置/高度不随状态跳（batch211）。
      return const SliverToBoxAdapter(child: MoliSpinnerSlot(height: 640));
    }
    if (_error != null) {
      return SliverToBoxAdapter(
        child: _ErrorState(message: _error!, onRetry: _reload),
      );
    }
    if (_boardExtensions.isEmpty) {
      return SliverToBoxAdapter(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.only(top: 64),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.extension_outlined, size: 56),
                const SizedBox(height: 16),
                Text(
                  widget.plusOnly ? '还没有扩展+' : '还没有扩展',
                  style: MoliType.serif(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  widget.plusOnly
                      ? '增强版扩展会出现在这里，长按普通扩展可移入。'
                      : '导入一个纯 JS 扩展文件，书籍内容会出现在这里。',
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
        ),
      );
    }
    final visible = _visibleExtensions;
    if (visible.isEmpty) {
      final entryLabel = _groupEntries
          .where((e) => e.key == _selectedGroupKey)
          .map((e) => e.label)
          .firstOrNull;
      final label = '${entryLabel ?? ''}分组还没有扩展';
      return SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.only(top: 64),
          child: Center(child: Text(label)),
        ),
      );
    }
    // 拖动手柄换位置，顺序持久化到扩展列表
    // （可见项拖动只换可见项占的位置）。
    return SliverReorderableList(
      itemCount: visible.length,
      onReorderItem: _onReorder,
      proxyDecorator: (child, index, animation) => Material(
        elevation: 6,
        color: Colors.transparent,
        shadowColor: Theme.of(context).colorScheme.shadow
            .withValues(alpha: 0.25),
        child: child,
      ),
      itemBuilder: (context, i) => _extensionListCard(visible[i], i),
    );
  }

  void _openExtension(InstalledExtension ext) {
    if (!ext.enabled) return;
    // 扩展+自己设计了页面（plusPage/getPlusPage）进自有网页；
    // 没设计的保留软件默认发现页（用户定版留默认）。
    final plusPage = widget.plusOnly && ExtensionStore.hasPlusPage(ext);
    Navigator.of(context).push(
      MoliPageRoute<void>(
        builder: (_) => plusPage
            ? ExtensionPlusPage(store: _store, extension: ext)
            : ExtensionHomePage(extension: ext),
      ),
    );
  }

  Widget _extensionListCard(InstalledExtension ext, int index) {
    final scheme = Theme.of(context).colorScheme;
    final config = ext.config;
    final card = Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: ListTile(
        leading: CircleAvatar(
          backgroundColor: scheme.surfaceContainerHighest,
          child: Text(
            (config.icon != null &&
                    config.icon!.isNotEmpty &&
                    config.icon!.length <= 2)
                ? config.icon!
                : config.name.characters.first,
          ),
        ),
        // 列表只显示图标与名字；类型/版本/描述等信息不在此展示，
        // 启停状态由右侧开关呈现。名字只占一行，长名字横向滑动
        // 查看，不换行、不省略号截断。
        title: SingleChildScrollView(
          key: ValueKey('extension-name-scroll-${config.id}'),
          scrollDirection: Axis.horizontal,
          child: Text(config.name, maxLines: 1, softWrap: false),
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              key: ValueKey('extension-terminal-${config.id}'),
              tooltip: '终端：调试与编辑源码',
              icon: const Icon(Icons.terminal_rounded),
              onPressed: () => _openTerminal(ext),
            ),
            Switch(
              value: ext.enabled,
              onChanged: (v) async {
                await _store.setEnabled(config.id, v);
                await _reload();
              },
            ),
            ReorderableDragStartListener(
              index: index,
              child: Padding(
                key: ValueKey('extension-drag-${config.id}'),
                padding: const EdgeInsets.symmetric(
                  horizontal: 6,
                  vertical: 10,
                ),
                child: Icon(
                  Icons.drag_handle_rounded,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
        onTap: ext.enabled ? () => _openExtension(ext) : null,
        onLongPress: () => showExtensionMenu(context, _store, ext, _reload),
      ),
    );
    // key 必须在 SliverReorderableList 直接子级上。
    return KeyedSubtree(
      key: ValueKey('extension-card-${config.id}'),
      child: card,
    );
  }
}

/// moli://item?data=<urlencoded JSON> -> 条目；不是则 null。
ExtensionItem? plusBridgeItem(Uri uri) {
  if (uri.scheme != 'moli' || uri.host != 'item') return null;
  final data = uri.queryParameters['data'];
  if (data == null || data.isEmpty) return null;
  try {
    return ExtensionItem.tryFromJson(jsonDecode(data));
  } catch (_) {
    return null;
  }
}

/// moli://action?action=<页签|search|next>&keyword=<词>。
({String action, String keyword})? plusBridgeAction(Uri uri) {
  if (uri.scheme != 'moli' || uri.host != 'action') return null;
  final action = uri.queryParameters['action'] ?? '';
  if (action.isEmpty) return null;
  return (action: action, keyword: uri.queryParameters['keyword'] ?? '');
}

/// MoliPlusBridge 局部请求候选状态（batch231）：先算不提交，
/// 扩展返回成功且片段插入成功才落 _page/_values，失败
/// 页码不提前涨、筛选不提前变。next 页码+1；其余默认
/// 回第 1 页（请求带 page 时用请求的）；values 合并，
/// keyword/tab 与旧 moli://action 语义一致。纯函数。
({int page, Map<String, dynamic> values}) plusPartialCandidate({
  required String action,
  required String keyword,
  required Map<String, dynamic>? requestValues,
  required int? requestPage,
  required int currentPage,
  required Map<String, dynamic> currentValues,
}) {
  final values = {...currentValues, ...?requestValues};
  if (keyword.isNotEmpty || action == 'search') {
    values['keyword'] = keyword;
  }
  if (action != 'next' && action != 'search' && values['tab'] == null) {
    values['tab'] = action;
  }
  final page = action == 'next'
      ? currentPage + 1
      : (requestPage != null && requestPage > 0 ? requestPage : 1);
  return (page: page, values: values);
}

/// MoliPlusBridge 局部片段（batch231）：getPlusPage 对
/// partial 请求返回 {appendHtml|replaceHtml, target}。
/// target 缺省 #list；片段封顶 2MB。纯函数。
({String? appendHtml, String? replaceHtml, String target})? plusPartialFragment(
  dynamic result,
) {
  if (result is! Map) return null;
  final append = result['appendHtml'];
  final replace = result['replaceHtml'];
  final fragment = append is String ? append : replace;
  if (fragment is! String || fragment.length > 2 * 1024 * 1024) return null;
  final target = '${result['target'] ?? '#list'}'.trim();
  if (target.isEmpty || target.length > 200) return null;
  return (
    appendHtml: append is String ? append : null,
    replaceHtml: append is String ? null : replace as String,
    target: target,
  );
}

/// moli://save?url=<原图地址> -> 存相册（batch208）：软件走
/// 扩展取图通道取原图、按 config.imageDecrypt 解密后存相册，
/// 不导航、不关大图层，成功/失败弹提示。
String? plusBridgeSave(Uri uri) {
  if (uri.scheme != 'moli' || uri.host != 'save') return null;
  final url = uri.queryParameters['url']?.trim() ?? '';
  if (!url.startsWith('http://') && !url.startsWith('https://')) return null;
  return url;
}

/// moli://shelf?data=<JSON> -> 加入宝藏（batch220）；
/// moli://shelf?action=remove&data=<JSON> -> 移除宝藏
/// （batch223，扩展+自己的详情页也能移除）：提示
/// 已加入/已在宝藏/已移除/不在宝藏，不导航。
({ExtensionItem item, bool remove})? plusBridgeShelf(Uri uri) {
  if (uri.scheme != 'moli' || uri.host != 'shelf') return null;
  final data = uri.queryParameters['data'];
  if (data == null || data.isEmpty) return null;
  try {
    final item = ExtensionItem.tryFromJson(jsonDecode(data));
    if (item == null) return null;
    return (item: item, remove: uri.queryParameters['action'] == 'remove');
  } catch (_) {
    return null;
  }
}

/// MoliPlusBridge 宝藏请求（batch232）：查询/加入/移除/
/// 切换并回状态，详情页按钮据此同步、不重载页面。
/// 正规写法 request({action:"shelf",op:"query|add|remove|
/// toggle",item:Item})，item 缺省用详情网页当前条目，
/// query/remove 可只给 itemId。兼容旧 postMessage 写法
/// {fn:"isOnShelf|addToShelf|removeFromShelf|toggleShelf",
/// args:[Item|itemId|op,Item],reqId}（软件此前从无此通道，
/// 红果/one 详情页按此写法查询一直无回音）。纯函数，
/// 非宝藏请求返回 null。
({String op, ExtensionItem? item, String? itemId})? plusShelfBridgeRequest(
  Map<String, dynamic> request, {
  ExtensionItem? detailItem,
}) {
  const aliasOps = {
    'isonshelf': 'query',
    'shelfquery': 'query',
    'queryshelf': 'query',
    'getshelfstate': 'query',
    'checkshelf': 'query',
    'shelfstatus': 'query',
    'addtoshelf': 'add',
    'shelfadd': 'add',
    'removefromshelf': 'remove',
    'shelfremove': 'remove',
    'toggleshelf': 'toggle',
    'shelftoggle': 'toggle',
  };
  String normOp(String raw) => switch (raw.trim().toLowerCase()) {
    'query' || 'check' || 'status' || 'get' || 'isonshelf' => 'query',
    'add' || 'insert' => 'add',
    'remove' || 'delete' => 'remove',
    'toggle' => 'toggle',
    _ => '',
  };
  final action = '${request['action'] ?? ''}'.trim();
  final fn = '${request['fn'] ?? ''}'.trim();
  final key = (fn.isNotEmpty ? fn : action).toLowerCase();
  var op = aliasOps[key] ?? normOp('${request['op'] ?? ''}');
  final isShelf =
      op.isNotEmpty || key == 'shelf' || key == 'treasure' || action == 'shelf';
  if (!isShelf) return null;

  ExtensionItem? item;
  String? itemId = '${request['itemId'] ?? ''}'.trim();
  if (itemId.isEmpty) itemId = null;

  void take(dynamic v) {
    if (v == null) return;
    if (v is String) {
      final s = v.trim();
      if (s.isEmpty) return;
      final asOp = normOp(s);
      if (asOp.isNotEmpty && op.isEmpty) {
        op = asOp;
        return;
      }
      if (s.startsWith('{')) {
        try {
          take(jsonDecode(s));
          return;
        } catch (_) {}
      }
      itemId ??= s;
      return;
    }
    if (v is num) {
      itemId ??= '$v';
      return;
    }
    if (v is Map) {
      final map = v.cast<String, dynamic>();
      if (map['op'] != null && op.isEmpty) op = normOp('${map['op']}');
      if (map['item'] != null || map['data'] != null) {
        take(map['item'] ?? map['data']);
      }
      if (map['itemId'] != null) itemId ??= '${map['itemId']}';
      item ??= ExtensionItem.tryFromJson(map);
    }
  }

  take(request['item'] ?? request['data']);
  final args = request['args'];
  if (args is List) {
    for (final arg in args) {
      take(arg);
    }
  }
  item ??= detailItem;
  itemId ??= item?.id;
  if (op.isEmpty) op = 'query';
  return (op: op, item: item, itemId: itemId);
}

/// moli://open?data=<JSON>&chapter=<下标> -> 直达最终容器
/// （扩展+详情网页的开始阅读/播放/选集，跳过软件详情页）。
({ExtensionItem item, int? chapter})? plusBridgeOpen(Uri uri) {
  if (uri.scheme != 'moli' || uri.host != 'open') return null;
  final data = uri.queryParameters['data'];
  if (data == null || data.isEmpty) return null;
  try {
    final item = ExtensionItem.tryFromJson(jsonDecode(data));
    if (item == null) return null;
    return (
      item: item,
      chapter: int.tryParse(uri.queryParameters['chapter'] ?? ''),
    );
  } catch (_) {
    return null;
  }
}

/// batch207：data URI 编码放后台 isolate 批量做。旧实现每张
/// 图在主线程 base64Encode（单张至 1.5MB）+ setState 整页
/// 重建，60 张图滚动中陆续就绪逐张卡帧。
Map<String, String> encodePlusPageImages(Map<String, Uint8List> batch) => {
  for (final e in batch.entries)
    e.key: 'data:${_plusImageMime(e.value)};base64,${base64Encode(e.value)}',
};

/// 大图封面降采样（batch208）：one 影视动图封面原图 3-5MB
/// 无小图，旧 1.5MB 上限直接放弃换图整批空白。现上限放宽
/// 到 8MB：GIF 6MB 内原样保留动态；其余大图解码缩到 720
/// 宽 PNG 再换，仍超限再缩 480。逐张后台处理不整页预解密。
Future<Uint8List?> shrinkPlusPageImageBytes(Uint8List bytes) async {
  const cap = 1536 * 1024;
  if (bytes.isEmpty || bytes.length > 8 * 1024 * 1024) return null;
  final isGif =
      bytes.length > 4 &&
      bytes[0] == 0x47 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46 &&
      bytes[3] == 0x38;
  if (bytes.length <= cap) return bytes;
  if (isGif && bytes.length <= 6 * 1024 * 1024) return bytes;
  for (final width in [720, 480]) {
    try {
      final codec = await ui.instantiateImageCodec(bytes, targetWidth: width);
      final frame = await codec.getNextFrame();
      final data = await frame.image.toByteData(format: ui.ImageByteFormat.png);
      frame.image.dispose();
      codec.dispose();
      final out = data?.buffer.asUint8List();
      if (out != null && out.length <= cap) return out;
      if (out != null && width == 480) return out;
    } catch (_) {
      return null;
    }
  }
  return null;
}

String _plusImageMime(Uint8List b) {
  if (b.length >= 8 &&
      b[0] == 0x89 &&
      b[1] == 0x50 &&
      b[2] == 0x4E &&
      b[3] == 0x47) {
    return 'image/png';
  }
  if (b.length >= 6 && b[0] == 0x47 && b[1] == 0x49 && b[2] == 0x46) {
    return 'image/gif';
  }
  if (b.length >= 12 &&
      b[0] == 0x52 &&
      b[1] == 0x49 &&
      b[2] == 0x46 &&
      b[3] == 0x46) {
    return 'image/webp';
  }
  return 'image/jpeg';
}

/// 扩展+自定义页面（batch184）：扩展声明式 fields / HTML /
/// JS getPlusPage 返回。扩展+只有最终容器是软件的：列表、
/// 详情都是扩展自己的网页（详情 ctx.action='detail' 带 item，
/// 网页显示原内容），详情网页里 moli://open 直达对应容器
/// （小说/漫画/音频/视频），不走软件详情页；没设计页面的
/// 扩展+保留软件默认发现/详情。看过的记浏览记录。
class ExtensionPlusPage extends StatefulWidget {
  const ExtensionPlusPage({
    super.key,
    required this.store,
    required this.extension,
    this.detailItem,
  });
  final ExtensionStore store;
  final InstalledExtension extension;

  /// 非空 = 扩展+详情网页：getPlusPage ctx 带
  /// action='detail' 与 item，扩展返回自己的详情网页。
  final ExtensionItem? detailItem;
  @override
  State<ExtensionPlusPage> createState() => _ExtensionPlusPageState();
}

class _ExtensionPlusPageState extends State<ExtensionPlusPage> {
  dynamic _result;
  String? _error;
  bool _loading = true;
  Map<String, dynamic> _values = {};
  int _page = 1;
  bool _opening = false;

  /// MoliPlusBridge（batch231）：局部请求代次，快速连点
  /// 筛选/搜索时旧响应过期丢弃；next 进行中重复请求
  /// 直接拒绝，防重复追加同一页。
  int _partialSeq = 0;
  bool _partialNextBusy = false;
  final _plusWebKey = GlobalKey<EmbeddedWebPageState>();

  /// 全屏（batch214）：右上角全屏钮进入，顶部那一行
  /// （返回/标题/全屏钮）整行不显示、网页占满；侧滑
  /// 返回先退出全屏，再侧滑才退页（PopScope 拦截）。
  /// batch222：其它设置·扩展+设置「扩展+进入默认全屏」开启时
  /// 进页即全屏，此时返回直接退页、不先退全屏。
  bool _fullscreen = false;
  bool _fullscreenByDefault = false;

  /// batch243：推入详情时 JS 返回/WebView 创建不压转场期——
  /// 结果先存、转场落定统一重建一次才建网页；底栏根页无
  /// 转场，arm 立即放行照常。
  final _entranceGate = EntranceRebuildGate();

  void _rebuild() {
    if (mounted) setState(() {});
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _entranceGate.arm(context, _rebuild);
  }

  /// 网页图懒加载（batch201）：页面先渲染，图片逐张取图+
  /// 解密后换 src。_loadGen 防旧页图片串到新页。
  int _loadGen = 0;
  Map<String, String> _imgReplacements = const {};

  /// batch207：就绪图片先攒批（满 6 张或 120ms）再一次
  /// setState，不逐张整页重建；data URI 跨页缓存（自动加载
  /// 整页重出时旧图直接命中，不重取不重编码），总量封顶
  /// 约 24MB 字符，超限淘汰最旧。
  final _pendingImgBytes = <String, Uint8List>{};

  /// 动态图片已上报集合（batch253）：{data} 后网页渲染/
  /// JS 新建 img 经 MutationObserver 上报，同一 src 只取
  /// 一次（失败不反复重试刷请求）。
  final _dynamicImgSeen = <String>{};
  final _pendingCachedImgs = <String, String>{};
  Timer? _imgFlushTimer;
  final _imgDataUriCache = <String, String>{};
  int _imgCacheChars = 0;
  static const _imgCacheCharCap = 24 * 1024 * 1024;

  Map<String, dynamic> get _detailCtx => widget.detailItem == null
      ? const {}
      : {'action': 'detail', 'item': widget.detailItem!.toJson()};

  @override
  void initState() {
    super.initState();
    _fullscreenByDefault = playerSettingsCache.value.plusDefaultFullscreen;
    _fullscreen = _fullscreenByDefault;
    _load(const {});
  }

  @override
  void dispose() {
    _imgFlushTimer?.cancel();
    super.dispose();
  }

  Future<void> _load(Map<String, dynamic> ctx) async {
    final gen = ++_loadGen;
    // 整页重载让在途局部请求过期（batch231）。
    _partialSeq++;
    _partialNextBusy = false;
    _imgFlushTimer?.cancel();
    _pendingImgBytes.clear();
    _pendingCachedImgs.clear();
    _loading = true;
    _error = null;
    _imgReplacements = const {};
    _entranceGate.request(_rebuild);
    try {
      final result = await widget.store.plusPage(widget.extension, {
        'page': _page,
        'values': _values,
        ..._detailCtx,
        ...ctx,
      });
      if (!mounted || gen != _loadGen) return;
      // 页面先出（不再等全部图片内嵌完才渲染，batch201）；
      // 图片后台逐张取图+解密，就绪一张换一张。
      await _apply(result);
      unawaited(_inlineHtmlImages(result, gen));
    } catch (e) {
      if (!mounted || gen != _loadGen) return;
      _loading = false;
      _error = '$e';
      _entranceGate.request(_rebuild);
    }
  }

  /// 扩展+网页封面/图片（batch194，batch201 改懒加载）：
  /// 网页里 <img> 直连取图不走系统代理/UA，防盗链图床整批
  /// 空白（如一个APP封面），加密图直连还是密文。软件后台
  /// 逐张用原生取图通道（代理+UA+Referer 重试+缓存）取图，
  /// 按 config.imageDecrypt 解密，就绪一张经 JS 换一张 src，
  /// 页面不等图、不整页重载；失败保留原地址不挡页面。
  Future<void> _inlineHtmlImages(dynamic result, int gen) async {
    String? html;
    if (result is String && result.contains('<')) html = result;
    if (result is Map && result['html'] is String) {
      html = result['html'] as String;
    }
    // 局部片段图片同样换图（batch231）。
    if (result is Map && html == null) {
      final fragment = result['appendHtml'] ?? result['replaceHtml'];
      if (fragment is String) html = fragment;
    }
    if (html == null || !html.contains('<img')) return;
    final srcPattern = RegExp(
      r"""<img[^>]+src\s*=\s*["'](https?://[^"']+)["']""",
      caseSensitive: false,
    );
    final urls = <String>{
      for (final m in srcPattern.allMatches(html)) m.group(1)!,
    }.take(60).toList();
    await _fetchPlusImages(urls, gen);
  }

  /// 动态图片（batch253）：网页 JS 自己渲染/新建的 img
  /// 不在返回 html 里，观察上报后走同一取图+解密+换 src。
  void _onDynamicImages(List<String> urls) {
    final fresh = [
      for (final url in urls)
        if (_dynamicImgSeen.add(url)) url,
    ].take(60).toList();
    if (fresh.isEmpty) return;
    unawaited(_fetchPlusImages(fresh, _loadGen));
  }

  Future<void> _fetchPlusImages(List<String> urls, int gen) async {
    if (urls.isEmpty) return;
    // 缓存命中（自动加载重出/回页）直接攒批换图，不重取。
    for (final url in urls) {
      final hit = _imgDataUriCache.remove(url);
      if (hit != null) {
        _imgDataUriCache[url] = hit;
        _queueImgReplacement(gen, url, hit);
      }
    }
    await Future.wait([
      for (final url in urls)
        if (!_imgDataUriCache.containsKey(url))
          () async {
            try {
              final bytes = await ExtensionCoverImage.load(
                url,
                decrypt: widget.extension.config.imageDecrypt,
              ).timeout(const Duration(seconds: 8));
              final shrunk = await shrinkPlusPageImageBytes(bytes);
              if (shrunk == null) return;
              if (!mounted || gen != _loadGen) return;
              _pendingImgBytes[url] = shrunk;
              _scheduleImgFlush(gen);
            } catch (_) {
              // 取图失败保留原 src，网页自己再试。
            }
          }(),
    ]);
  }

  void _queueImgReplacement(int gen, String url, String dataUri) {
    if (!mounted || gen != _loadGen) return;
    if (_imgReplacements[url] == dataUri) return;
    // 同批多张合并一次 setState：借 pending 定时器节奏，
    // 缓存命中也走 120ms 攒批，避免逐张重建。
    _pendingCachedImgs[url] = dataUri;
    _scheduleImgFlush(gen);
  }

  void _scheduleImgFlush(int gen) {
    if (_pendingImgBytes.length + _pendingCachedImgs.length >= 6) {
      _imgFlushTimer?.cancel();
      unawaited(_flushPendingImgs(gen));
      return;
    }
    _imgFlushTimer ??= Timer(
      const Duration(milliseconds: 120),
      () => unawaited(_flushPendingImgs(gen)),
    );
  }

  Future<void> _flushPendingImgs(int gen) async {
    _imgFlushTimer = null;
    if (_pendingImgBytes.isEmpty && _pendingCachedImgs.isEmpty) return;
    final batch = Map<String, Uint8List>.of(_pendingImgBytes);
    final cached = Map<String, String>.of(_pendingCachedImgs);
    _pendingImgBytes.clear();
    _pendingCachedImgs.clear();
    final encoded = batch.isEmpty
        ? const <String, String>{}
        : await compute(encodePlusPageImages, batch);
    if (!mounted || gen != _loadGen) return;
    for (final e in encoded.entries) {
      final old = _imgDataUriCache.remove(e.key);
      if (old != null) _imgCacheChars -= old.length;
      _imgDataUriCache[e.key] = e.value;
      _imgCacheChars += e.value.length;
      while (_imgCacheChars > _imgCacheCharCap && _imgDataUriCache.length > 1) {
        final first = _imgDataUriCache.keys.first;
        _imgCacheChars -= _imgDataUriCache.remove(first)!.length;
      }
    }
    _imgReplacements = {..._imgReplacements, ...cached, ...encoded};
    _entranceGate.request(_rebuild);
  }

  Future<void> _apply(dynamic result) async {
    if (result is Map) {
      final map = result.cast<String, dynamic>();
      if (map['toast'] != null) {
        showMoliSnackBar(context, '${map['toast']}');
      }
      if (map['openUrl'] != null) {
        await openExtensionUrl(
          context,
          ExtensionOpenUrlRequest(url: '${map['openUrl']}'),
          baseUrl: extensionBaseUrlOf(widget.extension.config),
          cookieProvider: (uri) => widget.store
              .runtimeFor(widget.extension)
              .cookieHeaderForUrl(uri.toString()),
          cookieSink: widget.store
              .runtimeFor(widget.extension)
              .syncBrowserCookies,
        );
      }
      if (map['item'] is Map) {
        final item = ExtensionItem.tryFromJson(map['item']);
        if (item != null) _openItem(item);
      }
      if (map['open'] is Map) {
        final item = ExtensionItem.tryFromJson(map['open']);
        if (item != null) {
          unawaited(
            _openContainer(item, chapter: (map['chapter'] as num?)?.toInt()),
          );
        }
      }
      if (map['values'] is Map) {
        _values = (map['values'] as Map).cast<String, dynamic>();
      }
    }
    if (mounted) {
      _result = result;
      _loading = false;
      _entranceGate.request(_rebuild);
    }
  }

  /// MoliPlusBridge 局部请求（batch231）：筛选/搜索/加载
  /// 更多不整页重载。扩展 getPlusPage 收 ctx.partial=true，
  /// 返回 {appendHtml|replaceHtml,target} 软件插入片段，
  /// 或返回数据对象由网页自己渲染；返回整页 html 则降级
  /// 整页重出。旧 moli://action 保留不变。
  Future<Map<String, dynamic>> _onPlusBridgeRequest(
    Map<String, dynamic> request,
  ) async {
    // 宝藏查询/加入/移除（batch232）：不走局部片段、不
    // 过期在途筛选/搜索，结果回网页同步按钮状态。
    // batch253：持久存储与动态图解析不走 getPlusPage。
    final bridgeAction = '${request['action']}';
    if (bridgeAction.startsWith('storage.') ||
        bridgeAction == 'resolveImage' ||
        bridgeAction == 'resolveImages') {
      return _storageImageBridge(bridgeAction, request);
    }
    final shelf = plusShelfBridgeRequest(
      request,
      detailItem: widget.detailItem,
    );
    if (shelf != null) return _shelfBridge(shelf);
    final action = '${request['action']}';
    final keyword = '${request['keyword'] ?? ''}';
    if (action == 'next' && _partialNextBusy) {
      return {'ok': false, 'error': '加载更多进行中'};
    }
    final seq = ++_partialSeq;
    if (action == 'next') _partialNextBusy = true;
    final candidate = plusPartialCandidate(
      action: action,
      keyword: keyword,
      requestValues: (request['values'] as Map?)?.cast<String, dynamic>(),
      requestPage: (request['page'] as num?)?.toInt(),
      currentPage: _page,
      currentValues: _values,
    );
    try {
      final result = await widget.store.plusPage(widget.extension, {
        'page': candidate.page,
        'values': candidate.values,
        ..._detailCtx,
        'action': action,
        'keyword': keyword,
        'partial': true,
      });
      if (!mounted || seq != _partialSeq) {
        return {'ok': false, 'error': '请求已过期', 'stale': true};
      }
      final fragment = plusPartialFragment(result);
      if (fragment != null) {
        final inserted =
            await _plusWebKey.currentState?.applyPlusFragment(
              appendHtml: fragment.appendHtml,
              replaceHtml: fragment.replaceHtml,
              target: fragment.target,
            ) ??
            false;
        if (!mounted || seq != _partialSeq) {
          return {'ok': false, 'error': '请求已过期', 'stale': true};
        }
        if (!inserted) {
          return {'ok': false, 'error': '局部目标不存在：${fragment.target}'};
        }
        _commitPartial(candidate, result);
        unawaited(_inlineHtmlImages(result, _loadGen));
        return {
          'ok': true,
          'page': _page,
          'values': _values,
          if (result is Map && result['data'] != null) 'data': result['data'],
        };
      }
      final isFullHtml =
          (result is String && result.contains('<')) ||
          (result is Map && result['html'] is String);
      if (isFullHtml) {
        // 扩展没适配局部：降级整页重出，状态照常提交。
        _commitPartial(candidate, result);
        await _apply(result);
        unawaited(_inlineHtmlImages(result, _loadGen));
        return {'ok': true, 'full': true, 'page': _page, 'values': _values};
      }
      // 数据返回：网页自己渲染，软件只同步状态。
      _commitPartial(candidate, result);
      if (result is Map && result['toast'] != null) {
        showMoliSnackBar(context, '${result['toast']}');
      }
      return {
        'ok': true,
        'page': _page,
        'values': _values,
        'data': result is Map ? (result['data'] ?? result) : result,
      };
    } catch (e) {
      return {'ok': false, 'error': '$e'};
    } finally {
      if (action == 'next' && seq == _partialSeq) {
        _partialNextBusy = false;
      }
    }
  }

  /// 网页桥存储/图片解析（batch253）：storage 与扩展 JS
  /// moli.storage 同一份 ext_storage；resolveImage(s) 取图
  /// +config.imageDecrypt 解密回 data URI，网页自己渲染
  /// 的动态图也能解析。
  Future<Map<String, dynamic>> _storageImageBridge(
    String action,
    Map<String, dynamic> request,
  ) async {
    try {
      final runtime = widget.store.runtimeFor(widget.extension);
      switch (action) {
        case 'storage.get':
          return {
            'ok': true,
            'value': await runtime.storageGet('${request['key'] ?? ''}'),
          };
        case 'storage.set':
          await runtime.storageSet('${request['key'] ?? ''}', request['value']);
          return {'ok': true};
        case 'storage.remove':
          await runtime.storageRemove('${request['key'] ?? ''}');
          return {'ok': true};
        case 'resolveImage' || 'resolveImages':
          final urls = action == 'resolveImage'
              ? ['${request['url'] ?? ''}']
              : [for (final e in (request['urls'] as List? ?? const [])) '$e'];
          final images = <String, String>{};
          await Future.wait([
            for (final url in urls.take(60))
              () async {
                try {
                  final bytes = await ExtensionCoverImage.load(
                    url,
                    decrypt: widget.extension.config.imageDecrypt,
                  ).timeout(const Duration(seconds: 8));
                  final shrunk = await shrinkPlusPageImageBytes(bytes);
                  if (shrunk != null) {
                    images[url] = extensionImageDataUri(shrunk);
                  }
                } catch (_) {}
              }(),
          ]);
          if (action == 'resolveImage') {
            final url = urls.first;
            return images.containsKey(url)
                ? {'ok': true, 'url': url, 'dataUri': images[url]}
                : {'ok': false, 'error': '图片解析失败：$url'};
          }
          return {'ok': true, 'images': images};
        default:
          return {'ok': false, 'error': '未知桥接动作：$action'};
      }
    } catch (e) {
      return {'ok': false, 'error': '$e'};
    }
  }

  void _commitPartial(
    ({int page, Map<String, dynamic> values}) candidate,
    dynamic result,
  ) {
    _page = candidate.page;
    _values = candidate.values;
    if (result is Map && result['values'] is Map) {
      _values = {
        ..._values,
        ...(result['values'] as Map).cast<String, dynamic>(),
      };
    }
    if (result is Map && result['toast'] != null && mounted) {
      showMoliSnackBar(context, '${result['toast']}');
    }
  }

  /// 扩展+自有网页桥：moli://item?data=<JSON> 点条目进扩展
  /// 自己的详情网页（不走软件详情）；moli://open?data=<JSON>
  /// 直达最终容器；moli://action?action=..&keyword=.. 页签/
  /// 搜索/下一页回扩展 getPlusPage 重出网页。
  void _onBridge(Uri uri) {
    final shelf = plusBridgeShelf(uri);
    if (shelf != null) {
      unawaited(
        shelf.remove ? _removeFromShelf(shelf.item) : _addToShelf(shelf.item),
      );
      return;
    }
    final saveUrl = plusBridgeSave(uri);
    if (saveUrl != null) {
      unawaited(_savePlusImage(saveUrl));
      return;
    }
    final open = plusBridgeOpen(uri);
    if (open != null) {
      unawaited(_openContainer(open.item, chapter: open.chapter));
      return;
    }
    final item = plusBridgeItem(uri);
    if (item != null) {
      _openItem(item);
      return;
    }
    final act = plusBridgeAction(uri);
    if (act == null) return;
    if (act.action == 'next') {
      _page++;
      _load(const {});
      return;
    }
    _page = 1;
    _values = {..._values, 'tab': act.action, 'keyword': act.keyword};
    _load({'action': act.action, 'keyword': act.keyword});
  }

  Future<void> _addToShelf(ExtensionItem item) async {
    await _addToShelfResult(item);
  }

  Future<void> _removeFromShelf(ExtensionItem item) async {
    await _removeFromShelfResult(item.id);
  }

  /// 宝藏桥接（batch232）：回 {ok,action:"shelf",op,onShelf,
  /// changed,message,itemId}，网页据 onShelf 同步按钮；
  /// query 不弹提示，add/remove/toggle 与 moli://shelf
  /// 同提示。失败 ok=false（Promise reject、旧写法回调）。
  Future<Map<String, dynamic>> _shelfBridge(
    ({String op, ExtensionItem? item, String? itemId}) shelf,
  ) async {
    Map<String, dynamic> fail(String error) => {
      'ok': false,
      'action': 'shelf',
      'op': shelf.op,
      'error': error,
    };
    try {
      final itemId = shelf.itemId ?? shelf.item?.id;
      if (itemId == null || itemId.isEmpty) return fail('缺少条目 item/itemId');
      switch (shelf.op) {
        case 'query':
          final on = await widget.store.isOnShelf(
            widget.extension.config.id,
            itemId,
          );
          return {
            'ok': true,
            'action': 'shelf',
            'op': 'query',
            'onShelf': on,
            'changed': false,
            'message': on ? '已在宝藏' : '不在宝藏',
            'itemId': itemId,
          };
        case 'add':
          if (shelf.item == null) return fail('加入宝藏需要完整 Item');
          return {
            'action': 'shelf',
            'op': 'add',
            ...await _addToShelfResult(shelf.item!),
          };
        case 'remove':
          return {
            'action': 'shelf',
            'op': 'remove',
            ...await _removeFromShelfResult(itemId),
          };
        case 'toggle':
          final on = await widget.store.isOnShelf(
            widget.extension.config.id,
            itemId,
          );
          if (on) {
            return {
              'action': 'shelf',
              'op': 'toggle',
              ...await _removeFromShelfResult(itemId),
            };
          }
          if (shelf.item == null) return fail('加入宝藏需要完整 Item');
          return {
            'action': 'shelf',
            'op': 'toggle',
            ...await _addToShelfResult(shelf.item!),
          };
        default:
          return fail('未知宝藏操作：${shelf.op}');
      }
    } catch (e) {
      return fail('$e');
    }
  }

  /// 宝藏变化推送（batch253）：MoliBridge.on('shelfChange')
  /// 与 CustomEvent 同收，网页同步按钮不用轮询 query。
  void _dispatchShelfChange(bool onShelf, String itemId) {
    unawaited(
      _plusWebKey.currentState?.dispatchBridgeEvent('shelfChange', {
            'onShelf': onShelf,
            'itemId': itemId,
          }) ??
          Future.value(),
    );
  }

  Future<Map<String, dynamic>> _addToShelfResult(ExtensionItem item) async {
    try {
      final ext = widget.extension;
      if (await widget.store.isOnShelf(ext.config.id, item.id)) {
        if (mounted) showMoliSnackBar(context, '已在宝藏');
        return {
          'ok': true,
          'onShelf': true,
          'changed': false,
          'message': '已在宝藏',
          'itemId': item.id,
        };
      }
      final chapters = await widget.store.getChapters(ext, item);
      await widget.store.addToShelf(ext, item, chapters);
      _dispatchShelfChange(true, item.id);
      if (mounted) {
        await context.read<LibraryController>().reload();
        if (mounted) showMoliSnackBar(context, '已加入宝藏');
      }
      return {
        'ok': true,
        'onShelf': true,
        'changed': true,
        'message': '已加入宝藏',
        'itemId': item.id,
      };
    } catch (e) {
      if (mounted) showMoliSnackBar(context, '加入宝藏失败：$e');
      return {
        'ok': false,
        'onShelf': false,
        'changed': false,
        'error': '加入宝藏失败：$e',
        'message': '加入宝藏失败：$e',
        'itemId': item.id,
      };
    }
  }

  Future<Map<String, dynamic>> _removeFromShelfResult(String itemId) async {
    try {
      final ext = widget.extension;
      if (!await widget.store.isOnShelf(ext.config.id, itemId)) {
        if (mounted) showMoliSnackBar(context, '不在宝藏');
        return {
          'ok': true,
          'onShelf': false,
          'changed': false,
          'message': '不在宝藏',
          'itemId': itemId,
        };
      }
      await widget.store.removeFromShelf(ext.config.id, itemId);
      _dispatchShelfChange(false, itemId);
      if (mounted) {
        await context.read<LibraryController>().reload();
        if (mounted) showMoliSnackBar(context, '已移除宝藏');
      }
      return {
        'ok': true,
        'onShelf': false,
        'changed': true,
        'message': '已移除宝藏',
        'itemId': itemId,
      };
    } catch (e) {
      if (mounted) showMoliSnackBar(context, '移除宝藏失败：$e');
      return {
        'ok': false,
        'onShelf': true,
        'changed': false,
        'error': '移除宝藏失败：$e',
        'message': '移除宝藏失败：$e',
        'itemId': itemId,
      };
    }
  }

  Future<void> _savePlusImage(String url) async {
    try {
      final bytes = await ExtensionCoverImage.load(
        url,
        decrypt: widget.extension.config.imageDecrypt,
      ).timeout(const Duration(seconds: 30));
      final mime = _plusImageMime(bytes);
      final ext = switch (mime) {
        'image/png' => 'png',
        'image/gif' => 'gif',
        'image/webp' => 'webp',
        _ => 'jpg',
      };
      var name = Uri.tryParse(url)?.pathSegments.lastOrNull ?? '';
      name = name.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
      // The URL's suffix may not match the bytes (or be .bin);
      // the saved name always carries the real image extension.
      final dot = name.lastIndexOf('.');
      final stem = dot > 0 ? name.substring(0, dot) : name;
      name = stem.isEmpty
          ? 'moli-${DateTime.now().millisecondsSinceEpoch}.$ext'
          : '$stem.$ext';
      final status = await saveImageToGallery(bytes, name, mime);
      if (!mounted) return;
      showMoliSnackBar(
        context,
        status == 'saved'
            ? '已保存到相册'
            : status == 'permissionDenied'
            ? '保存失败：没有相册权限'
            : '保存失败',
      );
    } catch (e) {
      if (mounted) showMoliSnackBar(context, '保存失败：$e');
    }
  }

  void _recordHistory(ExtensionItem item) {
    // 扩展+看过的进浏览记录（60 秒内去重）。
    unawaited(
      BrowseHistoryStore(widget.store.repository).record(
        BrowseHistoryEntry(
          key: ExtensionStore.shelfBookId(widget.extension.config.id, item.id),
          title: item.title,
          author: item.author ?? '佚名',
          lastAt: DateTime.now().millisecondsSinceEpoch,
          coverUrl: item.cover,
          coverDecrypt:
              (item.coverDecrypt ?? widget.extension.config.imageDecrypt)
                  ?.toJson(),
          type: item.type ?? widget.extension.config.type,
          sourceName: item.sourceName ?? widget.extension.config.name,
          extensionId: widget.extension.config.id,
          itemJson: item.toJson(),
        ),
      ),
    );
  }

  void _openItem(ExtensionItem item) {
    _recordHistory(item);
    Navigator.of(context).push(
      MoliPageRoute<void>(
        builder: (_) => ExtensionStore.hasPlusPage(widget.extension)
            // 扩展+详情是扩展自己的网页，显示原内容；
            // 只有最终容器才是软件的。
            ? ExtensionPlusPage(
                store: widget.store,
                extension: widget.extension,
                detailItem: item,
              )
            : ExtensionDetailPage(extension: widget.extension, item: item),
      ),
    );
  }

  /// 详情网页开始阅读/播放/选集：直达最终容器，跳过软件详情。
  Future<void> _openContainer(ExtensionItem item, {int? chapter}) async {
    if (_opening) return;
    _opening = true;
    _recordHistory(item);
    try {
      final chapters = await widget.store.getChapters(widget.extension, item);
      if (chapters.isEmpty) throw StateError('目录为空');
      final bookId = await widget.store.ensurePreviewBook(
        widget.extension,
        item,
        chapters,
      );
      final book = await widget.store.repository.getBook(bookId);
      if (book == null) throw StateError('记录创建失败');
      if (!mounted) return;
      await Navigator.of(context).push(
        MoliPageRoute<void>(
          builder: (_) => ReaderContainer(
            book: book,
            repository: widget.store.repository,
            initialChapter: chapter,
          ),
        ),
      );
    } catch (e) {
      if (mounted) showMoliSnackBar(context, '打开失败：$e');
    } finally {
      _opening = false;
    }
  }

  List<ExtensionItem> _itemsOf(dynamic result) {
    final raw = result is List
        ? result
        : result is Map
        ? (result['items'] ?? result['list'] ?? const [])
        : const [];
    if (raw is! List) return const [];
    return [
      for (final e in raw)
        if (ExtensionItem.tryFromJson(e) case final item?)
          item.withCoverDecrypt(widget.extension.config.imageDecrypt),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final result = _result;
    final title = result is Map && result['title'] != null
        ? '${result['title']}'
        : widget.detailItem?.title ?? widget.extension.config.name;
    final html = result is String && result.contains('<')
        ? result
        : result is Map
        ? result['html'] as String?
        : null;
    final fieldsRaw = result is Map ? result['fields'] : null;
    final fields = fieldsRaw is List
        ? ExtensionPanelField.parseList(fieldsRaw)
        : const <ExtensionPanelField>[];
    final items = _itemsOf(result);
    // 全屏时内容顶到屏幕顶；非全屏避开悬浮头。
    // batch217：全屏 edge-to-edge，内容铺到状态栏下
    // （状态栏本就透明），不再留状态栏高白边。
    final contentTop = _fullscreen
        ? 0.0
        : MoliFloatingScaffold.topPadding(context);
    return PopScope(
      // batch214：手动全屏时侧滑/系统返回先退全屏不退页，
      // 退出全屏后再侧滑才正常退页。batch222：默认全屏
      // 进来的返回直接退页，不拦截。
      canPop: !_fullscreen || _fullscreenByDefault,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _fullscreen && !_fullscreenByDefault) {
          setState(() => _fullscreen = false);
        }
      },
      child: MoliFloatingScaffold(
        title: title,
        // batch222：模糊带真模糊（用户定版要上下模糊效果）；
        // 非全屏只有下面一条，全屏上下都有。顶部行仍只在
        // 非全屏显示，body 不重建、网页不重载。
        edgeBlurEnabled: true,
        topBlurBandVisible: _fullscreen,
        bottomBlurBandVisible: true,
        chromeVisible: !_fullscreen,
        trailing: [
          MoliFloatingButton(
            key: const ValueKey('extension-plus-fullscreen'),
            icon: Icons.fullscreen_rounded,
            tooltip: '全屏',
            onPressed: () => setState(() => _fullscreen = true),
          ),
        ],
        body: Stack(
          children: [
            Positioned.fill(
              // batch223：重载时旧页面留屏、圈盖在整屏中心，
              // 不先空白再出页；首进无旧页才空白等圈。圈与
              // 网页内圈同位置（见 spinnerOffsetY），不跳。
              child: _loading && _result == null
                  ? const SizedBox.expand()
                  : _error != null
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text('真实错误：$_error', textAlign: TextAlign.center),
                            const SizedBox(height: 16),
                            FilledButton(
                              onPressed: () => _load(const {}),
                              child: const Text('重试'),
                            ),
                          ],
                        ),
                      ),
                    )
                  : html != null && html.isNotEmpty
                  ? Padding(
                      padding: EdgeInsets.only(top: contentTop),
                      child: EmbeddedWebPage(
                        key: _plusWebKey,
                        html: html,
                        onBridge: _onBridge,
                        onPlusBridgeRequest: _onPlusBridgeRequest,
                        onConsole: (level, message) => widget.store
                            .runtimeFor(widget.extension)
                            .addWebLog(level, message),
                        onDynamicImages: _onDynamicImages,
                        imageSrcReplacements: _imgReplacements,
                        spinnerOffsetY: -contentTop / 2,
                      ),
                    )
                  : ListView(
                      physics: const AlwaysScrollableScrollPhysics(),
                      padding: EdgeInsets.fromLTRB(18, contentTop, 18, 120),
                      children: [
                        if (result is String && result.isNotEmpty) Text(result),
                        if (fields.isNotEmpty)
                          ExtensionPanelGrid(
                            fields: fields,
                            values: _values,
                            keyPrefix: 'plus-page',
                            onValueChanged: (field, value) {
                              setState(
                                () => _values = {..._values, field.id: value},
                              );
                              _load({'action': field.id, 'value': value});
                            },
                            onButton: (field) => _load({'action': field.id}),
                          ),
                        if (fields.isNotEmpty && items.isNotEmpty)
                          const SizedBox(height: 16),
                        for (final item in items)
                          Card(
                            margin: const EdgeInsets.only(bottom: 12),
                            child: ListTile(
                              leading: ClipRRect(
                                borderRadius: BorderRadius.circular(8),
                                child: ExtensionCoverImage(
                                  url: item.cover,
                                  decrypt:
                                      item.coverDecrypt ??
                                      widget.extension.config.imageDecrypt,
                                  width: 48,
                                  height: 64,
                                  cacheWidth: 144,
                                  cacheHeight: 192,
                                  fallback: const SizedBox(
                                    width: 48,
                                    height: 64,
                                    child: Icon(Icons.extension_outlined),
                                  ),
                                ),
                              ),
                              title: Text(item.title, maxLines: 2),
                              subtitle: Text(
                                [
                                  if (item.author != null) item.author!,
                                  if (item.intro != null) item.intro!,
                                ].join(' · '),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                              trailing: const Icon(Icons.chevron_right_rounded),
                              onTap: () => _openItem(item),
                            ),
                          ),
                        if (items.isNotEmpty)
                          FilledButton(
                            onPressed: () {
                              _page++;
                              _load(const {});
                            },
                            child: const Text('下一页'),
                          ),
                      ],
                    ),
            ),
            if (_loading) const Center(child: MoliSpinner()),
          ],
        ),
      ),
    );
  }
}

String _extensionTypeLabel(String type) => switch (type) {
  'comic' => '漫画',
  'audio' => '音频',
  'video' => '视频',
  'aggregate' => '聚合',
  _ => '小说',
};

class _ExtensionGroupMoveTarget {
  const _ExtensionGroupMoveTarget(this.groupId) : create = false;
  const _ExtensionGroupMoveTarget.create() : groupId = null, create = true;

  final String? groupId;
  final bool create;
}

/// 新建扩展分组对话框；重名/空名明确提示，不静默失败。
Future<ExtensionGroup?> showCreateExtensionGroupDialog(
  BuildContext context,
  ExtensionStore store, {
  bool plus = false,
}) {
  return showMoliDialog<ExtensionGroup>(
    context: context,
    builder: (_) => _CreateExtensionGroupDialog(store: store, plus: plus),
  );
}

class _CreateExtensionGroupDialog extends StatefulWidget {
  const _CreateExtensionGroupDialog({required this.store, this.plus = false});

  final ExtensionStore store;
  final bool plus;

  @override
  State<_CreateExtensionGroupDialog> createState() =>
      _CreateExtensionGroupDialogState();
}

class _CreateExtensionGroupDialogState
    extends State<_CreateExtensionGroupDialog> {
  final _textController = TextEditingController();
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _textController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    setState(() => _busy = true);
    final created = await widget.store.createGroup(
      _textController.text,
      plus: widget.plus,
    );
    if (!mounted) return;
    if (created == null) {
      setState(() {
        _busy = false;
        _error = '名称为空或分组已存在';
      });
    } else {
      Navigator.pop(context, created);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('新建分组'),
      content: TextField(
        key: const ValueKey('extension-group-name-input'),
        controller: _textController,
        autofocus: true,
        maxLength: 24,
        decoration: InputDecoration(
          hintText: '分组名称',
          errorText: _error,
          counterText: '',
        ),
        onSubmitted: (_) => _submit(),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _busy ? null : _submit,
          child: const Text('新建'),
        ),
      ],
    );
  }
}

/// 扩展分组（batch135）：与「我的分组」完全一样——固定分类
/// 与自建分组同一列，拖动换位置、开关决定是否出现在扩展页
/// 分组行；新建分组追加到行尾。点按选中并返回扩展页。
class ExtensionGroupsPage extends StatefulWidget {
  const ExtensionGroupsPage({
    super.key,
    required this.store,
    required this.selectedGroupKey,
    required this.onSelect,
    this.plusOnly = false,
  });

  final ExtensionStore store;

  /// 扩展+分组（batch211）：独立页面、独立数据，与扩展分组分开。
  final bool plusOnly;
  final String selectedGroupKey;
  final ValueChanged<String> onSelect;

  @override
  State<ExtensionGroupsPage> createState() => _ExtensionGroupsPageState();
}

class _ExtensionGroupsPageState extends State<ExtensionGroupsPage> {
  List<InstalledExtension> _extensions = const [];
  List<ExtensionGroup> _groups = const [];
  Map<String, String> _members = const {};
  List<String> _rowOrder = ExtensionStore.fixedGroupKeys;
  Set<String> _rowHidden = const {};
  bool _loading = true;
  String? _error;
  bool _reloading = false;
  bool _reloadQueued = false;

  /// batch243：入场转场期晚到数据只存不重建，落定统一刷。
  final _entranceGate = EntranceRebuildGate();

  void _rebuild() {
    if (mounted) setState(() {});
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _entranceGate.arm(context, _rebuild);
  }

  /// 长按多选删除自建分组（batch137），同我的分组。
  bool _selectionMode = false;
  final Set<String> _selectedIds = {};

  static const _fixedGroups = [
    ('all', '全部', Icons.apps_rounded),
    ('book', '小说', Icons.menu_book_rounded),
    ('comic', '漫画', Icons.photo_library_rounded),
    ('audio', '音频', Icons.headphones_rounded),
    ('video', '视频', Icons.play_circle_rounded),
    ('aggregate', '聚合', Icons.hub_outlined),
  ];

  @override
  void initState() {
    super.initState();
    widget.store.listRevision.addListener(_onListRevision);
    _reload();
  }

  @override
  void dispose() {
    widget.store.listRevision.removeListener(_onListRevision);
    super.dispose();
  }

  void _onListRevision() {
    if (mounted) _reload();
  }

  Future<void> _reload() async {
    if (_reloading) {
      _reloadQueued = true;
      return;
    }
    _reloading = true;
    try {
      do {
        _reloadQueued = false;
        try {
          var extensions = await widget.store.list();
          extensions = [
            for (final e in extensions)
              if (ExtensionStore.isPlus(e) == widget.plusOnly) e,
          ];
          final groups = await widget.store.groups(plus: widget.plusOnly);
          final members = await widget.store.extensionGroupIds(
            plus: widget.plusOnly,
          );
          final row = await widget.store.groupRow(plus: widget.plusOnly);
          if (!mounted) return;
          _extensions = extensions;
          _groups = groups;
          _members = members;
          _rowOrder = row.$1;
          _rowHidden = row.$2;
          _loading = false;
          _error = null;
          _entranceGate.request(_rebuild);
        } catch (e) {
          if (!mounted) return;
          _loading = false;
          _error = '$e';
          _entranceGate.request(_rebuild);
        }
      } while (_reloadQueued && mounted);
    } finally {
      _reloading = false;
    }
  }

  void _enterSelection(String groupId) {
    setState(() {
      _selectionMode = true;
      _selectedIds
        ..clear()
        ..add(groupId);
    });
  }

  void _exitSelection() {
    setState(() {
      _selectionMode = false;
      _selectedIds.clear();
    });
  }

  void _toggle(String groupId) {
    setState(() {
      if (!_selectedIds.remove(groupId)) _selectedIds.add(groupId);
    });
  }

  void _toggleAll(List<MoliGroupEntry> entries) {
    final customIds = [
      for (final e in entries)
        if (!e.fixed) e.key.substring(7),
    ];
    setState(() {
      if (_selectedIds.length == customIds.length) {
        _selectedIds.clear();
      } else {
        _selectedIds
          ..clear()
          ..addAll(customIds);
      }
    });
  }

  /// 批量删除所选自建分组（batch137，长按多选）：组内扩展
  /// 只移出不删；固定分类不可选。删掉当前选中组时选择落到
  /// 第一个可见项。
  Future<void> _confirmDelete(List<MoliGroupEntry> entries) async {
    final targets = [
      for (final e in entries)
        if (!e.fixed && _selectedIds.contains(e.key.substring(7))) e,
    ];
    if (targets.isEmpty) return;
    final extCount = targets.fold<int>(0, (sum, e) => sum + e.count);
    final confirmed = await showMoliConfirmDialog(
      context,
      title: '删除分组',
      content: '删除所选 ${targets.length} 个分组？组内 $extCount 个扩展不会删除，只会移出分组。',
      confirmLabel: '删除',
    );
    if (!confirmed || !mounted) return;
    final deletedKeys = <String>{};
    for (final entry in targets) {
      if (await widget.store.deleteGroup(
        entry.key.substring(7),
        plus: widget.plusOnly,
      )) {
        deletedKeys.add(entry.key);
      }
    }
    if (!mounted) return;
    _exitSelection();
    if (deletedKeys.contains(widget.selectedGroupKey)) {
      final row = await widget.store.groupRow(plus: widget.plusOnly);
      final visible = [
        for (final key in row.$1)
          if (!row.$2.contains(key)) key,
      ];
      widget.onSelect(visible.isEmpty ? row.$1.first : visible.first);
    }
    if (mounted && deletedKeys.isNotEmpty) {
      showMoliSnackBar(context, '已删除 ${deletedKeys.length} 个分组');
    }
  }

  int _fixedCount(String group) => _extensions.where((e) {
    final config = e.config;
    return switch (group) {
      'all' => true,
      'aggregate' => config.isAggregate,
      _ => !config.isAggregate && config.type == group,
    };
  }).length;

  List<MoliGroupEntry> get _entries => [
    for (final key in _rowOrder)
      if (key.startsWith('custom:'))
        MoliGroupEntry(
          key: key,
          label:
              _groups
                  .where((g) => g.id == key.substring(7))
                  .firstOrNull
                  ?.name ??
              key.substring(7),
          count: _members.entries
              .where(
                (e) =>
                    e.value == key.substring(7) &&
                    _extensions.any((x) => x.config.id == e.key),
              )
              .length,
          icon: Icons.folder_outlined,
          fixed: false,
          visible: !_rowHidden.contains(key),
        )
      else
        () {
          final (group, label, icon) = _fixedGroups.firstWhere(
            (e) => 'fixed:${e.$1}' == key,
          );
          return MoliGroupEntry(
            key: key,
            label: label,
            count: _fixedCount(group),
            icon: icon,
            fixed: true,
            visible: !_rowHidden.contains(key),
          );
        }(),
  ];

  @override
  Widget build(BuildContext context) {
    final entries = _entries;
    final visibleCount = entries.where((e) => e.visible).length;
    final customCount = entries.where((e) => !e.fixed).length;
    _selectedIds.removeWhere(
      (id) => !entries.any((e) => !e.fixed && e.key == 'custom:$id'),
    );
    return PopScope(
      canPop: !_selectionMode,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _selectionMode) _exitSelection();
      },
      child: MoliFloatingScaffold(
        title: _selectionMode ? '删除分组' : (widget.plusOnly ? '扩展+分组' : '扩展分组'),
        onBack: _selectionMode ? _exitSelection : null,
        trailing: [
          if (_selectionMode)
            MoliFloatingButton(
              icon: Icons.close_rounded,
              tooltip: '退出多选',
              onPressed: _exitSelection,
            )
          else
            MoliFloatingButton(
              icon: Icons.create_new_folder_outlined,
              tooltip: '新建分组',
              onPressed: () => showCreateExtensionGroupDialog(
                context,
                widget.store,
                plus: widget.plusOnly,
              ),
            ),
        ],
        bottomBar: _selectionMode
            ? MoliGroupDeleteBar(
                selectedCount: _selectedIds.length,
                totalCount: customCount,
                allSelected:
                    customCount > 0 && _selectedIds.length == customCount,
                onCancel: _exitSelection,
                onToggleAll: () => _toggleAll(entries),
                onDelete: _selectedIds.isEmpty
                    ? null
                    : () => _confirmDelete(entries),
                keyPrefix: 'extension-group',
              )
            : null,
        body: _loading
            ? const Center(child: MoliSpinner())
            : _error != null
            ? _ErrorState(message: _error!, onRetry: _reload)
            : ReorderableListView.builder(
                padding: EdgeInsets.fromLTRB(
                  18,
                  MoliFloatingScaffold.topPadding(context) + 6,
                  18,
                  MoliFloatingScaffold.bottomPadding(
                    context,
                    hasBar: _selectionMode,
                  ),
                ),
                buildDefaultDragHandles: false,
                itemCount: entries.length,
                // Lifted row floats like the extension list's.
                proxyDecorator: moliGroupDragProxy(context),
                onReorderItem: (oldIndex, newIndex) async {
                  final next = [..._rowOrder];
                  final moved = next.removeAt(oldIndex);
                  next.insert(newIndex.clamp(0, next.length), moved);
                  setState(() => _rowOrder = next);
                  await widget.store.reorderGroupRow(
                    oldIndex,
                    newIndex,
                    plus: widget.plusOnly,
                  );
                },
                itemBuilder: (context, index) {
                  final entry = entries[index];
                  return Padding(
                    key: ValueKey('extension-group-row-${entry.key}'),
                    padding: const EdgeInsets.only(bottom: 10),
                    child: MoliGroupListTile(
                      entry: entry,
                      index: index,
                      selected: widget.selectedGroupKey == entry.key,
                      canHide: visibleCount > 1,
                      selectionMode: _selectionMode,
                      checked:
                          !entry.fixed &&
                          _selectedIds.contains(entry.key.substring(7)),
                      checkKey: entry.fixed
                          ? null
                          : ValueKey(
                              'extension-group-check-${entry.key.substring(7)}',
                            ),
                      onTap: () async {
                        if (_selectionMode) {
                          if (!entry.fixed) _toggle(entry.key.substring(7));
                          return;
                        }
                        // Selecting a hidden entry shows it again.
                        if (!entry.visible) {
                          await widget.store.setGroupRowVisible(
                            entry.key,
                            true,
                            plus: widget.plusOnly,
                          );
                        }
                        widget.onSelect(entry.key);
                        if (context.mounted) {
                          Navigator.of(context).maybePop();
                        }
                      },
                      onLongPress: entry.fixed || _selectionMode
                          ? null
                          : () => _enterSelection(entry.key.substring(7)),
                      onVisibleChanged: (visible) =>
                          widget.store.setGroupRowVisible(
                            entry.key,
                            visible,
                            plus: widget.plusOnly,
                          ),
                      dragKey: ValueKey(
                        entry.fixed
                            ? 'extension-group-drag-${entry.key}'
                            : 'extension-group-drag-${entry.key.substring(7)}',
                      ),
                      switchKey: ValueKey(
                        'extension-group-switch-${entry.key}',
                      ),
                    ),
                  );
                },
              ),
      ),
    );
  }
}

/// 直链规则管理（batch163，设置入口）：默认知秋网盘一条，
/// 可删除、可添加。规则简单版：名称、上传地址、文件字段名、
/// 返回取链接方式（JSON data 拼下载前缀 / 纯文本链接）、下载
/// 前缀。导出为网络链接时可选直链。
class ExportTargetsPage extends StatefulWidget {
  const ExportTargetsPage({super.key, required this.store});

  final ExtensionStore store;

  @override
  State<ExportTargetsPage> createState() => _ExportTargetsPageState();
}

class _ExportTargetsPageState extends State<ExportTargetsPage> {
  List<ExportTarget> _targets = const [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final targets = await widget.store.exportTargets();
    if (mounted) {
      setState(() {
        _targets = targets;
        _loading = false;
      });
    }
  }

  Future<void> _save(List<ExportTarget> targets) async {
    setState(() => _targets = targets);
    await widget.store.saveExportTargets(targets);
  }

  Future<void> _delete(ExportTarget target) async {
    final confirmed = await showMoliDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除直链规则'),
        content: Text('删除「${target.name}」？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await _save([
        for (final t in _targets)
          if (t.id != target.id) t,
      ]);
    }
  }

  /// 右上角竖三点抽屉（batch167 定版）：网络导入 / 新建
  /// 导入 / 本地导入，三方式都认 JS 规则。
  Future<void> _showImportMenu() async {
    final action = await showMoliSheet<String>(
      context: context,
      builder: (sheetContext) => MoliMenuSheet(
        title: '导入直链规则',
        items: [
          MoliMenuItem(
            key: const ValueKey('export-target-network-import'),
            icon: Icons.cloud_download_rounded,
            label: '网络导入',
            onTap: () => Navigator.pop(sheetContext, 'network'),
          ),
          MoliMenuItem(
            key: const ValueKey('export-target-new-import'),
            icon: Icons.add_rounded,
            label: '新建导入',
            onTap: () => Navigator.pop(sheetContext, 'new'),
          ),
          MoliMenuItem(
            key: const ValueKey('export-target-local-import'),
            icon: Icons.folder_open_rounded,
            label: '本地导入',
            onTap: () => Navigator.pop(sheetContext, 'local'),
          ),
        ],
      ),
    );
    if (!mounted || action == null) return;
    switch (action) {
      case 'network':
        await _networkImport();
      case 'new':
        await _newImport();
      case 'local':
        await _localImport();
    }
  }

  Future<void> _addImported(ExportTarget target) async {
    await _save([..._targets, target]);
    if (mounted) showMoliSnackBar(context, '已添加：${target.name}');
  }

  Future<void> _addAny(String raw) =>
      _addImported(parseExportTargetImport(raw));

  Future<void> _networkImport() async {
    final controller = TextEditingController();
    final confirmed = await showMoliDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('网络导入'),
        content: TextField(
          key: const ValueKey('export-target-network-field'),
          controller: controller,
          decoration: const InputDecoration(
            hintText: '粘贴 JS 规则链接',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const ValueKey('export-target-network-confirm'),
            onPressed: () {
              FocusManager.instance.primaryFocus?.unfocus();
              Navigator.pop(ctx, true);
            },
            child: const Text('导入'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await _addAny(await fetchRuleText(controller.text));
    } on FormatException catch (e) {
      if (mounted) showMoliSnackBar(context, '导入失败：${e.message}');
    }
  }

  /// 新建导入：直接粘贴 JS/JSON 或只填上传地址，自动识别
  /// 填入预览（名称/上传地址/下载前缀），确认添加。
  Future<void> _newImport() async {
    final controller = TextEditingController();
    ExportTarget? recognized;
    final confirmed = await showMoliDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('新建导入'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                key: const ValueKey('export-target-import-json-field'),
                controller: controller,
                minLines: 3,
                maxLines: 12,
                onChanged: (value) {
                  try {
                    recognized = parseExportTargetImport(value);
                  } catch (_) {
                    recognized = null;
                  }
                  setDialogState(() {});
                },
                decoration: const InputDecoration(
                  hintText: '粘贴 JS/JSON，或只填上传地址',
                  border: OutlineInputBorder(),
                ),
              ),
              if (recognized != null) ...[
                const SizedBox(height: 10),
                Text(
                  '名称：${recognized!.name}\n'
                  '上传：${recognized!.uploadUrl}'
                  '${recognized!.downloadPrefix.isEmpty ? '' : '\n下载前缀：${recognized!.downloadPrefix}'}',
                  key: const ValueKey('export-target-recognized'),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消'),
            ),
            FilledButton(
              key: const ValueKey('export-target-import-json-confirm'),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('添加'),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true) return;
    try {
      await _addImported(
        recognized ?? parseExportTargetImport(controller.text),
      );
    } on FormatException catch (e) {
      if (mounted) showMoliSnackBar(context, '添加失败：${e.message}');
    }
  }

  Future<void> _localImport() async {
    final file = await openFile(
      acceptedTypeGroups: const [extensionPickerGroup],
    );
    if (file == null) return;
    try {
      await _addImported(parseExportTargetImport(await file.readAsString()));
    } on FormatException catch (e) {
      if (mounted) showMoliSnackBar(context, '导入失败：${e.message}');
    }
  }

  /// 长按导出：网络链接（用这条直链上传自己的 JS 规则）/
  /// 本地文件。
  Future<void> _exportTarget(ExportTarget target) async {
    final action = await showMoliSheet<String>(
      context: context,
      builder: (sheetContext) => MoliMenuSheet(
        title: target.name,
        items: [
          MoliMenuItem(
            key: const ValueKey('export-target-export-link'),
            icon: Icons.link_rounded,
            label: '导出网络链接',
            onTap: () => Navigator.pop(sheetContext, 'link'),
          ),
          MoliMenuItem(
            key: const ValueKey('export-target-export-file'),
            icon: Icons.javascript_rounded,
            label: '导出本地文件',
            onTap: () => Navigator.pop(sheetContext, 'file'),
          ),
        ],
      ),
    );
    if (!mounted || action == null) return;
    if (action == 'file') {
      final message = await saveTextFile(
        context,
        fileName: moliRuleExportFileName('茉莉直链规则', target.name),
        text: target.toJsRule(),
        mimeType: 'text/javascript',
      );
      if (mounted && message != null) showMoliSnackBar(context, message);
      return;
    }
    try {
      final link = await uploadExtensionExport(
        ExtensionExportPayload(
          fileName: moliRuleExportFileName('茉莉直链规则', target.name),
          script: target.toJsRule(),
          count: 1,
        ),
        target: target,
      );
      if (!mounted) return;
      await showMoliDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('导出网络链接'),
          content: SelectableText(link),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('关闭'),
            ),
            FilledButton(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: link));
                if (ctx.mounted) Navigator.pop(ctx);
              },
              child: const Text('复制链接'),
            ),
          ],
        ),
      );
    } catch (e) {
      if (mounted) showMoliSnackBar(context, '导出失败：$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return MoliFloatingScaffold(
      title: '直链规则',
      trailing: [
        MoliFloatingButton(
          key: const ValueKey('export-target-more'),
          icon: Icons.more_vert_rounded,
          tooltip: '导入直链规则',
          onPressed: _showImportMenu,
        ),
      ],
      body: _loading
          ? const Center(child: MoliSpinner())
          : _targets.isEmpty
          ? const Center(child: Text('还没有直链规则，点右上角 ⋮ 导入'))
          : ListView.separated(
              padding: EdgeInsets.fromLTRB(
                18,
                MoliFloatingScaffold.topPadding(context) + 6,
                18,
                MoliFloatingScaffold.bottomPadding(context),
              ),
              itemCount: _targets.length,
              separatorBuilder: (_, _) => const SizedBox(height: 10),
              itemBuilder: (context, index) {
                final target = _targets[index];
                return GestureDetector(
                  onLongPress: () => _exportTarget(target),
                  child: Container(
                    key: ValueKey('export-target-${target.id}'),
                    padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerHighest.withValues(
                        alpha: 0.55,
                      ),
                      borderRadius: BorderRadius.circular(18),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                target.name,
                                style: MoliType.sans(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w700,
                                  color: scheme.onSurface,
                                ),
                              ),
                              const SizedBox(height: 3),
                              Text(
                                target.uploadUrl,
                                style: MoliType.sans(
                                  fontSize: 12,
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          key: ValueKey('export-target-copy-${target.id}'),
                          tooltip: '复制 JS 规则',
                          icon: const Icon(Icons.content_copy_rounded),
                          onPressed: () async {
                            await Clipboard.setData(
                              ClipboardData(text: target.toJsRule()),
                            );
                            if (context.mounted) {
                              showMoliSnackBar(context, '已复制 JS 规则');
                            }
                          },
                        ),
                        IconButton(
                          key: ValueKey('export-target-delete-${target.id}'),
                          tooltip: '删除',
                          icon: const Icon(Icons.delete_outline_rounded),
                          onPressed: () => _delete(target),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
    );
  }
}

/// 扩展管理：新页面多选，功能同旧扩展页多选（选择全部/校验/
/// 删除/启用/停用/置顶/置底/长按选中整组拖动排序），另加移动分组。
/// 校验全链跑搜索→发现→详情→目录→正文，行内红绿标记失效。
/// 点行选中/取消，底部悬浮栏执行批量动作。
class ExtensionManagePage extends StatefulWidget {
  const ExtensionManagePage({
    super.key,
    required this.store,
    this.plusOnly = false,
  });

  final ExtensionStore store;

  /// 扩展+管理（batch184）：设计与扩展管理一样，只管增强扩展。
  final bool plusOnly;

  @override
  State<ExtensionManagePage> createState() => _ExtensionManagePageState();
}

class _ExtensionManagePageState extends State<ExtensionManagePage> {
  List<InstalledExtension> _extensions = const [];
  List<ExtensionGroup> _groups = const [];
  Map<String, String> _members = const {};
  final Set<String> _selected = {};
  bool _loading = true;
  String? _error;
  bool _busy = false;
  bool _exporting = false;
  String? _draggingId;
  bool _reloading = false;
  bool _reloadQueued = false;

  /// 批量校验（batch162）：结果按扩展 id，行内红绿徽标；
  /// 落盘在 store，重进页面仍显示（脚本更新自动作废）。
  /// batch243：入场转场期晚到数据只存不重建，落定统一刷。
  final _entranceGate = EntranceRebuildGate();

  void _rebuild() {
    if (mounted) setState(() {});
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _entranceGate.arm(context, _rebuild);
  }

  Map<String, ExtensionValidationResult> _validation = const {};
  final Set<String> _validatingIds = {};
  bool _validating = false;
  int _validateDone = 0;
  int _validateTotal = 0;

  @override
  void initState() {
    super.initState();
    widget.store.listRevision.addListener(_onListRevision);
    _reload();
  }

  @override
  void didUpdateWidget(ExtensionManagePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.plusOnly != widget.plusOnly) _reload();
  }

  @override
  void dispose() {
    widget.store.listRevision.removeListener(_onListRevision);
    super.dispose();
  }

  void _onListRevision() {
    if (mounted) _reload();
  }

  Future<void> _reload() async {
    if (_reloading) {
      _reloadQueued = true;
      return;
    }
    _reloading = true;
    try {
      do {
        _reloadQueued = false;
        try {
          var extensions = await widget.store.list();
          extensions = [
            for (final e in extensions)
              if (ExtensionStore.isPlus(e) == widget.plusOnly) e,
          ];
          final groups = await widget.store.groups(plus: widget.plusOnly);
          final members = await widget.store.extensionGroupIds(
            plus: widget.plusOnly,
          );
          final validation = await widget.store.validationResults(extensions);
          if (!mounted) return;
          _extensions = extensions;
          _groups = groups;
          _members = members;
          // 校验进行中不被落盘旧结果覆盖正在跑的那几行。
          _validation = {
            ...validation,
            for (final id in _validatingIds)
              if (_validation[id] != null) id: _validation[id]!,
          };
          _selected.removeWhere(
            (id) => !extensions.any((e) => e.config.id == id),
          );
          _loading = false;
          _error = null;
          _entranceGate.request(_rebuild);
        } catch (e) {
          if (!mounted) return;
          _loading = false;
          _error = '$e';
          _entranceGate.request(_rebuild);
        }
      } while (_reloadQueued && mounted);
    } finally {
      _reloading = false;
    }
  }

  void _toggle(String id) {
    if (_validating) return;
    setState(() {
      if (!_selected.remove(id)) _selected.add(id);
    });
  }

  /// 批量校验：已选验所选、一个没选验全部（同导出口径）。
  /// 全链搜索→发现→详情→目录→正文，最多 3 个并发（JS 在
  /// 后台 worker 串行、网络等待并行），逐行出红绿结果并落盘。
  Future<void> _validateSelected() async {
    if (_validating || _busy || _extensions.isEmpty) return;
    final targets = _selected.isEmpty
        ? List.of(_extensions)
        : [
            for (final e in _extensions)
              if (_selected.contains(e.config.id)) e,
          ];
    if (targets.isEmpty) return;
    setState(() {
      _validating = true;
      _validateDone = 0;
      _validateTotal = targets.length;
    });
    var next = 0;
    var okCount = 0;
    Future<void> worker() async {
      while (next < targets.length) {
        final ext = targets[next++];
        if (mounted) {
          setState(() => _validatingIds.add(ext.config.id));
        }
        final result = await widget.store.validateExtension(ext);
        await widget.store.saveValidationResult(ext, result);
        if (result.ok) okCount++;
        if (!mounted) return;
        setState(() {
          _validatingIds.remove(ext.config.id);
          _validation = {..._validation, ext.config.id: result};
          _validateDone++;
        });
      }
    }

    await Future.wait([
      for (var i = 0; i < 3 && i < targets.length; i++) worker(),
    ]);
    if (!mounted) return;
    setState(() => _validating = false);
    showMoliSnackBar(
      context,
      '校验完成：正常 $okCount 个 · 失效 ${targets.length - okCount} 个',
    );
  }

  bool _updating = false;

  /// 批量更新（batch174）：已选更所选、没选更全部；只更声明了
  /// config.updateUrl 的扩展，未声明的计入说明不报错中断。
  Future<void> _updateSelected() async {
    if (_updating || _validating || _busy || _extensions.isEmpty) return;
    final targets = _selected.isEmpty
        ? List.of(_extensions)
        : [
            for (final e in _extensions)
              if (_selected.contains(e.config.id)) e,
          ];
    if (targets.isEmpty) return;
    setState(() => _updating = true);
    var updated = 0;
    var latest = 0;
    var noUrl = 0;
    String? firstError;
    // 先预览后应用（batch255）：全部拉取核对，确认后才覆盖。
    final previews = <ExtensionUpdatePreview>[];
    for (final ext in targets) {
      try {
        final preview = await widget.store.previewUpdate(ext);
        if (preview == null) {
          noUrl++;
        } else if (!preview.hasChange) {
          latest++;
        } else {
          previews.add(preview);
        }
      } catch (e) {
        firstError ??= '「${ext.config.name}」更新失败：$e';
      }
    }
    if (previews.isNotEmpty && mounted) {
      final confirmed = await showMoliDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('更新预览'),
          content: SingleChildScrollView(
            child: Text(previews.map((e) => e.summary).join('\n\n')),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消'),
            ),
            FilledButton(
              key: const ValueKey('extension-update-preview-confirm'),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('确认更新'),
            ),
          ],
        ),
      );
      if (confirmed == true) {
        for (final preview in previews) {
          try {
            await widget.store.applyUpdatePreview(preview);
            updated++;
          } catch (e) {
            firstError ??= '「${preview.installed.config.name}」更新失败（已回滚）：$e';
          }
        }
      }
    }
    if (!mounted) return;
    setState(() => _updating = false);
    await _reload();
    if (!mounted) return;
    showMoliSnackBar(
      context,
      firstError ??
          '更新完成：已更新 $updated 个 · 已是最新 $latest 个'
              '${noUrl > 0 ? ' · 未声明更新地址 $noUrl 个' : ''}',
    );
  }

  void _selectAll() {
    final ids = _extensions.map((e) => e.config.id).toSet();
    setState(() {
      if (ids.isNotEmpty && _selected.containsAll(ids)) {
        _selected.removeAll(ids);
      } else {
        _selected.addAll(ids);
      }
    });
  }

  Future<void> _applyEnabled(bool enabled) async {
    if (_selected.isEmpty || _busy) return;
    setState(() => _busy = true);
    await widget.store.setEnabledMany(Set.of(_selected), enabled);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _selected.clear();
    });
    await _reload();
  }

  Future<void> _deleteSelected() async {
    if (_selected.isEmpty || _busy) return;
    final count = _selected.length;
    final confirmed = await showMoliDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除扩展'),
        content: Text('删除所选 $count 个扩展？其存储与登录状态一并清除。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const ValueKey('extension-multi-delete-confirm'),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _busy = true);
    await widget.store.removeMany(Set.of(_selected));
    if (!mounted) return;
    setState(() {
      _busy = false;
      _selected.clear();
    });
    await _reload();
    if (mounted) showMoliSnackBar(context, '已删除 $count 个扩展');
  }

  Future<void> _moveSelectedToGroup() async {
    if (_selected.isEmpty || _busy) return;
    var target = await showMoliSheet<_ExtensionGroupMoveTarget>(
      context: context,
      builder: (sheetContext) => MoliMenuSheet(
        title: '移动分组',
        items: [
          for (final group in _groups)
            MoliMenuItem(
              icon: Icons.folder_outlined,
              label: group.name,
              onTap: () => Navigator.pop(
                sheetContext,
                _ExtensionGroupMoveTarget(group.id),
              ),
            ),
          MoliMenuItem(
            icon: Icons.create_new_folder_outlined,
            label: '新建分组',
            onTap: () => Navigator.pop(
              sheetContext,
              const _ExtensionGroupMoveTarget.create(),
            ),
          ),
          MoliMenuItem(
            icon: Icons.folder_off_outlined,
            label: '移出分组',
            onTap: () => Navigator.pop(
              sheetContext,
              const _ExtensionGroupMoveTarget(null),
            ),
          ),
        ],
      ),
    );
    if (target == null || !mounted) return;
    if (target.create) {
      final created = await showCreateExtensionGroupDialog(
        context,
        widget.store,
        plus: widget.plusOnly,
      );
      if (created == null || !mounted) return;
      target = _ExtensionGroupMoveTarget(created.id);
    }
    final count = _selected.length;
    setState(() => _busy = true);
    await widget.store.moveExtensionsToGroup(
      Set.of(_selected),
      target.groupId,
      plus: widget.plusOnly,
    );
    if (!mounted) return;
    setState(() {
      _busy = false;
      _selected.clear();
    });
    await _reload();
    if (!mounted) return;
    final name = target.groupId == null
        ? null
        : _groups.where((e) => e.id == target!.groupId).firstOrNull?.name;
    showMoliSnackBar(
      context,
      name == null ? '已将 $count 个扩展移出分组' : '已将 $count 个扩展移动到「$name」',
    );
  }

  Future<void> _onReorder(int oldIndex, int newIndex) async {
    if (oldIndex == newIndex) return;
    final ids = [for (final e in _extensions) e.config.id];
    final draggedId = ids[oldIndex];
    final List<String> nextIds;
    // 长按选中项整组拖动：选中项保持相对顺序整组插入落点。
    if (_selected.length > 1 && _selected.contains(draggedId)) {
      nextIds = insertSelectedGroup(ids, _selected, oldIndex, newIndex);
      if (nextIds.join() == ids.join()) return;
    } else {
      nextIds = List.of(ids);
      final moved = nextIds.removeAt(oldIndex);
      nextIds.insert(newIndex, moved);
    }
    final byId = {for (final e in _extensions) e.config.id: e};
    setState(() => _extensions = [for (final id in nextIds) byId[id]!]);
    await widget.store.reorder(nextIds);
  }

  /// 置顶/置底：选中项保持相对顺序整组移到列表最前/最后并持久化。
  Future<void> _moveSelectedToEdge({required bool top}) async {
    if (_selected.isEmpty || _busy) return;
    final selected = [
      for (final e in _extensions)
        if (_selected.contains(e.config.id)) e,
    ];
    final rest = [
      for (final e in _extensions)
        if (!_selected.contains(e.config.id)) e,
    ];
    final next = top ? [...selected, ...rest] : [...rest, ...selected];
    final count = selected.length;
    setState(() {
      _busy = true;
      _extensions = next;
      _selected.clear();
    });
    await widget.store.reorder([for (final e in next) e.config.id]);
    if (!mounted) return;
    setState(() => _busy = false);
    showMoliSnackBar(context, top ? '已置顶 $count 个扩展' : '已置底 $count 个扩展');
  }

  /// 导出对象：已选的按列表顺序；一个没选时导出全部。
  List<InstalledExtension> get _exportTargets => _selected.isEmpty
      ? _extensions
      : [
          for (final e in _extensions)
            if (_selected.contains(e.config.id)) e,
        ];

  Future<void> _showMoreMenu() async {
    final action = await showMoliSheet<String>(
      context: context,
      builder: (sheetContext) => MoliMenuSheet(
        title: '更多功能',
        items: [
          MoliMenuItem(
            key: const ValueKey('extension-export-link'),
            icon: Icons.link_rounded,
            label: '导出为网络链接',
            onTap: () => Navigator.pop(sheetContext, 'link'),
          ),
          MoliMenuItem(
            key: const ValueKey('extension-repository'),
            icon: Icons.storefront_outlined,
            label: '仓库订阅',
            onTap: () => Navigator.pop(sheetContext, 'repository'),
          ),
          MoliMenuItem(
            key: const ValueKey('extension-self-check'),
            icon: Icons.fact_check_outlined,
            label: '发布自检',
            onTap: () => Navigator.pop(sheetContext, 'selfCheck'),
          ),
          MoliMenuItem(
            key: const ValueKey('extension-lock-toggle'),
            icon: Icons.lock_outline_rounded,
            label: '锁定/解锁所选',
            onTap: () => Navigator.pop(sheetContext, 'lock'),
          ),
          MoliMenuItem(
            key: const ValueKey('extension-rollback'),
            icon: Icons.history_rounded,
            label: '回滚所选到更新前',
            onTap: () => Navigator.pop(sheetContext, 'rollback'),
          ),
          MoliMenuItem(
            key: const ValueKey('extension-export-js'),
            icon: Icons.javascript_rounded,
            label: '导出为 JS 文件',
            onTap: () => Navigator.pop(sheetContext, 'js'),
          ),
        ],
      ),
    );
    if (!mounted || action == null) return;
    if (action == 'link') {
      await _exportAsLink();
    } else if (action == 'repository') {
      await _showRepository();
    } else if (action == 'selfCheck') {
      await _showSelfCheck();
    } else if (action == 'lock') {
      await _toggleLockSelected();
    } else if (action == 'rollback') {
      await _rollbackSelected();
    } else {
      await _exportAsJsFile();
    }
  }

  Future<void> _toggleLockSelected() async {
    if (_selected.isEmpty) {
      showMoliSnackBar(context, '先勾选要锁定/解锁的扩展');
      return;
    }
    final selected = [
      for (final e in _extensions)
        if (_selected.contains(e.config.id)) e,
    ];
    final lock = selected.any((e) => !e.locked);
    await widget.store.setLockedMany(Set.of(_selected), lock);
    await _reload();
    if (mounted) {
      showMoliSnackBar(context, lock ? '已锁定所选扩展' : '已解锁所选扩展');
    }
  }

  Future<void> _rollbackSelected() async {
    if (_selected.isEmpty) {
      showMoliSnackBar(context, '先勾选要回滚的扩展');
      return;
    }
    var done = 0;
    for (final id in _selected) {
      if (await widget.store.rollbackExtension(id)) done++;
    }
    await _reload();
    if (mounted) showMoliSnackBar(context, '已回滚 $done 个扩展');
  }

  Future<void> _showSelfCheck() async {
    final targets = _exportTargets;
    final lines = <String>[];
    final seen = <String>{};
    for (final ext in targets) {
      final check = selfCheckExtensionScript(ext.script, config: ext.config);
      final dup = seen.add(ext.config.id) ? '' : '；id 与其它扩展重复';
      lines.add('「${ext.config.name}」${check.summary}$dup');
    }
    await showMoliDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('发布自检'),
        content: SingleChildScrollView(child: Text(lines.join('\n\n'))),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  }

  Future<void> _showRepository() async {
    final controller = TextEditingController();
    final urls = await widget.store.repositoryUrls();
    if (!mounted) return;
    final action = await showMoliDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('仓库订阅'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('填 repository.json 链接，检查可安装/可更新扩展。'),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey('extension-repository-url'),
              controller: controller,
              decoration: const InputDecoration(
                labelText: '仓库链接',
                hintText: 'https://.../repository.json',
              ),
            ),
            if (urls.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text('已订阅：\n${urls.join('\n')}'),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const ValueKey('extension-repository-check'),
            onPressed: () => Navigator.pop(ctx, controller.text.trim()),
            child: const Text('检查更新'),
          ),
        ],
      ),
    );
    final url = (action == null || action.isEmpty)
        ? (urls.isEmpty ? null : urls.first)
        : action;
    if (url == null || !mounted) return;
    try {
      await widget.store.addRepositoryUrl(url);
      final results = await widget.store.checkRepository(url);
      if (!mounted) return;
      final updatable = results.where((r) => r.hasUpdate).toList();
      final chosen = await showMoliDialog<int>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('仓库 ${results.length} 个扩展'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (var i = 0; i < results.length; i++)
                  ListTile(
                    dense: true,
                    title: Text(
                      '${results[i].entry.name} ${results[i].entry.version}'
                      '${results[i].entry.status == null ? '' : ' · ${results[i].entry.status}'}',
                    ),
                    subtitle: Text(
                      results[i].installed == null
                          ? '未安装，点按安装'
                          : results[i].hasUpdate
                          ? '可更新，点按更新'
                          : '已是最新',
                    ),
                    onTap: results[i].hasUpdate
                        ? () => Navigator.pop(ctx, i)
                        : null,
                  ),
                if (updatable.isEmpty) const Text('没有可安装或可更新的扩展'),
              ],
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
      if (chosen == null || !mounted) return;
      final entry = results[chosen].entry;
      await widget.store.importFromUrl(entry.downloadUrl);
      await _reload();
      if (mounted) showMoliSnackBar(context, '已安装「${entry.name}」');
    } catch (e) {
      if (mounted) showMoliSnackBar(context, '仓库检查失败：$e');
    }
  }

  Future<void> _exportAsJsFile() async {
    if (_exporting || _extensions.isEmpty) return;
    final payload = buildExtensionExport(_exportTargets);
    setState(() => _exporting = true);
    try {
      final message = await saveTextFile(
        context,
        fileName: payload.fileName,
        text: payload.script,
        mimeType: 'text/javascript',
      );
      if (mounted && message != null) showMoliSnackBar(context, message);
    } catch (e) {
      if (mounted) showMoliSnackBar(context, '导出失败：$e');
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  Future<void> _exportAsLink() async {
    if (_exporting || _extensions.isEmpty) return;
    final payload = buildExtensionExport(_exportTargets);
    // batch163: 导出可选指向；只有一个直接用，多个先选。
    final targets = await widget.store.exportTargets();
    if (!mounted) return;
    if (targets.isEmpty) {
      showMoliSnackBar(context, '没有直链规则，请先在设置「直链规则」里添加');
      return;
    }
    ExportTarget? target = targets.length == 1 ? targets.single : null;
    if (target == null) {
      target = await showMoliSheet<ExportTarget>(
        context: context,
        builder: (sheetContext) => MoliMenuSheet(
          title: '导出到',
          items: [
            for (final t in targets)
              MoliMenuItem(
                key: ValueKey('extension-export-target-${t.id}'),
                icon: Icons.cloud_upload_outlined,
                label: t.name,
                onTap: () => Navigator.pop(sheetContext, t),
              ),
          ],
        ),
      );
      if (!mounted || target == null) return;
    }
    final chosen = target;
    final confirmed = await showMoliDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('导出为网络链接'),
        content: Text(
          '将 ${payload.count} 个扩展上传到「${chosen.name}」，'
          '生成一个可直接导入的链接。拿到链接的人都能下载，'
          '请只发给可信的人。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const ValueKey('extension-export-link-confirm'),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('上传'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _exporting = true);
    try {
      final link = await uploadExtensionExport(payload, target: chosen);
      if (!mounted) return;
      var copied = false;
      await showMoliDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('网络链接已生成'),
          content: SelectableText(link),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('关闭'),
            ),
            FilledButton(
              key: const ValueKey('extension-export-link-copy'),
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: link));
                copied = true;
                if (ctx.mounted) Navigator.pop(ctx);
              },
              child: const Text('复制链接'),
            ),
          ],
        ),
      );
      if (mounted && copied) showMoliSnackBar(context, '链接已复制');
    } catch (e) {
      if (mounted) showMoliSnackBar(context, '导出失败：$e');
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  Widget _bottomBar(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final hasSelection = _selected.isNotEmpty;
    // 按钮大小与「我的管理」底栏完全一致（batch160）：四等分宽
    // （栏内宽减三个 7 间距再除四）、上下内边距 11、图标 16、
    // 图文间距 5、字号 13.5 粗体、胶囊底。动作比我的管理多，
    // 超出四项的横滑露出，下方常显滑动条（batch157）。
    Widget action({
      required Key key,
      required double width,
      required IconData icon,
      required String label,
      required VoidCallback? onPressed,
      bool primary = false,
    }) {
      final enabled = onPressed != null && !_busy && !_validating;
      final fg = primary
          ? scheme.onPrimary
          : enabled
          ? scheme.onSurface
          : scheme.onSurfaceVariant.withValues(alpha: 0.45);
      return SizedBox(
        width: width,
        child: Material(
          color: primary
              ? scheme.primary.withValues(alpha: enabled ? 1 : 0.4)
              : scheme.surfaceContainerHighest.withValues(alpha: 0.65),
          borderRadius: BorderRadius.circular(999),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            key: key,
            onTap: enabled ? onPressed : null,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 11),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(icon, size: 16, color: fg),
                    const SizedBox(width: 5),
                    Text(
                      label,
                      style: MoliType.sans(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                        color: fg,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Container(
      key: const ValueKey('extension-selection-bar'),
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow.withValues(alpha: 0.94),
        borderRadius: BorderRadius.circular(26),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.6)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.10),
            blurRadius: 24,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            _validating
                ? '校验中 $_validateDone / $_validateTotal 个…'
                : _selected.isEmpty
                ? '共 ${_extensions.length} 个扩展，点按选择'
                : '已选 ${_selected.length} / ${_extensions.length} 个',
            style: MoliType.sans(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 9),
          LayoutBuilder(
            builder: (context, constraints) {
              final width = (constraints.maxWidth - 7 * 3) / 4;
              return MoliHorizontalScroll(
                scrollKey: const ValueKey('extension-manage-actions-scroll'),
                barKey: const ValueKey('extension-manage-actions-scrollbar'),
                child: Row(
                  children: [
                    action(
                      key: const ValueKey('extension-multi-select-all'),
                      width: width,
                      icon: Icons.select_all_rounded,
                      label: '选择全部',
                      onPressed: _extensions.isEmpty ? null : _selectAll,
                    ),
                    const SizedBox(width: 7),
                    action(
                      key: const ValueKey('extension-multi-validate'),
                      width: width,
                      icon: Icons.fact_check_outlined,
                      label: _validating ? '校验中' : '校验',
                      onPressed: _extensions.isEmpty || _validating
                          ? null
                          : _validateSelected,
                    ),
                    const SizedBox(width: 7),
                    action(
                      key: const ValueKey('extension-multi-update'),
                      width: width,
                      icon: Icons.system_update_alt_rounded,
                      label: _updating ? '更新中' : '更新',
                      onPressed: _extensions.isEmpty || _updating || _validating
                          ? null
                          : _updateSelected,
                    ),
                    const SizedBox(width: 7),
                    action(
                      key: const ValueKey('extension-multi-move-group'),
                      width: width,
                      icon: Icons.drive_file_move_outline,
                      label: '移动分组',
                      onPressed: hasSelection ? _moveSelectedToGroup : null,
                    ),
                    const SizedBox(width: 7),
                    action(
                      key: const ValueKey('extension-multi-delete'),
                      width: width,
                      icon: Icons.delete_outline_rounded,
                      label: '删除',
                      primary: true,
                      onPressed: hasSelection ? _deleteSelected : null,
                    ),
                    const SizedBox(width: 7),
                    action(
                      key: const ValueKey('extension-multi-enable'),
                      width: width,
                      icon: Icons.play_circle_outline_rounded,
                      label: '启用',
                      onPressed: hasSelection
                          ? () => _applyEnabled(true)
                          : null,
                    ),
                    const SizedBox(width: 7),
                    action(
                      key: const ValueKey('extension-multi-disable'),
                      width: width,
                      icon: Icons.pause_circle_outline_rounded,
                      label: '停用',
                      onPressed: hasSelection
                          ? () => _applyEnabled(false)
                          : null,
                    ),
                    const SizedBox(width: 7),
                    action(
                      key: const ValueKey('extension-multi-pin-top'),
                      width: width,
                      icon: Icons.vertical_align_top_rounded,
                      label: '置顶',
                      onPressed: hasSelection
                          ? () => _moveSelectedToEdge(top: true)
                          : null,
                    ),
                    const SizedBox(width: 7),
                    action(
                      key: const ValueKey('extension-multi-pin-bottom'),
                      width: width,
                      icon: Icons.vertical_align_bottom_rounded,
                      label: '置底',
                      onPressed: hasSelection
                          ? () => _moveSelectedToEdge(top: false)
                          : null,
                    ),
                  ],
                ),
              );
            },
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return MoliFloatingScaffold(
      title: widget.plusOnly ? '扩展+管理' : '扩展管理',
      trailing: [
        MoliFloatingButton(
          key: const ValueKey('extension-manage-more'),
          icon: Icons.more_vert_rounded,
          tooltip: '更多功能',
          onPressed: _extensions.isEmpty || _exporting ? null : _showMoreMenu,
        ),
      ],
      bottomBar: _bottomBar(context),
      body: _loading
          ? const Center(child: MoliSpinner())
          : _error != null
          ? _ErrorState(message: _error!, onRetry: _reload)
          : _extensions.isEmpty
          ? Center(
              child: Text(
                '还没有扩展',
                style: MoliType.serif(
                  fontSize: 17,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            )
          : ReorderableListView.builder(
              padding: EdgeInsets.fromLTRB(
                18,
                MoliFloatingScaffold.topPadding(context) + 6,
                18,
                MoliFloatingScaffold.bottomPadding(context, hasBar: true),
              ),
              buildDefaultDragHandles: false,
              itemCount: _extensions.length,
              onReorderItem: _onReorder,
              onReorderStart: (index) =>
                  setState(() => _draggingId = _extensions[index].config.id),
              onReorderEnd: (_) => setState(() => _draggingId = null),
              proxyDecorator: (child, index, animation) {
                final draggedId = index >= 0 && index < _extensions.length
                    ? _extensions[index].config.id
                    : null;
                if (_selected.length > 1 &&
                    draggedId != null &&
                    _selected.contains(draggedId)) {
                  final names = [
                    for (final e in _extensions)
                      if (_selected.contains(e.config.id)) e.config.name,
                  ];
                  return Material(
                    elevation: 8,
                    color: scheme.primaryContainer,
                    shadowColor: scheme.shadow.withValues(alpha: 0.3),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '已选 ${names.length} 个',
                            style: TextStyle(
                              fontWeight: FontWeight.w700,
                              color: scheme.onPrimaryContainer,
                            ),
                          ),
                          const SizedBox(height: 6),
                          for (final name in names)
                            Text(
                              name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: scheme.onPrimaryContainer,
                              ),
                            ),
                        ],
                      ),
                    ),
                  );
                }
                return Material(
                  elevation: 6,
                  color: Colors.transparent,
                  shadowColor: scheme.shadow.withValues(alpha: 0.25),
                  child: child,
                );
              },
              itemBuilder: (context, index) {
                final ext = _extensions[index];
                final config = ext.config;
                final selected = _selected.contains(config.id);
                final groupName = _groups
                    .where((e) => e.id == _members[config.id])
                    .map((e) => e.name)
                    .firstOrNull;
                final dimmed =
                    _draggingId != null &&
                    _selected.length > 1 &&
                    selected &&
                    config.id != _draggingId;
                Widget row = Material(
                  color: selected
                      ? scheme.primaryContainer.withValues(alpha: 0.55)
                      : scheme.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(18),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    key: ValueKey('extension-manage-${config.id}'),
                    onTap: () => _toggle(config.id),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(10, 8, 4, 8),
                      child: Row(
                        children: [
                          Checkbox(
                            key: ValueKey('extension-check-${config.id}'),
                            value: selected,
                            onChanged: (_) => _toggle(config.id),
                          ),
                          CircleAvatar(
                            backgroundColor: scheme.surfaceContainerHighest,
                            child: Text(
                              (config.icon != null &&
                                      config.icon!.isNotEmpty &&
                                      config.icon!.length <= 2)
                                  ? config.icon!
                                  : config.name.characters.first,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                SingleChildScrollView(
                                  scrollDirection: Axis.horizontal,
                                  child: Text(
                                    config.name,
                                    maxLines: 1,
                                    softWrap: false,
                                    style: MoliType.sans(
                                      fontSize: 15.5,
                                      fontWeight: FontWeight.w700,
                                      color: scheme.onSurface,
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 3),
                                SingleChildScrollView(
                                  scrollDirection: Axis.horizontal,
                                  child: Text.rich(
                                    TextSpan(
                                      children: [
                                        TextSpan(
                                          text:
                                              '${_extensionTypeLabel(config.type)} · '
                                              '${ext.enabled ? '已启用' : '已停用'}'
                                              '${ext.locked ? ' · 已锁定' : ''}'
                                              '${groupName == null ? '' : ' · $groupName'}',
                                        ),
                                        if (_validatingIds.contains(config.id))
                                          const TextSpan(text: ' 校验中')
                                        else if (_validation[config.id]
                                            case final result?)
                                          TextSpan(
                                            text:
                                                ' ${result.failureLabel == null ? '' : '[${result.failureLabel}] '}${result.message}',
                                            style: TextStyle(
                                              color: result.ok
                                                  ? const Color(0xFF1E9E50)
                                                  : const Color(0xFFD92D20),
                                            ),
                                          ),
                                      ],
                                    ),
                                    maxLines: 1,
                                    softWrap: false,
                                    style: MoliType.sans(
                                      fontSize: 12,
                                      color: scheme.onSurfaceVariant,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (_validatingIds.contains(config.id))
                            const Padding(
                              padding: EdgeInsets.only(left: 8),
                              child: MoliSpinner(size: 18, strokeWidth: 2.5),
                            )
                          else if (_validation[config.id] case final result?)
                            GestureDetector(
                              onTap: () async {
                                await Navigator.of(context).push(
                                  MoliPageRoute<void>(
                                    builder: (_) => ExtensionDebugPage(
                                      extension: ext,
                                      store: widget.store,
                                    ),
                                  ),
                                );
                                await _reload();
                              },
                              child: Container(
                                key: ValueKey(
                                  'extension-validation-${config.id}',
                                ),
                                margin: const EdgeInsets.only(left: 8),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 3,
                                ),
                                decoration: BoxDecoration(
                                  color: result.ok
                                      ? const Color(0xFF1E9E50)
                                            .withValues(alpha: 0.14)
                                      : const Color(0xFFD92D20)
                                            .withValues(alpha: 0.12),
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      result.ok
                                          ? Icons.check_circle_rounded
                                          : Icons.error_rounded,
                                      size: 14,
                                      color: result.ok
                                          ? const Color(0xFF1E9E50)
                                          : const Color(0xFFD92D20),
                                    ),
                                    const SizedBox(width: 3),
                                    Text(
                                      result.ok ? '正常' : '失效',
                                      style: MoliType.sans(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w700,
                                        color: result.ok
                                            ? const Color(0xFF1E9E50)
                                            : const Color(0xFFD92D20),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ReorderableDragStartListener(
                            index: index,
                            child: Padding(
                              key: ValueKey(
                                'extension-manage-drag-${config.id}',
                              ),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 10,
                              ),
                              child: Icon(
                                Icons.drag_handle_rounded,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
                if (dimmed) row = Opacity(opacity: 0.35, child: row);
                // 选中项长按起拖整组移动（同旧多选）；未选中不拖。
                if (selected) {
                  row = ReorderableDelayedDragStartListener(
                    index: index,
                    child: row,
                  );
                }
                return Padding(
                  key: ValueKey('extension-manage-row-${config.id}'),
                  padding: const EdgeInsets.only(bottom: 10),
                  child: row,
                );
              },
            ),
    );
  }
}

/// 扩展长按菜单：调试日志 / 删除。
Future<void> showExtensionMenu(
  BuildContext context,
  ExtensionStore store,
  InstalledExtension ext,
  Future<void> Function() onChanged,
) async {
  final action = await showMoliSheet<String>(
    context: context,
    builder: (ctx) => MoliMenuSheet(
      title: ext.config.name,
      items: [
        MoliMenuItem(
          icon: Icons.terminal_outlined,
          label: '调试日志',
          onTap: () => Navigator.pop(ctx, 'log'),
        ),
        MoliMenuItem(
          icon: Icons.delete_outline,
          label: '删除扩展',
          onTap: () => Navigator.pop(ctx, 'delete'),
        ),
      ],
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

  /// 当前导入来源（link/paste/file），按钮进度只显在该按钮上。
  String? _busySource;
  int _doneCount = 0;
  int _totalCount = 0;

  /// 原位导入结果：逐条 pending → 成功/失败，成功不自动返回，
  /// 用户自己返回（返回带 true 刷新扩展列表）。
  String? _resultSource;
  List<
    ({String label, InstalledExtension? extension, Object? error, bool pending})
  >
  _results = const [];
  bool _importedAny = false;

  ExtensionStore get _store => _storeOf(context);

  @override
  void dispose() {
    _linkController.dispose();
    _pasteController.dispose();
    super.dispose();
  }

  void _leave() {
    if (_busy) return;
    Navigator.of(context).pop(_importedAny ? true : null);
  }

  void _begin(String source, List<String> labels) {
    setState(() {
      _busy = true;
      _busySource = source;
      _doneCount = 0;
      _totalCount = labels.length;
      _resultSource = source;
      _results = [
        for (final label in labels)
          (label: label, extension: null, error: null, pending: true),
      ];
    });
  }

  void _finishOne(int index, InstalledExtension? extension, Object? error) {
    _finishMany(index, extension == null ? const [] : [extension], error);
  }

  /// 一条来源装好多个扩展（合集链接/文件）时展开成逐条结果，
  /// 计数按扩展个数走，不再显示「成功 1/1」像只导入一个
  /// （batch165）。
  void _finishMany(
    int index,
    List<InstalledExtension> extensions,
    Object? error,
  ) {
    if (!mounted) return;
    setState(() {
      final label = _results[index].label;
      _results = [
        for (var i = 0; i < _results.length; i++)
          if (i != index)
            _results[i]
          else if (extensions.isEmpty)
            (label: label, extension: null, error: error, pending: false)
          else
            for (final ext in extensions)
              (label: label, extension: ext, error: null, pending: false),
      ];
      _doneCount += extensions.isEmpty ? 1 : extensions.length;
      _totalCount = _results.length;
      if (extensions.isNotEmpty) _importedAny = true;
    });
  }

  /// 勾选框取消导入的那条来源：撤掉 pending 行，不计成功失败。
  void _removeResult(int index) {
    if (!mounted) return;
    setState(() {
      _results = [
        for (var i = 0; i < _results.length; i++)
          if (i != index) _results[i],
      ];
      _totalCount = _results.length;
    });
  }

  void _end() {
    if (!mounted) return;
    setState(() {
      _busy = false;
      _busySource = null;
    });
  }

  /// 单个导入（文件/单链接/粘贴代码）：按钮显进度不灰，
  /// 成功/失败原位显示，不自动返回。
  Future<void> _doImport(
    String source,
    String label,
    Future<List<InstalledExtension>> Function() action,
  ) async {
    if (_busy) return;
    // 点击导入先收键盘（batch208，各导入入口一致）。
    FocusManager.instance.primaryFocus?.unfocus();
    _begin(source, [label]);
    try {
      final exts = await action();
      _finishMany(0, exts, null);
    } catch (e) {
      _finishOne(0, null, e);
    } finally {
      _end();
    }
  }

  /// 应用内导入（文件/粘贴代码）与第三方打开一致（batch228）：
  /// 单个与合集都先出勾选框（同 id 无更新默认不勾、有更新勾选
  /// 并标「更新」，batch256），只导入勾选的，结果计数按所选个数。
  Future<void> _confirmAndImportScript(
    String source,
    String label,
    String script,
  ) async {
    if (_busy) return;
    FocusManager.instance.primaryFocus?.unfocus();
    final ({List<String> scripts, List<ExtensionConfig> configs}) decoded;
    try {
      decoded = await decodeAndExtractExtensions(script);
    } catch (e) {
      _begin(source, [label]);
      _finishOne(0, null, e);
      _end();
      return;
    }
    if (!mounted) return;
    final installed = await _store.list();
    if (!mounted) return;
    final selected = await showExtensionImportSelectDialog(
      context,
      configs: decoded.configs,
      scripts: decoded.scripts,
      installed: installed,
    );
    if (selected == null || selected.isEmpty || !mounted) return;
    await _doImport(
      source,
      label,
      () => importSelectedExtensionScripts(_store, decoded.scripts, selected),
    );
  }

  /// 链接依次导入：逐条拉取后出勾选框（单个/合集一致，
  /// 同 id 无更新默认不勾、有更新勾选并标「更新」），
  /// 只导入勾选的；取消勾选框撤掉该条。
  /// 逐条原位进度与成功/失败，用户自己返回。
  Future<void> _doImportLinks(String source, List<String> urls) async {
    if (_busy || urls.isEmpty) return;
    FocusManager.instance.primaryFocus?.unfocus();
    _begin(source, urls);
    // 合集展开成多行/取消撤行后，后续链接的行号整体移动。
    var rowShift = 0;
    try {
      for (var i = 0; i < urls.length; i++) {
        final row = i + rowShift;
        try {
          final script = await _store.fetchExtensionScript(urls[i]);
          final decoded = await decodeAndExtractExtensions(script);
          if (!mounted) return;
          // 逐条现取已装列表：前一条刚导入的同 id 也参与对照。
          final installedBefore = await _store.list();
          if (!mounted) return;
          final selected = await showExtensionImportSelectDialog(
            context,
            configs: decoded.configs,
            scripts: decoded.scripts,
            installed: installedBefore,
          );
          if (!mounted) return;
          if (selected == null || selected.isEmpty) {
            _removeResult(row);
            rowShift -= 1;
            continue;
          }
          final installed = await importSelectedExtensionScripts(
            _store,
            decoded.scripts,
            selected,
          );
          _finishMany(row, installed, null);
          rowShift += installed.length - 1;
        } catch (e) {
          _finishMany(row, const [], e);
        }
      }
    } finally {
      _end();
    }
  }

  Future<void> _importFromFile() async {
    if (_busy) return;
    FocusManager.instance.primaryFocus?.unfocus();
    final file = await openFile(
      acceptedTypeGroups: const [extensionPickerGroup],
    );
    if (file == null) return;
    // Picker shows every file (Android MIME filtering hid .js files
    // and made folders look empty); validate the extension here.
    final lower = file.name.toLowerCase();
    if (!lower.endsWith('.js') &&
        !lower.endsWith('.mjs') &&
        !lower.endsWith('.javascript') &&
        !lower.endsWith('.txt')) {
      if (!mounted) return;
      setState(() {
        _resultSource = 'file';
        _results = [
          (
            label: file.name,
            extension: null,
            error: '请选择 .js 扩展文件（${file.name} 不是）',
            pending: false,
          ),
        ];
      });
      return;
    }
    final script = await file.readAsString();
    await _confirmAndImportScript('file', file.name, script);
  }

  /// 确认按钮：导入中显光圈+进度且不灰（onPressed 非空保色，
  /// 点击由 _busy 守卫忽略）。
  Widget _confirmButton(String source, VoidCallback onTap) {
    final active = _busy && _busySource == source;
    return FilledButton.tonal(
      key: ValueKey('extension-import-confirm-$source'),
      onPressed: _busy ? () {} : onTap,
      child: active
          ? Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(
                  width: 18,
                  height: 18,
                  child: MoliSpinner(size: 18, strokeWidth: 2),
                ),
                const SizedBox(width: 8),
                Text(_totalCount > 1 ? '导入中 $_doneCount/$_totalCount' : '导入中…'),
              ],
            )
          : const Text('确认导入'),
    );
  }

  /// 原位结果列表：pending 转圈，成功绿勾+扩展名，失败红叉+原因；
  /// 完成行淡入上移。
  Widget _resultsSection(String source) {
    if (_resultSource != source || _results.isEmpty) {
      return const SizedBox.shrink();
    }
    final scheme = Theme.of(context).colorScheme;
    final okCount = _results.where((r) => r.extension != null).length;
    return Padding(
      padding: const EdgeInsets.only(top: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            _busy
                ? '导入中 $_doneCount/${_results.length}'
                : '导入完成：成功 $okCount / ${_results.length}',
            style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 8),
          for (var i = 0; i < _results.length; i++)
            TweenAnimationBuilder<double>(
              key: ValueKey(
                'extension-import-result-$source-$i-${_results[i].pending}',
              ),
              // pending 行立即可见，完成行淡入上移。
              tween: Tween(begin: _results[i].pending ? 1 : 0, end: 1),
              duration: Duration(milliseconds: _results[i].pending ? 0 : 300),
              curve: Curves.easeOutCubic,
              builder: (context, t, child) => Opacity(
                opacity: t,
                child: Transform.translate(
                  offset: Offset(0, 8 * (1 - t)),
                  child: child,
                ),
              ),
              child: Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (_results[i].pending)
                      const SizedBox(
                        width: 20,
                        height: 20,
                        child: MoliSpinner(size: 18, strokeWidth: 2),
                      )
                    else
                      Icon(
                        _results[i].extension != null
                            ? Icons.check_circle_rounded
                            : Icons.error_rounded,
                        size: 20,
                        color: _results[i].extension != null
                            ? scheme.primary
                            : scheme.error,
                      ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _results[i].pending
                            ? '导入中…\n${_results[i].label}'
                            : _results[i].extension != null
                            ? '导入成功（${_results[i].extension!.config.plus ? '扩展+' : '扩展'}）「${_results[i].extension!.config.name}」\n${_results[i].label}'
                            : '导入失败：${_results[i].error}\n${_results[i].label}',
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _leave();
      },
      child: MoliFloatingScaffold(
        title: '导入 JS 扩展',
        onBack: _leave,
        body: ListView(
          padding: EdgeInsets.fromLTRB(
            18,
            MoliFloatingScaffold.topPadding(context),
            18,
            MoliFloatingScaffold.bottomPadding(context),
          ),
          children: [
            Card(
              child: ListTile(
                leading: const Icon(Icons.file_open_outlined),
                title: const Text('从文件导入 .js', textAlign: TextAlign.center),
                trailing: _busy && _busySource == 'file'
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: MoliSpinner(size: 18, strokeWidth: 2),
                      )
                    : const Icon(Icons.chevron_right_rounded),
                onTap: _busy ? () {} : _importFromFile,
              ),
            ),
            _resultsSection('file'),
            const SizedBox(height: 20),
            Text(
              '从链接导入',
              style: MoliType.serif(fontSize: 16, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 8),
            TextField(
              key: const ValueKey('extension-import-link'),
              controller: _linkController,
              minLines: 4,
              maxLines: null,
              scrollPhysics: const NeverScrollableScrollPhysics(),
              decoration: const InputDecoration(
                hintText: '每行一个链接，可导入多个\nhttps://…/extension.js',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 10),
            _confirmButton('link', () {
              final urls = ExtensionStore.parseImportLinks(
                _linkController.text,
              );
              if (urls.isEmpty) return;
              _doImportLinks('link', urls);
            }),
            _resultsSection('link'),
            const SizedBox(height: 24),
            Text(
              '粘贴代码导入',
              style: MoliType.serif(fontSize: 16, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 8),
            TextField(
              key: const ValueKey('extension-import-paste'),
              controller: _pasteController,
              minLines: 8,
              maxLines: null,
              scrollPhysics: const NeverScrollableScrollPhysics(),
              decoration: const InputDecoration(
                hintText: 'var config = {...}\n或每行一个链接，可导入多个',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 10),
            _confirmButton('paste', () {
              final text = _pasteController.text.trim();
              if (text.isEmpty) return;
              // 粘贴全是链接（每行一个）按链接逐个导入，
              // 否则按扩展代码导入。
              if (ExtensionStore.isLinkList(text)) {
                _doImportLinks('paste', ExtensionStore.parseImportLinks(text));
              } else {
                _confirmAndImportScript('paste', '粘贴代码', text);
              }
            }),
            _resultsSection('paste'),
          ],
        ),
      ),
    );
  }
}

/// 导入在线音视频：单入口填链接，自动识别音频/视频落书架，
/// 成功返回结果由导入抽屉直接打开对应播放器。
class OnlineMediaImportPage extends StatefulWidget {
  const OnlineMediaImportPage({super.key});
  @override
  State<OnlineMediaImportPage> createState() => _OnlineMediaImportPageState();
}

class _OnlineMediaImportPageState extends State<OnlineMediaImportPage> {
  final _linkController = TextEditingController();
  final _titleController = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _linkController.dispose();
    _titleController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    FocusManager.instance.primaryFocus?.unfocus();
    final url = _linkController.text.trim();
    if (url.isEmpty) {
      setState(() => _error = '请输入链接');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final controller = context.read<LibraryController>();
      final result = await importOnlineMedia(
        controller.repository,
        url,
        title: _titleController.text,
      );
      if (!mounted) return;
      Navigator.of(context).pop(result);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = '导入失败：$e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return MoliFloatingScaffold(
      title: '导入在线音视频',
      onBack: () => Navigator.of(context).pop(),
      body: ListView(
        padding: EdgeInsets.fromLTRB(
          18,
          MoliFloatingScaffold.topPadding(context),
          18,
          MoliFloatingScaffold.bottomPadding(context),
        ),
        children: [
          Text(
            '音视频链接',
            style: MoliType.serif(fontSize: 16, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 8),
          TextField(
            key: const ValueKey('online-media-link'),
            controller: _linkController,
            minLines: 3,
            maxLines: null,
            scrollPhysics: const NeverScrollableScrollPhysics(),
            keyboardType: TextInputType.url,
            decoration: const InputDecoration(
              hintText: 'https://…/movie.mp4 或播放网页链接\n自动识别音频/视频',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 16),
          Text(
            '标题（可选）',
            style: MoliType.serif(fontSize: 16, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 8),
          TextField(
            key: const ValueKey('online-media-title'),
            controller: _titleController,
            decoration: const InputDecoration(
              hintText: '不填按链接文件名',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 14),
          FilledButton.tonal(
            key: const ValueKey('online-media-confirm'),
            onPressed: _busy ? () {} : _submit,
            child: _busy
                ? const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(
                        width: 18,
                        height: 18,
                        child: MoliSpinner(size: 18, strokeWidth: 2),
                      ),
                      SizedBox(width: 8),
                      Text('识别导入中…'),
                    ],
                  )
                : const Text('确认导入'),
          ),
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(
              _error!,
              key: const ValueKey('online-media-error'),
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ],
        ],
      ),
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
                child: ExtensionCoverImage(
                  url: item.cover,
                  decrypt:
                      item.coverDecrypt ??
                      entry.primary.extension.config.imageDecrypt,
                  // 44×60 显示位按 3x 限解码，免原图全尺寸解码掉帧/占内存。
                  cacheWidth: 132,
                  cacheHeight: 180,
                  fallback: ColoredBox(
                    color: Theme.of(context)
                        .colorScheme
                        .surfaceContainerHighest,
                    child: Icon(
                      Icons.menu_book_outlined,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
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
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => SingleChildScrollView(
      // 长错误（带 JS stack）可滚动，不溢出顶掉重试按钮（batch123）。
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: constraints.maxHeight),
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Icon(Icons.error_outline, size: 44),
              const SizedBox(height: 12),
              Text(message, textAlign: TextAlign.center),
              const SizedBox(height: 16),
              FilledButton(onPressed: onRetry, child: const Text('重试')),
            ],
          ),
        ),
      ),
    ),
  );
}

class ExtensionItemTile extends StatelessWidget {
  const ExtensionItemTile({
    super.key,
    required this.item,
    required this.onTap,
    this.onLongPress,
  });
  final ExtensionItem item;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: ListTile(
        leading: SizedBox(
          width: 44,
          height: 60,
          child: ExtensionCoverImage(
            url: item.cover,
            decrypt: item.coverDecrypt,
            cacheWidth: 132,
            cacheHeight: 180,
            fallback: ColoredBox(
              color: Theme.of(context).colorScheme.surfaceContainerHighest,
              child: Icon(
                Icons.menu_book_outlined,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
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
        onLongPress: onLongPress,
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
              child: MoliSpinner(size: 20, strokeWidth: 2),
            )
          : Text(hasMore ? '' : '没有更多了'),
    ),
  );
}

bool nearScrollBottom(ScrollController c) =>
    c.hasClients && c.position.pixels >= c.position.maxScrollExtent - 320;

/// 分类胶囊已选路径一行（batch213）：只显所选标签
/// 「短剧·最新·男频·重生」——分类路径段 + 筛选已选值标签，
/// 不显分级/字段标题（如「频道」「题材」），不显「发现」
/// 外层分组；与路径段重复的已选标签不重复拼。
String extensionCategoryPathLabel({
  required String path,
  required List<ExtensionPanelField> fields,
  required Map<String, dynamic> values,
}) {
  final segments = <String>[
    for (final s in path.split('·'))
      if (s.trim().isNotEmpty) s.trim(),
  ];
  // 每级显所选值、全级齐（batch217）：无值取字段默认/首项
  // （如题材默认「全部题材」也要显）；值可为 option value
  // 或 label 本身。
  List<String> labelsOf(ExtensionPanelField field) {
    var raw = values[field.id];
    if (raw == null || '$raw'.isEmpty || (raw is List && raw.isEmpty)) {
      raw = field.initialValue;
    }
    final selected = raw is List
        ? [for (final e in raw) '$e']
        : (raw == null || '$raw'.isEmpty ? const <String>[] : ['$raw']);
    // 默认项 value 为空（如「全部题材」id:'')也要显该级。
    if (selected.isEmpty && !field.isMulti && field.options.isNotEmpty) {
      return [field.options.first.label.trim()];
    }
    return [
      for (final value in selected)
        for (final option in field.options)
          if ((option.value == value || option.label == value) &&
              option.label.trim().isNotEmpty)
            option.label.trim(),
    ];
  }

  final selectFields = [
    for (final f in fields)
      if (f.isSelect || f.isDropdown) f,
  ];
  final consumed = <ExtensionPanelField>{};
  // 路径段是分级标题（如「类型」）时原位换成该级所选值
  // （如「短剧」），不显标题、顺序不变。
  for (var i = 0; i < segments.length; i++) {
    for (final field in selectFields) {
      if (consumed.contains(field) || field.title.trim() != segments[i]) {
        continue;
      }
      final labels = labelsOf(field);
      if (labels.isEmpty) break;
      segments[i] = labels.first;
      consumed.add(field);
      break;
    }
  }
  final picked = <String>[];
  for (final field in selectFields) {
    if (consumed.contains(field)) continue;
    for (final label in labelsOf(field)) {
      if (!segments.contains(label) && !picked.contains(label)) {
        picked.add(label);
      }
    }
  }
  // 「发现」只是外层分组名：有其它段/已选标签时不显示。
  if (segments.length + picked.length > 1) {
    segments.removeWhere((s) => s == '发现');
  }
  return [...segments, ...picked].join('·');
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

  /// 上拉加载下一页中（batch213）：与切分类/刷新共用 _loading
  /// 时顶部悬浮圈与底部页脚圈同显（往下滑动加载上下都有圈）。
  /// 分开标记：上拉只显底部页脚圈，切分类/刷新只显顶部一处。
  bool _loadingMore = false;

  /// 下拉刷新中：刷新指示器已在顶部显示，顶部悬浮圈不再叠加。
  bool _refreshing = false;

  /// 代次守卫：快速切分类/筛选时旧请求结果直接丢弃，不串页。
  int _loadGeneration = 0;
  String? _error;
  int _page = 1;
  bool _hasMore = true;
  final _scrollController = ScrollController();

  /// 顶部名字药丸横滑（batch213）：长名左右滑动看全，
  /// 同其它页标题药丸，不省略号截断。
  final _titleScrollController = ScrollController();

  /// 发现页搜索输入（batch174）：输入关键词回车跳单扩展搜索页。
  final _discoverSearchController = TextEditingController();
  ({ExtensionCategory category, String path})? _selected;

  /// 聚合子源选择：'' = 全部聚合，其余为子源 id（持久化）。
  String _sourceId = '';

  /// 当前分类筛选字段（声明或 getFilters 动态）与已选值；
  /// 值按扩展+分类持久化，explore 原样收到 filters 对象。
  List<ExtensionPanelField> _filterFields = const [];
  Map<String, dynamic> _filterValues = const {};
  String? _filtersForCategory;
  ({bool loggedIn, String? username})? _loginStatus;

  /// 滚动中关边缘模糊带 blur（只留 tint），与 MoliFloatingScaffold
  /// 同一门控。
  final _scrolling = ValueNotifier<bool>(false);

  /// 列表离开顶部后显示一键回顶钮，回到顶部隐藏。
  final _showBackToTop = ValueNotifier<bool>(false);

  ExtensionStore get _store => _storeOf(context);
  InstalledExtension get ext => widget.extension;

  /// 叶子分类只算一次：旧 getter 每次 build 都递归展开全部
  /// 分类并拼路径（光遇 781 个），抽屉打开/页面滚动都重复付费。
  late final List<({ExtensionCategory category, String path})> _leaves = [
    for (final c in ext.config.categories) ...c.leaves,
  ];

  /// 当前子源下可见的分类：切听书/漫画/短剧只显该子源分类，
  /// 不再顶着小说分类名去 explore 出空列表。
  List<({ExtensionCategory category, String path})> get _visibleLeaves => [
    for (final leaf in _leaves)
      if (ext.config.categoryVisibleForSource(
        leaf.category,
        leaf.path,
        _sourceId,
      ))
        leaf,
  ];

  /// 选中分类对齐当前子源：当前分类不属于该子源时换成该子源
  /// 第一个分类；该子源无分类时清空（走 search 空词列表）。
  void _alignSelectedToSource() {
    final visible = _visibleLeaves;
    final selected = _selected;
    if (selected != null &&
        visible.any(
          (leaf) =>
              leaf.category.id == selected.category.id &&
              leaf.path == selected.path,
        )) {
      return;
    }
    _selected = pickDefaultCategoryLeaf(visible, ext.config.defaultCategory);
    _filtersForCategory = null;
    _filterFields = const [];
    _filterValues = const {};
  }

  @override
  void initState() {
    super.initState();
    _selected = pickDefaultCategoryLeaf(_leaves, ext.config.defaultCategory);
    _scrollController.addListener(_onScroll);
    // 重活等入场转场播完：红果等大扩展 explore/search 会
    // ensureLoaded 同步解析上百 KB JS，压在 250ms 转场期
    // 冻住动画（进扩展列表掉帧没动画，同详情页根因）。
    // 先加载圈入场，转场后再加载列表与登录态。
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await waitForRouteTransition(context);
      if (!mounted) return;
      _sourceId = await _store.selectedSource(ext);
      if (!mounted) return;
      // 持久化子源可能是听书/漫画/短剧：默认分类先对齐该子源，
      // 否则首屏仍是小说分类名 + 空列表。
      setState(_alignSelectedToSource);
      _store.emitEventLater(ext, 'extension.open', {});
      _store.emitEventLater(ext, 'discover.open', {
        'categoryId': _selected?.category.id,
        'sourceId': _sourceId,
      });
      unawaited(_load(reset: true));
      unawaited(_refreshLoginStatus());
    });
  }

  @override
  void dispose() {
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _titleScrollController.dispose();
    _discoverSearchController.dispose();
    _scrolling.dispose();
    _showBackToTop.dispose();
    super.dispose();
  }

  void _onScroll() {
    final show = _scrollController.hasClients && _scrollController.offset > 320;
    if (_showBackToTop.value != show) _showBackToTop.value = show;
    if (_loading || !_hasMore) return;
    if (nearScrollBottom(_scrollController)) {
      _page++;
      _load(reset: false);
    }
  }

  bool _onScrollNotification(ScrollNotification n) {
    if (n is ScrollUpdateNotification && n.metrics.axis == Axis.vertical) {
      if (!_scrolling.value) _scrolling.value = true;
    } else if (n is ScrollEndNotification) {
      if (_scrolling.value) _scrolling.value = false;
    }
    return false;
  }

  Future<void> _load({required bool reset}) async {
    final generation = ++_loadGeneration;
    final page = reset ? 1 : _page;
    if (reset) {
      _page = 1;
      _hasMore = true;
    }
    // 切换分类/刷新不清空旧列表（batch211）：清空会让列表
    // 高度塌到加载槽、滚动位置被钳制上下跳（one 页上下闪）。
    // 旧列表原位保留，顶部悬浮小光圈指示加载，新数据到了
    // 原位替换；只有首次进入（无旧列表）才整页加载圈。
    setState(() {
      _loading = true;
      _loadingMore = !reset;
      _error = null;
    });
    try {
      final selected = _selected;
      if (reset && selected != null) {
        await _resolveFilters(selected.category.id);
        if (!mounted || generation != _loadGeneration) return;
      }
      final items = selected == null
          ? await _store.search(ext, '', page, sourceId: _sourceId)
          : await _store.explore(
              ext,
              selected.category.id,
              _filterValues,
              page,
              sourceId: _sourceId,
            );
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _items = reset ? items : [..._items, ...items];
        _hasMore = items.isNotEmpty;
        _loading = false;
        _loadingMore = false;
      });
    } catch (e) {
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _loading = false;
        _loadingMore = false;
        _error = '$e';
      });
    }
  }

  bool get _hasLogin {
    final login = ext.config.login;
    return login != null && login.isNotEmpty;
  }

  /// 解析某分类筛选（不改页面状态）：已保存值 + 声明默认值打底，
  /// getFilters 动态字段覆盖；动态失败回退声明不阻断。
  Future<({List<ExtensionPanelField> fields, Map<String, dynamic> values})>
  _resolveFiltersFor(String categoryId) async {
    final declared = _store.declaredFilters(ext, categoryId);
    final values = {
      ...ExtensionPanelField.defaultValues(declared),
      ...await _store.savedFilterValues(ext, categoryId),
    };
    var fields = declared;
    try {
      fields = await _store.getFilters(ext, categoryId, values);
    } catch (_) {
      fields = declared;
    }
    return (
      fields: fields,
      // 无筛选字段时保留带入值（如首页下拉值），explore 仍收到。
      values: fields.isEmpty
          ? values
          : ExtensionPanelField.reconcile(fields, values),
    );
  }

  /// 解析当前分类筛选并落到页面状态。
  Future<void> _resolveFilters(String categoryId) async {
    if (_filtersForCategory == categoryId) return;
    final resolved = await _resolveFiltersFor(categoryId);
    if (!mounted) return;
    setState(() {
      _filterFields = resolved.fields;
      _filterValues = resolved.values;
      _filtersForCategory = categoryId;
    });
  }

  /// 任一分类或全局声明了筛选字段（动态 getFilters 另行解析判定）。
  bool get _hasDeclaredFilters =>
      ext.config.filters.isNotEmpty ||
      _visibleLeaves.any((leaf) => leaf.category.filters.isNotEmpty);

  /// 点分类胶囊：有筛选时分类+筛选字段同面板，确定后一起生效；
  /// 无筛选声明（且 getFilters 无字段）时照常只切换分类。
  Future<void> _openCategoryPanel() async {
    final selected = _selected;
    if (selected == null) return;
    await _resolveFilters(selected.category.id);
    if (!mounted) return;
    if (!_hasDeclaredFilters && _filterFields.isEmpty) {
      await _pickCategory();
      return;
    }
    final result =
        await showMoliSheet<
          ({
            String categoryId,
            Map<String, dynamic> values,
            List<ExtensionPanelField> fields,
          })
        >(
          context: context,
          builder: (_) => ExtensionFilterSheet(
            store: _store,
            extension: ext,
            categoryId: selected.category.id,
            fields: _filterFields,
            values: _filterValues,
            categories: [
              for (final leaf in _visibleLeaves)
                (
                  id: leaf.category.id,
                  label: leaf.path,
                  weight: leaf.category.weight,
                  row: leaf.category.row,
                ),
            ],
            onCategoryChanged: _resolveFiltersFor,
          ),
        );
    if (result == null || !mounted) return;
    final leaf = _visibleLeaves
        .where((l) => l.category.id == result.categoryId)
        .firstOrNull;
    if (leaf == null) return;
    setState(() {
      _selected = leaf;
      _filterFields = result.fields;
      _filterValues = result.values;
      _filtersForCategory = result.categoryId;
    });
    await _store.saveFilterValues(ext, result.categoryId, result.values);
    await _load(reset: true);
  }

  Future<void> _refreshLoginStatus() async {
    if (!_hasLogin) return;
    try {
      final status = await _store.loginStatus(ext);
      if (mounted && status != null) setState(() => _loginStatus = status);
    } catch (_) {
      // 登录态检查失败不阻断发现页，点登录时再报。
    }
  }

  void _openSearch([String keyword = '']) => Navigator.of(context).push(
    MoliPageRoute<void>(
      builder: (_) =>
          ExtensionSearchPage(extension: ext, initialKeyword: keyword),
    ),
  );

  /// 发现页顶部搜索框（batch174/183）：扩展声明
  /// discoverSearch 才有；输入关键词回车/点搜索图标，
  /// 跳转本扩展搜索页并带词直接搜索。
  Widget _discoverSearchRow() {
    if (!ext.config.discoverSearch) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Container(
        height: 44,
        decoration: _pillDecoration(context),
        child: TextField(
          key: const ValueKey('extension-discover-search-input'),
          controller: _discoverSearchController,
          textInputAction: TextInputAction.search,
          onSubmitted: (value) {
            final keyword = value.trim();
            if (keyword.isNotEmpty) _openSearch(keyword);
          },
          decoration: InputDecoration(
            hintText: ext.config.searchPlaceholder ?? '搜书名或作者',
            hintStyle: TextStyle(
              fontSize: 13.5,
              color: scheme.onSurfaceVariant,
            ),
            prefixIcon: Icon(
              Icons.search_rounded,
              size: 20,
              color: scheme.onSurfaceVariant,
            ),
            suffixIcon: IconButton(
              key: const ValueKey('extension-discover-search-submit'),
              icon: const Icon(Icons.arrow_forward_rounded, size: 20),
              tooltip: '搜索',
              onPressed: () {
                final keyword = _discoverSearchController.text.trim();
                if (keyword.isNotEmpty) _openSearch(keyword);
              },
            ),
            border: InputBorder.none,
            contentPadding: const EdgeInsets.symmetric(vertical: 12),
          ),
        ),
      ),
    );
  }

  Future<void> _openLogin() async {
    final submitted = await showExtensionLoginSheet(
      context,
      store: _store,
      extension: ext,
    );
    if (submitted == true && mounted) {
      await _refreshLoginStatus();
      await _load(reset: true);
    }
  }

  /// 顶部名字药丸（batch213）：短名按内容收缩居中，长名
  /// 药丸封顶（两侧按钮之间）且名字在药丸内左右滑动看全，
  /// 同其它页标题药丸，不省略号截断。
  Widget _titlePill(BuildContext context) {
    const style = TextStyle(fontSize: 15, fontWeight: FontWeight.w700);
    final maxContent = MediaQuery.sizeOf(context).width - 32 - 112 - 40;
    final painter = TextPainter(
      text: TextSpan(text: ext.config.name, style: style),
      maxLines: 1,
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    )..layout();
    final contentWidth = painter.width.clamp(0.0, maxContent);
    return Container(
      key: const ValueKey('extension-home-title-pill'),
      height: 48,
      alignment: Alignment.center,
      padding: const EdgeInsets.symmetric(horizontal: 20),
      decoration: _pillDecoration(context),
      child: SizedBox(
        width: contentWidth,
        child: SingleChildScrollView(
          key: const ValueKey('extension-home-title-scroll'),
          controller: _titleScrollController,
          scrollDirection: Axis.horizontal,
          physics: const BouncingScrollPhysics(),
          child: Text(
            ext.config.name,
            maxLines: 1,
            softWrap: false,
            textAlign: TextAlign.center,
            style: style,
          ),
        ),
      ),
    );
  }

  /// 悬浮块统一外观：卡面 + 发丝边 + 悬浮阴影（与 MoliFloatingButton 一致）。
  BoxDecoration _pillDecoration(BuildContext context) {
    final semantic = MoliSemanticColors.of(context);
    return BoxDecoration(
      color: semantic.card,
      borderRadius: MoliRadius.pillBorder,
      border: Border.all(color: semantic.hairline, width: 0.8),
      boxShadow: MoliShadow.floating(Theme.of(context).brightness),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final insets = MediaQuery.paddingOf(context);
    // 悬浮层高度：顶距 8 + 返回/标题/搜索行 48 + 内容间隔 16。
    // 分类/登录行不在悬浮层内，作为列表首项随页面移动
    // （用户 2026-12-28 定版）；搜索为右上圆钮。
    final topOffset = insets.top + 8 + 48 + 16;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Scaffold(
      backgroundColor: scheme.surface,
      body: Stack(
        children: [
          // 真悬浮：列表全幅，内容靠自身 padding 避开悬浮层，
          // 滚动时从悬浮层与模糊带下穿过（不再被 topOffset 裁切）。
          Positioned.fill(
            child: NotificationListener<ScrollNotification>(
              onNotification: _onScrollNotification,
              child: _buildList(topOffset),
            ),
          ),
          // 切分类加载中：固定位置小光圈，不占布局、
          // 不推列表（batch211 防上下闪）。上拉加载下一页
          // 只显底部页脚圈、下拉刷新只显刷新圈（batch213），
          // 同一时刻只留一处圈。
          if (_loading && !_loadingMore && !_refreshing && _items.isNotEmpty)
            Positioned(
              top: topOffset + 8,
              left: 0,
              right: 0,
              child: Center(
                child: Container(
                  key: const ValueKey('extension-home-loading'),
                  width: 40,
                  height: 40,
                  alignment: Alignment.center,
                  decoration: _pillDecoration(context),
                  child: const MoliSpinner(size: 20, strokeWidth: 2.5),
                ),
              ),
            ),
          // 上模糊带盖满悬浮层高度（约 topOffset），下带与
          // MoliFloatingScaffold 同高；滚动中关 blur 只留 tint。
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: topOffset,
            child: IgnorePointer(
              child: ValueListenableBuilder<bool>(
                valueListenable: _scrolling,
                builder: (context, scrolling, _) => EdgeBlurBand(
                  fromTop: true,
                  tint: scheme.surface,
                  isDark: isDark,
                  blurEnabled: !scrolling,
                ),
              ),
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: insets.bottom + 110,
            child: IgnorePointer(
              child: ValueListenableBuilder<bool>(
                valueListenable: _scrolling,
                builder: (context, scrolling, _) => EdgeBlurBand(
                  fromTop: false,
                  tint: scheme.surface,
                  isDark: isDark,
                  blurEnabled: !scrolling,
                ),
              ),
            ),
          ),
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: SafeArea(
              bottom: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: Column(
                  children: [
                    SizedBox(
                      height: 48,
                      child: Stack(
                        alignment: Alignment.center,
                        children: [
                          // 标题药丸居中（两侧留返回钮宽度防重叠）：
                          // 短名按内容收缩，长名左右滑动看全。
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 56),
                            child: Align(
                              alignment: Alignment.center,
                              widthFactor: 1,
                              heightFactor: 1,
                              child: _titlePill(context),
                            ),
                          ),
                          Positioned(
                            left: 0,
                            top: 0,
                            bottom: 0,
                            child: Center(
                              child: MoliFloatingButton(
                                key: const ValueKey('extension-home-back'),
                                icon: Icons.arrow_back_rounded,
                                tooltip: '返回',
                                onPressed: () => Navigator.of(context).pop(),
                              ),
                            ),
                          ),
                          Positioned(
                            right: 0,
                            top: 0,
                            bottom: 0,
                            child: Center(
                              child: MoliFloatingButton(
                                key: const ValueKey('extension-home-search'),
                                icon: Icons.search_rounded,
                                tooltip: '搜索',
                                onPressed: _openSearch,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          // 一键回顶：列表不在顶部时出现，顶部隐藏。
          Positioned(
            right: 16,
            bottom: insets.bottom + 24,
            child: ValueListenableBuilder<bool>(
              valueListenable: _showBackToTop,
              builder: (context, show, _) => AnimatedOpacity(
                opacity: show ? 1 : 0,
                duration: const Duration(milliseconds: 180),
                child: IgnorePointer(
                  ignoring: !show,
                  child: MoliFloatingButton(
                    key: const ValueKey('extension-home-back-to-top'),
                    icon: Icons.arrow_upward_rounded,
                    tooltip: '回到顶部',
                    onPressed: () => _scrollController.animateTo(
                      0,
                      duration: const Duration(milliseconds: 320),
                      curve: Curves.easeOutCubic,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 聚合子源切换行：全部聚合 + 各子源横滑胶囊，选中主色，
  /// 切换持久化并立即重载列表。非聚合扩展不显示。
  Widget _sourceRow() {
    final scheme = Theme.of(context).colorScheme;
    Widget chip(String id, String label) {
      final selected = _sourceId == id;
      return Padding(
        padding: const EdgeInsets.only(right: 8),
        child: Material(
          color: selected ? scheme.primary : Colors.transparent,
          borderRadius: MoliRadius.pillBorder,
          child: InkWell(
            key: ValueKey('extension-source-${id.isEmpty ? 'all' : id}'),
            borderRadius: MoliRadius.pillBorder,
            onTap: () async {
              if (_sourceId == id) return;
              setState(() {
                _sourceId = id;
                _alignSelectedToSource();
              });
              await _store.setSelectedSource(ext, id);
              await _load(reset: true);
            },
            child: Container(
              height: 36,
              alignment: Alignment.center,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              decoration: selected ? null : _pillDecoration(context),
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                  color: selected ? scheme.onPrimary : null,
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            chip('', '全部聚合'),
            for (final source in ext.config.sources)
              chip(source.id, source.name),
          ],
        ),
      ),
    );
  }

  /// 分类胶囊显示名（batch213）：已选路径一行
  /// 「短剧·最新·男频·重生」，只显所选标签、不显分级标题，
  /// 长了在胶囊内左右滑动（见 _categoryRow）。
  String get _categoryDisplayLabel => extensionCategoryPathLabel(
    path: _selected?.path ?? '',
    fields: _filterFields,
    values: _filterValues,
  );

  /// 分类/登录行：列表首项，随页面移动不固定。分类胶囊
  /// Expanded 已选路径一行居中、长了左右滑动不截断（点开
  /// 分类+筛选同面板，无单独筛选按钮），登录蓝块同高 40
  /// 在其右侧；无分类但有登录时右对齐只放登录块。
  Widget _categoryRow() {
    final scheme = Theme.of(context).colorScheme;
    final hasCategories = _visibleLeaves.isNotEmpty;
    final hasLogin = _hasLogin;
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Row(
        children: [
          if (hasCategories)
            Expanded(
              child: Material(
                color: Colors.transparent,
                child: InkWell(
                  key: const ValueKey('extension-home-category'),
                  borderRadius: MoliRadius.pillBorder,
                  onTap: _openCategoryPanel,
                  child: Container(
                    height: 40,
                    padding: const EdgeInsets.symmetric(horizontal: 18),
                    decoration: _pillDecoration(context),
                    child: Row(
                      children: [
                        // 已选路径一行：短时居中，长时胶囊内左右
                        // 滑动看全，不省略号截断；箭头固定右侧。
                        Expanded(
                          child: LayoutBuilder(
                            builder: (context, constraints) =>
                                SingleChildScrollView(
                                  key: const ValueKey(
                                    'extension-home-category-scroll',
                                  ),
                                  scrollDirection: Axis.horizontal,
                                  physics: const BouncingScrollPhysics(),
                                  child: ConstrainedBox(
                                    constraints: BoxConstraints(
                                      minWidth: constraints.maxWidth,
                                    ),
                                    child: Text(
                                      _categoryDisplayLabel,
                                      key: const ValueKey(
                                        'extension-home-category-label',
                                      ),
                                      maxLines: 1,
                                      softWrap: false,
                                      textAlign: TextAlign.center,
                                      style: const TextStyle(
                                        fontSize: 13.5,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                ),
                          ),
                        ),
                        const Icon(Icons.keyboard_arrow_down_rounded, size: 20),
                      ],
                    ),
                  ),
                ),
              ),
            )
          else
            const Spacer(),
          if (hasLogin) ...[
            if (hasCategories) const SizedBox(width: 10),
            Material(
              color: scheme.primary,
              borderRadius: MoliRadius.pillBorder,
              elevation: 6,
              shadowColor: scheme.primary.withValues(alpha: 0.38),
              child: InkWell(
                key: const ValueKey('extension-home-login'),
                borderRadius: MoliRadius.pillBorder,
                onTap: _openLogin,
                child: SizedBox(
                  height: 40,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 18),
                    child: Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 120),
                        child: Text(
                          _loginStatus?.loggedIn == true
                              ? (_loginStatus!.username ?? '已登录')
                              : '登录',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            color: scheme.onPrimary,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Future<void> _pickCategory() async {
    // 发现布局：分组标题整行，子分类统一分行（见
    // extensionTagRowIndexes）：没写 row/weight 默认两个
    // 一行、落单占满；同 row 按 weight 分宽；分数 weight
    // 按容量换行（0.25 四个一行）。
    final picked =
        await showMoliSheet<({ExtensionCategory category, String path})>(
          context: context,
          builder: (ctx) {
            final scheme = Theme.of(ctx).colorScheme;
            Widget chip(({ExtensionCategory category, String path}) leaf) {
              final selected = leaf.category.id == _selected?.category.id;
              return Material(
                color: selected
                    ? scheme.primaryContainer
                    : scheme.surfaceContainerHighest.withValues(alpha: 0.55),
                borderRadius: BorderRadius.circular(10),
                child: InkWell(
                  key: ValueKey('extension-category-${leaf.category.id}'),
                  borderRadius: BorderRadius.circular(10),
                  onTap: () => Navigator.pop(ctx, leaf),
                  child: Container(
                    // 长名完整换行、自适应高度，不截断省略。
                    constraints: const BoxConstraints(minHeight: 40),
                    alignment: Alignment.center,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 9,
                    ),
                    child: Text(
                      leaf.category.title,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: selected
                            ? FontWeight.w700
                            : FontWeight.w500,
                        color: selected ? scheme.primary : null,
                      ),
                    ),
                  ),
                ),
              );
            }

            // 行模型先算好（分组标题行 + 子分类行），列表懒构建：
            // 旧实现 SingleChildScrollView+Column 在转场首帧把
            // 全部子分类（光遇 781 个 chip）一次构建完，打开掉帧。
            final rows =
                <
                  ({
                    String? title,
                    List<({ExtensionCategory category, String path})> chips,
                    List<int> placeholderFlexes,
                  })
                >[];
            for (final group in ext.config.categories) {
              final leaves = [
                for (final leaf in group.leaves)
                  if (ext.config.categoryVisibleForSource(
                    leaf.category,
                    leaf.path,
                    _sourceId,
                  ))
                    leaf,
              ];
              if (leaves.isEmpty) continue;
              // 「发现」只是外层分组时不显分组标题（与 leaves
              // 路径 unwrap 一致，定版：分类不显发现外层）。
              final unwrapGroup =
                  group.title.trim() == '发现' ||
                  group.id == 'discover' ||
                  group.id == 'explore';
              if (group.children.isNotEmpty && !unwrapGroup) {
                rows.add((
                  title: group.title,
                  chips: const [],
                  placeholderFlexes: const [],
                ));
              }
              // 组内统一分行：没写 row/weight 默认两个一行、
              // 落单占满；同 row 按 weight 分宽；分数 weight
              // 按容量换行、落单占位保持列宽。
              final layouts = [
                for (final leaf in leaves)
                  (row: leaf.category.row, weight: leaf.category.weight),
              ];
              for (final indexes in extensionTagRowIndexes(layouts)) {
                rows.add((
                  title: null,
                  chips: [for (final j in indexes) leaves[j]],
                  placeholderFlexes: extensionTagPlaceholderFlexes([
                    for (final j in indexes) layouts[j],
                  ]),
                ));
              }
            }
            final maxBody = MediaQuery.sizeOf(ctx).height * 0.85 - 72;
            final estimated = rows.fold<double>(
              20,
              (sum, r) =>
                  sum +
                  (r.title != null
                      ? 38
                      : extensionTagRowHeight(
                              [for (final c in r.chips) c.category.title],
                              [
                                for (final c in r.chips)
                                  (
                                    row: c.category.row,
                                    weight: c.category.weight,
                                  ),
                              ],
                              minHeight: 40,
                              fontSize: 13.5,
                            ) +
                            8),
            );
            return SafeArea(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const SheetHeading(title: '分类'),
                  SizedBox(
                    height: estimated < maxBody ? estimated : maxBody,
                    child: ListView.builder(
                      padding: const EdgeInsets.fromLTRB(24, 0, 24, 20),
                      scrollCacheExtent: const ScrollCacheExtent.pixels(240),
                      itemCount: rows.length,
                      itemBuilder: (context, index) {
                        final row = rows[index];
                        if (row.title != null) {
                          return Padding(
                            padding: const EdgeInsets.fromLTRB(0, 10, 0, 8),
                            child: Text(
                              row.title!,
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          );
                        }
                        final slice = row.chips;
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          // 同行标签等高：长名换行撑高整行。
                          child: IntrinsicHeight(
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                for (var j = 0; j < slice.length; j++) ...[
                                  if (j > 0) const SizedBox(width: 8),
                                  Expanded(
                                    flex: extensionTagFlex(
                                      slice[j].category.weight,
                                    ),
                                    child: chip(slice[j]),
                                  ),
                                ],
                                // 分数权重落单占位保持声明列宽；
                                // 默认落单无占位、占满整行。
                                for (final flex in row.placeholderFlexes) ...[
                                  const SizedBox(width: 8),
                                  Expanded(
                                    flex: flex,
                                    child: const SizedBox.shrink(),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ),
            );
          },
        );
    if (picked != null && mounted) {
      setState(() {
        _selected = picked;
        _filtersForCategory = null;
        _filterFields = const [];
        _filterValues = const {};
      });
      await _load(reset: true);
    }
  }

  Widget _buildList(double topOffset) {
    // 发现搜索框恒在列表首项（batch174），header 恒存在。
    final bottomPad = MediaQuery.paddingOf(context).bottom + 40;
    // 非列表态：分类行仍为列表首项随滚，状态块在其下。
    Widget stateList(Widget child) => ListView(
      controller: _scrollController,
      padding: EdgeInsets.fromLTRB(16, topOffset, 16, bottomPad),
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _discoverSearchRow(),
            if (ext.config.sources.length > 1) _sourceRow(),
            if (_visibleLeaves.isNotEmpty || _hasLogin) _categoryRow(),
          ],
        ),
        SizedBox(height: 320, child: Center(child: child)),
      ],
    );
    if (_loading && _items.isEmpty) {
      return ListView(
        controller: _scrollController,
        padding: EdgeInsets.fromLTRB(16, topOffset, 16, bottomPad),
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _discoverSearchRow(),
              if (ext.config.sources.length > 1) _sourceRow(),
              if (_visibleLeaves.isNotEmpty || _hasLogin) _categoryRow(),
              ExtensionButtonChips(
                store: _store,
                extension: ext,
                place: 'home.toolbar',
              ),
            ],
          ),
          // 与空/错状态同高同位（320 槽）：切换不重排闪。
          const MoliSpinnerSlot(),
        ],
      );
    }
    if (_error != null && _items.isEmpty) {
      return stateList(
        _ErrorState(message: _error!, onRetry: () => _load(reset: true)),
      );
    }
    if (_items.isEmpty) {
      return stateList(const Text('该分类暂无内容'));
    }
    const headerCount = 1;
    return MoliRefreshIndicator(
      onRefresh: () async {
        // 刷新圈已在顶部停靠显示，顶部悬浮圈让位不叠加。
        setState(() => _refreshing = true);
        try {
          await _load(reset: true);
        } finally {
          if (mounted) setState(() => _refreshing = false);
        }
      },
      // 列表全幅后刷新指示器默认停在顶部 40 处会被悬浮层盖住，
      // 下移到悬浮层下方停靠。
      displacement: topOffset + 8,
      child: ListView.builder(
        controller: _scrollController,
        padding: EdgeInsets.fromLTRB(16, topOffset, 16, bottomPad),
        itemCount: headerCount + _items.length + 1,
        itemBuilder: (context, i) {
          if (i == 0) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _discoverSearchRow(),
                if (ext.config.sources.length > 1) _sourceRow(),
                if (_visibleLeaves.isNotEmpty || _hasLogin) _categoryRow(),
                ExtensionButtonChips(
                  store: _store,
                  extension: ext,
                  place: 'home.toolbar',
                ),
                ExtensionHtmlAreas(
                  blocks: ExtensionStore.htmlBlocksFor(
                    ext.config.id,
                    'discover',
                  ),
                  store: _store,
                  extension: ext,
                  place: 'discover',
                ),
              ],
            );
          }
          final index = i - headerCount;
          if (index == _items.length) {
            // 页脚圈只跟上拉加载走，切分类/刷新不在底部转圈。
            return AutoLoadFooter(loading: _loadingMore, hasMore: _hasMore);
          }
          final item = _items[index];
          return ExtensionItemTile(
            item: item,
            onTap: () => unawaited(
              openExtensionItemDetail(
                context,
                store: _store,
                extension: ext,
                item: item,
              ),
            ),
            onLongPress: () => showExtensionItemLongPressMenu(
              context,
              store: _store,
              extension: ext,
              item: item,
            ),
          );
        },
      ),
    );
  }
}

/// 单扩展搜索页。历史搜索与全部搜索共用同一存储与删除逻辑：
/// 普通点击直接搜索，长按进入多选删除，另有清空全部。
class ExtensionSearchPage extends StatefulWidget {
  const ExtensionSearchPage({
    super.key,
    required this.extension,
    this.initialKeyword = '',
  });
  final InstalledExtension extension;

  /// 发现页搜索框带入的关键词（batch174）：非空时进页直接搜。
  final String initialKeyword;

  @override
  State<ExtensionSearchPage> createState() => _ExtensionSearchPageState();
}

class _ExtensionSearchPageState extends State<ExtensionSearchPage> {
  final _controller = TextEditingController();
  final _focusNode = FocusNode();
  List<ExtensionItem> _items = const [];
  bool _loading = false;

  /// 代次守卫：连搜/清除时旧结果丢弃，不串页。
  int _searchGeneration = 0;
  String? _error;
  String _key = '';
  String _query = '';
  int _page = 1;
  bool _hasMore = true;
  final _scrollController = ScrollController();

  /// 历史多选删除态：长按进入（该条默认选中），点选切换。
  bool _historySelecting = false;
  final Set<String> _selectedHistory = {};

  ExtensionStore get _store => _storeOf(context);
  InstalledExtension get ext => widget.extension;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    // batch142: keyboard waits for the entrance to settle.
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await waitForRouteTransition(context);
      if (!mounted) return;
      final keyword = widget.initialKeyword.trim();
      if (keyword.isNotEmpty) {
        _searchTerm(keyword);
      } else {
        _focusNode.requestFocus();
      }
    });
  }

  @override
  void dispose() {
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (_loading || !_hasMore || _items.isEmpty) return;
    if (nearScrollBottom(_scrollController)) {
      _page++;
      _search(reset: false);
    }
  }

  void _exitHistorySelection() {
    _historySelecting = false;
    _selectedHistory.clear();
  }

  Future<void> _deleteSelectedHistory() async {
    final selected = _selectedHistory.toList();
    if (selected.isEmpty) return;
    setState(_exitHistorySelection);
    showMoliSnackBar(
      context,
      selected.length == 1
          ? '已删除「${selected.first}」'
          : '已删除 ${selected.length} 条历史',
    );
    await SearchHistoryStore.instance.removeMany(selected);
  }

  void _searchTerm(String term) {
    _controller.text = term;
    _controller.selection = TextSelection.collapsed(offset: term.length);
    setState(() {
      _query = term;
      _exitHistorySelection();
    });
    _search(reset: true);
  }

  Future<void> _search({required bool reset}) async {
    final generation = ++_searchGeneration;
    if (reset) {
      _key = _controller.text.trim();
      _page = 1;
      _hasMore = true;
      if (_key.isNotEmpty) {
        SearchHistoryStore.instance.add(_key);
        if (_historySelecting) setState(_exitHistorySelection);
      }
    }
    if (_key.isEmpty) return;
    final key = _key;
    final page = _page;
    // 提交立即亮加载圈，旧结果不清屏等待。
    setState(() {
      _loading = true;
      _error = null;
      if (reset) _items = const [];
    });
    try {
      final items = await _store.search(ext, key, page);
      if (!mounted || generation != _searchGeneration) return;
      setState(() {
        _items = reset ? items : [..._items, ...items];
        _hasMore = items.isNotEmpty;
        _loading = false;
      });
    } catch (e) {
      if (!mounted || generation != _searchGeneration) return;
      setState(() {
        _loading = false;
        _error = '$e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return MoliFloatingScaffold(
      title: ext.config.name,
      center: MoliFloatingCapsule(
        child: TextField(
          controller: _controller,
          focusNode: _focusNode,
          textInputAction: TextInputAction.search,
          decoration: InputDecoration(
            filled: false,
            border: InputBorder.none,
            enabledBorder: InputBorder.none,
            focusedBorder: InputBorder.none,
            isDense: true,
            suffixIcon: _query.isEmpty
                ? null
                : IconButton(
                    tooltip: '清除',
                    onPressed: () {
                      _controller.clear();
                      setState(() {
                        _searchGeneration++;
                        _loading = false;
                        _query = '';
                        _key = '';
                        _items = const [];
                        _error = null;
                        _exitHistorySelection();
                      });
                    },
                    icon: const Icon(Icons.close_rounded),
                  ),
          ),
          onChanged: (value) => setState(() {
            _query = value.trim();
            if (_query.isNotEmpty) _exitHistorySelection();
          }),
          onSubmitted: (_) => _search(reset: true),
        ),
      ),
      trailing: [
        MoliFloatingButton(
          icon: Icons.search_rounded,
          tooltip: '搜索',
          onPressed: () => _search(reset: true),
        ),
      ],
      body: _buildBody(),
    );
  }

  /// 历史搜索：与全部搜索同一套（标题行/清空全部/长按多选删除）。
  Widget _history(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: SearchHistoryStore.instance,
      builder: (context, _) {
        final terms = SearchHistoryStore.instance.terms;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(
                  '历史搜索',
                  style: MoliType.sans(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: scheme.onSurface,
                  ),
                ),
                const Spacer(),
                if (terms.isNotEmpty && !_historySelecting)
                  TextButton(
                    key: const ValueKey('extension-search-clear-all'),
                    onPressed: () => SearchHistoryStore.instance.clear(),
                    child: const Text('清空全部'),
                  ),
              ],
            ),
            if (_historySelecting) ...[
              const SizedBox(height: 4),
              Row(
                children: [
                  TextButton(
                    key: const ValueKey('extension-search-history-cancel'),
                    onPressed: () => setState(_exitHistorySelection),
                    child: const Text('取消'),
                  ),
                  const Spacer(),
                  FilledButton(
                    key: const ValueKey('extension-search-history-delete'),
                    style: FilledButton.styleFrom(
                      backgroundColor: scheme.primary,
                      foregroundColor: scheme.onPrimary,
                    ),
                    onPressed: _selectedHistory.isEmpty
                        ? null
                        : _deleteSelectedHistory,
                    child: Text('删除所选(${_selectedHistory.length})'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
            ],
            if (terms.isEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 16),
                child: Text(
                  '还没有搜索记录',
                  style: MoliType.sans(
                    fontSize: 14,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              )
            else
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final term in terms) _historyChip(context, term),
                ],
              ),
          ],
        );
      },
    );
  }

  Widget _historyChip(BuildContext context, String term) {
    final scheme = Theme.of(context).colorScheme;
    final selected = _historySelecting && _selectedHistory.contains(term);
    return InkWell(
      key: ValueKey('extension-search-history-$term'),
      borderRadius: BorderRadius.circular(999),
      onTap: () {
        if (_historySelecting) {
          setState(() {
            if (!_selectedHistory.remove(term)) _selectedHistory.add(term);
          });
          return;
        }
        _searchTerm(term);
      },
      onLongPress: () {
        setState(() {
          if (!_historySelecting) {
            _historySelecting = true;
            _selectedHistory
              ..clear()
              ..add(term);
          } else if (!_selectedHistory.remove(term)) {
            _selectedHistory.add(term);
          }
        });
      },
      child: Container(
        constraints: const BoxConstraints(maxWidth: 230),
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 8),
        decoration: BoxDecoration(
          color: selected
              ? scheme.primaryContainer
              : scheme.surfaceContainerHighest.withValues(alpha: 0.72),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            width: 1.5,
            color: selected
                ? scheme.primary
                : _historySelecting
                ? scheme.outlineVariant
                : Colors.transparent,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (selected) ...[
              Icon(
                Icons.check_rounded,
                key: ValueKey('extension-search-history-check-$term'),
                size: 15,
                color: scheme.primary,
              ),
              const SizedBox(width: 4),
            ],
            Flexible(
              child: Text(
                term,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: MoliType.sans(
                  fontSize: 13.5,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w400,
                  color: selected
                      ? scheme.onPrimaryContainer
                      : scheme.onSurface,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBody() {
    if (_loading && _items.isEmpty) {
      return Padding(
        padding: EdgeInsets.only(top: MoliFloatingScaffold.topPadding(context)),
        child: const MoliSpinnerSlot(),
      );
    }
    if (_error != null && _items.isEmpty) {
      return _ErrorState(message: _error!, onRetry: () => _search(reset: true));
    }
    if (_items.isEmpty) {
      final hot = ext.config.hotKeywords;
      // 历史/热门从悬浮头下方开始（与全部搜索一致留 topPadding），
      // 不能只留 16px，否则内容飘到悬浮搜索框底下。
      return ListView(
        key: const ValueKey('extension-search-empty'),
        padding: EdgeInsets.fromLTRB(
          18,
          MoliFloatingScaffold.topPadding(context),
          18,
          MoliFloatingScaffold.bottomPadding(context),
        ),
        children: [
          if (_query.isEmpty) ...[
            _history(context),
            if (hot.isNotEmpty) ...[
              const SizedBox(height: 20),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final k in hot)
                    ActionChip(label: Text(k), onPressed: () => _searchTerm(k)),
                ],
              ),
            ],
          ] else if (_key != _query)
            const Padding(
              padding: EdgeInsets.only(top: 16),
              child: Center(child: Text('输入关键词搜索')),
            )
          else
            Padding(
              padding: const EdgeInsets.only(top: 16),
              child: Center(child: Text('「${ext.config.name}」里没有找到「$_key」')),
            ),
        ],
      );
    }
    return ListView.builder(
      controller: _scrollController,
      padding: EdgeInsets.fromLTRB(
        16,
        MoliFloatingScaffold.topPadding(context),
        16,
        MoliFloatingScaffold.bottomPadding(context),
      ),
      itemCount: _items.length + 2,
      itemBuilder: (context, i) {
        if (i == 0) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ExtensionButtonChips(
                store: _storeOf(context),
                extension: ext,
                place: 'search.toolbar',
              ),
              ExtensionHtmlAreas(
                blocks: ExtensionStore.htmlBlocksFor(ext.config.id, 'search'),
                store: _storeOf(context),
                extension: ext,
                place: 'search',
              ),
            ],
          );
        }
        if (i == _items.length + 1) {
          return AutoLoadFooter(loading: _loading, hasMore: _hasMore);
        }
        final item = _items[i - 1];
        return ExtensionItemTile(
          item: item,
          onTap: () => unawaited(
            openExtensionItemDetail(
              context,
              store: _storeOf(context),
              extension: ext,
              item: item,
            ),
          ),
          onLongPress: () => showExtensionItemLongPressMenu(
            context,
            store: _storeOf(context),
            extension: ext,
            item: item,
          ),
        );
      },
    );
  }
}

/// 打开条目详情的统一入口（batch223）：扩展+自己设计了
/// 页面（plusPage/getPlusPage）就进
/// 它自己的详情网页；没设计页面的扩展+、普通扩展走软件
/// 默认详情。搜索（全部/单扩展）、发现、详情内推荐、
/// 换源等所有入口都走这里，不再各写一份直达默认详情。
Future<void> openExtensionItemDetail(
  BuildContext context, {
  required ExtensionStore store,
  required InstalledExtension extension,
  required ExtensionItem item,
  bool replace = false,
}) async {
  final plus =
      ExtensionStore.isPlus(extension) && ExtensionStore.hasPlusPage(extension);
  if (!context.mounted) return;
  final route = MoliPageRoute<void>(
    builder: (_) => plus
        ? ExtensionPlusPage(
            store: store,
            extension: extension,
            detailItem: item,
          )
        : ExtensionDetailPage(extension: extension, item: item),
  );
  if (replace) {
    await Navigator.of(context).pushReplacement(route);
  } else {
    await Navigator.of(context).push(route);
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
  bool _hasProgress = false;
  bool _busy = false;

  /// 在飞的目录请求：开始阅读/目录/入架点到时加入等待，
  /// 不再 toast 拦下；代次守卫防旧目录覆盖新目录。
  Future<void>? _chaptersFuture;
  int _chaptersGeneration = 0;

  /// 详情预热首章只发一次（batch258）。
  bool _videoPrewarmStarted = false;

  void _maybePrewarmVideo() {
    if (_videoPrewarmStarted || _chapters.isEmpty) return;
    final type = ExtensionStore.effectiveBookType(ext, _item);
    if (type != 'video' && type != 'aggregate') return;
    _videoPrewarmStarted = true;
    ExtensionStore.rememberBookType(
      ExtensionStore.shelfBookId(ext.config.id, _item.id),
      type,
    );
    unawaited(_store.prewarmDetailVideo(ext, _item, _chapters));
  }

  ExtensionStore get _store => _storeOf(context);
  InstalledExtension get ext => widget.extension;

  @override
  void initState() {
    super.initState();
    _item = widget.item;
    // 重活等入场转场播完：红果等大扩展 ensureLoaded 同步
    // 解析上百 KB JS 压在转场期会冻住动画（点进详情掉帧
    // 没动画）。先以列表已有数据+加载圈入场，转场后再加载。
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await waitForRouteTransition(context);
      if (mounted) unawaited(_load());
    });
  }

  /// 详情 / 目录 / 成员进度三路并行、独立落位：详情失败
  /// 不挡目录，目录失败不挡详情，任一路慢都不拖住其它。
  void _recordHistory(ExtensionItem item) {
    unawaited(
      BrowseHistoryStore(_store.repository).record(
        BrowseHistoryEntry(
          key: ExtensionStore.shelfBookId(ext.config.id, item.id),
          title: item.title,
          author: item.author ?? '佚名',
          lastAt: DateTime.now().millisecondsSinceEpoch,
          coverUrl: item.cover,
          coverDecrypt: (item.coverDecrypt ?? ext.config.imageDecrypt)
              ?.toJson(),
          type: item.type ?? ext.config.type,
          sourceName: item.sourceName ?? ext.config.name,
          extensionId: ext.config.id,
          itemJson: item.toJson(),
        ),
      ),
    );
  }

  Future<void> _load() async {
    // 浏览记录：未加入宝藏的预览也记（batch170）。
    _recordHistory(_item);
    final runtime = _store.runtimeFor(ext);
    unawaited(runtime.emit('detail.open', {'item': _item.toJson()}));
    final shelfId = ExtensionStore.shelfBookId(ext.config.id, _item.id);
    // 成员/进度本地查询立即并行，不等目录网络请求。
    unawaited(() async {
      try {
        final results = await Future.wait([
          _store.isOnShelf(ext.config.id, _item.id),
          _store.repository.getProgress(shelfId),
        ]);
        if (!mounted) return;
        setState(() {
          // 防竞态：加载期间用户已乐观加入时旧结果不得覆盖。
          _onShelf = _onShelf || (results[0] as bool);
          _hasProgress = results[1] != null;
        });
      } catch (_) {}
    }());
    unawaited(() async {
      try {
        final detail = await _store.getDetail(ext, _item);
        if (mounted) {
          setState(() {
            _item = detail;
            _loadingDetail = false;
          });
          // 详情补全后回写浏览记录（batch208）：列表条目无
          // 封面、详情才有封面时，浏览列表不再空白。
          _recordHistory(detail);
          _maybePrewarmVideo();
        }
      } catch (e) {
        if (mounted) {
          setState(() {
            _loadingDetail = false;
            _detailError = '$e';
          });
        }
      }
    }());
    try {
      await _loadChapters();
    } catch (_) {
      // 目录错误已落 _chaptersError 原位显示，不再向上冒泡。
    }
  }

  Future<void> _loadChapters() {
    final generation = ++_chaptersGeneration;
    setState(() {
      _loadingChapters = true;
      _chaptersError = null;
    });
    final future = () async {
      // 缓存目录先行：已有记录（预览/书架）时本地目录立即
      // 可读可开，网络目录后台刷新，不等全部章节拉取。
      try {
        final shelfId = ExtensionStore.shelfBookId(ext.config.id, _item.id);
        final metas = await _store.repository.getChapterMetas(shelfId);
        if (mounted &&
            generation == _chaptersGeneration &&
            metas.isNotEmpty &&
            _chapters.isEmpty) {
          setState(() {
            _chapters = [
              for (final m in metas)
                ExtensionChapter(
                  id: m.locator ?? '${m.index}',
                  title: m.title,
                  isVolume: m.isVolume,
                ),
            ];
          });
        }
      } catch (_) {}
      try {
        final chapters = await _store.getChaptersLazy(
          ext,
          _item,
          onPartial: (partial) {
            // 首批到手即可开始阅读/打开目录，后台续拉补齐。
            if (!mounted || generation != _chaptersGeneration) return;
            if (partial.length > _chapters.length) {
              setState(() => _chapters = partial);
              _maybePrewarmVideo();
            }
          },
        );
        if (!mounted || generation != _chaptersGeneration) return;
        final hadPartial = _chapters.isNotEmpty;
        setState(() {
          _chapters = chapters;
          _loadingChapters = false;
        });
        _maybePrewarmVideo();
        unawaited(
          _store.runtimeFor(ext).emit('chapters.loaded', {
            'item': _item.toJson(),
            'count': chapters.length,
            'complete': true,
          }),
        );
        // 已用分批目录建过预览记录时，后台补齐完整目录到
        // 同一记录（不改变入架状态；记录已被移除则不复活）。
        if (hadPartial) {
          final shelfId = ExtensionStore.shelfBookId(ext.config.id, _item.id);
          final exists = await _store.repository.getBook(shelfId) != null;
          if (exists && mounted) {
            await _store.ensurePreviewBook(ext, _item, chapters);
          }
        }
      } catch (e) {
        if (!mounted || generation != _chaptersGeneration) return;
        setState(() {
          _loadingChapters = false;
          // 已有缓存/分批目录时刷新失败不挡阅读，只在无目录
          // 时才报错。
          if (_chapters.isEmpty) _chaptersError = '$e';
        });
        if (_chapters.isEmpty) rethrow;
      }
    }();
    _chaptersFuture = future;
    // 无人加入等待时不产生未处理异常；加入者仍能收到错误。
    future.ignore();
    return future;
  }

  /// 等目录就绪：已加载直接过，在飞加入等待，失败/为空重试一次。
  Future<void> _awaitChapters() async {
    if (_chapters.isNotEmpty) return;
    final inFlight = _chaptersFuture;
    if (_loadingChapters && inFlight != null) {
      await inFlight;
    } else {
      await _loadChapters();
    }
    if (_chapters.isEmpty) {
      throw StateError(_chaptersError ?? '目录还没加载出来');
    }
  }

  /// 阅读/目录入口：只建预览记录，绝不自动入架（已入架
  /// 则刷新同一记录）。加入书架只由圆形书架键/菜单触发。
  Future<String?> _ensureBook({bool quiet = false}) async {
    _busy = true; // 内部守卫不 setState，避免底栏重建闪烁
    try {
      await _awaitChapters();
      return await _store.ensurePreviewBook(ext, _item, _chapters);
    } catch (e) {
      if (quiet) rethrow;
      if (mounted) showMoliSnackBar(context, '打开失败：$e');
      return null;
    } finally {
      _busy = false;
    }
  }

  Future<String?> _ensureShelf() async {
    // 内部守卫不 setState：入架期间底栏目录/继续阅读不重建
    // 不闪动，只有书架键在成功后原位变已加入。
    _busy = true;
    try {
      await _awaitChapters();
      final bookId = await _store.addToShelf(ext, _item, _chapters);
      if (mounted) {
        setState(() {
          _onShelf = true;
        });
      }
      return bookId;
    } catch (e) {
      if (mounted) showMoliSnackBar(context, '加入书架失败：$e');
      return null;
    } finally {
      _busy = false;
    }
  }

  /// 圆形书架键切换：未加入→加入，已加入→移除（二次确认）。
  Future<void> _toggleShelf() async {
    if (_busy) return;
    if (!_onShelf) {
      // 乐观更新：点击立即变色对勾，后台落库；失败回滚。
      // 先等一帧把对勾画出来，落库再快也不闪没。
      setState(() => _onShelf = true);
      await WidgetsBinding.instance.endOfFrame;
      final id = await _ensureShelf();
      if (id == null && mounted) {
        setState(() => _onShelf = false);
      }
      if (id != null && mounted) {
        await context.read<LibraryController>().reload();
        // 不弹「已加入书架」提示条：它浮在底栏上方盖住书架键，
        // 书架键原位变对勾即反馈，底栏全程不动。
      }
      return;
    }
    final confirmed = await showMoliDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('移除书架？'),
        content: Text('《${_item.title}》将从书架移除，缓存、阅读进度、书签与划线一并删除，再进从头开始。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const ValueKey('extension-detail-remove-confirm'),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('移除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    _busy = true; // 同入架：内部守卫，底栏不闪动
    try {
      await _store.removeFromShelf(ext.config.id, _item.id);
      await context.read<LibraryController>().reload();
      if (mounted) {
        // 移除=删缓存：进度已清，详情回全新未入架态。
        setState(() {
          _onShelf = false;
          _hasProgress = false;
        });
        // 同入架：不弹提示条盖底栏，书架键原位变加号即反馈。
      }
    } catch (e) {
      if (mounted) showMoliSnackBar(context, '移除失败：$e');
    } finally {
      _busy = false;
    }
  }

  bool _openingToc = false;

  /// 目录：不再在详情页平铺章节列表，打开阅读器内的目录抽屉
  /// （ContentsSheet：目录|书签|划线|笔记，与阅读器/书架详情
  /// 同一组件）。未入架时先按现有入架逻辑加入书架再开目录，
  /// 选章直接进阅读器对应章。
  Future<void> _openToc({int initialTab = 0}) async {
    if (_openingToc) return;
    _openingToc = true;
    try {
      // 先打开目录抽屉亮加载圈，目录/记录在抽屉内加载，
      // 不再等加载完才弹抽屉或 toast 拦下。
      await showMoliSheet<void>(
        context: context,
        builder: (_) => MoliPendingLoaderSheet(
          title: _item.title,
          load: () => _buildTocSheet(initialTab),
        ),
      );
    } finally {
      _openingToc = false;
    }
  }

  Future<Widget> _buildTocSheet(int initialTab) async {
    final repository = context.read<LibraryController>().repository;
    {
      final bookId = await _ensureBook(quiet: true);
      if (bookId == null) throw StateError('打开失败');
      final book = await repository.getBook(bookId);
      if (book == null) throw StateError('这本书暂无目录');
      final metas = await repository.getChapterMetas(bookId);
      final progress = await repository.getProgress(bookId);
      if (metas.isEmpty) {
        throw StateError('这本书暂无目录');
      }
      String titleAt(int index) {
        if (index < 0 || index >= metas.length) return book.title;
        final title = metas[index].title.trim();
        return title.isEmpty ? book.title : title;
      }

      final readerSettings = ReaderSettings.decode(
        await repository.getSetting('reader_settings'),
      );
      return ContentsSheet(
        initialTab: initialTab,
        tocDescending: readerSettings.tocDescending,
        onTocOrderChanged: (descending) {
          () async {
            final current = ReaderSettings.decode(
              await repository.getSetting('reader_settings'),
            );
            await repository.setSetting(
              'reader_settings',
              current.copyWith(tocDescending: descending).encode(),
            );
          }();
        },
        metas: metas,
        currentIndex: progress?.chapterIndex ?? -1,
        repository: repository,
        book: book,
        chapterTitleAt: titleAt,
        onSelectChapter: (chapter) {
          if (mounted) _openReaderAt(book, chapter);
        },
        onSelectBookmark: (b) {
          if (mounted) {
            _openReaderAt(
              book,
              b.chapterIndex,
              block: b.blockIndex,
              offset: b.charOffset,
            );
          }
        },
        onSelectHighlight: (h) {
          if (mounted) {
            _openReaderAt(
              book,
              h.chapterIndex,
              block: h.blockIndex,
              offset: h.startOffset,
            );
          }
        },
      );
    }
  }

  Future<void> _openReaderAt(
    Book book,
    int chapterIndex, {
    int? block,
    int? offset,
  }) async {
    final controller = context.read<LibraryController>();
    await Navigator.of(context).push(
      MoliPageRoute<void>(
        builder: (_) => ReaderContainer(
          book: book,
          repository: controller.repository,
          initialChapter: chapterIndex,
          initialBlock: block,
          initialOffset: offset,
        ),
      ),
    );
    try {
      await controller.reload();
    } catch (_) {
      // 书架刷新是尽力而为，阅读器已关闭不影响详情页。
    }
  }

  /// 右上多功能抽屉：与书架详情共用 [showUnifiedBookMoreMenu]
  /// （同一抽屉、同一项序，任何入口打开一致；不含清除
  /// Cookie——该项在终端页右上角）。未入架时隐藏编辑/置顶。
  Future<void> _showMore() async {
    final link = _item.extra['url'] ?? _item.id;
    final controller = context.read<LibraryController>();
    final shelfId = ExtensionStore.shelfBookId(ext.config.id, _item.id);
    final shelfItem = controller.allItems
        .where((e) => e.book.id == shelfId)
        .firstOrNull;
    final moreButtons = await _store.buttonsFor(ext, 'detail.more');
    if (!mounted) return;
    final action = await showUnifiedBookMoreMenu(
      context,
      title: _item.title,
      isExtension: true,
      onShelf: _onShelf,
      pinned: controller.isPinned(shelfId),
      readIsContinue: shelfItem != null && !shelfItem.isUnread,
      showEdit: _onShelf,
      showPin: _onShelf,
      extraItems: [
        for (final b in moreButtons)
          MoliMenuItem(
            key: ValueKey('ext-button-detail.more-${b.id}'),
            icon: Icons.extension_outlined,
            label: b.icon == null || b.icon!.isEmpty
                ? b.label
                : '${b.icon} ${b.label}',
            onTap: () => Navigator.pop(context, 'ext:${b.id}'),
          ),
      ],
    );
    if (!mounted || action == null) return;
    switch (action) {
      case 'read':
        // 有进度时按进度续读（入架与否同一路径），否则从头读。
        final progress = shelfItem?.progress;
        if (progress != null) {
          final book = await controller.repository.getBook(shelfId);
          if (!mounted) return;
          if (book != null) {
            await _openReaderAt(
              book,
              progress.chapterIndex,
              block: progress.blockIndex,
              offset: progress.charOffset,
            );
            break;
          }
        }
        await _openReader();
      case 'refresh':
        await _load();
      case 'copy':
        await Clipboard.setData(ClipboardData(text: '$link'));
        if (mounted) showMoliSnackBar(context, '链接已复制');
      case 'edit':
        final item = controller.allItems
            .where((e) => e.book.id == shelfId)
            .firstOrNull;
        if (item == null) {
          showMoliSnackBar(context, '书籍不在书架上');
        } else {
          await showEditBookSheet(context, item);
        }
      case 'pin':
        controller.togglePin(shelfId);
        if (mounted) {
          showMoliSnackBar(
            context,
            controller.isPinned(shelfId) ? '已置顶《${_item.title}》' : '已取消置顶',
          );
        }
      case 'shelf':
        await _toggleShelf();
      default:
        if (action.startsWith('ext:')) {
          final b = moreButtons
              .where((x) => x.id == action.substring(4))
              .firstOrNull;
          if (b != null) {
            await tapExtensionButton(
              context,
              store: _store,
              extension: ext,
              button: b,
              item: _item,
            );
          }
        }
    }
  }

  /// 开始/继续阅读：不指定章节时不传 initialChapter，容器
  /// 按已存进度恢复（预览/入架同一记录）；旧逻辑默认第 0
  /// 章，退出重进从头且落章保存把进度覆盖回 0。
  Future<void> _openReader({int? chapterIndex}) async {
    if (_chapters.isEmpty) {
      // 目录还没到：立即进占位页，目录+记录就绪后原位进容器，
      // 失败占位页原位重试，不卡在详情页等。
      final controller = context.read<LibraryController>();
      await Navigator.of(context).push(
        MoliPageRoute<void>(
          builder: (_) => MoliPendingLoaderPage(
            title: _item.title,
            load: () async {
              final bookId = await _ensureBook(quiet: true);
              if (bookId == null) throw StateError('打开失败');
              final book = await controller.repository.getBook(bookId);
              if (book == null) throw StateError('打开失败');
              return ReaderContainer(
                book: book,
                repository: controller.repository,
                initialChapter: chapterIndex,
              );
            },
          ),
        ),
      );
      try {
        await controller.reload();
      } catch (_) {}
      return;
    }
    final bookId = await _ensureBook();
    if (bookId == null || !mounted) return;
    final repository = context.read<LibraryController>().repository;
    final book = await repository.getBook(bookId);
    if (book == null || !mounted) return;
    if (chapterIndex == null) {
      final progress = await repository.getProgress(bookId);
      if (!mounted) return;
      await _openReaderAt(
        book,
        progress?.chapterIndex ?? 0,
        block: progress?.blockIndex,
        offset: progress?.charOffset,
      );
    } else {
      await _openReaderAt(book, chapterIndex);
    }
  }

  /// 换源（详情页）：书架键上方圆钮入口；先建预览/书架
  /// 记录拿到 Book 再开抽屉，成功原位换新来源详情。
  Future<void> _openChangeSource() async {
    if (_busy) return;
    final bookId = await _ensureBook();
    if (bookId == null || !mounted) return;
    final controller = context.read<LibraryController>();
    final book = await controller.repository.getBook(bookId);
    if (book == null || !mounted) return;
    final progress = await controller.repository.getProgress(bookId);
    if (!mounted) return;
    final chapterIndex = progress?.chapterIndex ?? 0;
    final result = await showChangeSourceSheet(
      context,
      store: _store,
      repository: controller.repository,
      book: book,
      currentChapterIndex: chapterIndex,
      currentChapterTitle: chapterIndex >= 0 && chapterIndex < _chapters.length
          ? _chapters[chapterIndex].title
          : '',
      type: ExtensionStore.effectiveBookType(ext, _item),
    );
    if (result == null || !mounted) return;
    await controller.reload();
    if (!mounted) return;
    await openExtensionItemDetail(
      context,
      store: _store,
      extension: result.candidate.extension,
      item: result.candidate.item,
      replace: true,
    );
  }

  Future<void> _tapButton(ExtensionButton button) async {
    final result = await _store.runtimeFor(ext).emit('button.tap', {
      'buttonId': button.id,
      'item': _item.toJson(),
    });
    if (!mounted) return;
    if (result is Map) {
      final copied = await applyExtensionCopyAction(result);
      if (!mounted) return;
      final openUrl = extensionOpenUrlRequestOf(result);
      if (openUrl != null) {
        await openExtensionUrl(
          context,
          openUrl,
          baseUrl: extensionBaseUrlOf(ext.config),
          cookieProvider: (uri) =>
              _store.runtimeFor(ext).cookieHeaderForUrl(uri.toString()),
          cookieSink: _store.runtimeFor(ext).syncBrowserCookies,
        );
        if (!mounted) return;
      } else if (result['toast'] != null) {
        showMoliSnackBar(context, '${result['toast']}');
      } else if (copied != null) {
        showMoliSnackBar(context, '已复制');
      }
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
    // 与书架详情同一共享骨架（MoliBookDetailScaffold）：只注入
    // 扩展数据/动作与正文分区；目录不在详情页平铺，底栏目录
    // 按钮打开阅读器目录抽屉（见 _openToc）。
    return MoliBookDetailScaffold(
      cover: ExtensionCoverImage(
        url: _item.cover,
        decrypt: _item.coverDecrypt ?? widget.extension.config.imageDecrypt,
        // 详情封面 124×170，按 3x 限解码。
        cacheWidth: 372,
        cacheHeight: 510,
        fallback: BookCover(
          title: _item.title,
          author: _item.author ?? '',
          seed: _item.id,
          borderRadius: BorderRadius.circular(10),
        ),
      ),
      title: _item.title,
      author: _item.author,
      tags: <String>{
        if (_item.kind != null && _item.kind!.isNotEmpty) _item.kind!,
        ..._item.tags,
      }.toList(),
      // 蓝色标签只留最新章节（完整章节信息）· 共 N 章，
      // 字数/评分不进蓝色标签（batch148）；扩展没给最新
      // 章时用已加载目录的最后一章补，目录还没拉完时
      // 章数标「已加载」不冒充总数。
      metaItems: [
        if (_item.latest != null)
          '最新：${_item.latest}'
        else if (_chapters.any((c) => !c.isVolume))
          '最新：${_chapters.lastWhere((c) => !c.isVolume).title}',
        if (_chapters.isNotEmpty)
          _loadingChapters
              ? '已加载 ${_chapters.where((c) => !c.isVolume).length} 章'
              : '共 ${_chapters.where((c) => !c.isVolume).length} 章',
      ],
      sourceLine:
          '来源：${ext.config.name}'
          '${_item.sourceName == null ? '' : ' · ${_item.sourceName}'}',
      intro: (_item.intro != null && _item.intro!.isNotEmpty)
          ? _item.intro
          : null,
      busy: _busy,
      onShelf: _onShelf,
      shelfKey: const ValueKey('extension-detail-add-shelf'),
      onShelfTap: _toggleShelf,
      changeSourceKey: const ValueKey('extension-detail-change-source'),
      onChangeSource: _openChangeSource,
      tocKey: const ValueKey('extension-detail-toc'),
      onToc: _openToc,
      readKey: const ValueKey('extension-detail-read'),
      readLabel:
          ExtensionStore.effectiveBookType(ext, _item) == 'audio' ||
              ExtensionStore.effectiveBookType(ext, _item) == 'video'
          ? (_hasProgress ? '继续播放' : '开始播放')
          : (_hasProgress ? '继续阅读' : '开始阅读'),
      onRead: () => _openReader(),
      moreKey: const ValueKey('extension-detail-more'),
      onMore: _showMore,
      children: [
        // 无 AnimatedSize：加载圈收起不做布局动画，不抢帧。
        _loadingDetail
            ? const Padding(
                padding: EdgeInsets.only(top: 16),
                child: MoliSpinnerSlot(height: 34),
              )
            : const SizedBox.shrink(),
        if (_detailError != null) ...[
          const SizedBox(height: 16),
          Text(
            '详情补全失败：$_detailError',
            textAlign: TextAlign.center,
            style: TextStyle(color: scheme.error),
          ),
        ],
        if (buttons.isNotEmpty) ...[
          const SizedBox(height: 20),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final b in buttons)
                OutlinedButton(
                  onPressed: () => _tapButton(b),
                  child: Text(b.label),
                ),
            ],
          ),
        ],
        // 自定义卡片（batch249）：与宝藏详情同渲染同动作
        // （button.tap / openUrl），排在按钮之后、sections 之前。
        if (_item.cards.isNotEmpty)
          ExtensionDetailCards(
            cards: _item.cards,
            imageDecrypt:
                _item.coverDecrypt ?? widget.extension.config.imageDecrypt,
            onAction: (action) => handleExtensionDetailCardAction(
              context,
              store: _store,
              extension: ext,
              item: _item,
              action: action,
            ),
          ),
        if (_item.htmlBlocks.isNotEmpty)
          ExtensionHtmlAreas(
            blocks: _item.htmlBlocks,
            store: _store,
            extension: ext,
            place: 'detail',
            item: _item,
          ),
        for (final section in _item.sections)
          MoliBookDetailSection(
            title: section.title,
            child: Column(
              children: [
                for (final item in section.items)
                  ExtensionItemTile(
                    item: item,
                    onTap: () => unawaited(
                      openExtensionItemDetail(
                        context,
                        store: _store,
                        extension: ext,
                        item: item,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        // 目录状态一行（不平铺章节）：加载中/失败可重试/为空提示；
        // 章节选择走底栏目录按钮打开的阅读器目录抽屉。
        if (_loadingChapters) ...[
          const SizedBox(height: 24),
          const Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              SizedBox(
                width: 18,
                height: 18,
                child: MoliSpinner(size: 20, strokeWidth: 2),
              ),
              SizedBox(width: 10),
              Text('目录加载中…'),
            ],
          ),
        ] else if (_chaptersError != null) ...[
          const SizedBox(height: 24),
          _ErrorState(message: _chaptersError!, onRetry: _loadChapters),
        ] else if (_chapters.isEmpty) ...[
          const SizedBox(height: 24),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Text('暂无目录'),
              IconButton(
                icon: const Icon(Icons.refresh_rounded),
                tooltip: '刷新目录',
                onPressed: _loadChapters,
              ),
            ],
          ),
        ],
      ],
    );
  }
}

// 供调试/测试序列化检查
String debugEncodeItem(ExtensionItem item) => jsonEncode(item.toJson());
