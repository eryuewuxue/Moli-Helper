import 'package:flutter/material.dart';

import '../core/app_theme.dart';
import 'moli_spinner.dart';

/// 先导航后加载的统一占位：点到哪页立即进哪页，未加载内容
/// 用光圈 + 骨架占位，视觉上不卡在上一页等数据。
///
/// 骨架块用主题色低透明度渐变，与茉莉悬浮卡片风格
/// 一致；失败时原位显示错误与重试，不跳回上一页。
class MoliSkeletonBlock extends StatelessWidget {
  const MoliSkeletonBlock({
    super.key,
    this.width,
    this.height = 14,
    this.radius = 7,
  });

  final double? width;
  final double height;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    // 静态骨架（无无限呼吸动画）：加载态由光圈表达动感，
    // 骨架只占位，避免动画永不停转拖住页面与测试 settle。
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [
            scheme.onSurface.withValues(alpha: 0.10),
            scheme.onSurface.withValues(alpha: 0.16),
            scheme.onSurface.withValues(alpha: 0.10),
          ],
        ),
        borderRadius: BorderRadius.circular(radius),
      ),
    );
  }
}

/// 列表骨架：封面块 + 两行文字块，搜索/发现/目录等列表加载时用。
class MoliSkeletonList extends StatelessWidget {
  const MoliSkeletonList({super.key, this.rows = 6, this.padding});

  final int rows;
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) {
    return ListView.builder(
      key: const ValueKey('moli-skeleton-list'),
      physics: const NeverScrollableScrollPhysics(),
      padding: padding ?? const EdgeInsets.fromLTRB(18, 16, 18, 24),
      itemCount: rows,
      itemBuilder: (context, i) => Padding(
        padding: const EdgeInsets.only(bottom: 18),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const MoliSkeletonBlock(width: 52, height: 72, radius: 8),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  MoliSkeletonBlock(width: 150.0 + (i % 3) * 36, height: 16),
                  const SizedBox(height: 10),
                  const MoliSkeletonBlock(width: 96, height: 12),
                  const SizedBox(height: 8),
                  MoliSkeletonBlock(width: 210.0 - (i % 2) * 48, height: 12),
                ],
              ),
            ),
          ],
        ),
      ),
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
    this.showSkeleton = false,
  });

  final String? title;
  final String message;
  final String? error;
  final VoidCallback? onRetry;
  final VoidCallback? onBack;
  final bool showSkeleton;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final failed = error != null;
    final head = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (!failed)
          MoliSpinner(
            key: const ValueKey('moli-loading-spinner'),
            size: 30,
            strokeWidth: 2.6,
            color: scheme.primary,
          )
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
    if (showSkeleton && !failed) {
      return Column(
        children: [
          const SizedBox(height: 110),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 36),
            child: head,
          ),
          const SizedBox(height: 28),
          const Expanded(child: MoliSkeletonList(rows: 5)),
        ],
      );
    }
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 36),
        child: head,
      ),
    );
  }
}

/// 先导航后加载占位页：立即进页亮光圈+骨架，[load] 完成原位
/// 换成目标页；失败原位报错重试/返回。代次守卫防旧结果串页。
class MoliPendingLoaderPage extends StatefulWidget {
  const MoliPendingLoaderPage({
    super.key,
    required this.title,
    required this.load,
  });
  final String title;
  final Future<Widget> Function() load;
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
    return Scaffold(
      body: MoliLoadingPlaceholder(
        key: const ValueKey('moli-pending-page'),
        title: widget.title,
        message: '正在加载…',
        error: _error?.toString(),
        showSkeleton: true,
        onRetry: () {
          setState(() => _error = null);
          _run();
        },
      ),
    );
  }
}

/// 占位抽屉：目录等抽屉先打开亮骨架，内容到了原位替换。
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
        showSkeleton: true,
        onRetry: () {
          setState(() => _error = null);
          _run();
        },
      ),
    );
  }
}
