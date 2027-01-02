import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderEditable;
import 'package:flutter/services.dart';

import '../../core/app_theme.dart';
import '../../widgets/floating_button.dart';
import '../../widgets/moli_spinner.dart';
import '../../widgets/moli_dialog.dart';
import '../../widgets/moli_floating_page.dart';
import '../../widgets/moli_page_route.dart';
import '../../widgets/moli_sheet.dart';
import '../../widgets/moli_snackbar.dart';
import 'extension_config_patch.dart';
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

  @override
  void didUpdateWidget(ExtensionTerminalPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.extension.config.id != widget.extension.config.id ||
        oldWidget.extension.script != widget.extension.script) {
      _extension = widget.extension;
    }
  }

  /// 右上三点多功能抽屉（单这个扩展）：初始化扩展
  /// （batch235，替代旧「清除 Cookie」）。
  Future<void> _showMore() async {
    final action = await showMoliSheet<String>(
      context: context,
      builder: (ctx) => MoliMenuSheet(
        title: _extension.config.name,
        items: [
          MoliMenuItem(
            key: const ValueKey('extension-terminal-initialize'),
            icon: Icons.restart_alt_rounded,
            label: '初始化扩展',
            onTap: () => Navigator.pop(ctx, 'initialize'),
          ),
        ],
      ),
    );
    if (!mounted || action != 'initialize') return;
    final confirmed = await showMoliConfirmDialog(
      context,
      title: '初始化「${_extension.config.name}」？',
      content:
          '将清除这个扩展的全部运行状态：Cookie、本地存储、'
          '登录输入、筛选与子源选择、校验状态，并重置运行内存，'
          '下次打开像刚导入一样。\n\n'
          '扩展本体、启停、分组、宝藏与阅读进度不受影响，'
          '其它扩展也不受影响。内置浏览器与扩展+网页的全局 '
          'Cookie 无法按扩展隔离，不在此清理范围内。',
      confirmLabel: '初始化',
    );
    if (!mounted || !confirmed) return;
    try {
      await widget.store.initializeExtension(_extension.config.id);
      if (!mounted) return;
      showMoliSnackBar(context, '已初始化「${_extension.config.name}」');
    } catch (e) {
      if (mounted) showMoliSnackBar(context, '初始化扩展失败：$e');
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

  /// 编辑名称和注释（batch213，扩展/扩展+同一终端页）：
  /// 保存把 config.name/config.note 写回源码并持久化，
  /// 返回后从 store 重读，终端与列表同步新名/新注释。
  Future<void> _openEditNameNote() async {
    await Navigator.of(context).push(
      MoliPageRoute<void>(
        builder: (_) => ExtensionNameNoteEditPage(
          extension: _extension,
          store: widget.store,
        ),
      ),
    );
    final items = await widget.store.list();
    if (!mounted) return;
    for (final e in items) {
      if (e.config.id == _extension.config.id) {
        setState(() => _extension = e);
        break;
      }
    }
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
            config.version.isEmpty
                ? config.name
                : '${config.name} · v${config.version}',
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
          entry(
            key: const ValueKey('extension-terminal-open-name-note'),
            icon: Icons.edit_note_rounded,
            title: '编辑名称和注释',
            onTap: _openEditNameNote,
          ),
          // 作者注释板块：config.note（兼容 comment）填了才显示。
          if (config.note != null)
            Card(
              key: const ValueKey('extension-terminal-note'),
              margin: const EdgeInsets.only(bottom: 12),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.sticky_note_2_outlined,
                          size: 19,
                          color: scheme.primary,
                        ),
                        const SizedBox(width: 8),
                        Text(
                          '作者注释',
                          style: MoliType.serif(
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                            color: scheme.onSurface,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    // 边框高度随文字多少自适应，最低五行文字高
                    // （14.5 字号 × 1.55 行高 × 5 行）。
                    // 用普通 Text 不用 SelectableText：安卓上后者的
                    // 横向拖选手势带 eagerVictory，手指落在注释上稍
                    // 斜滑就抢走竞技场，整页滑不动（同编辑源码框）。
                    // 复制改长按复制全文，长按不挡纵向拖动滚动。
                    ConstrainedBox(
                      constraints: const BoxConstraints(
                        minHeight: 14.5 * 1.55 * 5,
                      ),
                      child: GestureDetector(
                        key: const ValueKey('extension-terminal-note-text'),
                        behavior: HitTestBehavior.opaque,
                        onLongPress: () async {
                          await Clipboard.setData(
                            ClipboardData(text: config.note!),
                          );
                          if (context.mounted) {
                            showMoliSnackBar(context, '已复制作者注释');
                          }
                        },
                        child: Text(
                          config.note!,
                          style: TextStyle(
                            fontSize: 14.5,
                            height: 1.55,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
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
}

/// 调试二级页：跑搜索→发现→详情→目录→正文全链（batch264：
/// 搜索/发现列前 20 本，详情/目录/正文只测前两本），面板逐行
/// 显示、右侧快速定位滑动条（同编辑源码）、自动滚动同行分类
/// 按钮快速定位各区域、可复制，重新调试先清面板；默认调试词
/// 「我的」可改。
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

  /// 自动滚底动画代次：突发追加多行时旧动画被新动画打断，
  /// 旧动画完成回调不得清掉程序滚动标记（否则监听误判手动
  /// 上滑关掉自动滚动，面板停在半路不到底）。
  int _autoScrollGeneration = 0;

  /// 右侧快速定位滑动条（batch264，同编辑源码）：拖动中显示
  /// 行号/百分比气泡；面板宽高供分类定位估算与底部留白。
  bool _draggingThumb = false;
  int? _thumbPointer;
  double _thumbGrabDy = 0;
  double? _thumbDragTop;
  double _panelWidth = 0;
  double _panelHeight = 0;

  /// 分类定位真实测量（batch265）：区域首行与已建行挂 GlobalKey，
  /// 估算跳转后按标题行实际渲染位置校正贴顶；标题行未建（懒
  /// 构建）时用已建行下标范围判断方向分段逼近。重新调试时清空，
  /// 避免旧行 key 与新行串位。
  final Map<String, GlobalKey> _sectionKeys = {};
  final Map<int, GlobalKey> _lineKeys = {};
  int _jumpGeneration = 0;

  /// 面板底部留一屏空白（batch265）：正文等末尾区域后面内容
  /// 不够一屏时也能把标题行滚到贴顶。真实底部 = 最大滚动量
  /// 减去这屏留白，自动滚动/滑动条/到底判定都按真实底部算，
  /// 不会滚进空白区。
  double _effectiveMaxExtent(ScrollPosition pos) {
    if (!pos.hasContentDimensions) return 0;
    final effective = pos.maxScrollExtent - _panelHeight;
    return effective > 0 ? effective : 0;
  }

  /// 自动滚动同行的分类快速定位按钮（batch264）。
  static const _sections = <(String, String)>[
    ('search', '搜索'),
    ('explore', '发现'),
    ('detail', '详情'),
    ('chapters', '目录'),
    ('content', '正文'),
  ];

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
    final atBottom = pos.pixels >= _effectiveMaxExtent(pos) - 40;
    if (atBottom != _autoScroll && mounted) {
      setState(() => _autoScroll = atBottom);
    }
  }

  void _appendLine(String line) {
    if (!mounted) return;
    setState(() => _lines.add(line));
    if (!_autoScroll) return;
    final generation = ++_autoScrollGeneration;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_panelScroll.hasClients || generation != _autoScrollGeneration) {
        return;
      }
      _programmaticScroll = true;
      var targetExtent = _effectiveMaxExtent(_panelScroll.position);
      void scrollToBottom() {
        if (!_panelScroll.hasClients) {
          _programmaticScroll = false;
          return;
        }
        _panelScroll
            .animateTo(
              _effectiveMaxExtent(_panelScroll.position),
              duration: const Duration(milliseconds: 120),
              curve: Curves.easeOut,
            )
            .whenComplete(() {
              if (generation != _autoScrollGeneration) return;
              // 突发追加多行时动画目标是旧底部，完成后若还没到
              // 新底部再滚一次，保证最后一行可见。
              if (_autoScroll &&
                  _panelScroll.hasClients &&
                  _effectiveMaxExtent(_panelScroll.position) >
                      targetExtent + 1) {
                targetExtent = _effectiveMaxExtent(_panelScroll.position);
                scrollToBottom();
              } else {
                _programmaticScroll = false;
              }
            });
      }

      scrollToBottom();
    });
  }

  /// 分类区域首行下标：▶ 开始行优先，跳过行（－）次之。
  int _sectionLineIndex(String label) {
    for (final prefix in ['▶', '－', '✓', '✗']) {
      final index = _lines.indexWhere((l) => l.startsWith('$prefix $label'));
      if (index >= 0) return index;
    }
    return -1;
  }

  /// 点分类按钮定位到该区域标题行并贴顶成为第一行（batch265）：
  /// 先按估算行高滚到附近，再用标题行 GlobalKey 的真实渲染
  /// 位置校正（ensureVisible + 实测偏差修正），估算偏差（字体
  /// 缩放、emoji 回退字体、长链接换行）不再决定落点。标题行
  /// 未建时按已建行下标范围分段逼近。详情/目录/正文两段时
  /// _sectionLineIndex 取第一段；跳过/失败行同理贴顶。
  Future<void> _jumpToSection(String label) async {
    final index = _sectionLineIndex(label);
    if (index < 0 || !_panelScroll.hasClients) return;
    final generation = ++_jumpGeneration;
    // 估算只作初跳落点：带上真机字体缩放，偏差由后面实测校正。
    final textWidth = (_panelWidth - 46).clamp(80.0, 2000.0);
    const style = TextStyle(
      fontFamily: 'monospace',
      fontSize: 12.5,
      height: 1.45,
    );
    final textScaler = MediaQuery.textScalerOf(context);
    var offset = 12.0; // ListView 顶部 padding
    for (var i = 0; i < index; i++) {
      final painter = TextPainter(
        text: TextSpan(text: _lines[i].isEmpty ? ' ' : _lines[i], style: style),
        textDirection: TextDirection.ltr,
        textScaler: textScaler,
      )..layout(maxWidth: textWidth);
      offset += painter.height;
      painter.dispose();
    }
    setState(() => _autoScroll = false);
    _programmaticScroll = true;
    try {
      final pos = _panelScroll.position;
      await _panelScroll.animateTo(
        offset.clamp(pos.minScrollExtent, pos.maxScrollExtent),
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOut,
      );
      var usedEnsureVisible = false;
      for (var iter = 0; iter < 40; iter++) {
        if (!mounted || generation != _jumpGeneration) return;
        await WidgetsBinding.instance.endOfFrame;
        if (!mounted || generation != _jumpGeneration) return;
        if (!_panelScroll.hasClients) return;
        final position = _panelScroll.position;
        final headerContext = _sectionKeys[label]?.currentContext;
        if (headerContext != null && headerContext.mounted) {
          if (!usedEnsureVisible) {
            usedEnsureVisible = true;
            await Scrollable.ensureVisible(
              headerContext,
              alignment: 0,
              duration: const Duration(milliseconds: 140),
              curve: Curves.easeOut,
            );
            if (!mounted || generation != _jumpGeneration) return;
            await WidgetsBinding.instance.endOfFrame;
            if (!mounted || generation != _jumpGeneration) return;
          }
          // 实测标题行顶与视口顶的偏差，直接修正到贴顶；
          // ensureVisible 可能留顶部 padding 的空隙，这里补齐，
          // 也不露出上一区域的行、不半行截断。
          final delta = _headerTopDelta(label);
          if (delta == null || delta.abs() <= 0.5) break;
          final p = _panelScroll.position;
          final target = (p.pixels + delta).clamp(
            p.minScrollExtent,
            p.maxScrollExtent,
          );
          if ((target - p.pixels).abs() <= 0.5) break;
          _panelScroll.jumpTo(target);
          continue;
        }
        // 标题行还没建出来：看已建行下标范围，朝目标方向
        // 分段逼近（每段近一屏），建出来后走上面的实测校正。
        int? minBuilt;
        int? maxBuilt;
        for (final entry in _lineKeys.entries) {
          if (entry.value.currentContext == null) continue;
          if (minBuilt == null || entry.key < minBuilt) minBuilt = entry.key;
          if (maxBuilt == null || entry.key > maxBuilt) maxBuilt = entry.key;
        }
        if (minBuilt == null || maxBuilt == null) break;
        final step = position.viewportDimension * 0.9;
        if (index > maxBuilt) {
          _panelScroll.jumpTo(
            (position.pixels + step).clamp(
              position.minScrollExtent,
              position.maxScrollExtent,
            ),
          );
        } else if (index < minBuilt) {
          _panelScroll.jumpTo(
            (position.pixels - step).clamp(
              position.minScrollExtent,
              position.maxScrollExtent,
            ),
          );
        } else {
          break;
        }
      }
    } finally {
      if (generation == _jumpGeneration) {
        _programmaticScroll = false;
        if (mounted && _panelScroll.hasClients) {
          final p = _panelScroll.position;
          setState(() => _autoScroll = p.pixels >= _effectiveMaxExtent(p) - 40);
        }
      }
    }
  }

  /// 标题行顶边与面板视口顶边的实测偏差（正=标题在视口顶
  /// 下方、需向下滚；负=标题被滚出顶部）。取不到返回 null。
  double? _headerTopDelta(String label) {
    final headerContext = _sectionKeys[label]?.currentContext;
    if (headerContext == null || !_panelScroll.hasClients) return null;
    final headerBox = headerContext.findRenderObject() as RenderBox?;
    final viewportContext = _panelScroll.position.context.storageContext;
    final viewportBox = viewportContext.findRenderObject() as RenderBox?;
    if (headerBox == null ||
        viewportBox == null ||
        !headerBox.hasSize ||
        !viewportBox.hasSize) {
      return null;
    }
    final headerTop = headerBox.localToGlobal(Offset.zero).dy;
    final viewportTop = viewportBox.localToGlobal(Offset.zero).dy;
    return headerTop - viewportTop;
  }

  /// 滑动条拖到轨道比例处，面板同步跳转（同编辑源码）。
  void _jumpToFraction(double fraction) {
    if (!_panelScroll.hasClients) return;
    final pos = _panelScroll.position;
    final effective = _effectiveMaxExtent(pos);
    if (!pos.hasContentDimensions || effective <= 0) return;
    _panelScroll.jumpTo(
      (fraction.clamp(0.0, 1.0) * effective).clamp(
        pos.minScrollExtent,
        effective,
      ),
    );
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
      _sectionKeys.clear();
      _lineKeys.clear();
      _jumpGeneration++;
      _autoScroll = true;
    });
    try {
      final result = await widget.store.debugExtension(
        widget.extension,
        keyword,
        onLine: _appendLine,
      );
      // 手动调试全过：校验标记转正常并落盘（batch169）。
      if (result.total > 0 && result.passed == result.total) {
        await widget.store.saveValidationResult(
          widget.extension,
          ExtensionValidationResult(
            ok: true,
            message: '手动调试通过 ${result.passed}/${result.total}',
            checkedAt: DateTime.now().millisecondsSinceEpoch,
            scriptFingerprint: ExtensionStore.scriptFingerprint(
              widget.extension.script,
            ),
          ),
        );
      }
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

  /// 分类快速定位按钮：区域已出现才可点。
  Widget _sectionButton(BuildContext context, String id, String label) {
    final scheme = Theme.of(context).colorScheme;
    final enabled = _sectionLineIndex(label) >= 0;
    return OutlinedButton(
      key: ValueKey('extension-terminal-jump-$id'),
      onPressed: enabled ? () => _jumpToSection(label) : null,
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(0, 30),
        padding: const EdgeInsets.symmetric(horizontal: 8),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        visualDensity: VisualDensity.compact,
        foregroundColor: scheme.primary,
        side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.8)),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(999)),
        textStyle: MoliType.sans(fontSize: 12.5, fontWeight: FontWeight.w600),
      ),
      child: Text(label),
    );
  }

  /// 输出框右侧快速定位滑动条（batch264）：轨道+手柄+拖动气泡，
  /// 与编辑源码同款；内容不超一屏不显示。
  Widget _buildDebugFastScrollThumb(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Positioned(
      top: 8,
      bottom: 8,
      right: 2,
      width: 150,
      child: ListenableBuilder(
        listenable: _panelScroll,
        builder: (context, _) {
          if (!_panelScroll.hasClients) return const SizedBox.shrink();
          final pos = _panelScroll.position;
          final effectiveMax = _effectiveMaxExtent(pos);
          if (!pos.hasContentDimensions || effectiveMax <= 0) {
            return const SizedBox.shrink();
          }
          final fraction = (pos.pixels / effectiveMax).clamp(0.0, 1.0);
          final lines = _lines.length;
          final line = lines <= 1 ? 1 : (fraction * (lines - 1)).round() + 1;
          return LayoutBuilder(
            builder: (context, constraints) {
              final trackH = constraints.maxHeight;
              final viewportRatio =
                  pos.viewportDimension /
                  (pos.viewportDimension + effectiveMax);
              final thumbH = (trackH * viewportRatio).clamp(40.0, 96.0);
              // batch320：拖动中手柄位置由手指直接驱动。
              final thumbTop = (_draggingThumb && _thumbDragTop != null)
                  ? _thumbDragTop!.clamp(0.0, trackH - thumbH)
                  : fraction * (trackH - thumbH);
              void handleAt(double localDy) {
                final top = (localDy - _thumbGrabDy).clamp(
                  0.0,
                  trackH - thumbH,
                );
                _thumbDragTop = top;
                _jumpToFraction(
                  trackH - thumbH <= 0 ? 0 : top / (trackH - thumbH),
                );
              }

              return Stack(
                clipBehavior: Clip.none,
                children: [
                  if (_draggingThumb)
                    Positioned(
                      top: (thumbTop + thumbH / 2 - 16).clamp(0.0, trackH - 32),
                      right: 54,
                      child: Container(
                        key: const ValueKey('extension-debug-scroll-bubble'),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: scheme.primary,
                          borderRadius: BorderRadius.circular(999),
                          boxShadow: [
                            BoxShadow(
                              color: scheme.shadow.withValues(alpha: 0.18),
                              blurRadius: 10,
                              offset: const Offset(0, 3),
                            ),
                          ],
                        ),
                        child: Text(
                          '第 $line / $lines 行 · ${(fraction * 100).round()}%',
                          style: MoliType.sans(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: scheme.onPrimary,
                          ),
                        ),
                      ),
                    ),
                  Positioned(
                    top: 0,
                    bottom: 0,
                    right: 0,
                    width: 48,
                    child: Listener(
                      key: const ValueKey('extension-debug-fast-scroll'),
                      behavior: HitTestBehavior.opaque,
                      onPointerDown: (e) {
                        _thumbPointer = e.pointer;
                        setState(() => _draggingThumb = true);
                        final dy = e.localPosition.dy;
                        if (dy >= thumbTop && dy <= thumbTop + thumbH) {
                          _thumbGrabDy = dy - thumbTop;
                          _thumbDragTop = thumbTop;
                        } else {
                          _thumbGrabDy = thumbH / 2;
                          handleAt(dy);
                        }
                      },
                      onPointerMove: (e) {
                        if (e.pointer == _thumbPointer) {
                          handleAt(e.localPosition.dy);
                        }
                      },
                      onPointerUp: (e) {
                        if (e.pointer == _thumbPointer) {
                          _thumbPointer = null;
                          _thumbDragTop = null;
                          setState(() => _draggingThumb = false);
                        }
                      },
                      onPointerCancel: (e) {
                        if (e.pointer == _thumbPointer) {
                          _thumbPointer = null;
                          _thumbDragTop = null;
                          setState(() => _draggingThumb = false);
                        }
                      },
                      child: Stack(
                        children: [
                          Positioned(
                            top: 0,
                            bottom: 0,
                            right: 13,
                            width: 4,
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                color: scheme.outlineVariant.withValues(
                                  alpha: 0.45,
                                ),
                                borderRadius: BorderRadius.circular(999),
                              ),
                            ),
                          ),
                          Positioned(
                            top: thumbTop,
                            right: _draggingThumb ? 6 : 9,
                            width: _draggingThumb ? 18 : 12,
                            height: thumbH,
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                color: scheme.primary.withValues(
                                  alpha: _draggingThumb ? 1 : 0.75,
                                ),
                                borderRadius: BorderRadius.circular(999),
                                boxShadow: [
                                  BoxShadow(
                                    color: scheme.shadow.withValues(
                                      alpha: 0.16,
                                    ),
                                    blurRadius: 6,
                                    offset: const Offset(0, 2),
                                  ),
                                ],
                              ),
                              child: Icon(
                                Icons.unfold_more_rounded,
                                size: 14,
                                color: scheme.onPrimary,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              );
            },
          );
        },
      ),
    );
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
                          child: MoliSpinner(size: 20, strokeWidth: 2),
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
                            _effectiveMaxExtent(_panelScroll.position),
                            duration: const Duration(milliseconds: 200),
                            curve: Curves.easeOut,
                          )
                          .whenComplete(() => _programmaticScroll = false);
                    }
                  },
                ),
                // batch264：自动滚动开关右边同行放各分类快速定位
                // 按钮，点按滚到该区域首行；区域还没跑到时置灰。
                Expanded(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        for (final (id, label) in _sections) ...[
                          _sectionButton(context, id, label),
                          const SizedBox(width: 6),
                        ],
                        // 行数不占同行宽度（滑动条气泡里有总行数），
                        // 保证五个分类按钮一屏完整显示不被挤出。
                      ],
                    ),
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
                    // 长按单行也可复制该行。右侧快速定位滑动条同编辑
                    // 源码（batch264），文字右侧留位不被滑动条压住。
                    : LayoutBuilder(
                        builder: (context, constraints) {
                          _panelWidth = constraints.maxWidth;
                          _panelHeight = constraints.maxHeight;
                          // 区域首行下标 -> 分类名（batch265 定位
                          // 测量标记只挂首行，两段取第一段）。
                          final sectionAt = <int, String>{
                            for (final (_, label) in _sections)
                              if (_sectionLineIndex(label) >= 0)
                                _sectionLineIndex(label): label,
                          };
                          return Stack(
                            children: [
                              ListView.builder(
                                key: const ValueKey(
                                  'extension-terminal-panel-text',
                                ),
                                controller: _panelScroll,
                                physics: const AlwaysScrollableScrollPhysics(),
                                // 底部留一屏空白（batch265）：末尾
                                // 区域标题行也能滚到贴顶；真实底部
                                // 按 _effectiveMaxExtent 算，不滚
                                // 进空白。
                                padding: EdgeInsets.fromLTRB(
                                  12,
                                  12,
                                  34,
                                  12 + constraints.maxHeight,
                                ),
                                itemCount: _lines.length,
                                itemBuilder: (context, i) {
                                  final sectionLabel = sectionAt[i];
                                  final lineKey = sectionLabel != null
                                      ? _sectionKeys.putIfAbsent(
                                          sectionLabel,
                                          GlobalKey.new,
                                        )
                                      : _lineKeys.putIfAbsent(i, GlobalKey.new);
                                  if (sectionLabel != null) {
                                    _lineKeys[i] = lineKey;
                                  }
                                  return GestureDetector(
                                    onLongPress: () async {
                                      await Clipboard.setData(
                                        ClipboardData(text: _lines[i]),
                                      );
                                      if (context.mounted) {
                                        showMoliSnackBar(context, '已复制该行');
                                      }
                                    },
                                    child: Text(
                                      _lines[i],
                                      key: lineKey,
                                      style: mono,
                                    ),
                                  );
                                },
                              ),
                              _buildDebugFastScrollThumb(context),
                            ],
                          );
                        },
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

/// batch274 分块编辑器的一块：约 150 行一个独立 TextField，
/// 只排版当前块；未建块用按折行算出的等高占位。
class _SourceChunk {
  _SourceChunk(String text, this.lineCount)
    : controller = TextEditingController(text: text);

  final TextEditingController controller;
  late final FocusNode focusNode;

  /// 定位本块 RenderEditable 做真实坐标映射（batch286）。
  final GlobalKey fieldKey = GlobalKey();
  int lineCount;
  int visualLines = 0;

  String get text => controller.text;
}

class _ExtensionSourceEditPageState extends State<ExtensionSourceEditPage> {
  static const int _chunkLines = 150;

  late InstalledExtension _extension;
  final _pageScroll = ScrollController();
  final _editorKey = GlobalKey();
  bool _saving = false;
  String? _saveError;
  bool _sourceDirty = false;

  /// batch243：整份源码塞进编辑框的首帧文本布局不压转场期，
  /// 转场落定才建编辑框（此前只出页眉+加载圈）。
  final _entranceGate = EntranceRebuildGate();

  void _rebuild() {
    if (mounted) setState(() {});
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _entranceGate.arm(context, _rebuild);
    if (!_entranceGate.settled) _entranceGate.request(_rebuild);
  }

  // ---- 分块数据 ----
  final List<_SourceChunk> _chunks = [];
  int _totalLines = 1;
  int _visibleFirst = 0;
  int _visibleLast = 2;
  int? _focusedChunk;

  // 排版度量（宽度/字体缩放变化时重算）。
  double _charWidth = 7.5;
  double _lineHeight = 18.125;
  int _capacity = 40;
  double _metricsWidth = 0;
  double _metricsScale = 0;
  double _contentWidth = 0;

  // 跨块选区（全局字符偏移）。
  TextRange? _globalSelection;
  int? _selectionAnchor;
  Timer? _edgeScrollTimer;
  Offset _lastSelectionPointer = Offset.zero;

  /// 快速定位滚轮拖动中：显示行号/百分比气泡。
  bool _draggingThumb = false;
  int? _thumbPointer;
  int _thumbTargetLine = 1;
  // batch320：抓取偏移（按下点在手柄内的位置）与拖动中手柄
  // 顶部位置。按下手柄不跳，手柄跟手指 1:1。
  double _thumbGrabDy = 0;
  double? _thumbDragTop;
  // 逐行视觉行数缓存（真实排版口径，度量变化时清）。
  final Map<String, int> _lineVisualCache = {};

  // 整页滚动手动接管（同 batch272 前口径）：ListView 禁用自身
  // 拖拽，由 Listener 判定纵向拖动后手动滚动；长按进入选区
  // 模式（batch274 跨块选区），点按放光标。
  int? _dragPointer;
  Offset _dragStart = Offset.zero;
  Offset _dragLast = Offset.zero;
  Duration _dragDownStamp = Duration.zero;
  bool _dragMoved = false;
  bool _dragSelectionMode = false;
  bool _dragScrolling = false;
  VelocityTracker? _dragVelocity;

  // ---------- 基础工具 ----------

  String _globalText() => _chunks.map((c) => c.text).join('\n');

  int get _globalLength =>
      _chunks.fold(0, (sum, c) => sum + c.text.length) + _chunks.length - 1;

  /// 第 [index] 块在全局文本中的起始偏移/起始行（0 基）。
  ({int offset, int line}) _chunkStart(int index) {
    var offset = 0;
    var line = 0;
    for (var i = 0; i < index; i++) {
      offset += _chunks[i].text.length + 1;
      line += _chunks[i].lineCount;
    }
    return (offset: offset, line: line);
  }

  _SourceChunk _makeChunk(String text, int lineCount) {
    final chunk = _SourceChunk(text, lineCount);
    chunk.focusNode = FocusNode();
    chunk.focusNode.addListener(() {
      if (chunk.focusNode.hasFocus) {
        _focusedChunk = _chunks.indexOf(chunk);
      }
    });
    chunk.controller.addListener(() => _onChunkChanged(chunk));
    return chunk;
  }

  void _disposeChunk(_SourceChunk chunk) {
    chunk.controller.dispose();
    chunk.focusNode.dispose();
  }

  List<_SourceChunk> _splitIntoChunks(String text) {
    final lines = text.split('\n');
    final result = <_SourceChunk>[];
    for (var i = 0; i < lines.length; i += _chunkLines) {
      final end = (i + _chunkLines).clamp(0, lines.length);
      result.add(_makeChunk(lines.sublist(i, end).join('\n'), end - i));
    }
    if (result.isEmpty) result.add(_makeChunk('', 1));
    return result;
  }

  void _recountTotals() {
    _totalLines = _chunks.fold(0, (sum, c) => sum + c.lineCount);
  }

  // ---------- 折行与块高 ----------

  int _runeWidth(int rune) {
    if (rune == 0x09) return 4; // tab
    if (rune < 0x1100) return 1;
    // 宽字符（CJK/全角等）近似 2 格。
    if ((rune >= 0x1100 && rune <= 0x115F) ||
        (rune >= 0x2E80 && rune <= 0xA4CF) ||
        (rune >= 0xAC00 && rune <= 0xD7A3) ||
        (rune >= 0xF900 && rune <= 0xFAFF) ||
        (rune >= 0xFE30 && rune <= 0xFE6F) ||
        (rune >= 0xFF00 && rune <= 0xFF60) ||
        (rune >= 0x20000 && rune <= 0x3FFFD)) {
      return 2;
    }
    return 1;
  }

  static const _breakAfter = ' \t/.,;:()[]{}<>=+-*&|!?\'"`\\';

  /// 一逻辑行的视觉行数：按可断点贪心模拟 Flutter 折行。
  int _visualLinesOfLine(String line) {
    if (line.isEmpty) return 1;
    final capacity = _capacity;
    var visual = 1;
    var col = 0;
    var segmentWidth = 0;
    void flushSegment() {
      if (segmentWidth == 0) return;
      if (col > 0 && col + segmentWidth > capacity) {
        visual++;
        col = 0;
      }
      // 超长段硬断。
      while (segmentWidth > capacity) {
        visual++;
        segmentWidth -= capacity;
      }
      col += segmentWidth;
      segmentWidth = 0;
    }

    for (final rune in line.runes) {
      segmentWidth += _runeWidth(rune);
      if (_breakAfter.contains(String.fromCharCode(rune))) {
        flushSegment();
      }
    }
    flushSegment();
    return visual;
  }

  /// 一逻辑行视觉行数（真实排版口径，同 _measureChunk）：
  /// batch320 行高统一，_lineAtY 不再用旧贪心估算，
  /// 与块高同一 TextPainter 口径。度量未就绪退回贪心。
  int _visualLinesMeasured(String line) {
    if (_contentWidth <= 0 || _metricsScale <= 0) {
      return _visualLinesOfLine(line);
    }
    final cached = _lineVisualCache[line];
    if (cached != null) return cached;
    final painter = TextPainter(
      text: TextSpan(
        text: line.isEmpty ? ' ' : line,
        style: TextStyle(
          fontFamily: 'monospace',
          fontSize: 12.5 * _metricsScale,
          height: 1.45,
        ),
      ),
      textDirection: TextDirection.ltr,
      textScaler: TextScaler.noScaling,
    )..layout(maxWidth: _contentWidth);
    final visual = painter.computeLineMetrics().length;
    painter.dispose();
    if (_lineVisualCache.length > 20000) _lineVisualCache.clear();
    _lineVisualCache[line] = visual;
    return visual;
  }

  void _measureChunk(_SourceChunk chunk) {
    // batch286：用真实 TextPainter 按编辑框同字体/同宽排版
    // 数视觉行，块高与 TextField 实际排版一致。旧贪心模拟
    // 与真实折行（词边界/标点/CJK 实际字宽/tab）在长行上
    // 逐行累积偏差，点按落点差很多行。度量未就绪时退回模拟。
    if (_contentWidth > 0 && _metricsScale > 0) {
      final painter = TextPainter(
        text: TextSpan(
          text: chunk.text.isEmpty ? ' ' : chunk.text,
          style: TextStyle(
            fontFamily: 'monospace',
            fontSize: 12.5 * _metricsScale,
            height: 1.45,
          ),
        ),
        textDirection: TextDirection.ltr,
        textScaler: TextScaler.noScaling,
      )..layout(maxWidth: _contentWidth);
      chunk.visualLines = painter.computeLineMetrics().length;
      painter.dispose();
      return;
    }
    var visual = 0;
    for (final line in chunk.text.split('\n')) {
      visual += _visualLinesOfLine(line);
    }
    chunk.visualLines = visual;
  }

  double _chunkHeight(int index) {
    final chunk = _chunks[index];
    var height = chunk.visualLines * _lineHeight;
    if (index == 0) height += 12;
    if (index == _chunks.length - 1) {
      height += 12;
      final totalVisual = _chunks.fold(0, (s, c) => s + c.visualLines);
      if (totalVisual < 12) height += (12 - totalVisual) * _lineHeight;
    }
    return height;
  }

  /// 编辑区内 y 像素 -> 逻辑行（1 基）与行内视觉行偏移。
  ({int line, double yInLine}) _lineAtY(double y) {
    var remaining = y - 12; // 首块上内边距
    if (remaining < 0) remaining = 0;
    var line = 1;
    for (var i = 0; i < _chunks.length; i++) {
      final chunkVisualHeight = _chunks[i].visualLines * _lineHeight;
      if (remaining < chunkVisualHeight || i == _chunks.length - 1) {
        for (final text in _chunks[i].text.split('\n')) {
          final visual = _visualLinesMeasured(text);
          final h = visual * _lineHeight;
          if (remaining < h) return (line: line, yInLine: remaining);
          remaining -= h;
          line++;
        }
        return (line: _totalLines, yInLine: 0);
      }
      remaining -= chunkVisualHeight;
      line += _chunks[i].lineCount;
    }
    return (line: _totalLines, yInLine: 0);
  }

  void _ensureMetrics(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final scale = MediaQuery.textScalerOf(context).scale(12.5) / 12.5;
    if (width == _metricsWidth && scale == _metricsScale) return;
    _metricsWidth = width;
    _metricsScale = scale;
    _lineVisualCache.clear();
    _lineHeight = 12.5 * scale * 1.45;
    final painter = TextPainter(
      text: TextSpan(
        text: 'M' * 20,
        style: TextStyle(fontFamily: 'monospace', fontSize: 12.5 * scale),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    _charWidth = painter.width / 20;
    painter.dispose();
    // 内容宽 = 屏宽 - 页边距 16 - 滚轮留位 34 - 框内边距 24。
    final contentWidth = width - 16 - 34 - 24;
    _contentWidth = contentWidth;
    _capacity = (contentWidth / _charWidth).floor().clamp(8, 400);
    for (final chunk in _chunks) {
      _measureChunk(chunk);
    }
  }

  // ---------- 编辑与重分块 ----------

  void _onChunkChanged(_SourceChunk chunk) {
    if (!_chunks.contains(chunk)) return;
    final lines = '\n'.allMatches(chunk.text).length + 1;
    final lineChanged = lines != chunk.lineCount;
    chunk.lineCount = lines;
    if (lineChanged) {
      _recountTotals();
      _measureChunk(chunk);
    }
    // 脏判定：长度不同必脏；同长才拼全文对比（只在同长时）。
    final dirty =
        _globalLength != _extension.script.length ||
        _globalText() != _extension.script;
    if ((dirty != _sourceDirty || lineChanged) && mounted) {
      setState(() => _sourceDirty = dirty);
    }
    // 块长得过大时拆分，避免单块排版变重。
    if (lines > _chunkLines * 3 ~/ 2 && mounted) {
      final index = _chunks.indexOf(chunk);
      final cursor = chunk.controller.selection.baseOffset;
      final start = _chunkStart(index).offset;
      _replaceChunks(index, index, chunk.text, start + cursor);
    }
  }

  /// 用 [newText] 替换 [first]..[last] 块并重分块，光标落到
  /// 全局偏移 [cursorOffset]，焦点跟随。
  void _replaceChunks(int first, int last, String newText, int cursorOffset) {
    final old = _chunks.sublist(first, last + 1);
    final fresh = _splitIntoChunks(newText);
    for (final chunk in fresh) {
      _measureChunk(chunk);
    }
    setState(() {
      _chunks.replaceRange(first, last + 1, fresh);
      _recountTotals();
      _globalSelection = null;
      _selectionAnchor = null;
      _sourceDirty =
          _globalLength != _extension.script.length ||
          _globalText() != _extension.script;
    });
    for (final chunk in old) {
      _disposeChunk(chunk);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _focusAtGlobalOffset(cursorOffset);
      _updateVisible();
    });
  }

  void _focusAtGlobalOffset(int offset) {
    var remaining = offset;
    for (var i = 0; i < _chunks.length; i++) {
      final len = _chunks[i].text.length;
      if (remaining <= len || i == _chunks.length - 1) {
        _focusedChunk = i;
        if (i < _visibleFirst || i > _visibleLast) {
          setState(() {
            _visibleFirst = (i - 1).clamp(0, _chunks.length - 1);
            _visibleLast = (i + 1).clamp(0, _chunks.length - 1);
          });
        }
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          final chunk = _chunks[i];
          // 先落选区再聚焦（batch280）：选区有效时获焦不重置，
          // 光标在点击行立即可见闪烁，不停在无选区无光标态。
          chunk.controller.selection = TextSelection.collapsed(
            offset: remaining.clamp(0, len),
          );
          chunk.focusNode.requestFocus();
        });
        return;
      }
      remaining -= len + 1;
    }
  }

  bool _hardwareKey(KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return false;
    final index = _chunks.indexWhere((c) => c.focusNode.hasFocus);
    if (index < 0) return false;
    final chunk = _chunks[index];
    final selection = chunk.controller.selection;
    // 跨块选区删除。
    final global = _globalSelection;
    if (global != null &&
        !global.isCollapsed &&
        (event.logicalKey == LogicalKeyboardKey.backspace ||
            event.logicalKey == LogicalKeyboardKey.delete)) {
      _deleteGlobalRange(global);
      return true;
    }
    if (!selection.isValid || !selection.isCollapsed) {
      return false;
    }
    // 块首退格：删掉与上一块之间的换行（合并两行）。
    if (event.logicalKey == LogicalKeyboardKey.backspace &&
        selection.baseOffset == 0 &&
        index > 0) {
      final prev = _chunks[index - 1];
      final combined = '${prev.text}\n${chunk.text}';
      final cursor = _chunkStart(index - 1).offset + prev.text.length;
      _replaceChunks(
        index - 1,
        index,
        combined.replaceRange(prev.text.length, prev.text.length + 1, ''),
        cursor,
      );
      return true;
    }
    // 块尾 Delete：删掉与下一块之间的换行。
    if (event.logicalKey == LogicalKeyboardKey.delete &&
        selection.baseOffset == chunk.text.length &&
        index < _chunks.length - 1) {
      final next = _chunks[index + 1];
      final combined = '${chunk.text}\n${next.text}';
      final cursor = _chunkStart(index).offset + chunk.text.length;
      _replaceChunks(
        index,
        index + 1,
        combined.replaceRange(chunk.text.length, chunk.text.length + 1, ''),
        cursor,
      );
      return true;
    }
    return false;
  }

  void _deleteGlobalRange(TextRange range) {
    final text = _globalText();
    final start = range.start.clamp(0, text.length);
    final end = range.end.clamp(0, text.length);
    // 只重分块受影响的块区间。
    var first = 0;
    var last = _chunks.length - 1;
    var acc = 0;
    for (var i = 0; i < _chunks.length; i++) {
      final chunkEnd = acc + _chunks[i].text.length;
      if (start > chunkEnd) first = i + 1;
      if (end <= chunkEnd) {
        last = i;
        break;
      }
      acc = chunkEnd + 1;
    }
    final regionStart = _chunkStart(first).offset;
    final regionText = _chunks
        .sublist(first, last + 1)
        .map((c) => c.text)
        .join('\n');
    final localStart = start - regionStart;
    final localEnd = end - regionStart;
    _replaceChunks(
      first,
      last,
      regionText.replaceRange(localStart, localEnd, ''),
      start,
    );
  }

  // ---------- 跨块选区 ----------

  /// 本块真实 RenderEditable（已建块才有）。
  RenderEditable? _renderEditableOf(_SourceChunk chunk) {
    final root = chunk.fieldKey.currentContext?.findRenderObject();
    if (root == null) return null;
    RenderEditable? found;
    void visit(RenderObject node) {
      if (found != null) return;
      if (node is RenderEditable) {
        found = node;
        return;
      }
      node.visitChildren(visit);
    }

    visit(root);
    return found;
  }

  /// 全局指针位置 -> 全局字符偏移。
  int? _offsetAtGlobalPoint(Offset globalPoint) {
    final box = _editorKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return null;
    final local = box.globalToLocal(globalPoint);
    // batch286：优先真实坐标映射。块定位按布局块高（与
    // SizedBox 占位一致），块内用 RenderEditable 按真实
    // 折行/字宽/tab/字体缩放换算，落点与手指一致。旧估算
    // （容量取整+每视觉行满容量推列）长行折行后逐行漂移，
    // 仅在块未建（占位区拖选）时兜底。
    var chunkTop = 0.0;
    var chunkStart = 0;
    for (var i = 0; i < _chunks.length; i++) {
      final height = _chunkHeight(i);
      final isLast = i == _chunks.length - 1;
      if (local.dy < chunkTop + height || isLast) {
        final editable = _renderEditableOf(_chunks[i]);
        if (editable != null && editable.hasSize) {
          final position = editable.getPositionForPoint(globalPoint);
          return chunkStart +
              position.offset.clamp(0, _chunks[i].text.length).toInt();
        }
        break;
      }
      chunkTop += height;
      chunkStart += _chunks[i].text.length + 1;
    }
    final at = _lineAtY(local.dy);
    final visualRow = (at.yInLine / _lineHeight).floor();
    final colChars = ((local.dx - 12) / _charWidth).round().clamp(0, _capacity);
    // 定位到逻辑行起始偏移。
    var line = 1;
    var offset = 0;
    for (var i = 0; i < _chunks.length; i++) {
      final chunkLines = _chunks[i].text.split('\n');
      for (final text in chunkLines) {
        if (line == at.line) {
          final col = (visualRow * _capacity + colChars).clamp(0, text.length);
          return offset + col;
        }
        offset += text.length + 1;
        line++;
      }
    }
    return _globalLength;
  }

  void _applyGlobalSelection() {
    final range = _globalSelection;
    for (var i = 0; i < _chunks.length; i++) {
      if (i < _visibleFirst || i > _visibleLast) continue;
      final chunk = _chunks[i];
      final start = _chunkStart(i).offset;
      final end = start + chunk.text.length;
      if (range == null || range.end <= start || range.start >= end) {
        final sel = chunk.controller.selection;
        if (sel.isValid && !sel.isCollapsed) {
          chunk.controller.selection = TextSelection.collapsed(
            offset: sel.baseOffset.clamp(0, chunk.text.length),
          );
        }
      } else {
        chunk.controller.selection = TextSelection(
          baseOffset: (range.start - start).clamp(0, chunk.text.length),
          extentOffset: (range.end - start).clamp(0, chunk.text.length),
        );
      }
    }
  }

  void _extendSelectionTo(Offset globalPoint) {
    final anchor = _selectionAnchor;
    final offset = _offsetAtGlobalPoint(globalPoint);
    if (anchor == null || offset == null) return;
    final range = TextRange(
      start: anchor < offset ? anchor : offset,
      end: anchor < offset ? offset : anchor,
    );
    if (range != _globalSelection) {
      setState(() => _globalSelection = range);
      _applyGlobalSelection();
    }
  }

  void _selectWordAt(int offset) {
    final text = _globalText();
    if (text.isEmpty) return;
    final at = offset.clamp(0, text.length - 1);
    bool isWord(int i) =>
        i >= 0 && i < text.length && RegExp(r'[A-Za-z0-9_$]').hasMatch(text[i]);
    if (!isWord(at)) {
      setState(() => _globalSelection = TextRange(start: at, end: at + 1));
    } else {
      var start = at;
      var end = at;
      while (isWord(start - 1)) {
        start--;
      }
      while (isWord(end + 1)) {
        end++;
      }
      setState(() => _globalSelection = TextRange(start: start, end: end + 1));
    }
    _applyGlobalSelection();
  }

  Future<void> _copySelection() async {
    final range = _globalSelection;
    if (range == null || range.isCollapsed) return;
    final text = _globalText();
    await Clipboard.setData(
      ClipboardData(
        text: text.substring(
          range.start.clamp(0, text.length),
          range.end.clamp(0, text.length),
        ),
      ),
    );
    if (mounted) showMoliSnackBar(context, '已复制所选源码');
  }

  void _startEdgeScroll() {
    _edgeScrollTimer?.cancel();
    _edgeScrollTimer = Timer.periodic(const Duration(milliseconds: 50), (_) {
      if (!_dragSelectionMode || !mounted) {
        _edgeScrollTimer?.cancel();
        return;
      }
      final height = MediaQuery.sizeOf(context).height;
      final dy = _lastSelectionPointer.dy;
      if (dy > height - 90) {
        _scrollPageBy(-14);
        _extendSelectionTo(_lastSelectionPointer);
      } else if (dy < 110) {
        _scrollPageBy(14);
        _extendSelectionTo(_lastSelectionPointer);
      }
    });
  }

  // ---------- 指针（整页滚动 + 选区） ----------

  void _onEditPointerDown(PointerDownEvent e) {
    if (_dragPointer != null) return;
    final width = MediaQuery.sizeOf(context).width;
    if (e.position.dx > width - 52) return;
    _dragPointer = e.pointer;
    _dragStart = e.position;
    _dragLast = e.position;
    _dragDownStamp = e.timeStamp;
    _dragMoved = false;
    _dragSelectionMode = false;
    _dragScrolling = false;
    _dragVelocity = VelocityTracker.withKind(e.kind)
      ..addPosition(e.timeStamp, e.position);
  }

  void _scrollPageBy(double dy) {
    if (!_pageScroll.hasClients) return;
    final pos = _pageScroll.position;
    if (!pos.hasContentDimensions) return;
    _pageScroll.jumpTo(
      (pos.pixels - dy).clamp(pos.minScrollExtent, pos.maxScrollExtent),
    );
  }

  void _onEditPointerMove(PointerMoveEvent e) {
    if (e.pointer != _dragPointer) return;
    _dragVelocity?.addPosition(e.timeStamp, e.position);
    final total = e.position - _dragStart;
    // 长按后拖动 = 跨块选区。
    if (!_dragSelectionMode &&
        !_dragScrolling &&
        e.timeStamp - _dragDownStamp > const Duration(milliseconds: 450)) {
      _dragSelectionMode = true;
      _selectionAnchor = _offsetAtGlobalPoint(_dragStart);
      _lastSelectionPointer = e.position;
      _startEdgeScroll();
    }
    if (_dragSelectionMode) {
      _lastSelectionPointer = e.position;
      _extendSelectionTo(e.position);
      _dragLast = e.position;
      return;
    }
    if (!_dragMoved && total.distance > 8) {
      _dragMoved = true;
    }
    if (!_dragScrolling &&
        total.dy.abs() > 20 &&
        total.dy.abs() > total.dx.abs()) {
      _dragScrolling = true;
      // 接管瞬间收起选区，避免拖动把选区拉长。
      if (_globalSelection != null) {
        setState(() => _globalSelection = null);
        _applyGlobalSelection();
      }
      _scrollPageBy(total.dy);
    } else if (_dragScrolling) {
      _scrollPageBy(e.position.dy - _dragLast.dy);
    }
    _dragLast = e.position;
  }

  void _onEditPointerUp(PointerEvent e) {
    if (e.pointer != _dragPointer) return;
    _edgeScrollTimer?.cancel();
    final held = e.timeStamp - _dragDownStamp;
    if (_dragSelectionMode) {
      // 长按没拖出选区 = 选词。
      if (_globalSelection == null || _globalSelection!.isCollapsed) {
        final anchor = _selectionAnchor;
        if (anchor != null) _selectWordAt(anchor);
      }
    } else if (!_dragScrolling &&
        held > const Duration(milliseconds: 450) &&
        (e.position - _dragStart).distance <= 24) {
      // 长按原地松手选词。
      final offset = _offsetAtGlobalPoint(_dragStart);
      if (offset != null) {
        _selectionAnchor = offset;
        _selectWordAt(offset);
      }
    } else if (!_dragScrolling &&
        e is PointerUpEvent &&
        held <= const Duration(milliseconds: 450) &&
        (e.position - _dragStart).distance <= 24) {
      // 普通点按（batch280）：enableInteractiveSelection:false
      // 关掉原生选区手势的同时，点按放光标也一并失效（真机
      // 反馈点哪行光标都不跳），故整页 Listener 按坐标算全局
      // 偏移手动落光标+聚焦，键盘跟随目标块。只认编辑框内
      // 点按，标题/保存等区域不抢光标。
      if (_globalSelection != null) {
        setState(() => _globalSelection = null);
        _applyGlobalSelection();
      }
      final box = _editorKey.currentContext?.findRenderObject() as RenderBox?;
      if (box != null && box.hasSize) {
        final local = box.globalToLocal(e.position);
        if (local.dx >= 0 &&
            local.dy >= 0 &&
            local.dx <= box.size.width &&
            local.dy <= box.size.height) {
          final offset = _offsetAtGlobalPoint(e.position);
          if (offset != null) _focusAtGlobalOffset(offset);
        }
      }
    }
    if (_dragScrolling && _pageScroll.hasClients) {
      _dragVelocity?.addPosition(e.timeStamp, e.position);
      final vy = _dragVelocity?.getVelocity().pixelsPerSecond.dy ?? 0;
      if (vy.abs() > 50) {
        final pos = _pageScroll.position;
        final target = (pos.pixels - vy * 0.28).clamp(
          pos.minScrollExtent,
          pos.maxScrollExtent,
        );
        _pageScroll.animateTo(
          target,
          duration: const Duration(milliseconds: 320),
          curve: Curves.easeOutCubic,
        );
      }
    }
    _dragPointer = null;
    _dragScrolling = false;
    _dragSelectionMode = false;
    _dragVelocity = null;
  }

  void _onEditPointerSignal(PointerSignalEvent e) {
    if (e is PointerScrollEvent) _scrollPageBy(-e.scrollDelta.dy);
  }

  // ---------- 可见块 ----------

  void _updateVisible() {
    if (!mounted || _chunks.isEmpty) return;
    final box = _editorKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    final editorTop = box.localToGlobal(Offset.zero).dy;
    final viewportH = MediaQuery.sizeOf(context).height;
    final relTop = -editorTop;
    final relBottom = relTop + viewportH;
    var y = 0.0;
    var first = _chunks.length - 1;
    var last = 0;
    for (var i = 0; i < _chunks.length; i++) {
      final h = _chunkHeight(i);
      if (y + h >= relTop && y <= relBottom) {
        if (i < first) first = i;
        if (i > last) last = i;
      }
      y += h;
    }
    first = (first - 1).clamp(0, _chunks.length - 1);
    last = (last + 1).clamp(0, _chunks.length - 1);
    final focused = _focusedChunk;
    if (focused != null && focused < _chunks.length) {
      if (focused < first) first = focused;
      if (focused > last) last = focused;
    }
    if (first != _visibleFirst || last != _visibleLast) {
      setState(() {
        _visibleFirst = first;
        _visibleLast = last;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _applyGlobalSelection();
      });
    }
  }

  @override
  void initState() {
    super.initState();
    _extension = widget.extension;
    _chunks.addAll(_splitIntoChunks(_extension.script));
    _recountTotals();
    _pageScroll.addListener(_updateVisible);
    HardwareKeyboard.instance.addHandler(_hardwareKey);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _entranceGate.request(_rebuild);
      _updateVisible();
    });
  }

  @override
  void dispose() {
    _edgeScrollTimer?.cancel();
    HardwareKeyboard.instance.removeHandler(_hardwareKey);
    for (final chunk in _chunks) {
      _disposeChunk(chunk);
    }
    _pageScroll.dispose();
    super.dispose();
  }

  /// 滚轮拖到轨道比例处（batch320）：手柄与手指同一像素
  /// 比例口径，滚动像素 = 比例 × 最大滚动，手柄落点即手指
  /// 位置 1:1；气泡行号按滚动后编辑区顶部实际行计算。
  void _jumpToFraction(double fraction) {
    if (!_pageScroll.hasClients) return;
    final pos = _pageScroll.position;
    if (!pos.hasContentDimensions || pos.maxScrollExtent <= 0) return;
    _pageScroll.jumpTo(fraction.clamp(0.0, 1.0) * pos.maxScrollExtent);
    final box = _editorKey.currentContext?.findRenderObject() as RenderBox?;
    if (box != null && box.hasSize) {
      final relTop = -box.localToGlobal(Offset.zero).dy;
      _thumbTargetLine = _lineAtY(relTop).line.clamp(1, _totalLines);
    }
    _updateVisible();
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
        _globalText(),
      );
      if (!mounted) return;
      setState(() {
        _extension = updated;
        _sourceDirty = false;
      });
      showMoliSnackBar(context, '源码已保存，立即生效');
    } catch (e) {
      if (mounted) setState(() => _saveError = '$e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Widget _buildChunkField(
    BuildContext context,
    int index,
    TextStyle mono,
    ColorScheme scheme,
  ) {
    final chunk = _chunks[index];
    return SizedBox(
      height: _chunkHeight(index),
      child: Align(
        alignment: Alignment.topLeft,
        child: KeyedSubtree(
          key: chunk.fieldKey,
          child: TextField(
            key: index == 0
                ? const ValueKey('extension-terminal-source')
                : ValueKey('extension-terminal-source-chunk-$index'),
            controller: chunk.controller,
            focusNode: chunk.focusNode,
            maxLines: null,
            autocorrect: false,
            enableSuggestions: false,
            smartDashesType: SmartDashesType.disabled,
            smartQuotesType: SmartQuotesType.disabled,
            keyboardType: TextInputType.multiline,
            // batch274：选区由整页 Listener 统一处理（跨块），
            // 关原生选区手势防两套打架。注意此开关同时关掉原生
            // 点按放光标，点按落光标由整页 Listener 手动处理
            // （batch280）。
            enableInteractiveSelection: false,
            // 光标明确可见（batch280）：主色 2px，不被主题吞；
            // 未聚焦块不显示光标，无假光标残留。
            showCursor: true,
            cursorColor: scheme.primary,
            cursorWidth: 2,
            scrollPhysics: const NeverScrollableScrollPhysics(),
            textAlignVertical: TextAlignVertical.top,
            style: mono,
            decoration: InputDecoration(
              filled: false,
              isDense: true,
              contentPadding: EdgeInsets.fromLTRB(
                12,
                index == 0 ? 12 : 0,
                12,
                index == _chunks.length - 1 ? 12 : 0,
              ),
              border: InputBorder.none,
              enabledBorder: InputBorder.none,
              focusedBorder: InputBorder.none,
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    _ensureMetrics(context);
    final mono = TextStyle(
      fontFamily: 'monospace',
      fontSize: 12.5,
      height: 1.45,
      color: scheme.onSurface,
    );
    final hasSelection =
        _globalSelection != null && !_globalSelection!.isCollapsed;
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
      body: Stack(
        children: [
          Listener(
            behavior: HitTestBehavior.translucent,
            onPointerDown: _onEditPointerDown,
            onPointerMove: _onEditPointerMove,
            onPointerUp: _onEditPointerUp,
            onPointerCancel: _onEditPointerUp,
            onPointerSignal: _onEditPointerSignal,
            child: SingleChildScrollView(
              controller: _pageScroll,
              physics: const NeverScrollableScrollPhysics(),
              padding: EdgeInsets.fromLTRB(
                16,
                MoliFloatingScaffold.topPadding(context),
                34,
                MoliFloatingScaffold.bottomPadding(context),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          _extension.config.version.isEmpty
                              ? _extension.config.name
                              : '${_extension.config.name} · '
                                    'v${_extension.config.version}',
                          style: MoliType.serif(
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                            color: scheme.onSurface,
                          ),
                        ),
                      ),
                      if (_sourceDirty)
                        Text(
                          '未保存',
                          style: MoliType.sans(
                            fontSize: 12,
                            color: scheme.primary,
                          ),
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
                  if (!_entranceGate.settled)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 48),
                      child: Center(child: MoliSpinner()),
                    )
                  else
                    Container(
                      key: _editorKey,
                      decoration: BoxDecoration(
                        color: scheme.surfaceContainerLow.withValues(
                          alpha: 0.9,
                        ),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: scheme.outlineVariant.withValues(alpha: 0.6),
                        ),
                      ),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            for (var i = 0; i < _chunks.length; i++)
                              if (i >= _visibleFirst && i <= _visibleLast)
                                _buildChunkField(context, i, mono, scheme)
                              else
                                SizedBox(height: _chunkHeight(i)),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          if (hasSelection)
            Positioned(
              right: 64,
              bottom: MoliFloatingScaffold.bottomPadding(context) + 16,
              child: FilledButton(
                key: const ValueKey('extension-source-copy-selection'),
                onPressed: _copySelection,
                child: const Text('复制所选'),
              ),
            ),
          _buildFastScrollThumb(context),
        ],
      ),
    );
  }

  /// 右侧快速定位滚轮：拖动按行精准定位，气泡显示准确行号。
  Widget _buildFastScrollThumb(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Positioned(
      top: MoliFloatingScaffold.topPadding(context) + 36,
      bottom: MoliFloatingScaffold.bottomPadding(context) + 8,
      right: 2,
      width: 150,
      child: ListenableBuilder(
        listenable: _pageScroll,
        builder: (context, _) {
          if (!_pageScroll.hasClients) return const SizedBox.shrink();
          final pos = _pageScroll.position;
          if (!pos.hasContentDimensions || pos.maxScrollExtent <= 0) {
            return const SizedBox.shrink();
          }
          final fraction = (pos.pixels / pos.maxScrollExtent).clamp(0.0, 1.0);
          final line = _thumbTargetLine.clamp(1, _totalLines);
          return LayoutBuilder(
            builder: (context, constraints) {
              final trackH = constraints.maxHeight;
              final viewportRatio =
                  pos.viewportDimension /
                  (pos.viewportDimension + pos.maxScrollExtent);
              final thumbH = (trackH * viewportRatio).clamp(40.0, 96.0);
              final thumbTop = (_draggingThumb && _thumbDragTop != null)
                  ? _thumbDragTop!.clamp(0.0, trackH - thumbH)
                  : fraction * (trackH - thumbH);
              final lineFraction = trackH - thumbH <= 0
                  ? 0.0
                  : thumbTop / (trackH - thumbH);
              void handleAt(double localDy) {
                final top = (localDy - _thumbGrabDy).clamp(
                  0.0,
                  trackH - thumbH,
                );
                _thumbDragTop = top;
                _jumpToFraction(
                  trackH - thumbH <= 0 ? 0 : top / (trackH - thumbH),
                );
              }

              return Stack(
                clipBehavior: Clip.none,
                children: [
                  if (_draggingThumb)
                    Positioned(
                      top: (thumbTop + thumbH / 2 - 16).clamp(0.0, trackH - 32),
                      right: 54,
                      child: Container(
                        key: const ValueKey('extension-source-scroll-bubble'),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: scheme.primary,
                          borderRadius: BorderRadius.circular(999),
                          boxShadow: [
                            BoxShadow(
                              color: scheme.shadow.withValues(alpha: 0.18),
                              blurRadius: 10,
                              offset: const Offset(0, 3),
                            ),
                          ],
                        ),
                        child: Text(
                          '第 $line / $_totalLines 行 · '
                          '${(lineFraction * 100).round()}%',
                          style: MoliType.sans(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: scheme.onPrimary,
                          ),
                        ),
                      ),
                    ),
                  Positioned(
                    top: 0,
                    bottom: 0,
                    right: 0,
                    width: 48,
                    child: Listener(
                      key: const ValueKey('extension-source-fast-scroll'),
                      behavior: HitTestBehavior.opaque,
                      onPointerDown: (e) {
                        _thumbPointer = e.pointer;
                        setState(() => _draggingThumb = true);
                        final dy = e.localPosition.dy;
                        if (dy >= thumbTop && dy <= thumbTop + thumbH) {
                          // batch320：抓手柄不跳，记抓取偏移。
                          _thumbGrabDy = dy - thumbTop;
                          _thumbDragTop = thumbTop;
                        } else {
                          _thumbGrabDy = thumbH / 2;
                          handleAt(dy);
                        }
                      },
                      onPointerMove: (e) {
                        if (e.pointer == _thumbPointer) {
                          handleAt(e.localPosition.dy);
                        }
                      },
                      onPointerUp: (e) {
                        if (e.pointer == _thumbPointer) {
                          _thumbPointer = null;
                          _thumbDragTop = null;
                          setState(() => _draggingThumb = false);
                        }
                      },
                      onPointerCancel: (e) {
                        if (e.pointer == _thumbPointer) {
                          _thumbPointer = null;
                          _thumbDragTop = null;
                          setState(() => _draggingThumb = false);
                        }
                      },
                      child: Stack(
                        children: [
                          Positioned(
                            top: 0,
                            bottom: 0,
                            right: 13,
                            width: 4,
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                color: scheme.outlineVariant.withValues(
                                  alpha: 0.45,
                                ),
                                borderRadius: BorderRadius.circular(999),
                              ),
                            ),
                          ),
                          Positioned(
                            top: thumbTop,
                            right: _draggingThumb ? 6 : 9,
                            width: _draggingThumb ? 18 : 12,
                            height: thumbH,
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                color: scheme.primary.withValues(
                                  alpha: _draggingThumb ? 1 : 0.75,
                                ),
                                borderRadius: BorderRadius.circular(999),
                                boxShadow: [
                                  BoxShadow(
                                    color: scheme.shadow.withValues(
                                      alpha: 0.16,
                                    ),
                                    blurRadius: 6,
                                    offset: const Offset(0, 2),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              );
            },
          );
        },
      ),
    );
  }
}

/// 编辑名称和注释二级页（batch213）：名称单行、注释多行，
/// 保存时把 config.name/config.note 写回扩展源码
/// （[patchExtensionConfigSource]）再走 store.updateScript
/// 沙盒校验+持久化；校验失败报错不落库。注释清空即删除
/// 注释（源码 note 置空，终端不再显示注释板块）。
class ExtensionNameNoteEditPage extends StatefulWidget {
  const ExtensionNameNoteEditPage({
    super.key,
    required this.extension,
    required this.store,
  });

  final InstalledExtension extension;
  final ExtensionStore store;

  @override
  State<ExtensionNameNoteEditPage> createState() =>
      _ExtensionNameNoteEditPageState();
}

class _ExtensionNameNoteEditPageState extends State<ExtensionNameNoteEditPage> {
  late final TextEditingController _nameController;
  late final TextEditingController _noteController;
  bool _saving = false;
  String? _saveError;

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController(text: widget.extension.config.name);
    _noteController = TextEditingController(
      text: widget.extension.config.note ?? '',
    );
  }

  @override
  void dispose() {
    _nameController.dispose();
    _noteController.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) return;
    final name = _nameController.text.trim();
    if (name.isEmpty) {
      setState(() => _saveError = '扩展名称不能为空');
      return;
    }
    setState(() {
      _saving = true;
      _saveError = null;
    });
    try {
      final patched = patchExtensionConfigSource(
        widget.extension.script,
        name: name,
        note: _noteController.text,
      );
      await widget.store.updateScript(widget.extension.config.id, patched);
      if (!mounted) return;
      showMoliSnackBar(context, '名称和注释已保存，源码已同步');
      Navigator.of(context).pop();
    } catch (e) {
      if (mounted) setState(() => _saveError = '$e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  InputDecoration _decoration(String label, {String? hint}) {
    final scheme = Theme.of(context).colorScheme;
    return InputDecoration(
      labelText: label,
      hintText: hint,
      alignLabelWithHint: true,
      filled: true,
      fillColor: scheme.surfaceContainerLow.withValues(alpha: 0.9),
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
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return MoliFloatingScaffold(
      title: '编辑名称和注释',
      trailing: [
        MoliFloatingButton(
          key: const ValueKey('extension-name-note-save'),
          icon: Icons.save_rounded,
          tooltip: '保存名称和注释',
          label: _saving ? '保存中' : '保存',
          background: scheme.primary,
          foreground: scheme.onPrimary,
          onPressed: _saving ? null : _save,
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
          TextField(
            key: const ValueKey('extension-name-note-name'),
            controller: _nameController,
            textInputAction: TextInputAction.next,
            decoration: _decoration('扩展名称'),
          ),
          const SizedBox(height: 16),
          TextField(
            key: const ValueKey('extension-name-note-note'),
            controller: _noteController,
            minLines: 5,
            maxLines: null,
            textAlignVertical: TextAlignVertical.top,
            decoration: _decoration('注释', hint: '写给自己的说明，可多行；清空则删除注释'),
          ),
          if (_saveError != null) ...[
            const SizedBox(height: 12),
            Text(
              _saveError!,
              key: const ValueKey('extension-name-note-error'),
              style: MoliType.sans(fontSize: 13, color: scheme.error),
            ),
          ],
          const SizedBox(height: 16),
          Text(
            '保存后扩展源码里的 config.name / config.note 随之改变，列表同步显示新名称。',
            style: MoliType.sans(
              fontSize: 13,
              height: 1.55,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}
