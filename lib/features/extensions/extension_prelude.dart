/// 扩展运行时 prelude：在扩展脚本之前注入 QuickJS 作用域。
///
/// 两层 API：
/// 1. 通用 Web 习惯层（fetch / Headers / URL / URLSearchParams /
///    localStorage / console / TextEncoder / TextDecoder / atob /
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

// ---- TextEncoder / TextDecoder（utf-8） ----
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
    label = String(label || 'utf-8').toLowerCase();
    if (['utf-8', 'utf8', 'unicode-1-1-utf-8', 'unicode11utf8',
         'unicode20utf8', 'x-unicode20utf8'].indexOf(label) < 0) {
      throw new RangeError('TextDecoder 只支持 utf-8，不支持 ' + label);
    }
    this.encoding = 'utf-8';
    this.fatal = !!(options && options.fatal);
    this.ignoreBOM = !!(options && options.ignoreBOM);
  }
  decode(input) {
    if (input === undefined) return '';
    var bytes;
    if (input instanceof ArrayBuffer) bytes = new Uint8Array(input);
    else if (ArrayBuffer.isView(input)) bytes = new Uint8Array(input.buffer, input.byteOffset, input.byteLength);
    else throw new TypeError('TextDecoder.decode 需要 ArrayBuffer/TypedArray');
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
    this._body = body === undefined || body === null ? '' : String(body);
    this._bytesB64 = init._bytesB64 || null;
  }
  async text() { this.bodyUsed = true; return this._body; }
  async json() { return JSON.parse(await this.text()); }
  async arrayBuffer() {
    this.bodyUsed = true;
    if (this._bytesB64) return __moliB64ToBytes(this._bytesB64).buffer;
    return new TextEncoder().encode(this._body).buffer;
  }
  clone() {
    var r = new Response(this._body, {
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
  if (init.timeout !== undefined) options.timeout = init.timeout;
  if (init.charset !== undefined) options.charset = init.charset;
  if (init.redirect === 'manual') options.followRedirects = false;
  else if (init.redirect === 'error') options.redirectError = true;
  if (body !== undefined && body !== null) {
    if (typeof body === 'string') options.body = body;
    else if (body instanceof URLSearchParams) {
      options.body = body.toString();
      if (!hdrs.has('content-type')) {
        options.headers['content-type'] =
          'application/x-www-form-urlencoded;charset=UTF-8';
      }
    } else if (body instanceof ArrayBuffer) {
      options.bodyBase64 = __moliBytesToB64(new Uint8Array(body));
    } else if (ArrayBuffer.isView(body)) {
      options.bodyBase64 = __moliBytesToB64(
        new Uint8Array(body.buffer, body.byteOffset, body.byteLength));
    } else {
      throw new TypeError(
        'fetch body 只支持 string / URLSearchParams / ArrayBuffer / TypedArray');
    }
  }
  var r = await __moliHost('http', { method: method, url: url, options: options });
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
  env: { platform: 'android', appVersion: '', extensionVersion: '' }
};
''';
