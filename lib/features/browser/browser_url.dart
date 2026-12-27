/// 内置浏览器地址栏的纯逻辑：把用户输入归一化为要加载的 URL。
///
/// 形态对齐微软 Edge：输入看起来像网址就直接打开（缺 scheme 时
/// 补 https，本机地址补 http），其余一律走必应搜索
/// `https://www.bing.com/search?q=...`。非 http/https 的 scheme
/// （javascript:/data:/file:/intent: 等）不直接加载，按搜索词处理，
/// 避免地址栏成为任意 scheme 的入口。
abstract final class MoliBrowserUrl {
  /// 必应搜索首页，浏览器打开时的落地页。
  static const home = 'https://www.bing.com/';

  static Uri get homeUri => Uri.parse(home);

  /// 必应搜索 URL，查询词按 query 参数编码（空格为 +，中文百分号编码）。
  static Uri bingSearch(String query) =>
      Uri.https('www.bing.com', '/search', {'q': query});

  /// 是否为浏览器允许加载的 scheme（导航拦截共用同一判据）。
  static bool isLoadable(Uri uri) =>
      uri.scheme == 'http' || uri.scheme == 'https' || uri.scheme == 'about';

  /// 地址栏输入 → 要加载的 URL。空输入回必应首页。
  static Uri resolveInput(String input) {
    final text = input.trim();
    if (text.isEmpty) return homeUri;

    // 协议相对地址：//example.com/path
    if (text.startsWith('//')) {
      final uri = Uri.tryParse('https:$text');
      if (uri != null && uri.host.isNotEmpty) return uri;
      return bingSearch(text);
    }

    final schemeMatch = RegExp(
      r'^([a-zA-Z][a-zA-Z0-9+.-]*):(.*)$',
      dotAll: true,
    ).firstMatch(text);
    if (schemeMatch != null) {
      final scheme = schemeMatch.group(1)!.toLowerCase();
      final rest = schemeMatch.group(2)!;
      if (scheme == 'http' || scheme == 'https') {
        final uri = Uri.tryParse(text);
        if (uri != null && uri.host.isNotEmpty) return uri;
        return bingSearch(text);
      }
      if (text.toLowerCase() == 'about:blank') return Uri.parse('about:blank');
      // host:port 形态（example.com:8080/path、localhost:3000）会被
      // 上面的正则误认成 scheme；冒号后是纯端口时按网址处理。
      final isHostPort =
          RegExp(r'^\d+([/?#].*)?$', dotAll: true).hasMatch(rest) &&
          _looksLikeHost(scheme);
      if (!isHostPort) return bingSearch(text);
      // 落到下面的补 scheme 分支。
    }

    // 含空白的一定是搜索词（网址里的空格应已编码）。
    if (RegExp(r'\s').hasMatch(text)) return bingSearch(text);

    final authority = text.split(RegExp(r'[/?#]')).first;
    final hostPort = authority.split('@').last;
    final host = hostPort.startsWith('[')
        ? hostPort.substring(1).split(']').first
        : hostPort.split(':').first;
    if (!_looksLikeHost(host)) return bingSearch(text);

    final local = _isLocalHost(host);
    final uri = Uri.tryParse('${local ? 'http' : 'https'}://$text');
    if (uri == null || uri.host.isEmpty) return bingSearch(text);
    return uri;
  }

  static bool _isLocalHost(String host) {
    final lower = host.toLowerCase();
    return lower == 'localhost' ||
        lower == '127.0.0.1' ||
        lower == '::1' ||
        lower.endsWith('.local');
  }

  /// 主机名判据：localhost / IPv4 / IPv6 / 带点的域名（末段为
  /// 至少两个字母的 TLD，允许中文等 IDN 标签）。单标签词
  /// （如「茉莉阅读」）不是网址，按搜索词处理。
  static bool _looksLikeHost(String host) {
    if (host.isEmpty) return false;
    final lower = host.toLowerCase();
    if (lower == 'localhost' || lower.endsWith('.local')) return true;
    if (RegExp(r'^\d{1,3}(\.\d{1,3}){3}$').hasMatch(host)) {
      return host.split('.').every((part) => int.parse(part) <= 255);
    }
    if (host.contains(':')) {
      // IPv6 字面量（已去掉方括号）。
      return RegExp(r'^[0-9a-fA-F:]+$').hasMatch(host);
    }
    if (!host.contains('.') || host.contains('_')) return false;
    final labels = host.split('.');
    if (labels.any((label) => label.isEmpty)) return false;
    final tld = labels.last;
    // TLD 至少两个字符且不含数字（排除 1.2.3 这类残缺 IP）。
    return tld.length >= 2 && !RegExp(r'\d').hasMatch(tld);
  }
}
