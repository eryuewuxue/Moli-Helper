import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import 'app.dart';
import 'core/app_theme.dart';
import 'data/database.dart';
import 'data/full_backup.dart';
import 'data/library_repository.dart';
import 'features/library/library_controller.dart';
import 'features/library/root_nav.dart';
import 'features/extensions/extension_store.dart';
import 'features/library/search_history.dart';
import 'features/onboarding/welcome_flow.dart';
import 'features/reader/player_settings.dart';
import 'import/import_service.dart';
import 'widgets/moli_color_panel.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Cap decoded-bitmap cache so large EPUB artwork cannot grow it without
  // bound; covers/inline images also decode near their display size.
  PaintingBinding.instance.imageCache.maximumSizeBytes = 50 << 20;
  // True edge-to-edge: content and the edge blur bands extend behind both the
  // status bar and the gesture navigation bar on every Android version.
  await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  // Initial overlay only; app.dart's AnnotatedRegion owns the
  // live value from the effective appearance (one基准 in
  // MoliTheme.systemOverlayStyle, 1.0.14 dedup).
  SystemChrome.setSystemUIOverlayStyle(
    MoliTheme.systemOverlayStyle(Brightness.light),
  );
  final database = AppDatabase.defaults();
  final repository = LibraryRepository(database);
  // Downgrade guard (1.0.5): if the database was written by a newer
  // app version, opening throws DatabaseDowngradeException before
  // any write. Probe once here so the user gets an update notice
  // instead of a crash on the first shelf/onboarding query; other
  // errors fall through to the shelf's own error view with retry.
  try {
    await repository.getSetting(onboardingCompletedKey);
  } on DatabaseDowngradeException catch (error) {
    runApp(DowngradeNoticeApp(message: error.message));
    return;
  } catch (_) {
    // Handled downstream (shelf load error + retry).
  }
  try {
    // Finish or roll back a full-backup restore that was killed midway.
    await FullBackupService(repository).recoverInterruptedRestore();
  } catch (error) {
    debugPrint('[full-backup] interrupted restore recovery deferred: $error');
  }
  final extensionStore = ExtensionStore(repository);
  LibraryRepository.extensionChapterFetcher = extensionStore.fetchChapterText;
  LibraryRepository.extensionChapterBlocksFetcher =
      extensionStore.fetchChapterBlocks;
  // 旧版入架的扩展书没保存封面：启动后后台补下载（失败记日志不阻断）。
  unawaited(extensionStore.backfillShelfCovers());
  final controller = LibraryController(
    repository: repository,
    importService: ImportService(repository),
  );
  // 冷启动预热：书架列表/封面/进度/偏好与颜色、搜索历史、
  // 欢迎标记并行备齐，首帧直接出书架，不出现加载页。
  // 超时兜底：数据库异常慢时也不把用户困在启动画面，
  // 书架页骨架占位接管（reload 代次守卫防旧结果覆盖）。
  var onboardingDone = false;
  try {
    await Future.wait([
      controller.preload(),
      MoliColorStore.instance.load(repository),
      SearchHistoryStore.instance.load(repository),
      loadPlayerSettings(repository),
      // 导航栏配置首帧前读好（batch188）：首帧后再读会让
      // 底栏宽度/页签跳一下（冷启动闪动）。
      repository.getSetting(RootNav.settingKey).then((v) {
        RootNav.setConfig(RootNavConfig.decode(v));
      }),
      repository.getSetting(onboardingCompletedKey).then((v) {
        onboardingDone = v == '1';
      }),
    ]).timeout(const Duration(seconds: 4));
  } catch (error) {
    debugPrint('[startup] shelf preload deferred: $error');
  }
  // 每日清理不在宝藏的预览缓存与进度（batch166）：冷启动
  // 后台跑、每天最多一次，不挡首帧；只清标记与元数据双
  // 确认 onShelf=false 的扩展预览记录，宝藏与本地书不动
  // （防误判口径见 ExtensionStore.cleanupPreviewCacheDaily）。
  // 放在预热之后：listShelf 已为旧数据回填标记，旧预览
  // 记录也能被识别；此时尚无书籍打开，不会删到正在看的。
  unawaited(
    extensionStore.cleanupPreviewCacheDaily().catchError((Object error) {
      debugPrint('[startup] preview cleanup deferred: $error');
      return 0;
    }),
  );
  // Cold-start predictive back (1.0.21): after cold start
  // only the reader previewed; detail/drawer got preview
  // only after entering+leaving the reader once. 1.0.18
  // same-mode re-apply, 1.0.19 mode change + decorFits, and
  // 1.0.20 early setFrameworkHandlesBack(true) all failed
  // on device — and early registration also took over the
  // root page's system back-to-home preview, which the
  // user does not accept. So Dart registers nothing here:
  // the framework already drives registration dynamically
  // by route depth (Navigator history notifications ->
  // SystemNavigator.setFrameworkHandlesBack: false at the
  // root = callback unregistered = system back-to-home
  // preview; true on any push = registered). The fix lives
  // in MainActivity: a one-shot register->window
  // transactions->unregister priming at first focus (root
  // ends unregistered) plus an invisible callback-info /
  // attrs / insets refresh on every handles-back=true,
  // replicating the reader's native transactions that
  // latch preview on. Evidence:
  // moli-reader-audit-ai/predictive-back-1021.md
  if (kDebugMode) {
    WidgetsBinding.instance.addObserver(_PredictiveBackDeliveryLog());
  }
  // batch211: re-applying edge-to-edge on every resume (incl.
  // a notification-shade peek, inactive -> resumed) makes the
  // window insets relayout and the page flash. Only a true
  // background trip (paused/hidden) can have had the system
  // restore its bars, so only then re-apply.
  var trulyBackgrounded = false;
  AppLifecycleListener(
    onPause: () => trulyBackgrounded = true,
    onHide: () => trulyBackgrounded = true,
    onResume: () {
      if (!trulyBackgrounded) return;
      trulyBackgrounded = false;
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    },
  );
  runApp(
    MultiProvider(
      providers: [
        ChangeNotifierProvider<LibraryController>.value(value: controller),
        Provider<ExtensionStore>.value(value: extensionStore),
      ],
      child: MoliApp(
        // 首次启动欢迎流程标记存现有 app_settings 表（与 reader_settings 同表）。
        onboardingCompleted: () async => onboardingDone,
        onOnboardingCompleted: () =>
            repository.setSetting(onboardingCompletedKey, '1'),
      ),
    ),
  );
}

/// Debug-only predictive-back delivery log (1.0.21). Route-level
/// logs (moli_page_route.dart) only fire after a route claims
/// the gesture, so they cannot distinguish "the system never
/// delivered start/progress" from "the framework refused to
/// claim". This observer sits before every route detector,
/// logs arrival, and never claims (returns false), so gesture
/// handling is unchanged: start-logged-but-no-preview means a
/// claim problem; no start log but a didPopRoute log means
/// the system delivered only the final commit. Pair with the
/// native MoliBack logcat timeline from MainActivity.
class _PredictiveBackDeliveryLog with WidgetsBindingObserver {
  @override
  bool handleStartBackGesture(PredictiveBackEvent backEvent) {
    debugPrint(
      '[predictive-back] ${DateTime.now().toIso8601String()} '
      'delivery handleStartBackGesture edge=${backEvent.swipeEdge} '
      'progress=${backEvent.progress.toStringAsFixed(3)} '
      'touch=${backEvent.touchOffset}',
    );
    return false;
  }

  @override
  Future<bool> didPopRoute() async {
    debugPrint(
      '[predictive-back] ${DateTime.now().toIso8601String()} '
      'delivery didPopRoute (commit without claimed preview, '
      'or button back)',
    );
    return false;
  }
}
