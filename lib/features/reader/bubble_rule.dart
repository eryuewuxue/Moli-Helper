import 'dart:convert';
import 'dart:math' as math;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/app_theme.dart';
import '../../core/picker_filters.dart';
import '../../data/library_repository.dart';
import '../../widgets/export_text.dart' show saveTextFile;
import '../../widgets/floating_button.dart';
import '../../widgets/moli_dialog.dart';
import '../../widgets/moli_floating_page.dart';
import '../../widgets/moli_sheet.dart';
import '../../widgets/moli_snackbar.dart';
import '../../widgets/moli_spinner.dart';
import '../extensions/extension_export.dart';

/// 气泡规则（batch178）：设置里默认开启，权限高于扩展气泡。
/// 开启时强制用软件当前气泡规则渲染段评气泡（不管扩展声明
/// 什么 style）；关闭后用扩展自己的气泡样式。
/// 默认规则就是用户给的 SVG：左侧尖角气泡、数量在里面。
/// JS 表现：
/// ```js
/// export default {
///   name: "默认气泡",
///   enabled: true,
///   svg: `<svg xmlns="http://www.w3.org/2000/svg" viewBox="5 14 45 36">
///     <path d="M44 48 Q48 48 48 44 L48 20 Q48 16 44 16 L20 16
///       Q16 16 16 20 L16 24 S16 28 10 30 Q6 32 10 34 Q16 36
///       16 38 L16 44 Q16 48 20 48 Z"
///       fill="none" stroke="#666666" stroke-width="0.7"/>
///   </svg>`,
///   stroke: "#666666",
///   textColor: "#666666",
///   fill: "none",
///   textX: 0.6,
///   textY: 0.5,
/// };
/// ```
class BubbleRule {
  const BubbleRule({
    required this.id,
    required this.name,
    required this.svg,
    this.stroke = '#666666',
    this.textColor = '#666666',
    this.fill = 'none',
    this.textX = 0.6,
    this.textY = 0.5,
  });

  final String id;
  final String name;
  final String svg;
  final String stroke;
  final String textColor;
  final String fill;

  /// 数量中心在气泡盒里的比例位置（0..1）。
  final double textX;
  final double textY;

  static const defaultSvg =
      '<svg xmlns="http://www.w3.org/2000/svg" viewBox="5 14 45 36" '
      'width="180" height="144">\n'
      '  <path d="M44 48 Q48 48 48 44 L48 20 Q48 16 44 16 L20 16 '
      'Q16 16 16 20 L16 24 S16 28 10 30 Q6 32 10 34 Q16 36 16 38 '
      'L16 44 Q16 48 20 48 Z"\n'
      '        fill="none" stroke="#666666" stroke-width="0.7"/>\n'
      '</svg>';

  static const defaultRule = BubbleRule(
    id: 'default-bubble',
    name: '默认气泡',
    svg: defaultSvg,
  );

  String toJsRule() =>
      'export default {\n'
      '  name: ${jsonEncode(name)},\n'
      '  enabled: true,\n'
      '  svg: `${svg.replaceAll(r'\', r'\\').replaceAll('`', r'\`')}`,\n'
      '  stroke: ${jsonEncode(stroke)},\n'
      '  textColor: ${jsonEncode(textColor)},\n'
      '  fill: ${jsonEncode(fill)},\n'
      '  textX: $textX,\n'
      '  textY: $textY,\n'
      '};\n';

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'svg': svg,
    'stroke': stroke,
    'textColor': textColor,
    'fill': fill,
    'textX': textX,
    'textY': textY,
  };

  static BubbleRule? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final svg = '${raw['svg'] ?? ''}'.trim();
    if (!svg.contains('<svg') || !svg.contains('<path')) return null;
    final name = '${raw['name'] ?? ''}'.trim();
    double frac(Object? v, double fallback) {
      final n = v is num ? v.toDouble() : double.tryParse('${v ?? ''}');
      return (n == null || !n.isFinite) ? fallback : n.clamp(0.0, 1.0);
    }

    String color(Object? v, String fallback) {
      final s = '${v ?? ''}'.trim();
      return s.isEmpty ? fallback : s;
    }

    return BubbleRule(
      id: '${raw['id'] ?? ''}'.trim().isEmpty
          ? 'bubble-${svg.hashCode}'
          : '${raw['id']}',
      name: name.isEmpty ? '气泡' : name,
      svg: svg,
      stroke: color(raw['stroke'], '#666666'),
      textColor: color(raw['textColor'] ?? raw['color'], '#666666'),
      fill: color(raw['fill'], 'none'),
      textX: frac(raw['textX'], 0.6),
      textY: frac(raw['textY'], 0.5),
    );
  }
}

/// 当前生效配置：开关 + 选中的规则。阅读器分页读这里。
class BubbleRuleConfig {
  const BubbleRuleConfig({
    this.enabled = true,
    this.activeId = 'default-bubble',
    this.rules = const [BubbleRule.defaultRule],
  });

  /// 默认开启：强制软件气泡，压过扩展 style。
  final bool enabled;
  final String activeId;
  final List<BubbleRule> rules;

  BubbleRule get active =>
      rules.where((r) => r.id == activeId).firstOrNull ??
      (rules.isEmpty ? BubbleRule.defaultRule : rules.first);

  String get signature =>
      'bubble:${enabled ? 1 : 0}:${active.id}:${active.svg.hashCode}:'
      '${active.stroke}:${active.textColor}:${active.fill}:'
      '${active.textX}:${active.textY}';

  BubbleRuleConfig copyWith({
    bool? enabled,
    String? activeId,
    List<BubbleRule>? rules,
  }) => BubbleRuleConfig(
    enabled: enabled ?? this.enabled,
    activeId: activeId ?? this.activeId,
    rules: rules ?? this.rules,
  );

  Map<String, Object?> toJson() => {
    'enabled': enabled,
    'activeId': activeId,
    'rules': [for (final r in rules) r.toJson()],
  };

  static BubbleRuleConfig fromJson(Object? raw) {
    if (raw is! Map) return const BubbleRuleConfig();
    final rules = <BubbleRule>[
      if (raw['rules'] is List)
        for (final item in raw['rules'] as List) ?BubbleRule.fromJson(item),
    ];
    return BubbleRuleConfig(
      enabled: raw['enabled'] != false,
      activeId: '${raw['activeId'] ?? 'default-bubble'}',
      rules: rules.isEmpty ? const [BubbleRule.defaultRule] : rules,
    );
  }
}

const bubbleRulesSettingKey = 'bubble_rules_v1';

/// 全局当前配置（设置页改、阅读器读；启动/进阅读器时加载）。
final bubbleRuleConfig = ValueNotifier<BubbleRuleConfig>(
  const BubbleRuleConfig(),
);

Future<BubbleRuleConfig> loadBubbleRuleConfig(
  LibraryRepository repository,
) async {
  final raw = await repository.getSetting(bubbleRulesSettingKey);
  var config = const BubbleRuleConfig();
  if (raw != null && raw.isNotEmpty) {
    try {
      config = BubbleRuleConfig.fromJson(jsonDecode(raw));
    } catch (_) {}
  }
  bubbleRuleConfig.value = config;
  return config;
}

Future<void> saveBubbleRuleConfig(
  LibraryRepository repository,
  BubbleRuleConfig config,
) async {
  bubbleRuleConfig.value = config;
  await repository.setSetting(
    bubbleRulesSettingKey,
    jsonEncode(config.toJson()),
  );
}

/// 解析气泡规则导入：JS（export default/const config）、JSON、
/// 或直接粘贴一段 svg。失败带真实原因。
BubbleRule parseBubbleRuleImport(String raw) {
  final text = raw.replaceFirst('\uFEFF', '').trim();
  if (text.isEmpty) throw const FormatException('没有粘贴内容');
  BubbleRule finish(BubbleRule rule) {
    if (parseSvgBubble(rule.svg) == null) {
      throw const FormatException('SVG 里没有可画的 path');
    }
    return BubbleRule(
      id: 'bubble-${DateTime.now().microsecondsSinceEpoch}-${rule.name.hashCode}',
      name: rule.name,
      svg: rule.svg,
      stroke: rule.stroke,
      textColor: rule.textColor,
      fill: rule.fill,
      textX: rule.textX,
      textY: rule.textY,
    );
  }

  if (text.startsWith('<svg')) {
    return finish(BubbleRule(id: 'x', name: '气泡', svg: text));
  }
  final Object? decoded;
  try {
    decoded = jsonDecode(jsConfigToJson(text));
  } catch (e) {
    if (e is FormatException && e.message.contains('JS 配置')) rethrow;
    throw FormatException('不是有效 JS/JSON 气泡规则：$e');
  }
  final rule = BubbleRule.fromJson(decoded);
  if (rule == null) throw const FormatException('缺 svg 字段');
  return finish(rule);
}

/// SVG 气泡解析结果：viewBox + path + 描边/填充。
class SvgBubbleShape {
  const SvgBubbleShape({
    required this.viewBox,
    required this.pathData,
    this.stroke,
    this.fill,
    this.strokeWidth,
  });
  final Rect viewBox;
  final String pathData;
  final String? stroke;
  final String? fill;
  final double? strokeWidth;
}

SvgBubbleShape? parseSvgBubble(String svg) {
  final pathMatch = RegExp(r'<path[^>]*\bd="([^"]+)"([^>]*)>').firstMatch(svg);
  if (pathMatch == null) return null;
  final attrs = '${pathMatch.group(0)}';
  String? attr(String name) =>
      RegExp('$name="([^"]*)"').firstMatch(attrs)?.group(1);
  var viewBox = const Rect.fromLTWH(0, 0, 100, 100);
  final vb = RegExp(r'viewBox="([\d.\-\s,]+)"').firstMatch(svg)?.group(1);
  if (vb != null) {
    final nums = vb
        .trim()
        .split(RegExp(r'[\s,]+'))
        .map(double.tryParse)
        .whereType<double>()
        .toList();
    if (nums.length == 4 && nums[2] > 0 && nums[3] > 0) {
      viewBox = Rect.fromLTWH(nums[0], nums[1], nums[2], nums[3]);
    }
  }
  return SvgBubbleShape(
    viewBox: viewBox,
    pathData: pathMatch.group(1)!,
    stroke: attr('stroke'),
    fill: attr('fill'),
    strokeWidth: double.tryParse(attr('stroke-width') ?? ''),
  );
}

Color? parseBubbleColor(String? raw) {
  final s = (raw ?? '').trim().toLowerCase();
  if (s.isEmpty || s == 'none' || s == 'transparent') return null;
  final hex = RegExp(r'^#([0-9a-f]{3}|[0-9a-f]{6}|[0-9a-f]{8})$')
      .firstMatch(s)
      ?.group(1);
  if (hex != null) {
    if (hex.length == 3) {
      final r = hex[0], g = hex[1], b = hex[2];
      return Color(int.parse('ff$r$r$g$g$b$b', radix: 16));
    }
    if (hex.length == 6) return Color(int.parse('ff$hex', radix: 16));
    return Color(int.parse(hex, radix: 16));
  }
  return switch (s) {
    'black' => Colors.black,
    'white' => Colors.white,
    'gray' || 'grey' => Colors.grey,
    'red' => Colors.red,
    'blue' => Colors.blue,
    'green' => Colors.green,
    _ => null,
  };
}

/// 九宫格拉伸映射（batch179）：气泡为容纳数量变宽时，
/// 只拉长中间直边，左右尖角/圆角按等比缩放不变形；
/// 整图非等比缩放会把尖角和圆角一起横向拉扁（真机反馈）。
/// 两端各 1/3 为固定区，中间 1/3 吸收多出的长度。
double _bubbleAxis(
  double value,
  double start,
  double length,
  double outLength,
  double scale,
) {
  final edge = length / 3;
  final rel = value - start;
  final edgeOut = edge * scale;
  if (rel <= edge) return rel * scale;
  if (rel >= length - edge) return outLength - (length - rel) * scale;
  final midOut = math.max(0.0, outLength - edgeOut * 2);
  return edgeOut + (rel - edge) / edge * midOut;
}

/// SVG 坐标 → 气泡盒坐标（九宫格拉伸，等比基准取短边）。
Offset svgBubblePoint(SvgBubbleShape shape, Size size, Offset point) {
  final vb = shape.viewBox;
  final scale = math.min(size.width / vb.width, size.height / vb.height);
  return Offset(
    _bubbleAxis(point.dx, vb.left, vb.width, size.width, scale),
    _bubbleAxis(point.dy, vb.top, vb.height, size.height, scale),
  );
}

/// 数量中心：按规则 textX/textY 在原图中的位置推 body 两边，
/// 变宽后取映射后两边的中点，数量始终居 body 中心，
/// 不随中间拉伸段漂移。
Offset bubbleTextCenter(SvgBubbleShape shape, Size size, BubbleRule rule) {
  final vb = shape.viewBox;
  final cx = vb.left + rule.textX * vb.width;
  final cy = vb.top + rule.textY * vb.height;
  final left = svgBubblePoint(shape, size, Offset(2 * cx - vb.right, cy)).dx;
  final right = svgBubblePoint(shape, size, Offset(vb.right, cy)).dx;
  final top = svgBubblePoint(shape, size, Offset(cx, 2 * cy - vb.bottom)).dy;
  final bottom = svgBubblePoint(shape, size, Offset(cx, vb.bottom)).dy;
  return Offset((left + right) / 2, (top + bottom) / 2);
}

/// SVG path（M/L/H/V/Q/S/C/Z，绝对+相对）→ Flutter Path，
/// 九宫格拉伸进 [size]（尖角/圆角不变形，只拉长直边）。
Path svgPathToFlutter(SvgBubbleShape shape, Size size) {
  Offset p(double x, double y) => svgBubblePoint(shape, size, Offset(x, y));
  final tokens = RegExp(r'[MLHVQSCZmlhvqscz]|-?\d*\.?\d+(?:e[-+]?\d+)?')
      .allMatches(shape.pathData)
      .map((m) => m.group(0)!)
      .toList();
  final path = Path();
  var i = 0;
  var cmd = '';
  var cx = 0.0, cy = 0.0; // 当前点（SVG 坐标）
  var sx = 0.0, sy = 0.0; // 子路径起点
  double? pcx, pcy; // 上一曲线控制点（S 反射用）
  bool isCmd(String t) => RegExp(r'^[A-Za-z]$').hasMatch(t);
  double num() => i < tokens.length ? double.parse(tokens[i++]) : 0;
  bool hasNum() => i < tokens.length && !isCmd(tokens[i]);

  while (i < tokens.length) {
    if (isCmd(tokens[i])) cmd = tokens[i++];
    final rel = cmd == cmd.toLowerCase();
    switch (cmd.toUpperCase()) {
      case 'Z':
        path.close();
        cx = sx;
        cy = sy;
        pcx = pcy = null;
        cmd = '';
      case 'M':
        var first = true;
        while (hasNum()) {
          var x = num(), y = num();
          if (rel) {
            x += cx;
            y += cy;
          }
          if (first) {
            path.moveTo(p(x, y).dx, p(x, y).dy);
            sx = x;
            sy = y;
            first = false;
          } else {
            path.lineTo(p(x, y).dx, p(x, y).dy);
          }
          cx = x;
          cy = y;
        }
        pcx = pcy = null;
      case 'L':
        while (hasNum()) {
          var x = num(), y = num();
          if (rel) {
            x += cx;
            y += cy;
          }
          path.lineTo(p(x, y).dx, p(x, y).dy);
          cx = x;
          cy = y;
        }
        pcx = pcy = null;
      case 'H':
        while (hasNum()) {
          var x = num();
          if (rel) x += cx;
          path.lineTo(p(x, cy).dx, p(x, cy).dy);
          cx = x;
        }
        pcx = pcy = null;
      case 'V':
        while (hasNum()) {
          var y = num();
          if (rel) y += cy;
          path.lineTo(p(cx, y).dx, p(cx, y).dy);
          cy = y;
        }
        pcx = pcy = null;
      case 'Q':
        while (hasNum()) {
          var x1 = num(), y1 = num(), x = num(), y = num();
          if (rel) {
            x1 += cx;
            y1 += cy;
            x += cx;
            y += cy;
          }
          path.quadraticBezierTo(
            p(x1, y1).dx,
            p(x1, y1).dy,
            p(x, y).dx,
            p(x, y).dy,
          );
          pcx = x1;
          pcy = y1;
          cx = x;
          cy = y;
        }
      case 'S':
        while (hasNum()) {
          var x2 = num(), y2 = num(), x = num(), y = num();
          if (rel) {
            x2 += cx;
            y2 += cy;
            x += cx;
            y += cy;
          }
          final x1 = pcx == null ? cx : 2 * cx - pcx;
          final y1 = pcy == null ? cy : 2 * cy - pcy;
          path.cubicTo(
            p(x1, y1).dx,
            p(x1, y1).dy,
            p(x2, y2).dx,
            p(x2, y2).dy,
            p(x, y).dx,
            p(x, y).dy,
          );
          pcx = x2;
          pcy = y2;
          cx = x;
          cy = y;
        }
      case 'C':
        while (hasNum()) {
          var x1 = num(), y1 = num(), x2 = num(), y2 = num();
          var x = num(), y = num();
          if (rel) {
            x1 += cx;
            y1 += cy;
            x2 += cx;
            y2 += cy;
            x += cx;
            y += cy;
          }
          path.cubicTo(
            p(x1, y1).dx,
            p(x1, y1).dy,
            p(x2, y2).dx,
            p(x2, y2).dy,
            p(x, y).dx,
            p(x, y).dy,
          );
          pcx = x2;
          pcy = y2;
          cx = x;
          cy = y;
        }
      default:
        i++;
    }
  }
  return path;
}

/// 气泡固定大小（batch179 用户定版）：只随正文字号缩放，
/// 不随数量位数变长；数量在里面。整体再小一档，
/// 宽高保持原比例（原 1.85em × 1.30em）。
Size paragraphCommentBubbleSize(double em) => Size(em * 1.67, em * 1.17);

/// 气泡尖角与前字的间距（batch291）：旧版靠正文里插入的
/// ASCII 空格撑开，19 号字时空格约 4.8dp + 字距 0.25，
/// 尖角距前字约 5.7dp、气泡主体更远，看起来脱节。
/// 现在分页时吃掉那个空格，换成显式小间距。
/// batch306 收紧到 0.06em 夹 0.8–1.5dp 后真机仍嫌远。
/// batch307 按气泡盒内尖角的实际透明内边反推槽内间距：
/// 默认气泡 em 约 15.6 时尖角中心线内边约 1.52dp、描边
/// 半宽 0.5dp，尖角墨迹内边约 1.02dp。槽内间距因此可为
/// 负数，只吃掉透明内边，不压前字墨迹：标点后约 -1.10dp
/// （306 为 +0.94dp，左移约 2.03dp；尖角墨迹约到标点
/// 占位右缘），汉字后约 -0.32dp（左移约 1.25dp，
/// 尖角墨迹距前字占位右缘约 0.70dp）。自定义气泡按其
/// SVG 实际左界同样反推。
final _paragraphCommentBubbleGapCache = <String, double>{};

double paragraphCommentBubbleGap(
  double em, {
  String? precedingChar,
  BubbleRule rule = BubbleRule.defaultRule,
}) {
  const closingPunctuation = '。！？!?；;：:、，,．.…·—～~）)]】》〉」』”’"\'%％';
  final afterPunctuation =
      precedingChar != null && closingPunctuation.contains(precedingChar);
  final key =
      '${rule.svg.hashCode}:${em.toStringAsFixed(2)}:'
      '${afterPunctuation ? 1 : 0}';
  final cached = _paragraphCommentBubbleGapCache[key];
  if (cached != null) return cached;

  final size = paragraphCommentBubbleSize(em);
  final shape =
      parseSvgBubble(rule.svg) ?? parseSvgBubble(BubbleRule.defaultSvg)!;
  // Path.getBounds() 会把贝塞尔控制点算进左界（默认气泡
  // 控制点比实际尖角再左约 1dp），沿路径采样取真实左界。
  var pathLeft = double.infinity;
  for (final metric in svgPathToFlutter(shape, size).computeMetrics()) {
    final steps = math.max(32, metric.length.ceil());
    for (var i = 0; i <= steps; i++) {
      final tangent = metric.getTangentForOffset(metric.length * i / steps);
      if (tangent != null) {
        pathLeft = math.min(pathLeft, tangent.position.dx);
      }
    }
  }
  if (!pathLeft.isFinite) pathLeft = 0;
  final scale = math.min(
    size.width / shape.viewBox.width,
    size.height / shape.viewBox.height,
  );
  final strokeWidth = math.max(1.0, (shape.strokeWidth ?? 0.7) * scale);
  final tipInkInset = pathLeft - strokeWidth / 2;
  // 目标是尖角墨迹相对前字占位右缘的位置。标点字形右侧
  // 自带留白，可略进占位；普通字保留约 0.045em 空隙。
  final desiredTipOffset = afterPunctuation ? -0.005 * em : 0.045 * em;
  final gap = (desiredTipOffset - tipInkInset).clamp(-1.6, 1.2).toDouble();
  if (_paragraphCommentBubbleGapCache.length >= 32) {
    _paragraphCommentBubbleGapCache.clear();
  }
  _paragraphCommentBubbleGapCache[key] = gap;
  return gap;
}

/// 气泡在行内的占位槽：间距 + 气泡本体。分页占位与
/// 点击区都按槽算，换行时整槽一起走，不拆开。batch307
/// 间距可为负数（吃掉气泡盒内透明内边），槽宽随之减小。
Size paragraphCommentBubbleSlotSize(
  double em, {
  required bool withGap,
  double? gap,
}) {
  final bubble = paragraphCommentBubbleSize(em);
  return Size(
    bubble.width + (withGap ? (gap ?? paragraphCommentBubbleGap(em)) : 0),
    bubble.height,
  );
}

/// 气泡数量字号（batch285 按位数自适应）：旧版一刀切高×0.36
/// 按最宽的 999+ 保守定，1–2 位数也跟着小（正文 19 时只有
/// 8dp）。气泡尺寸不变，位数越少字越大：1 位高×0.62、
/// 2 位×0.56、3 位×0.50、999+×0.46；painter 再按 body
/// 可用宽兜底收缩，任何字体下都不超出。
double paragraphCommentBubbleFontSize(Size size, [String label = '999+']) {
  final factor = switch (label.length) {
    <= 1 => 0.62,
    2 => 0.56,
    3 => 0.50,
    _ => 0.46,
  };
  return size.height * factor;
}

/// 数量文字可用宽占气泡宽的比例（batch285）：默认气泡 body
/// 实际可用约 74%（尖角在左侧 body 外，body 左右边映射后
/// 约在总宽 21%–96%、数量中心约 59%），旧上限 64% 留白
/// 过多；68% 两侧各留约 1dp 不贴边，尖角区不侵入。
const paragraphCommentBubbleMaxTextWidthFactor = 0.68;

/// 气泡数量显示（batch179 用户定版）：超过 999 显示 999+，
/// 1.8万/2843 都显示 999+；999 及以下原样。
String paragraphCommentBubbleLabel(String count) {
  final raw = count.trim().replaceAll(',', '');
  final wan = RegExp(r'^([\d.]+)万$').firstMatch(raw);
  final value = wan != null
      ? (double.tryParse(wan.group(1)!) ?? 0) * 10000
      : double.tryParse(raw);
  if (value != null && value > 999) return '999+';
  return raw;
}

/// 段评气泡：按规则 SVG 画轮廓，数量在里面。
class ParagraphCommentBubble extends StatelessWidget {
  const ParagraphCommentBubble({
    super.key,
    required this.count,
    required this.style,
    required this.size,
    this.rule = BubbleRule.defaultRule,
  });

  final String count;
  final TextStyle style;
  final Size size;
  final BubbleRule rule;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size.width,
      height: size.height,
      child: CustomPaint(
        painter: _BubblePainter(count: count, style: style, rule: rule),
      ),
    );
  }
}

class _BubblePainter extends CustomPainter {
  const _BubblePainter({
    required this.count,
    required this.style,
    required this.rule,
  });

  final String count;
  final TextStyle style;
  final BubbleRule rule;

  @override
  void paint(Canvas canvas, Size size) {
    final shape =
        parseSvgBubble(rule.svg) ?? parseSvgBubble(BubbleRule.defaultSvg)!;
    final path = svgPathToFlutter(shape, size);
    final fill = parseBubbleColor(rule.fill) ?? parseBubbleColor(shape.fill);
    if (fill != null) {
      canvas.drawPath(path, Paint()..color = fill);
    }
    final stroke =
        parseBubbleColor(rule.stroke) ??
        parseBubbleColor(shape.stroke) ??
        const Color(0xFF666666);
    // stroke-width 按 viewBox 比例换算，保底可见。
    final scale = math.min(
      size.width / shape.viewBox.width,
      size.height / shape.viewBox.height,
    );
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = math.max(1.0, (shape.strokeWidth ?? 0.7) * scale)
        ..color = stroke,
    );
    final textColor = parseBubbleColor(rule.textColor) ?? stroke;
    // batch285：按位数分档字号 + 等宽数字 + 适度加粗；
    // 字距清零（正文 runStyle 带阅读器字距会把数量撑宽）。
    // 再按 body 可用宽兜底收缩，任何字体下都不超出气泡。
    final label = paragraphCommentBubbleLabel(count);
    TextPainter layoutLabel(double fontSize) => TextPainter(
      text: TextSpan(
        text: label,
        style: style.copyWith(
          color: textColor,
          decoration: TextDecoration.none,
          height: 1,
          fontSize: fontSize,
          fontWeight: FontWeight.w600,
          letterSpacing: 0,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
      textDirection: TextDirection.ltr,
      textScaler: TextScaler.noScaling,
    )..layout();
    var fontSize = paragraphCommentBubbleFontSize(size, label);
    var textPainter = layoutLabel(fontSize);
    final maxTextWidth = size.width * paragraphCommentBubbleMaxTextWidthFactor;
    if (textPainter.width > maxTextWidth && textPainter.width > 0) {
      fontSize *= maxTextWidth / textPainter.width;
      textPainter.dispose();
      textPainter = layoutLabel(fontSize);
    }
    final center = bubbleTextCenter(shape, size, rule);
    textPainter.paint(
      canvas,
      Offset(
        center.dx - textPainter.width / 2,
        center.dy - textPainter.height / 2,
      ),
    );
    textPainter.dispose();
  }

  @override
  bool shouldRepaint(_BubblePainter old) =>
      old.count != count || old.style != style || old.rule != rule;
}

/// 设置「气泡规则」管理页：布局同直链/字典规则页。
/// 顶部开关默认开启（强制软件气泡）；点规则选为当前，
/// 名字右边复制 JS，长按导出网络链接/本地文件。
class BubbleRulesPage extends StatefulWidget {
  const BubbleRulesPage({super.key, required this.repository});

  final LibraryRepository repository;

  @override
  State<BubbleRulesPage> createState() => _BubbleRulesPageState();
}

class _BubbleRulesPageState extends State<BubbleRulesPage> {
  BubbleRuleConfig _config = const BubbleRuleConfig();
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final config = await loadBubbleRuleConfig(widget.repository);
    if (mounted) {
      setState(() {
        _config = config;
        _loading = false;
      });
    }
  }

  Future<void> _save(BubbleRuleConfig config) async {
    setState(() => _config = config);
    await saveBubbleRuleConfig(widget.repository, config);
  }

  Future<void> _addRule(BubbleRule rule) async {
    await _save(
      _config.copyWith(rules: [..._config.rules, rule], activeId: rule.id),
    );
    if (mounted) showMoliSnackBar(context, '已添加：${rule.name}');
  }

  Future<void> _addAny(String raw) => _addRule(parseBubbleRuleImport(raw));

  Future<void> _showImportMenu() async {
    final action = await showMoliSheet<String>(
      context: context,
      builder: (sheetContext) => MoliMenuSheet(
        title: '导入气泡规则',
        items: [
          MoliMenuItem(
            key: const ValueKey('bubble-network-import'),
            icon: Icons.cloud_download_rounded,
            label: '网络导入',
            onTap: () => Navigator.pop(sheetContext, 'network'),
          ),
          MoliMenuItem(
            key: const ValueKey('bubble-new-import'),
            icon: Icons.add_rounded,
            label: '新建导入',
            onTap: () => Navigator.pop(sheetContext, 'new'),
          ),
          MoliMenuItem(
            key: const ValueKey('bubble-local-import'),
            icon: Icons.folder_open_rounded,
            label: '本地导入',
            onTap: () => Navigator.pop(sheetContext, 'local'),
          ),
        ],
      ),
    );
    if (!mounted || action == null) return;
    switch (action) {
      case 'network':
        await _networkImport();
      case 'new':
        await _newImport();
      case 'local':
        await _localImport();
    }
  }

  Future<String?> _inputDialog({
    required String title,
    required String hint,
    required String fieldKey,
    required String confirmKey,
    int minLines = 1,
  }) async {
    final controller = TextEditingController();
    final confirmed = await showMoliDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(
          key: ValueKey(fieldKey),
          controller: controller,
          minLines: minLines,
          maxLines: 12,
          decoration: InputDecoration(
            hintText: hint,
            border: const OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            key: ValueKey(confirmKey),
            onPressed: () {
              FocusManager.instance.primaryFocus?.unfocus();
              Navigator.pop(ctx, true);
            },
            child: const Text('导入'),
          ),
        ],
      ),
    );
    return confirmed == true ? controller.text : null;
  }

  Future<void> _networkImport() async {
    final link = await _inputDialog(
      title: '网络导入',
      hint: '粘贴 JS 规则链接',
      fieldKey: 'bubble-network-field',
      confirmKey: 'bubble-network-confirm',
    );
    if (link == null) return;
    try {
      await _addAny(await fetchRuleText(link));
    } on FormatException catch (e) {
      if (mounted) showMoliSnackBar(context, '导入失败：${e.message}');
    }
  }

  Future<void> _newImport() async {
    final text = await _inputDialog(
      title: '新建导入',
      hint: '粘贴 JS/JSON，或直接粘贴 <svg>…</svg>',
      fieldKey: 'bubble-new-field',
      confirmKey: 'bubble-new-confirm',
      minLines: 3,
    );
    if (text == null) return;
    try {
      await _addAny(text);
    } on FormatException catch (e) {
      if (mounted) showMoliSnackBar(context, '添加失败：${e.message}');
    }
  }

  Future<void> _localImport() async {
    final file = await openFile(
      acceptedTypeGroups: const [extensionPickerGroup],
    );
    if (file == null) return;
    try {
      await _addAny(await file.readAsString());
    } on FormatException catch (e) {
      if (mounted) showMoliSnackBar(context, '导入失败：${e.message}');
    }
  }

  Future<void> _edit(BubbleRule rule) async {
    final name = TextEditingController(text: rule.name);
    final svg = TextEditingController(text: rule.svg);
    final confirmed = await showMoliDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('编辑气泡规则'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              key: const ValueKey('bubble-edit-name'),
              controller: name,
              decoration: const InputDecoration(labelText: '名称'),
            ),
            TextField(
              key: const ValueKey('bubble-edit-svg'),
              controller: svg,
              minLines: 3,
              maxLines: 8,
              decoration: const InputDecoration(labelText: 'SVG'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const ValueKey('bubble-edit-confirm'),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    final nextSvg = svg.text.trim().isEmpty ? rule.svg : svg.text.trim();
    if (parseSvgBubble(nextSvg) == null) {
      if (mounted) showMoliSnackBar(context, 'SVG 里没有可画的 path');
      return;
    }
    await _save(
      _config.copyWith(
        rules: [
          for (final r in _config.rules)
            if (r.id == rule.id)
              BubbleRule(
                id: r.id,
                name: name.text.trim().isEmpty ? r.name : name.text.trim(),
                svg: nextSvg,
                stroke: r.stroke,
                textColor: r.textColor,
                fill: r.fill,
                textX: r.textX,
                textY: r.textY,
              )
            else
              r,
        ],
      ),
    );
  }

  Future<void> _delete(BubbleRule rule) async {
    final confirmed = await showMoliDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除气泡规则'),
        content: Text('删除「${rule.name}」？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    final rules = [
      for (final r in _config.rules)
        if (r.id != rule.id) r,
    ];
    await _save(
      _config.copyWith(
        rules: rules.isEmpty ? const [BubbleRule.defaultRule] : rules,
        activeId: _config.activeId == rule.id
            ? (rules.isEmpty ? BubbleRule.defaultRule.id : rules.first.id)
            : _config.activeId,
      ),
    );
  }

  Future<void> _exportRule(BubbleRule rule) async {
    final action = await showMoliSheet<String>(
      context: context,
      builder: (sheetContext) => MoliMenuSheet(
        title: rule.name,
        items: [
          MoliMenuItem(
            key: const ValueKey('bubble-export-link'),
            icon: Icons.link_rounded,
            label: '导出网络链接',
            onTap: () => Navigator.pop(sheetContext, 'link'),
          ),
          MoliMenuItem(
            key: const ValueKey('bubble-export-file'),
            icon: Icons.javascript_rounded,
            label: '导出本地文件',
            onTap: () => Navigator.pop(sheetContext, 'file'),
          ),
        ],
      ),
    );
    if (!mounted || action == null) return;
    if (action == 'file') {
      final message = await saveTextFile(
        context,
        fileName: moliRuleExportFileName('茉莉气泡规则', rule.name),
        text: rule.toJsRule(),
        mimeType: 'text/javascript',
      );
      if (mounted && message != null) showMoliSnackBar(context, message);
      return;
    }
    try {
      final link = await uploadExtensionExport(
        ExtensionExportPayload(
          fileName: moliRuleExportFileName('茉莉气泡规则', rule.name),
          script: rule.toJsRule(),
          count: 1,
        ),
      );
      if (!mounted) return;
      await showMoliDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('导出网络链接'),
          content: SelectableText(link),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('关闭'),
            ),
            FilledButton(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: link));
                if (ctx.mounted) Navigator.pop(ctx);
              },
              child: const Text('复制链接'),
            ),
          ],
        ),
      );
    } catch (e) {
      if (mounted) showMoliSnackBar(context, '导出失败：$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return MoliFloatingScaffold(
      title: '气泡规则',
      trailing: [
        MoliFloatingButton(
          key: const ValueKey('bubble-more'),
          icon: Icons.more_vert_rounded,
          tooltip: '导入气泡规则',
          onPressed: _showImportMenu,
        ),
      ],
      body: _loading
          ? const Center(child: MoliSpinner())
          : ListView(
              padding: EdgeInsets.fromLTRB(
                18,
                MoliFloatingScaffold.topPadding(context) + 6,
                18,
                MoliFloatingScaffold.bottomPadding(context),
              ),
              children: [
                Container(
                  padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainerHighest.withValues(
                      alpha: 0.55,
                    ),
                    borderRadius: BorderRadius.circular(18),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '软件气泡规则',
                              style: MoliType.sans(
                                fontSize: 15,
                                fontWeight: FontWeight.w700,
                                color: scheme.onSurface,
                              ),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              _config.enabled
                                  ? '开启：强制用下面的气泡，压过扩展气泡'
                                  : '关闭：用扩展自己的气泡',
                              style: MoliType.sans(
                                fontSize: 12,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Switch(
                        key: const ValueKey('bubble-rule-enabled'),
                        value: _config.enabled,
                        onChanged: (v) => _save(_config.copyWith(enabled: v)),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                for (final rule in _config.rules) ...[
                  GestureDetector(
                    onTap: () => _save(_config.copyWith(activeId: rule.id)),
                    onLongPress: () => _exportRule(rule),
                    child: Container(
                      key: ValueKey('bubble-rule-${rule.id}'),
                      padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
                      decoration: BoxDecoration(
                        color: scheme.surfaceContainerHighest.withValues(
                          alpha: 0.55,
                        ),
                        borderRadius: BorderRadius.circular(18),
                        border: rule.id == _config.activeId
                            ? Border.all(color: scheme.primary, width: 1.5)
                            : null,
                      ),
                      child: Row(
                        children: [
                          ParagraphCommentBubble(
                            count: '1.8万',
                            style: MoliType.sans(fontSize: 12),
                            size: const Size(52, 30),
                            rule: rule,
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Flexible(
                                      child: Text(
                                        rule.name,
                                        style: MoliType.sans(
                                          fontSize: 15,
                                          fontWeight: FontWeight.w700,
                                          color: scheme.onSurface,
                                        ),
                                      ),
                                    ),
                                    IconButton(
                                      key: ValueKey('bubble-copy-${rule.id}'),
                                      tooltip: '复制 JS 规则',
                                      visualDensity: VisualDensity.compact,
                                      icon: const Icon(
                                        Icons.content_copy_rounded,
                                        size: 18,
                                      ),
                                      onPressed: () async {
                                        await Clipboard.setData(
                                          ClipboardData(text: rule.toJsRule()),
                                        );
                                        if (context.mounted) {
                                          showMoliSnackBar(
                                            context,
                                            '已复制 JS 规则',
                                          );
                                        }
                                      },
                                    ),
                                  ],
                                ),
                                Text(
                                  rule.id == _config.activeId
                                      ? '当前使用'
                                      : '点按设为当前',
                                  style: MoliType.sans(
                                    fontSize: 12,
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            key: ValueKey('bubble-edit-${rule.id}'),
                            tooltip: '编辑',
                            icon: const Icon(Icons.edit_outlined),
                            onPressed: () => _edit(rule),
                          ),
                          IconButton(
                            key: ValueKey('bubble-delete-${rule.id}'),
                            tooltip: '删除',
                            icon: const Icon(Icons.delete_outline_rounded),
                            onPressed: () => _delete(rule),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                ],
              ],
            ),
    );
  }
}
