import '../../core/content_block.dart';
import '../../import/epub_parser.dart';

/// 扩展 EPUB 式 XHTML 正文（batch111）：getContent 返回
/// `{text, html}`（或 `{html, css}`）时，软件用与本地 EPUB
/// 相同的解析器把 XHTML+CSS 还原成富文本 blocks——标题背景图
/// （titleBg 竖线）、页眉装饰图（pageBg 空 div 背景）、标题
/// 颜色/字体/对齐、段落样式、内嵌图片、夜间变体图都保留，
/// 不再只剩纯文本。远程图片/背景图以 URL 挂在 block 上，
/// 由宿主经扩展通道下载落资产（见 ExtensionStore）。
///
/// text 仍应同时返回：TTS、搜索、字数与旧版软件走纯文本。
List<ContentBlock> extensionHtmlToBlocks(
  String html, {
  String? css,
  String? baseUrl,
}) {
  final resolved = _resolveRelativeUrls(html, baseUrl);
  final blocks = htmlToContentBlocks(
    resolved,
    cssSheets: [if (css != null && css.trim().isNotEmpty) (css, '')],
    ensureAsset: (_, {mimeHint}) => null,
    ensureBytesAsset: (_, _) => null,
    remoteAssets: true,
  );
  final out = <ContentBlock>[];
  String? previousBackgroundUrl;
  for (var block in blocks) {
    // alt 标明卷首图的图片归卷扉页，不在正文重复小图。
    if (block.type == BlockType.image &&
        block.imageRole == 'inline' &&
        (block.text.trim() == '卷首图' || block.imageCaption?.trim() == '卷首图')) {
      block = block.withImageRole('volumeCover');
    }
    if (block.isText && block.text.trim().isEmpty) continue;
    // 容器背景图会落到每个子块（合并盒模型）；非平铺
    // 背景只在首块绘制，避免每段重复贴同一张装饰图。
    final bgUrl = block.backgroundImageUrl;
    if (bgUrl != null &&
        bgUrl == previousBackgroundUrl &&
        block.backgroundRepeat != true) {
      block = block.copyWith(
        backgroundImageUrl: null,
        darkBackgroundImageUrl: null,
      );
    }
    if (bgUrl != null) previousBackgroundUrl = bgUrl;
    out.add(block);
  }
  return out;
}

/// html blocks 的纯文本（扩展只给 html 没给 text 时兜底，
/// TTS/搜索/字数用）。段评气泡后缀不在此列。
String extensionHtmlBlocksPlainText(List<ContentBlock> blocks) => blocks
    .where((b) => b.isText && b.text.trim().isNotEmpty)
    .map((b) => b.text.trim())
    .join('\n');

/// 相对 src/href/CSS url() 按扩展 homepage/baseUrl 补全，
/// 解析器只认绝对远程 URL 为可下载资产。
String _resolveRelativeUrls(String html, String? baseUrl) {
  final base = baseUrl == null ? null : Uri.tryParse(baseUrl);
  if (base == null || !base.hasScheme) return html;
  String resolve(String url) {
    final u = url.trim();
    if (u.isEmpty ||
        u.startsWith('http://') ||
        u.startsWith('https://') ||
        u.startsWith('data:') ||
        u.startsWith('#') ||
        u.startsWith('mailto:')) {
      return url;
    }
    try {
      return base.resolve(u).toString();
    } catch (_) {
      return url;
    }
  }

  var out = html.replaceAllMapped(
    RegExp(
      r'''\b(src|href|data-src)\s*=\s*(["'])(.*?)\2''',
      caseSensitive: false,
    ),
    (m) => '${m.group(1)}=${m.group(2)}${resolve(m.group(3)!)}${m.group(2)}',
  );
  out = out.replaceAllMapped(
    RegExp(r'''url\(\s*(["']?)(.*?)\1\s*\)''', caseSensitive: false),
    (m) => 'url(${m.group(1)}${resolve(m.group(2)!)}${m.group(1)})',
  );
  return out;
}
