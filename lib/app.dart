import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:provider/provider.dart';

import 'core/app_theme.dart';
import 'features/library/library_controller.dart';
import 'features/library/library_screen.dart';

/// Root navigator key, shared by overlays that must present above
/// the current route (dialogs/snackbars from outside the tree).
final GlobalKey<NavigatorState> moliNavigatorKey = GlobalKey<NavigatorState>();

/// Platform-native scroll feel (1.0.3): Android/Windows get clamping
/// physics with the system stretch overscroll, iOS/macOS keep the
/// bouncing rubber-band. Hard-coding BouncingScrollPhysics on the
/// shelf made Android dragging feel damped and not finger-following
/// even though it was smooth. Platform comes from the theme, never
/// dart:io, so the generic layer stays portable.
class MoliScrollBehavior extends MaterialScrollBehavior {
  const MoliScrollBehavior();

  @override
  ScrollPhysics getScrollPhysics(BuildContext context) {
    switch (Theme.of(context).platform) {
      case TargetPlatform.iOS:
      case TargetPlatform.macOS:
        return const BouncingScrollPhysics(
          parent: AlwaysScrollableScrollPhysics(),
        );
      case TargetPlatform.android:
      case TargetPlatform.windows:
      case TargetPlatform.linux:
      case TargetPlatform.fuchsia:
        return const ClampingScrollPhysics(
          parent: AlwaysScrollableScrollPhysics(),
        );
    }
  }

  @override
  Set<PointerDeviceKind> get dragDevices => const {
    PointerDeviceKind.touch,
    PointerDeviceKind.mouse,
    PointerDeviceKind.stylus,
    PointerDeviceKind.invertedStylus,
    PointerDeviceKind.trackpad,
    PointerDeviceKind.unknown,
  };
}

/// The one MaterialApp configuration (1.0.14 dedup): the normal
/// app and the downgrade notice previously duplicated title,
/// themes, theme-switch timing, locale and delegates.
MaterialApp _moliMaterialApp({
  required ThemeMode themeMode,
  required Widget home,
  ScrollBehavior? scrollBehavior,
  TransitionBuilder? builder,
  Duration themeAnimationDuration = MoliMotion.themeSwitch,
}) {
  return MaterialApp(
    navigatorKey: moliNavigatorKey,
    title: '茉莉',
    debugShowCheckedModeBanner: false,
    theme: MoliTheme.light(),
    darkTheme: MoliTheme.dark(),
    themeMode: themeMode,
    scrollBehavior: scrollBehavior,
    // 250ms framework AnimatedTheme cross-fade (1.0.9): both
    // themes paint opaque surfaces, so 白天/黑夜 switching
    // never flashes. themeMode is the single switch for the
    // whole app — shelf, settings, detail and reader chrome
    // all read the same ThemeData (1.0.10 white-blue).
    themeAnimationDuration: themeAnimationDuration,
    themeAnimationCurve: MoliMotion.curve,
    locale: const Locale('zh', 'CN'),
    supportedLocales: const [Locale('zh', 'CN'), Locale('en', 'US')],
    localizationsDelegates: const [
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    builder: builder,
    home: home,
  );
}

class MoliApp extends StatefulWidget {
  const MoliApp({super.key});

  @override
  State<MoliApp> createState() => _MoliAppState();
}

class _MoliAppState extends State<MoliApp> with WidgetsBindingObserver {
  /// batch211/229: while truly backgrounded (paused/hidden)
  /// the theme cross-fade is off, so a system day/night flip
  /// that lands while away applies instantly instead of
  /// resuming mid-fade on return (偶尔闪一下）. batch229:
  /// re-enabling after only the first resumed frame still
  /// raced a late platform-brightness delivery — the flip
  /// could land after the fade came back and cross-fade on
  /// screen. The fade now stays off for a beat after resume
  /// (and after any brightness change in that window), then
  /// foreground toggles keep the 250ms fade. A transient
  /// inactive (shade peek) does not flip this.
  final _themeFadeEnabled = ValueNotifier<bool>(true);
  Timer? _themeFadeTimer;

  void _scheduleThemeFadeRestore() {
    _themeFadeTimer?.cancel();
    _themeFadeTimer = Timer(const Duration(milliseconds: 600), () {
      if (mounted) _themeFadeEnabled.value = true;
    });
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _loadAppearance();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _themeFadeTimer?.cancel();
    _themeFadeEnabled.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      _themeFadeTimer?.cancel();
      _themeFadeEnabled.value = false;
    } else if (state == AppLifecycleState.resumed) {
      // Keep the fade off past the resumed frames: a while-away
      // day/night flip can be delivered a few frames late and
      // must still land instantly, not cross-fade (batch229).
      _scheduleThemeFadeRestore();
    }
  }

  @override
  void didChangePlatformBrightness() {
    // A brightness flip arriving while the fade is held off
    // (backgrounded / just resumed) extends the hold so the
    // flip itself never animates.
    if (!_themeFadeEnabled.value) _scheduleThemeFadeRestore();
  }

  /// 外观三档（1.0.9）: restore the persisted choice from
  /// app_settings through the already-provided controller's
  /// repository — main needs no new wiring. Absent provider
  /// (embedded/test scenes) or a read failure keeps 跟随系统.
  Future<void> _loadAppearance() async {
    final LibraryController controller;
    try {
      controller = Provider.of<LibraryController>(context, listen: false);
    } on ProviderNotFoundException {
      return;
    }
    // Generation guard (1.0.11): if the user switches appearance
    // (settings / reader toggle) while this read is in flight,
    // the stale stored value must not overwrite their choice.
    final generation = MoliAppearance.generation;
    try {
      final stored = await controller.repository.getSetting(
        MoliAppearance.settingKey,
      );
      if (!mounted) return;
      MoliAppearance.applyLoaded(MoliAppearanceMode.fromId(stored), generation);
    } catch (_) {
      // A broken settings read must never block the shelf; the
      // settings page re-reads and can still change the choice.
    }
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<MoliAppearanceMode>(
      valueListenable: MoliAppearance.mode,
      builder: (context, appearance, _) {
        return ValueListenableBuilder<bool>(
          valueListenable: _themeFadeEnabled,
          builder: (context, fade, _) => _moliMaterialApp(
            themeAnimationDuration: fade
                ? MoliMotion.themeSwitch
                : Duration.zero,
            themeMode: appearance.themeMode,
            scrollBehavior: const MoliScrollBehavior(),
            builder: (context, child) {
              // Status-bar icons follow the effective theme even on
              // pages without an AppBar (the whole shell).
              final brightness = switch (appearance) {
                MoliAppearanceMode.light => Brightness.light,
                MoliAppearanceMode.dark => Brightness.dark,
                MoliAppearanceMode.system => MediaQuery.platformBrightnessOf(
                  context,
                ),
              };
              return AnnotatedRegion<SystemUiOverlayStyle>(
                value: MoliTheme.systemOverlayStyle(brightness),
                child: child ?? const SizedBox.shrink(),
              );
            },
            home: const LibraryScreen(),
          ),
        );
      },
    );
  }
}

/// Shown instead of the shelf when the on-device database was written
/// by a newer app version (DatabaseDowngradeException, 1.0.5): the
/// data is left untouched and the user is told to update, rather
/// than the app crashing on its first query.
class DowngradeNoticeApp extends StatelessWidget {
  const DowngradeNoticeApp({super.key, required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return _moliMaterialApp(
      themeMode: ThemeMode.system,
      home: Scaffold(
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(MoliSpace.xxl),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Semantics(
                      header: true,
                      child: Text(
                        '请升级茉莉',
                        style: MoliType.serif(
                          fontSize: 24,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    const SizedBox(height: MoliSpace.lg),
                    Semantics(
                      liveRegion: true,
                      child: Text(
                        message,
                        style: MoliType.sans(fontSize: 14.5, height: 1.7),
                      ),
                    ),
                    const SizedBox(height: MoliSpace.xl),
                    FilledButton(
                      onPressed: () => SystemNavigator.pop(),
                      child: const Text('退出应用'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
