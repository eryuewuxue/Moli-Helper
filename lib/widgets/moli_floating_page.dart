import 'package:flutter/material.dart';

import '../core/app_theme.dart';
import 'edge_blur_band.dart';
import 'floating_button.dart';

/// 二级页悬浮脚手架：标题药丸与圆形按钮悬浮在内容之上，不占布局流，
/// 内容从其下滚过，上下带与「我的」页同高的边缘模糊带
/// （top insets.top+150 / bottom insets.bottom+110）。
/// 正文需自行留白：顶部用 [MoliFloatingScaffold.topPadding]，
/// 底部用 [MoliFloatingScaffold.bottomPadding]。
class MoliFloatingScaffold extends StatefulWidget {
  const MoliFloatingScaffold({
    super.key,
    required this.title,
    required this.body,
    this.trailing = const [],
    this.bottomBar,
    this.showBack = true,
    this.onBack,
    this.backgroundColor,
    this.center,
    this.edgeBlurEnabled = true,
    this.chromeVisible = true,
    this.topBlurBandVisible,
    this.bottomBlurBandVisible,
  });

  final String title;
  final Widget body;

  /// 右上圆形悬浮按钮（无则留同宽占位保持标题药丸居中）。
  final List<Widget> trailing;

  /// 底部悬浮栏（悬浮于模糊带之上）。
  final Widget? bottomBar;
  final bool showBack;
  final VoidCallback? onBack;
  final Color? backgroundColor;

  /// 自定义悬浮头中部（如搜索胶囊），替代标题药丸。
  final Widget? center;

  /// batch207：body 是 WebView 时关边缘模糊带的 BackdropFilter。
  /// WebView 内滚动不发 Flutter ScrollNotification，_scrolling
  /// 恒假，上下两条大面积模糊带（150+110 高、sigma 至 28）
  /// 在平台视图上每帧重模糊——扩展+滚动掉帧主因之一。关后
  /// 只留色调渐变，悬浮按钮/标题胶囊不变。
  final bool edgeBlurEnabled;

  /// batch214：全屏态隐藏顶部那一行（返回/标题/右上按钮）
  /// 与上下边缘模糊带、底部悬浮栏，body 槽位与 key 不变，
  /// 切换不重建 body（扩展+网页 WebView 不重载、不丢
  /// 滚动位置）。默认显示，其它页面不受影响。
  final bool chromeVisible;

  /// batch222：上下模糊带单独控制（null = 跟随
  /// [chromeVisible]）。扩展+全屏时顶部行隐藏但上下
  /// 模糊带都在；非全屏只有下面一条。
  final bool? topBlurBandVisible;
  final bool? bottomBlurBandVisible;

  /// 正文顶部留白：状态栏 + 悬浮头高。
  static double topPadding(BuildContext context) =>
      MediaQuery.paddingOf(context).top + 68;

  /// 正文底部留白：手势条 + 悬浮底栏/模糊带。
  static double bottomPadding(BuildContext context, {bool hasBar = false}) =>
      MediaQuery.paddingOf(context).bottom + (hasBar ? 96 : 40);

  @override
  State<MoliFloatingScaffold> createState() => _MoliFloatingScaffoldState();
}

class _MoliFloatingScaffoldState extends State<MoliFloatingScaffold> {
  final _scrolling = ValueNotifier<bool>(false);

  @override
  void dispose() {
    _scrolling.dispose();
    super.dispose();
  }

  bool _onScroll(ScrollNotification n) {
    if (n is ScrollUpdateNotification && n.metrics.axis == Axis.vertical) {
      if (!_scrolling.value) _scrolling.value = true;
    } else if (n is ScrollEndNotification) {
      if (_scrolling.value) _scrolling.value = false;
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final insets = MediaQuery.paddingOf(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bg = widget.backgroundColor ?? scheme.surface;
    final keyboardOpen = MediaQuery.viewInsetsOf(context).bottom > 0;
    return Scaffold(
      backgroundColor: bg,
      body: Stack(
        children: [
          Positioned.fill(
            key: const ValueKey('floating-body'),
            child: NotificationListener<ScrollNotification>(
              onNotification: _onScroll,
              child: widget.body,
            ),
          ),
          if (widget.topBlurBandVisible ?? widget.chromeVisible)
            Positioned(
              key: const ValueKey('floating-top-band'),
              top: 0,
              left: 0,
              right: 0,
              height: insets.top + 150,
              child: IgnorePointer(
                child: ValueListenableBuilder<bool>(
                  valueListenable: _scrolling,
                  builder: (context, scrolling, _) => EdgeBlurBand(
                    fromTop: true,
                    tint: bg,
                    isDark: isDark,
                    blurEnabled: widget.edgeBlurEnabled && !scrolling,
                  ),
                ),
              ),
            ),
          // 键盘弹起时隐藏底模糊带，避免糊住键盘上方内容。
          if ((widget.bottomBlurBandVisible ?? widget.chromeVisible) &&
              !keyboardOpen)
            Positioned(
              key: const ValueKey('floating-bottom-band'),
              left: 0,
              right: 0,
              bottom: 0,
              height: insets.bottom + 110,
              child: IgnorePointer(
                child: ValueListenableBuilder<bool>(
                  valueListenable: _scrolling,
                  builder: (context, scrolling, _) => EdgeBlurBand(
                    fromTop: false,
                    tint: bg,
                    isDark: isDark,
                    blurEnabled: widget.edgeBlurEnabled && !scrolling,
                  ),
                ),
              ),
            ),
          // 稳定 key：底模糊带随键盘增删时，无 key 的 Stack
          // 按位置对齐会把悬浮头（含搜索框）整棵销毁重建，
          // 致聚合搜索键盘自关、单扩展搜索 autofocus 死循环。
          if (widget.chromeVisible)
            Positioned(
              key: const ValueKey('floating-header'),
              top: insets.top + 8,
              left: 14,
              right: 14,
              child: Row(
                children: [
                  if (widget.showBack)
                    MoliFloatingButton(
                      icon: Icons.arrow_back_rounded,
                      tooltip: '返回',
                      onPressed:
                          widget.onBack ??
                          () => Navigator.of(context).maybePop(),
                    )
                  else
                    const SizedBox(width: 48),
                  const SizedBox(width: 10),
                  Expanded(
                    child:
                        widget.center ??
                        MoliFloatingCapsule(
                          alignment: Alignment.center,
                          child: _ScrollableTitle(
                            title: widget.title,
                            color: scheme.onSurface,
                          ),
                        ),
                  ),
                  const SizedBox(width: 10),
                  if (widget.trailing.isEmpty)
                    const SizedBox(width: 48)
                  else
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (var i = 0; i < widget.trailing.length; i++) ...[
                          if (i > 0) const SizedBox(width: 10),
                          widget.trailing[i],
                        ],
                      ],
                    ),
                ],
              ),
            ),
          if (widget.chromeVisible && widget.bottomBar != null)
            Positioned(
              key: const ValueKey('floating-bottom-bar'),
              left: 18,
              right: 18,
              bottom: insets.bottom + 14,
              child: widget.bottomBar!,
            ),
        ],
      ),
    );
  }
}

/// 顶部标题药丸内的标题：短标题居中，长标题不省略号截断，
/// 可左右滑动看全（扩展/扩展+详情等长名字同此规则）。
/// 标题变化时回到开头，不带着上一页的滑动位置。
class _ScrollableTitle extends StatefulWidget {
  const _ScrollableTitle({required this.title, required this.color});

  final String title;
  final Color color;

  @override
  State<_ScrollableTitle> createState() => _ScrollableTitleState();
}

class _ScrollableTitleState extends State<_ScrollableTitle> {
  final _controller = ScrollController();

  @override
  void didUpdateWidget(_ScrollableTitle old) {
    super.didUpdateWidget(old);
    if (old.title != widget.title && _controller.hasClients) {
      _controller.jumpTo(0);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        key: const ValueKey('floating-title-scroll'),
        controller: _controller,
        scrollDirection: Axis.horizontal,
        physics: const BouncingScrollPhysics(),
        child: ConstrainedBox(
          // 内容至少占满药丸宽度，短标题才能居中；
          // 长标题超出后自然横向滚动。
          constraints: BoxConstraints(minWidth: constraints.maxWidth),
          child: Text(
            widget.title,
            maxLines: 1,
            softWrap: false,
            textAlign: TextAlign.center,
            style: MoliType.serif(
              fontSize: 16,
              fontWeight: FontWeight.w700,
              color: widget.color,
            ),
          ),
        ),
      ),
    );
  }
}
