import 'dart:convert';

import 'package:flutter/material.dart';

import '../data/library_repository.dart';
import 'moli_sheet.dart';

/// Fixed colours offered by every colour panel in the app. They are deliberately
/// a small, familiar set instead of an arbitrary hue wheel.
const moliCommonColors = <({String name, Color color})>[
  (name: '墨黑', color: Color(0xFF111111)),
  (name: '纯白', color: Color(0xFFFFFFFF)),
  (name: '米白', color: Color(0xFFF7F3EA)),
  (name: '羊皮纸', color: Color(0xFFEFE4CF)),
  (name: '雾灰', color: Color(0xFFD9DEE7)),
  (name: '石墨', color: Color(0xFF475569)),
  (name: '黛蓝', color: Color(0xFF2563EB)),
  (name: '深海蓝', color: Color(0xFF1E3A5F)),
  (name: '海盐蓝', color: Color(0xFF5B8DEF)),
  (name: '青黛', color: Color(0xFF2A7F7F)),
  (name: '松绿', color: Color(0xFF2F6F55)),
  (name: '抹茶', color: Color(0xFF8FAF8B)),
  (name: '姜黄', color: Color(0xFFD9A441)),
  (name: '珊瑚', color: Color(0xFFE67E65)),
  (name: '玫瑰', color: Color(0xFFD16A8A)),
  (name: '藕粉', color: Color(0xFFE8C6D1)),
  (name: '紫藤', color: Color(0xFF8B7BC7)),
  (name: '深紫', color: Color(0xFF4C3F75)),
];

String moliColorHex(Color color) {
  final rgb = color.toARGB32() & 0x00FFFFFF;
  return '#${rgb.toRadixString(16).padLeft(6, '0').toUpperCase()}';
}

Color? parseMoliHexColor(String input) {
  var text = input.trim();
  if (text.startsWith('#')) text = text.substring(1);
  if (!RegExp(r'^[0-9a-fA-F]{6}$').hasMatch(text)) return null;
  return Color(0xFF000000 | int.parse(text, radix: 16));
}

/// Recently picked colours are shared by every panel and survive restarts.
class MoliColorStore extends ChangeNotifier {
  MoliColorStore._();
  static final MoliColorStore instance = MoliColorStore._();

  static const _key = 'moli_recent_colors_v1';
  final List<Color> _recent = [];
  LibraryRepository? _repository;
  bool _loaded = false;

  List<Color> get recent => List.unmodifiable(_recent);

  Future<void> load(LibraryRepository repository) async {
    _repository = repository;
    if (_loaded) return;
    _loaded = true;
    try {
      final raw = await repository.getSetting(_key);
      if (raw == null || raw.isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is! List) return;
      _recent
        ..clear()
        ..addAll(
          decoded.whereType<String>().map(parseMoliHexColor).whereType<Color>(),
        );
      notifyListeners();
    } catch (_) {
      // Corrupt recent colours must not block the page that wants a palette.
    }
  }

  Future<void> remember(Color color) async {
    _recent.removeWhere((c) => c.toARGB32() == color.toARGB32());
    _recent.insert(0, color);
    if (_recent.length > 12) _recent.removeRange(12, _recent.length);
    notifyListeners();
    try {
      await _repository?.setSetting(
        _key,
        jsonEncode(_recent.map(moliColorHex).toList()),
      );
    } catch (_) {
      // Keep this session's history even if persistence is unavailable.
    }
  }
}

Future<Color?> showMoliColorPicker(
  BuildContext context, {
  required Color initialColor,
  String title = '选择颜色',
}) {
  return showMoliSheet<Color>(
    context: context,
    builder: (sheetContext) =>
        MoliColorPanel(initialColor: initialColor, title: title),
  );
}

/// The app-wide colour panel: fixed common colours, recent colours, and a hex
/// field. Selecting a swatch previews it; confirming remembers it globally.
class MoliColorPanel extends StatefulWidget {
  const MoliColorPanel({
    super.key,
    required this.initialColor,
    this.title = '选择颜色',
    this.onChanged,
  });

  final Color initialColor;
  final String title;
  final ValueChanged<Color>? onChanged;

  @override
  State<MoliColorPanel> createState() => _MoliColorPanelState();
}

class _MoliColorPanelState extends State<MoliColorPanel> {
  late Color _selected = widget.initialColor;
  late HSVColor _hsv = HSVColor.fromColor(widget.initialColor);
  late final TextEditingController _hex = TextEditingController(
    text: moliColorHex(widget.initialColor),
  );
  String? _error;

  @override
  void initState() {
    super.initState();
    MoliColorStore.instance.addListener(_onStore);
  }

  @override
  void dispose() {
    MoliColorStore.instance.removeListener(_onStore);
    _hex.dispose();
    super.dispose();
  }

  void _onStore() {
    if (mounted) setState(() {});
  }

  void _select(Color color, {bool updateText = true}) {
    setState(() {
      _selected = color;
      _hsv = HSVColor.fromColor(color);
      _error = null;
      if (updateText) _hex.text = moliColorHex(color);
    });
    widget.onChanged?.call(color);
  }

  void _applyHex(String value) {
    final color = parseMoliHexColor(value);
    setState(() {
      if (color == null) {
        _error = '请输入 # 开头的六位色值';
      } else {
        _selected = color;
        _hsv = HSVColor.fromColor(color);
        _error = null;
      }
    });
    if (color != null) widget.onChanged?.call(color);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final recent = MoliColorStore.instance.recent;
    return Material(
      color: scheme.surface,
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          20,
          0,
          20,
          20 + MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    widget.title,
                    style: Theme.of(context).textTheme.titleLarge
                        ?.copyWith(fontWeight: FontWeight.w700),
                  ),
                ),
                Container(
                  key: const ValueKey('moli-color-preview'),
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: _selected,
                    shape: BoxShape.circle,
                    border: Border.all(color: scheme.outlineVariant),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            _HsvPicker(hsv: _hsv, onChanged: (hsv) => _select(hsv.toColor())),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(child: _CompareSwatch(color: widget.initialColor)),
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 10),
                  child: Icon(Icons.arrow_forward, size: 20),
                ),
                Expanded(child: _CompareSwatch(color: _selected)),
                const SizedBox(width: 12),
                Text(
                  moliColorHex(_selected),
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 18),
            const Text('常用'),
            const SizedBox(height: 8),
            Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                for (final entry in moliCommonColors)
                  _ColorSwatch(
                    color: entry.color,
                    label: entry.name,
                    selected: entry.color.toARGB32() == _selected.toARGB32(),
                    onTap: () => _select(entry.color),
                  ),
              ],
            ),
            if (recent.isNotEmpty) ...[
              const SizedBox(height: 18),
              const Text('最近'),
              const SizedBox(height: 8),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  for (final color in recent)
                    _RecentSwatch(
                      color: color,
                      selected: color.toARGB32() == _selected.toARGB32(),
                      onTap: () => _select(color),
                    ),
                ],
              ),
            ],
            const SizedBox(height: 18),
            TextField(
              key: const ValueKey('moli-color-hex'),
              controller: _hex,
              onChanged: _applyHex,
              textCapitalization: TextCapitalization.characters,
              decoration: InputDecoration(
                labelText: '自定义色值',
                hintText: '#000000',
                errorText: _error,
                border: const OutlineInputBorder(),
                prefixIcon: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Container(
                    decoration: BoxDecoration(
                      color: _selected,
                      shape: BoxShape.circle,
                      border: Border.all(color: scheme.outlineVariant),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 16),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                key: const ValueKey('moli-color-confirm'),
                onPressed: _error != null
                    ? null
                    : () async {
                        await MoliColorStore.instance.remember(_selected);
                        if (context.mounted)
                          Navigator.of(context).pop(_selected);
                      },
                child: const Text('使用此颜色'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CompareSwatch extends StatelessWidget {
  const _CompareSwatch({required this.color});
  final Color color;
  @override
  Widget build(BuildContext context) => Container(
    height: 44,
    decoration: BoxDecoration(
      color: color,
      border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
    ),
  );
}

/// HSV picker (batch314): saturation/value square + hue bar, drag or tap.
class _HsvPicker extends StatelessWidget {
  const _HsvPicker({required this.hsv, required this.onChanged});
  final HSVColor hsv;
  final ValueChanged<HSVColor> onChanged;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 210,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                void update(Offset pos) {
                  final sat = (pos.dx / constraints.maxWidth).clamp(0.0, 1.0);
                  final val =
                      1 - (pos.dy / constraints.maxHeight).clamp(0.0, 1.0);
                  onChanged(hsv.withSaturation(sat).withValue(val));
                }

                return GestureDetector(
                  key: const ValueKey('moli-hsv-square'),
                  onTapDown: (d) => update(d.localPosition),
                  onPanStart: (d) => update(d.localPosition),
                  onPanUpdate: (d) => update(d.localPosition),
                  child: Stack(
                    children: [
                      Positioned.fill(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              colors: [
                                Colors.white,
                                HSVColor.fromAHSV(1, hsv.hue, 1, 1).toColor(),
                              ],
                            ),
                          ),
                        ),
                      ),
                      const Positioned.fill(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [Colors.transparent, Colors.black],
                            ),
                          ),
                        ),
                      ),
                      Positioned(
                        left: hsv.saturation * constraints.maxWidth - 11,
                        top: (1 - hsv.value) * constraints.maxHeight - 11,
                        child: Container(
                          width: 22,
                          height: 22,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            border: Border.all(color: Colors.white, width: 2),
                            boxShadow: const [
                              BoxShadow(color: Colors.black54, blurRadius: 3),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
          const SizedBox(width: 14),
          SizedBox(
            width: 36,
            child: LayoutBuilder(
              builder: (context, constraints) {
                void update(Offset pos) {
                  final t = (pos.dy / constraints.maxHeight).clamp(0.0, 1.0);
                  onChanged(hsv.withHue(t * 360 % 360));
                }

                return GestureDetector(
                  key: const ValueKey('moli-hue-bar'),
                  onTapDown: (d) => update(d.localPosition),
                  onPanStart: (d) => update(d.localPosition),
                  onPanUpdate: (d) => update(d.localPosition),
                  child: Stack(
                    children: [
                      const Positioned.fill(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [
                                Color(0xFFFF0000),
                                Color(0xFFFF00FF),
                                Color(0xFF0000FF),
                                Color(0xFF00FFFF),
                                Color(0xFF00FF00),
                                Color(0xFFFFFF00),
                                Color(0xFFFF0000),
                              ],
                            ),
                          ),
                        ),
                      ),
                      Positioned(
                        left: -3,
                        right: -3,
                        top: hsv.hue / 360 * constraints.maxHeight - 5,
                        child: Container(
                          height: 10,
                          decoration: BoxDecoration(
                            border: Border.all(color: Colors.black87, width: 2),
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _ColorSwatch extends StatelessWidget {
  const _ColorSwatch({
    required this.color,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final Color color;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final outline = Theme.of(context).colorScheme.outline;
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: InkWell(
        key: ValueKey('moli-color-$label'),
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: SizedBox(
          width: 52,
          child: Column(
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: color,
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: selected ? outline : Colors.black12,
                    width: selected ? 2.5 : 1,
                  ),
                ),
                child: selected
                    ? Icon(
                        Icons.check,
                        size: 18,
                        color:
                            ThemeData.estimateBrightnessForColor(color) ==
                                Brightness.light
                            ? Colors.black
                            : Colors.white,
                      )
                    : null,
              ),
              const SizedBox(height: 3),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.fade,
                softWrap: false,
                style: const TextStyle(fontSize: 11),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _RecentSwatch extends StatelessWidget {
  const _RecentSwatch({
    required this.color,
    required this.selected,
    required this.onTap,
  });
  final Color color;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final outline = Theme.of(context).colorScheme.outline;
    return Semantics(
      button: true,
      selected: selected,
      label: '最近 ${moliColorHex(color)}',
      child: InkWell(
        key: ValueKey('moli-recent-${moliColorHex(color)}'),
        onTap: onTap,
        customBorder: const CircleBorder(),
        child: Container(
          width: 36,
          height: 36,
          decoration: BoxDecoration(
            color: color,
            shape: BoxShape.circle,
            border: Border.all(
              color: selected ? outline : Colors.black12,
              width: selected ? 2.5 : 1,
            ),
          ),
          child: selected
              ? Icon(
                  Icons.check,
                  size: 18,
                  color:
                      ThemeData.estimateBrightnessForColor(color) ==
                          Brightness.light
                      ? Colors.black
                      : Colors.white,
                )
              : null,
        ),
      ),
    );
  }
}
