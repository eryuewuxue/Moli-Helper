import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../widgets/moli_loading.dart';
import '../../widgets/moli_spinner.dart';

import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../core/app_theme.dart';
import '../../data/library_repository.dart';
import '../../import/import_service.dart';
import '../../import/incoming_save_flow.dart';
import '../../widgets/book_cover.dart';
import '../../widgets/edge_blur_band.dart';
import '../../widgets/floating_button.dart';
import '../../widgets/moli_bottom_bar.dart';
import '../../widgets/moli_mark.dart';
import '../../widgets/moli_snackbar.dart';
import '../extensions/extension_screens.dart';
import '../reader/comic_reader_screen.dart';
import '../reader/tts_mini_player.dart';
import '../reader/audio_player_screen.dart';
import 'book_detail_opener.dart' show resolvePlusShelfDetailPage;
import 'book_detail_screen.dart';
import 'browse_history_screen.dart';
import 'book_file_picker.dart';
import 'library_controller.dart';
import 'root_nav.dart';
import 'settings_screen.dart';
import 'shelf_search_screen.dart';
import 'shelf_tools.dart';
import 'stats_screen.dart';
import 'user_error.dart';
import '../../widgets/moli_page_route.dart';

class LibraryScreen extends StatefulWidget {
  const LibraryScreen({super.key});

  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen> {
  final _scrollController = ScrollController();

  /// The stats root page's scroller, owned here so re-tapping
  /// the selected 统计 tab scrolls it to the top (the shelf
  /// pattern above).
  final _statsScrollController = ScrollController();
  final _searchController = TextEditingController();

  /// True while the shelf is scrolling (drag or ballistic). The
  /// edge blur bands drop their BackdropFilters then (1.0.14 heat
  /// audit): four backdrop passes (2 bands x 2 layers, sigma
  /// 16/40 over ~260dp of full-width shelf) re-blurring on every
  /// scroll frame is the shell's main GPU/heat cost, exactly as
  /// the reader already suspends its bands while a page slides
  /// (1.0.13). The tint gradient alone keeps the edge melt while
  /// scrolling; blur returns [_blurReturnDelay] after the scroll
  /// settles. A notifier, not setState, so scroll start/end
  /// rebuilds only the two bands, never the grid.
  final _shelfScrolling = ValueNotifier<bool>(false);
  Timer? _blurReturnTimer;
  Timer? _routeBlurReturnTimer;
  Timer? _rootSettleTimer;
  static const _blurReturnDelay = Duration(milliseconds: 140);

  /// True while a pushed page/sheet/dialog is transitioning over
  /// the shell (push entrance, pop exit, predictive-back preview
  /// and its cancel rebound — all drive this root route's
  /// secondary animation; the primary covers the shell's own
  /// entrance). The shelf bands drop their BackdropFilters for
  /// exactly that window (1.0.16 integration): the shelf is
  /// being scaled/shifted/faded by the framework transition, so
  /// resident backdrop passes would re-blur on every transition
  /// frame for a page nobody can read yet — the same cost the
  /// scroll suspension already removes. Settled states keep
  /// blur: uncovered at rest, and covered by a settled
  /// non-opaque sheet/dialog (visible around the card, static,
  /// so the passes cost nothing per frame). A notifier, not
  /// setState, so transition start/end rebuilds only the two
  /// bands, never the grid.
  final _routeTransitioning = ValueNotifier<bool>(false);

  /// Scroll + route-transition blur gate for the shelf bands,
  /// merged once so the bands' [ListenableBuilder]s never churn
  /// subscriptions across rebuilds.
  late final Listenable _blurGate = Listenable.merge([
    _shelfScrolling,
    _routeTransitioning,
  ]);
  Animation<double>? _routeAnimation;
  Animation<double>? _routeSecondaryAnimation;

  void _onRouteAnimation() {
    bool animating(Animation<double>? animation) =>
        animation != null &&
        (animation.status == AnimationStatus.forward ||
            animation.status == AnimationStatus.reverse);
    final transitioning =
        animating(_routeAnimation) || animating(_routeSecondaryAnimation);
    if (transitioning) {
      _routeBlurReturnTimer?.cancel();
      _routeTransitioning.value = true;
    } else if (_routeTransitioning.value &&
        !(_routeBlurReturnTimer?.isActive ?? false)) {
      // batch185: blur returns a beat after the exit settles, so
      // its fade-in never lands on the same frame as the return
      // reload repaint (the occasional treasure-page flash).
      _routeBlurReturnTimer = Timer(const Duration(milliseconds: 160), () {
        if (mounted) _routeTransitioning.value = false;
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    final animation = route?.animation;
    final secondary = route?.secondaryAnimation;
    if (!identical(animation, _routeAnimation) ||
        !identical(secondary, _routeSecondaryAnimation)) {
      _routeAnimation?.removeListener(_onRouteAnimation);
      _routeSecondaryAnimation?.removeListener(_onRouteAnimation);
      _routeAnimation = animation;
      _routeSecondaryAnimation = secondary;
      _routeAnimation?.addListener(_onRouteAnimation);
      _routeSecondaryAnimation?.addListener(_onRouteAnimation);
      _onRouteAnimation();
    }
  }

  bool _onShelfScroll(ScrollNotification notification) {
    if (notification is ScrollStartNotification) {
      _blurReturnTimer?.cancel();
      _shelfScrolling.value = true;
    } else if (notification is ScrollEndNotification) {
      _blurReturnTimer?.cancel();
      _blurReturnTimer = Timer(_blurReturnDelay, () {
        if (mounted) _shelfScrolling.value = false;
      });
    }
    return false; // observe only; never consume the notification
  }

  /// Current root page. All pages stay mounted under one
  /// always-visible bottom bar (1.0.6) — extensions/stats/settings
  /// are sibling root pages, not pushed routes, so shelf
  /// scroll/search state survives a round trip. 1.0.9 cross-fades
  /// between them (see _buildRootPages). Bar order/visibility is
  /// the user's 设置 · 导航栏 choice ([RootNav]); this only tracks
  /// which page is showing.
  RootTab _tab = RootTab.mine;

  /// Tab whose fade has settled; the other page goes Offstage
  /// only then, so at rest the inactive page is truly offstage
  /// (no paint, no semantics, no finders) — IndexedStack's
  /// resting semantics, with both pages kept mounted so shelf
  /// scroll/search and settings state survive the switch.
  RootTab _settledTab = RootTab.mine;

  void _switchTab(RootTab tab) {
    if (tab == _tab) return;
    setState(() => _tab = tab);
    // batch188：新页立即不透明（不再从全透明淡入 250ms 露出
    // 底色闪屏），旧页 62ms 淡出后才算落定——模糊带等落定
    // 才恢复，不与淡出同帧；快速连切只认最后一次。
    _rootSettleTimer?.cancel();
    _rootSettleTimer = Timer(MoliMotion.rootSwitchOut, () {
      if (mounted && _tab == tab && _settledTab != tab) {
        setState(() => _settledTab = tab);
      }
    });
  }

  void _onTabTap(RootTab tab) {
    if (_tab != tab) {
      _switchTab(tab);
      return;
    }
    final scroller = switch (tab) {
      RootTab.mine => _scrollController,
      RootTab.stats => _statsScrollController,
      _ => null,
    };
    if (scroller != null && scroller.hasClients) {
      scroller.animateTo(
        0,
        duration: MoliMotion.normal,
        curve: MoliMotion.curve,
      );
    }
  }

  /// 设置 · 导航栏 edits land here live: if the showing page was
  /// just hidden, fall back to the first visible tab instead of
  /// stranding the user on a page the bar no longer offers.
  void _onRootNavChanged() {
    if (!mounted) return;
    final fallback = RootNav.config.value.fallbackFor(_tab);
    if (fallback != _tab) _switchTab(fallback);
  }

  Future<void> _loadRootNav(LibraryController controller) async {
    final generation = RootNav.generation;
    try {
      final stored = await controller.repository.getSetting(RootNav.settingKey);
      if (!mounted) return;
      RootNav.applyLoaded(RootNavConfig.decode(stored), generation);
    } catch (_) {
      // A broken settings read keeps the default bar; 设置 re-reads.
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      final controller = context.read<LibraryController>();
      RootNav.config.addListener(_onRootNavChanged);
      unawaited(_loadRootNav(controller));
      await controller.init();
      // Disposed during init: never register the static native
      // listeners (they have no cancel API and would pin this
      // State's closures for the process lifetime).
      if (!mounted) return;
      // Files opened/shared from other apps: hot-start pushes plus
      // anything held pending through cold start / welcome flow.
      IncomingFiles.listen(_handleIncomingFiles);
      // Third-party save fallback outcomes (cancel/failure) get an
      // in-page message on top of the native toast.
      IncomingSaveFlow.listen(_handleIncomingSaveEvent);
      final pending = await IncomingFiles.takePending();
      if ((pending.files.isNotEmpty || pending.failures.isNotEmpty) &&
          mounted) {
        await _handleIncomingFiles(pending);
      }
    });
  }

  // No scroll listener (1.0.11 frame audit): the old _scrolled
  // flag was passed to the floating header, which never read it,
  // so crossing the scroll threshold rebuilt the whole shell
  // (grid + settings + bottom bar) for nothing.

  @override
  void dispose() {
    RootNav.config.removeListener(_onRootNavChanged);
    _routeAnimation?.removeListener(_onRouteAnimation);
    _routeSecondaryAnimation?.removeListener(_onRouteAnimation);
    _routeTransitioning.dispose();
    _blurReturnTimer?.cancel();
    _routeBlurReturnTimer?.cancel();
    _rootSettleTimer?.cancel();
    _shelfScrolling.dispose();
    _scrollController.dispose();
    _statsScrollController.dispose();
    _searchController.dispose();
    super.dispose();
  }

  /// A book handed over from another app: import it (dedupe and
  /// limits reuse the normal pipeline), then open it — the user
  /// tapped the file to read it. Duplicates open the shelf copy with
  /// a clear message instead of importing twice.

  void _handleIncomingSaveEvent(IncomingSaveEvent event) {
    if (!mounted) return;
    final name = event.name.isEmpty ? '该文件' : '《${event.name}》';
    final message = switch (event.kind) {
      IncomingSaveEventKind.saved => null, // import announce follows
      IncomingSaveEventKind.cancelled => '已取消保存$name，未导入。',
      IncomingSaveEventKind.failed => sanitizeUserMessage(
        event.message,
        '保存$name 失败，未导入，请重新打开该文件重试。',
      ),
    };
    if (message == null) return;
    showMoliSnackBar(context, message);
  }

  Future<void> _handleIncomingFiles(PickedBookBatch batch) async {
    if (!mounted || (batch.files.isEmpty && batch.failures.isEmpty)) {
      return;
    }
    final controller = context.read<LibraryController>();
    // .js/.mjs/.javascript 走扩展导入确认（不自动安装），书籍照常导入并
    // 自动进入第一本；混合批次两路都处理。
    final extensionFiles = batch.files.where((f) => f.isExtension).toList();
    final bookFiles = batch.files.where((f) => !f.isExtension).toList();
    for (final file in extensionFiles) {
      if (!mounted) return;
      try {
        final script = await File(file.path).readAsString();
        if (!mounted) return;
        await showIncomingExtensionConfirm(
          context,
          fileName: file.name,
          script: script,
        );
      } catch (e) {
        if (mounted) {
          showMoliSnackBar(context, '扩展文件「${file.name}」读取失败：$e');
        }
      } finally {
        // 应用内副本用完即删，不留脚本残留。
        unawaited(File(file.path).delete().catchError((_) => File(file.path)));
      }
    }
    if (!mounted) return;
    if (bookFiles.isEmpty && batch.failures.isEmpty) return;
    final outcomes = await controller.importNativeFiles(
      bookFiles,
      failures: batch.failures,
    );
    if (!mounted) return;
    hideMoliSnackBar(context);
    if (outcomes.length > 1 &&
        outcomes.any((o) => o.status == ImportStatus.imported)) {
      await _openFirstImported(controller, outcomes);
      return;
    }
    if (outcomes.length == 1) {
      final outcome = outcomes.single;
      if (outcome.status == ImportStatus.imported && outcome.bookId != null) {
        final item = controller.allItems
            .where((e) => e.book.id == outcome.bookId)
            .firstOrNull;
        if (item != null) {
          await _openReader(item);
          return;
        }
      }
      if (outcome.status == ImportStatus.duplicate) {
        final item = controller.allItems
            .where((e) => e.book.title == outcome.title)
            .firstOrNull;
        _announceOutcomes(outcomes);
        if (item != null) await _openReader(item);
        return;
      }
    }
    _announceOutcomes(outcomes);
  }

  Future<void> _importLocal() async {
    final controller = context.read<LibraryController>();
    final outcomes = await controller.pickAndImport();
    if (!mounted) return;
    await _openFirstImported(controller, outcomes);
  }

  /// 导入后自动进入：打开第一本成功导入的书（批量也只进第一本），
  /// 返回书架后再报批量结果。没有成功导入时照常提示。
  Future<void> _openFirstImported(
    LibraryController controller,
    List<ImportOutcome> outcomes,
  ) async {
    final first = outcomes
        .where((o) => o.status == ImportStatus.imported && o.bookId != null)
        .firstOrNull;
    final item = first == null
        ? null
        : controller.allItems
              .where((e) => e.book.id == first.bookId)
              .firstOrNull;
    if (item == null) {
      _announceOutcomes(outcomes);
      return;
    }
    await _openReader(item);
    if (mounted && outcomes.length > 1) _announceOutcomes(outcomes);
  }

  /// 书架 +：与扩展页同一个导入抽屉（导入本地文件 / 导入 JS 扩展）。
  Future<void> _openImportSheet() async {
    FocusManager.instance.primaryFocus?.unfocus();
    await showMoliImportDrawer(context, onImportBook: _importLocal);
  }

  void _announceOutcomes(List<ImportOutcome> outcomes) {
    if (outcomes.isEmpty) return; // file picker was cancelled
    String message;
    final imported = outcomes
        .where((o) => o.status == ImportStatus.imported)
        .toList();
    final failed = outcomes
        .where((o) => o.status == ImportStatus.failed)
        .toList();
    final duplicates = outcomes
        .where((o) => o.status == ImportStatus.duplicate)
        .toList();
    if (imported.length == 1 && outcomes.length == 1) {
      message = '已把《${imported.first.title}》放上书架';
    } else if (imported.isNotEmpty) {
      final rest = [
        if (duplicates.isNotEmpty) '${duplicates.length} 本已在书架',
        if (failed.isNotEmpty)
          '${failed.length} 本失败：${sanitizeUserMessage(failed.first.message, '文件无法导入，请确认文件完整后重试')}',
      ];
      message =
          '已导入 ${imported.length} 本${rest.isEmpty ? '' : '，${rest.join('，')}'}';
    } else if (duplicates.isNotEmpty) {
      message = '《${duplicates.first.title}》已经在书架上了';
    } else {
      message = failed.isEmpty
          ? '没有可导入的书籍'
          : sanitizeUserMessage(failed.first.message, '导入失败，请确认文件完整后重试。');
    }
    showMoliSnackBar(context, message);
  }

  Future<void> _openReader(BookShelfItem item) async {
    final controller = context.read<LibraryController>();
    // An import toast must not linger over the reader's first page.
    hideMoliSnackBar(context);
    final route = MoliPageRoute<void>(
      builder: (_) => ReaderContainer(
        book: item.book,
        repository: controller.repository,
        onReselectSource: () => controller.rebindBookSource(item.book.id),
      ),
    );
    // Plain push always (1.0.17): from the detail page the
    // detail route stays under the reader, so back returns to
    // the detail page (the 1.0.14 pushReplacement landed back
    // on the shelf — user feedback). One framework entrance
    // over the detail page; no pop-then-push triple transition.
    await Navigator.of(context).push(route);
    if (!mounted) return;
    // batch142: reload after the exit transition settles, not
    // mid-exit (push future completes at pop start).
    await waitForRouteReturn(context);
    if (!mounted) return;
    // batch185: one coalesced paint on return, no flash chain.
    await controller.reload(coalesce: true);
  }

  /// Detail page entry (1.0.10): long-pressing a book. A plain tap
  /// anywhere on the book opens the reader directly; every book
  /// action lives behind the detail page's top-right 功能收纳键.
  /// Pushed as a plain [MaterialPageRoute] like every page, so
  /// enter / pop / predictive-back use the one framework
  /// transition from the theme.
  Future<void> _openDetail(BookShelfItem item) async {
    // batch216：扩展+的东西加入宝藏后，打开详情是扩展+
    // 自己的详情页；扩展+没设计页面才走软件默认详情。
    final plusPage = await resolvePlusShelfDetailPage(
      context,
      book: item.book,
      repository: context.read<LibraryController>().repository,
    );
    if (!mounted) return;
    if (plusPage != null) {
      await Navigator.of(context)
          .push<void>(MoliPageRoute<void>(builder: (_) => plusPage));
      if (!mounted) return;
      await waitForRouteReturn(context);
      if (!mounted) return;
      await context.read<LibraryController>().reload(coalesce: true);
      return;
    }
    final deleted = await Navigator.of(context).push<bool>(
      MoliPageRoute<bool>(
        builder: (_) => BookDetailScreen(
          bookId: item.book.id,
          onRead: (fresh) => _openReader(fresh),
        ),
      ),
    );
    if (!mounted) return;
    // batch142: snackbar + reload after the exit settles.
    await waitForRouteReturn(context);
    if (!mounted) return;
    if (deleted == true) {
      showMoliSnackBar(context, '已移除《${item.book.title}》');
    }
    await context.read<LibraryController>().reload(coalesce: true);
  }

  @override
  Widget build(BuildContext context) {
    final controller = context.watch<LibraryController>();
    final scheme = Theme.of(context).colorScheme;
    // No AnnotatedRegion here (1.0.14 dedup): app.dart's builder
    // already annotates the whole app with the same overlay
    // style from the effective appearance.
    // Iron rule (1.0.11): one back, done — from any root
    // page. No PopScope veto: back on 统计/设置 exits the app
    // exactly like back on 书架 (the old settings->shelf->exit
    // two-step is gone); the bottom bar switches roots.
    return Scaffold(
      backgroundColor: scheme.surface,
      body: Stack(
        children: [
          _buildRootPages(context, controller),
          if (controller.importProgress != null)
            _ImportProgressCapsule(progress: controller.importProgress!),
          // TTS 迷你播放条（纯 Dart，可拖动贴边）：自带定位的
          // Stack 直子，默认底栏上方居中。推入的阅读/听书页
          // 盖住 shell 时自动不可见，回到根页即出现；非播放
          // 状态内部收缩为零尺寸，不占位、不拦触摸。
          TtsMiniPlayer(repository: controller.repository),
          const AudioMiniPlayer(),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: RepaintBoundary(
              // Bar order/visibility follows 设置 · 导航栏 live;
              // the capsule stays compact and centred (fewer tabs
              // just share the same width). Re-tapping 我的/统计
              // scrolls that root page back to the top.
              child: ValueListenableBuilder<RootNavConfig>(
                valueListenable: RootNav.config,
                builder: (context, nav, _) => MoliBottomBar(
                  // ~85dp per tab: hiding tabs shrinks the capsule
                  // instead of stretching the survivors.
                  maxWidth: (85.0 * nav.visibleTabs.length).clamp(
                    170.0,
                    MoliSpace.rootBarMaxWidth,
                  ),
                  items: [
                    for (final tab in nav.visibleTabs)
                      MoliBottomBarItem(
                        icon: _tab == tab ? tab.selectedIcon : tab.icon,
                        // 扩展+：同扩展图标，内部加 +。
                        plusBadge: tab == RootTab.extensionsPlus,
                        label: tab.label,
                        selected: _tab == tab,
                        onTap: () => _onTabTap(tab),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// The three sibling root pages （我的/统计/设置）, fading on switch.
  ///
  /// 1.0.10 ghost fix + unified transition: the old simultaneous
  /// 250ms cross-fade let the shelf's continue card and sort
  /// toolbar show through the half-transparent settings page
  /// (double-exposure 重影）, and its timing matched nothing else
  /// in the app. Root pages are siblings, not routes, so they
  /// cannot run the route transition itself; they now mirror the
  /// framework FadeForwards timing every pushed page uses — the
  /// outgoing page fades out over the first quarter
  /// ([MoliMotion.rootSwitchOut]) while the incoming page fades
  /// in over the full [MoliMotion.pageTransition] on the same
  /// framework curve, over the opaque surface backing below.
  /// By the time the incoming page is half visible the outgoing
  /// one is already gone, so nothing ghosts; the fixed toolbar /
  /// continue card never slide with the tab, they simply fade
  /// with their own page, clipped to it.
  ///
  /// All pages stay mounted (state preservation), pointer /
  /// semantics / focus of the inactive pages are excluded
  /// immediately, and they go Offstage once the fade settles.
  Widget _buildRootPages(BuildContext context, LibraryController controller) {
    final scheme = Theme.of(context).colorScheme;
    return ColoredBox(
      // Opaque backing, like FadeForwards' backgroundColor layer:
      // mid-fade you see surface, never the other page.
      color: scheme.surface,
      child: Stack(
        children: [
          _rootPage(
            RootTab.mine,
            KeyedSubtree(
              key: const ValueKey('root-shelf'),
              child: _buildShelf(context, controller),
            ),
          ),
          _rootPage(
            RootTab.extensions,
            KeyedSubtree(
              key: const ValueKey('root-discover'),
              // 扩展页搜索/+ 与「我的」页同一个搜索页面、同一个导入抽屉。
              child: ListenableBuilder(
                listenable: _routeTransitioning,
                builder: (context, _) => ExtensionDiscoverPage(
                  active: _tab == RootTab.extensions,
                  blurEnabled:
                      _tab == RootTab.extensions &&
                      _settledTab == RootTab.extensions &&
                      !_routeTransitioning.value,
                  onSearch: () async => _openShelfSearch(context),
                  onPlus: _openImportSheet,
                ),
              ),
            ),
          ),
          _rootPage(
            RootTab.extensionsPlus,
            KeyedSubtree(
              key: const ValueKey('root-extensions-plus'),
              // 扩展+板块：设计与扩展页一样，只显增强扩展。
              child: ListenableBuilder(
                listenable: _routeTransitioning,
                builder: (context, _) => ExtensionDiscoverPage(
                  plusOnly: true,
                  active: _tab == RootTab.extensionsPlus,
                  blurEnabled:
                      _tab == RootTab.extensionsPlus &&
                      _settledTab == RootTab.extensionsPlus &&
                      !_routeTransitioning.value,
                  onSearch: () async => _openShelfSearch(context),
                  onPlus: _openImportSheet,
                ),
              ),
            ),
          ),
          _rootPage(
            RootTab.stats,
            // Route-transition gate (1.0.16): a pushed page/sheet
            // covering the stats root suspends its bands for the
            // transition window, same as the shelf bands.
            ListenableBuilder(
              listenable: _routeTransitioning,
              builder: (context, _) => StatsScreen(
                key: const ValueKey('root-stats'),
                active: _tab == RootTab.stats,
                // Blur only at rest on the settled stats root,
                // exactly as the shelf bands gate on tab 0.
                blurEnabled:
                    _tab == RootTab.stats &&
                    _settledTab == RootTab.stats &&
                    !_routeTransitioning.value,
                repository: controller.repository,
                scrollController: _statsScrollController,
                onGoShelf: () => _switchTab(RootTab.mine),
                // 时长列表点书：与书架点书同一路径进阅读器。
                onOpenBook: (bookId) {
                  final item = controller.allItems
                      .where((e) => e.book.id == bookId)
                      .firstOrNull;
                  if (item != null) _openReader(item);
                },
              ),
            ),
          ),
          _rootPage(
            RootTab.settings,
            // Same route-transition blur gate as the stats root.
            ListenableBuilder(
              listenable: _routeTransitioning,
              builder: (context, _) => SettingsScreen(
                key: const ValueKey('root-settings'),
                active: _tab == RootTab.settings,
                blurEnabled:
                    _tab == RootTab.settings &&
                    _settledTab == RootTab.settings &&
                    !_routeTransitioning.value,
                repository: controller.repository,
                onDataChanged: () => controller.reload(),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _rootPage(RootTab index, Widget child) {
    final active = _tab == index;
    return Positioned.fill(
      child: Offstage(
        // At rest only the settled page is onstage; mid-fade both
        // are, with the outgoing one gone in the first quarter.
        offstage: !active && _settledTab == _tab,
        child: IgnorePointer(
          ignoring: !active,
          child: ExcludeSemantics(
            excluding: !active,
            child: ExcludeFocus(
              excluding: !active,
              child: AnimatedOpacity(
                opacity: active ? 1 : 0,
                // batch188：新页零时长直接不透明——旧实现从
                // 全透明淡入 250ms，中间整页露出底色（闪屏），
                // 且两页同时走 opacity 合成层 250ms。旧页仍
                // 62ms 淡出：新页在上层时直接盖住，在下层时
                // 旧页淡出露出新页，两种方向都不露底色。
                duration: active
                    ? MoliMotion.rootSwitchIn
                    : MoliMotion.rootSwitchOut,
                curve: MoliMotion.rootSwitchCurve,
                // 落定由 _switchTab 的定时器统一判定；零时长
                // 淡入的 onEnd 会在 build 中同步回调 setState。
                child: TickerMode(
                  enabled: active,
                  child: RepaintBoundary(child: child),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _openShelfSearch(BuildContext context) {
    FocusManager.instance.primaryFocus?.unfocus();
    return Navigator.of(context)
        .push(MoliPageRoute<void>(builder: (_) => const ShelfSearchScreen()));
  }

  Future<void> _openShelfTools(
    BuildContext context,
    LibraryController controller,
  ) async {
    await showShelfToolsSheet(
      context: context,
      controller: controller,
      onDetail: (item) {
        if (mounted) _openDetail(item);
      },
    );
  }

  /// The shelf root page. The bottom bar is owned by the shell
  /// (see [build]) so it stays visible over settings too.
  Widget _buildShelf(BuildContext context, LibraryController controller) {
    final scheme = Theme.of(context).colorScheme;
    final all = controller.allItems;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Stack(
      children: [
        const Positioned.fill(child: ExcludeSemantics(child: _ShelfBackdrop())),
        LayoutBuilder(
          builder: (context, constraints) {
            final insets = MediaQuery.paddingOf(context);
            final width = constraints.maxWidth;
            final side = width >= 1100
                ? 36.0
                : width >= 700
                ? 30.0
                : 18.0;
            final contentWidth = math.min(width - side * 2, 1180.0);
            final horizontal = (width - contentWidth) / 2;
            return Stack(
              children: [
                NotificationListener<ScrollNotification>(
                  onNotification: _onShelfScroll,
                  child: CustomScrollView(
                    controller: _scrollController,
                    // Platform physics via MoliScrollBehavior
                    // (Android clamping+stretch, iOS bouncing).
                    // AlwaysScrollable keeps overscroll available
                    // on a short shelf.
                    physics: const AlwaysScrollableScrollPhysics(),
                    slivers: [
                      SliverPadding(
                        padding: EdgeInsets.fromLTRB(
                          horizontal,
                          insets.top + 74,
                          horizontal,
                          insets.bottom + MoliSpace.bottomBarClearance,
                        ),
                        sliver: SliverMainAxisGroup(
                          slivers: [
                            SliverToBoxAdapter(
                              child: Padding(
                                padding: const EdgeInsets.only(
                                  top: 4,
                                  bottom: 8,
                                ),
                                child: Row(
                                  children: [
                                    Expanded(
                                      child: Semantics(
                                        header: true,
                                        child: Text(
                                          '我的宝藏',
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
                                    ShelfRoundAction(
                                      tooltip: '浏览记录',
                                      icon: Icons.history_rounded,
                                      onTap: () => Navigator.of(context).push(
                                        MoliPageRoute<void>(
                                          builder: (_) => BrowseHistoryPage(
                                            controller: controller,
                                          ),
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    ShelfRoundAction(
                                      tooltip: '我的工具',
                                      icon: Icons.widgets_rounded,
                                      onTap: () =>
                                          _openShelfTools(context, controller),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            if (controller.loading && all.isEmpty)
                              const SliverToBoxAdapter(child: _LoadingView())
                            else if (controller.loadError != null &&
                                all.isEmpty)
                              SliverToBoxAdapter(
                                child: _ErrorView(
                                  message: controller.loadError!,
                                  onRetry: () =>
                                      controller.reload(showSpinner: true),
                                ),
                              )
                            else if (all.isEmpty)
                              // batch230：整片空宝藏区域（图案+文案+
                              // 按钮整组）在标题以下、底栏以上的页面
                              // 区域上下左右居中，不再贴在标题下方。
                              // 最小高度按页面剩余空间算（扣顶部留白、
                              // 标题行、底栏留白），内容更高时按内容
                              // 撑开仍可滚动，不截断。
                              SliverToBoxAdapter(
                                child: ConstrainedBox(
                                  constraints: BoxConstraints(
                                    minHeight: math.max(
                                      0,
                                      constraints.maxHeight -
                                          (insets.top + 74) -
                                          (math.max(
                                                42,
                                                (width < 560 ? 31 : 36) * 1.2,
                                              ) +
                                              12) -
                                          (insets.bottom +
                                              MoliSpace.bottomBarClearance),
                                    ),
                                  ),
                                  child: Center(
                                    child: _EmptyShelf(
                                      importing: controller.importing,
                                      onImport: _importLocal,
                                      width: contentWidth,
                                    ),
                                  ),
                                ),
                              )
                            else ...[
                              if (controller.continueItem case final cont?)
                                SliverToBoxAdapter(
                                  child: Padding(
                                    padding: const EdgeInsets.only(top: 18),
                                    child: RepaintBoundary(
                                      child: _ContinueCard(
                                        item: cont,
                                        chapterTitle:
                                            controller.continueChapterTitle,
                                        coverBytes: controller.coverFor(cont),
                                        onTap: () => _openReader(cont),
                                        onLongPress: () => _openDetail(cont),
                                      ),
                                    ),
                                  ),
                                ),
                              SliverToBoxAdapter(
                                child: Padding(
                                  padding: const EdgeInsets.only(top: 18),
                                  child: RepaintBoundary(
                                    child: ShelfControls(
                                      controller: controller,
                                    ),
                                  ),
                                ),
                              ),
                              if (controller.visibleItems.isEmpty)
                                SliverToBoxAdapter(
                                  child: _NoResults(
                                    query: controller.query,
                                    onClear: () {
                                      _searchController.clear();
                                      controller.setQuery('');
                                      controller.setFilter(ShelfFilter.all);
                                      controller.setContentFilter(
                                        ShelfContentFilter.all,
                                      );
                                    },
                                  ),
                                )
                              else if (controller.layout == ShelfLayout.list ||
                                  controller.layout == ShelfLayout.compactList)
                                _ShelfList(
                                  items: controller.visibleItems,
                                  coverFor: controller.coverFor,
                                  isPinned: controller.isPinned,
                                  compact:
                                      controller.layout ==
                                      ShelfLayout.compactList,
                                  showTitle: controller.showTitle,
                                  showAuthor: controller.showAuthor,
                                  onOpen: _openReader,
                                  onDetail: _openDetail,
                                )
                              else
                                _ShelfGrid(
                                  items: controller.visibleItems,
                                  coverFor: controller.coverFor,
                                  isPinned: controller.isPinned,
                                  layout: controller.layout,
                                  showTitle: controller.showTitle,
                                  showAuthor: controller.showAuthor,
                                  onOpen: _openReader,
                                  onDetail: _openDetail,
                                ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                // Edge-to-edge background blur bands: shelf content
                // scrolls underneath both, fading at the screen edges.
                // The floating header itself is solid (no blur).
                // Blur only at rest on the settled shelf root
                // (1.0.14): not while scrolling (see
                // _shelfScrolling), not during the root-page
                // fade, when the whole shelf is an opacity layer
                // and the bands would re-blur every fade frame,
                // and not while a pushed page/sheet/dialog is
                // transitioning over the shell (1.0.16, see
                // _routeTransitioning).
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  height: insets.top + 150,
                  child: ListenableBuilder(
                    listenable: _blurGate,
                    builder: (context, _) => EdgeBlurBand(
                      fromTop: true,
                      tint: scheme.surface,
                      isDark: isDark,
                      blurEnabled:
                          !_shelfScrolling.value &&
                          !_routeTransitioning.value &&
                          _tab == RootTab.mine &&
                          _settledTab == RootTab.mine,
                    ),
                  ),
                ),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  height: insets.bottom + 110,
                  child: ListenableBuilder(
                    listenable: _blurGate,
                    builder: (context, _) => EdgeBlurBand(
                      fromTop: false,
                      tint: scheme.surface,
                      isDark: isDark,
                      blurEnabled:
                          !_shelfScrolling.value &&
                          !_routeTransitioning.value &&
                          _tab == RootTab.mine &&
                          _settledTab == RootTab.mine,
                    ),
                  ),
                ),
                Positioned(
                  // Search stays fixed above the + FAB and right-aligned
                  // with it (both centres line up: FAB is 56 wide, this
                  // is 48 wide, hence the +4).
                  right: math.max(horizontal, 18.0) + 4,
                  bottom: insets.bottom + 180,
                  child: MoliFloatingButton(
                    key: const ValueKey('shelf-floating-search'),
                    icon: Icons.search_rounded,
                    tooltip: '搜索',
                    onPressed: () => _openShelfSearch(context),
                  ),
                ),
                Positioned(
                  right: math.max(horizontal, 18.0),
                  bottom: insets.bottom + 112,
                  child: Semantics(
                    key: const ValueKey('shelf-import-button'),
                    button: true,
                    label: '导入',
                    child: Material(
                      color: scheme.primary,
                      shape: const CircleBorder(),
                      elevation: 6,
                      shadowColor: scheme.primary.withValues(alpha: 0.38),
                      child: InkWell(
                        customBorder: const CircleBorder(),
                        onTap: _openImportSheet,
                        child: SizedBox(
                          width: 56,
                          height: 56,
                          child: Icon(
                            Icons.add_rounded,
                            size: 31,
                            color: scheme.onPrimary,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ],
    );
  }
}

/// Persistent import feedback (1.0.9): a capsule reading
/// 「正在导入 i/n《name》」 for the whole batch, however long one
/// book takes — the 1.2s toast could not do that. Like the toast
/// it is wrapped in [IgnorePointer], so it never blocks a tap;
/// the determinate bar advances per finished book.
class _ImportProgressCapsule extends StatelessWidget {
  const _ImportProgressCapsule({required this.progress});

  final ImportProgress progress;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final brightness = Theme.of(context).brightness;
    final isLight = brightness == Brightness.light;
    final semantic = MoliSemanticColors.of(context);
    final label = '正在导入 ${progress.index}/${progress.total}《${progress.name}》…';
    // Bottom, same spot as the completion SnackBar (96dp above
    // the safe area, 1.0.20): imports over the 300ms delay still
    // relayed top-capsule -> bottom-toast and read as one toast
    // jumping position (user device report). Same-position
    // relay: progress capsule and completion toast never appear
    // in different places.
    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      child: IgnorePointer(
        child: SafeArea(
          top: false,
          child: Align(
            alignment: Alignment.bottomCenter,
            child: Padding(
              padding: const EdgeInsets.only(bottom: 96),
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: math.min(
                    420.0,
                    MediaQuery.sizeOf(context).width - MoliSpace.xl * 2,
                  ),
                ),
                child: Semantics(
                  liveRegion: true,
                  label: label,
                  child: ExcludeSemantics(
                    child: DecoratedBox(
                      key: const ValueKey('import-progress'),
                      decoration: BoxDecoration(
                        color: isLight ? semantic.card : scheme.inverseSurface,
                        borderRadius: BorderRadius.circular(MoliRadius.large),
                        border: isLight
                            ? Border.all(
                                color: scheme.outlineVariant.withValues(
                                  alpha: 0.8,
                                ),
                              )
                            : null,
                        boxShadow: MoliShadow.floating(brightness),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: MoliSpace.lg,
                          vertical: MoliSpace.md,
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Text(
                              label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.center,
                              style: MoliType.sans(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w500,
                                height: 1.35,
                                color: isLight
                                    ? scheme.onSurface
                                    : scheme.onInverseSurface,
                              ),
                            ),
                            const SizedBox(height: MoliSpace.sm),
                            LinearProgressIndicator(
                              value: progress.fraction.clamp(0.0, 1.0),
                              minHeight: 3,
                              borderRadius: MoliRadius.pillBorder,
                              color: isLight
                                  ? scheme.primary
                                  : scheme.onInverseSurface,
                              backgroundColor:
                                  (isLight
                                          ? scheme.primary
                                          : scheme.onInverseSurface)
                                      .withValues(alpha: 0.2),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ShelfBackdrop extends StatelessWidget {
  const _ShelfBackdrop();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final semantic = MoliSemanticColors.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        // White-blue tokens (1.0.10): paper melting into the
        // container tint — same family as settings' surface, so
        // the root-page fade has no colour seam to ghost on.
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [semantic.paper, scheme.surfaceContainer],
        ),
      ),
      child: Stack(
        children: [
          Positioned(
            right: -130,
            top: -80,
            child: IgnorePointer(
              child: MoliMark(
                size: 430,
                foreground: scheme.onSurface.withValues(alpha: 0.028),
              ),
            ),
          ),
          Positioned(
            left: -190,
            bottom: -170,
            child: IgnorePointer(
              child: MoliMark(
                size: 520,
                foreground: scheme.onSurface.withValues(alpha: 0.018),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ContinueCard extends StatefulWidget {
  const _ContinueCard({
    required this.item,
    required this.chapterTitle,
    required this.coverBytes,
    required this.onTap,
    required this.onLongPress,
  });

  final BookShelfItem item;

  /// Chapter the reader resumes in (null until loaded).
  final String? chapterTitle;
  final Uint8List? coverBytes;

  /// Tap: resume reading. Long-press: book detail (1.0.10, same
  /// gesture language as every book on the shelf).
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  @override
  State<_ContinueCard> createState() => _ContinueCardState();
}

class _ContinueCardState extends State<_ContinueCard> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final coverWide = MediaQuery.sizeOf(context).width >= 700;
    final coverWidth = coverWide ? 96.0 : 66.0;
    final coverHeight = coverWidth * 1.5;
    final radius = BorderRadius.circular(coverWide ? MoliRadius.large : 26);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final semantic = MoliSemanticColors.of(context);
    // The continue card belongs to the active theme: white-on-blue by
    // day, and soft night ink with a night-accent action by night.
    final ink = isDark ? semantic.ink : MoliColors.card;
    final soft = isDark ? semantic.secondary : MoliColors.accentSoft;
    final actionFill = isDark ? semantic.accent : ink;
    final actionInk = isDark ? MoliColors.night : semantic.accent;

    return Semantics(
      button: true,
      label:
          '继续阅读《${item.book.title}》，${item.book.author}，'
          '${widget.chapterTitle == null ? '' : '${widget.chapterTitle}，'}'
          '已读 ${(item.fraction * 100).round()}%',
      hint: '点按继续阅读，长按查看书籍详情',
      onTap: widget.onTap,
      onLongPress: widget.onLongPress,
      child: ExcludeSemantics(
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) => setState(() => _hover = true),
          onExit: (_) => setState(() => _hover = false),
          child: AnimatedScale(
            scale: _hover ? 1.006 : 1.0,
            duration: MoliMotion.normal,
            curve: MoliMotion.curve,
            child: AnimatedContainer(
              duration: MoliMotion.normal,
              curve: MoliMotion.curve,
              decoration: BoxDecoration(
                borderRadius: radius,
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: isDark
                      ? const [MoliColors.nightAccentSoft, MoliColors.nightCard]
                      : const [MoliColors.accent, MoliColors.accentDeep],
                ),
                boxShadow: [
                  BoxShadow(
                    // Cold blue shadow, never black/grey.
                    color: (isDark ? semantic.accent : MoliColors.accent)
                        .withValues(
                          alpha: isDark
                              ? (_hover ? 0.16 : 0.10)
                              : (_hover ? 0.32 : 0.22),
                        ),
                    blurRadius: _hover ? 38 : 28,
                    offset: Offset(0, _hover ? 20 : 15),
                    spreadRadius: -10,
                  ),
                ],
              ),
              child: ClipRRect(
                borderRadius: radius,
                child: Material(
                  color: Colors.transparent,
                  child: InkWell(
                    onTap: widget.onTap,
                    onLongPress: widget.onLongPress,
                    splashColor: MoliColors.card.withValues(alpha: 0.08),
                    highlightColor: MoliColors.card.withValues(alpha: 0.04),
                    child: Stack(
                      children: [
                        Positioned(
                          right: -34,
                          top: -58,
                          child: IgnorePointer(
                            child: MoliMark(
                              size: coverWide ? 250 : 180,
                              foreground: MoliColors.card.withValues(
                                alpha: 0.07,
                              ),
                            ),
                          ),
                        ),
                        Padding(
                          padding: EdgeInsets.all(coverWide ? 26 : 16),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: [
                              SizedBox(
                                width: coverWidth,
                                height: coverHeight,
                                child: BookCover(
                                  title: item.book.title,
                                  author: item.book.author,
                                  seed: item.book.id,
                                  imageBytes: widget.coverBytes,
                                  borderRadius: BorderRadius.circular(
                                    coverWide ? 10 : 8,
                                  ),
                                  shadows: [
                                    BoxShadow(
                                      // Cold-blue shadow on the
                                      // accent card, never ink/black.
                                      color: MoliColors.accentDeep.withValues(
                                        alpha: 0.45,
                                      ),
                                      blurRadius: 20,
                                      offset: const Offset(0, 10),
                                      spreadRadius: -4,
                                    ),
                                  ],
                                ),
                              ),
                              SizedBox(width: coverWide ? 28 : 16),
                              Expanded(
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        Container(
                                          width: 5,
                                          height: 5,
                                          decoration: BoxDecoration(
                                            color: isDark
                                                ? semantic.accent
                                                : MoliColors.nightHighlight,
                                            shape: BoxShape.circle,
                                          ),
                                        ),
                                        const SizedBox(width: 8),
                                        Flexible(
                                          child: Text(
                                            '继续阅读  ·  CONTINUE',
                                            maxLines: 1,
                                            overflow: TextOverflow.clip,
                                            style: MoliType.overline.copyWith(
                                              fontSize: 9.5,
                                              color: soft,
                                              letterSpacing: 1.9,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                    SizedBox(height: coverWide ? 11 : 7),
                                    Text(
                                      item.book.title,
                                      maxLines: coverWide ? 2 : 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: MoliType.serif(
                                        fontSize: coverWide ? 29 : 20,
                                        fontWeight: FontWeight.w700,
                                        color: ink,
                                        height: 1.25,
                                        letterSpacing: 0.8,
                                      ),
                                    ),
                                    const SizedBox(height: 8),
                                    Text(
                                      widget.chapterTitle == null
                                          ? '${item.book.author}  ·  已读 ${(item.fraction * 100).round()}%'
                                          : '${widget.chapterTitle}  ·  已读 ${(item.fraction * 100).round()}%',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: MoliType.sans(
                                        fontSize: coverWide ? 12.5 : 12,
                                        color: soft,
                                        letterSpacing: 0.4,
                                      ),
                                    ),
                                    SizedBox(height: coverWide ? 16 : 12),
                                    _AnimatedProgressLine(
                                      value: item.fraction,
                                      width: coverWide ? 330 : null,
                                    ),
                                    const SizedBox(height: 12),
                                    // Explicit continue button (the
                                    // whole card is tappable too and
                                    // resumes the exact saved position).
                                    Align(
                                      alignment: Alignment.centerLeft,
                                      child: FilledButton.icon(
                                        onPressed: widget.onTap,
                                        style: FilledButton.styleFrom(
                                          backgroundColor: actionFill,
                                          foregroundColor: actionInk,
                                          minimumSize: const Size(0, 48),
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 16,
                                          ),
                                        ),
                                        icon: Icon(
                                          Icons.play_arrow_rounded,
                                          size: 18,
                                          color: actionInk,
                                        ),
                                        label: const Text('继续阅读'),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              if (!coverWide) ...[
                                const SizedBox(width: 8),
                                Container(
                                  width: 48,
                                  height: 48,
                                  decoration: BoxDecoration(
                                    color: actionFill,
                                    shape: BoxShape.circle,
                                  ),
                                  child: Icon(
                                    Icons.arrow_forward_rounded,
                                    color: actionInk,
                                    size: 18,
                                  ),
                                ),
                              ] else
                                Container(
                                  width: 48,
                                  height: 48,
                                  decoration: BoxDecoration(
                                    color: actionFill,
                                    shape: BoxShape.circle,
                                  ),
                                  child: Icon(
                                    Icons.arrow_forward_rounded,
                                    color: actionInk,
                                    size: 21,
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
            ),
          ),
        ),
      ),
    );
  }
}

class _AnimatedProgressLine extends StatelessWidget {
  const _AnimatedProgressLine({required this.value, this.width});

  final double value;
  final double? width;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final fill = isDark ? MoliColors.nightAccent : MoliColors.card;
    final track = fill.withValues(alpha: isDark ? 0.24 : 0.25);
    return SizedBox(
      width: width,
      child: LayoutBuilder(
        builder: (context, constraints) {
          return TweenAnimationBuilder<double>(
            tween: Tween(begin: 0, end: value),
            duration: MoliMotion.pageTransition,
            curve: MoliMotion.emphasized,
            builder: (context, v, _) {
              return Container(
                height: 2.5,
                decoration: BoxDecoration(
                  color: track,
                  borderRadius: BorderRadius.circular(2),
                ),
                alignment: Alignment.centerLeft,
                child: Container(
                  width: constraints.maxWidth * v,
                  decoration: BoxDecoration(
                    color: fill,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }
}

class _ShelfGrid extends StatelessWidget {
  const _ShelfGrid({
    required this.items,
    required this.coverFor,
    required this.isPinned,
    required this.layout,
    required this.showTitle,
    required this.showAuthor,
    required this.onOpen,
    required this.onDetail,
  });

  final List<BookShelfItem> items;
  final Uint8List? Function(BookShelfItem) coverFor;
  final bool Function(String bookId) isPinned;
  final ShelfLayout layout;
  final bool showTitle;
  final bool showAuthor;

  /// Tap a book: read it. Long-press: detail page (1.0.10).
  final ValueChanged<BookShelfItem> onOpen;
  final ValueChanged<BookShelfItem> onDetail;

  @override
  Widget build(BuildContext context) {
    return SliverPadding(
      padding: const EdgeInsets.only(top: 24),
      sliver: SliverLayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.crossAxisExtent;
          // 五档排列：二列网格 / 三列网格 / 四列网格（手机），
          // 宽屏逐档加列。
          final columns = switch (layout) {
            ShelfLayout.large =>
              width < 640
                  ? 2
                  : width < 1050
                  ? 3
                  : 4,
            ShelfLayout.compact =>
              width < 640
                  ? 4
                  : width < 1050
                  ? 5
                  : 7,
            _ =>
              width < 640
                  ? 3
                  : width < 1050
                  ? 4
                  : 6,
          };
          final spacing = layout == ShelfLayout.compact
              ? 12.0
              : width < 520
              ? 16.0
              : 24.0;
          final cellWidth = (width - spacing * (columns - 1)) / columns;
          // 封面下：进度条（上移贴封面）+ 可选书名/作者行，随字号缩放。
          final textAllowance =
              24 +
              MediaQuery.textScalerOf(context)
                  .scale((showTitle ? 24 : 0) + (showAuthor ? 20 : 0));
          final cellHeight = cellWidth * 1.5 + textAllowance;
          return SliverGrid(
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: columns,
              crossAxisSpacing: spacing,
              mainAxisSpacing: width < 520 ? 24 : 32,
              mainAxisExtent: cellHeight,
            ),
            delegate: SliverChildBuilderDelegate((context, index) {
              final item = items[index];
              return RepaintBoundary(
                child: _Entrance(
                  key: ValueKey('book-${item.book.id}'),
                  index: index,
                  bookId: item.book.id,
                  child: _BookCard(
                    item: item,
                    coverBytes: coverFor(item),
                    pinned: isPinned(item.book.id),
                    showTitle: showTitle,
                    showAuthor: showAuthor,
                    onOpen: () => onOpen(item),
                    onDetail: () => onDetail(item),
                  ),
                ),
              );
            }, childCount: items.length),
          );
        },
      ),
    );
  }
}

class _Entrance extends StatefulWidget {
  const _Entrance({
    super.key,
    required this.index,
    required this.bookId,
    required this.child,
  });

  final int index;
  final String bookId;
  final Widget child;

  /// Books whose entrance already played this session. Grid cells are
  /// recycled while scrolling; replaying the fade/slide (and its Opacity
  /// layer) for every cell that scrolls back into view made shelf
  /// scrolling feel sticky and flickery.
  static final Set<String> _played = {};

  @override
  State<_Entrance> createState() => _EntranceState();
}

class _EntranceState extends State<_Entrance> {
  late final bool _animate;

  @override
  void initState() {
    super.initState();
    _animate = _Entrance._played.add(widget.bookId);
    if (_Entrance._played.length > 512) {
      _Entrance._played.remove(_Entrance._played.first);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_animate) return widget.child;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      // Framework TweenAnimationBuilder; base is the M3 medium1
      // token, +18ms/index stagger (capped) has no framework token.
      duration: MoliMotion.pageTransition,
      curve: MoliMotion.emphasized,
      child: widget.child,
      builder: (context, value, child) {
        return Opacity(
          opacity: value.clamp(0.0, 1.0),
          child: Transform.translate(
            offset: Offset(0, (1 - value) * 10),
            child: child,
          ),
        );
      },
    );
  }
}

class _BookCard extends StatefulWidget {
  const _BookCard({
    required this.item,
    required this.coverBytes,
    required this.pinned,
    required this.showTitle,
    required this.showAuthor,
    required this.onOpen,
    required this.onDetail,
  });

  final BookShelfItem item;
  final Uint8List? coverBytes;
  final bool pinned;
  final bool showTitle;
  final bool showAuthor;

  /// Tap anywhere on the book: open the reader (1.0.10).
  final VoidCallback onOpen;

  /// Long-press anywhere on the book: detail page, whose top-right
  /// 功能收纳键 holds every book action (1.0.10). There is no
  /// separate info-area tap zone and no … button any more.
  final VoidCallback onDetail;

  @override
  State<_BookCard> createState() => _BookCardState();
}

class _BookCardState extends State<_BookCard> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final book = widget.item.book;
    final item = widget.item;
    final status = item.isFinished
        ? '已读完'
        : item.progress == null
        ? '未读'
        : '${(item.fraction * 100).round()}%';
    final radius = BorderRadius.circular(MoliRadius.small);

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: Semantics(
        button: true,
        label: '《${book.title}》，${book.author}，$status',
        hint: '点按打开阅读，长按查看书籍详情',
        onTap: widget.onOpen,
        onLongPress: widget.onDetail,
        child: ExcludeSemantics(
          child: Material(
            color: Colors.transparent,
            borderRadius: radius,
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: widget.onOpen,
              onLongPress: widget.onDetail,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Stack(
                    children: [
                      AspectRatio(
                        aspectRatio: 2 / 3,
                        child: AnimatedScale(
                          scale: _hover ? 1.025 : 1.0,
                          duration: MoliMotion.normal,
                          curve: MoliMotion.curve,
                          child: BookCover(
                            title: book.title,
                            author: book.author,
                            seed: book.id,
                            imageBytes: widget.coverBytes,
                            borderRadius: radius,
                          ),
                        ),
                      ),
                      if (widget.pinned)
                        Positioned(
                          top: MoliSpace.sm,
                          left: MoliSpace.sm,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: MoliSpace.sm,
                              vertical: MoliSpace.xs,
                            ),
                            decoration: BoxDecoration(
                              color: scheme.primary.withValues(alpha: 0.88),
                              borderRadius: MoliRadius.pillBorder,
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.push_pin_rounded,
                                  size: 12,
                                  color: scheme.onPrimary,
                                ),
                                const SizedBox(width: MoliSpace.xs),
                                Text(
                                  '置顶',
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                    color: scheme.onPrimary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: MoliSpace.sm),
                  // 进度条上移：贴封面下沿，书名上方。
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(
                      value: item.isUnread ? 0 : item.fraction,
                      minHeight: 4,
                      backgroundColor: scheme.outlineVariant.withValues(
                        alpha: 0.55,
                      ),
                      valueColor: AlwaysStoppedAnimation(scheme.primary),
                    ),
                  ),
                  if (widget.showTitle) ...[
                    const SizedBox(height: MoliSpace.sm),
                    Text(
                      book.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: MoliType.serif(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: scheme.onSurface,
                        height: 1.36,
                        letterSpacing: 0.3,
                      ),
                    ),
                  ],
                  if (widget.showAuthor) ...[
                    const SizedBox(height: MoliSpace.xs),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            book.author,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: MoliType.sans(
                              fontSize: 12,
                              color: scheme.onSurfaceVariant,
                              letterSpacing: 0.3,
                            ),
                          ),
                        ),
                        const SizedBox(width: MoliSpace.sm),
                        Text(
                          status,
                          style: MoliType.sans(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: item.isFinished
                                ? scheme.primary
                                : scheme.onSurfaceVariant,
                            letterSpacing: 0.3,
                          ),
                        ),
                      ],
                    ),
                  ] else if (widget.showTitle) ...[
                    const SizedBox(height: MoliSpace.xs),
                    Text(
                      status,
                      style: MoliType.sans(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: item.isFinished
                            ? scheme.primary
                            : scheme.onSurfaceVariant,
                        letterSpacing: 0.3,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// List presentation (1.0.9): one row per book, same gestures as
/// the grid card — tap reads, long-press opens the detail page
/// (1.0.10).
class _ShelfList extends StatelessWidget {
  const _ShelfList({
    required this.items,
    required this.coverFor,
    required this.isPinned,
    required this.compact,
    required this.showTitle,
    required this.showAuthor,
    required this.onOpen,
    required this.onDetail,
  });

  final List<BookShelfItem> items;
  final Uint8List? Function(BookShelfItem) coverFor;
  final bool Function(String bookId) isPinned;
  final bool compact;
  final bool showTitle;
  final bool showAuthor;
  final ValueChanged<BookShelfItem> onOpen;
  final ValueChanged<BookShelfItem> onDetail;

  @override
  Widget build(BuildContext context) {
    return SliverPadding(
      padding: const EdgeInsets.only(top: MoliSpace.xl),
      sliver: SliverList.separated(
        itemCount: items.length,
        separatorBuilder: (_, _) =>
            SizedBox(height: compact ? MoliSpace.sm : MoliSpace.md),
        itemBuilder: (context, index) {
          final item = items[index];
          return RepaintBoundary(
            child: _BookRow(
              key: ValueKey('book-row-${item.book.id}'),
              item: item,
              coverBytes: coverFor(item),
              pinned: isPinned(item.book.id),
              compact: compact,
              showTitle: showTitle,
              showAuthor: showAuthor,
              onOpen: () => onOpen(item),
              onDetail: () => onDetail(item),
            ),
          );
        },
      ),
    );
  }
}

class _BookRow extends StatelessWidget {
  const _BookRow({
    super.key,
    required this.item,
    required this.coverBytes,
    required this.pinned,
    required this.compact,
    required this.showTitle,
    required this.showAuthor,
    required this.onOpen,
    required this.onDetail,
  });

  final BookShelfItem item;
  final Uint8List? coverBytes;
  final bool pinned;
  final bool compact;
  final bool showTitle;
  final bool showAuthor;

  /// Tap: read. Long-press: detail (1.0.10).
  final VoidCallback onOpen;
  final VoidCallback onDetail;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final semantic = MoliSemanticColors.of(context);
    final book = item.book;
    final status = item.isFinished
        ? '已读完'
        : item.progress == null
        ? '未读'
        : '已读 ${(item.fraction * 100).round()}%';
    return Semantics(
      button: true,
      label: '《${book.title}》，${book.author}，$status',
      hint: '点按打开阅读，长按查看书籍详情',
      onTap: onOpen,
      onLongPress: onDetail,
      child: ExcludeSemantics(
        child: Material(
          color: semantic.card,
          borderRadius: MoliRadius.mediumBorder,
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onOpen,
            onLongPress: onDetail,
            child: Container(
              padding: EdgeInsets.all(compact ? MoliSpace.sm : MoliSpace.md),
              decoration: BoxDecoration(
                borderRadius: MoliRadius.mediumBorder,
                border: Border.all(color: semantic.hairline),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  SizedBox(
                    width: compact ? 42 : 56,
                    height: compact ? 63 : 84,
                    child: BookCover(
                      title: book.title,
                      author: book.author,
                      seed: book.id,
                      imageBytes: coverBytes,
                      borderRadius: BorderRadius.circular(MoliSpace.sm),
                    ),
                  ),
                  const SizedBox(width: MoliSpace.lg),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.center,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (showTitle)
                          Row(
                            children: [
                              if (pinned) ...[
                                Icon(
                                  Icons.push_pin_rounded,
                                  size: 14,
                                  color: scheme.primary,
                                ),
                                const SizedBox(width: MoliSpace.xs),
                              ],
                              Expanded(
                                child: Text(
                                  book.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: MoliType.serif(
                                    fontSize: compact ? 14.5 : 16,
                                    fontWeight: FontWeight.w600,
                                    color: scheme.onSurface,
                                    height: 1.35,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        const SizedBox(height: MoliSpace.sm),
                        // 进度条上移：书名下方、作者上方。
                        ClipRRect(
                          borderRadius: BorderRadius.circular(4),
                          child: LinearProgressIndicator(
                            value: item.isUnread ? 0 : item.fraction,
                            minHeight: 4,
                            backgroundColor: scheme.outlineVariant.withValues(
                              alpha: 0.55,
                            ),
                            valueColor: AlwaysStoppedAnimation(scheme.primary),
                          ),
                        ),
                        const SizedBox(height: MoliSpace.xs),
                        Text(
                          showAuthor ? '${book.author} · $status' : status,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: MoliType.sans(
                            fontSize: 12,
                            color: scheme.onSurfaceVariant,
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
      ),
    );
  }
}

class _NoResults extends StatelessWidget {
  const _NoResults({required this.query, required this.onClear});

  final String query;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 72),
      child: Center(
        child: Column(
          children: [
            Icon(
              Icons.auto_stories_outlined,
              size: 36,
              color: scheme.onSurfaceVariant.withValues(alpha: 0.55),
            ),
            const SizedBox(height: 16),
            Text(
              query.isEmpty ? '这个分类里还没有书' : '没有找到与“$query”有关的书',
              style: MoliType.serif(
                fontSize: 20,
                fontWeight: FontWeight.w600,
                color: scheme.onSurface,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              '换一个关键词，或者回到全部藏书看看。',
              style: MoliType.sans(
                fontSize: 13,
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 16),
            OutlinedButton(onPressed: onClear, child: const Text('清除筛选')),
          ],
        ),
      ),
    );
  }
}

class _EmptyShelf extends StatelessWidget {
  const _EmptyShelf({
    required this.importing,
    required this.onImport,
    required this.width,
  });

  final bool importing;
  final VoidCallback onImport;

  /// 内容区宽度由外层传入，与标题行同一基准。
  final double width;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final wide = width >= 860;
    final textBlock = _EmptyText(
      importing: importing,
      onImport: onImport,
      centered: !wide,
      compact: width < 520,
    );
    return Container(
      decoration: BoxDecoration(
        borderRadius: MoliRadius.largeBorder,
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            MoliSemanticColors.of(context).card,
            Theme.of(context).colorScheme.surfaceContainer,
          ],
        ),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.86),
        ),
        boxShadow: [
          BoxShadow(
            color: MoliColors.accent.withValues(alpha: isDark ? 0.18 : 0.08),
            blurRadius: 42,
            offset: const Offset(0, 20),
            spreadRadius: -18,
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: MoliRadius.largeBorder,
        child: Stack(
          children: [
            Positioned(
              right: wide ? -90 : -170,
              top: -110,
              child: IgnorePointer(
                child: MoliMark(
                  size: 360,
                  foreground: scheme.onSurface.withValues(alpha: 0.034),
                ),
              ),
            ),
            Padding(
              padding: EdgeInsets.fromLTRB(
                wide ? 56 : 26,
                wide ? 48 : 30,
                wide ? 46 : 26,
                wide ? 48 : 30,
              ),
              child: wide
                  ? Row(
                      children: [
                        Expanded(child: textBlock),
                        const SizedBox(width: 26),
                        const ExcludeSemantics(
                          child: _TypeShowcase(compact: false),
                        ),
                      ],
                    )
                  : Column(
                      children: [
                        const ExcludeSemantics(
                          child: _TypeShowcase(compact: true),
                        ),
                        const SizedBox(height: 24),
                        textBlock,
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class _EmptyText extends StatelessWidget {
  const _EmptyText({
    required this.importing,
    required this.onImport,
    required this.centered,
    required this.compact,
  });

  final bool importing;
  final VoidCallback onImport;
  final bool centered;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final align = centered
        ? CrossAxisAlignment.center
        : CrossAxisAlignment.start;
    final alignText = centered ? TextAlign.center : TextAlign.start;
    return Column(
      crossAxisAlignment: align,
      children: [
        Text(
          '宝藏还是空的，\n先放点喜欢的进来。',
          textAlign: alignText,
          style: MoliType.serif(
            fontSize: compact ? 31 : (centered ? 35 : 43),
            fontWeight: FontWeight.w700,
            color: scheme.onSurface,
            height: 1.32,
            letterSpacing: 0.6,
          ),
        ),
        const SizedBox(height: 16),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 470),
          child: Text(
            '小说、漫画、音频、视频，还有本地文件、在线链接、扩展和扩展+，都收在这里。',
            textAlign: alignText,
            style: MoliType.sans(
              fontSize: 13.5,
              color: scheme.onSurfaceVariant,
              height: 1.75,
              letterSpacing: 0.25,
            ),
          ),
        ),
        const SizedBox(height: 26),
        Wrap(
          alignment: centered ? WrapAlignment.center : WrapAlignment.start,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          runSpacing: 10,
          children: [
            FilledButton.icon(
              onPressed: importing ? null : onImport,
              icon: importing
                  ? SizedBox(
                      width: 16,
                      height: 16,
                      child: MoliSpinner(
                        strokeWidth: 1.8,
                        color: scheme.onPrimary,
                      ),
                    )
                  : const Icon(Icons.add_rounded, size: 19),
              label: Text(importing ? '正在导入…' : '导入本地文件'),
            ),
          ],
        ),
      ],
    );
  }
}

/// 空宝藏展示（batch230）：小说、漫画、音频、视频四类，
/// 只保留图案和名字，不再是书本外形的卡片。
class _TypeShowcase extends StatelessWidget {
  const _TypeShowcase({required this.compact});

  final bool compact;

  // 每项用能代表自身的图像：翻开的书页 / 漫画格 / 耳机声波 / 放映画面。
  static const _types = [
    (_TypeArt.novel, '小说', Color(0xFF33506B)),
    (_TypeArt.comic, '漫画', Color(0xFF2E5560)),
    (_TypeArt.audio, '音频', Color(0xFF3D4468)),
    (_TypeArt.video, '视频', Color(0xFF2F5D5A)),
  ];

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Center(
      child: Row(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var i = 0; i < _types.length; i++) ...[
            if (i > 0) SizedBox(width: compact ? 8 : 12),
            SizedBox(
              width: compact ? 44 : 64,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  CustomPaint(
                    size: Size(compact ? 40 : 58, compact ? 36 : 52),
                    painter: _TypeArtPainter(
                      _types[i].$1,
                      isDark
                          ? Color.lerp(_types[i].$3, Colors.white, 0.45)!
                          : _types[i].$3,
                    ),
                  ),
                  SizedBox(height: compact ? 8 : 12),
                  Text(
                    _types[i].$2,
                    textAlign: TextAlign.center,
                    style: MoliType.sans(
                      fontSize: compact ? 13 : 16,
                      fontWeight: FontWeight.w700,
                      color: scheme.onSurface,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

enum _TypeArt { novel, comic, audio, video }

/// 空宝藏四类图像（batch230）：直接绘制，不靠图标字体。
/// 小说=翻开的书页，漫画=分格+对话气泡，音频=耳机+声波，
/// 视频=放映画面+播放键。
class _TypeArtPainter extends CustomPainter {
  const _TypeArtPainter(this.art, this.color);

  final _TypeArt art;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final fill = Paint()..color = color.withValues(alpha: 0.92);
    final soft = Paint()..color = color.withValues(alpha: 0.45);
    final line = Paint()
      ..color = color.withValues(alpha: 0.92)
      ..style = PaintingStyle.stroke
      ..strokeWidth = w * 0.055
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final dark = Paint()..color = Colors.white;

    switch (art) {
      case _TypeArt.novel:
        // 翻开的书：左右两页 + 书脊 + 文字行。
        final left = Path()
          ..moveTo(w * 0.5, h * 0.22)
          ..quadraticBezierTo(w * 0.3, h * 0.08, w * 0.06, h * 0.16)
          ..lineTo(w * 0.06, h * 0.84)
          ..quadraticBezierTo(w * 0.3, h * 0.74, w * 0.5, h * 0.88)
          ..close();
        final right = Path()
          ..moveTo(w * 0.5, h * 0.22)
          ..quadraticBezierTo(w * 0.7, h * 0.08, w * 0.94, h * 0.16)
          ..lineTo(w * 0.94, h * 0.84)
          ..quadraticBezierTo(w * 0.7, h * 0.74, w * 0.5, h * 0.88)
          ..close();
        canvas.drawPath(left, fill);
        canvas.drawPath(right, soft);
        canvas.drawLine(
          Offset(w * 0.5, h * 0.22),
          Offset(w * 0.5, h * 0.88),
          dark..strokeWidth = w * 0.04,
        );
        final text = Paint()
          ..color = Colors.white.withValues(alpha: 0.85)
          ..strokeWidth = w * 0.045
          ..strokeCap = StrokeCap.round;
        for (var i = 0; i < 3; i++) {
          final y = h * (0.36 + i * 0.17);
          canvas.drawLine(Offset(w * 0.16, y), Offset(w * 0.4, y), text);
          canvas.drawLine(Offset(w * 0.6, y), Offset(w * 0.84, y), text);
        }
      case _TypeArt.comic:
        // 漫画分格：大小格错落 + 对话气泡。
        final frame = RRect.fromRectAndRadius(
          Rect.fromLTWH(w * 0.05, h * 0.06, w * 0.9, h * 0.88),
          Radius.circular(w * 0.08),
        );
        canvas.drawRRect(frame, fill);
        final cell = Paint()..color = Colors.white.withValues(alpha: 0.85);
        canvas.drawRect(
          Rect.fromLTWH(w * 0.13, h * 0.15, w * 0.42, h * 0.4),
          cell,
        );
        canvas.drawRect(
          Rect.fromLTWH(w * 0.61, h * 0.15, w * 0.26, h * 0.4),
          soft,
        );
        canvas.drawRect(
          Rect.fromLTWH(w * 0.13, h * 0.62, w * 0.74, h * 0.23),
          Paint()..color = Colors.white.withValues(alpha: 0.5),
        );
        // 气泡尾巴 + 气泡。
        final bubble = Path()
          ..addOval(
            Rect.fromCenter(
              center: Offset(w * 0.68, h * 0.34),
              width: w * 0.42,
              height: h * 0.34,
            ),
          );
        canvas.drawPath(bubble, Paint()..color = Colors.white);
        final tail = Path()
          ..moveTo(w * 0.58, h * 0.46)
          ..lineTo(w * 0.5, h * 0.62)
          ..lineTo(w * 0.72, h * 0.48)
          ..close();
        canvas.drawPath(tail, Paint()..color = Colors.white);
        for (var i = 0; i < 3; i++) {
          canvas.drawCircle(
            Offset(w * (0.58 + i * 0.1), h * 0.34),
            w * 0.028,
            Paint()..color = color,
          );
        }
      case _TypeArt.audio:
        // 耳机：头梁 + 两侧耳罩，中间声波。
        canvas.drawArc(
          Rect.fromLTWH(w * 0.14, h * 0.04, w * 0.72, h * 0.92),
          math.pi,
          math.pi,
          false,
          line..strokeWidth = w * 0.09,
        );
        for (final x in [w * 0.08, w * 0.8]) {
          canvas.drawRRect(
            RRect.fromRectAndRadius(
              Rect.fromLTWH(x, h * 0.42, w * 0.12, h * 0.4),
              Radius.circular(w * 0.06),
            ),
            fill,
          );
        }
        const bars = [0.18, 0.34, 0.52, 0.34, 0.18];
        for (var i = 0; i < bars.length; i++) {
          final bh = h * bars[i];
          final x = w * (0.34 + i * 0.08);
          canvas.drawLine(
            Offset(x, h * 0.62 - bh / 2),
            Offset(x, h * 0.62 + bh / 2),
            Paint()
              ..color = color.withValues(alpha: 0.92)
              ..strokeWidth = w * 0.05
              ..strokeCap = StrokeCap.round,
          );
        }
      case _TypeArt.video:
        // 放映画面：屏幕框 + 播放三角 + 底部进度。
        final screen = RRect.fromRectAndRadius(
          Rect.fromLTWH(w * 0.04, h * 0.1, w * 0.92, h * 0.68),
          Radius.circular(w * 0.09),
        );
        canvas.drawRRect(screen, fill);
        final play = Path()
          ..moveTo(w * 0.42, h * 0.28)
          ..lineTo(w * 0.42, h * 0.6)
          ..lineTo(w * 0.66, h * 0.44)
          ..close();
        canvas.drawPath(play, Paint()..color = Colors.white);
        canvas.drawLine(
          Offset(w * 0.12, h * 0.9),
          Offset(w * 0.88, h * 0.9),
          soft
            ..strokeWidth = w * 0.06
            ..strokeCap = StrokeCap.round,
        );
        canvas.drawLine(
          Offset(w * 0.12, h * 0.9),
          Offset(w * 0.52, h * 0.9),
          Paint()
            ..color = Colors.white.withValues(alpha: 0.92)
            ..strokeWidth = w * 0.06
            ..strokeCap = StrokeCap.round,
        );
        canvas.drawCircle(Offset(w * 0.52, h * 0.9), w * 0.055, fill);
    }
  }

  @override
  bool shouldRepaint(_TypeArtPainter oldDelegate) =>
      oldDelegate.art != art || oldDelegate.color != color;
}

class _LoadingView extends StatelessWidget {
  const _LoadingView();

  @override
  Widget build(BuildContext context) {
    // 冷启动已预热，正常不走这里；兜底时加载圈占位，
    // 不整页空白等数据。
    return const MoliSpinnerSlot(height: 640);
  }
}

class _ErrorView extends StatelessWidget {
  const _ErrorView({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 110, horizontal: 24),
      child: Column(
        children: [
          Icon(
            Icons.error_outline_rounded,
            size: 38,
            color: scheme.onSurfaceVariant,
          ),
          const SizedBox(height: 16),
          Semantics(
            liveRegion: true,
            child: Text(
              '宝藏没能打开',
              style: MoliType.serif(
                fontSize: 24,
                fontWeight: FontWeight.w700,
                color: scheme.onSurface,
              ),
            ),
          ),
          const SizedBox(height: 10),
          Text(
            message,
            textAlign: TextAlign.center,
            style: MoliType.sans(
              fontSize: 13,
              color: scheme.onSurfaceVariant,
              height: 1.6,
            ),
          ),
          const SizedBox(height: 20),
          FilledButton(onPressed: onRetry, child: const Text('再试一次')),
        ],
      ),
    );
  }
}
