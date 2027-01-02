import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';

import '../../core/app_theme.dart';
import '../../core/picker_filters.dart';
import '../../core/reader_settings.dart';
import '../../widgets/export_text.dart' show saveBytesFile;
import '../../widgets/moli_color_panel.dart';
import '../../widgets/moli_dialog.dart';
import '../../widgets/moli_sheet.dart';
import '../../widgets/moli_snackbar.dart';
import 'custom_background.dart';
import 'custom_font_import.dart';
import 'reader_layout_pack.dart';
import 'pagination.dart' show convertChineseText;
import 'reader_chrome_geometry.dart';

/// 界面面板 (1.0.10): the reader's appearance/typography panel,
/// structured after the reference screenshots but in 茉莉白/黛蓝
/// theme colours, 4dp spacing multiples and ≥48dp touch targets.
///
/// Information architecture (WorkBuddy 参谋 incorporated): the
/// high-frequency 字形层 （字重/字体/缩进/简繁 + 字号/字距/行距/段距）
/// is the first screen; 翻页动画 sits where the 亮度 section used
/// to be (1.0.15, user decision: panel brightness entry deleted,
/// page-turn choice takes its place — never folded under
/// 更多排版）; the low-frequency 外观层 （边距/信息） collapses under
/// 更多排版， with 文字颜色和背景 kept visible and a one-tap
/// 恢复默认 in the header. Brightness itself still lives on the
/// reader menu slider; only this panel's entry is gone.
///
/// Wiring (integration): embed in the reader's sheet
/// (_openInterfaceSheet in reader_screen.dart, the one entry).
/// The panel is controlled — it keeps
/// a local copy for instant feedback and reports every change:
/// ```dart
/// ReaderInterfacePanel(
///   settings: _settings,
///   onChanged: (next) => _applySettings(next),          // persist
///   onChangedDebounced: (next) => _applySettingsDebounced(next),
/// )
/// ```
/// Slider drags report through [onChangedDebounced] (falling back
/// to [onChanged]) and the final value through [onChanged] on
/// release, matching the reader's existing 140ms debounce contract.
/// Font/background import runs through the real pickers unless the
/// `onImport*` overrides are supplied (tests / alternate flows);
/// the panel itself adds the record to settings and selects it.
class ReaderInterfacePanel extends StatefulWidget {
  const ReaderInterfacePanel({
    super.key,
    required this.settings,
    required this.onChanged,
    this.onChangedDebounced,
    this.onImportFont,
    this.onImportBackground,
    this.onExportLayoutPack,
    this.onImportLayoutPack,
    this.scrollable = true,
    this.immersiveController,
  });

  final ReaderSettings settings;
  final ValueChanged<ReaderSettings> onChanged;
  final ValueChanged<ReaderSettings>? onChangedDebounced;
  final Future<CustomReaderFont?> Function()? onImportFont;
  final Future<CustomReaderBackground?> Function()? onImportBackground;

  /// Layout-pack export/import overrides (tests / alternate flows).
  /// Export returns a result message (null = cancelled); import
  /// returns the settings to apply (null = cancelled) and throws
  /// [ReaderLayoutPackException] for a bad package.
  final Future<String?> Function(ReaderSettings settings)? onExportLayoutPack;
  final Future<ReaderSettings?> Function(ReaderSettings current)?
  onImportLayoutPack;

  /// Wrap in a scroll view (default; turn off when the host sheet
  /// already scrolls).
  final bool scrollable;

  /// Immersive slider drag (batch235): shared with the host
  /// sheet and every sub-sheet so all layers fade together
  /// while a layout slider is dragged. When null the panel
  /// adopts the host sheet's controller from
  /// [MoliSheetImmersiveScope], or creates its own so sub-sheets
  /// still fade.
  final MoliSheetImmersiveController? immersiveController;

  @override
  State<ReaderInterfacePanel> createState() => _ReaderInterfacePanelState();
}

typedef _Update = void Function(ReaderSettings next, {bool debounced});

class _ReaderInterfacePanelState extends State<ReaderInterfacePanel> {
  late ReaderSettings _settings;

  /// Resolved once (batch235): explicit widget controller, else
  /// the host sheet's, else a private one. Retained here and
  /// released in dispose; sheet pages retain/release their own
  /// share, so the notifier outlives every listener.
  MoliSheetImmersiveController? _immersiveCache;

  MoliSheetImmersiveController get _immersive {
    var controller = _immersiveCache;
    if (controller == null) {
      controller =
          widget.immersiveController ??
          MoliSheetImmersiveScope.maybeOf(context) ??
          MoliSheetImmersiveController();
      controller.retain();
      _immersiveCache = controller;
    }
    return controller;
  }

  /// Fades a non-slider chunk out while any layout slider is
  /// being dragged (batch235), leaving only the dragged row
  /// over the body text.
  Widget _fade(Widget child) =>
      _ImmersiveFade(controller: _immersive, child: child);

  bool _moreAppearanceOpen = false;
  Set<String> _missingFontIds = const {};

  @override
  void initState() {
    super.initState();
    _settings = widget.settings;
    _refreshFontRegistration();
  }

  @override
  void dispose() {
    _immersiveCache?.release();
    super.dispose();
  }

  @override
  void didUpdateWidget(ReaderInterfacePanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.settings != oldWidget.settings && widget.settings != _settings) {
      _settings = widget.settings;
    }
  }

  Future<void> _refreshFontRegistration() async {
    if (_settings.customFonts.isEmpty) return;
    final missing = await registerAllCustomFonts(_settings);
    if (!mounted) return;
    setState(() => _missingFontIds = missing.toSet());
  }

  void _update(ReaderSettings next, {bool debounced = false}) {
    if (!mounted || next == _settings) return;
    setState(() => _settings = next);
    if (debounced && widget.onChangedDebounced != null) {
      widget.onChangedDebounced!(next);
    } else {
      widget.onChanged(next);
    }
  }

  /// Opens a sub-sheet （字体/缩进/边距/信息…) that stays in sync with
  /// the panel: [builder] receives the current settings and an
  /// update function that rebuilds both panel and sheet.
  Future<void> _openSheet(
    String title,
    Widget Function(
      BuildContext context,
      ReaderSettings settings,
      _Update update,
    )
    builder,
  ) {
    return showMoliSheet<void>(
      context: context,
      immersiveController: _immersive,
      builder: (sheetContext) => StatefulBuilder(
        builder: (context, setSheetState) {
          void update(ReaderSettings next, {bool debounced = false}) {
            _update(next, debounced: debounced);
            // Async completions (font/background import) may land
            // after this sub-sheet closed; setSheetState then throws.
            if (context.mounted) setSheetState(() {});
          }

          return _SheetScaffold(
            title: title,
            immersive: _immersive,
            child: builder(context, _settings, update),
          );
        },
      ),
    );
  }

  // --- Import actions -------------------------------------------------------

  Future<void> _importFont(_Update update) async {
    try {
      final font = await (widget.onImportFont ?? pickAndImportCustomFont)();
      if (font == null || !mounted) return;
      final fonts = [
        for (final existing in _settings.customFonts)
          if (existing.id != font.id) existing,
        font,
      ];
      update(_settings.copyWith(customFonts: fonts, fontId: font.fontId));
      setState(() => _missingFontIds = {..._missingFontIds}..remove(font.id));
      showMoliSnackBar(context, '已导入字体「${font.name}」');
    } on CustomFontImportException catch (e) {
      if (mounted) showMoliSnackBar(context, e.message, isError: true);
    } catch (_) {
      if (mounted) showMoliSnackBar(context, '字体导入失败，请重试。', isError: true);
    }
  }

  Future<void> _importBackground() async {
    try {
      final background =
          await (widget.onImportBackground ?? pickAndImportCustomBackground)();
      if (background == null || !mounted) return;
      final backgrounds = [
        for (final existing in _settings.customBackgrounds)
          if (existing.id != background.id) existing,
        background,
      ];
      final next = _settings.copyWith(
        customBackgrounds: backgrounds,
        customBackgroundId: background.id,
      );
      // batch210: decode before applying (capped), so the new
      // background appears whole instead of flashing in.
      await preloadReaderBackground(
        context,
        settings: next,
        dark: Theme.of(context).brightness == Brightness.dark,
      ).timeout(const Duration(milliseconds: 450), onTimeout: () {});
      if (!mounted) return;
      _update(next);
      showMoliSnackBar(context, '已导入背景「${background.name}」，长按可自定义');
    } on CustomBackgroundImportException catch (e) {
      if (mounted) showMoliSnackBar(context, e.message, isError: true);
    } catch (_) {
      if (mounted) showMoliSnackBar(context, '背景导入失败，请重试。', isError: true);
    }
  }

  Future<void> _exportLayoutPack() async {
    try {
      final message = widget.onExportLayoutPack != null
          ? await widget.onExportLayoutPack!(_settings)
          : await _defaultExportLayoutPack();
      if (message != null && mounted) showMoliSnackBar(context, message);
    } on ReaderLayoutPackException catch (e) {
      if (mounted) showMoliSnackBar(context, e.message, isError: true);
    } catch (_) {
      if (mounted) showMoliSnackBar(context, '导出失败，请重试。', isError: true);
    }
  }

  Future<String?> _defaultExportLayoutPack() async {
    final pack = await buildReaderLayoutPack(_settings);
    return saveBytesFile(
      fileName: pack.fileName,
      bytes: pack.bytes,
      mimeType: 'application/zip',
    );
  }

  Future<void> _importLayoutPack() async {
    FocusManager.instance.primaryFocus?.unfocus();
    try {
      final next = widget.onImportLayoutPack != null
          ? await widget.onImportLayoutPack!(_settings)
          : await _defaultImportLayoutPack();
      if (next == null || !mounted) return;
      _update(next);
      await _refreshFontRegistration();
      if (mounted) {
        showMoliSnackBar(context, '已导入排版背景「${readerLayoutPackName(next)}」');
      }
    } on ReaderLayoutPackException catch (e) {
      if (mounted) showMoliSnackBar(context, e.message, isError: true);
    } catch (_) {
      if (mounted) showMoliSnackBar(context, '导入失败，请重试。', isError: true);
    }
  }

  Future<ReaderSettings?> _defaultImportLayoutPack() async {
    final picked = await openFile(
      acceptedTypeGroups: [readerLayoutPackPickerGroup],
    );
    if (picked == null) return null;
    if (await picked.length() > maxReaderLayoutPackBytes) {
      throw const ReaderLayoutPackException('这个压缩包太大了，不是排版背景压缩包。');
    }
    return importReaderLayoutPack(_settings, await picked.readAsBytes());
  }

  Future<void> _confirmReset() async {
    final confirmed = await showMoliConfirmDialog(
      context,
      title: '恢复默认界面？',
      content:
          '字体、字号、边距、信息模板和背景选择将恢复默认；'
          '已导入的字体与背景图片会保留，亮度等阅读设置不受影响。',
      confirmLabel: '恢复默认',
    );
    if (confirmed && mounted) {
      _update(_settings.resetInterfaceDefaults());
      showMoliSnackBar(context, '界面已恢复默认');
    }
  }

  // --- Build ----------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final settings = _settings;
    final content = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _fade(
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Text(
                    '界面',
                    style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w600,
                      color: scheme.onSurface,
                    ),
                  ),
                  const Spacer(),
                  TextButton.icon(
                    onPressed: _confirmReset,
                    icon: const Icon(Icons.restart_alt, size: 18),
                    label: const Text('恢复默认'),
                    style: TextButton.styleFrom(
                      minimumSize: const Size(48, 48),
                      foregroundColor: scheme.primary,
                    ),
                  ),
                ],
              ),
              const _SectionLabel('字体与段落'),
              Row(
                children: [
                  Expanded(
                    child: _TopButton(
                      label: _weightButtonLabel(settings, scheme),
                      semanticLabel: '字重，当前${settings.fontWeightMode.label}',
                      onTap: () => _openSheet('字重', _weightSheet),
                    ),
                  ),
                  const SizedBox(width: MoliSpace.sm),
                  Expanded(
                    child: _TopButton(
                      text: '字体',
                      semanticLabel: '字体，当前${settings.fontDisplayName}',
                      onTap: () => _openSheet('字体', _fontSheet),
                    ),
                  ),
                  const SizedBox(width: MoliSpace.sm),
                  Expanded(
                    child: _TopButton(
                      text: '缩进',
                      semanticLabel:
                          '缩进，当前${_indentLabel(settings.firstLineIndent)}',
                      onTap: () => _openSheet('缩进', _indentSheet),
                    ),
                  ),
                  const SizedBox(width: MoliSpace.sm),
                  Expanded(
                    child: _TopButton(
                      text: '简/繁',
                      semanticLabel:
                          '简繁转换，当前${settings.chineseConversion.label}',
                      onTap: () => _openSheet('中文简繁体转换', _conversionSheet),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: MoliSpace.sm),
            ],
          ),
        ),
        _SliderRow(
          immersive: _immersive,
          label: '字号',
          value: settings.fontSize,
          min: ReaderSettings.minFontSize,
          max: ReaderSettings.maxFontSize,
          step: 1,
          format: (v) => v.round().toString(),
          onChanged: (v, debounced) =>
              _update(settings.copyWith(fontSize: v), debounced: debounced),
        ),
        _SliderRow(
          immersive: _immersive,
          label: '字距',
          // batch322: stored value is snapped to the 0.1 grid
          // at load/copyWith, so readout shows storage as-is.
          value: settings.letterSpacing,
          min: ReaderSettings.minLetterSpacing,
          max: ReaderSettings.maxLetterSpacing,
          step: 0.1,
          format: (v) => v.toStringAsFixed(1),
          onChanged: (v, debounced) => _update(
            settings.copyWith(letterSpacing: v),
            debounced: debounced,
          ),
        ),
        _SliderRow(
          immersive: _immersive,
          label: '行距',
          value: settings.lineHeight,
          min: ReaderSettings.minLineHeight,
          max: ReaderSettings.maxLineHeight,
          step: 0.1,
          // Actual multiplier (1.0.34), same absolute-value
          // semantics as 字号/字距/段距 — the old v-1 display
          // disagreed with the slider position and saved value.
          format: (v) => v.toStringAsFixed(1),
          onChanged: (v, debounced) =>
              _update(settings.copyWith(lineHeight: v), debounced: debounced),
        ),
        _SliderRow(
          immersive: _immersive,
          label: '段距',
          value: settings.paragraphSpacing,
          min: 0,
          max: ReaderSettings.maxParagraphSpacing,
          step: 0.1,
          format: (v) => v.toStringAsFixed(1),
          onChanged: (v, debounced) => _update(
            settings.copyWith(paragraphSpacing: v),
            debounced: debounced,
          ),
        ),
        _fade(
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Divider(height: MoliSpace.xl),
              Row(
                children: [
                  const _SectionLabel('页面与背景'),
                  const Spacer(),
                  TextButton.icon(
                    key: const ValueKey('layout-pack-import'),
                    onPressed: _importLayoutPack,
                    icon: const Icon(Icons.download_outlined, size: 18),
                    label: const Text('导入'),
                    style: TextButton.styleFrom(
                      minimumSize: const Size(48, 48),
                      foregroundColor: scheme.primary,
                    ),
                  ),
                  TextButton.icon(
                    key: const ValueKey('layout-pack-export'),
                    onPressed: _exportLayoutPack,
                    icon: const Icon(Icons.upload_outlined, size: 18),
                    label: const Text('导出'),
                    style: TextButton.styleFrom(
                      minimumSize: const Size(48, 48),
                      foregroundColor: scheme.primary,
                    ),
                  ),
                ],
              ),
              _backgroundSection(settings, scheme),
              // 翻页动画 (1.0.15): occupies the deleted 亮度 section's
              // place, never folded under 更多排版. Persisted by
              // PageTurnMode id and applied by the reader immediately
              // on selection.
              const _SectionLabel('翻页动画'),
              // One row of four equal chips: 滑动/覆盖/滚动/仿真
              // (1.0.26 swapped 仿真 into the row and 无动画 onto its
              // own row below; only the positions changed — selection
              // state and turn effects follow the mode). Expanded
              // shares the width and the chip label scale-downs, so
              // narrow screens / large system fonts never overflow.
              Row(
                children: [
                  for (final mode in const [
                    PageTurnMode.slide,
                    PageTurnMode.cover,
                    PageTurnMode.vertical,
                    PageTurnMode.simulation,
                  ]) ...[
                    if (mode != PageTurnMode.slide)
                      const SizedBox(width: MoliSpace.sm),
                    Expanded(
                      child: _ChoiceChip(
                        compact: true,
                        label: mode.label,
                        selected: settings.pageTurnMode == mode,
                        onTap: () =>
                            _update(settings.copyWith(pageTurnMode: mode)),
                      ),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: MoliSpace.sm),
              // 无动画 on its own row under the four animated styles
              // (1.0.26), same chip height.
              Row(
                children: [
                  Expanded(
                    child: _ChoiceChip(
                      compact: true,
                      label: PageTurnMode.none.label,
                      selected: settings.pageTurnMode == PageTurnMode.none,
                      onTap: () => _update(
                        settings.copyWith(pageTurnMode: PageTurnMode.none),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: MoliSpace.sm),
              // Low-frequency appearance controls, collapsed by default.
              Semantics(
                button: true,
                expanded: _moreAppearanceOpen,
                label: '更多排版',
                child: InkWell(
                  borderRadius: BorderRadius.circular(MoliRadius.small),
                  onTap: () => setState(
                    () => _moreAppearanceOpen = !_moreAppearanceOpen,
                  ),
                  child: SizedBox(
                    height: 48,
                    child: Row(
                      children: [
                        Text(
                          '更多排版',
                          style: TextStyle(
                            fontSize: 15,
                            color: scheme.onSurface,
                          ),
                        ),
                        const SizedBox(width: MoliSpace.xs),
                        Text(
                          '边距 · 信息',
                          style: TextStyle(
                            fontSize: 13,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                        const Spacer(),
                        AnimatedRotation(
                          turns: _moreAppearanceOpen ? 0.5 : 0,
                          duration: MoliMotion.fast,
                          curve: MoliMotion.curve,
                          child: Icon(
                            Icons.expand_more,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              AnimatedSize(
                duration: MoliMotion.normal,
                curve: MoliMotion.curve,
                alignment: Alignment.topCenter,
                child: _moreAppearanceOpen
                    ? Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: _TopButton(
                                  text: '边距',
                                  onTap: () => _openSheet('边距', _marginSheet),
                                ),
                              ),
                              const SizedBox(width: MoliSpace.sm),
                              Expanded(
                                child: _TopButton(
                                  text: '信息',
                                  onTap: () => _openSheet('信息', _infoSheet),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: MoliSpace.sm),
                        ],
                      )
                    : const SizedBox.shrink(),
              ),
            ],
          ),
        ),
      ],
    );
    final padded = Padding(
      padding: const EdgeInsets.fromLTRB(
        MoliSpace.lg,
        MoliSpace.xs,
        MoliSpace.lg,
        MoliSpace.lg,
      ),
      child: content,
    );
    return widget.scrollable ? SingleChildScrollView(child: padded) : padded;
  }

  Widget _weightButtonLabel(ReaderSettings settings, ColorScheme scheme) {
    final current = settings.fontWeightMode;
    TextSpan part(ReaderFontWeightMode mode, String text) => TextSpan(
      text: text,
      style: TextStyle(
        color: mode == current ? scheme.primary : scheme.onSurface,
        fontWeight: mode == current ? FontWeight.w700 : FontWeight.w400,
      ),
    );
    return Text.rich(
      TextSpan(
        style: const TextStyle(fontSize: 15),
        children: [
          part(ReaderFontWeightMode.medium, '中'),
          const TextSpan(text: '/'),
          part(ReaderFontWeightMode.bold, '粗'),
          const TextSpan(text: '/'),
          part(ReaderFontWeightMode.thin, '细'),
        ],
      ),
      maxLines: 1,
    );
  }

  static String _indentLabel(int indent) => switch (indent) {
    0 => '无缩进',
    1 => '一字符缩进',
    2 => '二字符缩进',
    3 => '三字符缩进',
    _ => '四字符缩进',
  };

  // --- Background row ---------------------------------------------------------

  Widget _backgroundSection(ReaderSettings settings, ColorScheme scheme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          '页面背景',
          style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
        ),
        const SizedBox(height: MoliSpace.sm),
        SizedBox(
          // Circle + label; grows with the system text scale so
          // large fonts do not overflow the fixed strip (1.0.22).
          height: (60 + MediaQuery.textScalerOf(context).scale(12) * 1.5).clamp(
            84.0,
            140.0,
          ),
          child: ListView(
            scrollDirection: Axis.horizontal,
            children: [
              for (final palette in readingPalettes)
                _BackgroundCircle(
                  name: palette.name,
                  color: palette.background,
                  textColor: palette.text,
                  selected:
                      settings.customBackgroundId == null &&
                      settings.customPaletteColorArgb == null &&
                      settings.paletteId == palette.id,
                  onTap: () => _update(
                    settings.copyWith(
                      paletteId: palette.id,
                      clearCustomBackgroundId: true,
                      clearCustomPaletteColor: true,
                    ),
                  ),
                  onLongPress: () => _editBuiltinPalette(palette),
                ),
              for (final background in settings.customBackgrounds)
                _BackgroundCircle(
                  name: background.name,
                  color: settings.palette.background,
                  textColor: settings.effectiveTextColor,
                  image: background,
                  selected: settings.customBackgroundId == background.id,
                  onTap: () {
                    final next = settings.copyWith(
                      customBackgroundId: background.id,
                    );
                    // batch210: start decoding now; the tone
                    // placeholder covers any remainder.
                    unawaited(
                      preloadReaderBackground(
                        context,
                        settings: next,
                        dark: Theme.of(context).brightness == Brightness.dark,
                      ),
                    );
                    _update(next);
                  },
                  onLongPress: () => _editBackground(background),
                ),
              _BackgroundCircle(
                name: '自定义',
                color: settings.customPaletteColorArgb == null
                    ? scheme.surfaceContainerLow
                    : Color(settings.customPaletteColorArgb!),
                textColor: scheme.primary,
                selected:
                    settings.customBackgroundId == null &&
                    settings.customPaletteColorArgb != null,
                onTap: () async {
                  final picked = await showMoliColorPicker(
                    context,
                    initialColor: settings.palette.background,
                    title: '自定义背景颜色',
                  );
                  if (picked != null && mounted) {
                    _update(
                      _settings.copyWith(
                        customPaletteColorArgb: picked.toARGB32(),
                        clearCustomBackgroundId: true,
                      ),
                    );
                  }
                },
                onLongPress: () {},
              ),
              _BackgroundCircle(
                name: '导入',
                color: scheme.surfaceContainerLow,
                textColor: scheme.primary,
                isAdd: true,
                selected: false,
                onTap: _importBackground,
                onLongPress: _importBackground,
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// Built-in papers can be switched here but never deleted.
  Future<void> _editBuiltinPalette(ReadingPalette palette) async {
    var selectedId = _settings.customBackgroundId == null
        ? _settings.paletteId
        : palette.id;
    await showMoliSheet<void>(
      context: context,
      builder: (sheetContext) => StatefulBuilder(
        builder: (context, setSheetState) {
          return _SheetScaffold(
            title: '页面背景',
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Wrap(
                  spacing: MoliSpace.sm,
                  runSpacing: MoliSpace.sm,
                  children: [
                    for (final p in readingPalettes)
                      _ChoiceChip(
                        label: p.name,
                        selected: p.id == selectedId,
                        onTap: () {
                          setSheetState(() => selectedId = p.id);
                          _update(
                            _settings.copyWith(
                              paletteId: p.id,
                              clearCustomBackgroundId: true,
                              clearCustomPaletteColor: true,
                            ),
                          );
                        },
                      ),
                  ],
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Future<void> _editBackground(CustomReaderBackground background) async {
    final nameController = TextEditingController(text: background.name);
    await showMoliSheet<void>(
      context: context,
      immersiveController: _immersive,
      builder: (sheetContext) => ControllerOwner(
        controllers: [nameController],
        child: StatefulBuilder(
          builder: (context, setSheetState) {
            final current = _settings.customBackgrounds.firstWhere(
              (b) => b.id == background.id,
              orElse: () => background,
            );
            void apply(CustomReaderBackground next) {
              _update(
                _settings.copyWith(
                  customBackgrounds: [
                    for (final b in _settings.customBackgrounds)
                      if (b.id == next.id) next else b,
                  ],
                ),
              );
              setSheetState(() {});
            }

            final scheme = Theme.of(context).colorScheme;
            return _SheetScaffold(
              title: '自定义背景',
              immersive: _immersive,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _fade(
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        TextField(
                          controller: nameController,
                          maxLength: 20,
                          decoration: const InputDecoration(
                            labelText: '名字',
                            border: OutlineInputBorder(),
                            counterText: '',
                          ),
                          onChanged: (value) {
                            if (value.trim().isNotEmpty) {
                              apply(current.copyWith(name: value.trim()));
                            }
                          },
                        ),
                        const SizedBox(height: MoliSpace.md),
                      ],
                    ),
                  ),
                  _SliderRow(
                    immersive: _immersive,
                    label: '透明度',
                    value: current.opacity,
                    min: 0.1,
                    max: 1,
                    step: 0.05,
                    format: (v) => '${(v * 100).round()}%',
                    onChanged: (v, _) => apply(current.copyWith(opacity: v)),
                  ),
                  _fade(
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const SizedBox(height: MoliSpace.sm),
                        Text(
                          '文字颜色',
                          style: TextStyle(
                            fontSize: 13,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: MoliSpace.sm),
                        Wrap(
                          spacing: MoliSpace.sm,
                          runSpacing: MoliSpace.sm,
                          children: [
                            _ChoiceChip(
                              label: '跟随背景',
                              selected: current.textColorArgb == null,
                              onTap: () =>
                                  apply(current.copyWith(clearTextColor: true)),
                            ),
                            _ChoiceChip(
                              label: '深字',
                              selected: current.textColorArgb == 0xFF26241F,
                              onTap: () => apply(
                                current.copyWith(textColorArgb: 0xFF26241F),
                              ),
                            ),
                            _ChoiceChip(
                              label: '浅字',
                              selected: current.textColorArgb == 0xFFF2EFE6,
                              onTap: () => apply(
                                current.copyWith(textColorArgb: 0xFFF2EFE6),
                              ),
                            ),
                            _ChoiceChip(
                              label: '自定义',
                              selected:
                                  current.textColorArgb != null &&
                                  current.textColorArgb != 0xFF26241F &&
                                  current.textColorArgb != 0xFFF2EFE6,
                              onTap: () async {
                                final picked = await showMoliColorPicker(
                                  context,
                                  initialColor: current.textColorArgb == null
                                      ? const Color(0xFF26241F)
                                      : Color(current.textColorArgb!),
                                  title: '自定义文字颜色',
                                );
                                if (picked != null) {
                                  apply(
                                    current.copyWith(
                                      textColorArgb: picked.toARGB32(),
                                    ),
                                  );
                                }
                              },
                            ),
                          ],
                        ),
                        if (current.averageLuminance != null &&
                            current.averageLuminance! < 0.35 &&
                            current.textColorArgb == null)
                          Padding(
                            padding: const EdgeInsets.only(top: MoliSpace.sm),
                            child: Text(
                              '这张图片偏暗，已自动使用浅色文字。',
                              style: TextStyle(
                                fontSize: 13,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                        const SizedBox(height: MoliSpace.lg),
                        OutlinedButton.icon(
                          onPressed: () async {
                            final navigator = Navigator.of(context);
                            final sheetContext = context;
                            _update(
                              _settings.copyWith(
                                customBackgrounds: [
                                  for (final b in _settings.customBackgrounds)
                                    if (b.id != current.id) b,
                                ],
                                clearCustomBackgroundId:
                                    _settings.customBackgroundId == current.id,
                              ),
                            );
                            await deleteCustomBackgroundFile(current);
                            // Only pop if this sheet is still up; popping a
                            // closed sheet would pop the reader beneath it.
                            if (sheetContext.mounted) navigator.pop();
                            if (mounted)
                              showMoliSnackBar(this.context, '已删除背景');
                          },
                          icon: const Icon(Icons.delete_outline),
                          label: const Text('删除这个背景'),
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size(48, 48),
                            foregroundColor: scheme.error,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  // --- Sub-sheets -------------------------------------------------------------

  Widget _weightSheet(
    BuildContext context,
    ReaderSettings settings,
    _Update update,
  ) {
    final adjustable = settings.fontWeightAdjustable;
    final scheme = Theme.of(context).colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final mode in [
          ReaderFontWeightMode.thin,
          ReaderFontWeightMode.medium,
          ReaderFontWeightMode.bold,
        ])
          _OptionTile(
            title: mode.label,
            sample: '茉莉结契，愿君莫离',
            sampleWeight: mode.weight,
            sampleFamily: settings.font.fontFamily,
            selected: settings.fontWeightMode == mode,
            enabled: adjustable || mode == ReaderFontWeightMode.medium,
            onTap: () => update(settings.copyWith(fontWeightMode: mode)),
          ),
        if (!adjustable)
          Padding(
            padding: const EdgeInsets.only(top: MoliSpace.sm),
            child: Text(
              '「${settings.fontDisplayName}」仅含单一字重，细/粗不可调；'
              '导入可变字体（variable font）后可调。',
              style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
            ),
          ),
      ],
    );
  }

  Widget _fontSheet(
    BuildContext context,
    ReaderSettings settings,
    _Update update,
  ) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final option in readerFontOptions)
          _OptionTile(
            title: option.name,
            sample: option.sample,
            sampleFamily: option.fontFamily,
            selected: settings.fontId == option.id,
            onTap: () => update(settings.copyWith(fontId: option.id)),
          ),
        for (final font in settings.customFonts)
          _OptionTile(
            title: font.name,
            sample: '书卷',
            sampleFamily: font.familyName,
            subtitle: _missingFontIds.contains(font.id)
                ? '文件缺失，请重新导入'
                : font.variableWeight
                ? '已导入 · 可变字重'
                : '已导入 · 单一字重',
            selected: settings.fontId == font.fontId,
            onTap: () => update(settings.copyWith(fontId: font.fontId)),
            onLongPress: () => _editFont(font, update),
          ),
        const SizedBox(height: MoliSpace.sm),
        OutlinedButton.icon(
          onPressed: () => _importFont(update),
          icon: const Icon(Icons.file_upload_outlined),
          label: const Text('导入手机字体（ttf / otf）'),
          style: OutlinedButton.styleFrom(
            minimumSize: const Size(48, 48),
            foregroundColor: scheme.primary,
          ),
        ),
      ],
    );
  }

  Future<void> _editFont(CustomReaderFont font, _Update update) async {
    final nameController = TextEditingController(text: font.name);
    await showMoliSheet<void>(
      context: context,
      builder: (sheetContext) {
        final scheme = Theme.of(sheetContext).colorScheme;
        return ControllerOwner(
          controllers: [nameController],
          child: _SheetScaffold(
            title: '导入字体',
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  controller: nameController,
                  maxLength: 30,
                  decoration: const InputDecoration(
                    labelText: '名字',
                    border: OutlineInputBorder(),
                    counterText: '',
                  ),
                  onChanged: (value) {
                    if (value.trim().isEmpty) return;
                    update(
                      _settings.copyWith(
                        customFonts: [
                          for (final f in _settings.customFonts)
                            if (f.id == font.id)
                              f.copyWith(name: value.trim())
                            else
                              f,
                        ],
                      ),
                    );
                  },
                ),
                const SizedBox(height: MoliSpace.lg),
                OutlinedButton.icon(
                  onPressed: () async {
                    final navigator = Navigator.of(sheetContext);
                    final wasSelected = _settings.fontId == font.fontId;
                    update(
                      _settings.copyWith(
                        customFonts: [
                          for (final f in _settings.customFonts)
                            if (f.id != font.id) f,
                        ],
                        fontId: wasSelected ? 'serif' : null,
                      ),
                    );
                    await deleteCustomFontFile(font);
                    if (sheetContext.mounted) navigator.pop();
                    if (mounted) showMoliSnackBar(context, '已删除字体');
                  },
                  icon: const Icon(Icons.delete_outline),
                  label: const Text('删除这个字体'),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(48, 48),
                    foregroundColor: scheme.error,
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _indentSheet(
    BuildContext context,
    ReaderSettings settings,
    _Update update,
  ) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var indent = 0; indent <= 4; indent++)
          _OptionTile(
            title: _indentLabel(indent),
            sample: '${'　' * indent}茉莉结契，愿君莫离。',
            selected: settings.firstLineIndent == indent,
            onTap: () => update(settings.copyWith(firstLineIndent: indent)),
          ),
      ],
    );
  }

  Widget _conversionSheet(
    BuildContext context,
    ReaderSettings settings,
    _Update update,
  ) {
    const sample = '这本书里写着国与家的故事，头发与梦想。';
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final mode in ChineseConversion.values)
          _OptionTile(
            title: mode.label,
            sample: convertChineseText(sample, mode),
            selected: settings.chineseConversion == mode,
            onTap: () => update(settings.copyWith(chineseConversion: mode)),
          ),
      ],
    );
  }

  Widget _marginSheet(
    BuildContext context,
    ReaderSettings settings,
    _Update update,
  ) {
    final width = MediaQuery.sizeOf(context).width;
    final scheme = Theme.of(context).colorScheme;
    // batch322: negative edge-margin sliders stop at the real
    // geometry limit for this device's safe area (same inset
    //口径 as readerStableInsets: max of padding/viewPadding),
    // instead of the -48 storage floor whose tail was a dead
    // zone — value changed, header/footer did not move.
    final padding = MediaQuery.paddingOf(context);
    final viewPadding = MediaQuery.viewPaddingOf(context);
    final topInset = padding.top > viewPadding.top
        ? padding.top
        : viewPadding.top;
    final bottomInset = padding.bottom > viewPadding.bottom
        ? padding.bottom
        : viewPadding.bottom;
    final minHeaderTop = ReaderChromeGeometry.minHeaderMarginTopFor(topInset);
    final minFooterBottom = ReaderChromeGeometry.minFooterMarginBottomFor(
      bottomInset,
    );
    Widget marginRow(
      String label,
      double value,
      ReaderSettings Function(double) apply, {
      String? hint,
      ReaderSettings Function()? reset,
      double min = 0,
      double max = ReaderSettings.maxMargin,
    }) {
      return _SliderRow(
        immersive: _immersive,
        label: label,
        value: value,
        min: min,
        max: max,
        step: 1,
        format: (v) => v.round().toString(),
        hint: hint,
        onLongPressReset: reset == null
            ? null
            : () {
                update(reset());
                showMoliSnackBar(context, '$label已恢复自动');
              },
        onChanged: (v, debounced) => update(apply(v), debounced: debounced),
      );
    }

    Widget sectionHeader(
      String title, {
      bool? divider,
      ValueChanged<bool>? onDivider,
    }) {
      return _fade(
        Padding(
          padding: const EdgeInsets.only(
            top: MoliSpace.md,
            bottom: MoliSpace.xs,
          ),
          child: Row(
            children: [
              Text(
                title,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: scheme.primary,
                ),
              ),
              const Spacer(),
              if (divider != null) ...[
                Text(
                  '显示分隔线',
                  style: TextStyle(
                    fontSize: 13,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                Switch(value: divider, onChanged: onDivider),
              ],
            ],
          ),
        ),
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        sectionHeader(
          '页眉',
          divider: settings.showHeaderDivider,
          onDivider: (v) => update(settings.copyWith(showHeaderDivider: v)),
        ),
        marginRow(
          '上边距',
          settings.headerMarginTop,
          (v) => settings.copyWith(headerMarginTop: v),
          min: minHeaderTop,
          reset: () => settings.copyWith(headerMarginTop: -8),
        ),
        marginRow(
          '下边距',
          settings.headerMarginBottom,
          (v) => settings.copyWith(headerMarginBottom: v),
          reset: () => settings.copyWith(headerMarginBottom: 6),
        ),
        marginRow(
          '左边距',
          settings.effectiveHeaderMarginLeft(width),
          (v) => settings.copyWith(headerMarginLeft: v),
          hint: settings.headerMarginLeft == null ? '跟随正文' : null,
          reset: () => settings.copyWith(clearHeaderMarginLeft: true),
        ),
        marginRow(
          '右边距',
          settings.effectiveHeaderMarginRight(width),
          (v) => settings.copyWith(headerMarginRight: v),
          hint: settings.headerMarginRight == null ? '跟随正文' : null,
          reset: () => settings.copyWith(clearHeaderMarginRight: true),
        ),
        sectionHeader('正文'),
        marginRow(
          '上边距',
          settings.effectiveMarginTop,
          (v) => settings.copyWith(marginTop: v),
          max: ReaderSettings.maxBodyVerticalMargin,
          hint: settings.marginTop == null ? '自动' : null,
          reset: () => settings.copyWith(clearMarginTop: true),
        ),
        marginRow(
          '下边距',
          settings.effectiveMarginBottom,
          (v) => settings.copyWith(marginBottom: v),
          max: ReaderSettings.maxBodyVerticalMargin,
          hint: settings.marginBottom == null ? '自动' : null,
          reset: () => settings.copyWith(clearMarginBottom: true),
        ),
        // First adjustment freezes same-side followers (1.0.33):
        // header/footer side margins stop moving with the body.
        marginRow(
          '左边距',
          settings.effectiveMarginLeft(width),
          (v) => settings.adjustBodyMarginLeft(v, width),
          hint: settings.marginLeft == null ? '自动' : null,
          reset: () => settings.copyWith(clearMarginLeft: true),
        ),
        marginRow(
          '右边距',
          settings.effectiveMarginRight(width),
          (v) => settings.adjustBodyMarginRight(v, width),
          hint: settings.marginRight == null ? '自动' : null,
          reset: () => settings.copyWith(clearMarginRight: true),
        ),
        sectionHeader(
          '页脚',
          divider: settings.showFooterDivider,
          onDivider: (v) => update(settings.copyWith(showFooterDivider: v)),
        ),
        marginRow(
          '上边距',
          settings.footerMarginTop,
          (v) => settings.copyWith(footerMarginTop: v),
          reset: () => settings.copyWith(footerMarginTop: 6),
        ),
        marginRow(
          '下边距',
          settings.footerMarginBottom,
          (v) => settings.copyWith(footerMarginBottom: v),
          min: minFooterBottom,
          reset: () => settings.copyWith(footerMarginBottom: -8),
        ),
        marginRow(
          '左边距',
          settings.effectiveFooterMarginLeft(width),
          (v) => settings.copyWith(footerMarginLeft: v),
          hint: settings.footerMarginLeft == null ? '跟随正文' : null,
          reset: () => settings.copyWith(clearFooterMarginLeft: true),
        ),
        marginRow(
          '右边距',
          settings.effectiveFooterMarginRight(width),
          (v) => settings.copyWith(footerMarginRight: v),
          hint: settings.footerMarginRight == null ? '跟随正文' : null,
          reset: () => settings.copyWith(clearFooterMarginRight: true),
        ),
        _fade(
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              // All twelve margins on this page (1.0.33).
              onPressed: () => update(settings.resetMarginsToAuto()),
              style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
              child: const Text('边距恢复自动'),
            ),
          ),
        ),
      ],
    );
  }

  Widget _infoSheet(
    BuildContext context,
    ReaderSettings settings,
    _Update update,
  ) {
    final scheme = Theme.of(context).colorScheme;
    Widget sectionHeader(String title) => _fade(
      Padding(
        padding: const EdgeInsets.only(top: MoliSpace.md, bottom: MoliSpace.sm),
        child: Text(
          title,
          style: TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w600,
            color: scheme.primary,
          ),
        ),
      ),
    );

    Widget templateRow(
      String label,
      String template,
      ReaderSettings Function(String) apply,
    ) {
      return _fade(
        InkWell(
          borderRadius: BorderRadius.circular(MoliRadius.small),
          onTap: () => _editTemplate(label, template, (value) {
            update(apply(value));
          }),
          child: SizedBox(
            height: 48,
            child: Row(
              children: [
                SizedBox(width: 56, child: Text(label)),
                Expanded(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: MoliSpace.md,
                      vertical: MoliSpace.sm,
                    ),
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerLow,
                      borderRadius: BorderRadius.circular(MoliRadius.pill),
                    ),
                    child: Text(
                      template.isEmpty ? '空' : template,
                      textAlign: TextAlign.right,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: template.isEmpty
                            ? scheme.onSurfaceVariant
                            : scheme.onSurface,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: MoliSpace.xs),
                Icon(Icons.chevron_right, color: scheme.onSurfaceVariant),
              ],
            ),
          ),
        ),
      );
    }

    Widget showRow(String label, bool value, ValueChanged<bool> onChanged) {
      return _fade(
        SizedBox(
          height: 48,
          child: Row(
            children: [
              SizedBox(width: 96, child: Text(label)),
              const Spacer(),
              Text(
                value ? '显示' : '隐藏',
                style: TextStyle(color: scheme.onSurfaceVariant),
              ),
              Switch(value: value, onChanged: onChanged),
            ],
          ),
        ),
      );
    }

    Widget colorRow(
      String label,
      int? argb,
      String nullLabel,
      void Function(int? argb) apply,
    ) {
      return _fade(
        InkWell(
          borderRadius: BorderRadius.circular(MoliRadius.small),
          onTap: () => _pickInfoColor(label, argb, nullLabel, apply),
          child: SizedBox(
            height: 48,
            child: Row(
              children: [
                SizedBox(width: 96, child: Text(label)),
                const Spacer(),
                if (argb != null) ...[
                  Container(
                    width: 20,
                    height: 20,
                    decoration: BoxDecoration(
                      color: Color(argb),
                      shape: BoxShape.circle,
                      border: Border.all(color: scheme.outlineVariant),
                    ),
                  ),
                  const SizedBox(width: MoliSpace.sm),
                ],
                Text(argb == null ? nullLabel : '自定义'),
                if (argb != null)
                  TextButton(
                    onPressed: () => apply(null),
                    child: Text(nullLabel),
                  ),
                const SizedBox(width: MoliSpace.xs),
                Icon(Icons.chevron_right, color: scheme.onSurfaceVariant),
              ],
            ),
          ),
        ),
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        sectionHeader('正文标题'),
        // One row of four equal chips (1.0.22), same as 翻页动画:
        // Expanded + label scale-down, no wrap/overflow at narrow
        // widths or large system fonts.
        _fade(
          Row(
            children: [
              for (final (index, (id, label)) in [
                ('left', '靠左'),
                ('center', '居中'),
                ('hidden', '隐藏'),
                ('right', '靠右'),
              ].indexed) ...[
                if (index > 0) const SizedBox(width: MoliSpace.sm),
                Expanded(
                  child: _ChoiceChip(
                    compact: true,
                    label: label,
                    selected: settings.titleAlign == id,
                    onTap: () => update(settings.copyWith(titleAlign: id)),
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: MoliSpace.sm),
        // batch284: title effective values are fractional
        // (fontSize×1.42, ×0.55, ×1.35+2) but step=1 and the
        // readout rounds — the stepper jumped 27→29 / 28→26.
        // Round the slider value so readout, thumb and steppers
        // agree; long-press still restores 跟随字号.
        _SliderRow(
          immersive: _immersive,
          label: '字号',
          value: settings.effectiveTitleFontSize.roundToDouble(),
          min: ReaderSettings.minTitleFontSize,
          max: ReaderSettings.maxTitleFontSize,
          step: 1,
          format: (v) => v.round().toString(),
          hint: settings.titleFontSize == null ? '跟随字号' : null,
          onLongPressReset: () {
            update(settings.copyWith(clearTitleFontSize: true));
            showMoliSnackBar(context, '标题字号已恢复自动');
          },
          onChanged: (v, debounced) =>
              update(settings.copyWith(titleFontSize: v), debounced: debounced),
        ),
        _SliderRow(
          immersive: _immersive,
          label: '上边距',
          value: settings.effectiveTitleMarginTop.roundToDouble(),
          min: 0,
          max: ReaderSettings.maxTitleMargin,
          step: 1,
          format: (v) => v.round().toString(),
          hint: settings.titleMarginTop == null ? '跟随字号' : null,
          onLongPressReset: () {
            update(settings.copyWith(clearTitleMarginTop: true));
            showMoliSnackBar(context, '标题上边距已恢复自动');
          },
          onChanged: (v, debounced) => update(
            settings.copyWith(titleMarginTop: v),
            debounced: debounced,
          ),
        ),
        _SliderRow(
          immersive: _immersive,
          label: '下边距',
          value: settings.effectiveTitleMarginBottom.roundToDouble(),
          min: 0,
          max: ReaderSettings.maxTitleMargin,
          step: 1,
          format: (v) => v.round().toString(),
          hint: settings.titleMarginBottom == null ? '跟随字号' : null,
          onLongPressReset: () {
            update(settings.copyWith(clearTitleMarginBottom: true));
            showMoliSnackBar(context, '标题下边距已恢复自动');
          },
          onChanged: (v, debounced) => update(
            settings.copyWith(titleMarginBottom: v),
            debounced: debounced,
          ),
        ),
        sectionHeader('页眉'),
        showRow(
          '显示/隐藏',
          settings.showHeader,
          (v) => update(settings.copyWith(showHeader: v)),
        ),
        templateRow(
          '左',
          settings.headerLeft,
          (v) => settings.copyWith(headerLeft: v),
        ),
        templateRow(
          '中',
          settings.headerCenter,
          (v) => settings.copyWith(headerCenter: v),
        ),
        templateRow(
          '右',
          settings.headerRight,
          (v) => settings.copyWith(headerRight: v),
        ),
        _SliderRow(
          immersive: _immersive,
          label: '字号',
          value: settings.headerFontSize,
          min: ReaderSettings.minInfoFontSize,
          max: ReaderSettings.maxInfoFontSize,
          step: 1,
          format: (v) => v.round().toString(),
          onChanged: (v, debounced) => update(
            settings.copyWith(headerFontSize: v),
            debounced: debounced,
          ),
        ),
        sectionHeader('页脚'),
        showRow(
          '显示/隐藏',
          settings.showFooter,
          (v) => update(settings.copyWith(showFooter: v)),
        ),
        templateRow(
          '左',
          settings.footerLeft,
          (v) => settings.copyWith(footerLeft: v),
        ),
        templateRow(
          '中',
          settings.footerCenter,
          (v) => settings.copyWith(footerCenter: v),
        ),
        templateRow(
          '右',
          settings.footerRight,
          (v) => settings.copyWith(footerRight: v),
        ),
        _SliderRow(
          immersive: _immersive,
          label: '字号',
          value: settings.footerFontSize,
          min: ReaderSettings.minInfoFontSize,
          max: ReaderSettings.maxInfoFontSize,
          step: 1,
          format: (v) => v.round().toString(),
          onChanged: (v, debounced) => update(
            settings.copyWith(footerFontSize: v),
            debounced: debounced,
          ),
        ),
        sectionHeader('页眉&页脚'),
        colorRow('文字颜色', settings.infoTextColorArgb, '跟随内容', (argb) {
          update(
            argb == null
                ? _settings.copyWith(clearInfoTextColor: true)
                : _settings.copyWith(infoTextColorArgb: argb),
          );
        }),
        colorRow('分隔线颜色', settings.infoDividerColorArgb, '默认', (argb) {
          update(
            argb == null
                ? _settings.copyWith(clearInfoDividerColor: true)
                : _settings.copyWith(infoDividerColorArgb: argb),
          );
        }),
      ],
    );
  }

  Future<void> _editTemplate(
    String label,
    String initial,
    ValueChanged<String> onDone,
  ) async {
    final controller = TextEditingController(text: initial);
    await showMoliSheet<void>(
      context: context,
      builder: (sheetContext) => ControllerOwner(
        controllers: [controller],
        child: StatefulBuilder(
          builder: (context, setSheetState) {
            final scheme = Theme.of(context).colorScheme;
            final preview = renderInfoTemplate(
              controller.text,
              InfoTemplateContext(
                chapterTitle: '第一章 茉莉初开',
                bookTitle: '茉莉',
                page: 3,
                totalPages: 28,
                progress: 0.42,
                time: DateTime.now(),
                batteryPercent: 80,
              ),
            );
            final align = switch (label) {
              '左' => TextAlign.left,
              '右' => TextAlign.right,
              _ => TextAlign.center,
            };
            return _SheetScaffold(
              title: '编辑$label侧内容',
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Live preview on a quiet card, aligned to the
                  // side being edited (batch203 redesign).
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: MoliSpace.lg,
                      vertical: MoliSpace.md,
                    ),
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerLow,
                      borderRadius: BorderRadius.circular(MoliRadius.medium),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          '预览',
                          style: TextStyle(
                            fontSize: 12,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: MoliSpace.xs),
                        Text(
                          preview.isEmpty ? '（空）' : preview,
                          textAlign: align,
                          style: TextStyle(
                            fontSize: 15,
                            color: preview.isEmpty
                                ? scheme.onSurfaceVariant
                                : scheme.onSurface,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: MoliSpace.md),
                  TextField(
                    controller: controller,
                    maxLength: 60,
                    decoration: InputDecoration(
                      labelText: '内容模板',
                      hintText: '可自由组合文字与下方标签',
                      counterText: '',
                      filled: true,
                      fillColor: scheme.surfaceContainerLow,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(MoliRadius.medium),
                        borderSide: BorderSide.none,
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(MoliRadius.medium),
                        borderSide: BorderSide(color: scheme.primary),
                      ),
                    ),
                    onChanged: (_) => setSheetState(() {}),
                  ),
                  const SizedBox(height: MoliSpace.md),
                  Text(
                    '点选添加',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: scheme.primary,
                    ),
                  ),
                  const SizedBox(height: MoliSpace.sm),
                  Wrap(
                    spacing: MoliSpace.sm,
                    runSpacing: MoliSpace.sm,
                    children: [
                      for (final token in infoTemplateTokens)
                        _TokenPill(
                          token: token,
                          active: controller.text.contains(token),
                          onTap: () {
                            controller.text = '${controller.text}$token';
                            controller.selection = TextSelection.collapsed(
                              offset: controller.text.length,
                            );
                            setSheetState(() {});
                          },
                        ),
                    ],
                  ),
                  const SizedBox(height: MoliSpace.lg),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton(
                          onPressed: () {
                            controller.clear();
                            setSheetState(() {});
                          },
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size(48, 52),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(
                                MoliRadius.pill,
                              ),
                            ),
                          ),
                          child: const Text('清空'),
                        ),
                      ),
                      const SizedBox(width: MoliSpace.md),
                      Expanded(
                        child: FilledButton(
                          onPressed: () {
                            onDone(controller.text.trim());
                            Navigator.pop(context);
                          },
                          style: FilledButton.styleFrom(
                            minimumSize: const Size(48, 52),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(
                                MoliRadius.pill,
                              ),
                            ),
                          ),
                          child: const Text('完成'),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  Future<void> _pickInfoColor(
    String label,
    int? current,
    String nullLabel,
    void Function(int? argb) apply,
  ) async {
    // batch314: direct to custom picker, no preset swatches.
    // 跟随内容/默认 retained as the row's clear button (apply null).
    final picked = await showMoliColorPicker(
      context,
      initialColor: current == null ? const Color(0xFF26241F) : Color(current),
      title: label,
    );
    if (picked != null) apply(picked.toARGB32());
  }
}

/// Placeholder capsule in the template editor (batch203): quiet
/// pill, primary-tinted when the token is already in the template.
class _TokenPill extends StatelessWidget {
  const _TokenPill({
    required this.token,
    required this.active,
    required this.onTap,
  });

  final String token;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: active
          ? scheme.primary.withValues(alpha: 0.14)
          : scheme.surfaceContainerLow,
      borderRadius: BorderRadius.circular(MoliRadius.pill),
      child: InkWell(
        borderRadius: BorderRadius.circular(MoliRadius.pill),
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minHeight: 40),
          padding: const EdgeInsets.symmetric(
            horizontal: MoliSpace.md,
            vertical: MoliSpace.sm,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (active) ...[
                Icon(Icons.check, size: 16, color: scheme.primary),
                const SizedBox(width: MoliSpace.xs),
              ],
              Text(
                token,
                style: TextStyle(
                  fontSize: 14,
                  color: active ? scheme.primary : scheme.onSurface,
                  fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SheetScaffold extends StatelessWidget {
  const _SheetScaffold({
    required this.title,
    required this.child,
    this.immersive,
  });

  final String title;
  final Widget child;

  /// When set, the title fades with the rest of the drawer
  /// while a layout slider is dragged (batch235).
  final MoliSheetImmersiveController? immersive;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    // No height constraint here: showMoliSheet already applies
    // the unified 35%-92% drawer band to every sheet (the old
    // duplicate wrapper was deleted in the 1.0.15 blocker fix).
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(
        MoliSpace.lg,
        MoliSpace.xs,
        MoliSpace.lg,
        MoliSpace.lg,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (immersive == null)
            Text(
              title,
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w600,
                color: scheme.onSurface,
              ),
            )
          else
            _ImmersiveFade(
              controller: immersive!,
              child: Text(
                title,
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurface,
                ),
              ),
            ),
          const SizedBox(height: MoliSpace.sm),
          child,
        ],
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: MoliSpace.sm, bottom: MoliSpace.sm),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w600,
          color: scheme.primary,
        ),
      ),
    );
  }
}

class _TopButton extends StatelessWidget {
  const _TopButton({
    this.text,
    this.label,
    this.semanticLabel,
    required this.onTap,
  });

  final String? text;
  final Widget? label;
  final String? semanticLabel;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      button: true,
      label: semanticLabel ?? text,
      child: Material(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(MoliRadius.small),
        child: InkWell(
          borderRadius: BorderRadius.circular(MoliRadius.small),
          onTap: onTap,
          child: Container(
            height: 48,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(MoliRadius.small),
              border: Border.all(color: scheme.outlineVariant),
            ),
            child:
                label ??
                Text(
                  text ?? '',
                  style: TextStyle(fontSize: 15, color: scheme.onSurface),
                  maxLines: 1,
                ),
          ),
        ),
      ),
    );
  }
}

/// Fades its child out while any layout slider is being
/// dragged (batch235): only the dragged row stays visible over
/// the body text. Opacity/ignore/semantics only — the child is
/// never unmounted or reparented, so an in-flight gesture on a
/// neighbouring slider is never interrupted.
class _ImmersiveFade extends StatelessWidget {
  const _ImmersiveFade({required this.controller, required this.child});

  final MoliSheetImmersiveController controller;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<Object?>(
      valueListenable: controller.activeToken,
      builder: (context, active, child) {
        final hidden = active != null;
        return IgnorePointer(
          ignoring: hidden,
          child: ExcludeSemantics(
            excluding: hidden,
            child: AnimatedOpacity(
              opacity: hidden ? 0 : 1,
              duration: Durations.short4,
              curve: Easing.emphasizedDecelerate,
              child: child,
            ),
          ),
        );
      },
      child: child,
    );
  }
}

/// Label − slider + value row. Drags report debounced, release and
/// steppers report final (see panel wiring contract).
///
/// Immersive drag (batch235): onChangeStart claims the shared
/// controller with this row's identity token, so the drawer
/// card/scrim and every other row fade out while this row —
/// label, steppers, slider and live value — stays over the
/// body text. Release, pointer cancel and dispose all end the
/// claim; only opacity changes, the row is never remounted, so
/// the drag gesture and its real-time value updates continue
/// uninterrupted.
class _SliderRow extends StatefulWidget {
  const _SliderRow({
    required this.immersive,
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.step,
    required this.format,
    required this.onChanged,
    this.hint,
    this.onLongPressReset,
  });

  final MoliSheetImmersiveController immersive;
  final String label;
  final double value;
  final double min;
  final double max;
  final double step;
  final String Function(double) format;

  /// (value, debounced)
  final void Function(double value, bool debounced) onChanged;

  /// State marker under the label (1.0.33): 自动 / 跟随正文 /
  /// 跟随字号 when the value is not explicitly set, so a
  /// following value no longer masquerades as an explicit one.
  final String? hint;

  /// Long-press the row to reset this one field to
  /// automatic/following (1.0.33).
  final VoidCallback? onLongPressReset;

  @override
  State<_SliderRow> createState() => _SliderRowState();
}

class _SliderRowState extends State<_SliderRow> {
  /// Identity token for the immersive claim; stable for the
  /// row's lifetime, unique even between same-labelled rows.
  final Object _token = Object();

  /// First pointer down on the row, so its up/cancel can end
  /// the immersive claim even if the slider's own onChangeEnd
  /// never fires (gesture cancel, sheet popped mid-drag).
  int? _pointer;

  double _snap(double v) {
    final snapped = (v / widget.step).round() * widget.step;
    // Avoid 0.30000000004-style drift in persisted JSON.
    return double.parse(snapped.toStringAsFixed(2))
        .clamp(widget.min, widget.max);
  }

  @override
  void dispose() {
    widget.immersive.end(_token);
    super.dispose();
  }

  void _endImmersive() => widget.immersive.end(_token);

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final clamped = widget.value.clamp(widget.min, widget.max);
    // Paper-tone halo (batch235): while dragging, this row floats
    // directly over body glyphs; the halo keeps label/value/icons
    // legible there and is invisible against the card at rest.
    final halo = <Shadow>[
      Shadow(color: scheme.surfaceContainerLowest, blurRadius: 6),
      Shadow(color: scheme.surfaceContainerLowest, blurRadius: 6),
    ];
    // Label/hint column grows with the text scaler and the row
    // grows past 52dp instead of overflowing (1.0.33 hint under
    // the label overflowed the fixed 52dp row by 16-64px at
    // scaler 1.6 on a narrow screen).
    // Width follows the label itself (batch203): a fixed 56dp
    // truncated four-character labels （字体大小 -> 字体…) at 15sp.
    final labelWidth = MediaQuery.textScalerOf(context)
        .scale((widget.label.runes.length * 15 + 6).clamp(56, 128).toDouble())
        .clamp(56.0, 160.0);
    final row = Listener(
      onPointerDown: (event) => _pointer ??= event.pointer,
      onPointerUp: (event) {
        if (event.pointer == _pointer) {
          _pointer = null;
          _endImmersive();
        }
      },
      onPointerCancel: (event) {
        if (event.pointer == _pointer) {
          _pointer = null;
          _endImmersive();
        }
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onLongPress: widget.onLongPressReset,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 52),
          child: Row(
            children: [
              SizedBox(
                width: labelWidth,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      widget.label,
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 15,
                        color: scheme.onSurface,
                        shadows: halo,
                      ),
                    ),
                    if (widget.hint != null)
                      Text(
                        widget.hint!,
                        maxLines: 1,
                        softWrap: false,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 10.5,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
              ),
              IconButton(
                tooltip: '${widget.label}减小',
                // M3 default IconButton is 40dp; steppers must meet the
                // 48dp touch-target floor.
                style: IconButton.styleFrom(
                  minimumSize: const Size(48, 48),
                  fixedSize: const Size(48, 48),
                  padding: EdgeInsets.zero,
                ),
                icon: Icon(Icons.remove, shadows: halo),
                onPressed: clamped <= widget.min
                    ? null
                    : () =>
                          widget.onChanged(_snap(clamped - widget.step), false),
              ),
              Expanded(
                // 1.1.0: no `divisions`. A Material Slider draws a tick
                // dot for every division; the line-height track showed a
                // dense row of dots that no other track had. Stepping is
                // still exact — `_snap` rounds onChanged/onChangeEnd to
                // `step`, and the −/+ buttons use the same grid.
                child: Slider(
                  value: clamped,
                  min: widget.min,
                  max: widget.max,
                  onChangeStart: (_) => widget.immersive.begin(_token),
                  onChanged: (v) => widget.onChanged(_snap(v), true),
                  onChangeEnd: (v) {
                    widget.onChanged(_snap(v), false);
                    _endImmersive();
                  },
                ),
              ),
              IconButton(
                tooltip: '${widget.label}增大',
                style: IconButton.styleFrom(
                  minimumSize: const Size(48, 48),
                  fixedSize: const Size(48, 48),
                  padding: EdgeInsets.zero,
                ),
                icon: Icon(Icons.add, shadows: halo),
                onPressed: clamped >= widget.max
                    ? null
                    : () =>
                          widget.onChanged(_snap(clamped + widget.step), false),
              ),
              SizedBox(
                width: 44,
                child: Text(
                  widget.format(clamped),
                  textAlign: TextAlign.right,
                  maxLines: 1,
                  softWrap: false,
                  style: TextStyle(
                    fontSize: 15,
                    color: scheme.onSurface,
                    shadows: halo,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    // Fade out only when another row is being dragged; the
    // dragged row itself never fades, ignores or remounts.
    return ValueListenableBuilder<Object?>(
      valueListenable: widget.immersive.activeToken,
      builder: (context, active, child) {
        final dimmed = active != null && active != _token;
        return IgnorePointer(
          ignoring: dimmed,
          child: ExcludeSemantics(
            excluding: dimmed,
            child: AnimatedOpacity(
              opacity: dimmed ? 0 : 1,
              duration: Durations.short4,
              curve: Easing.emphasizedDecelerate,
              child: child,
            ),
          ),
        );
      },
      child: row,
    );
  }
}

class _OptionTile extends StatelessWidget {
  const _OptionTile({
    required this.title,
    this.sample,
    this.subtitle,
    this.sampleWeight,
    this.sampleFamily,
    required this.selected,
    this.enabled = true,
    required this.onTap,
    this.onLongPress,
  });

  final String title;
  final String? sample;
  final String? subtitle;
  final FontWeight? sampleWeight;
  final String? sampleFamily;
  final bool selected;
  final bool enabled;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final titleColor = enabled
        ? scheme.onSurface
        : scheme.onSurface.withValues(alpha: 0.38);
    return Semantics(
      button: true,
      selected: selected,
      enabled: enabled,
      label: title,
      child: InkWell(
        borderRadius: BorderRadius.circular(MoliRadius.small),
        onTap: enabled ? onTap : null,
        onLongPress: enabled ? onLongPress : null,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 52),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: MoliSpace.sm,
              vertical: MoliSpace.sm,
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        title,
                        style: TextStyle(fontSize: 16, color: titleColor),
                      ),
                      if (subtitle != null)
                        Text(
                          subtitle!,
                          style: TextStyle(
                            fontSize: 12,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                    ],
                  ),
                ),
                if (sample != null)
                  Flexible(
                    child: Text(
                      sample!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.right,
                      style: TextStyle(
                        fontSize: 15,
                        color: titleColor,
                        fontWeight: sampleWeight,
                        fontFamily: sampleFamily,
                      ),
                    ),
                  ),
                const SizedBox(width: MoliSpace.sm),
                Icon(
                  selected ? Icons.check_circle : Icons.radio_button_unchecked,
                  color: selected
                      ? scheme.primary
                      : scheme.onSurfaceVariant.withValues(alpha: 0.6),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ChoiceChip extends StatelessWidget {
  const _ChoiceChip({
    required this.label,
    required this.selected,
    required this.onTap,
    this.compact = false,
  });

  final String label;
  final bool selected;
  final VoidCallback? onTap;

  /// One-row-of-four chips (1.0.22): tighter side padding so the
  /// label keeps a readable size on narrow screens.
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: Material(
        color: selected ? scheme.primary : scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(MoliRadius.small),
        child: InkWell(
          borderRadius: BorderRadius.circular(MoliRadius.small),
          onTap: onTap,
          child: Container(
            height: 48,
            padding: EdgeInsets.symmetric(
              horizontal: compact ? MoliSpace.xs : MoliSpace.lg,
            ),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(MoliRadius.small),
              border: Border.all(
                color: selected ? scheme.primary : scheme.outlineVariant,
              ),
            ),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                label,
                maxLines: 1,
                softWrap: false,
                style: TextStyle(
                  fontSize: 15,
                  color: selected ? scheme.onPrimary : scheme.onSurface,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _BackgroundCircle extends StatelessWidget {
  const _BackgroundCircle({
    required this.name,
    required this.color,
    required this.textColor,
    this.image,
    this.isAdd = false,
    required this.selected,
    required this.onTap,
    required this.onLongPress,
  });

  final String name;
  final Color color;
  final Color textColor;
  final CustomReaderBackground? image;
  final bool isAdd;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    Widget circle = Container(
      width: 56,
      height: 56,
      decoration: BoxDecoration(
        color: color,
        shape: BoxShape.circle,
        border: Border.all(
          color: selected ? scheme.primary : scheme.outlineVariant,
          width: selected ? 2.5 : 1,
        ),
      ),
      alignment: Alignment.center,
      child: isAdd
          ? Icon(Icons.add, color: textColor, size: 28)
          : image == null
          ? Text(
              name,
              style: TextStyle(fontSize: 13, color: textColor),
              maxLines: 1,
            )
          : null,
    );
    if (image != null) {
      circle = FutureBuilder<File?>(
        future: resolveCustomBackgroundFile(image!),
        builder: (context, snapshot) {
          final file = snapshot.data;
          return Container(
            width: 56,
            height: 56,
            decoration: BoxDecoration(
              color: color,
              shape: BoxShape.circle,
              border: Border.all(
                color: selected ? scheme.primary : scheme.outlineVariant,
                width: selected ? 2.5 : 1,
              ),
              image: file == null
                  ? null
                  : DecorationImage(
                      image: ResizeImage(FileImage(file), width: 168),
                      fit: BoxFit.cover,
                      opacity: image!.opacity,
                    ),
            ),
            alignment: Alignment.center,
            child: file == null
                ? Icon(
                    Icons.image_not_supported_outlined,
                    color: textColor,
                    size: 22,
                  )
                : null,
          );
        },
      );
    }
    return Semantics(
      button: true,
      selected: selected,
      label: isAdd ? '导入背景图片' : '背景$name，长按自定义',
      child: InkWell(
        borderRadius: BorderRadius.circular(MoliRadius.small),
        onTap: onTap,
        onLongPress: onLongPress,
        child: SizedBox(
          width: 72,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              circle,
              const SizedBox(height: MoliSpace.xs),
              Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, color: scheme.onSurface),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
