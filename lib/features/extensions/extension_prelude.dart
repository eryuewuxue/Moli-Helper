/// 扩展运行时 prelude：在扩展脚本之前注入 QuickJS 作用域。
///
/// 两层 API：
/// 1. 通用 Web 习惯层（fetch / Headers / URL / URLSearchParams /
///    localStorage / console / TextEncoder / TextDecoder / DOMParser /
///    atob /
///    btoa / setTimeout 等定时器 / crypto.getRandomValues /
///    crypto.subtle.digest / navigator / queueMicrotask），让按
///    浏览器习惯写的扩展脚本直接能跑；
/// 2. moli.* 专有层（http / storage / cache / ui / crypto / event /
///    archive / log / env），旧脚本继续兼容。
///
/// 宿主桥：__hostCall(name, payloadJson, id) 异步、__hostSync(name,
/// arg) 同步、__hostDone 回传扩展函数结果。导入校验阶段
/// __moliNoNetwork=true，fetch 与 moli.http 都禁止网络（宿主侧
/// dispatch 同样拦截，双保险）。
const String extensionPrelude = r'''
var __moliPending = {}, __moliSeq = 0, __moliHandlers = {}, __moliButtons = [], __moliNoNetwork = false;
function __moliHost(name, payload) {
  return new Promise(function (resolve, reject) {
    var id = ++__moliSeq;
    __moliPending[id] = { resolve: resolve, reject: reject };
    __hostCall(name, JSON.stringify(payload || {}), id);
  });
}
function __moliResolve(id, json) {
  var p = __moliPending[id];
  if (!p) return;
  delete __moliPending[id];
  var r = JSON.parse(json);
  if (r.ok) p.resolve(r.value); else p.reject(new Error(r.error));
}
function __moliWrapRes(r) {
  r.json = function () { return JSON.parse(r.body); };
  r.text = function () { return r.body; };
  return r;
}
async function __moliDispatch(name, ctx) {
  var hs = __moliHandlers[name] || [];
  var out = null;
  for (var i = 0; i < hs.length; i++) {
    var r = await hs[i](ctx);
    if (r !== undefined && r !== null) out = r;
  }
  return out;
}
// 安全格式化扩展异常：e.message/e.stack 的 getter 或 toString
// 可能抛错，旧写法在 catch 里二次抛错变成未捕获 rejection，
// __hostDone 永不回调/异常被误报（batch123）。
function __moliErrText(e) {
  var name = '', msg = '', stack = '';
  try { name = String((e && e.name) || ''); } catch (_) {}
  try { msg = String((e && e.message) || ''); } catch (_) {}
  try { stack = String((e && e.stack) || ''); } catch (_) {}
  var head = msg
    ? (name && name !== 'Error' ? name + ': ' + msg : msg)
    : name;
  if (!head) {
    try { head = String(e); } catch (_) { head = '扩展抛出了无法读取的异常'; }
  }
  return head + (stack && stack.indexOf(head) < 0 ? '\n' + stack : '');
}
function __moliCall(id, name, argsJson) {
  (async function () {
    try {
      var fn = globalThis[name];
      if (typeof fn !== 'function') throw new Error('扩展未实现函数 ' + name);
      var v = await fn.apply(null, JSON.parse(argsJson));
      __hostDone(id, JSON.stringify({ ok: true, value: v === undefined ? null : v }));
    } catch (e) {
      __hostDone(id, JSON.stringify({ ok: false, error: __moliErrText(e) }));
    }
  })();
}
// 宿主取图（验证码/漫画页）：走扩展 fetch（自动带本源 Cookie，
// headers 显式 Referer/UA 优先），返回 base64。
async function __moliFetchBase64(url, headers) {
  var res = await fetch(url, headers ? { headers: headers } : undefined);
  if (!res.ok) throw new Error('图片请求失败 HTTP ' + res.status + ' ' + url);
  var buf = new Uint8Array(await res.arrayBuffer());
  var bin = '';
  for (var i = 0; i < buf.length; i += 0x8000) {
    bin += String.fromCharCode.apply(null, buf.subarray(i, i + 0x8000));
  }
  return btoa(bin);
}
function __moliEmit(id, name, ctxJson) {
  (async function () {
    try {
      var v = await __moliDispatch(name, JSON.parse(ctxJson));
      __hostDone(id, JSON.stringify({ ok: true, value: v === undefined ? null : v }));
    } catch (e) {
      __hostDone(id, JSON.stringify({ ok: false, error: __moliErrText(e) }));
    }
  })();
}

// ---- console → 诊断日志（不静默） ----
function __moliFmt(v) {
  if (typeof v === 'string') return v;
  if (v instanceof Error) {
    // QuickJS 的 stack 不含 message，两段都保留才不丢错误原文。
    var s = String(v);
    return v.stack && v.stack.indexOf(s) < 0 ? s + '\n' + v.stack : (v.stack || s);
  }
  try {
    var s = JSON.stringify(v);
    return s === undefined ? String(v) : s;
  } catch (e) { return String(v); }
}
function __moliConsole(level) {
  return function () {
    __hostSync('log', 'console.' + level + ': ' +
      Array.prototype.map.call(arguments, __moliFmt).join(' '));
  };
}
var console = {
  log: __moliConsole('log'), info: __moliConsole('info'),
  warn: __moliConsole('warn'), error: __moliConsole('error'),
  debug: __moliConsole('debug')
};

// ---- 定时器（宿主 Dart Timer 驱动） ----
var __moliTimers = {}, __moliTimerSeq = 0;
function __moliSetTimer(fn, ms, args, interval) {
  if (typeof fn !== 'function') throw new TypeError('定时器回调必须是函数');
  var id = ++__moliTimerSeq;
  var delay = Math.max(interval ? 1 : 0,
    Math.min(2147483647, Math.floor(Number(ms) || 0)));
  __moliTimers[id] = { fn: fn, args: args, interval: interval };
  __hostSync('timer.set', JSON.stringify({ id: id, ms: delay, interval: interval }));
  return id;
}
function setTimeout(fn, ms) {
  return __moliSetTimer(fn, ms, Array.prototype.slice.call(arguments, 2), false);
}
function setInterval(fn, ms) {
  return __moliSetTimer(fn, ms, Array.prototype.slice.call(arguments, 2), true);
}
function clearTimeout(id) {
  if (__moliTimers[id]) {
    delete __moliTimers[id];
    __hostSync('timer.clear', String(id));
  }
}
var clearInterval = clearTimeout;
function __moliTimerFire(id) {
  var t = __moliTimers[id];
  if (!t) return;
  if (!t.interval) delete __moliTimers[id];
  try { t.fn.apply(null, t.args); }
  catch (e) { console.error('定时器回调异常: ' + ((e && e.stack) || e)); }
}
function queueMicrotask(fn) { Promise.resolve().then(fn); }

// ---- atob / btoa（Latin1 字节串） ----
// 纯 JS 实现：宿主桥字符串在 NUL 字节处截断，经宿主转换会把
// 含 0x00 的字节串（如 digest 结果）截短。
var __moliB64Chars =
  'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
function __moliBytesToB64(bytes) {
  var out = '';
  for (var i = 0; i < bytes.length; i += 3) {
    var b0 = bytes[i];
    var b1 = i + 1 < bytes.length ? bytes[i + 1] : 0;
    var b2 = i + 2 < bytes.length ? bytes[i + 2] : 0;
    out += __moliB64Chars[b0 >> 2] +
      __moliB64Chars[((b0 & 3) << 4) | (b1 >> 4)] +
      (i + 1 < bytes.length ? __moliB64Chars[((b1 & 15) << 2) | (b2 >> 6)] : '=') +
      (i + 2 < bytes.length ? __moliB64Chars[b2 & 63] : '=');
  }
  return out;
}
function __moliB64ToBytes(b64) {
  b64 = String(b64).replace(/[\t\n\f\r ]/g, '').replace(/=+$/, '');
  var bytes = [], buf = 0, bits = 0;
  for (var i = 0; i < b64.length; i++) {
    var v = __moliB64Chars.indexOf(b64[i]);
    if (v < 0) throw new Error('InvalidCharacterError: 不是合法 base64');
    buf = (buf << 6) | v;
    bits += 6;
    if (bits >= 8) {
      bits -= 8;
      bytes.push((buf >> bits) & 0xff);
    }
  }
  return new Uint8Array(bytes);
}
globalThis.atob = function (s) {
  s = String(s).replace(/[\t\n\f\r ]/g, '');
  if (s.length % 4 === 1 || /[^A-Za-z0-9+/=]/.test(s)) {
    throw new Error('InvalidCharacterError: atob 输入不是合法 base64');
  }
  var bytes = __moliB64ToBytes(s);
  var out = '';
  for (var i = 0; i < bytes.length; i += 0x8000) {
    out += String.fromCharCode.apply(null, bytes.subarray(i, i + 0x8000));
  }
  return out;
};
globalThis.btoa = function (s) {
  s = String(s);
  var bytes = new Uint8Array(s.length);
  for (var i = 0; i < s.length; i++) {
    var c = s.charCodeAt(i);
    if (c > 0xff) {
      throw new Error('InvalidCharacterError: btoa 输入含非 Latin1 字符，请先 TextEncoder 编码');
    }
    bytes[i] = c;
  }
  return __moliBytesToB64(bytes);
};

// ---- TextEncoder / TextDecoder（utf-8 / gbk） ----
class TextEncoder {
  constructor() { this.encoding = 'utf-8'; }
  encode(str) {
    str = String(str === undefined ? '' : str);
    var bytes = [];
    for (var i = 0; i < str.length; i++) {
      var c = str.charCodeAt(i);
      if (c >= 0xd800 && c <= 0xdbff) {
        var c2 = i + 1 < str.length ? str.charCodeAt(i + 1) : 0;
        if (c2 >= 0xdc00 && c2 <= 0xdfff) {
          c = 0x10000 + ((c - 0xd800) << 10) + (c2 - 0xdc00);
          i++;
        } else c = 0xfffd;
      } else if (c >= 0xdc00 && c <= 0xdfff) c = 0xfffd;
      if (c < 0x80) bytes.push(c);
      else if (c < 0x800) bytes.push(0xc0 | (c >> 6), 0x80 | (c & 0x3f));
      else if (c < 0x10000) bytes.push(0xe0 | (c >> 12), 0x80 | ((c >> 6) & 0x3f), 0x80 | (c & 0x3f));
      else bytes.push(0xf0 | (c >> 18), 0x80 | ((c >> 12) & 0x3f), 0x80 | ((c >> 6) & 0x3f), 0x80 | (c & 0x3f));
    }
    return new Uint8Array(bytes);
  }
}
class TextDecoder {
  constructor(label, options) {
    label = String(label || 'utf-8').toLowerCase().trim();
    if (['utf-8', 'utf8', 'unicode-1-1-utf-8', 'unicode11utf8',
         'unicode20utf8', 'x-unicode20utf8'].indexOf(label) >= 0) {
      this.encoding = 'utf-8';
    } else if (['gbk', 'gb2312', 'gb18030', 'x-gbk', 'chinese',
         'csgb2312', 'iso-ir-58', 'gb_2312', 'gb_2312-80'].indexOf(label) >= 0) {
      // GBK/GB2312/GB18030 统一走宿主 GBK 解码（batch257）：
      // 全站 GBK 页面 fetch().arrayBuffer() 后可直接解，
      // 不必等响应头 charset 声明。
      this.encoding = 'gbk';
    } else {
      throw new RangeError('TextDecoder 只支持 utf-8 / gbk，不支持 ' + label);
    }
    this.fatal = !!(options && options.fatal);
    this.ignoreBOM = !!(options && options.ignoreBOM);
  }
  decode(input) {
    if (input === undefined) return '';
    var bytes;
    if (input instanceof ArrayBuffer) bytes = new Uint8Array(input);
    else if (ArrayBuffer.isView(input)) bytes = new Uint8Array(input.buffer, input.byteOffset, input.byteLength);
    else throw new TypeError('TextDecoder.decode 需要 ArrayBuffer/TypedArray');
    if (this.encoding === 'gbk') {
      // 宿主同步解码回 base64(utf8)，避开桥字符串 NUL 截断。
      var b64 = __hostSync('text.decodeGbk', JSON.stringify({
        dataBase64: __moliBytesToB64(bytes), fatal: this.fatal
      }));
      return new TextDecoder('utf-8').decode(__moliB64ToBytes(b64));
    }
    var out = '', i = 0;
    if (!this.ignoreBOM && bytes.length >= 3 &&
        bytes[0] === 0xef && bytes[1] === 0xbb && bytes[2] === 0xbf) i = 3;
    while (i < bytes.length) {
      var b = bytes[i], cp, len;
      if (b < 0x80) { cp = b; len = 1; }
      else if (b >= 0xc2 && b <= 0xdf) { cp = b & 0x1f; len = 2; }
      else if (b >= 0xe0 && b <= 0xef) { cp = b & 0x0f; len = 3; }
      else if (b >= 0xf0 && b <= 0xf4) { cp = b & 0x07; len = 4; }
      else { cp = -1; len = 1; }
      if (cp >= 0 && len > 1) {
        if (i + len > bytes.length) { cp = -1; len = bytes.length - i; }
        else {
          for (var j = 1; j < len; j++) {
            var cb = bytes[i + j];
            if ((cb & 0xc0) !== 0x80) { cp = -1; len = j; break; }
            cp = (cp << 6) | (cb & 0x3f);
          }
          if (cp >= 0) {
            var min = len === 2 ? 0x80 : len === 3 ? 0x800 : 0x10000;
            if (cp < min || cp > 0x10ffff || (cp >= 0xd800 && cp <= 0xdfff)) cp = -1;
          }
        }
      }
      if (cp < 0) {
        if (this.fatal) throw new TypeError('TextDecoder: 无效的 UTF-8 字节序列');
        out += '�';
        i += Math.max(1, len);
        continue;
      }
      out += String.fromCodePoint(cp);
      i += len;
    }
    return out;
  }
}
globalThis.TextEncoder = TextEncoder;
globalThis.TextDecoder = TextDecoder;

// ---- DOMParser / 选择器（batch257） ----
// 纯 JS 解析 HTML 为节点树 + CSS 选择器子集，让扩展用
// querySelector(All) 取数替代正则。支持：标签/*/#id/.class、
// [attr][attr=v][attr^=$=*~=|=]、后代/子代>/相邻+/兄弟~、
// 逗号分组、:first/last/nth-child、:first/last/nth-of-type、
// :not(简单选择器)、:empty、:root。节点：tagName/attributes/
// children/childNodes/parentNode/textContent/innerHTML/
// outerHTML/getAttribute/hasAttribute/classList/dataset/id/
// className/href/src/closest/matches/querySelector(All)/
// getElementsByTagName/ClassName；Document 另有
// documentElement/head/body/title/getElementById。
var __moliVoidTags = {area:1,base:1,br:1,col:1,embed:1,hr:1,img:1,input:1,link:1,meta:1,param:1,source:1,track:1,wbr:1};
var __moliRawTags = {script:1,style:1,textarea:1,title:1};
var __moliAutoClose = {p:['p'],li:['li'],dt:['dt','dd'],dd:['dt','dd'],tr:['tr','td','th'],td:['td','th'],th:['td','th'],option:['option'],thead:['tbody','tfoot'],tbody:['tbody','tfoot']};
function __moliDecodeEntities(s) {
  if (s.indexOf('&') < 0) return s;
  var named = {amp:'&',lt:'<',gt:'>',quot:'"',apos:"'",nbsp:'\u00a0',copy:'©',reg:'®',hellip:'…',mdash:'—',ndash:'–',lsquo:'‘',rsquo:'’',ldquo:'“',rdquo:'”',laquo:'«',raquo:'»',middot:'·',deg:'°',plusmn:'±',times:'×',divide:'÷',yen:'¥',pound:'£',euro:'€',cent:'¢'};
  return s.replace(/&(#x[0-9a-fA-F]+|#\d+|[a-zA-Z][a-zA-Z0-9]+);/g, function (m, body) {
    if (body.charAt(0) === '#') {
      var cp = body.charAt(1) === 'x' || body.charAt(1) === 'X'
        ? parseInt(body.slice(2), 16) : parseInt(body.slice(1), 10);
      return isFinite(cp) && cp > 0 && cp <= 0x10ffff ? String.fromCodePoint(cp) : m;
    }
    var v = named[body.toLowerCase()];
    return v === undefined ? m : v;
  });
}
function __moliEscapeHtml(s) {
  return String(s).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
}
function __moliEscapeAttr(s) {
  return __moliEscapeHtml(s).replace(/"/g, '&quot;');
}
class __MoliNode {
  constructor(nodeType, nodeName) {
    this.nodeType = nodeType;
    this.nodeName = nodeName;
    this.childNodes = [];
    this.parentNode = null;
    this.ownerDocument = null;
  }
  get children() {
    return this.childNodes.filter(function (n) { return n.nodeType === 1; });
  }
  get firstChild() { return this.childNodes[0] || null; }
  get lastChild() { return this.childNodes[this.childNodes.length - 1] || null; }
  get firstElementChild() { return this.children[0] || null; }
  get lastElementChild() { var c = this.children; return c[c.length - 1] || null; }
  get nextSibling() {
    if (!this.parentNode) return null;
    var sib = this.parentNode.childNodes;
    var i = sib.indexOf(this);
    return i >= 0 && i + 1 < sib.length ? sib[i + 1] : null;
  }
  get previousSibling() {
    if (!this.parentNode) return null;
    var sib = this.parentNode.childNodes;
    var i = sib.indexOf(this);
    return i > 0 ? sib[i - 1] : null;
  }
  get nextElementSibling() {
    var n = this.nextSibling;
    while (n && n.nodeType !== 1) n = n.nextSibling;
    return n;
  }
  get previousElementSibling() {
    var n = this.previousSibling;
    while (n && n.nodeType !== 1) n = n.previousSibling;
    return n;
  }
  get textContent() {
    if (this.nodeType === 3) return this.nodeValue;
    var out = '';
    for (var i = 0; i < this.childNodes.length; i++) out += this.childNodes[i].textContent;
    return out;
  }
  set textContent(v) {
    if (this.nodeType === 3) { this.nodeValue = String(v); return; }
    var t = new __MoliNode(3, '#text');
    t.nodeValue = String(v);
    t.parentNode = this;
    t.ownerDocument = this.ownerDocument;
    this.childNodes = [t];
  }
  appendChild(node) {
    if (node.parentNode) node.parentNode.removeChild(node);
    node.parentNode = this;
    this.childNodes.push(node);
    return node;
  }
  removeChild(node) {
    var i = this.childNodes.indexOf(node);
    if (i >= 0) { this.childNodes.splice(i, 1); node.parentNode = null; }
    return node;
  }
  remove() { if (this.parentNode) this.parentNode.removeChild(this); }
  querySelector(sel) { return __moliQueryAll(this, sel)[0] || null; }
  querySelectorAll(sel) { return __moliQueryAll(this, sel); }
  getElementsByTagName(tag) {
    tag = String(tag).toLowerCase();
    return __moliDescendants(this).filter(function (el) {
      return tag === '*' || el._tag === tag;
    });
  }
  getElementsByClassName(cls) {
    var names = String(cls).trim().split(/\s+/).filter(Boolean);
    return __moliDescendants(this).filter(function (el) {
      return names.every(function (n) { return el.classList.contains(n); });
    });
  }
}
class __MoliElement extends __MoliNode {
  constructor(tag) {
    super(1, tag.toUpperCase());
    this._tag = tag;
    this.tagName = tag.toUpperCase();
    this.localName = tag;
    this._attrs = {};
    this._attrOrder = [];
  }
  get attributes() {
    var self = this;
    return this._attrOrder.map(function (name) {
      return { name: name, value: self._attrs[name] };
    });
  }
  getAttribute(name) {
    name = String(name).toLowerCase();
    return Object.prototype.hasOwnProperty.call(this._attrs, name) ? this._attrs[name] : null;
  }
  setAttribute(name, value) {
    name = String(name).toLowerCase();
    if (!Object.prototype.hasOwnProperty.call(this._attrs, name)) this._attrOrder.push(name);
    this._attrs[name] = String(value);
  }
  hasAttribute(name) {
    return Object.prototype.hasOwnProperty.call(this._attrs, String(name).toLowerCase());
  }
  removeAttribute(name) {
    name = String(name).toLowerCase();
    delete this._attrs[name];
    this._attrOrder = this._attrOrder.filter(function (n) { return n !== name; });
  }
  get id() { return this.getAttribute('id') || ''; }
  set id(v) { this.setAttribute('id', v); }
  get className() { return this.getAttribute('class') || ''; }
  set className(v) { this.setAttribute('class', v); }
  get classList() {
    var self = this;
    var list = function () { return self.className.trim().split(/\s+/).filter(Boolean); };
    return {
      contains: function (n) { return list().indexOf(String(n)) >= 0; },
      add: function (n) { if (!this.contains(n)) self.className = list().concat([String(n)]).join(' '); },
      remove: function (n) { self.className = list().filter(function (x) { return x !== String(n); }).join(' '); },
      toggle: function (n) { if (this.contains(n)) { this.remove(n); return false; } this.add(n); return true; },
      get length() { return list().length; }
    };
  }
  get dataset() {
    var out = {}, self = this;
    this._attrOrder.forEach(function (name) {
      if (name.indexOf('data-') === 0) {
        var key = name.slice(5).replace(/-([a-z])/g, function (_, c) { return c.toUpperCase(); });
        out[key] = self._attrs[name];
      }
    });
    return out;
  }
  get href() { return this.getAttribute('href'); }
  get src() { return this.getAttribute('src'); }
  get innerHTML() {
    return this.childNodes.map(__moliSerialize).join('');
  }
  set innerHTML(html) {
    var frag = __moliParseFragment(String(html), this.ownerDocument);
    var self = this;
    this.childNodes = [];
    frag.childNodes.slice().forEach(function (n) { self.appendChild(n); });
  }
  get outerHTML() { return __moliSerialize(this); }
  matches(sel) { return __moliMatchesSelector(this, sel); }
  closest(sel) {
    var node = this;
    while (node && node.nodeType === 1) {
      if (__moliMatchesSelector(node, sel)) return node;
      node = node.parentNode;
    }
    return null;
  }
}
function __moliSerialize(node) {
  if (node.nodeType === 3) return __moliEscapeHtml(node.nodeValue);
  if (node.nodeType !== 1) return node.childNodes.map(__moliSerialize).join('');
  var attrs = node._attrOrder.map(function (name) {
    return ' ' + name + '="' + __moliEscapeAttr(node._attrs[name]) + '"';
  }).join('');
  if (__moliVoidTags[node._tag]) return '<' + node._tag + attrs + '>';
  return '<' + node._tag + attrs + '>' +
    node.childNodes.map(__moliSerialize).join('') + '</' + node._tag + '>';
}
function __moliDescendants(root) {
  var out = [];
  (function walk(node) {
    for (var i = 0; i < node.childNodes.length; i++) {
      var child = node.childNodes[i];
      if (child.nodeType === 1) { out.push(child); walk(child); }
    }
  })(root);
  return out;
}
function __moliParseFragment(html, doc) {
  var root = new __MoliNode(11, '#document-fragment');
  root.ownerDocument = doc || null;
  var stack = [root];
  var i = 0;
  function top() { return stack[stack.length - 1]; }
  function addText(text) {
    if (!text) return;
    var t = new __MoliNode(3, '#text');
    t.nodeValue = __moliDecodeEntities(text);
    t.ownerDocument = doc || null;
    top().appendChild(t);
  }
  while (i < html.length) {
    var lt = html.indexOf('<', i);
    if (lt < 0) { addText(html.slice(i)); break; }
    if (lt > i) addText(html.slice(i, lt));
    if (html.startsWith('<!--', lt)) {
      var commentEnd = html.indexOf('-->', lt + 4);
      i = commentEnd < 0 ? html.length : commentEnd + 3;
      continue;
    }
    if (html.startsWith('<!', lt) || html.startsWith('<?', lt)) {
      var declEnd = html.indexOf('>', lt);
      i = declEnd < 0 ? html.length : declEnd + 1;
      continue;
    }
    var tagMatch = /^<(\/?)([a-zA-Z][a-zA-Z0-9:-]*)/.exec(html.slice(lt, lt + 80));
    if (!tagMatch) { addText('<'); i = lt + 1; continue; }
    var closing = tagMatch[1] === '/';
    var tag = tagMatch[2].toLowerCase();
    // 找标签结束 >（引号内 > 不算）。
    var j = lt + tagMatch[0].length, quote = null;
    while (j < html.length) {
      var ch = html.charAt(j);
      if (quote) { if (ch === quote) quote = null; }
      else if (ch === '"' || ch === "'") quote = ch;
      else if (ch === '>') break;
      j++;
    }
    var inside = html.slice(lt + tagMatch[0].length, j);
    i = j < html.length ? j + 1 : html.length;
    if (closing) {
      for (var s = stack.length - 1; s > 0; s--) {
        if (stack[s]._tag === tag) { stack.length = s; break; }
      }
      continue;
    }
    var selfClosing = /\/\s*$/.test(inside);
    var el = new __MoliElement(tag);
    el.ownerDocument = doc || null;
    var attrRe = /([^\s"'<>\/=]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'<>\/=]+)))?/g;
    var am;
    while ((am = attrRe.exec(inside)) !== null) {
      var attrName = am[1].toLowerCase();
      if (attrName === '/') continue;
      var attrValue = am[2] !== undefined ? am[2]
        : am[3] !== undefined ? am[3]
        : am[4] !== undefined ? am[4] : '';
      if (!el.hasAttribute(attrName)) {
        el.setAttribute(attrName, __moliDecodeEntities(attrValue));
      }
    }
    var closes = __moliAutoClose[tag];
    if (closes) {
      while (stack.length > 1 && closes.indexOf(top()._tag) >= 0) stack.pop();
    }
    top().appendChild(el);
    if (__moliVoidTags[tag] || selfClosing) continue;
    if (__moliRawTags[tag]) {
      var closeRe = new RegExp('</' + tag + '\\s*>', 'i');
      var rest = html.slice(i);
      var cm = closeRe.exec(rest);
      var raw = cm ? rest.slice(0, cm.index) : rest;
      if (raw) {
        var rt = new __MoliNode(3, '#text');
        rt.nodeValue = (tag === 'textarea' || tag === 'title')
          ? __moliDecodeEntities(raw) : raw;
        rt.ownerDocument = doc || null;
        el.appendChild(rt);
      }
      i = cm ? i + cm.index + cm[0].length : html.length;
      continue;
    }
    stack.push(el);
  }
  return root;
}
// 选择器解析：分组 -> 组合链 [{combinator, compound}]，
// compound = {tag,id,classes,attrs:[{name,op,value}],pseudos:[{name,arg}]}
function __moliSplitSelectorGroups(sel) {
  var groups = [], depth = 0, quote = null, start = 0;
  for (var i = 0; i < sel.length; i++) {
    var ch = sel.charAt(i);
    if (quote) { if (ch === quote) quote = null; continue; }
    if (ch === '"' || ch === "'") quote = ch;
    else if (ch === '[' || ch === '(') depth++;
    else if (ch === ']' || ch === ')') depth--;
    else if (ch === ',' && depth === 0) {
      groups.push(sel.slice(start, i).trim());
      start = i + 1;
    }
  }
  groups.push(sel.slice(start).trim());
  return groups.filter(Boolean);
}
function __moliParseCompound(text, pos) {
  var compound = { tag: null, id: null, classes: [], attrs: [], pseudos: [] };
  var i = pos;
  var tagMatch = /^(\*|[a-zA-Z][a-zA-Z0-9_-]*)/.exec(text.slice(i));
  if (tagMatch) {
    compound.tag = tagMatch[1] === '*' ? '*' : tagMatch[1].toLowerCase();
    i += tagMatch[0].length;
  }
  while (i < text.length) {
    var ch = text.charAt(i);
    if (ch === '#' || ch === '.') {
      var nameMatch = /^[^\s.#\[\]:>+~,*()]+/.exec(text.slice(i + 1));
      if (!nameMatch) throw new Error('选择器语法错误: ' + text);
      if (ch === '#') compound.id = nameMatch[0];
      else compound.classes.push(nameMatch[0]);
      i += 1 + nameMatch[0].length;
    } else if (ch === '[') {
      var end = i + 1, quote = null;
      while (end < text.length) {
        var c = text.charAt(end);
        if (quote) { if (c === quote) quote = null; }
        else if (c === '"' || c === "'") quote = c;
        else if (c === ']') break;
        end++;
      }
      if (end >= text.length) throw new Error('选择器语法错误: ' + text);
      var body = text.slice(i + 1, end).trim();
      var attrMatch = /^([^\s~|^$*=\]]+)\s*(?:(~=|\|=|\^=|\$=|\*=|=)\s*(?:"([^"]*)"|'([^']*)'|([^\s\]]+))\s*[isIS]?)?$/.exec(body);
      if (!attrMatch) throw new Error('选择器语法错误: [' + body + ']');
      compound.attrs.push({
        name: attrMatch[1].toLowerCase(),
        op: attrMatch[2] || null,
        value: attrMatch[3] !== undefined ? attrMatch[3]
          : attrMatch[4] !== undefined ? attrMatch[4]
          : attrMatch[5] !== undefined ? attrMatch[5] : null
      });
      i = end + 1;
    } else if (ch === ':') {
      var pseudoMatch = /^::?([a-zA-Z-]+)/.exec(text.slice(i));
      if (!pseudoMatch) throw new Error('选择器语法错误: ' + text);
      var pseudoName = pseudoMatch[1].toLowerCase();
      i += pseudoMatch[0].length;
      var arg = null;
      if (text.charAt(i) === '(') {
        var depth = 1, k = i + 1, q = null;
        while (k < text.length && depth > 0) {
          var pc = text.charAt(k);
          if (q) { if (pc === q) q = null; }
          else if (pc === '"' || pc === "'") q = pc;
          else if (pc === '(') depth++;
          else if (pc === ')') depth--;
          k++;
        }
        arg = text.slice(i + 1, k - 1).trim();
        i = k;
      }
      compound.pseudos.push({ name: pseudoName, arg: arg });
    } else break;
  }
  if (!compound.tag && !compound.id && !compound.classes.length &&
      !compound.attrs.length && !compound.pseudos.length) {
    throw new Error('选择器语法错误: ' + text);
  }
  return { compound: compound, next: i };
}
function __moliParseSelectorGroup(group) {
  var chain = [];
  var i = 0, combinator = null;
  while (i < group.length) {
    var sawSpace = false;
    while (i < group.length && /\s/.test(group.charAt(i))) { i++; sawSpace = true; }
    if (i >= group.length) break;
    var ch = group.charAt(i);
    if (ch === '>' || ch === '+' || ch === '~') {
      combinator = ch;
      i++;
      continue;
    }
    if (chain.length && combinator === null) {
      if (!sawSpace) throw new Error('选择器语法错误: ' + group);
      combinator = ' ';
    }
    var parsed = __moliParseCompound(group, i);
    chain.push({ combinator: chain.length ? (combinator || ' ') : null, compound: parsed.compound });
    i = parsed.next;
    combinator = null;
  }
  if (!chain.length) throw new Error('选择器为空');
  return chain;
}
function __moliNthMatches(expr, index) {
  // index 1 起。
  expr = String(expr || '').replace(/\s+/g, '').toLowerCase();
  if (expr === 'odd') return index % 2 === 1;
  if (expr === 'even') return index % 2 === 0;
  var m = /^([+-]?\d*)n([+-]\d+)?$/.exec(expr);
  if (m) {
    var a = m[1] === '' || m[1] === '+' ? 1 : m[1] === '-' ? -1 : parseInt(m[1], 10);
    var b = m[2] ? parseInt(m[2], 10) : 0;
    if (a === 0) return index === b;
    var diff = index - b;
    return diff % a === 0 && diff / a >= 0;
  }
  return index === parseInt(expr, 10);
}
function __moliMatchCompound(el, compound) {
  if (!el || el.nodeType !== 1) return false;
  if (compound.tag && compound.tag !== '*' && el._tag !== compound.tag) return false;
  if (compound.id !== null && el.id !== compound.id) return false;
  for (var i = 0; i < compound.classes.length; i++) {
    if (!el.classList.contains(compound.classes[i])) return false;
  }
  for (var a = 0; a < compound.attrs.length; a++) {
    var attr = compound.attrs[a];
    var value = el.getAttribute(attr.name);
    if (value === null) return false;
    if (!attr.op) continue;
    var want = attr.value || '';
    if (attr.op === '=' && value !== want) return false;
    else if (attr.op === '^=' && value.indexOf(want) !== 0) return false;
    else if (attr.op === '$=' && (want === '' || value.slice(-want.length) !== want)) return false;
    else if (attr.op === '*=' && value.indexOf(want) < 0) return false;
    else if (attr.op === '~=' && value.trim().split(/\s+/).indexOf(want) < 0) return false;
    else if (attr.op === '|=' && value !== want && value.indexOf(want + '-') !== 0) return false;
  }
  for (var p = 0; p < compound.pseudos.length; p++) {
    var pseudo = compound.pseudos[p];
    var siblings = el.parentNode ? el.parentNode.children : [el];
    var ofType = siblings.filter(function (s) { return s._tag === el._tag; });
    if (pseudo.name === 'first-child') { if (siblings[0] !== el) return false; }
    else if (pseudo.name === 'last-child') { if (siblings[siblings.length - 1] !== el) return false; }
    else if (pseudo.name === 'nth-child') { if (!__moliNthMatches(pseudo.arg, siblings.indexOf(el) + 1)) return false; }
    else if (pseudo.name === 'nth-last-child') { if (!__moliNthMatches(pseudo.arg, siblings.length - siblings.indexOf(el))) return false; }
    else if (pseudo.name === 'first-of-type') { if (ofType[0] !== el) return false; }
    else if (pseudo.name === 'last-of-type') { if (ofType[ofType.length - 1] !== el) return false; }
    else if (pseudo.name === 'nth-of-type') { if (!__moliNthMatches(pseudo.arg, ofType.indexOf(el) + 1)) return false; }
    else if (pseudo.name === 'nth-last-of-type') { if (!__moliNthMatches(pseudo.arg, ofType.length - ofType.indexOf(el))) return false; }
    else if (pseudo.name === 'only-child') { if (siblings.length !== 1) return false; }
    else if (pseudo.name === 'only-of-type') { if (ofType.length !== 1) return false; }
    else if (pseudo.name === 'empty') { if (el.childNodes.length) return false; }
    else if (pseudo.name === 'root') { if (!el.ownerDocument || el.ownerDocument.documentElement !== el) return false; }
    else if (pseudo.name === 'not') {
      var inner = __moliParseCompound(String(pseudo.arg || ''), 0).compound;
      if (__moliMatchCompound(el, inner)) return false;
    } else if (pseudo.name === 'checked' || pseudo.name === 'disabled' || pseudo.name === 'enabled') {
      var has = el.hasAttribute(pseudo.name === 'enabled' ? 'disabled' : pseudo.name);
      if (pseudo.name === 'enabled' ? has : !has) return false;
    } else {
      throw new Error('选择器不支持伪类 :' + pseudo.name);
    }
  }
  return true;
}
function __moliMatchChain(el, chain, index) {
  if (!__moliMatchCompound(el, chain[index].compound)) return false;
  if (index === 0) return true;
  var combinator = chain[index].combinator;
  if (combinator === '>') {
    return !!el.parentNode && __moliMatchChain(el.parentNode, chain, index - 1);
  }
  if (combinator === '+') {
    var prev = el.previousElementSibling;
    return !!prev && __moliMatchChain(prev, chain, index - 1);
  }
  if (combinator === '~') {
    var sib = el.previousElementSibling;
    while (sib) {
      if (__moliMatchChain(sib, chain, index - 1)) return true;
      sib = sib.previousElementSibling;
    }
    return false;
  }
  var ancestor = el.parentNode;
  while (ancestor) {
    if (ancestor.nodeType === 1 && __moliMatchChain(ancestor, chain, index - 1)) return true;
    ancestor = ancestor.parentNode;
  }
  return false;
}
function __moliQueryAll(root, sel) {
  var groups = __moliSplitSelectorGroups(String(sel));
  if (!groups.length) throw new Error('选择器为空');
  var chains = groups.map(__moliParseSelectorGroup);
  return __moliDescendants(root).filter(function (el) {
    return chains.some(function (chain) {
      return __moliMatchChain(el, chain, chain.length - 1);
    });
  });
}
function __moliMatchesSelector(el, sel) {
  var groups = __moliSplitSelectorGroups(String(sel));
  return groups.some(function (group) {
    var chain = __moliParseSelectorGroup(group);
    return __moliMatchChain(el, chain, chain.length - 1);
  });
}
class DOMParser {
  parseFromString(html, type) {
    var doc = new __MoliNode(9, '#document');
    doc.ownerDocument = doc;
    var frag = __moliParseFragment(String(html === undefined ? '' : html), doc);
    frag.childNodes.slice().forEach(function (n) { doc.appendChild(n); });
    var htmlEl = doc.children.filter(function (el) { return el._tag === 'html'; })[0];
    if (!htmlEl) {
      htmlEl = new __MoliElement('html');
      htmlEl.ownerDocument = doc;
      var head = new __MoliElement('head');
      head.ownerDocument = doc;
      var body = new __MoliElement('body');
      body.ownerDocument = doc;
      htmlEl.appendChild(head);
      htmlEl.appendChild(body);
      doc.childNodes.slice().forEach(function (n) {
        if (n.nodeType === 1 && n._tag === 'head') {
          n.childNodes.slice().forEach(function (c) { head.appendChild(c); });
          doc.removeChild(n);
        } else if (n.nodeType === 1 && n._tag === 'body') {
          n.childNodes.slice().forEach(function (c) { body.appendChild(c); });
          n._attrOrder.forEach(function (name) { body.setAttribute(name, n._attrs[name]); });
          doc.removeChild(n);
        } else {
          body.appendChild(n);
        }
      });
      doc.appendChild(htmlEl);
    }
    doc.documentElement = htmlEl;
    doc.head = htmlEl.children.filter(function (el) { return el._tag === 'head'; })[0] || null;
    doc.body = htmlEl.children.filter(function (el) { return el._tag === 'body'; })[0] || null;
    var titleEl = doc.querySelector('title');
    doc.title = titleEl ? titleEl.textContent : '';
    doc.getElementById = function (id) {
      return __moliDescendants(doc).filter(function (el) { return el.id === String(id); })[0] || null;
    };
    doc.createElement = function (tag) {
      var el = new __MoliElement(String(tag).toLowerCase());
      el.ownerDocument = doc;
      return el;
    };
    return doc;
  }
}
globalThis.DOMParser = DOMParser;

// ---- Headers ----
class Headers {
  constructor(init) {
    this._map = {};
    this._order = [];
    if (!init) return;
    if (init instanceof Headers) {
      var self = this;
      init.forEach(function (v, k) { self.append(k, v); });
    } else if (Array.isArray(init)) {
      for (var i = 0; i < init.length; i++) this.append(init[i][0], init[i][1]);
    } else if (typeof init === 'object') {
      for (var k in init) this.append(k, init[k]);
    }
  }
  _norm(k) { return String(k).toLowerCase(); }
  append(k, v) {
    k = this._norm(k); v = String(v);
    if (this._map[k] === undefined) { this._map[k] = v; this._order.push(k); }
    else this._map[k] += ', ' + v;
  }
  set(k, v) {
    k = this._norm(k);
    if (this._map[k] === undefined) this._order.push(k);
    this._map[k] = String(v);
  }
  get(k) {
    var v = this._map[this._norm(k)];
    return v === undefined ? null : v;
  }
  has(k) { return this._map[this._norm(k)] !== undefined; }
  delete(k) {
    k = this._norm(k);
    delete this._map[k];
    this._order = this._order.filter(function (x) { return x !== k; });
  }
  forEach(cb, thisArg) {
    var self = this;
    this._order.forEach(function (k) { cb.call(thisArg, self._map[k], k, self); });
  }
  entries() {
    var self = this;
    return this._order.map(function (k) { return [k, self._map[k]]; })[Symbol.iterator]();
  }
  keys() { return this._order.slice()[Symbol.iterator](); }
  values() {
    var self = this;
    return this._order.map(function (k) { return self._map[k]; })[Symbol.iterator]();
  }
  [Symbol.iterator]() { return this.entries(); }
  _toObject() {
    var o = {}, self = this;
    this._order.forEach(function (k) { o[k] = self._map[k]; });
    return o;
  }
}
globalThis.Headers = Headers;

// ---- URLSearchParams / URL（常用子集） ----
function __moliFormEncode(s) {
  return encodeURIComponent(String(s)).replace(/%20/g, '+')
    .replace(/[!'()~]/g, function (c) {
      return '%' + c.charCodeAt(0).toString(16).toUpperCase();
    });
}
function __moliFormDecode(s) {
  s = String(s).replace(/\+/g, ' ');
  try { return decodeURIComponent(s); } catch (e) { return s; }
}
class URLSearchParams {
  constructor(init) {
    this._pairs = [];
    this._onChange = null;
    if (init === undefined || init === null) return;
    if (typeof init === 'string') this._setFromString(init);
    else if (init instanceof URLSearchParams) {
      this._pairs = init._pairs.map(function (p) { return [p[0], p[1]]; });
    } else if (Array.isArray(init)) {
      for (var i = 0; i < init.length; i++) {
        if (!init[i] || init[i].length < 2) {
          throw new TypeError('URLSearchParams 条目须为 [name, value]');
        }
        this._pairs.push([String(init[i][0]), String(init[i][1])]);
      }
    } else if (typeof init === 'object') {
      for (var k in init) this._pairs.push([k, String(init[k])]);
    }
  }
  _setFromString(s) {
    s = String(s);
    if (s.charAt(0) === '?') s = s.slice(1);
    this._pairs = [];
    if (!s) return;
    var parts = s.split('&');
    for (var i = 0; i < parts.length; i++) {
      if (!parts[i]) continue;
      var eq = parts[i].indexOf('=');
      var k = eq < 0 ? parts[i] : parts[i].slice(0, eq);
      var v = eq < 0 ? '' : parts[i].slice(eq + 1);
      this._pairs.push([__moliFormDecode(k), __moliFormDecode(v)]);
    }
  }
  _changed() { if (this._onChange) this._onChange(); }
  get(name) {
    name = String(name);
    for (var i = 0; i < this._pairs.length; i++) {
      if (this._pairs[i][0] === name) return this._pairs[i][1];
    }
    return null;
  }
  getAll(name) {
    name = String(name);
    return this._pairs.filter(function (p) { return p[0] === name; })
      .map(function (p) { return p[1]; });
  }
  has(name) { return this.get(name) !== null; }
  set(name, value) {
    name = String(name); value = String(value);
    var found = false, next = [];
    for (var i = 0; i < this._pairs.length; i++) {
      if (this._pairs[i][0] === name) {
        if (!found) { next.push([name, value]); found = true; }
      } else next.push(this._pairs[i]);
    }
    if (!found) next.push([name, value]);
    this._pairs = next;
    this._changed();
  }
  append(name, value) {
    this._pairs.push([String(name), String(value)]);
    this._changed();
  }
  delete(name) {
    name = String(name);
    this._pairs = this._pairs.filter(function (p) { return p[0] !== name; });
    this._changed();
  }
  get size() { return this._pairs.length; }
  entries() {
    return this._pairs.map(function (p) { return [p[0], p[1]]; })[Symbol.iterator]();
  }
  keys() { return this._pairs.map(function (p) { return p[0]; })[Symbol.iterator](); }
  values() { return this._pairs.map(function (p) { return p[1]; })[Symbol.iterator](); }
  forEach(cb, thisArg) {
    var self = this;
    this._pairs.forEach(function (p) { cb.call(thisArg, p[1], p[0], self); });
  }
  [Symbol.iterator]() { return this.entries(); }
  toString() {
    return this._pairs.map(function (p) {
      return __moliFormEncode(p[0]) + '=' + __moliFormEncode(p[1]);
    }).join('&');
  }
}
function __moliResolvePath(path) {
  if (!path) return path;
  var absolute = path.charAt(0) === '/';
  var trailing = /\/(\.|\.\.)?$/.test(path);
  var out = [];
  var parts = path.split('/');
  for (var i = 0; i < parts.length; i++) {
    var part = parts[i];
    if (part === '' || part === '.') continue;
    if (part === '..') { out.pop(); continue; }
    out.push(part);
  }
  var resolved = (absolute ? '/' : '') + out.join('/');
  if (trailing && resolved.charAt(resolved.length - 1) !== '/') resolved += '/';
  if (resolved === '' && absolute) resolved = '/';
  return resolved;
}
var __moliUrlRe = /^([a-zA-Z][a-zA-Z0-9+.-]*:)?(\/\/([^\/?#]*))?([^?#]*)(\?[^#]*)?(#.*)?$/;
var __moliDefaultPorts = { 'http:': '80', 'https:': '443', 'ws:': '80', 'wss:': '443', 'ftp:': '21' };
class URL {
  constructor(url, base) {
    url = String(url);
    var m = __moliUrlRe.exec(url);
    if (!m) throw new TypeError('Invalid URL: ' + url);
    var protocol = m[1] || '', authority = m[3], path = m[4] || '';
    var search = m[5] || '', hash = m[6] || '';
    this._hasAuthority = m[2] !== undefined;
    if (!protocol) {
      if (base === undefined) {
        throw new TypeError('Invalid URL（相对 URL 需要 base）: ' + url);
      }
      var b = new URL(base);
      protocol = b.protocol;
      if (authority === undefined) {
        authority = b._authorityRaw;
        this._hasAuthority = b._hasAuthority;
        if (path === '') {
          path = b.pathname;
          if (!search) search = b.search;
        } else if (path.charAt(0) !== '/') {
          path = __moliResolvePath(
            b.pathname.slice(0, b.pathname.lastIndexOf('/') + 1) + path);
        } else path = __moliResolvePath(path);
      } else path = __moliResolvePath(path);
    } else {
      path = __moliResolvePath(path);
    }
    this._protocol = protocol.toLowerCase();
    this._authorityRaw = authority || '';
    this.username = '';
    this.password = '';
    var auth = this._authorityRaw;
    var at = auth.lastIndexOf('@');
    if (at >= 0) {
      var ui = auth.slice(0, at);
      auth = auth.slice(at + 1);
      var ci = ui.indexOf(':');
      if (ci >= 0) { this.username = ui.slice(0, ci); this.password = ui.slice(ci + 1); }
      else this.username = ui;
    }
    this._hostname = '';
    this._port = '';
    if (auth.charAt(0) === '[') {
      var end = auth.indexOf(']');
      this._hostname = auth.slice(0, end + 1);
      if (auth.charAt(end + 1) === ':') this._port = auth.slice(end + 2);
    } else {
      var ci2 = auth.lastIndexOf(':');
      if (ci2 >= 0 && /^\d*$/.test(auth.slice(ci2 + 1))) {
        this._hostname = auth.slice(0, ci2);
        this._port = auth.slice(ci2 + 1);
      } else this._hostname = auth;
    }
    this._hostname = this._hostname.toLowerCase();
    if (__moliDefaultPorts[this._protocol] === this._port) this._port = '';
    this._pathname = path || (this._hasAuthority ? '/' : '');
    this._hash = hash;
    this._searchRaw = search;
    this._searchDirty = false;
    var self = this;
    this.searchParams = new URLSearchParams(search);
    this.searchParams._onChange = function () { self._searchDirty = true; };
  }
  get protocol() { return this._protocol; }
  set protocol(v) {
    v = String(v);
    if (!/^[a-zA-Z][a-zA-Z0-9+.-]*:?$/.test(v)) return;
    this._protocol = (v.charAt(v.length - 1) === ':' ? v : v + ':').toLowerCase();
    if (__moliDefaultPorts[this._protocol] === this._port) this._port = '';
  }
  get host() { return this._port ? this._hostname + ':' + this._port : this._hostname; }
  set host(v) {
    v = String(v);
    var ci = v.lastIndexOf(':');
    if (v.charAt(0) !== '[' && ci >= 0 && /^\d*$/.test(v.slice(ci + 1))) {
      this._hostname = v.slice(0, ci).toLowerCase();
      this._port = v.slice(ci + 1);
    } else this._hostname = v.toLowerCase();
    if (__moliDefaultPorts[this._protocol] === this._port) this._port = '';
  }
  get hostname() { return this._hostname; }
  set hostname(v) { this._hostname = String(v).toLowerCase(); }
  get port() { return this._port; }
  set port(v) {
    v = String(v);
    if (v === '') { this._port = ''; return; }
    if (!/^\d+$/.test(v)) return;
    this._port = __moliDefaultPorts[this._protocol] === v ? '' : v;
  }
  get pathname() { return this._pathname; }
  set pathname(v) {
    v = String(v);
    if (this._hasAuthority && v.charAt(0) !== '/') v = '/' + v;
    this._pathname = __moliResolvePath(v);
  }
  get search() {
    if (this._searchDirty) {
      var qs = this.searchParams.toString();
      return qs ? '?' + qs : '';
    }
    return this._searchRaw;
  }
  set search(v) {
    v = String(v);
    this.searchParams._setFromString(v);
    this._searchRaw = v ? (v.charAt(0) === '?' ? v : '?' + v) : '';
    this._searchDirty = false;
  }
  get hash() { return this._hash; }
  set hash(v) {
    v = String(v);
    this._hash = v ? (v.charAt(0) === '#' ? v : '#' + v) : '';
  }
  get origin() {
    if (__moliDefaultPorts[this._protocol] !== undefined) {
      return this._protocol + '//' + this.host;
    }
    return 'null';
  }
  get href() {
    var out = this._protocol;
    if (this._hasAuthority) {
      out += '//';
      if (this.username) {
        out += this.username + (this.password ? ':' + this.password : '') + '@';
      }
      out += this.host;
    }
    out += this._pathname + this.search + this._hash;
    return out;
  }
  set href(v) {
    var u = new URL(v);
    this._protocol = u._protocol;
    this._hasAuthority = u._hasAuthority;
    this._authorityRaw = u._authorityRaw;
    this.username = u.username;
    this.password = u.password;
    this._hostname = u._hostname;
    this._port = u._port;
    this._pathname = u._pathname;
    this._hash = u._hash;
    this._searchRaw = u._searchRaw;
    this._searchDirty = false;
    var self = this;
    this.searchParams = u.searchParams;
    this.searchParams._onChange = function () { self._searchDirty = true; };
  }
  toString() { return this.href; }
  toJSON() { return this.href; }
}
globalThis.URL = URL;
globalThis.URLSearchParams = URLSearchParams;

// ---- DOMException / AbortController / AbortSignal（batch260） ----
class DOMException extends Error {
  constructor(message, name) {
    super(message === undefined ? '' : String(message));
    this.name = name === undefined ? 'Error' : String(name);
  }
}
globalThis.DOMException = DOMException;
function __moliAbortReason(reason) {
  return reason === undefined
    ? new DOMException('The operation was aborted', 'AbortError')
    : reason;
}
class AbortSignal {
  constructor() {
    this.aborted = false;
    this.reason = undefined;
    this.onabort = null;
    this._listeners = [];
  }
  _fire(reason) {
    if (this.aborted) return;
    this.aborted = true;
    this.reason = __moliAbortReason(reason);
    var ev = { type: 'abort', target: this };
    if (typeof this.onabort === 'function') {
      try { this.onabort(ev); } catch (e) {}
    }
    var ls = this._listeners.slice();
    this._listeners = [];
    for (var i = 0; i < ls.length; i++) {
      try { ls[i](ev); } catch (e) {}
    }
  }
  addEventListener(type, fn, options) {
    if (type !== 'abort' || typeof fn !== 'function') return;
    if (this.aborted) return;
    this._listeners.push(fn);
  }
  removeEventListener(type, fn) {
    if (type !== 'abort') return;
    this._listeners = this._listeners.filter(function (f) { return f !== fn; });
  }
  throwIfAborted() { if (this.aborted) throw this.reason; }
  static abort(reason) {
    var s = new AbortSignal();
    s._fire(reason);
    return s;
  }
  static timeout(ms) {
    var s = new AbortSignal();
    setTimeout(function () {
      s._fire(new DOMException('The operation timed out', 'TimeoutError'));
    }, Math.max(0, Number(ms) || 0));
    return s;
  }
  static any(signals) {
    var s = new AbortSignal();
    var list = Array.prototype.slice.call(signals || []);
    for (var i = 0; i < list.length; i++) {
      var sig = list[i];
      if (!sig) continue;
      if (sig.aborted) { s._fire(sig.reason); return s; }
      if (typeof sig.addEventListener === 'function') {
        (function (src) {
          src.addEventListener('abort', function () { s._fire(src.reason); });
        })(sig);
      }
    }
    return s;
  }
}
class AbortController {
  constructor() { this.signal = new AbortSignal(); }
  abort(reason) { this.signal._fire(reason); }
}
globalThis.AbortSignal = AbortSignal;
globalThis.AbortController = AbortController;

// ---- Blob / File / FormData（batch260） ----
function __moliPartBytes(part) {
  if (typeof part === 'string') return new TextEncoder().encode(part);
  if (part instanceof Blob) return part._bytes;
  if (part instanceof ArrayBuffer) return new Uint8Array(part);
  if (ArrayBuffer.isView(part)) {
    return new Uint8Array(part.buffer, part.byteOffset, part.byteLength);
  }
  return new TextEncoder().encode(String(part));
}
class Blob {
  constructor(parts, options) {
    options = options || {};
    this.type = options.type ? String(options.type).toLowerCase() : '';
    var chunks = [], total = 0;
    var list = parts === undefined || parts === null ? [] : parts;
    for (var i = 0; i < list.length; i++) {
      var b = __moliPartBytes(list[i]);
      chunks.push(b);
      total += b.length;
    }
    this._bytes = new Uint8Array(total);
    var off = 0;
    for (var j = 0; j < chunks.length; j++) {
      this._bytes.set(chunks[j], off);
      off += chunks[j].length;
    }
    this.size = total;
  }
  slice(start, end, contentType) {
    var len = this.size;
    var s = start === undefined ? 0 : Number(start);
    var e = end === undefined ? len : Number(end);
    if (s < 0) s = Math.max(len + s, 0); else s = Math.min(s, len);
    if (e < 0) e = Math.max(len + e, 0); else e = Math.min(e, len);
    var out = new Blob([], { type: contentType || '' });
    out._bytes = this._bytes.slice(s, Math.max(s, e));
    out.size = out._bytes.length;
    return out;
  }
  async text() { return new TextDecoder('utf-8').decode(this._bytes); }
  async arrayBuffer() { return this._bytes.slice().buffer; }
}
class File extends Blob {
  constructor(parts, name, options) {
    super(parts, options);
    this.name = String(name);
    this.lastModified = options && options.lastModified !== undefined
      ? Number(options.lastModified) : Date.now();
  }
}
globalThis.Blob = Blob;
globalThis.File = File;
class FormData {
  constructor() { this._pairs = []; }
  append(name, value, filename) {
    this._pairs.push([String(name), __moliFormValue(value, filename)]);
  }
  set(name, value, filename) {
    name = String(name);
    var done = false, next = [];
    for (var i = 0; i < this._pairs.length; i++) {
      if (this._pairs[i][0] === name) {
        if (!done) {
          next.push([name, __moliFormValue(value, filename)]);
          done = true;
        }
      } else next.push(this._pairs[i]);
    }
    if (!done) next.push([name, __moliFormValue(value, filename)]);
    this._pairs = next;
  }
  get(name) {
    name = String(name);
    for (var i = 0; i < this._pairs.length; i++) {
      if (this._pairs[i][0] === name) return this._pairs[i][1];
    }
    return null;
  }
  getAll(name) {
    name = String(name);
    return this._pairs.filter(function (p) { return p[0] === name; })
      .map(function (p) { return p[1]; });
  }
  has(name) { return this.get(name) !== null; }
  delete(name) {
    name = String(name);
    this._pairs = this._pairs.filter(function (p) { return p[0] !== name; });
  }
  entries() {
    return this._pairs.map(function (p) { return [p[0], p[1]]; })[Symbol.iterator]();
  }
  keys() { return this._pairs.map(function (p) { return p[0]; })[Symbol.iterator](); }
  values() { return this._pairs.map(function (p) { return p[1]; })[Symbol.iterator](); }
  forEach(cb, thisArg) {
    var self = this;
    this._pairs.forEach(function (p) { cb.call(thisArg, p[1], p[0], self); });
  }
  [Symbol.iterator]() { return this.entries(); }
}
function __moliFormValue(value, filename) {
  if (value instanceof Blob) {
    if (filename !== undefined && !(value instanceof File)) {
      var f = new File([value], String(filename), { type: value.type });
      return f;
    }
    if (filename !== undefined && value instanceof File) {
      return new File([value], String(filename),
        { type: value.type, lastModified: value.lastModified });
    }
    return value instanceof File ? value : new File([value], 'blob',
      { type: value.type });
  }
  return String(value);
}
function __moliMultipart(fd) {
  var boundary = '----MoliFormBoundary' +
    Math.random().toString(16).slice(2) + Date.now().toString(16);
  var enc = new TextEncoder();
  var chunks = [], total = 0;
  function push(b) { chunks.push(b); total += b.length; }
  function esc(s) { return String(s).replace(/"/g, '%22').replace(/[\r\n]/g, ''); }
  for (var i = 0; i < fd._pairs.length; i++) {
    var name = fd._pairs[i][0], value = fd._pairs[i][1];
    if (value instanceof Blob) {
      push(enc.encode('--' + boundary + '\r\n' +
        'Content-Disposition: form-data; name="' + esc(name) +
        '"; filename="' + esc(value.name || 'blob') + '"\r\n' +
        'Content-Type: ' + (value.type || 'application/octet-stream') +
        '\r\n\r\n'));
      push(value._bytes);
      push(enc.encode('\r\n'));
    } else {
      push(enc.encode('--' + boundary + '\r\n' +
        'Content-Disposition: form-data; name="' + esc(name) +
        '"\r\n\r\n' + value + '\r\n'));
    }
  }
  push(enc.encode('--' + boundary + '--\r\n'));
  var out = new Uint8Array(total), off = 0;
  for (var j = 0; j < chunks.length; j++) {
    out.set(chunks[j], off);
    off += chunks[j].length;
  }
  return { bytes: out, contentType: 'multipart/form-data; boundary=' + boundary };
}
globalThis.FormData = FormData;

// ---- fetch / Response / Request ----
class Response {
  constructor(body, init) {
    init = init || {};
    this.status = init.status !== undefined ? init.status : 200;
    this.statusText = init.statusText || '';
    this.ok = this.status >= 200 && this.status < 300;
    this.url = init.url || '';
    this.headers = new Headers(init.headers);
    this.redirected = !!init.redirected;
    this.bodyUsed = false;
    this._bodyBlob = body instanceof Blob ? body : null;
    this._body = body === undefined || body === null || body instanceof Blob
      ? '' : String(body);
    this._bytesB64 = init._bytesB64 || null;
  }
  async text() {
    this.bodyUsed = true;
    if (this._bodyBlob) return this._bodyBlob.text();
    if (this._bytesB64 && !this._body) {
      return new TextDecoder('utf-8').decode(__moliB64ToBytes(this._bytesB64));
    }
    return this._body;
  }
  async json() { return JSON.parse(await this.text()); }
  async arrayBuffer() {
    this.bodyUsed = true;
    if (this._bodyBlob) return this._bodyBlob.arrayBuffer();
    if (this._bytesB64) return __moliB64ToBytes(this._bytesB64).buffer;
    return new TextEncoder().encode(this._body).buffer;
  }
  async blob() {
    this.bodyUsed = true;
    if (this._bodyBlob) return this._bodyBlob;
    var type = this.headers.get('content-type') || '';
    return new Blob([await this.arrayBuffer()], { type: type });
  }
  clone() {
    var r = new Response(this._bodyBlob || this._body, {
      status: this.status, statusText: this.statusText, url: this.url,
      headers: this.headers, redirected: this.redirected
    });
    r._bytesB64 = this._bytesB64;
    return r;
  }
}
class Request {
  constructor(input, init) {
    init = init || {};
    if (typeof input === 'string' || input instanceof URL) {
      this.url = String(input);
      this.method = 'GET';
      this.headers = new Headers();
      this.body = null;
    } else if (input && typeof input === 'object') {
      this.url = String(input.url);
      this.method = input.method || 'GET';
      this.headers = new Headers(input.headers);
      this.body = input.body === undefined ? null : input.body;
    } else throw new TypeError('Request 第一个参数须为 URL 字符串');
    if (init.method) this.method = init.method;
    if (init.headers) {
      var ih = new Headers(init.headers), self = this;
      ih.forEach(function (v, k) { self.headers.set(k, v); });
    }
    if (init.body !== undefined) this.body = init.body;
    // 茉莉扩展选项（batch253）：redirect/cookies/timeout 随
    // Request 带到 fetch，init 优先于 Request 自带。
    this.redirect = init.redirect !== undefined ? init.redirect
      : (input && typeof input === 'object' ? input.redirect : undefined);
    this.cookies = init.cookies !== undefined ? init.cookies
      : (input && typeof input === 'object' ? input.cookies : undefined);
    this.timeout = init.timeout !== undefined ? init.timeout
      : (input && typeof input === 'object' ? input.timeout : undefined);
    this.signal = init.signal !== undefined ? init.signal
      : (input && typeof input === 'object' ? input.signal : undefined);
    this.method = String(this.method).toUpperCase();
  }
}
globalThis.Response = Response;
globalThis.Request = Request;
async function fetch(input, init) {
  if (__moliNoNetwork) throw new Error('导入校验阶段禁止网络请求');
  init = init || {};
  var url, method, headers, body;
  if (typeof input === 'string' || input instanceof URL) {
    url = String(input);
  } else if (input && typeof input === 'object' && input.url) {
    url = String(input.url);
    method = input.method;
    headers = input.headers;
    body = input.body;
  } else throw new TypeError('fetch 第一个参数须为 URL 字符串或 Request');
  method = String(init.method || method || 'GET').toUpperCase();
  var hdrs = new Headers(headers);
  if (init.headers) {
    var ih = new Headers(init.headers);
    ih.forEach(function (v, k) { hdrs.set(k, v); });
  }
  if (init.body !== undefined) body = init.body;
  var options = { headers: hdrs._toObject(), wantBytes: true };
  var timeout = init.timeout !== undefined ? init.timeout
    : (input && typeof input === 'object' ? input.timeout : undefined);
  if (timeout !== undefined) options.timeout = timeout;
  var redirect = init.redirect !== undefined ? init.redirect
    : (input && typeof input === 'object' ? input.redirect : undefined);
  if (redirect === 'manual') options.followRedirects = false;
  else if (redirect === 'error') options.redirectError = true;
  // cookies:false 本次不带 jar 也不收 Set-Cookie；
  // cookies:"a=b" 本次显式串按名优先（batch253）。
  var cookies = init.cookies !== undefined ? init.cookies
    : (input && typeof input === 'object' ? input.cookies : undefined);
  if (cookies !== undefined) options.cookies = cookies;
  if (body !== undefined && body !== null) {
    if (typeof body === 'string') options.body = body;
    else if (body instanceof URLSearchParams) {
      options.body = body.toString();
      if (!hdrs.has('content-type')) {
        options.headers['content-type'] =
          'application/x-www-form-urlencoded;charset=UTF-8';
      }
    } else if (body instanceof FormData) {
      var mp = __moliMultipart(body);
      options.bodyBase64 = __moliBytesToB64(mp.bytes);
      if (!hdrs.has('content-type')) {
        options.headers['content-type'] = mp.contentType;
      }
    } else if (body instanceof Blob) {
      options.bodyBase64 = __moliBytesToB64(body._bytes);
      if (body.type && !hdrs.has('content-type')) {
        options.headers['content-type'] = body.type;
      }
    } else if (body instanceof ArrayBuffer) {
      options.bodyBase64 = __moliBytesToB64(new Uint8Array(body));
    } else if (ArrayBuffer.isView(body)) {
      options.bodyBase64 = __moliBytesToB64(
        new Uint8Array(body.buffer, body.byteOffset, body.byteLength));
    } else {
      throw new TypeError(
        'fetch body 只支持 string / URLSearchParams / FormData / Blob / ArrayBuffer / TypedArray');
    }
  }
  var signal = init.signal !== undefined ? init.signal
    : (input && typeof input === 'object' ? input.signal : undefined);
  if (signal && signal.aborted) throw __moliAbortReason(signal.reason);
  var hostPromise = __moliHost('http',
    { method: method, url: url, options: options });
  var r;
  if (signal && typeof signal.addEventListener === 'function') {
    // 中止只让 JS 侧立即 reject，宿主请求可能已发出无法撤回。
    r = await Promise.race([
      hostPromise,
      new Promise(function (_, reject) {
        signal.addEventListener('abort', function () {
          reject(__moliAbortReason(signal.reason));
        });
      })
    ]);
  } else {
    r = await hostPromise;
  }
  if (options.redirectError && r.status >= 300 && r.status < 400) {
    throw new TypeError('fetch redirect=error 遇到重定向 HTTP ' + r.status);
  }
  return new Response(r.body, {
    status: r.status, statusText: r.statusText || '', url: r.url || url,
    headers: r.headers, redirected: !!r.redirected,
    _bytesB64: r.bodyBase64 || null
  });
}
globalThis.fetch = fetch;

// ---- localStorage（同步读写，变更异步持久化到扩展存储） ----
// 宿主在加载扩展脚本前用 __moliLocalStorageSeed 预载种子；变更按
// 操作增量（set/remove/clear）合并后异步落盘，未预载时也不会
// 覆盖其它键。
var __moliLSData = {}, __moliLSPending = null;
function __moliLSQueue(op) {
  if (!__moliLSPending) {
    __moliLSPending = { set: {}, remove: [], clear: false };
    Promise.resolve().then(function () {
      var p = __moliLSPending;
      __moliLSPending = null;
      if (p) {
        __moliHost('localStorage.sync', p).catch(function (e) {
          console.error('localStorage 持久化失败: ' + e.message);
        });
      }
    });
  }
  op(__moliLSPending);
}
function __moliLocalStorageSeed(data) {
  __moliLSData = {};
  if (data) for (var k in data) __moliLSData[k] = String(data[k]);
}
var localStorage = {
  getItem: function (k) {
    k = String(k);
    return Object.prototype.hasOwnProperty.call(__moliLSData, k)
      ? __moliLSData[k] : null;
  },
  setItem: function (k, v) {
    k = String(k); v = String(v);
    __moliLSData[k] = v;
    __moliLSQueue(function (p) {
      p.set[k] = v;
      p.remove = p.remove.filter(function (x) { return x !== k; });
    });
  },
  removeItem: function (k) {
    k = String(k);
    delete __moliLSData[k];
    __moliLSQueue(function (p) {
      delete p.set[k];
      if (p.remove.indexOf(k) < 0) p.remove.push(k);
    });
  },
  clear: function () {
    __moliLSData = {};
    __moliLSQueue(function (p) { p.clear = true; p.set = {}; p.remove = []; });
  },
  key: function (i) {
    var ks = Object.keys(__moliLSData);
    return i >= 0 && i < ks.length ? ks[i] : null;
  },
  get length() { return Object.keys(__moliLSData).length; }
};
globalThis.localStorage = localStorage;

// ---- crypto（getRandomValues / randomUUID / subtle.digest） ----
var crypto = {
  getRandomValues: function (arr) {
    if (!ArrayBuffer.isView(arr) || arr instanceof DataView) {
      throw new TypeError('getRandomValues 需要整数 TypedArray');
    }
    if (arr.byteLength > 65536) {
      throw new Error('getRandomValues 单次最多 65536 字节');
    }
    var bytes = __moliB64ToBytes(
      __hostSync('crypto.randomBytes', String(arr.byteLength)));
    new Uint8Array(arr.buffer, arr.byteOffset, arr.byteLength).set(bytes);
    return arr;
  },
  randomUUID: function () {
    var b = new Uint8Array(16);
    crypto.getRandomValues(b);
    b[6] = (b[6] & 0x0f) | 0x40;
    b[8] = (b[8] & 0x3f) | 0x80;
    var h = '';
    for (var i = 0; i < 16; i++) {
      h += ('0' + b[i].toString(16)).slice(-2);
      if (i === 3 || i === 5 || i === 7 || i === 9) h += '-';
    }
    return h;
  },
  subtle: {
    digest: function (algo, data) {
      var name = String(
        typeof algo === 'string' ? algo : (algo && algo.name) || ''
      ).toUpperCase();
      var bytes;
      if (typeof data === 'string') bytes = new TextEncoder().encode(data);
      else if (data instanceof ArrayBuffer) bytes = new Uint8Array(data);
      else if (ArrayBuffer.isView(data)) {
        bytes = new Uint8Array(data.buffer, data.byteOffset, data.byteLength);
      } else {
        return Promise.reject(
          new TypeError('crypto.subtle.digest 需要 BufferSource'));
      }
      try {
        var b64 = __hostSync('crypto.digest', JSON.stringify({
          algo: name, dataBase64: __moliBytesToB64(bytes)
        }));
        return Promise.resolve(__moliB64ToBytes(b64).buffer);
      } catch (e) { return Promise.reject(e); }
    }
  }
};
globalThis.crypto = crypto;

// 与宿主默认 UA 保持一致（extension_runtime.dart defaultUserAgent）。
var navigator = {
  userAgent: 'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 ' +
    '(KHTML, like Gecko) Chrome/126.0 Mobile Safari/537.36',
  language: 'zh-CN',
  languages: ['zh-CN', 'zh'],
  platform: 'Android',
  onLine: true
};
globalThis.navigator = navigator;

// ---- moli.* 专有层（旧 API 保留兼容） ----
var moli = {
  archive: {
    unzipText: function (base64Data) {
      return __moliHost('archive.unzipText', { data: String(base64Data) });
    }
  },
  http: {
    get: function (url, options) {
      if (__moliNoNetwork) throw new Error('导入校验阶段禁止网络请求');
      return __moliHost('http', { method: 'GET', url: url, options: options || {} }).then(__moliWrapRes);
    },
    post: function (url, options) {
      if (__moliNoNetwork) throw new Error('导入校验阶段禁止网络请求');
      return __moliHost('http', { method: 'POST', url: url, options: options || {} }).then(__moliWrapRes);
    },
    setCookie: function (url, cookie) { return __moliHost('http.setCookie', { url: url, cookie: cookie }); },
    getCookie: function (url) { return __moliHost('http.getCookie', { url: url }); }
  },
  storage: {
    get: function (key, def) { return __moliHost('storage.get', { key: key, 'default': def === undefined ? null : def }); },
    set: function (key, value) { return __moliHost('storage.set', { key: key, value: value }); },
    remove: function (key) { return __moliHost('storage.remove', { key: key }); }
  },
  cache: {
    get: async function (key) {
      var v = await moli.storage.get('__cache:' + key, null);
      if (!v || (v.exp && v.exp < Date.now())) return null;
      return v.value;
    },
    set: function (key, value, ttlSeconds) {
      return moli.storage.set('__cache:' + key,
        { value: value, exp: ttlSeconds ? Date.now() + ttlSeconds * 1000 : 0 });
    }
  },
  ui: {
    toast: function (message) { return __moliHost('ui.toast', { message: String(message) }); },
    confirm: function (o) { return __moliHost('ui.confirm', o || {}); },
    prompt: function (o) { return __moliHost('ui.prompt', o || {}); },
    select: function (o) { return __moliHost('ui.select', o || {}); },
    // 用内置浏览器打开网页（用户后台/注册/发布页等）：
    // openUrl(url, {cookies?}) 或 openUrl({url, cookies?})；
    // 未给 cookies 时软件自动带本扩展在该站点的 Cookie。
    openUrl: function (url, options) {
      var o = (url && typeof url === 'object') ? url : (options || {});
      return __moliHost('ui.openUrl', {
        url: String((url && typeof url === 'object') ? (url.url || '') : url),
        cookies: o.cookies || o.cookie || ''
      });
    },
    // 点击复制（QQ 群号/口令等）：copyText("1097919737") 写系统剪贴板。
    copyText: function (text) { return __moliHost('ui.copyText', { text: String(text == null ? '' : text) }); },
    addButton: function (b) { __moliButtons.push(b); return Promise.resolve(true); }
  },
  crypto: {
    md5: function (s) { return __hostSync('crypto.md5', String(s)); },
    sha1: function (s) { return __hostSync('crypto.sha1', String(s)); },
    sha256: function (s) { return __hostSync('crypto.sha256', String(s)); },
    hmacMd5: function (key, message) {
      return __moliHost('crypto.hmacMd5', { key: String(key), message: String(message) });
    },
    hmacSha1: function (key, message) {
      return __moliHost('crypto.hmacSha1', { key: String(key), message: String(message) });
    },
    hmacSha256: function (key, message) {
      return __moliHost('crypto.hmacSha256', { key: String(key), message: String(message) });
    },
    aesEncrypt: function (o) { return __moliHost('crypto.aesEncrypt', o || {}); },
    aesDecrypt: function (o) { return __moliHost('crypto.aesDecrypt', o || {}); },
    desEncrypt: function (o) { return __moliHost('crypto.desEncrypt', o || {}); },
    desDecrypt: function (o) { return __moliHost('crypto.desDecrypt', o || {}); },
    base64Encode: function (s) { return __hostSync('crypto.base64Encode', String(s)); },
    base64Decode: function (s) { return __hostSync('crypto.base64Decode', String(s)); },
    hexEncode: function (s) { return __hostSync('crypto.hexEncode', String(s)); },
    hexDecode: function (s) { return __hostSync('crypto.hexDecode', String(s)); }
  },
  // 一次性 WebSocket（batch301）：连接后依次发 messages 文本帧，
  // 收集回帧直到文本帧含 stopIncludes、服务端关闭或超时。
  // await moli.wsRequest({url, headers, messages, stopIncludes, timeoutMs})
  // -> {frames: [{type:"text",data} | {type:"binary",dataBase64}]}
  wsRequest: function (o) {
    if (__moliNoNetwork) throw new Error('导入校验阶段禁止网络请求');
    return __moliHost('ws.request', o || {});
  },
  // 清本扩展某本书的软件缓存（切音色/换源后清旧音频地址，
  // 进度保留）：await moli.clearCache(bookId 或 itemId)
  clearCache: function (bookId) {
    return __moliHost('cache.clearBook', { bookId: bookId == null ? '' : String(bookId) });
  },
  event: {
    on: function (name, handler) {
      (__moliHandlers[name] = __moliHandlers[name] || []).push(handler);
    },
    off: function (name, handler) {
      var hs = __moliHandlers[name] || [];
      __moliHandlers[name] = hs.filter(function (h) { return h !== handler; });
    },
    emit: function (name, payload) { return __moliDispatch(name, payload || {}); }
  },
  log: function () {
    __hostSync('log', Array.prototype.map.call(arguments, __moliFmt).join(' '));
  },
  env: { platform: 'android', appVersion: '' }
};
''';
