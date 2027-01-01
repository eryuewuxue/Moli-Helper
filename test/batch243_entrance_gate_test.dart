import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/widgets/moli_page_route.dart';

class _Probe extends StatefulWidget {
  const _Probe({super.key, required this.gate});
  final EntranceRebuildGate gate;
  @override
  State<_Probe> createState() => _ProbeState();
}

class _ProbeState extends State<_Probe> {
  int value = 0;
  void rebuild() {
    if (mounted) setState(() {});
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    widget.gate.arm(context, rebuild);
  }

  @override
  Widget build(BuildContext context) => Scaffold(body: Text('$value'));
}

void main() {
  testWidgets('batch243 转场期只存不重建，落定统一刷一次', (tester) async {
    final gate = EntranceRebuildGate();
    final probeKey = GlobalKey<_ProbeState>();
    final controller = AnimationController(
      vsync: tester,
      duration: const Duration(milliseconds: 250),
    );
    addTearDown(controller.dispose);
    gate.armWithAnimation(controller, () => probeKey.currentState?.rebuild());
    await tester.pumpWidget(
      MaterialApp(
        home: _Probe(key: probeKey, gate: gate),
      ),
    );
    expect(gate.settled, isFalse);
    // 晚到数据多次到达：只存字段，不上屏。
    for (var i = 1; i <= 3; i++) {
      probeKey.currentState!.value = i;
      gate.request(() => probeKey.currentState?.rebuild());
    }
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('0'), findsOneWidget);
    expect(find.text('3'), findsNothing);
    // 转场落定：统一重建，最新数据上屏。
    controller.forward();
    await tester.pumpAndSettle();
    expect(gate.settled, isTrue);
    expect(find.text('3'), findsOneWidget);
    // 落定后照常立即重建。
    probeKey.currentState!.value = 4;
    gate.request(() => probeKey.currentState?.rebuild());
    await tester.pump();
    expect(find.text('4'), findsOneWidget);
  });

  testWidgets('batch243 无转场根页立即放行', (tester) async {
    final gate = EntranceRebuildGate();
    await tester.pumpWidget(MaterialApp(home: _Probe(gate: gate)));
    expect(gate.settled, isTrue);
  });

  test('batch243 七处接入点都在', () {
    String read(String path) => File(path).readAsStringSync();
    final screens = read('lib/features/extensions/extension_screens.dart');
    // 扩展+ / 分组 / 管理三处。
    expect('EntranceRebuildGate()'.allMatches(screens).length, 3);
    for (final path in [
      'lib/features/library/browse_history_screen.dart',
      'lib/features/library/cache_manage_screen.dart',
      'lib/features/reader/audio_player_screen.dart',
      'lib/features/reader/change_source.dart',
      'lib/features/extensions/extension_terminal_page.dart',
    ]) {
      expect(
        read(path),
        contains('_entranceGate.request(_rebuild)'),
        reason: path,
      );
    }
    // 编辑源码转场期不建编辑框。
    expect(
      read('lib/features/extensions/extension_terminal_page.dart'),
      contains('if (!_entranceGate.settled)'),
    );
  });
}
