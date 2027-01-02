import 'package:flutter/material.dart';

import '../core/app_theme.dart';
import 'moli_spinner.dart';

/// 先导航后加载的统一占位：点到哪页立即进哪页，未加载内容
/// 只用加载圈占位（batch211 定版：不要骨架屏），失败时原位
/// 显示错误与重试，不跳回上一页。
///
/// 固定高度槽位：加载圈位置不随内容/状态变化跳动，页面高度
/// 不抖，分类/状态切换不重排闪（扩展+ one 页上下闪的根源
/// 之一就是骨架与空/错状态高度不一致）。
class MoliSpinnerSlot extends StatelessWidget {
  const MoliSpinnerSlot({super.key, this.height = 320});

  final double height;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      key: const ValueKey('moli-spinner-slot'),
      height: height,
      child: const Center(child: MoliPageSpinner()),
    );
  }
}

/// 整页占位：标题 + 光圈 + 说明；[error] 非空时原位报错并
/// 提供重试（[onRetry]）与返回（[onBack]，缺省 pop）。
class MoliLoadingPlaceholder extends StatelessWidget {
  const MoliLoadingPlaceholder({
    super.key,
    this.title,
    this.message = '加载中…',
    this.error,
    this.onRetry,
    this.onBack,
  });

  final String? title;
  final String message;
  final String? error;
  final VoidCallback? onRetry;
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final failed = error != null;
    final head = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (!failed)
          const MoliPageSpinner(key: ValueKey('moli-loading-spinner'))
        else
          Icon(
            Icons.cloud_off_rounded,
            size: 34,
            color: scheme.onSurfaceVariant,
          ),
        if (title != null && title!.isNotEmpty) ...[
          const SizedBox(height: 16),
          Text(
            title!,
            textAlign: TextAlign.center,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: MoliType.serif(
              fontSize: 18,
              fontWeight: FontWeight.w700,
              color: scheme.onSurface,
            ),
          ),
        ],
        const SizedBox(height: 8),
        Text(
          failed ? error! : message,
          textAlign: TextAlign.center,
          style: MoliType.sans(
            fontSize: 14,
            height: 1.55,
            color: failed ? scheme.error : scheme.onSurfaceVariant,
          ),
        ),
        if (failed) ...[
          const SizedBox(height: 20),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              OutlinedButton(
                onPressed: onBack ?? () => Navigator.of(context).maybePop(),
                child: const Text('返回'),
              ),
              if (onRetry != null) ...[
                const SizedBox(width: 12),
                FilledButton(
                  key: const ValueKey('moli-loading-retry'),
                  onPressed: onRetry,
                  child: const Text('重试'),
                ),
              ],
            ],
          ),
        ],
      ],
    );
    // 章节/页面占位只留中间光圈+标题+提示，不带骨架条。
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 36),
        child: head,
      ),
    );
  }
}

/// 先导航后加载占位页：立即进页亮光圈+标题+提示，[load] 完成原位
/// 换成目标页；失败原位报错重试/返回。代次守卫防旧结果串页。
class MoliPendingLoaderPage extends StatefulWidget {
  const MoliPendingLoaderPage({
    super.key,
    required this.title,
    required this.load,
    this.darkBackground = false,
  });
  final String title;
  final Future<Widget> Function() load;

  /// batch276：目标是黑底容器（漫画/视频）时占位页同黑底，
  /// 不先浅色占位再跳黑（闪屏）。
  final bool darkBackground;
  @override
  State<MoliPendingLoaderPage> createState() => _MoliPendingLoaderPageState();
}

class _MoliPendingLoaderPageState extends State<MoliPendingLoaderPage> {
  Widget? _child;
  Object? _error;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    _run();
  }

  Future<void> _run() async {
    final generation = ++_generation;
    try {
      final child = await widget.load();
      if (mounted && generation == _generation) {
        setState(() => _child = child);
      }
    } catch (e) {
      if (mounted && generation == _generation) {
        setState(() => _error = e);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final child = _child;
    if (child != null) return child;
    final placeholder = MoliLoadingPlaceholder(
      key: const ValueKey('moli-pending-page'),
      title: widget.title,
      message: '正在加载…',
      error: _error?.toString(),
      onRetry: () {
        setState(() => _error = null);
        _run();
      },
    );
    return Scaffold(
      backgroundColor: widget.darkBackground ? Colors.black : null,
      body: widget.darkBackground
          ? Theme(data: MoliTheme.dark(), child: placeholder)
          : placeholder,
    );
  }
}

/// 占位抽屉：目录等抽屉先打开亮光圈+标题+提示，内容到了原位替换。
class MoliPendingLoaderSheet extends StatefulWidget {
  const MoliPendingLoaderSheet({
    super.key,
    required this.title,
    required this.load,
  });
  final String title;
  final Future<Widget> Function() load;
  @override
  State<MoliPendingLoaderSheet> createState() => _MoliPendingLoaderSheetState();
}

class _MoliPendingLoaderSheetState extends State<MoliPendingLoaderSheet> {
  Widget? _child;
  Object? _error;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    _run();
  }

  Future<void> _run() async {
    final generation = ++_generation;
    try {
      final child = await widget.load();
      if (mounted && generation == _generation) {
        setState(() => _child = child);
      }
    } catch (e) {
      if (mounted && generation == _generation) {
        setState(() => _error = e);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final child = _child;
    if (child != null) return child;
    return SizedBox(
      height: MediaQuery.sizeOf(context).height * 0.72,
      child: MoliLoadingPlaceholder(
        key: const ValueKey('moli-pending-sheet'),
        title: widget.title,
        message: '目录加载中…',
        error: _error?.toString(),
        onRetry: () {
          setState(() => _error = null);
          _run();
        },
      ),
    );
  }
}
