import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/app_theme.dart';
import '../../widgets/floating_button.dart';
import '../../widgets/moli_snackbar.dart';
import '../../widgets/moli_spinner.dart';
import 'book_source.dart';
import 'source_check.dart';
import 'source_debug.dart';
import 'source_service.dart';
import 'source_store.dart';

/// 书源一键校验 + 调试日志（批次5）：逐项探活结果与规则逐步输出 /
/// `java.log` 同屏，失败时不用猜是哪一步断的。
class SourceCheckScreen extends StatefulWidget {
  const SourceCheckScreen({
    super.key,
    required this.source,
    this.probe,
    this.autoRun = true,
  });

  final BookSource source;

  /// 测试注入；null 时走真实 SourceService。
  final SourceCheckProbe? probe;
  final bool autoRun;

  @override
  State<SourceCheckScreen> createState() => _SourceCheckScreenState();
}

class _SourceCheckScreenState extends State<SourceCheckScreen> {
  final _keywordController = TextEditingController(text: '斗破苍穹');
  List<SourceCheckResult> _results = <SourceCheckResult>[
    for (final step in SourceCheckStep.values) SourceCheckResult(step: step),
  ];
  bool _running = false;

  @override
  void initState() {
    super.initState();
    if (widget.autoRun) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _run());
    }
  }

  @override
  void dispose() {
    _keywordController.dispose();
    super.dispose();
  }

  SourceCheckProbe? _resolveProbe() {
    if (widget.probe != null) return widget.probe;
    final repository = BookSourceStore.instance.repository;
    if (repository == null) return null;
    return ServiceSourceCheckProbe(SourceService.instanceFor(repository));
  }

  Future<void> _run() async {
    if (_running) return;
    final probe = _resolveProbe();
    if (probe == null) {
      showMoliSnackBar(context, '书源服务未初始化', isError: true);
      return;
    }
    final keyword = _keywordController.text.trim().isEmpty
        ? '斗破苍穹'
        : _keywordController.text.trim();
    setState(() => _running = true);
    try {
      final results = await SourceChecker(probe).run(
        widget.source,
        keyword: keyword,
        onUpdate: (results) {
          if (mounted) setState(() => _results = results);
        },
      );
      if (mounted) setState(() => _results = results);
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final semantic = MoliSemanticColors.of(context);
    return Scaffold(
      backgroundColor: scheme.surface,
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 8, 14, 4),
              child: Row(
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
                        '校验 · ${widget.source.bookSourceName}',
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
                    key: const ValueKey('source-check-rerun'),
                    icon: Icons.refresh_rounded,
                    tooltip: '重新校验',
                    onPressed: _running ? null : _run,
                  ),
                ],
              ),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          key: const ValueKey('source-check-keyword'),
                          controller: _keywordController,
                          decoration: InputDecoration(
                            hintText: '校验关键词',
                            prefixIcon: const Icon(Icons.search_rounded),
                            filled: true,
                            fillColor: semantic.card,
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(18),
                              borderSide: BorderSide(color: semantic.hairline),
                            ),
                            enabledBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(18),
                              borderSide: BorderSide(color: semantic.hairline),
                            ),
                          ),
                          onSubmitted: (_) => _run(),
                        ),
                      ),
                      const SizedBox(width: 10),
                      FilledButton(
                        key: const ValueKey('source-check-run'),
                        onPressed: _running ? null : _run,
                        child: Text(_running ? '校验中…' : '一键校验'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Card(
                    margin: EdgeInsets.zero,
                    child: Column(
                      children: [
                        for (var i = 0; i < _results.length; i++) ...[
                          if (i > 0)
                            Divider(
                              height: 1,
                              indent: 56,
                              color: semantic.hairline,
                            ),
                          _resultRow(context, _results[i]),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 20),
                  Row(
                    children: [
                      Text(
                        '调试日志',
                        style: MoliType.serif(
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                          color: scheme.onSurface,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '规则逐步输出 · java.log',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: MoliType.sans(
                            fontSize: 12,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                      IconButton(
                        key: const ValueKey('source-debug-copy'),
                        tooltip: '复制日志',
                        icon: const Icon(Icons.content_copy_outlined, size: 19),
                        onPressed: () async {
                          final text = SourceDebugLog.instance.exportText(
                            sourceKey: widget.source.key,
                          );
                          await Clipboard.setData(
                            ClipboardData(text: text.isEmpty ? '（暂无日志）' : text),
                          );
                          if (context.mounted) {
                            showMoliSnackBar(context, '调试日志已复制');
                          }
                        },
                      ),
                      IconButton(
                        key: const ValueKey('source-debug-clear'),
                        tooltip: '清空日志',
                        icon: const Icon(
                          Icons.delete_outline_rounded,
                          size: 19,
                        ),
                        onPressed: () => SourceDebugLog.instance.clear(
                          sourceKey: widget.source.key,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  _debugLogCard(context),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _resultRow(BuildContext context, SourceCheckResult result) {
    final scheme = Theme.of(context).colorScheme;
    final semantic = MoliSemanticColors.of(context);
    final (icon, color, statusText) = switch (result.status) {
      SourceCheckStatus.pending => (
        Icons.schedule_rounded,
        scheme.onSurfaceVariant,
        '待校验',
      ),
      SourceCheckStatus.running => (
        Icons.hourglass_top_rounded,
        semantic.accent,
        '校验中',
      ),
      SourceCheckStatus.pass => (
        Icons.check_circle_rounded,
        const Color(0xFF2E9E5B),
        '通过',
      ),
      SourceCheckStatus.fail => (Icons.error_rounded, scheme.error, '失败'),
      SourceCheckStatus.skip => (
        Icons.remove_circle_outline_rounded,
        scheme.onSurfaceVariant,
        '跳过',
      ),
    };
    return Padding(
      key: ValueKey('source-check-${result.step.name}'),
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (result.status == SourceCheckStatus.running)
            const Padding(
              padding: EdgeInsets.only(top: 2),
              child: SizedBox(
                width: 20,
                height: 20,
                child: MoliSpinner(strokeWidth: 2),
              ),
            )
          else
            Icon(icon, size: 22, color: color),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text(
                      result.step.label,
                      style: MoliType.sans(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: scheme.onSurface,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      statusText,
                      style: MoliType.sans(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: color,
                      ),
                    ),
                    if (result.elapsed != Duration.zero) ...[
                      const SizedBox(width: 8),
                      Text(
                        '${result.elapsed.inMilliseconds}ms',
                        style: MoliType.sans(
                          fontSize: 11.5,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
                if (result.detail.isNotEmpty) ...[
                  const SizedBox(height: 3),
                  Text(
                    result.detail,
                    style: MoliType.sans(
                      fontSize: 12.5,
                      height: 1.45,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _debugLogCard(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final semantic = MoliSemanticColors.of(context);
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: ListenableBuilder(
          listenable: SourceDebugLog.instance,
          builder: (context, _) {
            final entries = SourceDebugLog.instance
                .entriesFor(widget.source.key)
                .reversed
                .take(120)
                .toList();
            if (entries.isEmpty) {
              return Text(
                '暂无日志。点「一键校验」或正常搜索/打开一本书，这里会显示每一步的规则输出。',
                style: MoliType.sans(
                  fontSize: 12.5,
                  height: 1.55,
                  color: scheme.onSurfaceVariant,
                ),
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final entry in entries)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Text(
                      entry.line,
                      style: TextStyle(
                        fontSize: 11.5,
                        height: 1.45,
                        fontFamily: 'monospace',
                        color: entry.level == SourceDebugLevel.error
                            ? scheme.error
                            : entry.level == SourceDebugLevel.warn
                            ? semantic.accent
                            : scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}
