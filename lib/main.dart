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
import 'features/library/search_history.dart';
import 'features/onboarding/welcome_flow.dart';
import 'import/import_service.dart';
import 'features/sources/manual_proxy.dart';
import 'features/sources/replace_rule.dart';
import 'features/sources/source_service.dart';
import 'features/sources/source_proxy.dart';
import 'features/sources/source_store.dart';
import 'widgets/moli_color_panel.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Follow the Android system/VPN HTTP proxy for book sources too.
  await SourceSystemProxy.ensureLoaded();
  // Cap decoded-bitmap cache so large EPUB artwork cannot grow it without
  // bound; covers/inline images also decode near their display size.
  PaintingBinding.instance.imageCache.maximumSizeBytes = 64 << 20;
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
  final controller = LibraryController(
    repository: repository,
    importService: ImportService(repository),
  );
  await MoliColorStore.instance.load(repository);
  await SearchHistoryStore.instance.load(repository);
  await BookSourceStore.instance.bind(repository);
  await ReplaceRuleStore.instance.bind(
    read: repository.getSetting,
    write: repository.setSetting,
  );
  await ManualProxyStore.instance.bind(
    read: repository.getSetting,
    write: repository.setSetting,
  );
  SourceService.instanceFor(repository);
  repository.onlineChapterLoader = SourceService.instanceFor(repository)
      .loadChapter;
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
  AppLifecycleListener(
    onResume: () =>
        SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge),
  );
  runApp(
    ChangeNotifierProvider<LibraryController>.value(
      value: controller,
      child: MoliApp(
        // 首次启动欢迎流程标记存现有 app_settings 表（与 reader_settings 同表）。
        onboardingCompleted: () async =>
            await repository.getSetting(onboardingCompletedKey) == '1',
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
