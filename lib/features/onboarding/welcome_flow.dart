import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../../core/app_theme.dart';
import '../../widgets/floating_button.dart';
import '../../widgets/moli_mark.dart';
import 'folder_access.dart' as folder_access;
import 'legal_documents.dart';
import 'startup_permissions.dart';

/// 首次启动欢迎 / 初始化流程。
///
/// 页面顺序：① 欢迎（茉莉结契，愿君莫离）→ ② 隐私协议 → ③ 免责声明，
/// 在最后一页点击「同意并进入茉莉」后申请所需的运行时权限和文件夹访问，
/// 只有文件夹授权成功才持久化标记并进入书架；取消或拒绝留在欢迎页提示。
/// 桌面端与未接原生实现的旧测试通过 MissingPlugin 兼容，不阻断进入。
/// 「跳过」直接前往最后一页确认同意，不绕过同意本身。
///
/// 三页由一条连续的茉莉蓝贝塞尔曲线贯穿：曲线控制点按每页一组关键帧，
/// 随 PageView 的连续进度插值变形，并有一颗光点沿曲线缓缓流动衔接。

/// 欢迎流程完成标记在现有 app_settings 表中的键（与 reader_settings 同表）。
const onboardingCompletedKey = 'onboarding_completed_v1';

/// 首次启动门：读持久化标记决定显示欢迎流程还是直接进入 [child]（书架）。
///
/// 存储由调用方注入（main 中接 LibraryRepository 的 app_settings），
/// 因此本组件不依赖具体数据库，也便于测试。
class OnboardingGate extends StatefulWidget {
  const OnboardingGate({
    super.key,
    required this.isCompleted,
    required this.markCompleted,
    required this.child,
    this.requestPermissions,
    this.checkFolderAccess,
    this.requestFolderAccess,
  });

  final Future<bool> Function() isCompleted;
  final Future<void> Function() markCompleted;
  final Widget child;

  /// Optional test seam; defaults to the Android startup-permission bridge.
  final Future<void> Function()? requestPermissions;

  /// Optional test seams for the mandatory folder gate. Defaults check/
  /// request the Android SAF tree grant; tests can inject each outcome.
  final Future<bool> Function()? checkFolderAccess;
  final Future<bool> Function()? requestFolderAccess;

  @override
  State<OnboardingGate> createState() => _OnboardingGateState();
}

enum _GatePhase { loading, welcome, done }

class _OnboardingGateState extends State<OnboardingGate> {
  _GatePhase _phase = _GatePhase.loading;
  bool _folderAccessDenied = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 加载标记期间预解码标志图，欢迎页出现时 Logo 不闪空。
    precacheImage(const AssetImage(MoliMark.assetPath), context);
  }

  Future<void> _load() async {
    var completed = false;
    try {
      completed = await widget.isCompleted();
    } catch (_) {
      // 读不到标记时按首次启动处理，先征得同意再进入。
      completed = false;
    }
    if (completed) {
      var access = false;
      try {
        access =
            await (widget.checkFolderAccess ?? folder_access.hasFolderAccess)();
      } catch (_) {
        access = false;
      }
      // A completed marker is not enough after the system grant has been
      // revoked: return to the welcome flow and ask again on the final tap.
      if (!access) completed = false;
    }
    if (!mounted) return;
    setState(() => _phase = completed ? _GatePhase.done : _GatePhase.welcome);
  }

  Future<void> _agree() async {
    // Ask only after the explicit tap on the final welcome button. Runtime
    // notification/storage prompts remain best-effort, but the folder grant
    // is required: no completion marker or shelf before it succeeds.
    try {
      await (widget.requestPermissions ?? requestStartupPermissions)();
    } catch (_) {
      // A missing runtime-permission UI is not the folder grant. Every
      // Android version still has to pass the SAF folder-picker result
      // below before the reader may enter the shelf.
    }
    var granted = false;
    try {
      granted =
          await (widget.requestFolderAccess ??
              folder_access.requestFolderAccess)();
    } catch (_) {
      granted = false;
    }
    if (!mounted) return;
    if (!granted) {
      setState(() => _folderAccessDenied = true);
      return;
    }
    try {
      await widget.markCompleted();
    } catch (_) {
      // 写入失败不把用户困在欢迎页；标记未落盘，下次启动会再显示。
    }
    if (!mounted) return;
    setState(() {
      _folderAccessDenied = false;
      _phase = _GatePhase.done;
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    // No AnimatedSwitcher (1.0.14): the old fade+slide kept the
    // outgoing tree (welcome flow with its ambient curve, or the
    // loading mark) alive under the incoming shelf — blur bands,
    // grid entrance and all — for 450ms, two full-screen layers
    // animating at once. The phase swap is instant; the shelf's
    // own entrance is the only animation that runs.
    return switch (_phase) {
      _GatePhase.loading => Scaffold(
        key: const ValueKey('onboarding-loading'),
        backgroundColor: scheme.surface,
        body: const Center(child: MoliMark(size: 72)),
      ),
      _GatePhase.welcome => WelcomeFlow(
        key: const ValueKey('onboarding-welcome'),
        onAgree: _agree,
        folderAccessDenied: _folderAccessDenied,
      ),
      _GatePhase.done => KeyedSubtree(
        key: const ValueKey('onboarding-done'),
        child: widget.child,
      ),
    };
  }
}

class WelcomeFlow extends StatefulWidget {
  const WelcomeFlow({
    super.key,
    required this.onAgree,
    this.folderAccessDenied = false,
  });

  /// 用户在最后一页明确点击「同意并开始阅读」时回调。
  final Future<void> Function() onAgree;

  /// True after the final tap could not obtain the required folder grant.
  /// The parent keeps this set while it stays on the welcome flow, so the
  /// next tap retries and the guidance remains visible until then.
  final bool folderAccessDenied;

  static const pageCount = 3;

  @override
  State<WelcomeFlow> createState() => _WelcomeFlowState();
}

class _WelcomeFlowState extends State<WelcomeFlow>
    with SingleTickerProviderStateMixin {
  final _pageController = PageController();

  /// PageView 的连续进度（0..2），驱动曲线变形，不触发整页 rebuild。
  final _progress = ValueNotifier<double>(0);

  /// 曲线光点的流动相位；系统开启「减弱动态效果」时不启动。
  /// Finite (1.0.14 heat audit): the dot travels the curve once
  /// over 9s and the ticker stops — the old repeat(reverse: true)
  /// repainted the full-screen curve (path metrics, gradient
  /// wash, 22dp glow stroke) every frame for as long as the
  /// welcome flow stayed open, a resident animation with no
  /// resting state. Paging still morphs the curve via
  /// [_progress]; only the ambient loop is gone.
  late final AnimationController _flow;
  var _flowStarted = false;

  var _index = 0;
  var _agreeing = false;

  // Framework PageView physics + unified timing (1.0.11):
  // pageTransition (250ms since 1.0.19), on the same
  // easeInOutCubicEmphasized curve FadeForwards slides with —
  // welcome paging, page push/pop and drawer dismissal are one
  // motion system.
  static const _pageDuration = MoliMotion.pageTransition;
  static const _pageCurve = Curves.easeInOutCubicEmphasized;

  @override
  void initState() {
    super.initState();
    _flow = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 9),
    );
    _pageController.addListener(() {
      final page = _pageController.page;
      if (page != null) _progress.value = page.clamp(0, 2);
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_flowStarted && !MediaQuery.disableAnimationsOf(context)) {
      _flowStarted = true;
      _flow.forward();
    }
  }

  @override
  void dispose() {
    _flow.dispose();
    _pageController.dispose();
    _progress.dispose();
    super.dispose();
  }

  void _goTo(int page) {
    _pageController.animateToPage(
      page,
      duration: _pageDuration,
      curve: _pageCurve,
    );
  }

  Future<void> _agree() async {
    if (_agreeing) return;
    setState(() => _agreeing = true);
    await widget.onAgree();
    if (mounted) setState(() => _agreeing = false);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final semantic = MoliSemanticColors.of(context);
    final isLast = _index == WelcomeFlow.pageCount - 1;

    // Iron rule (1.0.11): one back, done — system back exits
    // from any welcome page (no page-by-page veto); the
    // 上一步 button is the way back a page.
    return Scaffold(
      body: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            // Semantic gradient: card melting into accentSoft
            // by day, paper into deep accentSoft by night.
            colors: [semantic.card, semantic.accentSoft],
          ),
        ),
        child: Stack(
          children: [
            // 贯穿三页的流动曲线，铺满全屏位于内容之下。
            Positioned.fill(
              child: IgnorePointer(
                // RepaintBoundary (1.0.11 frame audit): the ambient
                // flow curve repaints every frame on 9s cycles;
                // isolate it so it never invalidates the page
                // content layered above it.
                child: RepaintBoundary(
                  child: AnimatedBuilder(
                    animation: Listenable.merge([_progress, _flow]),
                    builder: (context, _) => CustomPaint(
                      painter: MoliFlowCurvePainter(
                        progress: _progress.value,
                        phase: _flow.value,
                        color: semantic.accent,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            SafeArea(
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 560),
                  child: Column(
                    children: [
                      _topBar(context, isLast: isLast),
                      Expanded(
                        child: PageView(
                          controller: _pageController,
                          onPageChanged: (page) =>
                              setState(() => _index = page),
                          children: [
                            _WelcomePage(onOpenLegal: _goTo),
                            const _LegalPage(
                              document: privacyPolicy,
                              icon: Icons.lock_outline_rounded,
                            ),
                            const _LegalPage(
                              document: disclaimer,
                              icon: Icons.info_outline_rounded,
                            ),
                          ],
                        ),
                      ),
                      _bottomBar(context, isLast: isLast, scheme: scheme),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _topBar(BuildContext context, {required bool isLast}) {
    final scheme = Theme.of(context).colorScheme;
    // Standalone floating surfaces (1.0.3): logo capsule on the left,
    // the skip action as its own floating capsule button.
    return SizedBox(
      height: 64,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20),
        child: Row(
          children: [
            MoliFloatingCapsule(
              padding: const EdgeInsets.symmetric(horizontal: 14),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const MoliMark(size: 30),
                  const SizedBox(width: 9),
                  Text(
                    '茉莉',
                    style: MoliType.serif(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: scheme.onSurface,
                      letterSpacing: 1.5,
                    ),
                  ),
                ],
              ),
            ),
            const Spacer(),
            // 跳过：直达最后一页确认同意；最后一页保留占位避免布局跳动。
            SizedBox(
              width: 100,
              height: 48,
              child: isLast
                  ? null
                  : MoliFloatingButton(
                      icon: Icons.skip_next_rounded,
                      label: '跳过',
                      tooltip: '跳过到同意页',
                      onPressed: () => _goTo(WelcomeFlow.pageCount - 1),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _bottomBar(
    BuildContext context, {
    required bool isLast,
    required ColorScheme scheme,
  }) {
    final semantic = MoliSemanticColors.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 10, 20, 18),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (widget.folderAccessDenied) ...[
            _FolderAccessNotice(scheme: scheme, semantic: semantic),
            const SizedBox(height: 12),
          ],
          Semantics(
            label: '第 ${_index + 1} 页，共 ${WelcomeFlow.pageCount} 页',
            child: AnimatedBuilder(
              animation: _progress,
              builder: (context, _) => Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  for (var i = 0; i < WelcomeFlow.pageCount; i++) ...[
                    if (i > 0) const SizedBox(width: 7),
                    _dot(i, scheme),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              if (_index > 0) ...[
                // 上一步：实色悬浮（白/深灰底 + 阴影），56dp 高。
                FilledButton(
                  onPressed: _agreeing ? null : () => _goTo(_index - 1),
                  style: FilledButton.styleFrom(
                    backgroundColor: semantic.card,
                    foregroundColor: scheme.onSurface,
                    minimumSize: const Size(104, 56),
                    elevation: 4,
                    // Cold-blue shadow, never black (1.0.11).
                    shadowColor: semantic.accent.withValues(alpha: 0.22),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(18),
                      side: BorderSide(color: semantic.hairline),
                    ),
                    textStyle: MoliType.sans(
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  child: const Text('上一步'),
                ),
                const SizedBox(width: 12),
              ],
              Expanded(
                child: FilledButton(
                  onPressed: _agreeing
                      ? null
                      : isLast
                      ? _agree
                      : () => _goTo(_index + 1),
                  style: FilledButton.styleFrom(
                    // Theme primary/onPrimary pair: accent+white
                    // by day, nightAccent+night by night — the
                    // old fixed blue/white ignored 黑夜.
                    backgroundColor: scheme.primary,
                    foregroundColor: scheme.onPrimary,
                    minimumSize: const Size(0, 56),
                    elevation: 7,
                    shadowColor: semantic.accent.withValues(alpha: 0.45),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(18),
                    ),
                    textStyle: MoliType.sans(
                      fontSize: 16.5,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.5,
                    ),
                  ),
                  child: _agreeing
                      ? SizedBox(
                          width: 22,
                          height: 22,
                          child: CircularProgressIndicator(
                            strokeWidth: 2.4,
                            color: scheme.onPrimary,
                          ),
                        )
                      : Text(isLast ? '同意并进入茉莉' : '下一步'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _dot(int i, ColorScheme scheme) {
    // 圆点宽度随连续进度伸缩，与曲线变形同节奏。
    final t = (1 - (_progress.value - i).abs()).clamp(0.0, 1.0);
    return Container(
      width: 7 + 17 * t,
      height: 7,
      decoration: BoxDecoration(
        color: Color.lerp(
          MoliSemanticColors.of(context).hairline,
          MoliSemanticColors.of(context).accent,
          Curves.easeOutCubic.transform(t),
        ),
        borderRadius: BorderRadius.circular(4),
      ),
    );
  }
}

/// M3 banner shown when the folder picker was cancelled or access was
/// refused. The icon sits on a raised, rounded tonal plate like the other
/// floating surfaces in the app; it is never displayed as a bare glyph.
class _FolderAccessNotice extends StatelessWidget {
  const _FolderAccessNotice({required this.scheme, required this.semantic});

  final ColorScheme scheme;
  final MoliSemanticColors semantic;

  static const message =
      '还需获得你选择的文件夹访问权限才能进入书架。请再次点击「同意并进入茉莉」，'
      '在系统窗口中选择文件夹并允许访问。';

  @override
  Widget build(BuildContext context) {
    return Semantics(
      key: const ValueKey('onboarding-folder-access-required'),
      liveRegion: true,
      container: true,
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 11, 14, 11),
        decoration: BoxDecoration(
          color: semantic.accentSoft,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: semantic.hairline),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 36,
              height: 36,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: semantic.card,
                borderRadius: BorderRadius.circular(12),
                boxShadow: MoliShadow.card(Theme.of(context).brightness),
              ),
              child: Icon(
                Icons.folder_off_rounded,
                size: 20,
                color: scheme.primary,
              ),
            ),
            const SizedBox(width: 11),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  message,
                  style: MoliType.sans(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    height: 1.45,
                    color: scheme.onSurface,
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

class _WelcomePage extends StatelessWidget {
  const _WelcomePage({required this.onOpenLegal});

  final ValueChanged<int> onOpenLegal;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final semantic = MoliSemanticColors.of(context);
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: Durations.medium1,
      curve: Easing.emphasizedDecelerate,
      builder: (context, t, child) => Opacity(
        opacity: t,
        child: Transform.translate(
          offset: Offset(0, 18 * (1 - t)),
          child: child,
        ),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) => SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(22, 10, 22, 14),
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: constraints.maxHeight - 24),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: 128,
                    height: 128,
                    decoration: BoxDecoration(
                      color: semantic.card.withValues(alpha: 0.92),
                      shape: BoxShape.circle,
                      border: Border.all(color: semantic.hairline),
                      boxShadow: MoliShadow.card(Theme.of(context).brightness),
                    ),
                    alignment: Alignment.center,
                    child: Semantics(
                      label: '茉莉标志',
                      image: true,
                      child: Image.asset(
                        MoliMark.assetPath,
                        width: 82,
                        cacheWidth:
                            (82 * MediaQuery.devicePixelRatioOf(context))
                                .ceil(),
                        fit: BoxFit.contain,
                        filterQuality: FilterQuality.high,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 18),
                Text(
                  '茉莉',
                  style: MoliType.serif(
                    fontSize: 44,
                    fontWeight: FontWeight.w700,
                    height: 1.05,
                    letterSpacing: 6,
                    color: scheme.onSurface,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  '把喜欢的内容，都放在身边。',
                  style: MoliType.serif(
                    fontSize: 21,
                    fontWeight: FontWeight.w600,
                    height: 1.45,
                    letterSpacing: 0.4,
                    color: scheme.onSurface,
                  ),
                ),
                const SizedBox(height: 20),
                LayoutBuilder(
                  builder: (context, cardConstraints) {
                    final width = (cardConstraints.maxWidth - 12) / 2;
                    return Wrap(
                      spacing: 12,
                      runSpacing: 12,
                      children: [
                        _WelcomeFeatureCard(
                          width: width,
                          icon: Icons.auto_stories_rounded,
                          title: '阅读',
                          accent: semantic.accent,
                        ),
                        _WelcomeFeatureCard(
                          width: width,
                          icon: Icons.headphones_rounded,
                          title: '视听',
                          accent: const Color(0xFF2A7F7F),
                        ),
                        _WelcomeFeatureCard(
                          width: width,
                          icon: Icons.photo_library_outlined,
                          title: '漫画',
                          accent: const Color(0xFFD16A8A),
                        ),
                        _WelcomeFeatureCard(
                          width: width,
                          icon: Icons.hub_outlined,
                          title: '扩展',
                          accent: const Color(0xFF8B6B2E),
                        ),
                      ],
                    );
                  },
                ),
                const SizedBox(height: 18),
                // Full width so the Wrap's centre alignment is
                // relative to the page, not its own shrink-wrapped
                // width (the Column is start-aligned).
                SizedBox(
                  width: double.infinity,
                  child: Wrap(
                    alignment: WrapAlignment.center,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      _legalLink(context, '《隐私与使用》', () => onOpenLegal(1)),
                      Text(
                        '·',
                        style: TextStyle(color: scheme.onSurfaceVariant),
                      ),
                      _legalLink(context, '《免责声明》', () => onOpenLegal(2)),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _legalLink(BuildContext context, String label, VoidCallback onTap) {
    return TextButton(
      onPressed: onTap,
      style: TextButton.styleFrom(
        foregroundColor: MoliSemanticColors.of(context).accent,
        minimumSize: const Size(0, 48),
        padding: const EdgeInsets.symmetric(horizontal: 10),
        textStyle: MoliType.sans(fontSize: 14.5, fontWeight: FontWeight.w600),
      ),
      child: Text(label),
    );
  }
}

class _WelcomeFeatureCard extends StatelessWidget {
  const _WelcomeFeatureCard({
    required this.width,
    required this.icon,
    required this.title,
    required this.accent,
  });

  final double width;
  final IconData icon;
  final String title;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final semantic = MoliSemanticColors.of(context);
    // Icon + title only (subtitles removed), centered with
    // the icon above the title; all four
    // cards the same height, growing with the text scale so
    // large fonts never clip the title.
    final scaler = MediaQuery.textScalerOf(context);
    final titleRowHeight = scaler.scale(19 * 1.2).clamp(32.0, 64.0);
    return Container(
      width: width,
      height: 18 + 40 + 10 + titleRowHeight + 18,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
      decoration: BoxDecoration(
        color: semantic.card.withValues(alpha: 0.94),
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: semantic.hairline),
        boxShadow: MoliShadow.card(Theme.of(context).brightness),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: accent.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(icon, color: accent, size: 22),
          ),
          const SizedBox(height: 10),
          Text(
            title,
            maxLines: 1,
            textAlign: TextAlign.center,
            style: MoliType.serif(
              fontSize: 19,
              fontWeight: FontWeight.w700,
              height: 1.2,
              color: scheme.onSurface,
            ),
          ),
        ],
      ),
    );
  }
}

class _LegalPage extends StatelessWidget {
  const _LegalPage({required this.document, required this.icon});

  final LegalDocument document;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final semantic = MoliSemanticColors.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 6, 20, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: semantic.accentSoft,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Icon(icon, color: semantic.accent, size: 23),
              ),
              const SizedBox(width: 13),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      document.title,
                      style: MoliType.serif(
                        fontSize: 24,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 1.5,
                        color: scheme.onSurface,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Expanded(
            child: Container(
              decoration: BoxDecoration(
                color: semantic.card.withValues(alpha: 0.94),
                borderRadius: BorderRadius.circular(22),
                border: Border.all(color: semantic.hairline),
                boxShadow: MoliShadow.card(Theme.of(context).brightness),
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(22),
                child: LegalDocumentBody(document: document),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 一条贯穿三页的茉莉蓝贝塞尔曲线。
///
/// 每页一组控制点关键帧（归一化坐标），[progress] 为 PageView 连续进度：
/// 在相邻关键帧间逐点线性插值，曲线随翻页平滑变形、流动衔接；
/// [phase] 驱动一颗光点（带拖尾）沿曲线缓行，静止时也有呼吸感。
class MoliFlowCurvePainter extends CustomPainter {
  const MoliFlowCurvePainter({
    required this.progress,
    required this.phase,
    required this.color,
  });

  final double progress;
  final double phase;
  final Color color;

  /// 每页 10 个点：起点 + 3 段三次贝塞尔（控制点、控制点、锚点）×3。
  static const _keyframes = <List<Offset>>[
    // ① 欢迎：上扬的 S 形，呼应手写体 M 的起伏。
    [
      Offset(-0.05, 0.80),
      Offset(0.10, 0.80),
      Offset(0.16, 0.44),
      Offset(0.32, 0.42),
      Offset(0.44, 0.40),
      Offset(0.48, 0.68),
      Offset(0.62, 0.70),
      Offset(0.74, 0.72),
      Offset(0.82, 0.36),
      Offset(1.05, 0.32),
    ],
    // ② 隐私协议：沉到卡片下方，舒缓的低波。
    [
      Offset(-0.05, 0.90),
      Offset(0.10, 0.74),
      Offset(0.22, 0.96),
      Offset(0.36, 0.88),
      Offset(0.48, 0.80),
      Offset(0.58, 0.98),
      Offset(0.72, 0.90),
      Offset(0.84, 0.82),
      Offset(0.94, 0.94),
      Offset(1.05, 0.86),
    ],
    // ③ 免责声明：重新上扬，指向「同意」按钮方向收束。
    [
      Offset(-0.05, 0.84),
      Offset(0.10, 0.64),
      Offset(0.22, 0.88),
      Offset(0.36, 0.72),
      Offset(0.48, 0.58),
      Offset(0.58, 0.80),
      Offset(0.72, 0.66),
      Offset(0.84, 0.54),
      Offset(0.94, 0.62),
      Offset(1.05, 0.48),
    ],
  ];

  Path _path(Size size) {
    final p = progress.clamp(0.0, 2.0);
    final from = p.floor().clamp(0, 1);
    final t = Curves.easeInOutCubic.transform(p - from);
    Offset point(int i) {
      final a = _keyframes[from][i];
      final b = _keyframes[from + 1][i];
      final o = Offset.lerp(a, b, t)!;
      return Offset(o.dx * size.width, o.dy * size.height);
    }

    final start = point(0);
    return Path()
      ..moveTo(start.dx, start.dy)
      ..cubicTo(
        point(1).dx,
        point(1).dy,
        point(2).dx,
        point(2).dy,
        point(3).dx,
        point(3).dy,
      )
      ..cubicTo(
        point(4).dx,
        point(4).dy,
        point(5).dx,
        point(5).dy,
        point(6).dx,
        point(6).dy,
      )
      ..cubicTo(
        point(7).dx,
        point(7).dy,
        point(8).dx,
        point(8).dy,
        point(9).dx,
        point(9).dy,
      );
  }

  @override
  void paint(Canvas canvas, Size size) {
    final path = _path(size);

    // 曲线下方的淡蓝水洗，随曲线一同变形。
    final wash = Path.from(path)
      ..lineTo(size.width * 1.05, size.height)
      ..lineTo(-size.width * 0.05, size.height)
      ..close();
    canvas.drawPath(
      wash,
      Paint()
        ..shader = ui.Gradient.linear(
          Offset(0, size.height * 0.35),
          Offset(0, size.height),
          [color.withValues(alpha: 0.0), color.withValues(alpha: 0.09)],
        ),
    );

    // 同一条曲线的柔光晕 + 主线。
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 22
        ..strokeCap = StrokeCap.round
        ..color = color.withValues(alpha: 0.10),
    );
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3.2
        ..strokeCap = StrokeCap.round
        ..color = color.withValues(alpha: 0.9),
    );

    // 沿曲线缓行的光点与拖尾；翻页时相位叠加进度，流动不断。
    final metrics = path.computeMetrics().toList();
    if (metrics.isEmpty) return;
    final metric = metrics.first;
    final head = (phase * 0.9 + progress * 0.06) % 1.0;
    for (var i = 5; i >= 0; i--) {
      final t = head - i * 0.016;
      if (t < 0) continue;
      final tangent = metric.getTangentForOffset(t * metric.length);
      if (tangent == null) continue;
      final fade = 1 - i / 6;
      canvas.drawCircle(
        tangent.position,
        2.2 + 3.4 * fade,
        Paint()..color = color.withValues(alpha: 0.16 + 0.7 * fade),
      );
    }
  }

  @override
  bool shouldRepaint(MoliFlowCurvePainter oldDelegate) =>
      oldDelegate.progress != progress ||
      oldDelegate.phase != phase ||
      oldDelegate.color != color;
}
