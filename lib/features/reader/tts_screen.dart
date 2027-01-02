import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../widgets/moli_spinner.dart';

import '../../core/app_theme.dart';
import '../../data/library_repository.dart';
import '../../widgets/edge_blur_band.dart';
import '../../widgets/floating_button.dart';
import '../../widgets/moli_floating_page.dart';
import '../../widgets/moli_page_route.dart';
import '../../widgets/moli_sheet.dart';
import '../library/book_detail_opener.dart';
import 'comic_reader_screen.dart' show ReaderContainer;
import 'tts_engine.dart';
import 'tts_rule.dart';

/// Full-screen reading-voice controls. It deliberately uses the same soft
/// paper, ink and blue accent as the bookshelf instead of a separate player UI.
class TtsScreen extends StatefulWidget {
  const TtsScreen({
    super.key,
    required this.repository,
    required this.book,
    required this.chapterIndex,
    this.chapterSource,
    this.fromReader = false,
  });

  final LibraryRepository repository;
  final Book book;
  final int chapterIndex;

  /// Supplied by the reader: the local chapter list + current chapter blocks
  /// so playback starts speaking at once without a repository read.
  final TtsChapterSource? chapterSource;

  /// 从阅读器进入时「回到原文」直接返回阅读器；从迷你条进入
  /// 时按当前朗读章打开阅读器。
  final bool fromReader;

  @override
  State<TtsScreen> createState() => _TtsScreenState();
}

class _TtsScreenState extends State<TtsScreen> {
  final TtsReadingController _controller = TtsReadingController.instance;
  double? _dragValue;

  /// True while the page scrolls under the floating header: the
  /// top blur band drops to tint-only (scroll gate, same as
  /// MoliFloatingScaffold).
  final _scrolling = ValueNotifier<bool>(false);

  bool _onScroll(ScrollNotification n) {
    if (n.metrics.axis != Axis.vertical) return false;
    if (n is ScrollUpdateNotification) {
      if (!_scrolling.value) _scrolling.value = true;
    } else if (n is ScrollEndNotification) {
      if (_scrolling.value) _scrolling.value = false;
    }
    return false;
  }

  @override
  void dispose() {
    _scrolling.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      // batch142: speech engine start waits for the entrance.
      await waitForRouteTransition(context);
      if (!mounted) return;
      unawaited(
        _controller.start(
          repository: widget.repository,
          book: widget.book,
          chapterIndex: widget.chapterIndex,
          chapterSource: widget.chapterSource,
        ),
      );
    });
  }

  Future<void> _backToOriginal() async {
    if (widget.fromReader) {
      await Navigator.of(context).maybePop();
      return;
    }
    final chapter = _controller.currentChapter?.index ?? widget.chapterIndex;
    await Navigator.of(context).push<void>(
      MoliPageRoute<void>(
        builder: (_) => ReaderContainer(
          book: widget.book,
          repository: widget.repository,
          initialChapter: chapter,
        ),
      ),
    );
  }

  void _openMore() {
    showMoliSheet<void>(
      context: context,
      builder: (sheetContext) => MoliMenuSheet(
        title: '更多功能',
        items: [
          MoliMenuItem(
            key: const ValueKey('tts-back-original'),
            icon: Icons.chrome_reader_mode_outlined,
            label: '回到原文',
            onTap: () {
              Navigator.pop(sheetContext);
              _backToOriginal();
            },
          ),
          MoliMenuItem(
            key: const ValueKey('tts-open-detail'),
            icon: Icons.info_outline_rounded,
            label: '进入详情页',
            onTap: () {
              Navigator.pop(sheetContext);
              openBookDetailPage(
                context,
                book: widget.book,
                repository: widget.repository,
              );
            },
          ),
        ],
      ),
    );
  }

  /// batch302：微软 Edge 音色统一两个一行、两列对齐
  /// （此前有两行三个一行的观感问题）；每格名字+介绍行，
  /// 主选声音页带试听钮，角色/多人选音色页同布局无试听。
  Widget _edgeVoiceGrid(
    BuildContext context,
    TtsRule rule, {
    required String selectedId,
    required void Function(String id) onPick,
    bool withPreview = false,
  }) {
    final colors = MoliSemanticColors.of(context);
    Widget cell(TtsRuleVoice voice) {
      final id = ttsRuleVoiceId(rule.id, voice.id);
      final selected = selectedId == id;
      final previewing = _controller.previewingVoiceId == id;
      return Material(
        color: selected ? colors.accentSoft : colors.card,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          key: ValueKey('tts-voice-$id'),
          borderRadius: BorderRadius.circular(16),
          onTap: () => onPick(id),
          child: Container(
            height: 78,
            padding: const EdgeInsets.fromLTRB(10, 8, 4, 8),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: selected ? colors.accent : colors.hairline,
                width: selected ? 1.6 : 1,
              ),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.graphic_eq_rounded,
                  size: 18,
                  color: selected ? colors.accent : colors.secondary,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        voice.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: selected
                              ? FontWeight.w800
                              : FontWeight.w600,
                          color: colors.ink,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        voice.description.isEmpty
                            ? '在线合成 · 逐句缓存'
                            : voice.description,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 12, color: colors.secondary),
                      ),
                    ],
                  ),
                ),
                if (withPreview)
                  IconButton(
                    key: ValueKey('tts-voice-preview-$id'),
                    tooltip: previewing ? '停止试听' : '试听',
                    visualDensity: VisualDensity.compact,
                    constraints: const BoxConstraints(
                      minWidth: 32,
                      minHeight: 32,
                    ),
                    padding: EdgeInsets.zero,
                    icon: Icon(
                      previewing
                          ? Icons.stop_circle_rounded
                          : Icons.play_circle_outline_rounded,
                      color: colors.accent,
                    ),
                    onPressed: () => previewing
                        ? _controller.cancelPreview()
                        : _controller.previewVoice(id),
                  ),
              ],
            ),
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 4),
      child: Column(
        children: [
          for (var i = 0; i < rule.voices.length; i += 2) ...[
            Row(
              children: [
                Expanded(child: cell(rule.voices[i])),
                const SizedBox(width: 10),
                if (i + 1 < rule.voices.length)
                  Expanded(child: cell(rule.voices[i + 1]))
                else
                  const Spacer(),
              ],
            ),
            if (i + 2 < rule.voices.length) const SizedBox(height: 10),
          ],
        ],
      ),
    );
  }

  Future<void> _openVoices() async {
    final chosen = await showMoliSheet<String>(
      context: context,
      builder: (sheetContext) => ListenableBuilder(
        listenable: _controller,
        builder: (context, _) {
          final colors = MoliSemanticColors.of(context);
          Widget voiceRow({
            required String id,
            required String title,
            required String subtitle,
          }) {
            final selected = _controller.voiceName == id;
            final previewing = _controller.previewingVoiceId == id;
            return ListTile(
              key: ValueKey('tts-voice-${id.isEmpty ? 'system-default' : id}'),
              leading: Icon(
                id.isEmpty
                    ? Icons.record_voice_over_rounded
                    : Icons.graphic_eq_rounded,
                color: selected ? colors.accent : null,
              ),
              title: Text(
                title,
                style: TextStyle(
                  fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                ),
              ),
              subtitle: Text(subtitle),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    key: ValueKey(
                      'tts-voice-preview-${id.isEmpty ? 'system' : id}',
                    ),
                    tooltip: previewing ? '停止试听' : '试听',
                    icon: Icon(
                      previewing
                          ? Icons.stop_circle_rounded
                          : Icons.play_circle_outline_rounded,
                      color: colors.accent,
                    ),
                    onPressed: () => previewing
                        ? _controller.cancelPreview()
                        : _controller.previewVoice(id),
                  ),
                  if (selected)
                    Icon(Icons.check_rounded, color: colors.accent)
                  else
                    const SizedBox(width: 24),
                ],
              ),
              onTap: () => Navigator.of(sheetContext).pop(id),
            );
          }

          return ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * 0.78,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Padding(
                  padding: EdgeInsets.fromLTRB(24, 4, 24, 8),
                  child: Text(
                    '选择声音',
                    style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800),
                  ),
                ),
                if (_controller.notice.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
                    child: Text(
                      _controller.notice,
                      key: const ValueKey('tts-voice-notice'),
                      style: TextStyle(color: colors.secondary, height: 1.4),
                    ),
                  ),
                Flexible(
                  child: SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        voiceRow(
                          id: '',
                          title: '系统默认',
                          subtitle: '手机系统语音 · 离线可用',
                        ),
                        // batch302：软件自带微软组已删，微软音色
                        // 只来自内置 Edge 规则（两列对齐）。
                        for (final rule in _controller.ttsRules.where(
                          (r) => r.enabled,
                        )) ...[
                          Padding(
                            padding: const EdgeInsets.fromLTRB(24, 14, 24, 4),
                            child: Text(
                              '${rule.name}（在线规则）',
                              style: TextStyle(
                                color: colors.secondary,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          if (rule.id == builtinEdgeTtsRuleId)
                            _edgeVoiceGrid(
                              context,
                              rule,
                              selectedId: _controller.voiceName,
                              withPreview: true,
                              onPick: (id) =>
                                  Navigator.of(sheetContext).pop(id),
                            )
                          else
                            for (final voice in rule.voices)
                              voiceRow(
                                id: ttsRuleVoiceId(rule.id, voice.id),
                                title: voice.name,
                                subtitle: voice.description.isEmpty
                                    ? '在线合成 · 逐句缓存'
                                    : voice.description,
                              ),
                        ],
                        const SizedBox(height: 12),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
    if (chosen != null && mounted) {
      await _controller.setVoice(chosen);
    }
  }

  String _voiceLabel() {
    final parsed = parseTtsRuleVoiceId(_controller.voiceName);
    if (parsed != null) {
      for (final rule in _controller.ttsRules) {
        if (rule.id != parsed.ruleId) continue;
        for (final voice in rule.voices) {
          if (voice.id == parsed.voiceId) {
            return '${rule.name} · ${voice.name}';
          }
        }
        return rule.name;
      }
      return '在线 TTS 规则';
    }
    return '系统默认音色';
  }

  Future<void> _openMultiVoices() async {
    const roles = [
      ('narrator', '旁白'),
      ('male', '男声对话'),
      ('female', '女声对话'),
      ('unknown', '未定对话'),
    ];
    await showMoliSheet<void>(
      context: context,
      builder: (sheetContext) => ListenableBuilder(
        listenable: _controller,
        builder: (context, _) => SafeArea(
          top: false,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * 0.82,
            ),
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    '多人朗读音色',
                    style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800),
                  ),
                  const SizedBox(height: 12),
                  for (final (role, label) in roles)
                    ListTile(
                      key: ValueKey('tts-multi-role-$role'),
                      contentPadding: EdgeInsets.zero,
                      title: Text(label),
                      subtitle: Text(
                        _multiVoiceLabel(role),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: () => _pickMultiVoice(role, label),
                    ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      const Expanded(
                        child: Text(
                          '本书角色',
                          style: TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                      TextButton.icon(
                        key: const ValueKey('tts-character-add'),
                        onPressed: _addCharacter,
                        icon: const Icon(Icons.add_rounded, size: 18),
                        label: const Text('添加角色'),
                      ),
                    ],
                  ),
                  // batch296：无说明文字、无自动角色实例，
                  // 留白由用户自己添加角色。
                  for (final name in _controller.characterVoices.names)
                    ListTile(
                      key: ValueKey('tts-character-$name'),
                      contentPadding: EdgeInsets.zero,
                      // batch298：角色行无副标题，名字行内高低居中。
                      minTileHeight: 56,
                      titleAlignment: ListTileTitleAlignment.center,
                      title: Text(name),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            key: ValueKey('tts-character-delete-$name'),
                            tooltip: '删除角色',
                            icon: const Icon(Icons.delete_outline_rounded),
                            onPressed: () => _controller.removeCharacter(name),
                          ),
                          const Icon(Icons.chevron_right_rounded),
                        ],
                      ),
                      onTap: () => _pickCharacterVoice(name),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _addCharacter() async {
    final textController = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('添加角色'),
        content: TextField(
          key: const ValueKey('tts-character-name-field'),
          controller: textController,
          autofocus: true,
          decoration: const InputDecoration(hintText: '角色名，如：林晚'),
          onSubmitted: (v) => Navigator.pop(dialogContext, v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, textController.text),
            child: const Text('添加'),
          ),
        ],
      ),
    );
    if (name != null && name.trim().isNotEmpty) {
      await _controller.addCharacter(name);
    }
  }

  Future<void> _pickCharacterVoice(String name) async {
    final chosen = await showMoliSheet<String>(
      context: context,
      builder: (sheetContext) => SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * 0.7,
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 4, 24, 8),
                  child: Text(
                    '$name的音色',
                    style: const TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                // batch299：系统默认排最上面，未选音色即系统默认。
                ListTile(
                  title: const Text('系统默认'),
                  onTap: () => Navigator.pop(sheetContext, ''),
                ),
                ListTile(
                  title: const Text('跟随男声档'),
                  onTap: () => Navigator.pop(sheetContext, 'role:male'),
                ),
                ListTile(
                  title: const Text('跟随女声档'),
                  onTap: () => Navigator.pop(sheetContext, 'role:female'),
                ),
                ListTile(
                  title: const Text('跟随未定档'),
                  onTap: () => Navigator.pop(sheetContext, 'role:unknown'),
                ),
                for (final rule in _controller.ttsRules.where((r) => r.enabled))
                  if (rule.id == builtinEdgeTtsRuleId) ...[
                    Padding(
                      padding: const EdgeInsets.fromLTRB(24, 14, 24, 4),
                      child: Text(
                        '${rule.name}（在线规则）',
                        style: TextStyle(
                          color: MoliSemanticColors.of(context).secondary,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    _edgeVoiceGrid(
                      context,
                      rule,
                      selectedId: normalizeTtsVoiceId(
                        _controller.characterVoices.voices[name],
                      ),
                      onPick: (id) => Navigator.pop(sheetContext, id),
                    ),
                  ] else
                    for (final voice in rule.voices)
                      ListTile(
                        title: Text(voice.name),
                        subtitle: Text(
                          voice.description.isEmpty
                              ? '${rule.name} · 在线规则'
                              : '${rule.name} · ${voice.description}',
                        ),
                        onTap: () => Navigator.pop(
                          sheetContext,
                          ttsRuleVoiceId(rule.id, voice.id),
                        ),
                      ),
              ],
            ),
          ),
        ),
      ),
    );
    if (chosen != null) await _controller.setCharacterVoice(name, chosen);
  }

  String _multiVoiceLabel(String role) {
    final mapped = normalizeTtsVoiceId(_controller.multiVoices[role]);
    if (mapped.isNotEmpty) {
      final parsed = parseTtsRuleVoiceId(mapped);
      if (parsed != null) {
        for (final rule in _controller.ttsRules) {
          if (rule.id == parsed.ruleId) {
            for (final v in rule.voices) {
              if (v.id == parsed.voiceId) return '${rule.name} · ${v.name}';
            }
          }
        }
      }
      return mapped;
    }
    if (!_controller.builtinEdgeEnabled) return '跟随当前音色';
    return switch (role) {
      'male' => '微软 Edge · 云希（默认）',
      'female' => '微软 Edge · 晓晓（默认）',
      _ => '跟随当前音色',
    };
  }

  Future<void> _pickMultiVoice(String role, String label) async {
    final chosen = await showMoliSheet<String>(
      context: context,
      builder: (sheetContext) => SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * 0.7,
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 4, 24, 8),
                  child: Text(
                    '$label音色',
                    style: const TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                ListTile(
                  title: const Text('系统默认'),
                  onTap: () => Navigator.pop(sheetContext, ''),
                ),
                for (final rule in _controller.ttsRules.where((r) => r.enabled))
                  if (rule.id == builtinEdgeTtsRuleId) ...[
                    Padding(
                      padding: const EdgeInsets.fromLTRB(24, 14, 24, 4),
                      child: Text(
                        '${rule.name}（在线规则）',
                        style: TextStyle(
                          color: MoliSemanticColors.of(context).secondary,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    _edgeVoiceGrid(
                      context,
                      rule,
                      selectedId:
                          normalizeTtsVoiceId(_controller.multiVoices[role])
                              .isEmpty
                          ? _controller.defaultMultiVoiceId(role)
                          : normalizeTtsVoiceId(_controller.multiVoices[role]),
                      onPick: (id) => Navigator.pop(sheetContext, id),
                    ),
                  ] else
                    for (final voice in rule.voices)
                      ListTile(
                        title: Text(voice.name),
                        subtitle: Text(
                          voice.description.isEmpty
                              ? '${rule.name} · 在线规则'
                              : '${rule.name} · ${voice.description}',
                        ),
                        onTap: () => Navigator.pop(
                          sheetContext,
                          ttsRuleVoiceId(rule.id, voice.id),
                        ),
                      ),
              ],
            ),
          ),
        ),
      ),
    );
    if (chosen != null) await _controller.setMultiVoice(role, chosen);
  }

  Future<void> _togglePlayback() async {
    final controller = _controller;
    if (controller.loading || controller.state == 'preparing') return;
    if (controller.isSpeaking) {
      // 朗读页暂停：离开本页后不弹迷你播放条浮窗。
      await controller.pause(fromTtsPage: true);
    } else if (controller.isPaused) {
      await controller.resume();
    } else if (controller.state == 'error') {
      await controller.retry();
    } else {
      await controller.resume();
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = MoliSemanticColors.of(context);
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final insets = MediaQuery.paddingOf(context);
    // Floating header (back circle + centred 朗读 capsule) over a
    // top edge blur band; the gradient page scrolls underneath.
    // Playback/speed/voice controls stay in flow. No header stop
    // button: pause/resume lives in the playback row, and stopping
    // entirely is the mini player's close button.
    final topPadding = MoliFloatingScaffold.topPadding(context);
    final bottomPadding = insets.bottom + 24;
    return Scaffold(
      backgroundColor: colors.paper,
      body: Stack(
        children: [
          Positioned.fill(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    colors.paper,
                    Color.alphaBlend(
                      (dark ? colors.accent : const Color(0xFF4F8EF7))
                          .withValues(alpha: 0.10),
                      colors.paper,
                    ),
                    colors.paper,
                  ],
                ),
              ),
            ),
          ),
          Positioned.fill(
            child: NotificationListener<ScrollNotification>(
              onNotification: _onScroll,
              child: ListenableBuilder(
                listenable: _controller,
                builder: (context, _) {
                  return LayoutBuilder(
                    builder: (context, constraints) {
                      final availableHeight = math.max(
                        0.0,
                        constraints.maxHeight - topPadding - bottomPadding,
                      );
                      // The reading card needs a finite height: its
                      // inner Expanded (current text / spinner) sat
                      // under the scroll view's unbounded height and
                      // threw a RenderFlex assertion. Size it to the
                      // space left by the title + controls, clamped
                      // so short screens scroll the page instead.
                      final cardHeight = (availableHeight - 365)
                          .clamp(290.0, 460.0)
                          .toDouble();
                      return SingleChildScrollView(
                        padding: EdgeInsets.fromLTRB(
                          22,
                          topPadding,
                          22,
                          bottomPadding,
                        ),
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            minHeight: availableHeight,
                          ),
                          child: Center(
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 560),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Text(
                                    widget.book.title,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: colors.ink,
                                      fontSize: 27,
                                      height: 1.2,
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                  const SizedBox(height: 18),
                                  _buildReadingCard(colors, scheme, cardHeight),
                                  const SizedBox(height: 22),
                                  _buildPlaybackRow(colors, scheme),
                                  const SizedBox(height: 20),
                                  _buildSpeedRow(colors, scheme),
                                  const SizedBox(height: 12),
                                  _buildVoiceAndNext(colors),
                                ],
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  );
                },
              ),
            ),
          ),
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: insets.top + 150,
            child: IgnorePointer(
              child: ValueListenableBuilder<bool>(
                valueListenable: _scrolling,
                builder: (context, scrolling, _) => EdgeBlurBand(
                  fromTop: true,
                  tint: colors.paper,
                  isDark: dark,
                  blurEnabled: !scrolling,
                ),
              ),
            ),
          ),
          Positioned(
            top: insets.top + 8,
            left: 14,
            right: 14,
            height: 48,
            child: ListenableBuilder(
              listenable: _controller,
              builder: (context, _) => _buildHeader(context, colors),
            ),
          ),
        ],
      ),
    );
  }

  /// Floating header: 与其它二级页（MoliFloatingScaffold）完全同
  /// 构造——左圆形返回钮 48、间隔 10、中间标题胶囊 Expanded、
  /// 间隔 10、右竖三点更多功能圆钮 48；外层同 top+8/左右 14。
  Widget _buildHeader(BuildContext context, MoliSemanticColors colors) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      children: [
        MoliFloatingButton(
          icon: Icons.arrow_back_rounded,
          tooltip: '返回',
          onPressed: () => Navigator.of(context).maybePop(),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: MoliFloatingCapsule(
            alignment: Alignment.center,
            child: Text(
              '朗读',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: MoliType.serif(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: scheme.onSurface,
              ),
            ),
          ),
        ),
        const SizedBox(width: 10),
        MoliFloatingButton(
          key: const ValueKey('tts-more'),
          icon: Icons.more_vert_rounded,
          tooltip: '更多功能',
          onPressed: _openMore,
        ),
      ],
    );
  }

  Widget _buildReadingCard(
    MoliSemanticColors colors,
    ColorScheme scheme,
    double height,
  ) {
    final controller = _controller;
    final count = controller.chunkCount;
    final current = (controller.chunkIndex + 1).clamp(1, math.max(1, count));
    final sliderMax = math.max(1, count - 1).toDouble();
    final sliderValue = (_dragValue ?? controller.chunkIndex.toDouble()).clamp(
      0.0,
      sliderMax,
    );
    return Container(
      height: height,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(30),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            colors.card,
            Color.alphaBlend(
              colors.accent.withValues(alpha: 0.09),
              colors.card,
            ),
          ],
        ),
        border: Border.all(color: colors.hairline),
        boxShadow: [
          BoxShadow(
            color: colors.accent.withValues(alpha: 0.08),
            blurRadius: 28,
            offset: const Offset(0, 12),
          ),
        ],
      ),
      padding: const EdgeInsets.fromLTRB(24, 22, 24, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: colors.accentSoft,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  Icons.graphic_eq_rounded,
                  color: colors.accent,
                  size: 21,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  controller.chapterTitle.isEmpty
                      ? '正在打开章节'
                      : controller.chapterTitle,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: colors.ink,
                    fontSize: 16,
                    height: 1.35,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 20),
          if (controller.loading || controller.state == 'preparing')
            Expanded(
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    MoliSpinner(color: colors.accent),
                    const SizedBox(height: 16),
                    Text(
                      controller.loading ? '正在准备章节…' : '正在调起朗读…',
                      style: TextStyle(color: colors.secondary, fontSize: 16),
                    ),
                  ],
                ),
              ),
            )
          else if (controller.state == 'error')
            Expanded(
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.record_voice_over_outlined,
                      color: colors.secondary,
                      size: 42,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      controller.error.isEmpty ? '朗读暂时不可用' : controller.error,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: colors.ink,
                        fontSize: 17,
                        height: 1.5,
                      ),
                    ),
                    const SizedBox(height: 16),
                    FilledButton.icon(
                      onPressed: controller.retry,
                      icon: const Icon(Icons.refresh_rounded),
                      label: const Text('重试'),
                    ),
                  ],
                ),
              ),
            )
          else if (controller.state == 'completed')
            Expanded(
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.done_all_rounded,
                      color: colors.accent,
                      size: 42,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      '本章已读完',
                      style: TextStyle(
                        color: colors.ink,
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if (controller.canNextChapter) ...[
                      const SizedBox(height: 16),
                      OutlinedButton.icon(
                        onPressed: controller.nextChapter,
                        icon: const Icon(Icons.skip_next_rounded),
                        label: const Text('下一章'),
                      ),
                    ],
                  ],
                ),
              ),
            )
          else
            Expanded(
              child: SingleChildScrollView(
                child: Text(
                  controller.currentText ?? '',
                  style: TextStyle(
                    color: colors.ink,
                    fontSize: 21,
                    height: 1.8,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ),
          const SizedBox(height: 10),
          if (count > 1)
            SliderTheme(
              data: SliderTheme.of(context).copyWith(
                trackHeight: 3,
                activeTrackColor: colors.accent,
                inactiveTrackColor: colors.accent.withValues(alpha: 0.14),
                thumbColor: colors.accent,
                overlayColor: colors.accent.withValues(alpha: 0.12),
                thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
              ),
              child: Slider(
                min: 0,
                max: sliderMax,
                value: sliderValue,
                onChanged: controller.loading
                    ? null
                    : (value) => setState(() => _dragValue = value),
                onChangeEnd: (value) {
                  setState(() => _dragValue = null);
                  _controller.jumpToChunk(value.round());
                },
              ),
            ),
          if (count > 1)
            Align(
              alignment: Alignment.centerRight,
              child: Text(
                '$current / $count',
                style: TextStyle(
                  color: colors.secondary,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildPlaybackRow(MoliSemanticColors colors, ColorScheme scheme) {
    final controller = _controller;
    final busy = controller.loading || controller.state == 'preparing';
    final IconData mainIcon;
    if (controller.isSpeaking) {
      mainIcon = Icons.pause_rounded;
    } else if (controller.state == 'completed') {
      mainIcon = Icons.replay_rounded;
    } else {
      mainIcon = Icons.play_arrow_rounded;
    }
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        _RoundControlButton(
          tooltip: '上一章',
          icon: Icons.skip_previous_rounded,
          onPressed: controller.canPreviousChapter && !busy
              ? controller.previousChapter
              : null,
          colors: colors,
        ),
        const SizedBox(width: 28),
        Semantics(
          button: true,
          label: controller.isSpeaking ? '暂停朗读' : '开始或继续朗读',
          child: SizedBox(
            width: 76,
            height: 76,
            child: FilledButton(
              onPressed: busy ? null : _togglePlayback,
              style: FilledButton.styleFrom(
                shape: const CircleBorder(),
                padding: EdgeInsets.zero,
                backgroundColor: colors.accent,
                foregroundColor: darkOnAccent(colors.accent),
                disabledBackgroundColor: colors.accent.withValues(alpha: 0.35),
              ),
              child: busy
                  ? SizedBox(
                      width: 26,
                      height: 26,
                      child: MoliSpinner(
                        strokeWidth: 2.5,
                        color: darkOnAccent(colors.accent),
                      ),
                    )
                  : Icon(mainIcon, size: 42),
            ),
          ),
        ),
        const SizedBox(width: 28),
        _RoundControlButton(
          tooltip: '下一章',
          icon: Icons.skip_next_rounded,
          onPressed: controller.canNextChapter && !busy
              ? controller.nextChapter
              : null,
          colors: colors,
        ),
      ],
    );
  }

  Widget _buildSpeedRow(MoliSemanticColors colors, ColorScheme scheme) {
    const options = [0.75, 1.0, 1.25, 1.5, 2.0];
    return Row(
      children: [
        for (final option in options)
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 3),
              child: ChoiceChip(
                key: ValueKey('tts-speed-$option'),
                label: SizedBox(
                  width: double.infinity,
                  child: Text(
                    option == option.roundToDouble()
                        ? '${option.toInt()}×'
                        : '$option×',
                    textAlign: TextAlign.center,
                  ),
                ),
                labelStyle: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: _controller.speed == option
                      ? scheme.onPrimary
                      : colors.ink,
                ),
                showCheckmark: false,
                visualDensity: VisualDensity.compact,
                selectedColor: colors.accent,
                backgroundColor: colors.card,
                side: BorderSide(color: colors.hairline),
                padding: EdgeInsets.zero,
                labelPadding: const EdgeInsets.symmetric(horizontal: 2),
                onSelected: (_) => _controller.setSpeed(option),
                selected: _controller.speed == option,
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildVoiceAndNext(MoliSemanticColors colors) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      children: [
        OutlinedButton.icon(
          onPressed: _openVoices,
          style: OutlinedButton.styleFrom(
            minimumSize: const Size.fromHeight(54),
            foregroundColor: colors.ink,
            backgroundColor: colors.card,
            side: BorderSide(color: colors.hairline),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(18),
            ),
          ),
          icon: Icon(Icons.record_voice_over_rounded, color: colors.accent),
          label: Text(
            _voiceLabel(),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
        ),
        if (_controller.notice.isNotEmpty) ...[
          const SizedBox(height: 10),
          Container(
            key: const ValueKey('tts-notice'),
            padding: const EdgeInsets.fromLTRB(14, 10, 6, 10),
            decoration: BoxDecoration(
              color: colors.accentSoft,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: colors.hairline),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.info_outline_rounded,
                  size: 19,
                  color: colors.accent,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _controller.notice,
                    style: TextStyle(color: colors.ink, height: 1.4),
                  ),
                ),
                IconButton(
                  tooltip: '关闭提示',
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.close_rounded, size: 18),
                  onPressed: _controller.clearNotice,
                ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 6),
        SwitchListTile(
          dense: true,
          contentPadding: const EdgeInsets.symmetric(horizontal: 4),
          activeThumbColor: scheme.onPrimary,
          activeTrackColor: colors.accent,
          title: Text(
            '自动下一章',
            style: TextStyle(color: colors.ink, fontWeight: FontWeight.w700),
          ),
          value: _controller.autoNext,
          onChanged: _controller.setAutoNext,
        ),
        SwitchListTile(
          key: const ValueKey('tts-multi-switch'),
          dense: true,
          contentPadding: const EdgeInsets.symmetric(horizontal: 4),
          activeThumbColor: scheme.onPrimary,
          activeTrackColor: colors.accent,
          title: Text(
            '多人朗读',
            style: TextStyle(color: colors.ink, fontWeight: FontWeight.w700),
          ),
          subtitle: const Text('旁白与对话分音色'),
          value: _controller.multiSpeaker,
          onChanged: _controller.setMultiSpeaker,
        ),
        if (_controller.multiSpeaker)
          ListTile(
            key: const ValueKey('tts-multi-voices'),
            dense: true,
            contentPadding: const EdgeInsets.symmetric(horizontal: 4),
            title: Text(
              '角色音色',
              style: TextStyle(color: colors.ink, fontWeight: FontWeight.w700),
            ),
            subtitle: const Text('旁白 / 男声 / 女声 / 未定 / 本书角色'),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: _openMultiVoices,
          ),
      ],
    );
  }
}

Color darkOnAccent(Color background) {
  return ThemeData.estimateBrightnessForColor(background) == Brightness.dark
      ? Colors.white
      : const Color(0xFF0B1C3F);
}

class _RoundControlButton extends StatelessWidget {
  const _RoundControlButton({
    required this.tooltip,
    required this.icon,
    required this.onPressed,
    required this.colors,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback? onPressed;
  final MoliSemanticColors colors;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      icon: Icon(icon, size: 30),
      style: IconButton.styleFrom(
        minimumSize: const Size(56, 56),
        backgroundColor: colors.card,
        foregroundColor: colors.ink,
        disabledForegroundColor: colors.secondary.withValues(alpha: 0.35),
        side: BorderSide(color: colors.hairline),
      ),
    );
  }
}
