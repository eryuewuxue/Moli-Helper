import 'dart:convert';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';

import '../../core/app_theme.dart';
import '../../widgets/floating_button.dart';
import '../../widgets/moli_page_route.dart';
import '../../widgets/moli_snackbar.dart';
import 'source_http.dart';
import 'source_manage_screen.dart';
import 'source_store.dart';

/// Which import path a 设置 → 书源 row jumps straight into.
enum BookSourceImportStart { general, network, local }

/// The single entry point for bringing book sources into the app (1.1.0).
///
/// Used by the shelf + menu (`导入书源`) and by 设置 → 书源. Opens the import
/// page where the user chooses between a network link and a local file;
/// [start] lets the settings rows preset the network or local path.
Future<void> openBookSourceImport(
  BuildContext context, {
  BookSourceImportStart start = BookSourceImportStart.general,
}) async {
  await Navigator.of(context).push<void>(
    MoliPageRoute<void>(builder: (_) => BookSourceImportScreen(start: start)),
  );
}

class BookSourceImportScreen extends StatefulWidget {
  const BookSourceImportScreen({
    super.key,
    this.start = BookSourceImportStart.general,
  });

  final BookSourceImportStart start;

  @override
  State<BookSourceImportScreen> createState() => _BookSourceImportScreenState();
}

class _BookSourceImportScreenState extends State<BookSourceImportScreen> {
  final TextEditingController _controller = TextEditingController();
  bool _busy = false;
  String? _error;
  String? _message;

  @override
  void initState() {
    super.initState();
    if (widget.start == BookSourceImportStart.local) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_busy) _importFromLocal();
      });
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  bool _looksLikeJson(String text) {
    final t = text.trimLeft();
    return t.startsWith('{') || t.startsWith('[');
  }

  Future<void> _importText(String text, {required String origin}) async {
    if (!mounted) return;
    setState(() {
      _busy = true;
      _error = null;
      _message = null;
    });
    try {
      final outcome = await BookSourceStore.instance.importText(text);
      if (!mounted) return;
      setState(() => _message = outcome.summary);
      showMoliSnackBar(context, outcome.summary);
    } on FormatException catch (e) {
      if (!mounted) return;
      setState(() => _error = e.message);
    } catch (_) {
      if (!mounted) return;
      setState(() => _error = '$origin失败，请确认内容或链接有效后重试');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _importFromNetwork() async {
    final text = _controller.text.trim();
    if (text.isEmpty) {
      setState(() => _error = '请先粘贴书源链接（或书源 JSON）');
      return;
    }
    if (_looksLikeJson(text)) {
      await _importText(text, origin: '导入书源');
      return;
    }
    final lines = text
        .split(RegExp(r'\s+'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    for (final line in lines) {
      final uri = Uri.tryParse(line);
      if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
        setState(() => _error = '请输入以 http:// 或 https:// 开头的书源链接');
        return;
      }
    }
    if (!mounted) return;
    setState(() {
      _busy = true;
      _error = null;
      _message = null;
    });
    try {
      var added = 0;
      var updated = 0;
      for (final line in lines) {
        final body = await SourceHttp.fetchText(line);
        final outcome = await BookSourceStore.instance.importText(body);
        added += outcome.added;
        updated += outcome.updated;
      }
      if (!mounted) return;
      final summary = added == 0 && updated == 0
          ? '没有可导入的书源'
          : updated == 0
          ? '已导入 $added 个书源'
          : added == 0
          ? '已更新 $updated 个书源'
          : '已导入 $added 个书源，更新 $updated 个';
      setState(() => _message = summary);
      showMoliSnackBar(context, summary);
    } on SourceHttpException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } on FormatException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = '网络导入失败，请检查链接后重试');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _importFromLocal() async {
    XFile? file;
    try {
      file = await openFile(
        acceptedTypeGroups: const [
          XTypeGroup(
            label: '书源文件',
            extensions: ['json', 'txt'],
            mimeTypes: ['application/json', 'text/plain'],
            uniformTypeIdentifiers: ['public.json', 'public.plain-text'],
          ),
        ],
      );
    } catch (_) {
      if (mounted) setState(() => _error = '无法打开文件选择器');
      return;
    }
    if (file == null || !mounted) return;
    String text;
    try {
      final bytes = await file.readAsBytes();
      text = utf8.decode(bytes, allowMalformed: true);
      if (text.startsWith('\uFEFF')) text = text.substring(1);
    } catch (_) {
      if (mounted) setState(() => _error = '书源文件读取失败');
      return;
    }
    await _importText(text, origin: '本地导入');
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final semantic = MoliSemanticColors.of(context);
    final title = switch (widget.start) {
      BookSourceImportStart.network => '网络导入',
      BookSourceImportStart.local => '本地导入',
      BookSourceImportStart.general => '导入书源',
    };
    return Scaffold(
      backgroundColor: scheme.surface,
      body: SafeArea(
        child: Column(
          children: [
            // 与划线页同种风格：独立悬浮返回钮 + 居中标题药丸
            // + 右上圆形图标钮（书源管理入口）。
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
                        title,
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
                    key: const ValueKey('source-import-manage'),
                    icon: Icons.tune_rounded,
                    tooltip: '书源管理',
                    onPressed: () => Navigator.of(context).push(
                      MoliPageRoute<void>(
                        builder: (_) => const BookSourceManageScreen(),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 40),
                children: [
                  Card(
                    margin: EdgeInsets.zero,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              Container(
                                width: 40,
                                height: 40,
                                decoration: BoxDecoration(
                                  color: semantic.accentSoft,
                                  shape: BoxShape.circle,
                                ),
                                child: Icon(
                                  Icons.link_rounded,
                                  size: 20,
                                  color: semantic.accent,
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Text(
                                  '网络导入',
                                  style: MoliType.serif(
                                    fontSize: 16,
                                    fontWeight: FontWeight.w700,
                                    color: scheme.onSurface,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          Text(
                            '粘贴书源链接导入，也支持直接粘贴书源 JSON。多个链接可以分行填写。',
                            style: MoliType.sans(
                              fontSize: 14,
                              height: 1.6,
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(height: 14),
                          TextField(
                            key: const ValueKey('source-import-url-field'),
                            controller: _controller,
                            autofocus:
                                widget.start == BookSourceImportStart.network,
                            minLines: 3,
                            maxLines: 6,
                            keyboardType: TextInputType.url,
                            decoration: const InputDecoration(
                              hintText: 'https://example.com/book-source.json',
                            ),
                          ),
                          const SizedBox(height: 14),
                          FilledButton.icon(
                            key: const ValueKey('source-import-network'),
                            onPressed: _busy ? null : _importFromNetwork,
                            icon: _busy
                                ? const SizedBox(
                                    width: 18,
                                    height: 18,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Icon(Icons.link_rounded),
                            label: Text(_busy ? '正在导入…' : '从网络导入'),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Card(
                    margin: EdgeInsets.zero,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              Container(
                                width: 40,
                                height: 40,
                                decoration: BoxDecoration(
                                  color: semantic.accentSoft,
                                  shape: BoxShape.circle,
                                ),
                                child: Icon(
                                  Icons.folder_open_rounded,
                                  size: 20,
                                  color: semantic.accent,
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Text(
                                  '本地导入',
                                  style: MoliType.serif(
                                    fontSize: 16,
                                    fontWeight: FontWeight.w700,
                                    color: scheme.onSurface,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 14),
                          OutlinedButton.icon(
                            key: const ValueKey('source-import-local'),
                            onPressed: _busy ? null : _importFromLocal,
                            icon: const Icon(Icons.folder_open_rounded),
                            label: const Text('从本地文件导入'),
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (_error != null) ...[
                    const SizedBox(height: 16),
                    Text(
                      _error!,
                      key: const ValueKey('source-import-error'),
                      textAlign: TextAlign.center,
                      style: MoliType.sans(fontSize: 13.5, color: scheme.error),
                    ),
                  ],
                  if (_message != null) ...[
                    const SizedBox(height: 16),
                    Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: semantic.accentSoft,
                        borderRadius: MoliRadius.mediumBorder,
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.check_circle_outline_rounded,
                            color: semantic.accent,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              _message!,
                              style: MoliType.sans(
                                fontSize: 14,
                                color: scheme.onSurface,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 20),
                  ListenableBuilder(
                    listenable: BookSourceStore.instance,
                    builder: (context, _) {
                      final count = BookSourceStore.instance.all.length;
                      if (count == 0) return const SizedBox.shrink();
                      return Text(
                        '已有 $count 个书源 · 点右上角可管理',
                        textAlign: TextAlign.center,
                        style: MoliType.sans(
                          fontSize: 13,
                          color: scheme.onSurfaceVariant,
                        ),
                      );
                    },
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
