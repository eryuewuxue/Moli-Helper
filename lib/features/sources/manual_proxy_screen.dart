import 'package:flutter/material.dart';

import '../../core/app_theme.dart';
import '../../widgets/floating_button.dart';
import '../../widgets/moli_snackbar.dart';
import 'manual_proxy.dart';
import 'source_http.dart';
import 'source_proxy.dart';

/// 手动代理设置（批次5）：跟随系统 / 强制直连 / 手动 HTTP·SOCKS5。
/// 优先级：书源自带 proxy ＞ 手动设置 ＞ 系统代理 ＞ 直连。
class ManualProxyScreen extends StatefulWidget {
  const ManualProxyScreen({super.key});

  @override
  State<ManualProxyScreen> createState() => _ManualProxyScreenState();
}

class _ManualProxyScreenState extends State<ManualProxyScreen> {
  late ManualProxyConfig _draft = ManualProxyStore.instance.config;
  late final _host = TextEditingController(text: _draft.host);
  late final _port = TextEditingController(
    text: _draft.port == 0 ? '' : '${_draft.port}',
  );
  late final _username = TextEditingController(text: _draft.username);
  late final _password = TextEditingController(text: _draft.password);
  late final _bypass = TextEditingController(text: _draft.nonProxyHosts);
  String? _error;
  bool _saving = false;

  @override
  void dispose() {
    _host.dispose();
    _port.dispose();
    _username.dispose();
    _password.dispose();
    _bypass.dispose();
    super.dispose();
  }

  ManualProxyConfig _collect() => _draft.copyWith(
    host: _host.text.trim(),
    port: int.tryParse(_port.text.trim()) ?? 0,
    username: _username.text.trim(),
    password: _password.text,
    nonProxyHosts: _bypass.text.trim(),
  );

  Future<void> _save() async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    final config = _collect();
    final error = await ManualProxyStore.instance.save(config);
    if (!mounted) return;
    setState(() {
      _saving = false;
      _error = error;
      if (error == null) _draft = config;
    });
    if (error == null) {
      // 状态行与设置页同步为实际生效路由。
      SourceSystemProxy.status.value = SourceHttp.proxyDescription;
      showMoliSnackBar(context, '已生效：${config.description}');
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final semantic = MoliSemanticColors.of(context);
    final manual = _draft.isManual;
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
                        '手动代理',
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
                    key: const ValueKey('manual-proxy-save'),
                    icon: Icons.check_rounded,
                    tooltip: '保存并生效',
                    onPressed: _saving ? null : _save,
                  ),
                ],
              ),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
                children: [
                  Card(
                    margin: EdgeInsets.zero,
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '当前生效',
                            style: MoliType.sans(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(height: 4),
                          ValueListenableBuilder<String>(
                            valueListenable: SourceSystemProxy.status,
                            builder: (context, status, _) => Text(
                              SourceHttp.proxyDescription,
                              key: const ValueKey('manual-proxy-effective'),
                              style: MoliType.serif(
                                fontSize: 17,
                                fontWeight: FontWeight.w700,
                                color: scheme.onSurface,
                              ),
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            '优先级：书源自带代理 ＞ 手动设置 ＞ 系统代理 ＞ 直连。'
                            '内置浏览器仍走系统代理。',
                            style: MoliType.sans(
                              fontSize: 12.5,
                              height: 1.55,
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  _modeCard(context),
                  if (manual) ...[
                    const SizedBox(height: 14),
                    Card(
                      margin: EdgeInsets.zero,
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '代理类型',
                              style: MoliType.sans(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: scheme.onSurface,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Wrap(
                              spacing: 8,
                              children: [
                                ChoiceChip(
                                  key: const ValueKey('manual-proxy-type-http'),
                                  label: const Text('HTTP'),
                                  selected: _draft.type == ManualProxyType.http,
                                  onSelected: (_) => setState(
                                    () => _draft = _draft.copyWith(
                                      type: ManualProxyType.http,
                                    ),
                                  ),
                                ),
                                ChoiceChip(
                                  key: const ValueKey(
                                    'manual-proxy-type-socks5',
                                  ),
                                  label: const Text('SOCKS5'),
                                  selected:
                                      _draft.type == ManualProxyType.socks5,
                                  onSelected: (_) => setState(
                                    () => _draft = _draft.copyWith(
                                      type: ManualProxyType.socks5,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 14),
                            Row(
                              children: [
                                Expanded(
                                  flex: 3,
                                  child: TextField(
                                    key: const ValueKey('manual-proxy-host'),
                                    controller: _host,
                                    decoration: const InputDecoration(
                                      labelText: '主机',
                                      hintText: '127.0.0.1',
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  flex: 2,
                                  child: TextField(
                                    key: const ValueKey('manual-proxy-port'),
                                    controller: _port,
                                    keyboardType: TextInputType.number,
                                    decoration: const InputDecoration(
                                      labelText: '端口',
                                      hintText: '7890',
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            if (_draft.type == ManualProxyType.socks5) ...[
                              const SizedBox(height: 12),
                              TextField(
                                key: const ValueKey('manual-proxy-username'),
                                controller: _username,
                                decoration: const InputDecoration(
                                  labelText: '账号（可选）',
                                ),
                              ),
                              const SizedBox(height: 12),
                              TextField(
                                key: const ValueKey('manual-proxy-password'),
                                controller: _password,
                                obscureText: true,
                                decoration: const InputDecoration(
                                  labelText: '密码（可选）',
                                  helperText: '随设置保存在本机，完整备份会包含它',
                                ),
                              ),
                            ] else
                              Padding(
                                padding: const EdgeInsets.only(top: 10),
                                child: Text(
                                  'HTTP 代理暂不支持账号密码；需要认证请改用 SOCKS5。',
                                  style: MoliType.sans(
                                    fontSize: 12,
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                              ),
                            const SizedBox(height: 12),
                            TextField(
                              key: const ValueKey('manual-proxy-bypass'),
                              controller: _bypass,
                              decoration: const InputDecoration(
                                labelText: '不走代理的主机（可选）',
                                hintText: '*.example.com, localhost',
                                helperText: '逗号或 | 分隔，支持 *. 前缀',
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                  if (_error != null) ...[
                    const SizedBox(height: 14),
                    Text(
                      _error!,
                      key: const ValueKey('manual-proxy-error'),
                      style: MoliType.sans(fontSize: 13.5, color: scheme.error),
                    ),
                  ],
                  const SizedBox(height: 18),
                  FilledButton(
                    key: const ValueKey('manual-proxy-save-button'),
                    onPressed: _saving ? null : _save,
                    child: Text(_saving ? '保存中…' : '保存并生效'),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    '常见填法：Clash/Mihomo 本地混合端口多为 127.0.0.1:7890（HTTP 或 SOCKS5 均可）。'
                    '填错时书源会连接失败，改回「跟随系统」即可恢复。',
                    style: MoliType.sans(
                      fontSize: 12.5,
                      height: 1.55,
                      color: semantic.secondary,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _modeCard(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final semantic = MoliSemanticColors.of(context);
    Widget option(
      ManualProxyMode mode,
      String title,
      String subtitle,
      String keyName,
    ) {
      final selected = _draft.mode == mode;
      return Material(
        color: selected ? semantic.accentSoft : Colors.transparent,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          key: ValueKey(keyName),
          borderRadius: BorderRadius.circular(14),
          onTap: () => setState(() => _draft = _draft.copyWith(mode: mode)),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
            child: Row(
              children: [
                Icon(
                  selected
                      ? Icons.radio_button_checked_rounded
                      : Icons.radio_button_unchecked_rounded,
                  size: 21,
                  color: selected ? semantic.accent : scheme.onSurfaceVariant,
                ),
                const SizedBox(width: 11),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: MoliType.sans(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: scheme.onSurface,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        subtitle,
                        style: MoliType.sans(
                          fontSize: 12.5,
                          height: 1.45,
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
      );
    }

    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: Column(
          children: [
            option(
              ManualProxyMode.system,
              '跟随系统',
              '用 Android 系统 / VPN 暴露的 HTTP 代理（默认）',
              'manual-proxy-mode-system',
            ),
            option(
              ManualProxyMode.manual,
              '手动代理',
              '自己填 HTTP 或 SOCKS5，覆盖系统代理',
              'manual-proxy-mode-manual',
            ),
            option(
              ManualProxyMode.direct,
              '强制直连',
              '忽略系统代理，书源请求直接连接',
              'manual-proxy-mode-direct',
            ),
          ],
        ),
      ),
    );
  }
}
