import 'package:flutter/material.dart';

import '../core/app_theme.dart';
import 'moli_sheet.dart';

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

/// The app-wide colour panel (batch319): HSV picker only; the hex code
/// beside the old→new swatches is itself the editable field (no separate
/// bottom input). Common/recent swatch sections were removed at user
/// request; the shorter panel fits one screen.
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
  void dispose() {
    _hex.dispose();
    super.dispose();
  }

  void _select(Color color, {bool updateText = true}) {
    setState(() {
      _selected = color;
      _hsv = HSVColor.fromColor(color);
      _error = null;
      if (updateText) {
        final hex = moliColorHex(color);
        _hex.value = TextEditingValue(
          text: hex,
          selection: TextSelection.collapsed(offset: hex.length),
        );
      }
    });
    widget.onChanged?.call(color);
  }

  void _applyHex(String value) {
    final color = parseMoliHexColor(value);
    setState(() {
      if (color == null) {
        _error = '六位色值';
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
    return Material(
      color: scheme.surface,
      child: SingleChildScrollView(
        // batch322: same inset as the generic sheet
        // (MoliSpace.sheetInset sides, xl bottom clearance).
        padding: EdgeInsets.fromLTRB(
          MoliSpace.sheetInset,
          MoliSpace.sm,
          MoliSpace.sheetInset,
          MoliSpace.xl + MediaQuery.viewInsetsOf(context).bottom,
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
                // batch319: the displayed hex code itself is the input —
                // tap it to type a new value. No separate bottom field.
                SizedBox(
                  width: 104,
                  child: TextField(
                    key: const ValueKey('moli-color-hex'),
                    controller: _hex,
                    onChanged: _applyHex,
                    textCapitalization: TextCapitalization.characters,
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w600,
                    ),
                    decoration: InputDecoration(
                      isDense: true,
                      filled: false,
                      contentPadding: const EdgeInsets.symmetric(vertical: 6),
                      hintText: '#000000',
                      errorText: _error,
                      errorStyle: const TextStyle(fontSize: 11),
                      border: const UnderlineInputBorder(),
                      enabledBorder: const UnderlineInputBorder(),
                      focusedBorder: const UnderlineInputBorder(),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                key: const ValueKey('moli-color-confirm'),
                onPressed: _error != null
                    ? null
                    : () => Navigator.of(context).pop(_selected),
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
