import 'dart:convert';

import 'extension_models.dart';

/// 面板字段行（筛选/home/登录共用编辑模型）：增删行、row/weight。
class PanelFieldSpec {
  PanelFieldSpec({
    this.id = '',
    this.title = '',
    this.type = 'select',
    this.row = '',
    this.weight = '1',
    this.optionsText = '', // 每行 id=标题（select/multi/dropdown）
    this.categoryId = '', // button 跳转分类
    this.event = '', // button 自定义事件名
    this.required = false,
  });
  String id, title, type, row, weight, optionsText, categoryId, event;
  bool required;

  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'type': type,
    'row': row,
    'weight': weight,
    'optionsText': optionsText,
    'categoryId': categoryId,
    'event': event,
    'required': required,
  };
  static PanelFieldSpec fromJson(Map<String, dynamic> j) => PanelFieldSpec(
    id: '${j['id'] ?? ''}',
    title: '${j['title'] ?? ''}',
    type: '${j['type'] ?? 'text'}',
    row: '${j['row'] ?? ''}',
    weight: '${j['weight'] ?? '1'}',
    optionsText: '${j['optionsText'] ?? ''}',
    categoryId: '${j['categoryId'] ?? ''}',
    event: '${j['event'] ?? ''}',
    required: j['required'] == true,
  );
  static PanelFieldSpec fromPanelField(ExtensionPanelField f) => PanelFieldSpec(
    id: f.id,
    title: f.title,
    type: f.type,
    row: f.row ?? '',
    weight: '${f.weight}',
    optionsText: f.options.map((o) => '${o.value}=${o.label}').join('\n'),
    categoryId: f.categoryId ?? '',
    event: f.event == 'button.tap' ? '' : f.event,
    required: f.required,
  );
}

/// 「新建 JS 扩展」向导填写项。默认值即万能写源模板示例值。
/// 覆盖：JSON/HTML 全链、签名加密、请求高级、登录全型、
/// 筛选/home/登录字段行编辑。生成源码带注释与 TODO。
class ExtensionTemplateSpec {
  String name = '我的书源';
  String id = 'com.example.mysource';
  String author = '';
  String version = '1.0.0';
  String description = '';
  String note = '';
  String icon = '📚';
  String baseUrl = 'https://example.com';
  String userAgent = '';
  String extraHeaders = '';
  // 请求高级
  String cookiePreset = ''; // 预置 Cookie（name=value; ...）
  String referer = '';
  String charset = 'utf-8'; // utf-8 / gbk（按响应头自动，gbk 强制提示）
  String pagination = 'page'; // page 页码 / offset 偏移 / cursor 游标 / none
  String pageSize = '20';
  String timeoutSec = '30';
  String retryCount = '1';
  bool followRedirect = true;
  // 搜索/发现
  String searchFormat = 'json'; // json / html
  String exploreFormat = 'json';
  String searchUrl = '/api/search?q={key}&page={page}';
  String searchMethod = 'GET';
  String searchBody = '';
  String searchBodyType = 'json'; // json / form
  String exploreUrl = '/api/list?cat={category}&page={page}';
  String exploreMethod = 'GET';
  String exploreBody = '';
  String searchListPath = 'data.list';
  String fieldId = 'id';
  String fieldTitle = 'title';
  String fieldAuthor = 'author';
  String fieldCover = 'cover';
  String fieldIntro = 'intro';
  String fieldLatest = 'latestChapter';
  String fieldStatus = 'status';
  String categories = 'hot=热门\nnew=最新\nfinish=完本';
  // HTML 规则：css:选择器[@属性] / regex:正则(第1组) / xpath://路径
  String htmlItemRule = 'css:.book-item';
  String htmlTitleRule = 'css:.title';
  String htmlLinkRule = 'css:a@href';
  String htmlAuthorRule = 'css:.author';
  String htmlCoverRule = 'css:img@src';
  String htmlIntroRule = 'css:.intro';
  String htmlIdRegex = r'/book/(\d+)'; // 从链接提取 id（空则用链接本身）
  // 详情/目录/正文
  String detailFormat = 'json';
  String chaptersFormat = 'json';
  String contentFormat = 'json';
  String detailUrl = '/api/book/{id}';
  String detailPath = 'data';
  String htmlDetailTitleRule = 'css:h1';
  String htmlDetailAuthorRule = 'css:.author';
  String htmlDetailCoverRule = 'css:.cover img@src';
  String htmlDetailIntroRule = 'css:.intro';
  String chaptersUrl = '/api/book/{id}/chapters';
  String chapterListPath = 'data.chapters';
  String chapterIdPath = 'id';
  String chapterTitlePath = 'title';
  String htmlChapterItemRule = 'css:.chapter-list a';
  String htmlChapterTitleRule = 'css:a';
  String htmlChapterLinkRule = 'css:a@href';
  String contentUrl = '/api/chapter/{chapterId}';
  String contentPath = 'data.content';
  String contentRegex = '';
  String htmlContentRule = 'css:#content';
  String contentNextRegex = ''; // 正文分页下一页链接正则（空不分页）
  // 签名加密
  String signType = 'none'; // none/md5/sha1/sha256/hmacMd5/hmacSha1/hmacSha256/aes/des/xor/base64
  String signTemplate = '{key}{page}{ts}{secret}'; // 占位 {key}{page}{id}{category}{ts}{tsMs}{deviceId}{secret}
  String signParam = 'sign';
  String signPlace = 'query'; // query / header / body
  String signSecret = '';
  String deviceId = '';
  String decryptType = 'none'; // none/aes/des/xor/base64
  String decryptKey = '';
  String decryptIv = '';
  String decryptMode = 'CBC'; // CBC/ECB/CFB/OFB/CTR
  bool decryptIvPrefix = false;
  // 登录全型
  bool withLogin = false;
  bool withCaptcha = false;
  bool withSms = false;
  bool withRegister = false;
  String loginUrl = '/api/login';
  String loginMethod = 'POST';
  String loginBodyType = 'json';
  String captchaUrl = '/captcha';
  String smsUrl = '/api/sms/send';
  String registerUrl = '/api/register';
  // 面板
  bool withFilters = false;
  bool withHome = false;
  List<PanelFieldSpec> filterFields = [
    PanelFieldSpec(
      id: 'sort',
      title: '排序',
      type: 'select',
      optionsText: 'hot=热门\nnew=最新',
    ),
  ];
  List<PanelFieldSpec> homeFields = [];
  List<PanelFieldSpec> loginFields = [
    PanelFieldSpec(id: 'username', title: '账号', type: 'text', required: true),
    PanelFieldSpec(
      id: 'password',
      title: '密码',
      type: 'password',
      required: true,
    ),
  ];
  Map<String, dynamic> toJson() => {
    'name': name,
    'id': id,
    'author': author,
    'version': version,
    'description': description,
    'note': note,
    'icon': icon,
    'baseUrl': baseUrl,
    'userAgent': userAgent,
    'extraHeaders': extraHeaders,
    'cookiePreset': cookiePreset,
    'referer': referer,
    'charset': charset,
    'pagination': pagination,
    'pageSize': pageSize,
    'timeoutSec': timeoutSec,
    'retryCount': retryCount,
    'searchFormat': searchFormat,
    'exploreFormat': exploreFormat,
    'searchUrl': searchUrl,
    'searchMethod': searchMethod,
    'searchBody': searchBody,
    'searchBodyType': searchBodyType,
    'exploreUrl': exploreUrl,
    'exploreMethod': exploreMethod,
    'exploreBody': exploreBody,
    'searchListPath': searchListPath,
    'fieldId': fieldId,
    'fieldTitle': fieldTitle,
    'fieldAuthor': fieldAuthor,
    'fieldCover': fieldCover,
    'fieldIntro': fieldIntro,
    'fieldLatest': fieldLatest,
    'fieldStatus': fieldStatus,
    'categories': categories,
    'htmlItemRule': htmlItemRule,
    'htmlTitleRule': htmlTitleRule,
    'htmlLinkRule': htmlLinkRule,
    'htmlAuthorRule': htmlAuthorRule,
    'htmlCoverRule': htmlCoverRule,
    'htmlIntroRule': htmlIntroRule,
    'htmlIdRegex': htmlIdRegex,
    'detailFormat': detailFormat,
    'chaptersFormat': chaptersFormat,
    'contentFormat': contentFormat,
    'detailUrl': detailUrl,
    'detailPath': detailPath,
    'htmlDetailTitleRule': htmlDetailTitleRule,
    'htmlDetailAuthorRule': htmlDetailAuthorRule,
    'htmlDetailCoverRule': htmlDetailCoverRule,
    'htmlDetailIntroRule': htmlDetailIntroRule,
    'chaptersUrl': chaptersUrl,
    'chapterListPath': chapterListPath,
    'chapterIdPath': chapterIdPath,
    'chapterTitlePath': chapterTitlePath,
    'htmlChapterItemRule': htmlChapterItemRule,
    'htmlChapterTitleRule': htmlChapterTitleRule,
    'htmlChapterLinkRule': htmlChapterLinkRule,
    'contentUrl': contentUrl,
    'contentPath': contentPath,
    'contentRegex': contentRegex,
    'htmlContentRule': htmlContentRule,
    'contentNextRegex': contentNextRegex,
    'signType': signType,
    'signTemplate': signTemplate,
    'signParam': signParam,
    'signPlace': signPlace,
    'signSecret': signSecret,
    'deviceId': deviceId,
    'decryptType': decryptType,
    'decryptKey': decryptKey,
    'decryptIv': decryptIv,
    'decryptMode': decryptMode,
    'loginUrl': loginUrl,
    'loginMethod': loginMethod,
    'loginBodyType': loginBodyType,
    'captchaUrl': captchaUrl,
    'smsUrl': smsUrl,
    'registerUrl': registerUrl,
    'followRedirect': followRedirect,
    'decryptIvPrefix': decryptIvPrefix,
    'withLogin': withLogin,
    'withCaptcha': withCaptcha,
    'withSms': withSms,
    'withRegister': withRegister,
    'withFilters': withFilters,
    'withHome': withHome,
    'filterFields': filterFields.map((e) => e.toJson()).toList(),
    'homeFields': homeFields.map((e) => e.toJson()).toList(),
    'loginFields': loginFields.map((e) => e.toJson()).toList(),
  };
  static ExtensionTemplateSpec fromJson(Map<String, dynamic> j) {
    final s = ExtensionTemplateSpec();
    if (j['name'] != null) s.name = '${j['name']}';
    if (j['id'] != null) s.id = '${j['id']}';
    if (j['author'] != null) s.author = '${j['author']}';
    if (j['version'] != null) s.version = '${j['version']}';
    if (j['description'] != null) s.description = '${j['description']}';
    if (j['note'] != null) s.note = '${j['note']}';
    if (j['icon'] != null) s.icon = '${j['icon']}';
    if (j['baseUrl'] != null) s.baseUrl = '${j['baseUrl']}';
    if (j['userAgent'] != null) s.userAgent = '${j['userAgent']}';
    if (j['extraHeaders'] != null) s.extraHeaders = '${j['extraHeaders']}';
    if (j['cookiePreset'] != null) s.cookiePreset = '${j['cookiePreset']}';
    if (j['referer'] != null) s.referer = '${j['referer']}';
    if (j['charset'] != null) s.charset = '${j['charset']}';
    if (j['pagination'] != null) s.pagination = '${j['pagination']}';
    if (j['pageSize'] != null) s.pageSize = '${j['pageSize']}';
    if (j['timeoutSec'] != null) s.timeoutSec = '${j['timeoutSec']}';
    if (j['retryCount'] != null) s.retryCount = '${j['retryCount']}';
    if (j['searchFormat'] != null) s.searchFormat = '${j['searchFormat']}';
    if (j['exploreFormat'] != null) s.exploreFormat = '${j['exploreFormat']}';
    if (j['searchUrl'] != null) s.searchUrl = '${j['searchUrl']}';
    if (j['searchMethod'] != null) s.searchMethod = '${j['searchMethod']}';
    if (j['searchBody'] != null) s.searchBody = '${j['searchBody']}';
    if (j['searchBodyType'] != null)
      s.searchBodyType = '${j['searchBodyType']}';
    if (j['exploreUrl'] != null) s.exploreUrl = '${j['exploreUrl']}';
    if (j['exploreMethod'] != null) s.exploreMethod = '${j['exploreMethod']}';
    if (j['exploreBody'] != null) s.exploreBody = '${j['exploreBody']}';
    if (j['searchListPath'] != null)
      s.searchListPath = '${j['searchListPath']}';
    if (j['fieldId'] != null) s.fieldId = '${j['fieldId']}';
    if (j['fieldTitle'] != null) s.fieldTitle = '${j['fieldTitle']}';
    if (j['fieldAuthor'] != null) s.fieldAuthor = '${j['fieldAuthor']}';
    if (j['fieldCover'] != null) s.fieldCover = '${j['fieldCover']}';
    if (j['fieldIntro'] != null) s.fieldIntro = '${j['fieldIntro']}';
    if (j['fieldLatest'] != null) s.fieldLatest = '${j['fieldLatest']}';
    if (j['fieldStatus'] != null) s.fieldStatus = '${j['fieldStatus']}';
    if (j['categories'] != null) s.categories = '${j['categories']}';
    if (j['htmlItemRule'] != null) s.htmlItemRule = '${j['htmlItemRule']}';
    if (j['htmlTitleRule'] != null) s.htmlTitleRule = '${j['htmlTitleRule']}';
    if (j['htmlLinkRule'] != null) s.htmlLinkRule = '${j['htmlLinkRule']}';
    if (j['htmlAuthorRule'] != null)
      s.htmlAuthorRule = '${j['htmlAuthorRule']}';
    if (j['htmlCoverRule'] != null) s.htmlCoverRule = '${j['htmlCoverRule']}';
    if (j['htmlIntroRule'] != null) s.htmlIntroRule = '${j['htmlIntroRule']}';
    if (j['htmlIdRegex'] != null) s.htmlIdRegex = '${j['htmlIdRegex']}';
    if (j['detailFormat'] != null) s.detailFormat = '${j['detailFormat']}';
    if (j['chaptersFormat'] != null)
      s.chaptersFormat = '${j['chaptersFormat']}';
    if (j['contentFormat'] != null) s.contentFormat = '${j['contentFormat']}';
    if (j['detailUrl'] != null) s.detailUrl = '${j['detailUrl']}';
    if (j['detailPath'] != null) s.detailPath = '${j['detailPath']}';
    if (j['htmlDetailTitleRule'] != null)
      s.htmlDetailTitleRule = '${j['htmlDetailTitleRule']}';
    if (j['htmlDetailAuthorRule'] != null)
      s.htmlDetailAuthorRule = '${j['htmlDetailAuthorRule']}';
    if (j['htmlDetailCoverRule'] != null)
      s.htmlDetailCoverRule = '${j['htmlDetailCoverRule']}';
    if (j['htmlDetailIntroRule'] != null)
      s.htmlDetailIntroRule = '${j['htmlDetailIntroRule']}';
    if (j['chaptersUrl'] != null) s.chaptersUrl = '${j['chaptersUrl']}';
    if (j['chapterListPath'] != null)
      s.chapterListPath = '${j['chapterListPath']}';
    if (j['chapterIdPath'] != null) s.chapterIdPath = '${j['chapterIdPath']}';
    if (j['chapterTitlePath'] != null)
      s.chapterTitlePath = '${j['chapterTitlePath']}';
    if (j['htmlChapterItemRule'] != null)
      s.htmlChapterItemRule = '${j['htmlChapterItemRule']}';
    if (j['htmlChapterTitleRule'] != null)
      s.htmlChapterTitleRule = '${j['htmlChapterTitleRule']}';
    if (j['htmlChapterLinkRule'] != null)
      s.htmlChapterLinkRule = '${j['htmlChapterLinkRule']}';
    if (j['contentUrl'] != null) s.contentUrl = '${j['contentUrl']}';
    if (j['contentPath'] != null) s.contentPath = '${j['contentPath']}';
    if (j['contentRegex'] != null) s.contentRegex = '${j['contentRegex']}';
    if (j['htmlContentRule'] != null)
      s.htmlContentRule = '${j['htmlContentRule']}';
    if (j['contentNextRegex'] != null)
      s.contentNextRegex = '${j['contentNextRegex']}';
    if (j['signType'] != null) s.signType = '${j['signType']}';
    if (j['signTemplate'] != null) s.signTemplate = '${j['signTemplate']}';
    if (j['signParam'] != null) s.signParam = '${j['signParam']}';
    if (j['signPlace'] != null) s.signPlace = '${j['signPlace']}';
    if (j['signSecret'] != null) s.signSecret = '${j['signSecret']}';
    if (j['deviceId'] != null) s.deviceId = '${j['deviceId']}';
    if (j['decryptType'] != null) s.decryptType = '${j['decryptType']}';
    if (j['decryptKey'] != null) s.decryptKey = '${j['decryptKey']}';
    if (j['decryptIv'] != null) s.decryptIv = '${j['decryptIv']}';
    if (j['decryptMode'] != null) s.decryptMode = '${j['decryptMode']}';
    if (j['loginUrl'] != null) s.loginUrl = '${j['loginUrl']}';
    if (j['loginMethod'] != null) s.loginMethod = '${j['loginMethod']}';
    if (j['loginBodyType'] != null) s.loginBodyType = '${j['loginBodyType']}';
    if (j['captchaUrl'] != null) s.captchaUrl = '${j['captchaUrl']}';
    if (j['smsUrl'] != null) s.smsUrl = '${j['smsUrl']}';
    if (j['registerUrl'] != null) s.registerUrl = '${j['registerUrl']}';
    if (j['followRedirect'] is bool)
      s.followRedirect = j['followRedirect'] as bool;
    if (j['decryptIvPrefix'] is bool)
      s.decryptIvPrefix = j['decryptIvPrefix'] as bool;
    if (j['withLogin'] is bool) s.withLogin = j['withLogin'] as bool;
    if (j['withCaptcha'] is bool) s.withCaptcha = j['withCaptcha'] as bool;
    if (j['withSms'] is bool) s.withSms = j['withSms'] as bool;
    if (j['withRegister'] is bool) s.withRegister = j['withRegister'] as bool;
    if (j['withFilters'] is bool) s.withFilters = j['withFilters'] as bool;
    if (j['withHome'] is bool) s.withHome = j['withHome'] as bool;
    if (j['filterFields'] is List)
      s.filterFields = [
        for (final e in j['filterFields'] as List)
          PanelFieldSpec.fromJson((e as Map).cast<String, dynamic>()),
      ];
    if (j['homeFields'] is List)
      s.homeFields = [
        for (final e in j['homeFields'] as List)
          PanelFieldSpec.fromJson((e as Map).cast<String, dynamic>()),
      ];
    if (j['loginFields'] is List)
      s.loginFields = [
        for (final e in j['loginFields'] as List)
          PanelFieldSpec.fromJson((e as Map).cast<String, dynamic>()),
      ];
    return s;
  }
}

String _js(String v) => jsonEncode(v);
String _trimSlash(String u) =>
    u.endsWith('/') ? u.substring(0, u.length - 1) : u;
String _comment(String v) => v.replaceAll('\n', ' ').trim();

List<Map<String, String>> _categories(String text) {
  final out = <Map<String, String>>[];
  for (final line in text.split('\n')) {
    final t = line.trim();
    if (t.isEmpty) continue;
    final i = t.indexOf('=');
    out.add(
      i <= 0
          ? {'id': t, 'title': t}
          : {
              'id': t.substring(0, i).trim(),
              'title': t.substring(i + 1).trim(),
            },
    );
  }
  return out.isEmpty
      ? [
          {'id': 'hot', 'title': '热门'},
        ]
      : out;
}

String _fieldJs(PanelFieldSpec f, String indent) {
  final parts = <String>[
    'id: ${_js(f.id.trim())}',
    'title: ${_js(f.title.trim())}',
    'label: ${_js(f.title.trim())}',
    'type: ${_js(f.type)}',
  ];
  if (f.row.trim().isNotEmpty) parts.add('row: ${_js(f.row.trim())}');
  final w = double.tryParse(f.weight.trim());
  if (w != null && w != 1) parts.add('weight: $w');
  if (f.required) parts.add('required: true');
  if (f.categoryId.trim().isNotEmpty) {
    parts.add('categoryId: ${_js(f.categoryId.trim())}');
  }
  if (f.event.trim().isNotEmpty) parts.add('event: ${_js(f.event.trim())}');
  final opts = _categories(f.optionsText);
  if (f.optionsText.trim().isNotEmpty &&
      ['select', 'multi', 'dropdown'].contains(f.type)) {
    parts.add(
      'options: [${opts.map((o) => '{ id: ${_js(o['id']!)}, title: ${_js(o['title']!)} }').join(', ')}]',
    );
  }
  return '$indent{ ${parts.join(', ')} },';
}

const _helpers = r"""
// ---- 通用工具（一般不用改）----
function absUrl(u) {
  if (!u) return "";
  u = String(u);
  if (/^https?:\/\//.test(u)) return u;
  if (u.indexOf("//") === 0) return "https:" + u;
  return BASE + (u.charAt(0) === "/" ? u : "/" + u);
}
function getPath(obj, path) {
  if (!path) return obj;
  var cur = obj;
  for (var p of String(path).split(".")) {
    if (cur == null) return undefined;
    cur = cur[p];
  }
  return cur;
}
function stripTags(html) {
  return String(html || "")
    .replace(/<script[\s\S]*?<\/script>/gi, "")
    .replace(/<style[\s\S]*?<\/style>/gi, "")
    .replace(/<br\s*\/?>/gi, "\n")
    .replace(/<\/p>/gi, "\n\n")
    .replace(/<[^>]+>/g, "")
    .replace(/&nbsp;/g, " ").replace(/&amp;/g, "&")
    .replace(/&lt;/g, "<").replace(/&gt;/g, ">")
    .replace(/&quot;/g, '"').replace(/&#39;/g, "'")
    .replace(/[ \t]+\n/g, "\n").trim();
}
function fillTpl(tpl, vars) {
  var out = String(tpl);
  for (var k in vars) out = out.split("{" + k + "}").join(vars[k]);
  return out;
}
function pageVars(page) {
  // 分页：page 页码 / offset 偏移 / cursor 游标（TODO 按接口改）
  return { page: page, offset: (page - 1) * PAGE_SIZE, size: PAGE_SIZE,
    cursor: page <= 1 ? "" : String(page) };
}
// ---- HTML 规则解析 ----
// 规则写法：css:.title / css:a@href / css:#id .cls / regex:正则(第1捕获组)
//          xpath://div[@class='x']/a/@href（基础子集）/ json:data.title
function cssParts(sel) {
  return sel.trim().split(/\s+/).map(function (part) {
    var m = { tag: "", cls: "", id: "" };
    var rest = part.replace(/^([a-zA-Z][\w-]*)/, function (_, t) {
      m.tag = t.toLowerCase(); return "";
    });
    rest.replace(/([.#])([\w-]+)/g, function (_, k, v) {
      if (k === ".") m.cls = v; else m.id = v; return "";
    });
    return m;
  });
}
function tagMatches(attrs, m) {
  if (m.cls) {
    var cm = attrs.match(/class\s*=\s*["']([^"']*)["']/i);
    if (!cm || (" " + cm[1] + " ").indexOf(" " + m.cls + " ") < 0) return false;
  }
  if (m.id) {
    var im = attrs.match(/id\s*=\s*["']([^"']*)["']/i);
    if (!im || im[1] !== m.id) return false;
  }
  return true;
}
function findTags(html, m) {
  var re = new RegExp("<(" + (m.tag || "[a-zA-Z][\\w-]*") + ")\\b([^>]*)>", "gi");
  var out = [], hit;
  while ((hit = re.exec(html))) {
    if (tagMatches(hit[2], m)) {
      out.push({ tag: hit[1].toLowerCase(), attrs: hit[2],
        start: hit.index, innerStart: hit.index + hit[0].length });
    }
  }
  return out;
}
function innerOf(html, t) {
  var close = "</" + t.tag + ">";
  var end = html.toLowerCase().indexOf(close, t.innerStart);
  return end < 0 ? html.slice(t.innerStart) : html.slice(t.innerStart, end);
}
function xpathToCss(xp) {
  // 基础 XPath 子集：//tag[@class='x']//a/@href、//tag/text()
  var attr = "";
  xp = xp.replace(/\/@([\w-]+)$/, function (_, a) { attr = a; return ""; });
  xp = xp.replace(/\/text\(\)$/, "");
  var parts = xp.split("/").filter(Boolean).map(function (seg) {
    var m = seg.match(/^([\w*-]+)(?:\[@(class|id)=["']([^"']*)["']\])?/);
    if (!m) return seg;
    var s = m[1] === "*" ? "" : m[1];
    if (m[2] === "class") s += "." + m[3].split(/\s+/)[0];
    if (m[2] === "id") s += "#" + m[3];
    return s || "*";
  });
  return { sel: parts.join(" "), attr: attr };
}
function pick(html, rule) {
  if (!rule) return "";
  rule = String(rule).trim();
  if (rule.indexOf("regex:") === 0) {
    var m = String(html).match(new RegExp(rule.slice(6)));
    return m ? stripTags(m[1] != null ? m[1] : m[0]) : "";
  }
  var attr = "";
  var sel = rule;
  if (rule.indexOf("xpath:") === 0) {
    var x = xpathToCss(rule.slice(6)); sel = x.sel; attr = x.attr;
  } else {
    if (sel.indexOf("css:") === 0) sel = sel.slice(4);
    var at = sel.lastIndexOf("@");
    if (at > 0) { attr = sel.slice(at + 1); sel = sel.slice(0, at); }
  }
  var scope = String(html);
  var parts = cssParts(sel);
  for (var i = 0; i < parts.length; i++) {
    var tags = findTags(scope, parts[i]);
    if (!tags.length) return "";
    if (i === parts.length - 1) {
      if (attr) {
        var am = tags[0].attrs.match(
          new RegExp(attr + "\\s*=\\s*[\"']([^\"']*)[\"']", "i"));
        return am ? am[1] : "";
      }
      return stripTags(innerOf(scope, tags[0]));
    }
    scope = innerOf(scope, tags[0]);
  }
  return "";
}
function htmlItems(html, itemRule) {
  // 列表切分：regex 规则取每组第1捕获；css 规则按条目起始位置切片
  html = String(html);
  if (itemRule.indexOf("regex:") === 0) {
    var re = new RegExp(itemRule.slice(6), "g"), out = [], m;
    while ((m = re.exec(html))) out.push(m[1] != null ? m[1] : m[0]);
    return out;
  }
  var sel = itemRule.replace(/^css:/, "");
  if (itemRule.indexOf("xpath:") === 0) sel = xpathToCss(itemRule.slice(6)).sel;
  var parts = cssParts(sel);
  var scope = html;
  for (var i = 0; i < parts.length - 1; i++) {
    var outer = findTags(scope, parts[i]);
    if (!outer.length) return [];
    scope = innerOf(scope, outer[0]);
  }
  var tags = findTags(scope, parts[parts.length - 1]);
  return tags.map(function (t, idx) {
    var end = idx + 1 < tags.length ? tags[idx + 1].start : scope.length;
    return scope.slice(t.start, end);
  });
}
function idFromLink(link) {
  if (ID_REGEX) {
    var m = String(link).match(new RegExp(ID_REGEX));
    if (m) return m[1] != null ? m[1] : m[0];
  }
  return String(link || "");
}
""";

/// 按填写生成完整可导入的 .js 扩展源码（config + 五函数 + 全型骨架）。
String generateExtensionSource(ExtensionTemplateSpec s) {
  final cats = _categories(s.categories);
  final headers = <String, String>{};
  if (s.userAgent.trim().isNotEmpty) headers['User-Agent'] = s.userAgent.trim();
  if (s.referer.trim().isNotEmpty) headers['Referer'] = s.referer.trim();
  for (final line in s.extraHeaders.split('\n')) {
    final i = line.indexOf(':');
    if (i > 0)
      headers[line.substring(0, i).trim()] = line.substring(i + 1).trim();
  }
  final b = StringBuffer();
  b.writeln('// ${_comment(s.name)} —— 茉莉万能写源模板生成（全面版）');
  b.writeln('// 改法：① BASE 站点 ② 各接口 URL 模板 ③ JSON 路径或 HTML 规则');
  b.writeln('// ④ 签名/解密参数。出错看终端调试日志，不静默吞错。');
  b.writeln('// 覆盖不了：滑块/强反爬需网页验证、漫画音视频容器未落地。');
  // 向导规格标记：终端「编辑」回填表单用，勿删（base64 JSON）。
  b.writeln(
    '// moli-wizard-spec: ${base64Encode(utf8.encode(jsonEncode(s.toJson())))}',
  );
  b.writeln('var config = {');
  b.writeln('  id: ${_js(s.id.trim())},');
  b.writeln('  name: ${_js(s.name.trim())},');
  b.writeln(
    '  version: ${_js(s.version.trim().isEmpty ? '1.0.0' : s.version.trim())},',
  );
  b.writeln('  type: "book",');
  if (s.author.trim().isNotEmpty)
    b.writeln('  author: ${_js(s.author.trim())},');
  if (s.description.trim().isNotEmpty) {
    b.writeln('  description: ${_js(s.description.trim())},');
  }
  if (s.note.trim().isNotEmpty) {
    b.writeln('  // 作者注释：终端页显示，不填不显示板块。');
    b.writeln('  note: ${_js(s.note.trim())},');
  }
  b.writeln('  icon: ${_js(s.icon.trim().isEmpty ? '📚' : s.icon.trim())},');
  b.writeln('  permissions: ["network", "storage"],');
  b.writeln('  search: { placeholder: "搜书名或作者" },');
  b.writeln('  categories: [');
  for (final c in cats) {
    if (s.withFilters) {
      b.writeln(
        '    { id: ${_js(c['id']!)}, title: ${_js(c['title']!)}, filters: [',
      );
      for (final f in s.filterFields) {
        b.writeln(_fieldJs(f, '      '));
      }
      b.writeln('    ] },');
    } else {
      b.writeln('    { id: ${_js(c['id']!)}, title: ${_js(c['title']!)} },');
    }
  }
  b.writeln('  ],');
  if (s.withHome) {
    b.writeln('  // 声明式首页：按钮网格+下拉，row 同行 weight 分宽；');
    b.writeln('  // 也可实现 getHome(values) 动态返回字段表。');
    b.writeln('  home: [');
    if (s.homeFields.isNotEmpty) {
      for (final f in s.homeFields) {
        b.writeln(_fieldJs(f, '    '));
      }
    } else {
      for (var i = 0; i < cats.length; i++) {
        b.writeln(
          '    { id: "cat${cats[i]['id']}", title: ${_js(cats[i]['title']!)},'
          ' type: "button", categoryId: ${_js(cats[i]['id']!)}, row: "r${i ~/ 2}" },',
        );
      }
    }
    b.writeln('  ],');
  }
  if (s.withLogin) {
    b.writeln('  // 登录面板：字段/按钮混排，提交 login.submit，');
    b.writeln('  // 按钮 button.tap（ctx.fields 带当前输入）。');
    b.writeln('  login: { title: "账号登录", fields: [');
    for (final f in s.loginFields) {
      b.writeln(_fieldJs(f, '    '));
    }
    if (s.withCaptcha && !s.loginFields.any((f) => f.type == 'captcha')) {
      b.writeln(
        '    { id: "captcha", title: "验证码", label: "验证码",'
        ' type: "captcha", required: true },',
      );
    }
    if (s.withSms) {
      b.writeln(
        '    { id: "smsCode", title: "短信码", label: "短信码",'
        ' type: "text", row: "sms", weight: 2 },',
      );
      b.writeln(
        '    { id: "sendSms", title: "发送短信码", type: "button",'
        ' event: "login.sendSms", row: "sms", weight: 1 },',
      );
    }
    if (s.withRegister) {
      b.writeln(
        '    { id: "register", title: "注册账号", type: "button",'
        ' event: "login.register", row: "reg" },',
      );
      b.writeln(
        '    { id: "logoutBtn", title: "退出登录", type: "button",'
        ' event: "login.logout", row: "reg" },',
      );
    }
    b.writeln('  ] },');
  }
  b.writeln('};');
  b.writeln();
  b.writeln('const BASE = ${_js(_trimSlash(s.baseUrl.trim()))}; // TODO 站点地址');
  b.writeln('const HEADERS = ${jsonEncode(headers)}; // TODO 请求头/UA/Referer');
  b.writeln('const PAGE_SIZE = ${int.tryParse(s.pageSize.trim()) ?? 20};');
  b.writeln('const ID_REGEX = ${_js(s.htmlIdRegex.trim())}; // 链接提取 id');
  if (s.cookiePreset.trim().isNotEmpty) {
    b.writeln('// 预置 Cookie：首次请求前写入本源 cookie jar');
    b.writeln('const COOKIE_PRESET = ${_js(s.cookiePreset.trim())};');
  }
  b.writeln();
  b.write(_helpers);
  // 请求层：签名/重试/超时/编码说明
  b.writeln('// ---- 请求层：签名、重试、超时 ----');
  b.writeln('// 编码：响应头 charset=gbk/gb2312 时软件自动 GBK 解码；');
  b.writeln('// 代理：走系统代理（手机代理软件生效），扩展内不用配。');
  b.writeln('async function signValue(vars) {');
  if (s.signType == 'none') {
    b.writeln('  return ""; // 未启用签名（向导签名步可开 MD5/HMAC/AES 等）');
  } else {
    b.writeln('  // TODO 签名串拼接顺序按接口文档改模板占位');
    b.writeln('  const raw = fillTpl(${_js(s.signTemplate)}, Object.assign({');
    b.writeln('    ts: Math.floor(Date.now() / 1000), tsMs: Date.now(),');
    b.writeln(
      '    deviceId: ${_js(s.deviceId.trim())},'
      ' secret: ${_js(s.signSecret)} }, vars || {}));',
    );
    b.writeln('  console.log("[sign] raw=" + raw);');
    switch (s.signType) {
      case 'md5':
        b.writeln('  return moli.crypto.md5(raw);');
      case 'sha1':
        b.writeln('  return moli.crypto.sha1(raw);');
      case 'sha256':
        b.writeln('  return moli.crypto.sha256(raw);');
      case 'hmacMd5':
        b.writeln(
          '  return await moli.crypto.hmacMd5(${_js(s.signSecret)}, raw);',
        );
      case 'hmacSha1':
        b.writeln(
          '  return await moli.crypto.hmacSha1(${_js(s.signSecret)}, raw);',
        );
      case 'hmacSha256':
        b.writeln(
          '  return await moli.crypto.hmacSha256(${_js(s.signSecret)}, raw);',
        );
      case 'aes':
        b.writeln(
          '  return await moli.crypto.aesEncrypt({ data:'
          ' moli.crypto.base64Encode(raw), key: ${_js(s.signSecret)},'
          ' iv: ${_js(s.decryptIv)}, mode: ${_js(s.decryptMode)} });',
        );
      case 'des':
        b.writeln(
          '  return await moli.crypto.desEncrypt({ data:'
          ' moli.crypto.base64Encode(raw), key: ${_js(s.signSecret)},'
          ' iv: ${_js(s.decryptIv)}, mode: ${_js(s.decryptMode)} });',
        );
      case 'xor':
        b.writeln('  return xorText(raw, ${_js(s.signSecret)});');
      case 'base64':
        b.writeln('  return moli.crypto.base64Encode(raw);');
      default:
        b.writeln('  return moli.crypto.md5(raw);');
    }
  }
  b.writeln('}');
  b.writeln('function xorText(text, key) {');
  b.writeln('  if (!key) return text;');
  b.writeln('  var out = "";');
  b.writeln('  for (var i = 0; i < text.length; i++) {');
  b.writeln(
    '    out += String.fromCharCode(text.charCodeAt(i) ^'
    ' key.charCodeAt(i % key.length));',
  );
  b.writeln('  }');
  b.writeln('  return out;');
  b.writeln('}');
  b.writeln('async function decryptText(text) {');
  if (s.decryptType == 'none') {
    b.writeln('  return text; // 未启用正文解密');
  } else if (s.decryptType == 'xor') {
    b.writeln('  return xorText(text, ${_js(s.decryptKey)}); // TODO XOR 密钥');
  } else if (s.decryptType == 'base64') {
    b.writeln('  return moli.crypto.base64Decode(text);');
  } else {
    final fn = s.decryptType == 'des' ? 'desDecrypt' : 'aesDecrypt';
    b.writeln('  // 密文为 base64；ivPrefix 表示密文前一分组是 IV');
    b.writeln(
      '  const plainB64 = await moli.crypto.$fn({ data: text,'
      ' key: ${_js(s.decryptKey)}, iv: ${_js(s.decryptIv)},'
      ' mode: ${_js(s.decryptMode)}, ivPrefix: ${s.decryptIvPrefix} });',
    );
    b.writeln('  return moli.crypto.base64Decode(plainB64);');
  }
  b.writeln('}');
  b.writeln('let cookieReady = false;');
  b.writeln('async function request(url, options, signVars) {');
  b.writeln('  options = options || {};');
  b.writeln(
    '  options.headers = Object.assign({}, HEADERS, options.headers || {});',
  );
  if (s.cookiePreset.trim().isNotEmpty) {
    b.writeln('  if (!cookieReady) { cookieReady = true;');
    b.writeln('    await moli.setCookie(BASE, COOKIE_PRESET); }');
  }
  if (s.signType != 'none') {
    b.writeln('  const sign = await signValue(signVars || {});');
    if (s.signPlace == 'header') {
      b.writeln('  options.headers[${_js(s.signParam)}] = sign;');
    } else if (s.signPlace == 'body') {
      b.writeln('  // TODO 签名进 body：按接口把 sign 字段并入请求体');
      b.writeln(
        '  console.log("[sign] body 字段 ${_comment(s.signParam)}=" + sign);',
      );
    } else {
      b.writeln(
        '  url += (url.indexOf("?") < 0 ? "?" : "&") +'
        ' ${_js(s.signParam)} + "=" + encodeURIComponent(sign);',
      );
    }
  }
  b.writeln('  const retries = ${int.tryParse(s.retryCount.trim()) ?? 1};');
  b.writeln('  let lastErr;');
  b.writeln('  for (let i = 0; i <= retries; i++) {');
  b.writeln('    try {');
  b.writeln(
    '      console.log("[req] " + (options.method || "GET") + " " + url);',
  );
  b.writeln('      const res = await fetch(absUrl(url), options);');
  if (!s.followRedirect) {
    b.writeln('      // TODO 不跟随重定向需接口层支持，现记录状态码');
    b.writeln('      console.log("[req] status=" + res.status);');
  }
  b.writeln(
    '      if (!res.ok) throw new Error("请求失败 HTTP " + res.status + " " + url);',
  );
  b.writeln('      return res;');
  b.writeln('    } catch (e) { lastErr = e;');
  b.writeln('      console.log("[req] 第" + (i + 1) + "次失败：" + e.message); }');
  b.writeln('  }');
  b.writeln('  throw lastErr;');
  b.writeln('}');
  b.writeln('async function requestJson(url, options, signVars) {');
  b.writeln(
    '  const text = await (await request(url, options, signVars)).text();',
  );
  b.writeln('  try { return JSON.parse(text); } catch (e) {');
  b.writeln('    throw new Error("响应不是 JSON：" + text.slice(0, 200));');
  b.writeln('  }');
  b.writeln('}');
  b.writeln('async function requestHtml(url, options, signVars) {');
  b.writeln('  return await (await request(url, options, signVars)).text();');
  b.writeln('}');
  b.writeln('function postOptions(bodyTpl, vars, bodyType) {');
  b.writeln('  const body = fillTpl(bodyTpl, vars);');
  b.writeln('  if (bodyType === "form") {');
  b.writeln('    return { method: "POST", headers:');
  b.writeln(
    '      { "Content-Type": "application/x-www-form-urlencoded" }, body };',
  );
  b.writeln('  }');
  b.writeln('  return { method: "POST", headers:');
  b.writeln('    { "Content-Type": "application/json" }, body };');
  b.writeln('}');
  b.writeln();
  // 条目映射
  b.writeln('// TODO JSON 字段路径映射');
  b.writeln('function toItem(b) {');
  b.writeln('  return {');
  b.writeln('    id: String(getPath(b, ${_js(s.fieldId)})),');
  b.writeln('    title: String(getPath(b, ${_js(s.fieldTitle)}) || ""),');
  b.writeln('    author: String(getPath(b, ${_js(s.fieldAuthor)}) || ""),');
  b.writeln('    cover: absUrl(getPath(b, ${_js(s.fieldCover)}) || ""),');
  b.writeln('    intro: String(getPath(b, ${_js(s.fieldIntro)}) || ""),');
  b.writeln(
    '    latestChapter: String(getPath(b, ${_js(s.fieldLatest)}) || ""),',
  );
  b.writeln('    status: String(getPath(b, ${_js(s.fieldStatus)}) || ""),');
  b.writeln('    extra: {}');
  b.writeln('  };');
  b.writeln('}');
  b.writeln('function toList(data, listPath) {');
  b.writeln('  const list = getPath(data, listPath);');
  b.writeln('  if (!Array.isArray(list)) throw new Error("列表路径 " + listPath +');
  b.writeln('    " 不是数组，实际：" + JSON.stringify(data).slice(0, 300));');
  b.writeln('  return list.map(toItem).filter(i => i.id && i.title);');
  b.writeln('}');
  b.writeln('// TODO HTML 条目规则（css/regex/xpath）');
  b.writeln('function htmlToItems(html) {');
  b.writeln(
    '  return htmlItems(html, ${_js(s.htmlItemRule)}).map(function (block) {',
  );
  b.writeln('    const link = absUrl(pick(block, ${_js(s.htmlLinkRule)}));');
  b.writeln('    return {');
  b.writeln('      id: idFromLink(link),');
  b.writeln('      title: pick(block, ${_js(s.htmlTitleRule)}),');
  b.writeln('      author: pick(block, ${_js(s.htmlAuthorRule)}),');
  b.writeln('      cover: absUrl(pick(block, ${_js(s.htmlCoverRule)})),');
  b.writeln('      intro: pick(block, ${_js(s.htmlIntroRule)}),');
  b.writeln('      extra: { url: link }');
  b.writeln('    };');
  b.writeln('  }).filter(i => i.id && i.title);');
  b.writeln('}');
  b.writeln();
  // search / explore
  void listFn(
    String name,
    String format,
    String url,
    String method,
    String body,
    String bodyType,
    bool isSearch,
  ) {
    b.writeln(
      isSearch
          ? '// ---- 搜索 {key} {page} {offset} {size} ----'
          : '// ---- 发现 {category} {page}，filters 为筛选选值 ----',
    );
    b.writeln(
      isSearch
          ? 'async function search(key, page) {'
          : 'async function explore(categoryId, filters, page) {',
    );
    b.writeln(
      '  const vars = Object.assign(pageVars(page), '
      '${isSearch ? '{ key: encodeURIComponent(key) }' : '{ category: encodeURIComponent(categoryId) }'});',
    );
    b.writeln('  const url = fillTpl(${_js(url)}, vars);');
    if (!isSearch && s.withFilters) {
      b.writeln(
        '  console.log("[explore] filters=" + JSON.stringify(filters || {}));',
      );
      b.writeln('  // TODO 把 filters 拼进 URL/body，如 &sort=" + filters.sort');
    }
    final opts = method.toUpperCase() == 'POST'
        ? 'postOptions(${_js(body.isEmpty ? (isSearch ? '{"q":"{key}","page":{page}}' : '{"cat":"{category}","page":{page}}') : body)}, vars, ${_js(bodyType)})'
        : 'undefined';
    final signVars = isSearch
        ? '{ key: key, page: page }'
        : '{ category: categoryId, page: page }';
    if (format == 'html') {
      b.writeln('  const html = await requestHtml(url, $opts, $signVars);');
      b.writeln('  const items = htmlToItems(html);');
      b.writeln(
        '  if (!items.length) throw new Error("HTML 列表无条目，检查条目规则，页面前 300 字：" + html.slice(0, 300));',
      );
      b.writeln('  return items;');
    } else {
      b.writeln('  const data = await requestJson(url, $opts, $signVars);');
      b.writeln(
        '  return toList(data, ${_js(s.searchListPath)}); // TODO 列表路径',
      );
    }
    b.writeln('}');
    b.writeln();
  }

  listFn(
    'search',
    s.searchFormat,
    s.searchUrl,
    s.searchMethod,
    s.searchBody,
    s.searchBodyType,
    true,
  );
  listFn(
    'explore',
    s.exploreFormat,
    s.exploreUrl,
    s.exploreMethod,
    s.exploreBody,
    s.searchBodyType,
    false,
  );
  // detail
  b.writeln('// ---- 详情 ----');
  b.writeln('async function getDetail(item) {');
  b.writeln(
    '  const url = fillTpl(${_js(s.detailUrl)}, { id: encodeURIComponent(item.id) });',
  );
  if (s.detailFormat == 'html') {
    b.writeln(
      '  const html = await requestHtml(url, undefined, { id: item.id });',
    );
    b.writeln('  return Object.assign({}, item, {');
    b.writeln(
      '    title: pick(html, ${_js(s.htmlDetailTitleRule)}) || item.title,',
    );
    b.writeln(
      '    author: pick(html, ${_js(s.htmlDetailAuthorRule)}) || item.author,',
    );
    b.writeln(
      '    cover: absUrl(pick(html, ${_js(s.htmlDetailCoverRule)})) || item.cover,',
    );
    b.writeln(
      '    intro: pick(html, ${_js(s.htmlDetailIntroRule)}) || item.intro',
    );
    b.writeln('  });');
  } else {
    b.writeln(
      '  const data = await requestJson(url, undefined, { id: item.id });',
    );
    b.writeln(
      '  const book = getPath(data, ${_js(s.detailPath)}) || data; // TODO 详情路径',
    );
    b.writeln('  return Object.assign({}, item, toItem(book));');
  }
  b.writeln('}');
  b.writeln();
  // chapters
  b.writeln('// ---- 目录 ----');
  b.writeln('async function getChapters(item) {');
  b.writeln(
    '  const url = fillTpl(${_js(s.chaptersUrl)}, { id: encodeURIComponent(item.id) });',
  );
  if (s.chaptersFormat == 'html') {
    b.writeln(
      '  const html = await requestHtml(url, undefined, { id: item.id });',
    );
    b.writeln(
      '  const chapters = htmlItems(html, ${_js(s.htmlChapterItemRule)}).map(function (block) {',
    );
    b.writeln(
      '    const link = absUrl(pick(block, ${_js(s.htmlChapterLinkRule)}));',
    );
    b.writeln('    return { id: idFromLink(link),');
    b.writeln('      title: pick(block, ${_js(s.htmlChapterTitleRule)}),');
    b.writeln('      extra: { url: link } };');
    b.writeln('  }).filter(c => c.id && c.title);');
    b.writeln('  if (!chapters.length) throw new Error("目录无章节，检查目录规则");');
    b.writeln('  return chapters;');
  } else {
    b.writeln(
      '  const data = await requestJson(url, undefined, { id: item.id });',
    );
    b.writeln(
      '  const list = getPath(data, ${_js(s.chapterListPath)}); // TODO 目录路径',
    );
    b.writeln(
      '  if (!Array.isArray(list)) throw new Error("目录不是数组：" + JSON.stringify(data).slice(0, 300));',
    );
    b.writeln('  return list.map(c => ({');
    b.writeln('    id: String(getPath(c, ${_js(s.chapterIdPath)})),');
    b.writeln(
      '    title: String(getPath(c, ${_js(s.chapterTitlePath)}) || ""),',
    );
    b.writeln('    extra: {}');
    b.writeln('  }));');
  }
  b.writeln('}');
  b.writeln();
  // content
  b.writeln('// ---- 正文（支持解密与分页拼接）----');
  b.writeln('async function getContent(chapter, item) {');
  b.writeln(
    '  let url = (chapter.extra && chapter.extra.url) || fillTpl(${_js(s.contentUrl)},',
  );
  b.writeln(
    '    { chapterId: encodeURIComponent(chapter.id), id: encodeURIComponent(item.id) });',
  );
  b.writeln('  const parts = [];');
  b.writeln('  for (let guard = 0; guard < 20 && url; guard++) {');
  if (s.contentFormat == 'html' || s.contentRegex.trim().isNotEmpty) {
    b.writeln(
      '    const html = await requestHtml(url, undefined, { id: item.id });',
    );
    if (s.contentRegex.trim().isNotEmpty) {
      b.writeln(
        '    const m = html.match(new RegExp(${_js(s.contentRegex.trim())}));',
      );
      b.writeln(
        '    if (!m) throw new Error("正文正则未匹配，页面前 300 字：" + html.slice(0, 300));',
      );
      b.writeln('    parts.push(stripTags(await decryptText(m[1])));');
    } else {
      b.writeln('    const raw = pick(html, ${_js(s.htmlContentRule)});');
      b.writeln(
        '    if (!raw) throw new Error("正文规则未匹配，页面前 300 字：" + html.slice(0, 300));',
      );
      b.writeln('    parts.push(stripTags(await decryptText(raw)));');
    }
    if (s.contentNextRegex.trim().isNotEmpty) {
      b.writeln(
        '    const next = html.match(new RegExp(${_js(s.contentNextRegex.trim())}));',
      );
      b.writeln('    url = next ? absUrl(next[1]) : ""; // 正文下一页');
    } else {
      b.writeln('    url = "";');
    }
  } else {
    b.writeln(
      '    const data = await requestJson(url, undefined, { id: item.id });',
    );
    b.writeln(
      '    const text = getPath(data, ${_js(s.contentPath)}); // TODO 正文路径',
    );
    b.writeln(
      '    if (!text) throw new Error("正文为空（可能付费章或路径不对）：" + JSON.stringify(data).slice(0, 300));',
    );
    b.writeln('    parts.push(stripTags(await decryptText(String(text))));');
    b.writeln('    url = ""; // TODO 接口分页时把下一页地址赋给 url');
  }
  b.writeln('  }');
  b.writeln('  return parts.join("\\n\\n");');
  b.writeln('}');
  if (s.withFilters) {
    b.writeln();
    b.writeln('// 动态筛选（可选）：变更后调用返回新字段表实现联动');
    b.writeln('async function getFilters(categoryId, filters) {');
    b.writeln('  return config.categories[0].filters; // TODO 按 filters 返回');
    b.writeln('}');
    b.writeln('moli.event.on("filter.change", async function (ctx) {');
    b.writeln('  console.log("[filter] " + JSON.stringify(ctx));');
    b.writeln('  return {}; // 可返回 {values} 或 {filters}');
    b.writeln('});');
  }
  if (s.withHome) {
    b.writeln();
    b.writeln('// 动态首页（可选）：返回字段表；按钮事件统一入口');
    b.writeln('async function getHome(values) {');
    b.writeln('  return config.home; // TODO 按 values 动态增删按钮');
    b.writeln('}');
    b.writeln('moli.event.on("home.change", async function (ctx) {');
    b.writeln('  console.log("[home] " + JSON.stringify(ctx)); return {};');
    b.writeln('});');
  }
  b.writeln();
  b.writeln('// 通用按钮事件：home/筛选/登录按钮无 categoryId 时走这里');
  b.writeln('moli.event.on("button.tap", async function (ctx) {');
  b.writeln('  console.log("[button] " + ctx.buttonId + " fields=" +');
  b.writeln('    JSON.stringify(ctx.fields || {}));');
  b.writeln('  // TODO 按 ctx.buttonId 分发；可返回 {message}/{categoryId,filters}');
  b.writeln('  return { message: "已点击 " + ctx.buttonId };');
  b.writeln('});');
  if (s.withLogin) {
    b.writeln();
    if (s.withCaptcha) {
      b.writeln('// 动态码：带本源 Cookie 拉图，点图刷新');
      b.writeln('async function getCaptcha(fieldId, values) {');
      b.writeln('  return { url: absUrl(${_js(s.captchaUrl)}) +');
      b.writeln(
        '    (${_js(s.captchaUrl)}.indexOf("?") < 0 ? "?" : "&") + "t=" + Date.now() };',
      );
      b.writeln('}');
      b.writeln();
    }
    if (s.withSms) {
      b.writeln('moli.event.on("login.sendSms", async function (ctx) {');
      b.writeln('  // TODO 发短信接口，ctx.fields 带账号/手机号');
      b.writeln('  await requestJson(${_js(s.smsUrl)}, postOptions(');
      b.writeln('    JSON.stringify(ctx.fields), {}, "json"));');
      b.writeln('  return { success: true, message: "短信码已发送" };');
      b.writeln('});');
    }
    if (s.withRegister) {
      b.writeln('moli.event.on("login.register", async function (ctx) {');
      b.writeln('  // TODO 注册接口');
      b.writeln('  await requestJson(${_js(s.registerUrl)}, postOptions(');
      b.writeln('    JSON.stringify(ctx.fields), {}, "json"));');
      b.writeln('  return { success: true, message: "注册成功，请登录" };');
      b.writeln('});');
    }
    b.writeln('moli.event.on("login.submit", async function (ctx) {');
    b.writeln('  const f = ctx.fields; // 全部登录字段含验证码/短信码');
    b.writeln('  // TODO 登录接口：成功存 localStorage，失败抛错');
    b.writeln('  const data = await requestJson(${_js(s.loginUrl)},');
    b.writeln(
      '    postOptions(JSON.stringify(f), {}, ${_js(s.loginBodyType)}));',
    );
    b.writeln(
      '  localStorage.setItem("user", f.username || f.phone || "已登录");',
    );
    b.writeln('  return { success: true, message: "登录成功" };');
    b.writeln('});');
    b.writeln('moli.event.on("login.check", async function () {');
    b.writeln('  const user = localStorage.getItem("user");');
    b.writeln('  return { loggedIn: !!user, username: user || undefined };');
    b.writeln('});');
    b.writeln('moli.event.on("login.logout", async function () {');
    b.writeln('  localStorage.removeItem("user");');
    b.writeln('  return { success: true, message: "已登出" };');
    b.writeln('});');
  }
  return b.toString();
}

/// 从现有扩展源码回填向导规格。返回 (规格, 是否模板精确回填)。
/// 模板生成（含标记）精确回填；非模板按 config 与代码特征启发式
/// 回填能填多少填多少，调用方须提示且保留原源码编辑路径。
(ExtensionTemplateSpec, bool) wizardSpecFromScript(
  String script,
  ExtensionConfig config,
) {
  final marker = RegExp(r'// moli-wizard-spec: ([A-Za-z0-9+/=]+)')
      .firstMatch(script);
  if (marker != null) {
    try {
      final json = jsonDecode(
        utf8.decode(base64Decode(marker.group(1)!)),
      ) as Map<String, dynamic>;
      return (ExtensionTemplateSpec.fromJson(json), true);
    } catch (_) {
      // 标记损坏则走启发式，不静默丢弃原源码（调用方提示）。
    }
  }
  final s = ExtensionTemplateSpec()
    ..name = config.name
    ..id = config.id
    ..author = config.author ?? ''
    ..version = config.version
    ..description = config.description ?? ''
    ..note = config.note ?? ''
    ..icon = config.icon ?? '📚'
    ..categories = config.categories
        .map((c) => '${c.id}=${c.title}')
        .join('\n');
  final base = RegExp('const BASE\\s*=\\s*["\']([^"\']+)["\']')
      .firstMatch(script);
  if (base != null) s.baseUrl = base.group(1)!;
  final urls = RegExp('fillTpl\\(\\s*"([^"]+)"')
      .allMatches(script)
      .map((m) => m.group(1)!)
      .toList();
  if (urls.isNotEmpty) s.searchUrl = urls[0];
  if (urls.length > 1) s.exploreUrl = urls[1];
  if (urls.length > 2) s.detailUrl = urls[2];
  if (urls.length > 3) s.chaptersUrl = urls[3];
  if (urls.length > 4) s.contentUrl = urls[4];
  if (script.contains('htmlToItems')) {
    s.searchFormat = 'html';
    s.exploreFormat = 'html';
  }
  if (script.contains('login.submit') || config.login != null) {
    s.withLogin = true;
    final fields = ExtensionPanelField.parseList(config.login?['fields']);
    if (fields.isNotEmpty) {
      s.loginFields = fields.map(PanelFieldSpec.fromPanelField).toList();
    }
    s.withCaptcha =
        script.contains('getCaptcha') || fields.any((f) => f.type == 'captcha');
    s.withSms = script.contains('login.sendSms');
    s.withRegister = script.contains('login.register');
  }
  final filterFields = config.categories.isNotEmpty
      ? config.categories.first.filterFields
      : ExtensionPanelField.parseList(config.filters);
  if (filterFields.isNotEmpty) {
    s.withFilters = true;
    s.filterFields = filterFields.map(PanelFieldSpec.fromPanelField).toList();
  }
  if (config.home.isNotEmpty) {
    s.withHome = true;
    s.homeFields = ExtensionPanelField.parseList(config.home)
        .map(PanelFieldSpec.fromPanelField)
        .toList();
  }
  for (final t in [
    'hmacSha256',
    'hmacMd5',
    'hmacSha1',
    'md5',
    'sha256',
    'sha1',
  ]) {
    if (script.contains('moli.crypto.$t')) {
      s.signType = t;
      break;
    }
  }
  if (script.contains('aesDecrypt')) s.decryptType = 'aes';
  if (script.contains('desDecrypt')) s.decryptType = 'des';
  return (s, false);
}
