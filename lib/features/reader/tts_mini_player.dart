import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../widgets/moli_spinner.dart';

import '../../core/app_theme.dart';
import '../../core/liquid_glass.dart';
import '../../data/library_repository.dart';
import '../../widgets/book_cover.dart';
import '../../widgets/moli_page_route.dart';
import 'tts_engine.dart';
import 'tts_screen.dart';

/// 迷你播放条位置持久化键：`left:<topRatio>` / `right:<topRatio>`，
/// topRatio 为纵向行程（状态栏下沿到到栏上方）内的 0..1 比例，
/// 换屏高/旋转后按比例恢复。无记录时默认在书架搜索按钮上方右贴边。
const ttsMiniPlayerPosKey = 'tts_mini_player_pos_v1';

/// App 内迷你播放条（纯 Dart，无系统悬浮窗/权限）。
///
/// 状态源复用 [TtsReadingController.instance]——它已在播放期间
/// 以 450ms 轮询原生 TTS 状态并 notifyListeners，这里只监听，
/// 不新增轮询。speaking / paused / preparing 时显示，停止、
/// 完成、出错即消失；关闭按钮 = 停止播放。例外：在朗读页
/// 点暂停后不显示（[TtsReadingController.miniPlayerHidden]），
/// 在迷你条自身点暂停则保留浮窗。
///
/// 挂载点是 shell（LibraryScreen）Stack：阅读/听书等推入页会
/// 盖住 shell，迷你条随之不可见，回到根页（我的/发现/统计/
/// 设置）即重新出现——无需路由监听。
///
/// 紧凑条只保留圆形封面、播放/暂停、下一章、关闭，无文字；
/// 点圆形封面回听书页。可拖动：拖封面移动，松手吸附左/右边缘
/// （贴边完整显示，不半隐藏），纵向停在松手处（钳制在状态栏
/// 下沿与底栏上方之间）；位置持久化，下次恢复。播放/暂停与
/// 关闭按钮在拖动手势区之外，点按不触发拖动；主体点按（未
/// 超过手势竞技场的拖动阈值）回到听书页，同书同章时
/// controller.start 直接返回，不会重启当前句。
class TtsMiniPlayer extends StatefulWidget {
  const TtsMiniPlayer({
    super.key,
    this.controller,
    this.onOpen,
    this.repository,
  });

  /// 测试注入；默认全局单例。
  final TtsReadingController? controller;

  /// 点击主体回调；默认推入听书页。
  final VoidCallback? onOpen;

  /// 位置持久化存储；默认取 controller 持有的 repository。
  final LibraryRepository? repository;

  @override
  State<TtsMiniPlayer> createState() => _TtsMiniPlayerState();
}

class _TtsMiniPlayerState extends State<TtsMiniPlayer> {
  static const _visibleStates = {'speaking', 'paused', 'preparing'};
  static const _barHeight = 58.0;
  static const _barWidth = 190.0;

  /// 吸附边：null = 尚未拖动过，默认底栏上方居中。
  bool? _snapRight;
  String? _coverBookId;
  Uint8List? _coverBytes;
  double _topRatio = 1;

  /// 拖动中的实时位置（像素）；非拖动时为 null，按吸附边+比例算。
  Offset? _dragPos;
  Offset _dragStartGlobal = Offset.zero;
  Offset _dragStartPos = Offset.zero;
  bool _userMoved = false;

  TtsReadingController get _controller =>
      widget.controller ?? TtsReadingController.instance;

  LibraryRepository? get _repository =>
      widget.repository ?? _controller.repository;

  @override
  void initState() {
    super.initState();
    _restorePosition();
  }

  Future<void> _restorePosition() async {
    try {
      final raw = await _repository?.getSetting(ttsMiniPlayerPosKey);
      if (!mounted || _userMoved || raw == null) return;
      final parts = raw.split(':');
      if (parts.length != 2) return;
      final ratio = double.tryParse(parts[1]);
      if (ratio == null) return;
      setState(() {
        _snapRight = parts[0] == 'right';
        _topRatio = ratio.clamp(0.0, 1.0);
      });
    } catch (_) {
      // 位置读不到就用默认位，不阻断播放条。
    }
  }

  void _persistPosition() {
    final repo = _repository;
    if (repo == null || _snapRight == null) return;
    unawaited(
      repo
          .setSetting(
            ttsMiniPlayerPosKey,
            '${_snapRight! ? 'right' : 'left'}:${_topRatio.toStringAsFixed(4)}',
          )
          .catchError((_) {}),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        final controller = _controller;
        final book = controller.book;
        if (book == null ||
            !_visibleStates.contains(controller.state) ||
            controller.miniPlayerHidden) {
          return const SizedBox.shrink();
        }
        final size = MediaQuery.sizeOf(context);
        final insets = MediaQuery.paddingOf(context);
        const barWidth = _barWidth;
        // 纵向行程：状态栏下沿+12 到「底栏上方」（底栏占
        // insets.bottom+70，留 10 间隙）之间。
        final minTop = insets.top + 12;
        final maxTop = math.max(
          minTop,
          size.height - insets.bottom - 80 - _barHeight,
        );
        // 左右贴边边距 18，与书架搜索/+ 按钮右缘对齐。
        const leftEdge = 18.0;
        final rightEdge = size.width - 18 - barWidth;
        final restingLeft = _snapRight == false ? leftEdge : rightEdge;
        // 默认位：搜索按钮（bottom+180，高 48）上方 12 处、右贴边。
        final defaultTop = (size.height - insets.bottom - 240 - _barHeight)
            .clamp(minTop, maxTop);
        final restingTop = _snapRight == null
            ? defaultTop
            : minTop + _topRatio * (maxTop - minTop);
        final pos = _dragPos ?? Offset(restingLeft, restingTop);

        void onPanStart(DragStartDetails details) {
          _dragStartGlobal = details.globalPosition;
          _dragStartPos = Offset(restingLeft, restingTop);
          setState(() => _dragPos = _dragStartPos);
        }

        void onPanUpdate(DragUpdateDetails details) {
          final delta = details.globalPosition - _dragStartGlobal;
          setState(() {
            _dragPos = Offset(
              (_dragStartPos.dx + delta.dx).clamp(leftEdge, rightEdge),
              (_dragStartPos.dy + delta.dy).clamp(minTop, maxTop),
            );
          });
        }

        void onPanEnd([DragEndDetails? _]) {
          final dropped = _dragPos;
          if (dropped == null) return;
          _userMoved = true;
          setState(() {
            // 吸附离条中心更近的一边，完整贴边显示。
            _snapRight = dropped.dx + barWidth / 2 >= size.width / 2;
            _topRatio = maxTop > minTop
                ? ((dropped.dy - minTop) / (maxTop - minTop)).clamp(0.0, 1.0)
                : 1;
            _dragPos = null;
          });
          _persistPosition();
        }

        return AnimatedPositioned(
          // 拖动中实时跟手（0 时长），松手吸附时平滑滑到边缘。
          duration: _dragPos != null ? Duration.zero : MoliMotion.normal,
          curve: MoliMotion.curve,
          left: pos.dx,
          top: pos.dy,
          width: barWidth,
          child: _bar(
            context,
            controller: controller,
            onPanStart: onPanStart,
            onPanUpdate: onPanUpdate,
            onPanEnd: onPanEnd,
          ),
        );
      },
    );
  }

  Widget _bar(
    BuildContext context, {
    required TtsReadingController controller,
    required GestureDragStartCallback onPanStart,
    required GestureDragUpdateCallback onPanUpdate,
    required void Function([DragEndDetails?]) onPanEnd,
  }) {
    final semantic = MoliSemanticColors.of(context);
    final scheme = Theme.of(context).colorScheme;
    final book = controller.book!;
    final speaking = controller.isSpeaking;
    final preparing = controller.state == 'preparing';
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: MoliMotion.normal,
      curve: MoliMotion.curve,
      builder: (context, t, child) => Opacity(
        opacity: t,
        child: Transform.translate(
          offset: Offset(0, 12 * (1 - t)),
          child: child,
        ),
      ),
      // 单一底色只画在 Container 上：Material 保持透明，
      // 否则 Container 透明内部会透出偏移的 boxShadow，
      // 与 Material 白底叠成白+浅蓝双层错位。
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(28),
        child: Container(
          height: _barHeight,
          padding: const EdgeInsets.fromLTRB(6, 6, 2, 6),
          decoration: MoliGlassTheme.resolve(context).decorationFor(
            MoliGlassStrength.floating,
            borderRadius: BorderRadius.circular(28),
            fallbackColor: semantic.card,
            fallbackBorder: semantic.hairline,
          ),
          child: Row(
            children: [
              // 圆形封面：点按回听书页、拖动移位。按钮在区外，
              // 点按/拖动互不串扰（竞技场以拖动阈值区分）。
              GestureDetector(
                key: const ValueKey('tts-mini-player'),
                behavior: HitTestBehavior.opaque,
                onTap: widget.onOpen ?? () => _openTts(context),
                onPanStart: onPanStart,
                onPanUpdate: onPanUpdate,
                onPanEnd: onPanEnd,
                onPanCancel: () => onPanEnd(),
                child: Semantics(
                  button: true,
                  label: '回到听书页，《${book.title}》',
                  child: SizedBox(
                    width: 44,
                    height: 44,
                    // BookCover 按 2:3 书封比例绘制（生成封面
                    // FittedBox contain 缩进方框只占窄条），先以
                    // 44x66 满幅绘制再 cover 裁进圆形，才是真圆。
                    child: ClipOval(
                      child: FittedBox(
                        fit: BoxFit.cover,
                        child: SizedBox(
                          width: 44,
                          height: 66,
                          child: BookCover(
                            title: book.title,
                            author: book.author,
                            seed: book.id,
                            imageBytes: _coverFor(book),
                            borderRadius: BorderRadius.zero,
                            shadows: const [],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              IconButton(
                key: const ValueKey('tts-mini-player-toggle'),
                tooltip: speaking ? '暂停朗读' : '继续朗读',
                onPressed: preparing
                    ? null
                    : () => speaking ? controller.pause() : controller.resume(),
                style: IconButton.styleFrom(
                  backgroundColor: semantic.accent,
                  foregroundColor: scheme.onPrimary,
                  disabledBackgroundColor: semantic.accent.withValues(
                    alpha: 0.35,
                  ),
                  minimumSize: const Size(44, 44),
                  maximumSize: const Size(44, 44),
                  padding: EdgeInsets.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                icon: preparing
                    ? SizedBox(
                        width: 18,
                        height: 18,
                        child: MoliSpinner(
                          strokeWidth: 2.2,
                          color: scheme.onPrimary,
                        ),
                      )
                    : Icon(
                        speaking
                            ? Icons.pause_rounded
                            : Icons.play_arrow_rounded,
                        size: 24,
                      ),
              ),
              IconButton(
                key: const ValueKey('tts-mini-player-next'),
                tooltip: '下一章',
                onPressed: preparing || !controller.canNextChapter
                    ? null
                    : controller.nextChapter,
                style: IconButton.styleFrom(
                  foregroundColor: scheme.onSurface,
                  minimumSize: const Size(40, 44),
                  maximumSize: const Size(40, 44),
                  padding: EdgeInsets.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                icon: const Icon(Icons.skip_next_rounded, size: 26),
              ),
              IconButton(
                key: const ValueKey('tts-mini-player-close'),
                tooltip: '停止朗读',
                onPressed: controller.stop,
                style: IconButton.styleFrom(
                  foregroundColor: scheme.onSurfaceVariant,
                  minimumSize: const Size(36, 44),
                  maximumSize: const Size(36, 44),
                  padding: EdgeInsets.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                icon: const Icon(Icons.close_rounded, size: 20),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 封面字节按书缓存加载（无封面时 BookCover 生成式封面兜底）。
  Uint8List? _coverFor(Book book) {
    if (_coverBookId != book.id) {
      _coverBookId = book.id;
      _coverBytes = null;
      final assetId = book.coverAssetId;
      final repo = _repository;
      if (assetId != null && repo != null) {
        unawaited(
          repo
              .getAssetBytesForIds([assetId])
              .then((map) {
                if (!mounted || _coverBookId != book.id) return;
                final bytes = map[assetId];
                if (bytes != null) setState(() => _coverBytes = bytes);
              })
              .catchError((_) {}),
        );
      }
    }
    return _coverBytes;
  }

  void _openTts(BuildContext context) {
    final repository = _repository;
    final book = _controller.book;
    if (repository == null || book == null) return;
    Navigator.of(context).push<void>(
      MoliPageRoute<void>(
        builder: (_) => TtsScreen(
          repository: repository,
          book: book,
          chapterIndex: _controller.currentChapter?.index ?? 0,
        ),
      ),
    );
  }
}
