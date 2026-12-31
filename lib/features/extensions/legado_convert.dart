import 'dart:convert';

/// 阅读（Legado）JSON 书源自动转 JS 扩展。
///
/// 导入文件/链接/粘贴内容是阅读书源 JSON（单个对象或数组）时，
/// 自动生成一个自带规则引擎的 JS 扩展再走正常导入：发现分类与
/// 登录面板按原源声明原样映射（顺序、layout_flexBasisPercent
/// 权重、按钮 action），规则支持默认（JSoup）/XPath/JSONPath/
/// JS/正则替换/&&/||/%%/@put/@get/{{}}，java.* 常用 API 兼容
/// （ajax 同步语义用预取重跑模拟）。多源数组转聚合扩展，
/// 子源切换与扇出由软件负责。需要 WebView 嗅探或 Java 类的
/// 规则明确报错，不静默吞。
///
/// 不是阅读 JSON 时返回 null，原样按 JS 扩展处理。
String? tryConvertLegadoJson(String text) {
  final trimmed = text.trim();
  if (!trimmed.startsWith('[') && !trimmed.startsWith('{')) return null;
  Object? decoded;
  try {
    decoded = jsonDecode(trimmed);
  } catch (_) {
    return null;
  }
  final list = decoded is List ? decoded : [decoded];
  final sources = <Map<String, dynamic>>[];
  for (final e in list) {
    if (e is! Map) return null;
    final map = e.cast<String, dynamic>();
    if (!map.containsKey('bookSourceName') &&
        !map.containsKey('bookSourceUrl') &&
        !map.containsKey('ruleSearch')) {
      return null;
    }
    sources.add(map);
  }
  if (sources.isEmpty) return null;
  final names = sources
      .map((s) => '${s['bookSourceName'] ?? '阅读书源'}')
      .join('、');
  return '// 由阅读 JSON 自动转换：$names\n'
      '// 发现/登录按原源布局，规则由内置引擎执行；'
      '重新导入原 JSON 即可更新。\n'
      'var __LEGADO_SOURCES = ${jsonEncode(sources)};\n'
      '$_legadoEngineJs';
}

const String _legadoEngineJs = r'''
// ---- 茉莉内置阅读(Legado)规则引擎：JSON 书源自动转 JS 扩展 ----
// 发现分类/登录面板按原源声明原样映射（权重=layout_flexBasisPercent）；
// 规则支持默认(JSoup)/XPath/JSONPath/JS/正则替换/&&/||/%%/@put/@get/{{}}。
var __L = { states: [], active: -1 };
function __lStr(v) { return v === undefined || v === null ? '' : String(v); }
function __lTrim(v) { return __lStr(v).trim(); }
function __lBase(src) {
  return __lStr(src.bookSourceUrl).split('##')[0].trim().replace(/\/+$/, '');
}
function __lType(src) {
  var t = src.bookSourceType;
  if (t === 1 || t === '1') return 'audio';
  if (t === 2 || t === '2') return 'comic';
  if (t === 4 || t === '4') return 'video';
  return 'book';
}
function __lState(i) {
  if (!__L.states[i]) {
    var src = __LEGADO_SOURCES[i];
    __L.states[i] = { i: i, src: src, base: __lBase(src), vars: {}, header: null, libLoaded: false };
  }
  return __L.states[i];
}
function __lAbs(st, url, base) {
  url = __lTrim(url);
  if (!url) return '';
  if (/^(https?:|data:)/i.test(url)) return url;
  var b = base || st.base;
  try { return new URL(url, b.replace(/\/?$/, '/')).toString(); } catch (e) { return url; }
}
function __lStoreKey(st, kind) { return 'legado:' + kind + ':' + st.base; }
function __lGetJson(key, def) {
  try { var v = localStorage.getItem(key); return v ? JSON.parse(v) : def; } catch (e) { return def; }
}
function __lSetJson(key, v) { try { localStorage.setItem(key, JSON.stringify(v)); } catch (e) {} }

// ---- HTML 解析（无 DOM 环境的轻量树）----
var __L_VOID = { br:1, hr:1, img:1, input:1, meta:1, link:1, area:1, base:1, col:1, embed:1, source:1, track:1, wbr:1 };
function __lDecodeEntities(s) {
  return __lStr(s).replace(/&(#x?[0-9a-fA-F]+|[a-zA-Z]+);/g, function (m, e) {
    if (e[0] === '#') {
      var n = e[1] === 'x' || e[1] === 'X' ? parseInt(e.slice(2), 16) : parseInt(e.slice(1), 10);
      return isNaN(n) ? m : String.fromCodePoint(n);
    }
    var map = { amp:'&', lt:'<', gt:'>', quot:'"', apos:"'", nbsp:' ', copy:'©', reg:'®', hellip:'…', mdash:'—', ndash:'–', ldquo:'“', rdquo:'”', lsquo:'‘', rsquo:'’' };
    return map[e] !== undefined ? map[e] : m;
  });
}
function __lParseHtml(html) {
  var root = { tag: '#root', attrs: {}, children: [], parent: null };
  var stack = [root];
  var re = /<!--[\s\S]*?-->|<!\[CDATA\[([\s\S]*?)\]\]>|<(\/?)([a-zA-Z][\w:-]*)((?:\s+[^<>]*?)?)(\/?)>|([^<]+)/g;
  var m;
  while ((m = re.exec(html)) !== null) {
    var top = stack[stack.length - 1];
    if (m[1] !== undefined) { top.children.push({ tag: '#text', text: m[1], attrs: {}, children: [], parent: top }); continue; }
    if (m[6] !== undefined) { top.children.push({ tag: '#text', text: __lDecodeEntities(m[6]), attrs: {}, children: [], parent: top }); continue; }
    if (!m[3]) continue;
    var tag = m[3].toLowerCase();
    if (m[2] === '/') {
      for (var i = stack.length - 1; i > 0; i--) {
        if (stack[i].tag === tag) { stack.length = i; break; }
      }
      continue;
    }
    var attrs = {};
    var attrRe = /([\w:-]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>]+)))?/g, am;
    var attrStr = m[4] || '';
    while ((am = attrRe.exec(attrStr)) !== null) {
      attrs[am[1].toLowerCase()] = __lDecodeEntities(am[2] !== undefined ? am[2] : (am[3] !== undefined ? am[3] : (am[4] || '')));
    }
    var node = { tag: tag, attrs: attrs, children: [], parent: top };
    top.children.push(node);
    if (tag === 'script' || tag === 'style') {
      var close = html.toLowerCase().indexOf('</' + tag, re.lastIndex);
      var end = close < 0 ? html.length : close;
      node.children.push({ tag: '#text', text: html.slice(re.lastIndex, end), attrs: {}, children: [], parent: node });
      re.lastIndex = end;
      continue;
    }
    if (!__L_VOID[tag] && m[5] !== '/' && !/\/\s*$/.test(attrStr)) stack.push(node);
  }
  return root;
}
function __lText(node, own) {
  if (!node) return '';
  if (node.tag === '#text') return node.text || '';
  var out = '';
  for (var i = 0; i < node.children.length; i++) {
    var c = node.children[i];
    if (own && c.tag !== '#text') continue;
    out += __lText(c, false);
    if (!own && /^(p|div|br|li|tr|h[1-6])$/.test(c.tag)) out += '\n';
  }
  return out;
}
function __lHtml(node) {
  if (!node) return '';
  if (node.tag === '#text') return node.text || '';
  var inner = node.children.map(__lHtml).join('');
  if (node.tag === '#root') return inner;
  var attrs = Object.keys(node.attrs).map(function (k) { return ' ' + k + '="' + __lStr(node.attrs[k]).replace(/"/g, '&quot;') + '"'; }).join('');
  return '<' + node.tag + attrs + '>' + inner + '</' + node.tag + '>';
}
function __lDescendants(node, out) {
  out = out || [];
  if (!node || !node.children) return out;
  for (var i = 0; i < node.children.length; i++) {
    var c = node.children[i];
    if (c.tag !== '#text') { out.push(c); __lDescendants(c, out); }
  }
  return out;
}
function __lMatchSimple(node, sel) {
  if (node.tag === '#text' || node.tag === '#root') return false;
  var rest = sel;
  var tagM = rest.match(/^([a-zA-Z][\w-]*|\*)/);
  if (tagM) {
    if (tagM[1] !== '*' && node.tag !== tagM[1].toLowerCase()) return false;
    rest = rest.slice(tagM[1].length);
  }
  while (rest) {
    var m;
    if ((m = rest.match(/^\.([\w-]+)/))) {
      var cls = __lStr(node.attrs['class']).split(/\s+/);
      if (cls.indexOf(m[1]) < 0) return false;
    } else if ((m = rest.match(/^#([\w-]+)/))) {
      if (node.attrs.id !== m[1]) return false;
    } else if ((m = rest.match(/^\[([\w:-]+)(?:([*^$~|]?=)(?:"([^"]*)"|'([^']*)'|([^\]]*)))?\]/))) {
      var v = node.attrs[m[1].toLowerCase()];
      if (v === undefined) return false;
      if (m[2]) {
        var want = m[3] !== undefined ? m[3] : (m[4] !== undefined ? m[4] : m[5]);
        if (m[2] === '=' && v !== want) return false;
        if (m[2] === '*=' && v.indexOf(want) < 0) return false;
        if (m[2] === '^=' && v.indexOf(want) !== 0) return false;
        if (m[2] === '$=' && v.slice(-want.length) !== want) return false;
      }
    } else if ((m = rest.match(/^:(first-child|last-child|nth-child\((\d+)\))/))) {
      var sibs = node.parent ? node.parent.children.filter(function (c) { return c.tag !== '#text'; }) : [node];
      var idx = sibs.indexOf(node);
      if (m[1] === 'first-child' && idx !== 0) return false;
      if (m[1] === 'last-child' && idx !== sibs.length - 1) return false;
      if (m[2] && idx !== parseInt(m[2], 10) - 1) return false;
    } else return false;
    rest = rest.slice(m[0].length);
  }
  return true;
}
function __lSelect(nodes, selector) {
  // 支持 descendant(空格) 与 child(>) 组合
  var parts = selector.trim().split(/\s*(>)\s*|\s+/).filter(function (x) { return x !== undefined && x !== ''; });
  var current = nodes;
  var childOnly = false;
  for (var p = 0; p < parts.length; p++) {
    if (parts[p] === '>') { childOnly = true; continue; }
    var sel = parts[p];
    var next = [];
    current.forEach(function (n) {
      var pool = childOnly ? n.children.filter(function (c) { return c.tag !== '#text'; }) : __lDescendants(n);
      pool.forEach(function (c) { if (__lMatchSimple(c, sel)) next.push(c); });
    });
    current = next;
    childOnly = false;
  }
  return current;
}
function __lIndexFilter(list, spec) {
  // spec: 0 / -1 / 0:3 / !0 / 0,2
  if (spec === undefined || spec === null || spec === '') return list;
  spec = __lStr(spec);
  if (spec[0] === '!') {
    var drop = {};
    spec.slice(1).split(',').forEach(function (x) { drop[parseInt(x, 10)] = 1; });
    return list.filter(function (_, i) { return !drop[i] && !drop[i - list.length]; });
  }
  if (spec.indexOf(':') >= 0) {
    var ab = spec.split(':');
    var a = ab[0] === '' ? 0 : parseInt(ab[0], 10);
    var b = ab[1] === '' || ab[1] === undefined ? list.length : parseInt(ab[1], 10);
    if (a < 0) a += list.length;
    if (b < 0) b += list.length;
    return list.slice(a, b);
  }
  var idxs = spec.split(',').map(function (x) { return parseInt(x, 10); });
  return idxs.map(function (i) { return list[i < 0 ? i + list.length : i]; }).filter(function (x) { return x !== undefined; });
}
// JSoup 默认规则一步：class.x / id.x / tag.x / text.词 / children / 选择器，带索引后缀
function __lJsoupStep(nodes, step) {
  var indexSpec = null;
  var m = step.match(/\[([^\]]*)\]\s*$/);
  if (m && !/^\[/.test(step)) { indexSpec = m[1]; step = step.slice(0, m.index); }
  var out = [];
  var kw;
  if ((kw = step.match(/^class\.([\w-]+)(?:\.(-?\d+))?$/))) {
    out = __lSelect(nodes, '.' + kw[1]);
    if (kw[2] !== undefined) indexSpec = kw[2];
  } else if ((kw = step.match(/^id\.([\w-]+)(?:\.(-?\d+))?$/))) {
    out = __lSelect(nodes, '#' + kw[1]);
    if (kw[2] !== undefined) indexSpec = kw[2];
  } else if ((kw = step.match(/^tag\.([\w-]+)(?:\.(-?\d+))?$/))) {
    out = __lSelect(nodes, kw[1]);
    if (kw[2] !== undefined) indexSpec = kw[2];
  } else if ((kw = step.match(/^text\.(.+)$/))) {
    nodes.forEach(function (n) {
      __lDescendants(n).forEach(function (c) {
        if (__lText(c, true).indexOf(kw[1]) >= 0) out.push(c);
      });
    });
  } else if (step === 'children') {
    nodes.forEach(function (n) { n.children.forEach(function (c) { if (c.tag !== '#text') out.push(c); }); });
  } else {
    out = __lSelect(nodes, step);
  }
  return __lIndexFilter(out, indexSpec);
}
function __lJsoup(content, rule, wantList) {
  var nodes = content && content.tag ? [content] : [__lParseHtml(__lStr(content))];
  var steps = rule.split('@').filter(function (s) { return s !== ''; });
  var terminal = null;
  if (steps.length) {
    var last = steps[steps.length - 1];
    if (/^(text|textNodes|ownText|html|all)$/.test(last) || (/^[a-zA-Z][\w:-]*$/.test(last) && !/^(class|id|tag|text|children)\./.test(last) && steps.length > 1 && !__lSelect(nodes, last).length)) {
      terminal = last; steps.pop();
    } else if (/^(text|textNodes|ownText|html|all)$/.test(last)) {
      terminal = last; steps.pop();
    }
  }
  var current = nodes;
  for (var i = 0; i < steps.length; i++) current = __lJsoupStep(current, steps[i]);
  if (!terminal) return wantList ? current : current.map(function (n) { return __lText(n).trim(); });
  var vals = current.map(function (n) {
    if (terminal === 'text' || terminal === 'textNodes') return __lText(n).replace(/[ \t]+/g, ' ').trim();
    if (terminal === 'ownText') return __lText(n, true).trim();
    if (terminal === 'html' || terminal === 'all') return __lHtml(n);
    return __lStr(n.attrs[terminal.toLowerCase()]);
  });
  return wantList ? vals : vals;
}
// ---- JSONPath 子集 ----
function __lJsonPath(data, rule) {
  var expr = rule.trim();
  if (expr === '$') return [data];
  var tokens = [];
  var i = 1;
  while (i < expr.length) {
    if (expr.startsWith('..', i)) {
      i += 2;
      var nm = expr.slice(i).match(/^[\w$-]+|\*/);
      if (!nm) break;
      tokens.push({ deep: nm[0] }); i += nm[0].length;
    } else if (expr[i] === '.') {
      i++;
      var nm2 = expr.slice(i).match(/^[\w$-]+|\*/);
      if (!nm2) break;
      tokens.push({ key: nm2[0] }); i += nm2[0].length;
    } else if (expr[i] === '[') {
      var end = expr.indexOf(']', i);
      if (end < 0) break;
      var inner = expr.slice(i + 1, end).trim();
      if (inner === '*') tokens.push({ key: '*' });
      else if (/^-?\d+$/.test(inner)) tokens.push({ index: parseInt(inner, 10) });
      else if (/^'.*'$/.test(inner) || /^".*"$/.test(inner)) tokens.push({ key: inner.slice(1, -1) });
      else if (inner.startsWith('?(')) tokens.push({ filter: inner.slice(2, -1) });
      else if (inner.indexOf(':') >= 0) tokens.push({ slice: inner });
      i = end + 1;
    } else break;
  }
  var current = [data];
  tokens.forEach(function (t) {
    var next = [];
    current.forEach(function (v) {
      if (t.key !== undefined) {
        if (t.key === '*') {
          if (Array.isArray(v)) next.push.apply(next, v);
          else if (v && typeof v === 'object') Object.keys(v).forEach(function (k) { next.push(v[k]); });
        } else if (v && typeof v === 'object' && v[t.key] !== undefined) next.push(v[t.key]);
      } else if (t.index !== undefined) {
        if (Array.isArray(v)) { var x = v[t.index < 0 ? v.length + t.index : t.index]; if (x !== undefined) next.push(x); }
      } else if (t.slice !== undefined) {
        if (Array.isArray(v)) next.push.apply(next, __lIndexFilter(v, t.slice));
      } else if (t.deep !== undefined) {
        (function walk(o) {
          if (!o || typeof o !== 'object') return;
          if (t.deep === '*') { Object.keys(o).forEach(function (k) { next.push(o[k]); walk(o[k]); }); }
          else { if (o[t.deep] !== undefined) next.push(o[t.deep]); Object.keys(o).forEach(function (k) { walk(o[k]); }); }
        })(v);
      } else if (t.filter !== undefined) {
        if (Array.isArray(v)) v.forEach(function (item) {
          try {
            var fn = new Function('@', 'return (' + t.filter.replace(/@/g, 'arguments[0]') + ')');
            if (fn(item)) next.push(item);
          } catch (e) {}
        });
      }
    });
    current = next;
  });
  return current;
}
// ---- XPath 子集 ----
function __lXPath(content, rule) {
  var root = content && content.tag ? content : __lParseHtml(__lStr(content));
  var expr = rule.trim();
  var current = [root];
  var steps = [];
  var i = 0, deep = false;
  while (i < expr.length) {
    if (expr.startsWith('//', i)) { deep = true; i += 2; }
    else if (expr[i] === '/') { deep = false; i += 1; }
    else if (expr.startsWith('./', i)) { i += 2; }
    else if (expr[i] === '.') { i += 1; continue; }
    var start = i, depth = 0;
    while (i < expr.length && (depth > 0 || expr[i] !== '/')) {
      if (expr[i] === '[') depth++;
      if (expr[i] === ']') depth--;
      i++;
    }
    var step = expr.slice(start, i);
    if (step) steps.push({ deep: deep, step: step });
    deep = false;
  }
  var vals = null;
  for (var s = 0; s < steps.length; s++) {
    var st = steps[s];
    if (st.step === 'text()') { vals = current.map(function (n) { return __lText(n).trim(); }); break; }
    if (st.step[0] === '@') {
      var attr = st.step.slice(1);
      vals = current.map(function (n) { return __lStr(n.attrs[attr.toLowerCase()]); });
      break;
    }
    var predM = st.step.match(/^([\w*-]+)((?:\[[^\]]*\])*)$/);
    if (!predM) return [];
    var tag = predM[1].toLowerCase();
    var preds = [];
    var predRe = /\[([^\]]*)\]/g, pm;
    while ((pm = predRe.exec(predM[2])) !== null) preds.push(pm[1]);
    var next = [];
    current.forEach(function (n) {
      var pool = st.deep ? __lDescendants(n) : n.children.filter(function (c) { return c.tag !== '#text'; });
      pool.forEach(function (c) { if (tag === '*' || c.tag === tag) next.push(c); });
    });
    preds.forEach(function (p) {
      p = p.trim();
      var am;
      if (/^\d+$/.test(p)) next = __lIndexFilter(next, String(parseInt(p, 10) - 1));
      else if (p === 'last()') next = __lIndexFilter(next, '-1');
      else if ((am = p.match(/^@([\w:-]+)\s*=\s*['"]([^'"]*)['"]$/))) next = next.filter(function (n) { return n.attrs[am[1].toLowerCase()] === am[2]; });
      else if ((am = p.match(/^contains\(@([\w:-]+)\s*,\s*['"]([^'"]*)['"]\)$/))) next = next.filter(function (n) { return __lStr(n.attrs[am[1].toLowerCase()]).indexOf(am[2]) >= 0; });
      else if ((am = p.match(/^contains\(text\(\)\s*,\s*['"]([^'"]*)['"]\)$/))) next = next.filter(function (n) { return __lText(n).indexOf(am[1]) >= 0; });
      else if ((am = p.match(/^@([\w:-]+)$/))) next = next.filter(function (n) { return n.attrs[am[1].toLowerCase()] !== undefined; });
    });
    current = next;
  }
  return vals !== null ? vals : current;
}
// ---- source / cookie / cache / java 兼容层 ----
function __lSourceObj(st) {
  return {
    bookSourceName: st.src.bookSourceName, bookSourceUrl: st.src.bookSourceUrl,
    bookSourceType: st.src.bookSourceType, bookSourceGroup: st.src.bookSourceGroup,
    getVariable: function () { return localStorage.getItem(__lStoreKey(st, 'var')) || ''; },
    setVariable: function (v) { localStorage.setItem(__lStoreKey(st, 'var'), __lStr(v)); },
    getLoginInfoMap: function () { return __lGetJson(__lStoreKey(st, 'login'), {}); },
    putLoginInfo: function (k, v) { var m = this.getLoginInfoMap(); m[k] = v; __lSetJson(__lStoreKey(st, 'login'), m); },
    removeLoginInfo: function () { localStorage.removeItem(__lStoreKey(st, 'login')); },
    getHeaderMap: function () { return st.header || {}; },
    getKey: function () { return st.base; }
  };
}
function __lCookieObj(st) {
  return {
    getCookie: function (url) {
      var jar = __lGetJson(__lStoreKey(st, 'cookies'), {});
      try { return jar[new URL(__lAbs(st, url)).host] || ''; } catch (e) { return ''; }
    },
    setCookie: function (url, cookie) {
      var jar = __lGetJson(__lStoreKey(st, 'cookies'), {});
      try { jar[new URL(__lAbs(st, url)).host] = __lStr(cookie); } catch (e) {}
      __lSetJson(__lStoreKey(st, 'cookies'), jar);
      if (typeof moli !== 'undefined') moli.http.setCookie(__lAbs(st, url), __lStr(cookie)).catch(function () {});
    },
    removeCookie: function (url) { this.setCookie(url, ''); }
  };
}
function __lCacheObj(st) {
  return {
    get: function (k) { var v = localStorage.getItem(__lStoreKey(st, 'cache') + ':' + k); return v === null ? null : v; },
    put: function (k, v) { localStorage.setItem(__lStoreKey(st, 'cache') + ':' + k, __lStr(v)); },
    delete: function (k) { localStorage.removeItem(__lStoreKey(st, 'cache') + ':' + k); }
  };
}
function __lBytesToB64(bytes) {
  var bin = '';
  for (var i = 0; i < bytes.length; i++) bin += String.fromCharCode(bytes[i] & 0xff);
  return btoa(bin);
}
function __lB64ToBytes(b64) {
  var bin = atob(__lStr(b64).replace(/\s/g, ''));
  var out = [];
  for (var i = 0; i < bin.length; i++) out.push(bin.charCodeAt(i));
  return out;
}
function __lToBytes(v) {
  if (Array.isArray(v)) return v.map(function (x) { return x & 0xff; });
  if (v && v.length !== undefined && typeof v !== 'string') return Array.prototype.map.call(v, function (x) { return x & 0xff; });
  return Array.prototype.map.call(new TextEncoder().encode(__lStr(v)), function (x) { return x; });
}
function __lSyncCrypto(name, payload) {
  if (typeof __hostSync !== 'function') throw new Error('当前环境不支持同步加密 ' + name);
  return __hostSync(name, JSON.stringify(payload));
}
function __lJava(st, env, ajaxCache) {
  var java = {
    log: function (m) { console.log('[阅读源] ' + __lStr(m)); },
    toast: function (m) { if (typeof moli !== 'undefined') moli.ui.toast(__lStr(m)).catch(function () {}); },
    longToast: function (m) { java.toast(m); },
    ajax: function (url) {
      var r = java.connect(url);
      return r.body();
    },
    connect: function (url) {
      var key = __lStr(url);
      if (ajaxCache && ajaxCache[key]) {
        var hit = ajaxCache[key];
        return {
          body: function () { return hit.body; },
          code: function () { return hit.status; },
          header: function (n) { return hit.headers[__lStr(n).toLowerCase()] || ''; },
          headers: function () { return hit.headers; },
          raw: function () { return hit; }
        };
      }
      var err = new Error('__legado_ajax__');
      err.__legadoAjax = key;
      throw err;
    },
    getString: function (rule, content) {
      var v = __lRuleSync(st, rule, content === undefined ? env.result : content, env, false);
      return Array.isArray(v) ? v.map(__lStr).join('\n') : __lStr(v);
    },
    getStringList: function (rule, content) {
      var v = __lRuleSync(st, rule, content === undefined ? env.result : content, env, true);
      return (Array.isArray(v) ? v : [v]).map(function (x) { return x && x.tag ? __lText(x).trim() : __lStr(x); });
    },
    getElement: function (rule) { var v = __lRuleSync(st, rule, env.result, env, true); return v && v[0]; },
    getElements: function (rule) { return __lRuleSync(st, rule, env.result, env, true); },
    md5Encode: function (s) { return __hostSync('crypto.md5', __lStr(s)); },
    md5Encode16: function (s) { return java.md5Encode(s).slice(8, 24); },
    sha1Encode: function (s) { return __hostSync('crypto.sha1', __lStr(s)); },
    sha256Encode: function (s) { return __hostSync('crypto.sha256', __lStr(s)); },
    digestHex: function (data, algo) {
      var a = __lStr(algo || 'MD5').toUpperCase().replace('-', '');
      if (a === 'MD5') return java.md5Encode(data);
      if (a === 'SHA1') return java.sha1Encode(data);
      if (a === 'SHA256') return java.sha256Encode(data);
      throw new Error('不支持的摘要算法 ' + algo);
    },
    HMacHex: function (data, key, algo) {
      var a = __lStr(algo || 'HmacSHA256').toLowerCase();
      var name = a.indexOf('md5') >= 0 ? 'crypto.hmacMd5' : (a.indexOf('sha1') >= 0 ? 'crypto.hmacSha1' : 'crypto.hmacSha256');
      return __lSyncCrypto(name, { key: __lStr(key), message: __lStr(data) });
    },
    HMacBase64: function (data, key, algo) {
      var hex = java.HMacHex(data, key, algo);
      var bytes = [];
      for (var i = 0; i + 1 < hex.length; i += 2) bytes.push(parseInt(hex.slice(i, i + 2), 16));
      return __lBytesToB64(bytes);
    },
    base64Encode: function (s) { return __hostSync('crypto.base64Encode', __lStr(s)); },
    base64Decode: function (s) { return __hostSync('crypto.base64Decode', __lStr(s)); },
    hexEncodeToString: function (s) { return __hostSync('crypto.hexEncode', __lStr(s)); },
    hexDecodeToString: function (s) { return __hostSync('crypto.hexDecode', __lStr(s)); },
    strToBytes: function (s) { return __lToBytes(s); },
    bytesToStr: function (b) { return new TextDecoder().decode(new Uint8Array(__lToBytes(b))); },
    encodeURI: function (s, charset) { return encodeURIComponent(__lStr(s)); },
    timeFormat: function (t) { return new Date(Number(t)).toISOString().replace('T', ' ').slice(0, 19); },
    timeFormatUTC: function (t) { return java.timeFormat(t); },
    randomUUID: function () { return 'xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx'.replace(/[xy]/g, function (c) { var r = Math.random() * 16 | 0; return (c === 'x' ? r : (r & 0x3 | 0x8)).toString(16); }); },
    createSymmetricCrypto: function (transformation, key, iv) {
      var t = __lStr(transformation || 'AES/CBC/PKCS5Padding');
      var isDes = /^DES/i.test(t);
      var mode = /ECB/i.test(t) ? 'ECB' : 'CBC';
      var keyStr = typeof key === 'string' ? key : java.bytesToStr(key);
      var ivB64 = iv === undefined || iv === null || iv === '' ? '' : __lBytesToB64(__lToBytes(iv));
      function call(enc, dataB64) {
        return __lSyncCrypto(isDes ? (enc ? 'crypto.desEncrypt' : 'crypto.desDecrypt') : (enc ? 'crypto.aesEncrypt' : 'crypto.aesDecrypt'),
          { data: dataB64, key: keyStr, iv: ivB64, mode: mode });
      }
      return {
        encrypt: function (data) { return __lB64ToBytes(call(true, __lBytesToB64(__lToBytes(data)))); },
        decrypt: function (data) { return __lB64ToBytes(call(false, __lBytesToB64(__lToBytes(data)))); },
        encryptBase64: function (data) { return call(true, __lBytesToB64(__lToBytes(data))); },
        decryptBase64: function (data) { return java.bytesToStr(__lB64ToBytes(call(false, __lStr(data)))); },
        encryptHex: function (data) { return __lB64ToBytes(call(true, __lBytesToB64(__lToBytes(data)))).map(function (b) { return b.toString(16).padStart(2, '0'); }).join(''); },
        decryptHex: function (data) {
          var bytes = [];
          var hex = __lStr(data);
          for (var i = 0; i + 1 < hex.length; i += 2) bytes.push(parseInt(hex.slice(i, i + 2), 16));
          return java.bytesToStr(__lB64ToBytes(call(false, __lBytesToB64(bytes))));
        },
        decryptStr: function (data) {
          var s = __lStr(data).trim();
          if (/^[0-9a-fA-F]+$/.test(s) && s.length % 2 === 0 && s.length > 32) return this.decryptHex(s);
          return this.decryptBase64(s);
        }
      };
    },
    webView: function () { throw new Error('该源需要 WebView 嗅探，自动转换暂不支持此规则'); },
    startBrowser: function (url) { if (typeof moli !== 'undefined') moli.ui.openUrl(__lAbs(st, url)).catch(function () {}); },
    startBrowserAwait: function (url) { java.startBrowser(url); throw new Error('该源需要浏览器登录，已打开内置浏览器，登录后重试'); },
    getWebViewUA: function () { return ''; },
    androidId: function () { return 'moli-legado'; }
  };
  return java;
}
// Rhino 兼容桩：jsLib 里的 JavaImporter/Packages 不让整源加载失败
if (typeof globalThis.JavaImporter === 'undefined') {
  globalThis.JavaImporter = function () { return { importPackage: function () {}, importClass: function () {} }; };
}
if (typeof globalThis.Packages === 'undefined') {
  var __lPkg = function () { return __lPkgProxy; };
  var __lPkgProxy = typeof Proxy === 'function' ? new Proxy(__lPkg, {
    get: function (t, k) { if (k === Symbol.toPrimitive) return function () { return ''; }; return __lPkgProxy; },
    apply: function () { throw new Error('该源 jsLib 使用了 Java 类，自动转换不支持'); },
    construct: function () { throw new Error('该源 jsLib 使用了 Java 类，自动转换不支持'); }
  }) : __lPkg;
  globalThis.Packages = __lPkgProxy;
  globalThis.java = globalThis.java || __lPkgProxy;
  globalThis.javax = globalThis.javax || __lPkgProxy;
}
function __lActivate(st) {
  if (__L.active === st.i && st.libLoaded) return;
  __L.active = st.i;
  var lib = __lStr(st.src.jsLib);
  if (lib && !st.libLoaded) {
    st.libLoaded = true;
    try { (0, eval)(lib); } catch (e) { console.error('[阅读源] jsLib 加载失败（继续运行）: ' + e.message); }
  }
}
// JS 片段求值：java.ajax 同步语义用「抛错预取 + 缓存重跑」模拟
async function __lEvalJs(st, code, env) {
  __lActivate(st);
  var ajaxCache = {};
  for (var attempt = 0; attempt < 24; attempt++) {
    var java = __lJava(st, env, ajaxCache);
    try {
      var fn = new Function('result', 'book', 'chapter', 'source', 'java', 'cookie', 'cache', 'baseUrl', 'key', 'page', 'nextChapterUrl', '__code',
        'return eval(__code);');
      return fn(env.result, env.book || {}, env.chapter || {}, __lSourceObj(st), java,
        __lCookieObj(st), __lCacheObj(st), env.baseUrl || st.base, env.key || '', env.page || 1,
        env.nextChapterUrl || '', code);
    } catch (e) {
      if (e && e.__legadoAjax) {
        var url = e.__legadoAjax;
        var r = await __lRequest(st, url, env);
        ajaxCache[url] = r;
        continue;
      }
      throw e;
    }
  }
  throw new Error('JS 规则 ajax 次数过多');
}
function __lEvalJsSync(st, code, env) {
  __lActivate(st);
  var java = __lJava(st, env, {});
  var fn = new Function('result', 'book', 'chapter', 'source', 'java', 'cookie', 'cache', 'baseUrl', 'key', 'page', 'nextChapterUrl', '__code',
    'return eval(__code);');
  return fn(env.result, env.book || {}, env.chapter || {}, __lSourceObj(st), java,
    __lCookieObj(st), __lCacheObj(st), env.baseUrl || st.base, env.key || '', env.page || 1,
    env.nextChapterUrl || '', code);
}
// ---- 规则求值 ----
function __lSplitTop(rule, sep) {
  var out = [], depth = 0, inJs = 0, cur = '', i = 0;
  while (i < rule.length) {
    if (rule.startsWith('<js>', i)) { inJs++; cur += '<js>'; i += 4; continue; }
    if (rule.startsWith('</js>', i)) { inJs--; cur += '</js>'; i += 5; continue; }
    if (rule.startsWith('{{', i)) depth++;
    if (rule.startsWith('}}', i)) depth--;
    if (!inJs && depth === 0 && rule.startsWith(sep, i)) { out.push(cur); cur = ''; i += sep.length; continue; }
    cur += rule[i]; i++;
  }
  out.push(cur);
  return out;
}
function __lContentStr(content) {
  if (content === undefined || content === null) return '';
  if (typeof content === 'string') return content;
  if (content.tag) return __lHtml(content);
  return JSON.stringify(content);
}
function __lContentData(content) {
  if (content && typeof content === 'object' && !content.tag) return content;
  var s = __lContentStr(content).trim();
  if (s.startsWith('{') || s.startsWith('[')) { try { return JSON.parse(s); } catch (e) {} }
  return null;
}
async function __lTemplates(st, text, content, env) {
  var out = '', i = 0;
  while (i < text.length) {
    var start = text.indexOf('{{', i);
    if (start < 0) { out += text.slice(i); break; }
    var end = text.indexOf('}}', start);
    if (end < 0) { out += text.slice(i); break; }
    out += text.slice(i, start);
    var expr = text.slice(start + 2, end).trim();
    var val;
    if (expr.startsWith('$')) {
      var data = __lContentData(content);
      var vals = data === null ? [] : __lJsonPath(data, expr);
      val = vals.length ? vals[0] : '';
    } else if (expr === 'key') val = encodeURIComponent(env.key || '');
    else if (expr === 'page') val = env.page || 1;
    else val = await __lEvalJs(st, expr, Object.assign({}, env, { result: __lContentStr(content) }));
    out += __lStr(val);
    i = end + 2;
  }
  return out;
}
async function __lRule(st, rule, content, env, wantList) {
  rule = __lStr(rule).trim();
  if (!rule) return wantList ? [] : '';
  // || 备选
  var alts = __lSplitTop(rule, '||');
  if (alts.length > 1) {
    for (var a = 0; a < alts.length; a++) {
      var v = await __lRule(st, alts[a], content, env, wantList);
      var empty = wantList ? !v.length : !__lTrim(Array.isArray(v) ? v.join('') : v);
      if (!empty) return v;
    }
    return wantList ? [] : '';
  }
  // %% 交错合并
  var inter = __lSplitTop(rule, '%%');
  if (inter.length > 1) {
    var lists = [];
    for (var x = 0; x < inter.length; x++) lists.push(await __lRule(st, inter[x], content, env, true));
    var merged = [], max = Math.max.apply(null, lists.map(function (l) { return l.length; }).concat([0]));
    for (var r = 0; r < max; r++) lists.forEach(function (l) { if (l[r] !== undefined) merged.push(l[r]); });
    return wantList ? merged : merged.map(__lStr).join('\n');
  }
  // && 拼接
  var parts = __lSplitTop(rule, '&&');
  if (parts.length > 1) {
    if (wantList) {
      var all = [];
      for (var p = 0; p < parts.length; p++) all.push.apply(all, await __lRule(st, parts[p], content, env, true));
      return all;
    }
    var strs = [];
    for (var q = 0; q < parts.length; q++) strs.push(__lStr(await __lRule(st, parts[q], content, env, false)));
    return strs.filter(function (s) { return s !== ''; }).join('\n');
  }
  return __lRuleOne(st, rule, content, env, wantList);
}
async function __lRuleOne(st, rule, content, env, wantList) {
  // @put:{k:rule,...} / @get:{k}
  var putM = rule.match(/@put:\{([\s\S]*)\}\s*$/);
  if (putM) {
    var body = putM[1];
    rule = rule.slice(0, putM.index).trim();
    var pairs = body.split(/,(?=[\w"']+\s*:)/);
    for (var i = 0; i < pairs.length; i++) {
      var kv = pairs[i].match(/^\s*["']?([\w-]+)["']?\s*:\s*([\s\S]*)$/);
      if (kv) st.vars[kv[1]] = __lStr(await __lRule(st, kv[2].trim(), content, env, false));
    }
    if (!rule) return wantList ? [] : '';
  }
  if (rule.indexOf('@get:') >= 0) {
    rule = rule.replace(/@get:\{([\w-]+)\}/g, function (_, k) { return st.vars[k] || ''; });
    if (!rule.includes('@') && !rule.startsWith('$') && !rule.startsWith('/')) return wantList ? [rule] : rule;
  }
  // 正则替换 rule##pat##rep##(仅首个)
  var hashParts = rule.split('##');
  var regexRep = null;
  if (hashParts.length >= 3 && !rule.startsWith('@js:')) {
    regexRep = { pat: hashParts[1], rep: hashParts[2], first: hashParts.length > 3 };
    rule = hashParts[0];
  }
  var result;
  var jsM = rule.match(/^<js>([\s\S]*?)<\/js>([\s\S]*)$/);
  if (jsM) {
    var v = await __lEvalJs(st, jsM[1], Object.assign({}, env, { result: __lContentStr(content) }));
    var rest = jsM[2].trim();
    if (rest) result = await __lRule(st, rest, v, env, wantList);
    else result = wantList ? (Array.isArray(v) ? v : [v]) : v;
  } else if (rule.startsWith('@js:')) {
    var v2 = await __lEvalJs(st, rule.slice(4), Object.assign({}, env, { result: __lContentStr(content) }));
    result = wantList ? (Array.isArray(v2) ? v2 : [v2]) : v2;
  } else if (rule.startsWith('@XPath:') || rule.startsWith('//') || rule.startsWith('.//')) {
    var xp = rule.replace(/^@XPath:/, '');
    xp = await __lTemplates(st, xp, content, env);
    result = __lXPath(content, xp);
  } else if (rule.startsWith('@Json:') || rule.startsWith('$.') || rule.startsWith('$[') || rule === '$') {
    var jp = rule.replace(/^@Json:/, '');
    var data = __lContentData(content);
    result = data === null ? [] : __lJsonPath(data, jp);
  } else if (rule.includes('{{')) {
    // 模板型规则（如 /book/{{$.id}} 或 {{$.name}}）
    var filled = await __lTemplates(st, rule, content, env);
    result = wantList ? [filled] : filled;
  } else if (/^@css:/.test(rule)) {
    result = __lJsoup(content, rule.slice(5), wantList);
  } else {
    result = __lJsoup(content, rule, wantList);
  }
  if (regexRep) {
    var applyRep = function (s) {
      try {
        return __lStr(s).replace(new RegExp(regexRep.pat, regexRep.first ? '' : 'g'), regexRep.rep.replace(/\$(\d)/g, '$$$1'));
      } catch (e) { return __lStr(s); }
    };
    result = Array.isArray(result) ? result.map(applyRep) : applyRep(result);
  }
  if (wantList) {
    if (Array.isArray(result)) return result;
    return result === undefined || result === null || result === '' ? [] : [result];
  }
  if (Array.isArray(result)) {
    return result.map(function (x) { return x && x.tag ? __lText(x).trim() : __lStr(x); }).filter(function (s) { return s !== ''; }).join('\n');
  }
  return result && result.tag ? __lText(result).trim() : result;
}
// 同步版（java.getString 内用）：JS 规则走同步求值，其余同异步版逻辑的同步子集
function __lRuleSync(st, rule, content, env, wantList) {
  rule = __lStr(rule).trim();
  if (!rule) return wantList ? [] : '';
  var alts = __lSplitTop(rule, '||');
  if (alts.length > 1) {
    for (var a = 0; a < alts.length; a++) {
      var v = __lRuleSync(st, alts[a], content, env, wantList);
      var empty = wantList ? !v.length : !__lTrim(Array.isArray(v) ? v.join('') : v);
      if (!empty) return v;
    }
    return wantList ? [] : '';
  }
  var jsM = rule.match(/^<js>([\s\S]*?)<\/js>([\s\S]*)$/);
  if (jsM) {
    var v2 = __lEvalJsSync(st, jsM[1], Object.assign({}, env, { result: __lContentStr(content) }));
    var rest = jsM[2].trim();
    return rest ? __lRuleSync(st, rest, v2, env, wantList) : (wantList ? (Array.isArray(v2) ? v2 : [v2]) : v2);
  }
  if (rule.startsWith('@js:')) {
    var v3 = __lEvalJsSync(st, rule.slice(4), Object.assign({}, env, { result: __lContentStr(content) }));
    return wantList ? (Array.isArray(v3) ? v3 : [v3]) : v3;
  }
  if (rule.startsWith('@XPath:') || rule.startsWith('//')) return __lXPath(content, rule.replace(/^@XPath:/, ''));
  if (rule.startsWith('@Json:') || rule.startsWith('$.') || rule.startsWith('$[')) {
    var data = __lContentData(content);
    return data === null ? [] : __lJsonPath(data, rule.replace(/^@Json:/, ''));
  }
  if (rule.includes('{{')) {
    var filled = rule.replace(/\{\{([\s\S]*?)\}\}/g, function (_, expr) {
      expr = expr.trim();
      if (expr.startsWith('$')) {
        var d = __lContentData(content);
        var vals = d === null ? [] : __lJsonPath(d, expr);
        return vals.length ? __lStr(vals[0]) : '';
      }
      return __lStr(__lEvalJsSync(st, expr, Object.assign({}, env, { result: __lContentStr(content) })));
    });
    return wantList ? [filled] : filled;
  }
  return __lJsoup(content, rule, wantList);
}
// ---- 请求 ----
async function __lHeaderMap(st, env) {
  if (st.header) return st.header;
  var raw = __lTrim(st.src.header);
  var map = {};
  if (raw) {
    try {
      if (raw.startsWith('@js:')) map = await __lEvalJs(st, raw.slice(4), env || {});
      else if (raw.startsWith('<js>')) map = await __lEvalJs(st, raw.replace(/^<js>|<\/js>$/g, ''), env || {});
      else map = JSON.parse(raw);
      if (typeof map === 'string') map = JSON.parse(map);
    } catch (e) { console.error('[阅读源] header 解析失败: ' + e.message); map = {}; }
  }
  st.header = {};
  Object.keys(map || {}).forEach(function (k) { st.header[k] = __lStr(map[k]); });
  return st.header;
}
async function __lRequest(st, urlTemplate, env) {
  env = env || {};
  var tpl = __lTrim(urlTemplate);
  if (tpl.startsWith('@js:')) tpl = __lStr(await __lEvalJs(st, tpl.slice(4), env));
  else if (tpl.startsWith('<js>')) {
    var m = tpl.match(/^<js>([\s\S]*?)<\/js>([\s\S]*)$/);
    tpl = __lStr(await __lEvalJs(st, m[1], env)) + (m[2] || '');
  }
  // 选项 JSON：url,{"method":"POST","body":...}
  var option = {};
  var optIdx = tpl.lastIndexOf(',{');
  if (optIdx > 0 && tpl.endsWith('}')) {
    try { option = JSON.parse(tpl.slice(optIdx + 1)); tpl = tpl.slice(0, optIdx); } catch (e) {}
  }
  var url = await __lTemplates(st, tpl, env.result || '', env);
  url = __lAbs(st, url, env.baseUrl);
  var headers = Object.assign({}, await __lHeaderMap(st, env));
  if (option.headers) {
    var oh = typeof option.headers === 'string' ? JSON.parse(option.headers) : option.headers;
    Object.keys(oh).forEach(function (k) { headers[k] = __lStr(oh[k]); });
  }
  var method = __lStr(option.method || 'GET').toUpperCase();
  var init = { method: method, headers: headers };
  if (option.body !== undefined && option.body !== null && option.body !== '') {
    init.body = await __lTemplates(st, __lStr(option.body), env.result || '', env);
    if (method === 'GET') init.method = 'POST';
  }
  if (option.charset) init.charset = option.charset;
  var res = await fetch(url, init);
  var body = await res.text();
  var respHeaders = {};
  if (res.headers && res.headers.forEach) res.headers.forEach(function (v, k) { respHeaders[__lStr(k).toLowerCase()] = v; });
  var setCookie = respHeaders['set-cookie'];
  if (setCookie) {
    var jar = __lGetJson(__lStoreKey(st, 'cookies'), {});
    try {
      var host = new URL(url).host;
      var pair = setCookie.split(';')[0];
      jar[host] = jar[host] ? jar[host] + '; ' + pair : pair;
      __lSetJson(__lStoreKey(st, 'cookies'), jar);
    } catch (e) {}
  }
  if (option.js) {
    body = __lStr(await __lEvalJs(st, option.js, Object.assign({}, env, { result: body, baseUrl: res.url || url })));
  }
  return { body: body, status: res.status, url: res.url || url, headers: respHeaders };
}
// ---- 条目映射 ----
async function __lField(st, rule, content, env) {
  if (!rule) return '';
  var v = await __lRule(st, rule, content, env, false);
  return __lTrim(Array.isArray(v) ? v.join('\n') : v);
}
function __lFirstLine(s) { return __lTrim(__lStr(s).split('\n')[0]); }
async function __lBookItems(st, body, baseUrl, ruleSet, env) {
  var rule = ruleSet || {};
  var content = body;
  if (rule.init) content = await __lRule(st, rule.init, body, Object.assign({}, env, { result: body, baseUrl: baseUrl }), false);
  var listRule = __lStr(rule.bookList);
  var reverse = false;
  if (listRule.endsWith('-') && !listRule.endsWith('--')) { reverse = true; listRule = listRule.slice(0, -1); }
  var nodes = listRule ? await __lRule(st, listRule, content, Object.assign({}, env, { result: __lContentStr(content), baseUrl: baseUrl }), true) : [];
  if (typeof nodes === 'string') nodes = [nodes];
  // bookList 返回 JSON 字符串数组时逐个解析
  var items = [];
  for (var i = 0; i < nodes.length; i++) {
    var node = nodes[i];
    var nodeEnv = Object.assign({}, env, { result: __lContentStr(node), baseUrl: baseUrl });
    var name = await __lField(st, rule.name, node, nodeEnv);
    if (!name) continue;
    var bookUrl = __lAbs(st, __lFirstLine(await __lField(st, rule.bookUrl, node, nodeEnv)), baseUrl);
    var cover = __lAbs(st, __lFirstLine(await __lField(st, rule.coverUrl, node, nodeEnv)), baseUrl);
    items.push({
      id: bookUrl || (st.base + '#' + name),
      title: name,
      author: await __lField(st, rule.author, node, nodeEnv),
      cover: cover,
      intro: await __lField(st, rule.intro, node, nodeEnv),
      kind: await __lField(st, rule.kind, node, nodeEnv),
      latest: await __lField(st, rule.lastChapter, node, nodeEnv),
      type: __lType(st.src),
      extra: { legado: { src: st.i, bookUrl: bookUrl, wordCount: await __lField(st, rule.wordCount, node, nodeEnv) } }
    });
  }
  if (reverse) items.reverse();
  return items;
}
function __lPickSource(ctx, item) {
  if (item && item.extra && item.extra.legado && item.extra.legado.src !== undefined) return __lState(item.extra.legado.src);
  if (ctx && ctx.sourceId) {
    var idx = __LEGADO_SOURCES.findIndex(function (s, i) { return __lSourceId(s, i) === ctx.sourceId; });
    if (idx >= 0) return __lState(idx);
  }
  return __lState(0);
}
function __lSourceId(src, i) { return 'src' + i; }
// ---- 发现分类（原样：标题/顺序/权重）----
function __lExploreEntries(st) {
  var raw = __lTrim(st.src.exploreUrl);
  if (!raw) return [];
  var entries = [];
  try {
    if (raw.startsWith('@js:') || raw.startsWith('<js>')) {
      var code = raw.startsWith('@js:') ? raw.slice(4) : raw.replace(/^<js>|<\/js>$/g, '');
      var v = __lEvalJsSync(st, code, { result: '', page: 1 });
      if (typeof v === 'string') v = JSON.parse(v);
      if (Array.isArray(v)) entries = v;
    } else if (raw.startsWith('[')) {
      entries = JSON.parse(raw);
    } else {
      raw.split(/\r?\n/).forEach(function (line) {
        line = line.trim();
        if (!line) return;
        var idx = line.indexOf('::');
        if (idx > 0) entries.push({ title: line.slice(0, idx), url: line.slice(idx + 2) });
        else entries.push({ title: line, url: line });
      });
    }
  } catch (e) {
    console.error('[阅读源] 发现分类解析失败: ' + e.message);
    return [];
  }
  return entries.filter(function (e) { return e && (e.title || e.url); }).map(function (e) {
    var style = e.style || {};
    var weight = style.layout_flexBasisPercent;
    return {
      title: __lStr(e.title || e.url),
      url: __lStr(e.url || ''),
      weight: typeof weight === 'number' && weight > 0 ? weight : undefined
    };
  });
}
// ---- 登录面板（原样：字段/顺序/权重/按钮）----
function __lLoginFields(st, prefix) {
  var raw = st.src.loginUi;
  if (!raw) return [];
  var list = [];
  try {
    if (typeof raw === 'string') {
      var t = raw.trim();
      if (t.startsWith('@js:')) list = __lEvalJsSync(st, t.slice(4), { result: '' });
      else list = JSON.parse(t);
      if (typeof list === 'string') list = JSON.parse(list);
    } else if (Array.isArray(raw)) list = raw;
  } catch (e) {
    console.error('[阅读源] 登录面板解析失败: ' + e.message);
    return [];
  }
  if (!Array.isArray(list)) return [];
  var fields = [], rowIdx = 0, rowSum = 0;
  list.forEach(function (f) {
    if (!f || !f.name) return;
    var style = f.style || {};
    var weight = typeof style.layout_flexBasisPercent === 'number' && style.layout_flexBasisPercent > 0
      ? style.layout_flexBasisPercent : 1;
    if (rowSum + weight > 1.001 && rowSum > 0) { rowIdx++; rowSum = 0; }
    rowSum += weight;
    var type = __lStr(f.type || 'text').toLowerCase();
    if (type !== 'button' && type !== 'password') type = 'text';
    fields.push({
      id: prefix + f.name,
      title: __lStr(f.name),
      type: type,
      weight: weight,
      row: 'legado-login-' + st.i + '-' + rowIdx
    });
  });
  return fields;
}
function __lConfig() {
  var multi = __LEGADO_SOURCES.length > 1;
  var types = {};
  __LEGADO_SOURCES.forEach(function (s) { types[__lType(s)] = 1; });
  var typeKeys = Object.keys(types);
  var categories = [], loginFields = [];
  __LEGADO_SOURCES.forEach(function (src, i) {
    var st = __lState(i);
    __lExploreEntries(st).forEach(function (e, j) {
      var cat = { id: 'legado:' + i + ':' + j, title: e.title };
      if (e.weight) cat.weight = e.weight;
      if (multi) { cat.sourceId = __lSourceId(src, i); cat.type = __lType(src); }
      categories.push(cat);
    });
    loginFields.push.apply(loginFields, __lLoginFields(st, multi ? i + '::' : ''));
  });
  var first = __LEGADO_SOURCES[0];
  var name = multi
    ? __lStr(first.bookSourceName || '阅读书源') + ' 等' + __LEGADO_SOURCES.length + '个源'
    : __lStr(first.bookSourceName || '阅读书源');
  var cfg = {
    name: name,
    version: '1.0.0',
    type: multi ? 'aggregate' : typeKeys[0],
    author: __lStr(first.bookSourceGroup || ''),
    description: __lStr(first.bookSourceComment || ''),
    note: '由阅读 JSON 自动转换（内置规则引擎）。发现/登录按原源布局；需要 WebView 嗅探或 Java 类的规则会明确报错。',
    icon: multi ? '🧩' : (__lType(first) === 'audio' ? '🎧' : (__lType(first) === 'comic' ? '🖼️' : (__lType(first) === 'video' ? '🎬' : '📚'))),
    homepage: __lBase(first),
    permissions: ['network', 'storage'],
    categories: categories
  };
  if (multi) {
    cfg.sources = __LEGADO_SOURCES.map(function (s, i) {
      return { id: __lSourceId(s, i), name: __lStr(s.bookSourceName || ('源' + (i + 1))), homepage: __lBase(s), type: __lType(s) };
    });
  }
  if (loginFields.length) cfg.login = { title: '登录', fields: loginFields };
  return cfg;
}
var config = __lConfig();
// ---- 五函数 ----
async function search(key, page, ctx) {
  var st = __lPickSource(ctx, null);
  if (!st.src.searchUrl) throw new Error('该源没有搜索规则');
  var env = { key: key, page: page || 1, baseUrl: st.base };
  var r = await __lRequest(st, st.src.searchUrl, env);
  return __lBookItems(st, r.body, r.url, st.src.ruleSearch || {}, env);
}
async function explore(categoryId, filters, page, ctx) {
  var m = __lStr(categoryId).match(/^legado:(\d+):(\d+)$/);
  var st, url;
  if (m) {
    st = __lState(parseInt(m[1], 10));
    var entries = __lExploreEntries(st);
    var entry = entries[parseInt(m[2], 10)];
    if (!entry) throw new Error('发现分类不存在');
    url = entry.url;
  } else {
    st = __lPickSource(ctx, null);
    var list = __lExploreEntries(st);
    if (!list.length) throw new Error('该源没有发现分类');
    url = list[0].url;
  }
  var env = { page: page || 1, baseUrl: st.base };
  var r = await __lRequest(st, url, env);
  return __lBookItems(st, r.body, r.url, st.src.ruleExplore || st.src.ruleSearch || {}, env);
}
async function __lDetailFetch(st, item) {
  var bookUrl = (item.extra && item.extra.legado && item.extra.legado.bookUrl) || item.id;
  var rule = st.src.ruleBookInfo || {};
  var env = { baseUrl: bookUrl, book: { name: item.title, author: item.author, bookUrl: bookUrl } };
  var r = await __lRequest(st, bookUrl, env);
  var content = r.body;
  if (rule.init) content = await __lRule(st, rule.init, content, Object.assign({}, env, { result: content, baseUrl: r.url }), false);
  var nodeEnv = Object.assign({}, env, { result: __lContentStr(content), baseUrl: r.url });
  var tocUrl = __lAbs(st, __lFirstLine(await __lField(st, rule.tocUrl, content, nodeEnv)), r.url) || bookUrl;
  var out = Object.assign({}, item);
  var name = await __lField(st, rule.name, content, nodeEnv);
  if (name) out.title = name;
  var author = await __lField(st, rule.author, content, nodeEnv);
  if (author) out.author = author;
  var cover = __lAbs(st, __lFirstLine(await __lField(st, rule.coverUrl, content, nodeEnv)), r.url);
  if (cover) out.cover = cover;
  var intro = await __lField(st, rule.intro, content, nodeEnv);
  if (intro) out.intro = intro;
  var kind = await __lField(st, rule.kind, content, nodeEnv);
  if (kind) out.kind = kind;
  var latest = await __lField(st, rule.lastChapter, content, nodeEnv);
  if (latest) out.latest = latest;
  out.extra = Object.assign({}, item.extra, { legado: { src: st.i, bookUrl: bookUrl, tocUrl: tocUrl } });
  return { item: out, tocUrl: tocUrl, body: content, url: r.url };
}
async function getDetail(item) {
  var st = __lPickSource(null, item);
  if (!st.src.ruleBookInfo) return item;
  return (await __lDetailFetch(st, item)).item;
}
async function getChapters(item) {
  var st = __lPickSource(null, item);
  var rule = st.src.ruleToc || {};
  var tocUrl = item.extra && item.extra.legado && item.extra.legado.tocUrl;
  var body = null, baseUrl = tocUrl;
  if (!tocUrl) {
    var d = await __lDetailFetch(st, item);
    tocUrl = d.tocUrl;
    if (tocUrl === (item.extra && item.extra.legado && item.extra.legado.bookUrl) || !st.src.ruleBookInfo) {
      body = d.body; baseUrl = d.url;
    }
  }
  var chapters = [], seen = {}, url = tocUrl;
  for (var pageNo = 0; pageNo < 50 && url; pageNo++) {
    if (seen[url] && body === null) break;
    seen[url] = 1;
    var env = { baseUrl: url, book: { name: item.title, author: item.author } };
    if (body === null) {
      var r = await __lRequest(st, url, env);
      body = r.body; baseUrl = r.url;
    }
    var content = body;
    if (rule.init) content = await __lRule(st, rule.init, content, Object.assign({}, env, { result: content, baseUrl: baseUrl }), false);
    var listRule = __lStr(rule.chapterList);
    var reverse = false;
    if (listRule.endsWith('-') && !listRule.endsWith('--')) { reverse = true; listRule = listRule.slice(0, -1); }
    var nodes = listRule ? await __lRule(st, listRule, content, Object.assign({}, env, { result: __lContentStr(content), baseUrl: baseUrl }), true) : [];
    var pageChapters = [];
    for (var i = 0; i < nodes.length; i++) {
      var node = nodes[i];
      var nodeEnv = Object.assign({}, env, { result: __lContentStr(node), baseUrl: baseUrl });
      var title = await __lField(st, rule.chapterName, node, nodeEnv);
      if (!title) continue;
      var chUrl = __lAbs(st, __lFirstLine(await __lField(st, rule.chapterUrl, node, nodeEnv)), baseUrl);
      var isVolume = /^(true|1)$/i.test(await __lField(st, rule.isVolume, node, nodeEnv));
      var isVip = /^(true|1)$/i.test(await __lField(st, rule.isVip, node, nodeEnv));
      pageChapters.push({
        id: chUrl || (title + '#' + chapters.length),
        title: title,
        isVolume: isVolume || undefined,
        isVip: isVip || undefined,
        extra: { legado: { src: st.i, url: chUrl } }
      });
    }
    if (reverse) pageChapters.reverse();
    chapters.push.apply(chapters, pageChapters);
    var next = rule.nextTocUrl ? __lAbs(st, __lFirstLine(await __lField(st, rule.nextTocUrl, content, Object.assign({}, env, { result: __lContentStr(content), baseUrl: baseUrl }))), baseUrl) : '';
    body = null;
    url = next && next !== tocUrl ? next : '';
  }
  return chapters;
}
async function getContent(chapter, item) {
  var st = __lPickSource(null, item);
  var rule = st.src.ruleContent || {};
  var url = (chapter.extra && chapter.extra.legado && chapter.extra.legado.url) || chapter.id;
  var parts = [], seen = {};
  for (var pageNo = 0; pageNo < 50 && url; pageNo++) {
    if (seen[url]) break;
    seen[url] = 1;
    var env = { baseUrl: url, book: { name: item.title, author: item.author }, chapter: { title: chapter.title, url: url } };
    var r = await __lRequest(st, url, env);
    var content = r.body;
    if (rule.init) content = await __lRule(st, rule.init, content, Object.assign({}, env, { result: content, baseUrl: r.url }), false);
    var text = rule.content ? await __lField(st, rule.content, content, Object.assign({}, env, { result: __lContentStr(content), baseUrl: r.url })) : __lContentStr(content);
    if (rule.replaceRegex) {
      var rr = __lStr(rule.replaceRegex).split('##');
      if (rr.length >= 2) {
        try { text = text.replace(new RegExp(rr[0], 'g'), rr[1] || ''); } catch (e) {}
      }
    }
    parts.push(text);
    var next = rule.nextContentUrl ? __lAbs(st, __lFirstLine(await __lField(st, rule.nextContentUrl, content, Object.assign({}, env, { result: __lContentStr(content), baseUrl: r.url }))), r.url) : '';
    url = next && next !== url ? next : '';
  }
  var joined = parts.join('\n');
  var type = __lType(st.src);
  if (type === 'comic') {
    var imgs = [];
    var re = /<img[^>]+(?:src|data-src)\s*=\s*["']([^"']+)["']/gi, mm;
    while ((mm = re.exec(joined)) !== null) imgs.push(__lAbs(st, mm[1], url));
    if (!imgs.length) {
      joined.split(/\s+/).forEach(function (u) { if (/^https?:\/\//.test(u)) imgs.push(u); });
    }
    return { images: imgs };
  }
  if (type === 'audio' || type === 'video') {
    var playUrl = __lFirstLine(joined);
    try {
      var parsed = JSON.parse(playUrl);
      if (parsed && (parsed.url || parsed.playUrl)) return parsed;
    } catch (e) {}
    return { url: __lAbs(st, playUrl) };
  }
  if (/<(p|div|img|br|h[1-6])[\s>]/i.test(joined)) return { text: joined.replace(/<[^>]+>/g, '\n').replace(/\n{3,}/g, '\n\n').trim(), html: joined };
  return joined;
}
// ---- 登录事件 ----
function __lLoginValues(st, values) {
  var out = {};
  Object.keys(values || {}).forEach(function (k) {
    var m = k.match(/^(\d+)::([\s\S]*)$/);
    if (m) { if (parseInt(m[1], 10) === st.i) out[m[2]] = values[k]; }
    else if (__LEGADO_SOURCES.length === 1) out[k] = values[k];
  });
  return out;
}
async function __lRunLogin(st, values) {
  var info = __lLoginValues(st, values);
  __lSetJson(__lStoreKey(st, 'login'), info);
  var loginUrl = __lTrim(st.src.loginUrl);
  if (!loginUrl) return { message: '已保存登录信息' };
  if (loginUrl.startsWith('@js:') || loginUrl.startsWith('<js>')) {
    var code = loginUrl.startsWith('@js:') ? loginUrl.slice(4) : loginUrl.replace(/^<js>|<\/js>$/g, '');
    __lActivate(st);
    await __lEvalJs(st, code, { result: info });
    if (typeof globalThis.login === 'function') {
      var r = globalThis.login;
      // login() 可能用 java.ajax 同步语义：走预取重跑
      await __lEvalJs(st, 'login()', { result: info });
    }
    return { message: '登录已提交' };
  }
  return { openUrl: __lAbs(st, loginUrl), message: '已打开登录页' };
}
if (typeof moli !== 'undefined' && moli.event) {
  moli.event.on('login.submit', async function (ctx) {
    var values = (ctx && (ctx.values || ctx.fields)) || {};
    var results = [];
    for (var i = 0; i < __LEGADO_SOURCES.length; i++) {
      if (__LEGADO_SOURCES[i].loginUi || __LEGADO_SOURCES[i].loginUrl) {
        results.push(await __lRunLogin(__lState(i), values));
      }
    }
    return results[0] || { message: '已保存登录信息' };
  });
  moli.event.on('button.tap', async function (ctx) {
    // 登录面板按钮：action JS 原样执行
    var id = __lStr(ctx && ctx.buttonId);
    var values = (ctx && (ctx.values || ctx.fields)) || {};
    for (var i = 0; i < __LEGADO_SOURCES.length; i++) {
      var st = __lState(i);
      var raw = st.src.loginUi;
      var list = [];
      try { list = typeof raw === 'string' ? JSON.parse(raw) : (raw || []); } catch (e) {}
      if (!Array.isArray(list)) continue;
      for (var j = 0; j < list.length; j++) {
        var f = list[j];
        var fieldId = (__LEGADO_SOURCES.length > 1 ? i + '::' : '') + (f && f.name);
        if (f && f.type === 'button' && fieldId === id && f.action) {
          __lSetJson(__lStoreKey(st, 'login'), __lLoginValues(st, values));
          var loginUrl = __lTrim(st.src.loginUrl);
          if (loginUrl.startsWith('@js:')) {
            await __lEvalJs(st, loginUrl.slice(4), { result: __lLoginValues(st, values) });
          }
          var out = await __lEvalJs(st, __lStr(f.action), { result: __lLoginValues(st, values) });
          return out && typeof out === 'object' ? out : { message: '已执行「' + f.name + '」' };
        }
      }
    }
    return null;
  });
  moli.event.on('login.check', async function () {
    var any = __LEGADO_SOURCES.some(function (s, i) {
      return Object.keys(__lGetJson(__lStoreKey(__lState(i), 'login'), {})).length > 0;
    });
    return { loggedIn: any };
  });
  moli.event.on('login.logout', async function () {
    __LEGADO_SOURCES.forEach(function (s, i) { localStorage.removeItem(__lStoreKey(__lState(i), 'login')); });
    return { message: '已清除登录信息' };
  });
}
''';
