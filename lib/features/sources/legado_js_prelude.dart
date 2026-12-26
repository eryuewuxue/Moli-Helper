/// Legado JS compatibility prelude evaluated inside QuickJS before a
/// source's jsLib. Kept as a raw string: avoid editing unless you also
/// update the Java shim tests (test/legado_js_test.dart).
const String legadoJsPrelude = r'''

// Moli Legado JS compatibility prelude (QuickJS).
// Provides the Rhino/Java bits that typical Legado jsLib snippets rely on:
// JavaImporter/with(), java.lang.String/StringBuilder/Integer, BigInteger,
// MessageDigest (MD5), Base64, RSA public-key decryption, ByteArrayOutputStream,
// java.getString / java.log / java.refreshExplore and source.getVariable.
// No strict mode: jsLib uses with(javaImport).

function __moliB64Decode(s) {
  s = String(s).replace(/-/g, '+').replace(/_/g, '/').replace(/[^A-Za-z0-9+/=]/g, '');
  var chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
  var out = [];
  var buf = 0, bits = 0;
  for (var i = 0; i < s.length; i++) {
    var c = s.charAt(i);
    if (c === '=') break;
    var v = chars.indexOf(c);
    if (v < 0) continue;
    buf = (buf << 6) | v;
    bits += 6;
    if (bits >= 8) {
      bits -= 8;
      out.push((buf >> bits) & 255);
      buf = buf & ((1 << bits) - 1);
    }
  }
  return out;
}

var __moliB64Chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
function __moliB64Encode(bytes) {
  var s = '';
  for (var i = 0; i < bytes.length; i += 3) {
    var b0 = bytes[i] & 255;
    var b1 = i + 1 < bytes.length ? bytes[i + 1] & 255 : 0;
    var b2 = i + 2 < bytes.length ? bytes[i + 2] & 255 : 0;
    s += __moliB64Chars.charAt(b0 >> 2);
    s += __moliB64Chars.charAt(((b0 & 3) << 4) | (b1 >> 4));
    s += i + 1 < bytes.length ? __moliB64Chars.charAt(((b1 & 15) << 2) | (b2 >> 6)) : '=';
    s += i + 2 < bytes.length ? __moliB64Chars.charAt(b2 & 63) : '=';
  }
  return s;
}

function __moliUtf8Encode(str) {
  str = String(str);
  var out = [];
  for (var i = 0; i < str.length; i++) {
    var c = str.charCodeAt(i);
    if (c < 0x80) out.push(c);
    else if (c < 0x800) out.push(0xC0 | (c >> 6), 0x80 | (c & 63));
    else if (c >= 0xD800 && c <= 0xDBFF && i + 1 < str.length) {
      var c2 = str.charCodeAt(i + 1);
      if (c2 >= 0xDC00 && c2 <= 0xDFFF) {
        var cp = 0x10000 + ((c - 0xD800) << 10) + (c2 - 0xDC00);
        i++;
        out.push(0xF0 | (cp >> 18), 0x80 | ((cp >> 12) & 63), 0x80 | ((cp >> 6) & 63), 0x80 | (cp & 63));
      } else out.push(0xEF, 0xBF, 0xBD);
    } else out.push(0xE0 | (c >> 12), 0x80 | ((c >> 6) & 63), 0x80 | (c & 63));
  }
  return out;
}

function __moliUtf8Decode(bytes) {
  var out = '';
  var i = 0, n = bytes.length;
  while (i < n) {
    var c = bytes[i++] & 255;
    if (c < 128) out += String.fromCharCode(c);
    else if (c >= 0xC0 && c < 0xE0 && i < n) {
      out += String.fromCharCode(((c & 31) << 6) | (bytes[i++] & 63));
    } else if (c >= 0xE0 && c < 0xF0 && i + 1 < n) {
      var c1 = bytes[i++] & 63, c2 = bytes[i++] & 63;
      out += String.fromCharCode(((c & 15) << 12) | (c1 << 6) | c2);
    } else if (c >= 0xF0 && i + 2 < n) {
      var b1 = bytes[i++] & 63, b2 = bytes[i++] & 63, b3 = bytes[i++] & 63;
      var cp = (((c & 7) << 18) | (b1 << 12) | (b2 << 6) | b3) - 0x10000;
      out += String.fromCharCode(0xD800 + (cp >> 10), 0xDC00 + (cp & 1023));
    } else out += String.fromCharCode(0xFFFD);
  }
  return out;
}

function __moliDecodeBytes(bytes, enc) {
  enc = String(enc || 'UTF-8').toUpperCase();
  if (enc.indexOf('8859') >= 0 || enc === 'LATIN1' || enc === 'ASCII') {
    var s = '';
    for (var i = 0; i < bytes.length; i++) s += String.fromCharCode(bytes[i] & 255);
    return s;
  }
  return __moliUtf8Decode(bytes);
}

// --- Java-ish String: new java.lang.String(bytes, enc) returns a boxed String.
function __moliJString(v, enc) {
  if (v instanceof Array) return new String(__moliDecodeBytes(v, enc));
  return new String(v === undefined || v === null ? '' : String(v));
}
if (typeof String.prototype.getBytes !== 'function') {
  String.prototype.getBytes = function (enc) {
    enc = String(enc || 'UTF-8').toUpperCase();
    var s = this.valueOf();
    if (enc.indexOf('8859') >= 0 || enc === 'LATIN1' || enc === 'ASCII') {
      var out = [];
      for (var i = 0; i < s.length; i++) out.push(s.charCodeAt(i) & 255);
      return out;
    }
    return __moliUtf8Encode(s);
  };
}

function __moliStringBuilder(init) { this._s = init === undefined || init === null ? '' : String(init); }
__moliStringBuilder.prototype.append = function (v) { this._s += String(v); return this; };
__moliStringBuilder.prototype.reverse = function () {
  var a = this._s.split('');
  this._s = a.reverse().join('');
  return this;
};
__moliStringBuilder.prototype.toString = function () { return new __moliJavaString(this._s); };
__moliStringBuilder.prototype.valueOf = function () { return this._s; };
__moliStringBuilder.prototype.length = function () { return this._s.length; };

// Java String values returned by StringBuilder#toString / Integer.toHexString
// are occasionally used with Java-style methods such as .length(). Plain JS
// strings cannot carry a length() method without breaking `.length` accesses,
// so those Java-originating values are wrapped (valueOf/toJSON keep them
// string-compatible everywhere else).
function __moliJavaString(v) {
  this._v = v instanceof __moliJavaString ? v._v : String(v);
}
__moliJavaString.prototype.toString = function () { return this._v; };
__moliJavaString.prototype.valueOf = function () { return this._v; };
__moliJavaString.prototype.toJSON = function () { return this._v; };
__moliJavaString.prototype.length = function () { return this._v.length; };
__moliJavaString.prototype.charAt = function (i) { return this._v.charAt(i); };
__moliJavaString.prototype.substring = function (a, b) {
  return new __moliJavaString(b === undefined ? this._v.substring(a) : this._v.substring(a, b));
};
__moliJavaString.prototype.indexOf = function (x, from) {
  return this._v.indexOf(String(x), from === undefined ? 0 : from);
};
__moliJavaString.prototype.trim = function () { return new __moliJavaString(this._v.trim()); };
__moliJavaString.prototype.equals = function (o) { return this._v === String(o); };

var __moliInteger = {
  toHexString: function (n) { return new __moliJavaString((Number(n) >>> 0).toString(16)); },
  parseInt: function (s, radix) { return parseInt(s, radix || 10); },
  MAX_VALUE: 2147483647,
  MIN_VALUE: -2147483648,
  valueOf: function (n) { return Number(n); }
};

// The bundled QuickJS is compiled without native BigInt, so this is a small
// decimal-string implementation covering what Legado jsLib code uses:
// add/subtract/multiply/pow/divide/mod/compareTo/toString/intValue.
function __moliBigStrip(s) {
  s = String(s).replace(/^\+/, '').trim();
  if (s === '' || s === '-') return '0';
  var neg = s.charAt(0) === '-';
  if (neg) s = s.substring(1);
  s = s.replace(/^0+/, '');
  if (s === '') return '0';
  return neg ? '-' + s : s;
}
function __moliBigAbs(s) { return s.charAt(0) === '-' ? s.substring(1) : s; }
function __moliBigCompareAbs(a, b) {
  if (a.length !== b.length) return a.length < b.length ? -1 : 1;
  return a < b ? -1 : (a > b ? 1 : 0);
}
function __moliBigAddAbs(a, b) {
  var r = [], carry = 0, i = a.length - 1, j = b.length - 1;
  while (i >= 0 || j >= 0 || carry) {
    var s = carry + (i >= 0 ? +a.charAt(i) : 0) + (j >= 0 ? +b.charAt(j) : 0);
    r.push(s % 10); carry = ~~(s / 10); i--; j--;
  }
  return r.reverse().join('') || '0';
}
// Requires a >= b (both non-negative decimal strings).
function __moliBigSubAbs(a, b) {
  var r = [], borrow = 0, i = a.length - 1, j = b.length - 1;
  while (i >= 0) {
    var s = +a.charAt(i) - (j >= 0 ? +b.charAt(j) : 0) - borrow;
    if (s < 0) { s += 10; borrow = 1; } else borrow = 0;
    r.push(s); i--; j--;
  }
  var out = r.reverse().join('').replace(/^0+/, '');
  return out === '' ? '0' : out;
}
function __moliBigMulAbs(a, b) {
  if (a === '0' || b === '0') return '0';
  var r = [], i, j;
  for (i = 0; i < a.length + b.length; i++) r.push(0);
  for (i = a.length - 1; i >= 0; i--) {
    for (j = b.length - 1; j >= 0; j--) {
      var t = r[i + j + 1] + (+a.charAt(i)) * (+b.charAt(j));
      r[i + j + 1] = t % 10;
      r[i + j] += ~~(t / 10);
    }
  }
  for (i = r.length - 1; i > 0; i--) { r[i - 1] += ~~(r[i] / 10); r[i] %= 10; }
  var out = r.join('').replace(/^0+/, '');
  return out === '' ? '0' : out;
}
function __moliBigDivModAbs(a, b) {
  if (b === '0') throw new Error('BigInteger division by zero');
  var q = '', r = '0';
  for (var i = 0; i < a.length; i++) {
    r = r === '0' ? a.charAt(i) : r + a.charAt(i);
    r = r.replace(/^0+/, '') || '0';
    var d = 0;
    while (__moliBigCompareAbs(r, b) >= 0) { r = __moliBigSubAbs(r, b); d++; }
    q += d;
  }
  q = q.replace(/^0+/, '') || '0';
  return [q, r];
}

function __moliBigInteger(v) {
  if (v instanceof __moliBigInteger) this._v = v._v;
  else this._v = __moliBigStrip(v);
}
__moliBigInteger.ZERO = new __moliBigInteger(0);
__moliBigInteger.ONE = new __moliBigInteger(1);
__moliBigInteger.valueOf = function (v) { return new __moliBigInteger(v); };
function __moliBigVal(x) { return x instanceof __moliBigInteger ? x._v : __moliBigStrip(x); }
__moliBigInteger.prototype.add = function (o) {
  var a = this._v, b = __moliBigVal(o), an = a.charAt(0) === '-', bn = b.charAt(0) === '-';
  a = __moliBigAbs(a); b = __moliBigAbs(b);
  var res;
  if (an === bn) res = __moliBigAddAbs(a, b);
  else if (__moliBigCompareAbs(a, b) >= 0) res = __moliBigSubAbs(a, b);
  else res = __moliBigSubAbs(b, a);
  if (an && res !== '0') return new __moliBigInteger('-' + res);
  return new __moliBigInteger(res);
};
__moliBigInteger.prototype.subtract = function (o) {
  var b = __moliBigVal(o);
  if (b.charAt(0) === '-') b = b.substring(1); else if (b !== '0') b = '-' + b;
  return this.add(new __moliBigInteger(b));
};
__moliBigInteger.prototype.multiply = function (o) {
  var a = this._v, b = __moliBigVal(o), neg = (a.charAt(0) === '-') !== (b.charAt(0) === '-');
  var res = __moliBigMulAbs(__moliBigAbs(a), __moliBigAbs(b));
  return new __moliBigInteger(neg && res !== '0' ? '-' + res : res);
};
__moliBigInteger.prototype.divide = function (o) {
  var a = this._v, b = __moliBigVal(o), neg = (a.charAt(0) === '-') !== (b.charAt(0) === '-');
  var q = __moliBigDivModAbs(__moliBigAbs(a), __moliBigAbs(b))[0];
  return new __moliBigInteger(neg && q !== '0' ? '-' + q : q);
};
__moliBigInteger.prototype.mod = function (o) {
  var r = __moliBigDivModAbs(__moliBigAbs(this._v), __moliBigAbs(__moliBigVal(o)))[1];
  return new __moliBigInteger(this._v.charAt(0) === '-' && r !== '0' ? '-' + r : r);
};
__moliBigInteger.prototype.pow = function (e) {
  var n = Number(e), result = new __moliBigInteger(1), base = new __moliBigInteger(this._v);
  while (n > 0) {
    if (n % 2 === 1) result = result.multiply(base);
    n = ~~(n / 2);
    if (n > 0) base = base.multiply(base);
  }
  return result;
};
__moliBigInteger.prototype.toString = function () { return this._v; };
__moliBigInteger.prototype.valueOf = function () { return this._v; };
__moliBigInteger.prototype.toJSON = function () { return this._v; };
__moliBigInteger.prototype.intValue = function () { return Number(this._v); };
__moliBigInteger.prototype.compareTo = function (o) {
  var a = this._v, b = __moliBigVal(o);
  if (a === b) return 0;
  var an = a.charAt(0) === '-', bn = b.charAt(0) === '-';
  if (an !== bn) return an ? -1 : 1;
  var c = __moliBigCompareAbs(__moliBigAbs(a), __moliBigAbs(b));
  return an ? -c : c;
};

function __moliBytesToHex(b) {
  var s = '';
  for (var i = 0; i < b.length; i++) {
    var h = (b[i] & 255).toString(16);
    s += h.length < 2 ? '0' + h : h;
  }
  return s;
}

var __moliMessageDigest = {
  getInstance: function (alg) {
    var buf = [];
    return {
      update: function (b) { for (var i = 0; i < b.length; i++) buf.push(b[i] & 255); },
      digest: function () {
        // Host values round-trip via strings: QuickJS list returns from Dart
        // are not JS arrays in this binding, so return hex and rebuild here.
        var name = String(alg || 'MD5').replace(/-/g, '');
        var hex = name.toUpperCase() === 'MD5'
          ? __hostMd5Hex(__moliBytesToHex(buf))
          : __moliDigestCall('hex', name, buf);
        var out = [];
        for (var i = 0; i < hex.length; i += 2) out.push(parseInt(hex.substr(i, 2), 16));
        return out;
      },
      reset: function () { buf = []; }
    };
  }
};

// Rhino lets Java constructors be called without `new`; Legado jsLib relies on it.
function __moliX509EncodedKeySpec(bytes) {
  if (!(this instanceof __moliX509EncodedKeySpec)) return new __moliX509EncodedKeySpec(bytes);
  this.bytes = bytes;
}
function __moliPkcs8EncodedKeySpec(bytes) {
  if (!(this instanceof __moliPkcs8EncodedKeySpec)) return new __moliPkcs8EncodedKeySpec(bytes);
  this.bytes = bytes;
}
var __moliKeyFactory = {
  getInstance: function (alg) {
    return {
      generatePublic: function (ks) { return { __spki: ks.bytes }; },
      generatePrivate: function (ks) { return { __pkcs8: ks.bytes }; }
    };
  }
};
// JCA Signature facade for Legado jsLib RSA signing (SHA1WithRSA etc.).
// sign() returns Java-style byte[]; callers usually feed it to Base64.
function __moliSignature(alg) {
  this._alg = String(alg || 'SHA1WithRSA');
  this._buf = [];
  this._key = null;
}
__moliSignature.prototype.initSign = function (key) { this._key = key; };
__moliSignature.prototype.update = function (bytes) {
  if (typeof bytes === 'string') bytes = __moliUtf8Encode(bytes);
  if (!bytes) return;
  for (var i = 0; i < bytes.length; i++) this._buf.push(bytes[i] & 255);
};
__moliSignature.prototype.sign = function () {
  var b64 = String(__hostRsaSign(
    __moliB64Encode(this._key && this._key.__pkcs8 ? this._key.__pkcs8 : []),
    __moliDecodeBytes(this._buf, 'UTF-8'),
    this._alg
  ));
  return __moliB64Decode(b64);
};
var __moliSignatureFactory = {
  getInstance: function (alg) { return new __moliSignature(alg); }
};
var __moliBase64 = {
  getEncoder: function () {
    return { encodeToString: function (bytes) { return __moliB64Encode(bytes || []); } };
  },
  getDecoder: function () {
    return { decode: function (s) { return __moliB64Decode(String(s === undefined || s === null ? '' : s)); } };
  },
  getUrlEncoder: function () {
    return {
      withoutPadding: function () {
        return { encodeToString: function (bytes) { return __moliB64Encode(bytes || []).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, ''); } };
      },
      encodeToString: function (bytes) { return __moliB64Encode(bytes || []).replace(/\+/g, '-').replace(/\//g, '_'); }
    };
  },
  getUrlDecoder: function () {
    return { decode: function (s) { return __moliB64Decode(String(s === undefined || s === null ? '' : s)); } };
  }
};
var __moliCipher = {
  DECRYPT_MODE: 2,
  ENCRYPT_MODE: 1,
  getInstance: function (trans) {
    var key = null;
    return {
      init: function (mode, k) { key = k; },
      doFinal: function (bytes) {
        // Like Java Cipher.doFinal, return raw bytes. The host sends the
        // decrypted bytes as hex, so a UTF-8 character split across chunks
        // is joined by ByteArrayOutputStream before the final decode.
        var hex = String(__hostRsaDecrypt(__moliB64Encode(key.__spki), __moliB64Encode(bytes)));
        var plain = [];
        for (var i = 0; i + 1 < hex.length; i += 2) {
          plain.push(parseInt(hex.substr(i, 2), 16));
        }
        return plain;
      }
    };
  }
};

function __moliByteArrayOutputStream() { this._buf = []; }
__moliByteArrayOutputStream.prototype.write = function (arr) {
  for (var i = 0; i < arr.length; i++) this._buf.push(arr[i] & 255);
};
__moliByteArrayOutputStream.prototype.toByteArray = function () { return this._buf.slice(); };
__moliByteArrayOutputStream.prototype.size = function () { return this._buf.length; };

var __moliArrays = {
  copyOfRange: function (arr, from, to) { return arr.slice(from, to); },
  copyOf: function (arr, len) { var r = arr.slice(0, len); while (r.length < len) r.push(0); return r; }
};

// --- JSONPath (subset) used by java.getString('$.a.b')
function __moliJsonPath(data, path) {
  var p = String(path || '').trim();
  if (p.indexOf('@') === 0) p = '$' + p.substring(1);
  if (p === '' || p === '$') return data;
  if (p.indexOf('$.') !== 0 && p.indexOf('$[') !== 0 && p.indexOf('$..') !== 0) p = '$.' + p;
  var cur = [data];
  var i = 1;
  while (i < p.length) {
    if (p.substr(i, 2) === '..') {
      var j = i + 2;
      while (j < p.length && p.charAt(j) !== '.' && p.charAt(j) !== '[') j++;
      var key2 = p.substring(i + 2, j);
      i = j;
      var found = [];
      (function walk(node) {
        if (node === null || node === undefined) return;
        if (typeof node === 'object') {
          if (!Array.isArray(node) && Object.prototype.hasOwnProperty.call(node, key2)) found.push(node[key2]);
          if (Array.isArray(node)) { for (var z = 0; z < node.length; z++) walk(node[z]); }
          else { for (var kk in node) walk(node[kk]); }
        }
      })(cur.length === 1 ? cur[0] : cur);
      cur = found;
      continue;
    }
    if (p.charAt(i) === '.') {
      i++;
      var j2 = i;
      while (j2 < p.length && p.charAt(j2) !== '.' && p.charAt(j2) !== '[') j2++;
      var key = p.substring(i, j2);
      i = j2;
      if (key === '') continue;
      var next = [];
      for (var a = 0; a < cur.length; a++) {
        var v = cur[a];
        if (v !== null && v !== undefined && typeof v === 'object' && !Array.isArray(v) && Object.prototype.hasOwnProperty.call(v, key)) next.push(v[key]);
      }
      cur = next;
    } else if (p.charAt(i) === '[') {
      var e = p.indexOf(']', i);
      if (e < 0) break;
      var sel = p.substring(i + 1, e).trim();
      i = e + 1;
      var next2 = [];
      if (sel === '*') {
        for (var b = 0; b < cur.length; b++) {
          var vv = cur[b];
          if (Array.isArray(vv)) { for (var t = 0; t < vv.length; t++) next2.push(vv[t]); }
          else if (vv !== null && vv !== undefined) next2.push(vv);
        }
      } else if (sel.charAt(0) === "'" || sel.charAt(0) === '"') {
        var q = sel.substring(1, sel.length - 1);
        for (var c = 0; c < cur.length; c++) {
          var v3 = cur[c];
          if (v3 !== null && typeof v3 === 'object' && Object.prototype.hasOwnProperty.call(v3, q)) next2.push(v3[q]);
        }
      } else {
        var idx = parseInt(sel, 10);
        for (var d = 0; d < cur.length; d++) {
          var v4 = cur[d];
          if (Array.isArray(v4) && idx >= 0 && idx < v4.length) next2.push(v4[idx]);
        }
      }
      cur = next2;
    } else i++;
  }
  if (cur.length === 0) return null;
  return cur[0];
}

// --- Namespace objects mirroring the Java packages.
var Packages = { java: {}, javax: {}, android: { util: {} } };
Packages.java.lang = { String: __moliJString, StringBuilder: __moliStringBuilder, Integer: __moliInteger };
Packages.java.lang.__classes = { String: __moliJString, StringBuilder: __moliStringBuilder, Integer: __moliInteger };
Packages.java.security = {
  MessageDigest: __moliMessageDigest,
  KeyFactory: __moliKeyFactory,
  Signature: __moliSignatureFactory
};
Packages.java.security.__classes = {
  MessageDigest: __moliMessageDigest,
  KeyFactory: __moliKeyFactory,
  Signature: __moliSignatureFactory
};
Packages.java.math = { BigInteger: __moliBigInteger };
Packages.java.math.__classes = { BigInteger: __moliBigInteger };
Packages.java.security.spec = {
  X509EncodedKeySpec: __moliX509EncodedKeySpec,
  PKCS8EncodedKeySpec: __moliPkcs8EncodedKeySpec
};
Packages.java.security.spec.__classes = {
  X509EncodedKeySpec: __moliX509EncodedKeySpec,
  PKCS8EncodedKeySpec: __moliPkcs8EncodedKeySpec
};
Packages.javax.crypto = { Cipher: __moliCipher };
Packages.javax.crypto.__classes = { Cipher: __moliCipher };
Packages.java.io = { ByteArrayOutputStream: __moliByteArrayOutputStream };
Packages.java.io.__classes = { ByteArrayOutputStream: __moliByteArrayOutputStream };
function __moliHashMap(init) { return __moliMap(init); }
Packages.java.util = { Arrays: __moliArrays, HashMap: __moliHashMap, Base64: __moliBase64 };
Packages.java.util.__classes = {
  Arrays: __moliArrays,
  HashMap: __moliHashMap,
  Base64: __moliBase64
};
Packages.android.util = Packages.android.util;
Packages.android.util.Base64 = {
  decode: function (s) { return __moliB64Decode(s); },
  encodeToString: function (bytes, flags) { return __moliB64Encode(bytes); },
  NO_WRAP: 2, DEFAULT: 0
};

function JavaImporter() {
  this._imported = [];
  // Rhino form: new JavaImporter(Packages.java.util, ...) imports the
  // given packages immediately, so with(importer) sees their classes.
  if (arguments.length) this.importPackage.apply(this, arguments);
}
JavaImporter.prototype.importPackage = function () {
  for (var i = 0; i < arguments.length; i++) {
    var pkg = arguments[i];
    if (!pkg || !pkg.__classes) continue;
    for (var k in pkg.__classes) {
      if (Object.prototype.hasOwnProperty.call(pkg.__classes, k)) this[k] = pkg.__classes[k];
    }
  }
  return this;
};

var java = Packages.java;
var android = Packages.android;
java.lang.String = __moliJString;
java.lang.StringBuilder = __moliStringBuilder;
java.lang.Integer = __moliInteger;
java.security.MessageDigest = __moliMessageDigest;
java.security.KeyFactory = __moliKeyFactory;
java.security.Signature = __moliSignatureFactory;
java.math.BigInteger = __moliBigInteger;
java.security.spec.X509EncodedKeySpec = __moliX509EncodedKeySpec;
java.security.spec.PKCS8EncodedKeySpec = __moliPkcs8EncodedKeySpec;
java.io.ByteArrayOutputStream = __moliByteArrayOutputStream;
java.util.Arrays = __moliArrays;
java.util.Base64 = __moliBase64;
// java.log / console.* sink for the in-app debug log (批次5): buffered
// in JS and drained by Dart after each successful eval. Replay runs
// (pending ajax) re-execute snippets, so draining only on success
// keeps each line once. Capped so a chatty source cannot grow it.
globalThis.__moliDebugLogs = globalThis.__moliDebugLogs || [];
function __moliDebugPush(args) {
  try {
    var parts = [];
    for (var i = 0; i < args.length; i++) {
      var v = args[i];
      if (v === null || v === undefined) parts.push(String(v));
      else if (typeof v === 'object') {
        try { parts.push(JSON.stringify(v)); } catch (e) { parts.push(String(v)); }
      } else parts.push(String(v));
    }
    var line = parts.join(' ');
    if (line.length > 2000) line = line.slice(0, 2000) + '…';
    if (globalThis.__moliDebugLogs.length < 200) globalThis.__moliDebugLogs.push(line);
  } catch (e) {}
}
// Legado's java.log returns its argument, so scripts can inline it.
java.log = function () { __moliDebugPush(arguments); return arguments[0]; };
try {
  var __moliOrigConsole = (typeof console !== 'undefined') ? console : null;
  globalThis.console = {
    log: function () { __moliDebugPush(arguments); },
    info: function () { __moliDebugPush(arguments); },
    warn: function () { __moliDebugPush(arguments); },
    error: function () { __moliDebugPush(arguments); },
    debug: function () { __moliDebugPush(arguments); }
  };
} catch (e) {}
// java.getString & friends are defined with the full rule bridge below;
// __moliJsonPath remains the no-host fallback for plain JSONPath rules.
java.refreshExplore = function () {
  globalThis.__moliRefreshExplore = true;
  try { if (typeof java.reLoginView === 'function') java.reLoginView(); } catch (e) {}
};
java.getVariable = function (k) { return __hostGetVariable(); };

// Java Map-like facade (InfoMap / loginInfo / result / getHeaderMap).
// Entries stay enumerable own properties (JSON/for..in/Object.keys keep
// working); Map methods are non-enumerable so they never pollute payloads.
function __moliMap(initial, onSet, onRemove) {
  var map = {};
  if (initial && typeof initial === 'object') {
    for (var k in initial) {
      if (Object.prototype.hasOwnProperty.call(initial, k)) map[k] = initial[k];
    }
  }
  __moliHide(map, 'get', function (k) {
    if (arguments.length === 0 || k === undefined) return map;
    var key = String(k);
    return Object.prototype.hasOwnProperty.call(map, key) ? map[key] : null;
  });
  __moliHide(map, 'put', function (k, v) {
    var key = String(k);
    var val = v === undefined || v === null ? '' : String(v);
    map[key] = val;
    if (onSet) { try { onSet(key, val); } catch (e) {} }
    return val;
  });
  __moliHide(map, 'remove', function (k) {
    var key = String(k);
    var old = Object.prototype.hasOwnProperty.call(map, key) ? map[key] : null;
    delete map[key];
    if (onRemove) { try { onRemove(key); } catch (e) {} }
    return old;
  });
  __moliHide(map, 'containsKey', function (k) {
    return Object.prototype.hasOwnProperty.call(map, String(k));
  });
  __moliHide(map, 'containsValue', function (v) {
    for (var key in map) {
      if (Object.prototype.hasOwnProperty.call(map, key) && String(map[key]) === String(v)) return true;
    }
    return false;
  });
  __moliHide(map, 'putAll', function (other) {
    if (!other || typeof other !== 'object') return;
    for (var key in other) {
      if (Object.prototype.hasOwnProperty.call(other, key) && typeof other[key] !== 'function') {
        map[key] = other[key];
        if (onSet) { try { onSet(key, String(other[key])); } catch (e) {} }
      }
    }
  });
  __moliHide(map, 'clear', function () {
    for (var key in map) {
      if (Object.prototype.hasOwnProperty.call(map, key)) delete map[key];
    }
  });
  __moliHide(map, 'isEmpty', function () { return Object.keys(map).length === 0; });
  __moliHide(map, 'size', function () { return Object.keys(map).length; });
  __moliHide(map, 'keySet', function () { return Object.keys(map); });
  __moliHide(map, 'values', function () {
    var out = [];
    var keys = Object.keys(map);
    for (var i = 0; i < keys.length; i++) out.push(map[keys[i]]);
    return out;
  });
  __moliHide(map, 'entrySet', function () {
    var keys = Object.keys(map);
    var out = [];
    for (var i = 0; i < keys.length; i++) {
      (function (key, val) {
        out.push({
          key: key, value: val,
          getKey: function () { return key; },
          getValue: function () { return val; }
        });
      })(keys[i], map[keys[i]]);
    }
    return out;
  });
  __moliHide(map, 'toString', function () { return JSON.stringify(map); });
  __moliHide(map, 'toJSON', function () {
    var out = {};
    for (var key in map) {
      if (Object.prototype.hasOwnProperty.call(map, key)) out[key] = map[key];
    }
    return out;
  });
  return map;
}

function __moliHexToBytes(hex) {
  var s = String(hex === undefined || hex === null ? '' : hex).replace(/[^0-9a-fA-F]/g, '');
  if (s.length % 2 === 1) s = '0' + s;
  var out = [];
  for (var i = 0; i + 1 < s.length; i += 2) out.push(parseInt(s.substr(i, 2), 16));
  return out;
}

java.androidId = function () {
  try { return String(__hostAndroidId()); } catch (e) { return ''; }
};
java.randomUUID = function () {
  var hex = '0123456789abcdef';
  var out = '';
  for (var i = 0; i < 36; i++) {
    if (i === 8 || i === 13 || i === 18 || i === 23) out += '-';
    else if (i === 14) out += '4';
    else if (i === 19) out += hex.charAt(8 + Math.floor(Math.random() * 4));
    else out += hex.charAt(Math.floor(Math.random() * 16));
  }
  return out;
};
java.strToBytes = function (s, enc) {
  var text = s === undefined || s === null ? '' : String(s);
  var norm = String(enc || 'UTF-8').toUpperCase();
  if (norm.indexOf('8859') >= 0 || norm === 'LATIN1' || norm === 'ASCII') {
    var out = [];
    for (var i = 0; i < text.length; i++) out.push(text.charCodeAt(i) & 255);
    return out;
  }
  return __moliUtf8Encode(text);
};
java.bytesToStr = function (bytes, enc) {
  return __moliDecodeBytes(bytes || [], enc);
};
java.base64Encode = function (s, flags) {
  if (s === undefined || s === null) return null;
  return __moliB64Encode(__moliUtf8Encode(String(s)));
};
java.base64Decode = function (s, charset) {
  if (s === undefined || s === null) return '';
  return __moliDecodeBytes(__moliB64Decode(String(s)), charset);
};
java.base64DecodeToByteArray = function (s, flags) {
  if (s === undefined || s === null) return null;
  return __moliB64Decode(String(s));
};
java.hexDecodeToByteArray = function (hex) { return __moliHexToBytes(hex); };
java.hexDecodeToString = function (hex) {
  if (hex === undefined || hex === null) return null;
  return __moliDecodeBytes(__moliHexToBytes(hex), 'UTF-8');
};
java.hexEncodeToString = function (text) {
  if (text === undefined || text === null) return null;
  return __moliBytesToHex(__moliUtf8Encode(String(text)));
};
// Legado JsExtensions.encodeURI: URLEncoder.encode(str, "UTF-8"),
// i.e. unreserved set `A-Za-z0-9-._*`, space -> '+', everything else
// percent-encoded with uppercase UTF-8 bytes.
java.encodeURI = function (str, enc) {
  if (str === undefined || str === null) return '';
  var bytes = __moliUtf8Encode(String(str));
  var out = '';
  for (var i = 0; i < bytes.length; i++) {
    var b = bytes[i] & 0xff;
    if ((b >= 0x30 && b <= 0x39) || (b >= 0x41 && b <= 0x5a) ||
        (b >= 0x61 && b <= 0x7a) || b === 0x2d || b === 0x2e ||
        b === 0x5f || b === 0x2a) {
      out += String.fromCharCode(b);
    } else if (b === 0x20) {
      out += '+';
    } else {
      out += '%' + (b < 16 ? '0' : '') + b.toString(16).toUpperCase();
    }
  }
  return out;
};
java.md5Encode = function (s) {
  try {
    var hex = __moliBytesToHex(__moliUtf8Encode(String(s === undefined || s === null ? '' : s)));
    return String(__hostMd5Hex(hex));
  } catch (e) { return ''; }
};
java.md5Encode16 = function (s) {
  var h = java.md5Encode(s);
  return h.length >= 24 ? h.substring(8, 24) : h;
};
// Legado JsExtensions crypto APIs used by full book-source jsLib scripts.
// java.HMacHex(data, algorithm, key) -> hex digest.
java.HMacHex = function (data, algorithm, key) {
  try {
    var d = __moliBytesToHex(__moliUtf8Encode(String(data === undefined || data === null ? '' : data)));
    var k = __moliBytesToHex(__moliUtf8Encode(String(key === undefined || key === null ? '' : key)));
    return String(__hostHmacHex(String(algorithm || 'HmacSHA256'), d, k));
  } catch (e) { return ''; }
};
java.hmacHex = java.HMacHex;
java.createSymmetricCrypto = function (transformation, key, ivArg) {
  var t = String(transformation || 'AES/ECB/PKCS5Padding');
  var k = key === undefined || key === null ? '' : String(key);
  // IV from the third argument or setIv(); a string means its UTF-8
  // bytes (Legado converts with toByteArray()), a byte array is raw.
  var iv = ivArg === undefined || ivArg === null ? '' : ivArg;
  function utf8Hex(s) {
    return __moliBytesToHex(__moliUtf8Encode(String(s === undefined || s === null ? '' : s)));
  }
  function ivHex() {
    if (iv === '' || iv === undefined || iv === null) return '';
    if (typeof iv === 'string') return utf8Hex(iv);
    return __moliBytesToHex(iv);
  }
  function call(encrypt, format, inputHex) {
    try {
      return String(__hostSymmetricCrypto(t, k, encrypt, format, inputHex, ivHex()));
    } catch (e) { return ''; }
  }
  var self = {
    // Hutool's setIv returns the cipher, so calls may chain.
    setIv: function (v) { iv = v === undefined || v === null ? '' : v; return self; },
    getIv: function () { return iv; },
    encryptHex: function (s) { return call(true, 'hex', utf8Hex(s)); },
    decryptHex: function (s) {
      return __moliDecodeBytes(__moliHexToBytes(call(false, 'hex', String(s === undefined || s === null ? '' : s))), 'UTF-8');
    },
    encryptBase64: function (s) { return call(true, 'base64', utf8Hex(s)); },
    decryptBase64: function (s) {
      var rawHex = __moliBytesToHex(__moliB64Decode(String(s === undefined || s === null ? '' : s)));
      return __moliDecodeBytes(__moliHexToBytes(call(false, 'hex', rawHex)), 'UTF-8');
    }
  };
  return self;
};
java.signRSA = function (pkcs8Base64, message, algorithm) {
  try {
    return String(__hostRsaSign(
      String(pkcs8Base64 || ''),
      String(message || ''),
      algorithm ? String(algorithm) : 'SHA1WithRSA'
    ));
  } catch (e) { return ''; }
};


// --- Full rule parsing (java.getString family) via the Dart host.
// Content defaults to java.setContent's value, else the current
// `result` binding (a StrResponse contributes its body). Element
// results are facades over their outer HTML; passing one back as
// content re-parses that HTML in the rule parser.
function __moliElementFacade(html, text) {
  var outer = html === undefined || html === null ? '' : String(html);
  var plain = text === undefined || text === null ? null : String(text);
  var el = {};
  __moliHide(el, '__moliElementHtml', outer);
  el.text = function () {
    if (plain !== null) return plain;
    return java.htmlFormat(outer);
  };
  el.ownText = el.text;
  el.html = function () {
    var m = /^<[^>]+>([\s\S]*)<\/[^>]+>\s*$/.exec(outer.trim());
    return m ? m[1] : outer;
  };
  el.outerHtml = function () { return outer; };
  el.attr = function (name) {
    var tag = /^<[^>]+>/.exec(outer.trim());
    if (!tag) return '';
    var re = new RegExp(String(name) + '\\s*=\\s*(?:"([^"]*)"|\'([^\']*)\'|([^\\s>]+))', 'i');
    var m = re.exec(tag[0]);
    return m ? (m[1] !== undefined ? m[1] : (m[2] !== undefined ? m[2] : m[3])) : '';
  };
  el.hasAttr = function (name) { return el.attr(name) !== ''; };
  el.tagName = function () {
    var m = /^<\s*([a-zA-Z][a-zA-Z0-9-]*)/.exec(outer.trim());
    return m ? m[1].toLowerCase() : '';
  };
  el.id = function () { return el.attr('id'); };
  el.className = function () { return el.attr('class'); };
  el.hasClass = function (c) {
    return (' ' + el.attr('class') + ' ').indexOf(' ' + c + ' ') >= 0;
  };
  el.val = function () { return el.attr('value'); };
  // Jsoup-style select(): the rule runs against this element's HTML.
  el.select = function (rule) {
    return __moliListWrap(java.getElements(rule, outer));
  };
  el.selectFirst = function (rule) {
    var hits = el.select(rule);
    return hits.length ? hits[0] : null;
  };
  // Approximate children(): top-level elements of the inner HTML.
  // The facade only carries outer HTML, so parent() cannot be
  // reconstructed and returns null.
  el.children = function () {
    var inner = el.html();
    var out = [];
    var voidTags = {
      br: 1, img: 1, hr: 1, input: 1, meta: 1, link: 1, area: 1,
      base: 1, col: 1, embed: 1, source: 1, track: 1, wbr: 1
    };
    var i = 0;
    while (i < inner.length) {
      var lt = inner.indexOf('<', i);
      if (lt < 0) break;
      if (inner.substr(lt, 4) === '<' + '!--') {
        var ce = inner.indexOf('-->', lt);
        i = ce < 0 ? inner.length : ce + 3;
        continue;
      }
      var tm = /^<([a-zA-Z][a-zA-Z0-9-]*)/.exec(inner.substring(lt));
      if (!tm) { i = lt + 1; continue; }
      var tag = tm[1].toLowerCase();
      var gt = inner.indexOf('>', lt);
      if (gt < 0) break;
      var selfClose = /\/\s*>$/.test(inner.substring(lt, gt + 1)) || voidTags[tag];
      if (selfClose) {
        out.push(__moliElementFacade(inner.substring(lt, gt + 1), null));
        i = gt + 1;
        continue;
      }
      var depth = 1;
      var end = inner.length;
      var re = new RegExp('<(/?)' + tag + '(?=[\\s>/])', 'gi');
      re.lastIndex = gt + 1;
      var m;
      while ((m = re.exec(inner)) !== null) {
        if (m[1] === '/') {
          depth--;
          if (depth === 0) {
            var closeGt = inner.indexOf('>', m.index);
            end = closeGt < 0 ? inner.length : closeGt + 1;
            break;
          }
        } else depth++;
      }
      out.push(__moliElementFacade(inner.substring(lt, end), null));
      i = end;
    }
    return __moliListWrap(out);
  };
  el.parent = function () { return null; };
  el.toString = function () { return outer; };
  el.toJSON = function () { return outer; };
  return el;
}
function __moliNormalizeRuleContent(value) {
  if (value === undefined || value === null) return { has: false, content: null };
  if (typeof value === 'object' && value.__moliElementHtml !== undefined) {
    return { has: true, content: { __moliElement: true, html: String(value.__moliElementHtml) } };
  }
  if (typeof value === 'object' && value.body !== undefined &&
      value.headers !== undefined && value.code !== undefined) {
    // StrResponse / Jsoup response facade: rules run on the body.
    try { return { has: true, content: String(value.body) }; } catch (e) {}
  }
  if (typeof value === 'function') return { has: true, content: String(value) };
  return { has: true, content: value };
}
function __moliRuleCall(kind, rule, content, hasContent, extra) {
  var normalized = hasContent
    ? __moliNormalizeRuleContent(content)
    : (globalThis.__moliContentSet
        ? __moliNormalizeRuleContent(globalThis.__moliContent)
        : __moliNormalizeRuleContent(globalThis.result));
  var payload = {
    kind: kind,
    rule: rule === undefined || rule === null ? '' : String(rule),
    hasContent: normalized.has,
    content: normalized.content
  };
  if (extra) {
    for (var k in extra) payload[k] = extra[k];
  }
  var envelope = JSON.parse(String(__hostRule(JSON.stringify(payload))));
  if (!envelope.ok) {
    var err = new Error(String(envelope.error || 'rule failed'));
    err.__moliRuleError = String(envelope.error || '');
    throw err;
  }
  return envelope.value;
}
java.getString = function (rule, content, isUrl) {
  var has = arguments.length >= 2 && typeof content !== 'boolean';
  if (typeof content === 'boolean') isUrl = content;
  try {
    var value = __moliRuleCall('getString', rule, content, has, { isUrl: !!isUrl });
    return value === undefined || value === null ? '' : String(value);
  } catch (e) {
    if (e && e.__moliRuleError === '__moliNoRuleHost') {
      // No engine host (direct JS use): JSONPath subset on result,
      // the historical behaviour.
      var data = has ? content : globalThis.result;
      var hit = __moliJsonPath(data, String(rule));
      return hit === undefined || hit === null ? '' : String(hit);
    }
    // Legado's AnalyzeRule.getString swallows rule errors as "".
    // A pending replay request lands here too; that pass is
    // discarded by the host, so the placeholder is never observed.
    return '';
  }
};
java.getStringList = function (rule, content) {
  var has = arguments.length >= 2;
  try {
    var value = __moliRuleCall('getStringList', rule, content, has);
    if (!Array.isArray(value)) return [];
    return value.map(function (v) { return v === undefined || v === null ? '' : String(v); });
  } catch (e) {
    if (e && e.__moliRuleError === '__moliNoRuleHost') {
      var one = java.getString(rule, content);
      return one === '' ? [] : [one];
    }
    return [];
  }
};
function __moliWrapElements(value) {
  if (!Array.isArray(value)) return [];
  return value.map(function (item) {
    if (item !== null && typeof item === 'object' && item.__moliElement) {
      return __moliElementFacade(item.html, item.text);
    }
    return item;
  });
}
java.getElements = function (rule, content) {
  var has = arguments.length >= 2;
  try {
    return __moliWrapElements(__moliRuleCall('getElements', rule, content, has));
  } catch (e) {
    return [];
  }
};
java.getElement = function (rule, content) {
  var has = arguments.length >= 2;
  try {
    var value = __moliRuleCall('getElement', rule, content, has);
    if (value !== null && typeof value === 'object' && value.__moliElement) {
      return __moliElementFacade(value.html, value.text);
    }
    return value === undefined ? null : value;
  } catch (e) {
    return null;
  }
};
java.setContent = function (content, baseUrl) {
  globalThis.__moliContent = content;
  globalThis.__moliContentSet = true;
  try {
    __moliRuleCall('setContent', '', content, true, {
      baseUrl: baseUrl === undefined || baseUrl === null ? null : String(baseUrl)
    });
  } catch (e) {}
  return java;
};
java.setBaseUrl = function (url) {
  try {
    __moliRuleCall('setContent', '', globalThis.__moliContent, !!globalThis.__moliContentSet, {
      baseUrl: url === undefined || url === null ? null : String(url)
    });
  } catch (e) {}
  return java;
};

// --- Easy JsExtensions bindings.
java.t2s = function (text) {
  return String(__hostChineseConvert(
    text === undefined || text === null ? '' : String(text), true));
};
java.s2t = function (text) {
  return String(__hostChineseConvert(
    text === undefined || text === null ? '' : String(text), false));
};
java.timeFormat = function (time, pattern) {
  var ms = time instanceof Date ? time.getTime() : Number(time);
  if (!isFinite(ms)) ms = 0;
  // Sources occasionally pass epoch seconds.
  if (Math.abs(ms) > 0 && Math.abs(ms) < 100000000000) ms = ms * 1000;
  return String(__hostTimeFormat(ms,
    pattern === undefined || pattern === null ? null : String(pattern)));
};
java.htmlFormat = function (text) {
  return String(__hostHtmlFormat(
    text === undefined || text === null ? '' : String(text)));
};
function __moliDataHex(data) {
  if (data === undefined || data === null) return '';
  if (typeof data === 'string') return __moliBytesToHex(__moliUtf8Encode(data));
  if (Array.isArray(data)) return __moliBytesToHex(data);
  return __moliBytesToHex(__moliUtf8Encode(String(data)));
}
function __moliDigestCall(kind, algorithm, data, key) {
  var raw = __hostDigest(kind, String(algorithm || 'MD5'),
    __moliDataHex(data), __moliDataHex(key));
  if (typeof raw === 'string' && raw.indexOf(__moliAjaxError) === 0) {
    throw new Error(__moliErrorText(raw));
  }
  return String(raw);
}
java.digestHex = function (data, algorithm) {
  return __moliDigestCall('hex', algorithm || 'MD5', data);
};
java.digestBase64Str = function (data, algorithm) {
  return __moliDigestCall('base64', algorithm || 'MD5', data);
};
java.digestBase64 = java.digestBase64Str;
java.HMacBase64 = function (data, algorithm, key) {
  return __moliDigestCall('hmacBase64', algorithm || 'HmacSHA256', data, key);
};
java.hmacBase64 = java.HMacBase64;
java.replaceCookie = function (url, value) {
  __hostCookieReplace(String(url || ''), String(value || ''));
};

// --- java.createAsymmetricCrypto (Hutool AsymmetricCrypto, RSA).
var KeyType = { PublicKey: 'PublicKey', PrivateKey: 'PrivateKey' };
java.createAsymmetricCrypto = function (algorithm, privateKey, publicKey) {
  var alg = String(algorithm || 'RSA');
  var priv = privateKey === undefined || privateKey === null ? '' : String(privateKey);
  var pub = publicKey === undefined || publicKey === null ? '' : String(publicKey);
  function keyTypeName(keyType, encrypt) {
    if (keyType !== undefined && keyType !== null && String(keyType) !== '') {
      return String(keyType).toLowerCase().indexOf('private') >= 0
        ? 'PrivateKey' : 'PublicKey';
    }
    if (encrypt) return pub ? 'PublicKey' : 'PrivateKey';
    return priv ? 'PrivateKey' : 'PublicKey';
  }
  function call(encrypt, keyType, inputHex) {
    var raw = __hostAsymmetricCrypto(alg, priv, pub, encrypt,
      keyTypeName(keyType, encrypt), inputHex);
    if (typeof raw === 'string' && raw.indexOf(__moliAjaxError) === 0) {
      throw new Error(__moliErrorText(raw));
    }
    return String(raw);
  }
  function plainHex(data) { return __moliDataHex(data); }
  function cipherHex(data) {
    if (Array.isArray(data)) return __moliBytesToHex(data);
    return __moliBytesToHex(__moliB64Decode(String(data || '')));
  }
  var self = {
    setPrivateKey: function (k) { priv = k === undefined || k === null ? '' : String(k); return self; },
    setPublicKey: function (k) { pub = k === undefined || k === null ? '' : String(k); return self; },
    getPrivateKey: function () { return priv; },
    getPublicKey: function () { return pub; },
    encrypt: function (data, keyType) {
      return __moliHexToBytes(call(true, keyType, plainHex(data)));
    },
    encryptHex: function (data, keyType) { return call(true, keyType, plainHex(data)); },
    encryptBase64: function (data, keyType) {
      return __moliB64Encode(__moliHexToBytes(call(true, keyType, plainHex(data))));
    },
    decrypt: function (data, keyType) {
      return __moliHexToBytes(call(false, keyType, cipherHex(data)));
    },
    decryptStr: function (data, keyType) {
      return __moliDecodeBytes(__moliHexToBytes(call(false, keyType, cipherHex(data))), 'UTF-8');
    },
    decryptHex: function (data, keyType) {
      var hex = Array.isArray(data) ? __moliBytesToHex(data) : String(data || '');
      return __moliDecodeBytes(__moliHexToBytes(call(false, keyType, hex)), 'UTF-8');
    }
  };
  return self;
};

// --- JS HTTP (java.ajax family) via the Dart replay bridge.
// A pending request returns a sentinel here; Dart discards this evaluation,
// fetches, and replays the operation, so completed rule code never observes
// it. Legado compatibility:
// * java.ajax returns the body, or an error string (never throws on a failed
//   fetch), and accepts a numeric call timeout as its second argument.
// * java.connect returns a StrResponse; a failed fetch is carried in its body
//   with a synthesized 200/OK raw response, as Legado's StrResponse(url, err).
// * java.get/post/head return a Jsoup Connection.Response-like object and
//   throw on transport errors.
var __moliAjaxPending = '\u0001MOLI_AJAX_PENDING\u0001';
var __moliAjaxError = '\u0001MOLI_AJAX_ERROR\u0001';
function __moliHide(obj, name, value) {
  Object.defineProperty(obj, name, {
    value: value, enumerable: false, configurable: true, writable: true
  });
}
// QuickJS cannot make a primitive both callable and strictly equal to its
// primitive. Conflict-prone fields are therefore callable values that coerce
// (==, String(x), +x) like the Java bean property/getter value. Legacy boolean
// contexts see a function as truthy; use plain fields in result.toJSON().
function __moliStringValue(value) {
  var s = value === undefined || value === null ? '' : String(value);
  var fn = function () { return s; };
  if (typeof Proxy !== 'undefined') {
    return new Proxy(fn, {
      get: function (target, prop) {
        if (prop === 'toJSON' || prop === 'valueOf' || prop === 'toString') {
          return function () { return s; };
        }
        if (typeof Symbol !== 'undefined' && prop === Symbol.toPrimitive) {
          return function () { return s; };
        }
        if (prop === 'length') return s.length;
        if (prop === 'then') return undefined;
        if (Object.prototype.hasOwnProperty.call(target, prop)) return target[prop];
        var member = s[prop];
        if (typeof member === 'function') return member.bind(s);
        return member;
      },
      apply: function () { return s; }
    });
  }
  fn.toJSON = function () { return s; };
  fn.valueOf = function () { return s; };
  fn.toString = function () { return s; };
  return fn;
}
function __moliNumberValue(value) {
  var n = Number(value);
  if (!isFinite(n)) n = 0;
  var fn = function () { return n; };
  fn.toJSON = function () { return n; };
  fn.valueOf = function () { return n; };
  fn.toString = function () { return String(n); };
  return fn;
}
function __moliHeaders(raw, rawValues) {
  var original = raw || {};
  var headerValues = rawValues || {};
  var lower = {}, values = {}, order = [];
  function remember(name) {
    var key = String(name).toLowerCase();
    if (order.indexOf(key) < 0) order.push(key);
    return key;
  }
  for (var k in original) {
    if (!Object.prototype.hasOwnProperty.call(original, k)) continue;
    var lk = remember(k);
    lower[lk] = original[k];
  }
  for (var name in headerValues) {
    if (!Object.prototype.hasOwnProperty.call(headerValues, name)) continue;
    var vk = remember(name);
    var v = headerValues[name];
    values[vk] = Array.isArray(v) ? v.slice() : [v];
    if (!Object.prototype.hasOwnProperty.call(lower, vk) && values[vk].length) {
      lower[vk] = values[vk][values[vk].length - 1];
    }
  }
  for (var hk in lower) {
    if (!Object.prototype.hasOwnProperty.call(values, hk)) values[hk] = [lower[hk]];
  }
  var plain = {};
  for (var pk in original) {
    if (Object.prototype.hasOwnProperty.call(original, pk)) plain[pk] = original[pk];
  }
  var facade = {};
  facade.get = function (name) {
    var a = values[String(name).toLowerCase()];
    return a && a.length ? a[a.length - 1] : null;
  };
  facade.values = function (name) {
    var a = values[String(name).toLowerCase()];
    return a ? a.slice() : [];
  };
  facade.names = function () { return order.slice(); };
  facade.toMultimap = function () {
    var out = {};
    for (var i = 0; i < order.length; i++) out[order[i]] = (values[order[i]] || []).slice();
    return out;
  };
  facade.toString = function () {
    var lines = [];
    for (var i = 0; i < order.length; i++) {
      var a = values[order[i]] || [];
      for (var j = 0; j < a.length; j++) lines.push(order[i] + ': ' + a[j]);
    }
    return lines.join('\n');
  };
  var fn = function () { return facade; };
  if (typeof Proxy !== 'undefined') {
    return new Proxy(fn, {
      get: function (target, prop) {
        if (prop === 'toJSON') return function () { return plain; };
        if (prop === 'then') return undefined;
        if (typeof prop === 'string' && Object.prototype.hasOwnProperty.call(facade, prop)) return facade[prop];
        if (typeof prop === 'string') {
          var key = prop.toLowerCase();
          if (Object.prototype.hasOwnProperty.call(lower, key)) return lower[key];
        }
        return target[prop];
      },
      apply: function () { return facade; }
    });
  }
  for (var fk in facade) fn[fk] = facade[fk];
  fn.toJSON = function () { return plain; };
  for (var rk in original) {
    if (Object.prototype.hasOwnProperty.call(original, rk)) fn[rk] = original[rk];
  }
  return fn;
}
function __moliResponseBody(text) {
  var value = text === undefined || text === null ? '' : String(text);
  return {
    string: function () { return value; },
    bytes: function () { return __moliUtf8Encode(value); },
    contentLength: function () { return value.length; },
    toString: function () { return value; }
  };
}
function __moliStrResponse(r) {
  r = r || {};
  var code = Number(r.code !== undefined ? r.code :
    (r.statusCode !== undefined ? r.statusCode : 0));
  if (!isFinite(code)) code = 0;
  var urlText = r.url === undefined || r.url === null ? '' : String(r.url);
  var bodyText = r.body === undefined || r.body === null ? '' : String(r.body);
  var messageText = r.message !== undefined && r.message !== null
    ? String(r.message)
    : (r.reasonPhrase !== undefined && r.reasonPhrase !== null
      ? String(r.reasonPhrase) : (code >= 200 && code < 300 ? 'OK' : ''));
  var callTime = Number(r.callTime !== undefined ? r.callTime :
    (r.elapsedMilliseconds !== undefined ? r.elapsedMilliseconds : 0));
  if (!isFinite(callTime)) callTime = 0;
  var success = code >= 200 && code < 300;
  var rawHeaders = r.headers && typeof r.headers === 'object' ? r.headers : {};
  var headerValues = r.headerValues && typeof r.headerValues === 'object' ? r.headerValues : {};
  var headersValue = __moliHeaders(rawHeaders, headerValues);
  var bodyValue = __moliStringValue(bodyText);
  var urlValue = __moliStringValue(urlText);
  var codeValue = __moliNumberValue(code);
  var messageValue = __moliStringValue(messageText);
  var methodText = r.method ? String(r.method).toUpperCase() : 'GET';
  var rawResponse = {
    code: code,
    message: messageText,
    protocol: 'http/1.1',
    successful: success,
    headers: headersValue,
    request: { url: urlText, method: methodText, headers: headersValue },
    isSuccessful: function () { return success; },
    toString: function () {
      return 'Response{protocol=http/1.1, code=' + code +
        ', message=' + messageText + ', url=' + urlText + '}';
    }
  };
  rawResponse.body = function () { return __moliResponseBody(bodyText); };
  rawResponse.networkResponse = rawResponse;
  var rawValue = function () { return rawResponse; };
  for (var rawKey in rawResponse) rawValue[rawKey] = rawResponse[rawKey];
  var response = {
    body: bodyValue,
    url: urlValue,
    code: codeValue,
    statusCode: codeValue,
    headers: headersValue,
    message: messageValue,
    callTime: __moliNumberValue(callTime)
  };
  __moliHide(response, 'isSuccessful', function () { return success; });
  __moliHide(response, 'header', function (name) {
    return headersValue.get(name);
  });
  __moliHide(response, 'statusMessage', function () { return messageText; });
  __moliHide(response, 'raw', rawValue);
  __moliHide(response, 'errorBody', function () {
    return success ? null : __moliResponseBody(bodyText);
  });
  // Old Moli string coercion yielded the body. Legado's Kotlin toString()
  // describes raw OkHttp Response instead; scripts almost never rely on it.
  __moliHide(response, 'toString', function () { return bodyText; });
  __moliHide(response, 'toJSON', function () {
    return {
      body: bodyText,
      url: urlText,
      code: code,
      statusCode: code,
      headers: rawHeaders,
      headerValues: headerValues,
      message: messageText,
      callTime: callTime
    };
  });
  return response;
}
function __moliCookiesFrom(r) {
  var out = {};
  var lowerValues = {};
  var hv = r && r.headerValues && typeof r.headerValues === 'object' ? r.headerValues : {};
  for (var key in hv) {
    if (Object.prototype.hasOwnProperty.call(hv, key)) {
      lowerValues[String(key).toLowerCase()] = hv[key];
    }
  }
  var lines = lowerValues['set-cookie'];
  if (!Array.isArray(lines)) {
    var rh = r && r.headers && typeof r.headers === 'object' ? r.headers : {};
    for (var name in rh) {
      if (Object.prototype.hasOwnProperty.call(rh, name) &&
          String(name).toLowerCase() === 'set-cookie') {
        lines = [rh[name]];
      }
    }
  }
  if (!Array.isArray(lines)) return out;
  for (var i = 0; i < lines.length; i++) {
    var pieces = String(lines[i]).split(/,(?=\s*[^;=,\s]+=)/);
    for (var j = 0; j < pieces.length; j++) {
      var first = pieces[j].split(';')[0];
      var at = first.indexOf('=');
      if (at > 0) out[first.substring(0, at).trim()] = first.substring(at + 1).trim();
    }
  }
  return out;
}
function __moliJsoupResponse(r) {
  var base = __moliStrResponse(r);
  var status = Number(base.code);
  var value = String(base.body);
  var rawHeaders = r.headers && typeof r.headers === 'object' ? r.headers : {};
  var cookieMap = __moliCookiesFrom(r);
  var contentType = base.headers().get('content-type');
  var charset = 'UTF-8';
  if (contentType) {
    var m = /charset\s*=\s*["']?([^;"'\s]+)/i.exec(String(contentType));
    if (m) charset = m[1];
  }
  var response = {};
  response.statusCode = function () { return status; };
  response.statusMessage = function () { return String(base.message); };
  response.body = function () { return value; };
  response.bodyAsBytes = function () { return __moliUtf8Encode(value); };
  response.header = function (name) { return base.headers().get(name); };
  // org.jsoup.Connection.Response.headers() is a Java Map: scripts use both
  // .get('Content-Type') and property lookup. The base header facade supports
  // both (and still JSON-serializes to the plain map).
  response.headers = function () { return base.headers; };
  response.hasHeader = function (name) { return base.headers().get(name) !== null; };
  response.cookie = function (name) {
    return Object.prototype.hasOwnProperty.call(cookieMap, name) ? cookieMap[name] : null;
  };
  response.cookies = function () {
    var out = {};
    for (var k in cookieMap) if (Object.prototype.hasOwnProperty.call(cookieMap, k)) out[k] = cookieMap[k];
    __moliHide(out, 'get', function (name) {
      return Object.prototype.hasOwnProperty.call(cookieMap, name) ? cookieMap[name] : null;
    });
    return out;
  };
  response.charset = function () { return charset; };
  response.contentType = function () { return contentType === null ? null : String(contentType); };
  response.url = function () { return String(base.url); };
  response.method = function () { return r.method ? String(r.method).toUpperCase() : 'GET'; };
  response.toString = function () { return value; };
  return response;
}
function __moliErrorText(raw) {
  return String(raw).substring(__moliAjaxError.length);
}
function __moliSyntheticErrorResponse(url, message) {
  return __moliStrResponse({
    url: url === undefined || url === null ? '' : String(url),
    code: 200, statusCode: 200, body: message, message: 'OK',
    headers: {}, headerValues: {}, callTime: 0
  });
}
function __moliAjaxCall(kind, url, options, body, timeout) {
  if (timeout === undefined && options !== null && options !== undefined &&
      (typeof options === 'number' ||
       (typeof options === 'string' && /^\s*\d+\s*$/.test(options)))) {
    timeout = options;
    options = null;
  }
  var raw = __hostAjax(JSON.stringify({
    kind: kind,
    url: url === undefined || url === null ? '' : String(url),
    options: options === undefined ? null : options,
    body: body === undefined || body === null ? null : String(body),
    timeout: timeout === undefined ? null : timeout
  }));
  var isJsoup = kind === 'get' || kind === 'post' || kind === 'head';
  if (kind === 'ajax') {
    if (raw === __moliAjaxPending) return '';
    if (typeof raw === 'string' && raw.indexOf(__moliAjaxError) === 0) {
      return __moliErrorText(raw);
    }
    return raw;
  }
  if (typeof raw === 'string' && raw.indexOf(__moliAjaxError) === 0) {
    var message = __moliErrorText(raw);
    if (kind === 'connect') return __moliSyntheticErrorResponse(url, message);
    throw new Error(message);
  }
  var r = JSON.parse(raw);
  if (r.__moliPending) {
    return isJsoup ? __moliJsoupResponse(r) : __moliStrResponse(r);
  }
  if (r.__moliError) {
    if (kind === 'connect') return __moliSyntheticErrorResponse(url, String(r.__moliError));
    throw new Error(String(r.__moliError));
  }
  return isJsoup ? __moliJsoupResponse(r) : __moliStrResponse(r);
}
java.ajax = function (url, options, timeout) {
  return __moliAjaxCall('ajax', url, options, undefined, timeout);
};
java.connect = function (url, options, timeout) {
  return __moliAjaxCall('connect', url, options, undefined, timeout);
};
// Legado overloads java.get: get(key) reads a rule variable (the same
// table @put:{...} writes and @get:key reads), get(url[, headers])
// issues an HTTP GET. The host decides: a one-argument call whose
// argument is not URL-shaped and hits the variable table returns the
// variable; everything else fetches, as before.
java.get = function (url, options, timeout) {
  if (options === undefined && timeout === undefined &&
      url !== undefined && url !== null) {
    var hit = JSON.parse(__hostRuleVariableGet(String(url)));
    if (hit && hit.hit) return hit.value;
  }
  return __moliAjaxCall('get', url, options, undefined, timeout);
};
java.put = function (key, value) {
  var val = value === undefined || value === null ? ''
    : (typeof value === 'object' ? JSON.stringify(value) : String(value));
  return __hostRuleVariablePut(
    String(key === undefined || key === null ? '' : key), val);
};
java.post = function (url, body, options, timeout) {
  return __moliAjaxCall('post', url, options, body, timeout);
};
java.head = function (url, options, timeout) {
  return __moliAjaxCall('head', url, options, undefined, timeout);
};
java.ajaxAll = function (urls) {
  var out = [];
  var list = urls || [];
  for (var i = 0; i < list.length; i++) {
    var item = list[i];
    if (item !== null && typeof item === 'object' && item.url !== undefined) {
      out.push(__moliAjaxCall('connect', item.url, item.options, undefined, item.timeout));
    } else {
      out.push(__moliAjaxCall('connect', item));
    }
  }
  return out;
};
java.getStrResponse = function (url) {
  var r = JSON.parse(__hostGetStrResponse(
    url === undefined || url === null ? null : String(url)));
  if (r.__moliPending) return __moliStrResponse(r);
  if (r.__moliError) throw new Error(r.__moliError);
  return __moliStrResponse(r);
};
java.getCookie = function (url) { return __hostCookieGet(String(url || '')); };

var cookie = {
  getCookie: function (url) { return __hostCookieGet(String(url || '')); },
  getKey: function (url, key) {
    var raw = String(__hostCookieGet(String(url || '')) || '');
    var want = String(key === undefined || key === null ? '' : key).trim();
    if (!raw || !want) return '';
    var parts = raw.split(';');
    for (var i = 0; i < parts.length; i++) {
      var piece = parts[i];
      var eq = piece.indexOf('=');
      if (eq < 0) continue;
      if (piece.substring(0, eq).trim() === want) return piece.substring(eq + 1).trim();
    }
    return '';
  },
  setCookie: function (url, value) {
    __hostCookieSet(String(url || ''), String(value || ''));
  },
  removeCookie: function (url) { __hostCookieRemove(String(url || '')); },
  replaceCookie: function (url, value) {
    __hostCookieReplace(String(url || ''), String(value || ''));
  }
};

java.toast = function (msg) { __hostToast(String(msg === undefined || msg === null ? '' : msg)); };
java.longToast = java.toast;
// Legado java.open(type, url, ...) / java.searchBook(key, source):
// source buttons commonly call these to open login or jump to search.
java.open = function (type, url) {
  if (String(type || '').toLowerCase() === 'login') {
    globalThis.__moliReLoginView = true;
  } else if (url) {
    globalThis.__moliOpenUrl = String(url);
  }
};
java.searchBook = function (key, sourceName) {
  globalThis.__moliSearchKey = String(key === undefined || key === null ? '' : key);
  globalThis.__moliSearchSource = String(sourceName === undefined || sourceName === null ? '' : sourceName);
};

// Legado's cache object (CacheManager): memory, disk and file
// entries, each honouring saveTime in seconds (0 = keep forever).
// The host owns expiry, persistence and file isolation; values are
// strings, as in Legado (objects are JSON-stringified by sources).
function __moliCacheCall(op, key, value, saveTime) {
  var raw = __hostCache(JSON.stringify({
    op: op,
    key: key === undefined || key === null ? '' : String(key),
    value: value === undefined || value === null ? '' : String(value),
    saveTime: saveTime === undefined || saveTime === null ? 0 : Number(saveTime) || 0
  }));
  if (typeof raw === 'string' && raw.indexOf(__moliAjaxError) === 0) {
    throw new Error(__moliErrorText(raw));
  }
  return raw === undefined || raw === null ? '' : String(raw);
}
var cache = {
  getFromMemory: function (k) { return __moliCacheCall('getMemory', k); },
  putMemory: function (k, v, saveTime) { return __moliCacheCall('putMemory', k, v, saveTime); },
  removeFromMemory: function (k) { return __moliCacheCall('removeMemory', k); },
  deleteMemory: function (k) { return __moliCacheCall('removeMemory', k); },
  get: function (k) { return __moliCacheCall('get', k); },
  put: function (k, v, saveTime) { return __moliCacheCall('put', k, v, saveTime); },
  remove: function (k) { return __moliCacheCall('remove', k); },
  delete: function (k) { return __moliCacheCall('remove', k); },
  getFile: function (k) { return __moliCacheCall('getFile', k); },
  putFile: function (k, v, saveTime) { return __moliCacheCall('putFile', k, v, saveTime); },
  deleteFile: function (k) { return __moliCacheCall('deleteFile', k); }
};
java.reLoginView = function (deltaUp) {
  globalThis.__moliReLoginView = true;
  globalThis.__moliReLoginDelta = !!deltaUp;
};
// Legado exposes the same callback under both names (reLoginView / reUiView).
java.reUiView = java.reLoginView;
java.upLoginData = function (data) {
  try {
    var plain = {};
    if (data && typeof data === 'object') {
      if (typeof data.toJSON === 'function') plain = data.toJSON();
      else {
        for (var k in data) {
          if (Object.prototype.hasOwnProperty.call(data, k) && typeof data[k] !== 'function') plain[k] = data[k];
        }
      }
    } else if (data !== undefined && data !== null) {
      // Legacy sources pass a Java Map facade (enumerable own props) whose
      // values may live behind get()/entries; fall back to those.
      if (typeof data.get === 'function' && typeof data.keySet === 'function') {
        var ks = data.keySet();
        for (var i = 0; i < ks.length; i++) plain[String(ks[i])] = data.get(ks[i]);
      }
    }
    var existing = {};
    try { existing = JSON.parse(source.getLoginInfo() || '{}') || {}; } catch (e0) { existing = {}; }
    for (var key in plain) {
      if (Object.prototype.hasOwnProperty.call(plain, key)) existing[key] = plain[key];
    }
    source.putLoginInfo(JSON.stringify(existing));
  } catch (e) {}
  globalThis.__moliUpLoginData = true;
};
java.getHeaderMap = function () {
  var raw = {};
  try { raw = JSON.parse(String(__hostGetHeaderMap() || '{}')) || {}; } catch (e) { raw = {}; }
  return __moliMap(raw, function (name, value) {
    try { __hostSetHeader(String(name), String(value)); } catch (e) {}
  });
};
var __moliBrowserPending = '\u0001MOLI_BROWSER_PENDING\u0001';
java.startBrowser = function (url, title) {
  var raw = __hostStartBrowser(JSON.stringify({
    url: url === undefined || url === null ? '' : String(url),
    title: title === undefined || title === null ? '' : String(title),
    awaitResult: false
  }));
  if (typeof raw === 'string' && raw.indexOf(__moliAjaxError) === 0) {
    throw new Error(__moliErrorText(raw));
  }
  return true;
};
java.startBrowserAwait = function (url, title) {
  var raw = __hostStartBrowser(JSON.stringify({
    url: url === undefined || url === null ? '' : String(url),
    title: title === undefined || title === null ? '' : String(title),
    awaitResult: true
  }));
  if (raw === __moliBrowserPending) return __moliSyntheticErrorResponse(url, '');
  if (typeof raw === 'string' && raw.indexOf(__moliAjaxError) === 0) {
    return __moliSyntheticErrorResponse(url, __moliErrorText(raw));
  }
  var r = {};
  try { r = JSON.parse(raw); } catch (e) {}
  if (r && r.__moliPending) return __moliStrResponse(r);
  return __moliStrResponse(r);
};
// Legado java.webView(html, url, js): load html (or url) in the
// built-in WebView, run js in the page, return its result or the
// rendered source as a string. java.webViewGetSource(html, url, js,
// sourceRegex, overrideUrlRegex, delayTime) returns a StrResponse
// and waits for the source/url regexes. Both go through the replay
// bridge: a pending load returns a sentinel the Dart side discards
// before replaying with the real page; failures throw.
var __moliWebViewPending = '\u0001MOLI_WEBVIEW_PENDING\u0001';
function __moliWebViewCall(html, url, js, sourceRegex, overrideUrlRegex, delayTime, cacheFirst) {
  var raw = __hostWebView(JSON.stringify({
    html: html === undefined || html === null ? null : String(html),
    url: url === undefined || url === null ? null : String(url),
    js: js === undefined || js === null ? null : String(js),
    sourceRegex: sourceRegex === undefined || sourceRegex === null ? null : String(sourceRegex),
    overrideUrlRegex: overrideUrlRegex === undefined || overrideUrlRegex === null ? null : String(overrideUrlRegex),
    delayTime: delayTime === undefined || delayTime === null ? null : Number(delayTime) || 0,
    cacheFirst: cacheFirst === undefined || cacheFirst === null ? null : !!cacheFirst
  }));
  if (raw === __moliWebViewPending) return null;
  if (typeof raw === 'string' && raw.indexOf(__moliAjaxError) === 0) {
    throw new Error(__moliErrorText(raw));
  }
  var r = {};
  try { r = JSON.parse(raw); } catch (e) {}
  return r;
}
java.webView = function (html, url, js) {
  var r = __moliWebViewCall(html, url, js, null, null, null);
  if (r === null) return '';
  return r.body === undefined || r.body === null ? '' : String(r.body);
};
java.webViewGetSource = function (html, url, js, sourceRegex, overrideUrlRegex, delayTime) {
  var r = __moliWebViewCall(html, url, js, sourceRegex, overrideUrlRegex, delayTime);
  if (r === null) return __moliSyntheticErrorResponse(url, '');
  return __moliStrResponse(r);
};
java.getVerificationCode = function (imageUrl) {
  var r = __hostVerificationCode(
    imageUrl === undefined || imageUrl === null ? '' : String(imageUrl));
  if (typeof r === 'string' && r.indexOf('\u0001MOLI_AJAX_ERROR\u0001') === 0) {
    throw new Error(r.substring(__moliAjaxError.length));
  }
  return r;
};

// --- File APIs + importScript/cacheFile (批次6 P2) ---
// All paths are relative to this source's isolated app directory;
// the Dart host rejects absolute/traversal paths and caps sizes.
// Downloads ride the ajax replay bridge as hex bodies (type:'hex'),
// so a pending fetch discards this pass exactly like java.ajax.
function __moliFileCall(op, args) {
  var payload = { op: op };
  if (args) for (var k in args) payload[k] = args[k];
  var raw = __hostFile(JSON.stringify(payload));
  var r = {};
  try { r = JSON.parse(raw); } catch (e) {}
  if (!r || r.ok !== true) {
    throw new Error((r && r.error) ? String(r.error) : '书源文件操作失败');
  }
  return r.value;
}
function __moliDownloadHex(url) {
  var r = __moliAjaxCall('get', url, { type: 'hex' }, undefined, undefined);
  if (!r || Number(r.statusCode()) === 0) return null; // pending replay
  return String(r.body() || '');
}
java.getFile = function (path) {
  return __moliFileCall('getFile', { path: String(path || '') });
};
java.readFile = function (path) {
  var hex = __moliFileCall('readFile', { path: String(path || '') });
  return hex === null || hex === undefined ? null : __moliHexToBytes(hex);
};
java.readTxtFile = function (path, charset) {
  return __moliFileCall('readTxtFile', {
    path: String(path || ''),
    charset: charset === undefined || charset === null ? '' : String(charset)
  });
};
java.deleteFile = function (path) {
  return __moliFileCall('deleteFile', { path: String(path || '') }) === true;
};
java.writeFile = function (path, content) {
  var hex;
  if (content instanceof Array) {
    hex = '';
    for (var i = 0; i < content.length; i++) {
      var b = (content[i] & 255).toString(16);
      hex += b.length < 2 ? '0' + b : b;
    }
  } else {
    var bytes = __moliUtf8Encode(content === undefined || content === null ? '' : String(content));
    hex = '';
    for (var j = 0; j < bytes.length; j++) {
      var c = bytes[j].toString(16);
      hex += c.length < 2 ? '0' + c : c;
    }
  }
  return __moliFileCall('writeFile', { path: String(path || ''), hex: hex });
};
java.downloadFile = function (url) {
  var target = String(url || '');
  var hex = __moliDownloadHex(target);
  if (hex === null) return '';
  return __moliFileCall('downloadFile', { url: target, hex: hex });
};
java.cacheFile = function (url, saveTime) {
  var target = String(url || '');
  var key = '__moli_cachefile__' + java.md5Encode(target);
  var cached = cache.get(key);
  if (cached) return cached;
  var r = __moliAjaxCall('get', target, null, undefined, undefined);
  if (!r || Number(r.statusCode()) === 0) return ''; // pending replay
  var body = String(r.body() || '');
  if (body) cache.put(key, body, saveTime === undefined || saveTime === null ? 0 : Number(saveTime) || 0);
  return body;
};
java.importScript = function (path) {
  var target = String(path || '').trim();
  if (!target) throw new Error('importScript 路径为空');
  var code;
  if (/^https?:\/\//i.test(target)) {
    code = java.cacheFile(target);
    if (!code) return null; // pending replay; pass is discarded
  } else {
    code = java.readTxtFile(target);
  }
  if (!code || !String(code).trim()) {
    throw new Error('importScript 脚本为空: ' + target);
  }
  return (0, eval)(String(code));
};
java.unzipFile = function (zipPath) {
  return __moliFileCall('unzipFile', { path: String(zipPath || '') });
};
java.unArchiveFile = java.unzipFile;
java.un7zFile = function () { throw new Error('暂不支持 7z 解压'); };
java.unrarFile = function () { throw new Error('暂不支持 RAR 解压'); };
java.getZipStringContent = function (url, path) {
  var target = String(url || '').trim();
  var entry = String(path || '');
  if (/^https?:\/\//i.test(target)) {
    var hex = __moliDownloadHex(target);
    if (hex === null) return '';
    return __moliFileCall('zipString', { hex: hex, entry: entry });
  }
  if (/^[0-9a-fA-F]{64,}$/.test(target) && target.length % 2 === 0) {
    return __moliFileCall('zipString', { hex: target, entry: entry });
  }
  return __moliFileCall('zipString', { path: target, entry: entry });
};
java.getRarStringContent = function () { throw new Error('暂不支持 RAR 解压'); };
java.get7zStringContent = function () { throw new Error('暂不支持 7z 解压'); };
java.getTxtInFolder = function (path) {
  return __moliFileCall('txtInFolder', { path: String(path || '') });
};
// --- Request-context helpers (批次6 P2 易补) ---
java.initUrl = function () {
  // Legado re-parses the current AnalyzeUrl after JS mutated
  // java.url/headerMap; Moli's url-js is return-value based, so
  // this is a no-op returning the current request URL.
  try { return String(__hostCurrentUrl() || ''); } catch (e) { return ''; }
};
java.getResponse = function () {
  var raw = '';
  try { raw = __hostGetResponse(); } catch (e) {}
  if (!raw) return null;
  var r = {};
  try { r = JSON.parse(raw); } catch (e) { return null; }
  return __moliStrResponse(r);
};
java.reGetBook = function () { globalThis.__moliReGetBook = true; };
java.refreshTocUrl = function () { globalThis.__moliRefreshToc = true; };
java.openUrl = function (url, title) { return java.startBrowser(url, title); };
java.getWebViewUA = function () {
  return 'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 ' +
    '(KHTML, like Gecko) Chrome/124.0.0.0 Mobile Safari/537.36';
};
java.logType = function (type, msg) {
  __moliDebugPush(['[' + String(type || '') + ']', msg]);
};
java.toURL = function (url) {
  try { return String(__hostResolveUrl(String(url || '')) || ''); }
  catch (e) { return String(url || ''); }
};

var source = {
  key: (typeof __moliSourceKey !== 'undefined' ? __moliSourceKey : ''),
  getKey: function () { return (typeof __moliSourceKey !== 'undefined' ? __moliSourceKey : ''); },
  get: function (k) {
    try { return String(__hostSourceGet(String(k === undefined || k === null ? '' : k)) || ''); } catch (e) { return ''; }
  },
  put: function (k, v) {
    var key = String(k === undefined || k === null ? '' : k);
    var val = v === undefined || v === null ? '' : String(v);
    try { __hostSourcePut(key, val); } catch (e) {}
    return val;
  },
  getVariable: function () { return __hostGetVariable(); },
  setVariable: function (v) { __hostSetVariable(v === undefined || v === null ? '' : String(v)); },
  putVariable: function (v) { __hostSetVariable(v === undefined || v === null ? '' : String(v)); },
  refreshExplore: function () { globalThis.__moliRefreshExplore = true; },
  getLoginInfo: function () { return __hostGetLoginInfo() || ''; },
  putLoginInfo: function (info) {
    __hostPutLoginInfo(typeof info === 'string' ? info : JSON.stringify(info || {}));
  },
  removeLoginInfo: function () { __hostPutLoginInfo(''); },
  getLoginHeader: function () {
    var raw = __hostGetLoginHeader();
    return raw ? raw : null;
  },
  putLoginHeader: function (header) {
    if (header === undefined || header === null) {
      __hostPutLoginHeader('');
      return;
    }
    __hostPutLoginHeader(typeof header === 'string' ? header : JSON.stringify(header));
  },
  removeLoginHeader: function () { __hostPutLoginHeader(''); },
  getHeaderMap: function () { return java.getHeaderMap(); },
  getConcurrentRate: function () {
    try { return String(__hostGetConcurrentRate() || ''); } catch (e) { return ''; }
  },
  setConcurrentRate: function (rate) {
    try { __hostSetConcurrentRate(rate === undefined || rate === null ? '' : String(rate)); } catch (e) {}
  },
  refreshJSLib: function () { globalThis.__moliRefreshJsLib = true; },
  getLoginHeaderMap: function () {
    var raw = __hostGetLoginHeader();
    if (!raw) return null;
    var map = null;
    try { map = JSON.parse(raw); } catch (e) { map = null; }
    if (!map || typeof map !== 'object') return null;
    var out = {};
    for (var k in map) out[k] = map[k];
    out.get = function (k) {
      return Object.prototype.hasOwnProperty.call(map, k) ? map[k] : null;
    };
    out.put = function (k, v) { map[k] = v; out[k] = v; };
    out.containsKey = function (k) {
      return Object.prototype.hasOwnProperty.call(map, k);
    };
    return out;
  },
  getLoginInfoMap: function () {
    var raw = __hostGetLoginInfo() || '';
    var map = {};
    try { map = JSON.parse(raw) || {}; } catch (e) { map = {}; }
    // Java Map style access, as Legado login scripts expect,
    // with plain properties alongside for object-style scripts.
    var out = {};
    for (var k in map) out[k] = map[k];
    out.get = function (k) {
      return Object.prototype.hasOwnProperty.call(map, k) ? map[k] : null;
    };
    out.put = function (k, v) { map[k] = v; out[k] = v; };
    out.containsKey = function (k) {
      return Object.prototype.hasOwnProperty.call(map, k);
    };
    return out;
  }
};

// =====================================================================
// Legado Max JS compatibility batch: CryptoJS subset, source.*
// forwarding, extra java.* helpers and a wider Packages whitelist.
// Original implementation against the documented Legado JS API
// semantics; crypto primitives run on the Dart host functions.
// =====================================================================

function __moliLatin1(bytes) {
  var s = '';
  for (var i = 0; i < bytes.length; i++) s += String.fromCharCode(bytes[i] & 255);
  return s;
}
// Byte view of a script value: byte array as-is, WordArray bytes,
// everything else UTF-8 of its string form.
function __moliBytesOf(v) {
  if (v === undefined || v === null) return [];
  if (Array.isArray(v)) {
    var out = [];
    for (var i = 0; i < v.length; i++) out.push(v[i] & 255);
    return out;
  }
  if (typeof v === 'object' && v.__moliWordArray) return __moliWordArrayBytes(v);
  return __moliUtf8Encode(String(v));
}
// Java List flavour on a plain array: size()/get(i)/isEmpty() are
// non-enumerable so JSON, for..in and .length keep working.
function __moliListWrap(arr) {
  if (!Array.isArray(arr)) return arr;
  __moliHide(arr, 'size', function () { return arr.length; });
  __moliHide(arr, 'get', function (i) {
    return i >= 0 && i < arr.length ? arr[i] : null;
  });
  __moliHide(arr, 'isEmpty', function () { return arr.length === 0; });
  return arr;
}
var __moliOrigGetStringList = java.getStringList;
java.getStringList = function (rule, content) {
  return __moliListWrap(__moliOrigGetStringList.apply(java, arguments));
};
var __moliOrigGetElements = java.getElements;
java.getElements = function (rule, content) {
  return __moliListWrap(__moliOrigGetElements.apply(java, arguments));
};

// --- java.toNumChapter: Chinese chapter numeral -> Arabic number.
java.toNumChapter = function (s) {
  if (s === undefined || s === null) return 0;
  var text = String(s);
  var m = /[零〇一二两三四五六七八九十百千万亿廿卅]+/.exec(text);
  if (!m) {
    var d = /\d+/.exec(text);
    return d ? parseInt(d[0], 10) : 0;
  }
  var digits = {
    '零': 0, '〇': 0, '一': 1, '二': 2, '两': 2, '三': 3, '四': 4,
    '五': 5, '六': 6, '七': 7, '八': 8, '九': 9
  };
  var units = { '十': 10, '百': 100, '千': 1000 };
  var big = { '万': 10000, '亿': 100000000 };
  var total = 0, section = 0, number = 0, seen = false;
  var seq = m[0];
  for (var i = 0; i < seq.length; i++) {
    var ch = seq.charAt(i);
    if (Object.prototype.hasOwnProperty.call(digits, ch)) {
      number = digits[ch];
      seen = true;
    } else if (ch === '廿') {
      section += 20;
      seen = true;
    } else if (ch === '卅') {
      section += 30;
      seen = true;
    } else if (Object.prototype.hasOwnProperty.call(units, ch)) {
      section += (number === 0 ? 1 : number) * units[ch];
      number = 0;
      seen = true;
    } else if (Object.prototype.hasOwnProperty.call(big, ch)) {
      section = (section + number) * big[ch];
      total += section;
      section = 0;
      number = 0;
      seen = true;
    }
  }
  return total + section + number;
};

// --- Java-style date pattern formatting (shared by timeFormatUTC
// and java.text.SimpleDateFormat).
function __moliPadNum(n, width) {
  var s = String(Math.abs(n));
  while (s.length < width) s = '0' + s;
  return (n < 0 ? '-' : '') + s;
}
function __moliFormatDatePattern(date, pattern, utc) {
  var p = String(pattern || 'yyyy-MM-dd HH:mm:ss');
  function g(name) { return utc ? date['getUTC' + name]() : date['get' + name](); }
  var weekdays = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'];
  var tokens = [
    ['yyyy', function () { return __moliPadNum(g('FullYear'), 4); }],
    ['yy', function () { return __moliPadNum(g('FullYear') % 100, 2); }],
    ['MM', function () { return __moliPadNum(g('Month') + 1, 2); }],
    ['M', function () { return String(g('Month') + 1); }],
    ['dd', function () { return __moliPadNum(g('Date'), 2); }],
    ['d', function () { return String(g('Date')); }],
    ['HH', function () { return __moliPadNum(g('Hours'), 2); }],
    ['H', function () { return String(g('Hours')); }],
    ['hh', function () { var h = g('Hours') % 12; return __moliPadNum(h === 0 ? 12 : h, 2); }],
    ['h', function () { var h = g('Hours') % 12; return String(h === 0 ? 12 : h); }],
    ['mm', function () { return __moliPadNum(g('Minutes'), 2); }],
    ['m', function () { return String(g('Minutes')); }],
    ['ss', function () { return __moliPadNum(g('Seconds'), 2); }],
    ['s', function () { return String(g('Seconds')); }],
    ['SSS', function () { return __moliPadNum(g('Milliseconds'), 3); }],
    ['EEE', function () { return weekdays[g('Day')]; }],
    ['E', function () { return weekdays[g('Day')]; }],
    ['a', function () { return g('Hours') < 12 ? 'AM' : 'PM'; }]
  ];
  var out = '';
  var i = 0;
  while (i < p.length) {
    var ch = p.charAt(i);
    if (ch === "'") {
      if (p.charAt(i + 1) === "'") { out += "'"; i += 2; continue; }
      var end = p.indexOf("'", i + 1);
      if (end < 0) { out += p.substring(i + 1); break; }
      out += p.substring(i + 1, end);
      i = end + 1;
      continue;
    }
    var matched = false;
    for (var t = 0; t < tokens.length; t++) {
      var tok = tokens[t][0];
      if (p.substr(i, tok.length) === tok) {
        out += tokens[t][1]();
        i += tok.length;
        matched = true;
        break;
      }
    }
    if (!matched) { out += ch; i++; }
  }
  return out;
}
// java.timeFormatUTC(time, format, sh): format epoch millis in the
// fixed UTC offset of `sh` hours (Legado Max semantics).
java.timeFormatUTC = function (time, format, sh) {
  var ms = time instanceof Date ? time.getTime() : Number(time);
  if (!isFinite(ms)) ms = 0;
  if (Math.abs(ms) > 0 && Math.abs(ms) < 100000000000) ms = ms * 1000;
  var offset = Number(sh);
  if (!isFinite(offset)) offset = 0;
  return __moliFormatDatePattern(
    new Date(ms + offset * 3600000),
    format === undefined || format === null ? 'yyyy-MM-dd HH:mm:ss' : String(format),
    true);
};

// --- Cookie helpers.
java.getCookie = function (url, key) {
  if (key !== undefined && key !== null && String(key) !== '') {
    return cookie.getKey(url, key);
  }
  return __hostCookieGet(String(url || ''));
};
var __moliOrigCookieGet = cookie.getCookie;
cookie.getCookie = function (url, key) {
  if (key !== undefined && key !== null && String(key) !== '') {
    return cookie.getKey(url, key);
  }
  return __moliOrigCookieGet(url);
};
cookie.cookieToMap = function (str) {
  var map = __moliMap();
  var raw = str === undefined || str === null ? '' : String(str);
  var parts = raw.split(';');
  for (var i = 0; i < parts.length; i++) {
    var piece = parts[i].trim();
    if (!piece) continue;
    var eq = piece.indexOf('=');
    if (eq < 0) map[piece] = '';
    else map[piece.substring(0, eq).trim()] = piece.substring(eq + 1).trim();
  }
  return map;
};
cookie.mapToCookie = function (map) {
  var pairs = [];
  if (map && typeof map === 'object') {
    for (var k in map) {
      if (Object.prototype.hasOwnProperty.call(map, k) &&
          typeof map[k] !== 'function') {
        pairs.push(k + '=' + String(map[k]));
      }
    }
  }
  return pairs.join('; ');
};
java.cookieToMap = cookie.cookieToMap;
java.mapToCookie = cookie.mapToCookie;

// java.logType(any) logs the value's class name; the legacy
// two-argument form logType(type, msg) keeps working.
java.logType = function (a, b) {
  if (arguments.length >= 2) {
    __moliDebugPush(['[' + String(a || '') + ']', b]);
    return b;
  }
  var name;
  if (a === null) name = 'null';
  else if (a === undefined) name = 'undefined';
  else if (Array.isArray(a)) name = 'Array';
  else if (typeof a === 'object') {
    name = (a.__moliClassName) ||
      (a.constructor && a.constructor.name) || 'Object';
  } else name = typeof a;
  __moliDebugPush(['[' + name + ']', a]);
  return a;
};

// --- Typed cache reads. Values live in the string cache; byte
// arrays are stored base64 (see cache.putByteArray).
cache.getInt = function (k, def) {
  var n = parseInt(cache.get(k), 10);
  return isNaN(n) ? (def === undefined ? 0 : def) : n;
};
cache.getLong = cache.getInt;
cache.getDouble = function (k, def) {
  var n = parseFloat(cache.get(k));
  return isNaN(n) ? (def === undefined ? 0 : def) : n;
};
cache.getFloat = cache.getDouble;
cache.getByteArray = function (k) {
  var v = cache.get(k);
  if (!v) return [];
  if (/^[A-Za-z0-9+/]+={0,2}$/.test(v) && v.length % 4 === 0) {
    var bytes = __moliB64Decode(v);
    if (__moliB64Encode(bytes) === v) return bytes;
  }
  return __moliUtf8Encode(v);
};
cache.putByteArray = function (k, bytes, saveTime) {
  return cache.put(k, __moliB64Encode(__moliBytesOf(bytes)), saveTime);
};
cache.getString = function (k) { return cache.get(k); };

// --- gzip helpers. QuickJS has no synchronous CompressionStream
// (the web API is stream/async even where present), so this is a
// small pure-JS gzip writer (stored DEFLATE blocks, valid gzip any
// inflater accepts) plus a full inflate reader (stored / fixed /
// dynamic Huffman blocks).
var __moliCrcTable = null;
function __moliCrc32(bytes) {
  if (!__moliCrcTable) {
    __moliCrcTable = [];
    for (var n = 0; n < 256; n++) {
      var c = n;
      for (var k = 0; k < 8; k++) c = (c & 1) ? (0xEDB88320 ^ (c >>> 1)) : (c >>> 1);
      __moliCrcTable.push(c >>> 0);
    }
  }
  var crc = 0xFFFFFFFF;
  for (var i = 0; i < bytes.length; i++) {
    crc = __moliCrcTable[(crc ^ bytes[i]) & 255] ^ (crc >>> 8);
  }
  return (crc ^ 0xFFFFFFFF) >>> 0;
}
function __moliGzipStore(bytes) {
  var out = [0x1f, 0x8b, 8, 0, 0, 0, 0, 0, 0, 255];
  var pos = 0;
  do {
    var chunk = Math.min(65535, bytes.length - pos);
    var last = pos + chunk >= bytes.length;
    out.push(last ? 1 : 0, chunk & 255, (chunk >> 8) & 255,
      (~chunk) & 255, ((~chunk) >> 8) & 255);
    for (var i = 0; i < chunk; i++) out.push(bytes[pos + i] & 255);
    pos += chunk;
  } while (pos < bytes.length);
  var crc = __moliCrc32(bytes);
  var size = bytes.length >>> 0;
  out.push(crc & 255, (crc >> 8) & 255, (crc >> 16) & 255, (crc >> 24) & 255);
  out.push(size & 255, (size >> 8) & 255, (size >> 16) & 255, (size >> 24) & 255);
  return out;
}
function __moliInflate(bytes) {
  var bitPos = 0;
  function bits(n) {
    var v = 0;
    for (var i = 0; i < n; i++) {
      var byteIndex = bitPos >> 3;
      var bit = byteIndex < bytes.length
        ? (bytes[byteIndex] >> (bitPos & 7)) & 1 : 0;
      v |= bit << i;
      bitPos++;
    }
    return v;
  }
  function buildHuffman(lengths) {
    var counts = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0];
    var i;
    for (i = 0; i < lengths.length; i++) counts[lengths[i]]++;
    counts[0] = 0;
    var offsets = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0];
    for (i = 1; i < 16; i++) offsets[i] = offsets[i - 1] + counts[i - 1];
    var symbols = [];
    for (i = 0; i < lengths.length; i++) {
      if (lengths[i] !== 0) symbols[offsets[lengths[i]]++] = i;
    }
    return { counts: counts, symbols: symbols };
  }
  function decode(h) {
    var code = 0, first = 0, index = 0;
    for (var len = 1; len < 16; len++) {
      code |= bits(1);
      var count = h.counts[len];
      if (code - first < count) return h.symbols[index + (code - first)];
      index += count;
      first = (first + count) << 1;
      code <<= 1;
    }
    throw new Error('gzip 数据损坏：无效的 Huffman 编码');
  }
  var lengthBase = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31,
    35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258];
  var lengthExtra = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2,
    3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0];
  var distBase = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193,
    257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289,
    16385, 24577];
  var distExtra = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6,
    7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13];
  var out = [];
  var finalBlock = false;
  while (!finalBlock) {
    finalBlock = bits(1) === 1;
    var type = bits(2);
    if (type === 0) {
      bitPos = (bitPos + 7) & ~7;
      var at = bitPos >> 3;
      var len = bytes[at] | (bytes[at + 1] << 8);
      bitPos += 32;
      at = bitPos >> 3;
      for (var s = 0; s < len; s++) out.push(bytes[at + s] & 255);
      bitPos += len * 8;
      continue;
    }
    if (type === 3) throw new Error('gzip 数据损坏：保留的块类型');
    var litLengths, distLengths;
    if (type === 1) {
      litLengths = [];
      var i;
      for (i = 0; i < 288; i++) {
        litLengths.push(i < 144 ? 8 : (i < 256 ? 9 : (i < 280 ? 7 : 8)));
      }
      distLengths = [];
      for (i = 0; i < 32; i++) distLengths.push(5);
    } else {
      var hlit = bits(5) + 257;
      var hdist = bits(5) + 1;
      var hclen = bits(4) + 4;
      var order = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15];
      var codeLengths = [];
      for (var z = 0; z < 19; z++) codeLengths.push(0);
      for (z = 0; z < hclen; z++) codeLengths[order[z]] = bits(3);
      var codeHuffman = buildHuffman(codeLengths);
      var lengths = [];
      while (lengths.length < hlit + hdist) {
        var sym = decode(codeHuffman);
        if (sym < 16) lengths.push(sym);
        else if (sym === 16) {
          var prev = lengths[lengths.length - 1];
          var repeat = 3 + bits(2);
          for (var r = 0; r < repeat; r++) lengths.push(prev);
        } else if (sym === 17) {
          var zeros = 3 + bits(3);
          for (var r2 = 0; r2 < zeros; r2++) lengths.push(0);
        } else {
          var zeros2 = 11 + bits(7);
          for (var r3 = 0; r3 < zeros2; r3++) lengths.push(0);
        }
      }
      litLengths = lengths.slice(0, hlit);
      distLengths = lengths.slice(hlit, hlit + hdist);
    }
    var litHuffman = buildHuffman(litLengths);
    var distHuffman = buildHuffman(distLengths);
    for (;;) {
      var symbol = decode(litHuffman);
      if (symbol < 256) {
        out.push(symbol);
      } else if (symbol === 256) {
        break;
      } else {
        var li = symbol - 257;
        if (li >= lengthBase.length) throw new Error('gzip 数据损坏：长度符号越界');
        var length = lengthBase[li] + bits(lengthExtra[li]);
        var distSymbol = decode(distHuffman);
        if (distSymbol >= distBase.length) throw new Error('gzip 数据损坏：距离符号越界');
        var distance = distBase[distSymbol] + bits(distExtra[distSymbol]);
        if (distance > out.length) throw new Error('gzip 数据损坏：回溯距离越界');
        var start = out.length - distance;
        for (var c = 0; c < length; c++) out.push(out[start + c]);
      }
    }
  }
  return out;
}
function __moliGunzip(bytes) {
  if (bytes.length >= 2 && bytes[0] === 0x1f && bytes[1] === 0x8b) {
    if (bytes.length < 18) throw new Error('gzip 数据不完整');
    var flags = bytes[3];
    var pos = 10;
    if (flags & 4) { // FEXTRA
      var xlen = bytes[pos] | (bytes[pos + 1] << 8);
      pos += 2 + xlen;
    }
    if (flags & 8) { while (pos < bytes.length && bytes[pos] !== 0) pos++; pos++; }
    if (flags & 16) { while (pos < bytes.length && bytes[pos] !== 0) pos++; pos++; }
    if (flags & 2) pos += 2; // FHCRC
    return __moliInflate(bytes.slice(pos));
  }
  if (bytes.length >= 2 && (bytes[0] & 15) === 8) {
    // zlib wrapper: 2-byte header, then raw deflate.
    return __moliInflate(bytes.slice(2));
  }
  return __moliInflate(bytes);
}
java.gzipUtf8ToBase64 = function (str) {
  var bytes = __moliUtf8Encode(str === undefined || str === null ? '' : String(str));
  return __moliB64Encode(__moliGzipStore(bytes));
};
java.decompressBase64ToUtf8 = function (b64) {
  var bytes = __moliB64Decode(String(b64 === undefined || b64 === null ? '' : b64));
  return __moliUtf8Decode(__moliGunzip(bytes));
};

// --- java.createSign (Hutool Sign): RSA signing via the host.
java.createSign = function (algorithm) {
  var alg = String(algorithm || 'SHA256WithRSA');
  var priv = '';
  var pub = '';
  var self = {
    setPrivateKey: function (k) {
      priv = Array.isArray(k) ? __moliB64Encode(k) : String(k || '');
      return self;
    },
    setPublicKey: function (k) {
      pub = Array.isArray(k) ? __moliB64Encode(k) : String(k || '');
      return self;
    },
    getPrivateKey: function () { return priv; },
    getPublicKey: function () { return pub; },
    sign: function (data) {
      // The host signs the UTF-8 bytes of a message string; byte
      // input is decoded as UTF-8 first (exact for text payloads).
      var message = Array.isArray(data)
        ? __moliDecodeBytes(data, 'UTF-8')
        : String(data === undefined || data === null ? '' : data);
      return __moliB64Decode(String(__hostRsaSign(priv, message, alg)));
    },
    signHex: function (data) { return __moliBytesToHex(self.sign(data)); },
    signBase64: function (data) { return __moliB64Encode(self.sign(data)); }
  };
  return self;
};

// --- Triple DES (DESede) on top of the host single-DES primitive:
// EDE per block, CBC/CFB/OFB/CTR chaining and PKCS padding here.
// The host key is a UTF-8 string, so key bytes above 0x7F cannot
// be carried exactly (ASCII keys, the common case, are exact).
function __moliDesEcb(keyString, encrypt, bytes) {
  var hex = String(__hostSymmetricCrypto(
    'DES/ECB/NoPadding', keyString, encrypt, 'hex',
    __moliBytesToHex(bytes), ''));
  return __moliHexToBytes(hex);
}
function __moliTripleDes(mode, padding, encrypt, keyBytes, ivBytes, data) {
  var key = keyBytes.slice();
  if (key.length >= 24) key = key.slice(0, 24);
  else if (key.length === 16) key = key.concat(key.slice(0, 8));
  else if (key.length === 8) key = key.concat(key).concat(key);
  else while (key.length < 24) key.push(0);
  var k1 = __moliLatin1(key.slice(0, 8));
  var k2 = __moliLatin1(key.slice(8, 16));
  var k3 = __moliLatin1(key.slice(16, 24));
  function encryptBlock(block) {
    return __moliDesEcb(k3, true, __moliDesEcb(k2, false, __moliDesEcb(k1, true, block)));
  }
  function decryptBlock(block) {
    return __moliDesEcb(k1, false, __moliDesEcb(k2, true, __moliDesEcb(k3, false, block)));
  }
  var iv = (ivBytes || []).slice(0, 8);
  while (iv.length < 8) iv.push(0);
  var input = data.slice();
  var pad = String(padding || 'PKCS5PADDING').toUpperCase();
  var streamMode = mode === 'CFB' || mode === 'OFB' || mode === 'CTR';
  if (encrypt && pad !== 'NOPADDING') {
    var padLen = 8 - (input.length % 8);
    for (var i = 0; i < padLen; i++) input.push(padLen);
  }
  if (!streamMode && input.length % 8 !== 0) {
    throw new Error('TripleDES 输入长度不是 8 的倍数');
  }
  var out = [];
  var prev = iv.slice();
  var offset;
  if (mode === 'ECB') {
    for (offset = 0; offset < input.length; offset += 8) {
      var block = input.slice(offset, offset + 8);
      out = out.concat(encrypt ? encryptBlock(block) : decryptBlock(block));
    }
  } else if (mode === 'CBC') {
    for (offset = 0; offset < input.length; offset += 8) {
      var chunk = input.slice(offset, offset + 8);
      var j;
      if (encrypt) {
        var xored = [];
        for (j = 0; j < 8; j++) xored.push(chunk[j] ^ prev[j]);
        var cipher = encryptBlock(xored);
        out = out.concat(cipher);
        prev = cipher;
      } else {
        var plain = decryptBlock(chunk);
        for (j = 0; j < 8; j++) out.push(plain[j] ^ prev[j]);
        prev = chunk;
      }
    }
  } else if (streamMode) {
    var register = iv.slice();
    for (offset = 0; offset < input.length; offset += 8) {
      var seg = input.slice(offset, offset + 8);
      var stream = encryptBlock(register);
      var produced = [];
      for (var s = 0; s < seg.length; s++) produced.push(seg[s] ^ stream[s]);
      out = out.concat(produced);
      if (mode === 'CTR') {
        register = register.slice();
        for (var c = 7; c >= 0; c--) {
          register[c] = (register[c] + 1) & 255;
          if (register[c] !== 0) break;
        }
      } else {
        var feedback = mode === 'CFB'
          ? (encrypt ? produced : seg)
          : stream.slice(0, seg.length);
        register = register.slice(seg.length).concat(feedback);
        while (register.length < 8) register.push(0);
      }
    }
  } else {
    throw new Error('TripleDES 不支持的模式: ' + mode);
  }
  if (!encrypt && pad !== 'NOPADDING') {
    if (!out.length) throw new Error('TripleDES 密文为空');
    var strip = out[out.length - 1];
    if (strip < 1 || strip > 8 || strip > out.length) {
      throw new Error('TripleDES 填充无效');
    }
    for (var v = out.length - strip; v < out.length; v++) {
      if (out[v] !== strip) throw new Error('TripleDES 填充无效');
    }
    out = out.slice(0, out.length - strip);
  }
  return out;
}

// --- java.createSymmetricCrypto, widened: byte-array key/IV,
// encrypt/decrypt byte forms and DESede transformations. String
// keys keep the previous host behaviour (UTF-8 key bytes).
java.createSymmetricCrypto = function (transformation, key, ivArg) {
  var t = String(transformation || 'AES/ECB/PKCS5Padding');
  var parts = t.toUpperCase().split('/');
  var alg = parts[0] || 'AES';
  var mode = parts.length > 1 && parts[1] ? parts[1] : 'ECB';
  var padding = parts.length > 2 && parts[2] ? parts[2] : 'PKCS5PADDING';
  var isTriple = alg === 'DESEDE' || alg === 'TRIPLEDES' || alg === '3DES';
  var keyBytes = __moliBytesOf(key);
  var keyString = (key === undefined || key === null)
    ? ''
    : (typeof key === 'string' ? key : __moliLatin1(keyBytes));
  var iv = ivArg === undefined || ivArg === null ? '' : ivArg;
  function ivBytes() {
    if (iv === '' || iv === undefined || iv === null) return [];
    return __moliBytesOf(iv);
  }
  function run(encrypt, inputBytes) {
    if (isTriple) {
      return __moliTripleDes(mode, padding, encrypt, keyBytes, ivBytes(), inputBytes);
    }
    var ivHex = ivBytes().length ? __moliBytesToHex(ivBytes()) : '';
    var hex = String(__hostSymmetricCrypto(
      t, keyString, encrypt, 'hex', __moliBytesToHex(inputBytes), ivHex));
    return __moliHexToBytes(hex);
  }
  function cipherBytes(data) {
    if (Array.isArray(data) || (data && data.__moliWordArray)) {
      return __moliBytesOf(data);
    }
    return __moliB64Decode(String(data === undefined || data === null ? '' : data));
  }
  var self = {
    setIv: function (v) { iv = v === undefined || v === null ? '' : v; return self; },
    getIv: function () { return iv; },
    encrypt: function (data) { return run(true, __moliBytesOf(data)); },
    decrypt: function (data) { return run(false, cipherBytes(data)); },
    decryptStr: function (data) {
      return __moliDecodeBytes(run(false, cipherBytes(data)), 'UTF-8');
    },
    encryptHex: function (s) {
      try { return __moliBytesToHex(run(true, __moliBytesOf(s))); }
      catch (e) { return ''; }
    },
    decryptHex: function (s) {
      try {
        return __moliDecodeBytes(
          run(false, __moliHexToBytes(String(s || ''))), 'UTF-8');
      } catch (e) { return ''; }
    },
    encryptBase64: function (s) {
      try { return __moliB64Encode(run(true, __moliBytesOf(s))); }
      catch (e) { return ''; }
    },
    decryptBase64: function (s) {
      try {
        return __moliDecodeBytes(
          run(false, __moliB64Decode(String(s || ''))), 'UTF-8');
      } catch (e) { return ''; }
    }
  };
  return self;
};

// --- Legacy aes/des helper family: (data, key, iv, transformation).
// The swapped (data, key, transformation, iv) spelling is detected
// by the '/' in the transformation and accepted too.
function __moliLegacyCipher(algName, encrypt, data, key, iv, transformation) {
  if (typeof iv === 'string' && iv.indexOf('/') >= 0) {
    var swap = transformation;
    transformation = iv;
    iv = swap;
  }
  var trans = transformation
    ? String(transformation)
    : algName + '/' + (iv ? 'CBC' : 'ECB') + '/PKCS5Padding';
  var cipher = java.createSymmetricCrypto(trans, key, iv);
  return encrypt ? cipher.encryptBase64(data) : cipher.decryptBase64(data);
}
java.aesEncodeToBase64String = function (data, key, iv, transformation) {
  return __moliLegacyCipher('AES', true, data, key, iv, transformation);
};
java.aesDecodeToString = function (data, key, iv, transformation) {
  return __moliLegacyCipher('AES', false, data, key, iv, transformation);
};
java.desEncodeToBase64String = function (data, key, iv, transformation) {
  return __moliLegacyCipher('DES', true, data, key, iv, transformation);
};
java.desDecodeToString = function (data, key, iv, transformation) {
  return __moliLegacyCipher('DES', false, data, key, iv, transformation);
};
java.tripleDESEncodeToBase64String = function (data, key, iv, transformation) {
  return __moliLegacyCipher('DESede', true, data, key, iv, transformation);
};
java.tripleDESDecodeToString = function (data, key, iv, transformation) {
  return __moliLegacyCipher('DESede', false, data, key, iv, transformation);
};

// --- java.toURL(url, base): URL object (JS URL field names plus
// Java getX() accessors); String()/concatenation yield the href.
function __moliNormalizePath(path) {
  var suffix = '';
  var cut = path.search(/[?#]/);
  if (cut >= 0) {
    suffix = path.substring(cut);
    path = path.substring(0, cut);
  }
  var absolute = path.charAt(0) === '/';
  var trailing = /\/$/.test(path) || /\/\.$/.test(path) || /\/\.\.$/.test(path);
  var segments = path.split('/');
  var out = [];
  for (var i = 0; i < segments.length; i++) {
    var seg = segments[i];
    if (seg === '' || seg === '.') continue;
    if (seg === '..') { out.pop(); continue; }
    out.push(seg);
  }
  var result = (absolute ? '/' : '') + out.join('/');
  if (trailing && result.charAt(result.length - 1) !== '/') result += '/';
  if (result === '' && absolute) result = '/';
  return result + suffix;
}
function __moliParseUrlParts(href) {
  var m = /^(([^:/?#]+):)?(\/\/([^/?#]*))?([^?#]*)(\?([^#]*))?(#([\s\S]*))?$/
    .exec(href) || [];
  var protocol = m[2] ? m[2].toLowerCase() + ':' : '';
  var authority = m[4] || '';
  var host = authority;
  var at = authority.lastIndexOf('@');
  if (at >= 0) host = authority.substring(at + 1);
  var hostname = host;
  var port = '';
  if (host.charAt(0) === '[') {
    var close = host.indexOf(']');
    hostname = close >= 0 ? host.substring(0, close + 1) : host;
    if (close >= 0 && host.charAt(close + 1) === ':') port = host.substring(close + 2);
  } else {
    var colon = host.lastIndexOf(':');
    if (colon >= 0) {
      hostname = host.substring(0, colon);
      port = host.substring(colon + 1);
    }
  }
  var pathname = m[5] || '';
  if (authority && pathname === '') pathname = '/';
  return {
    protocol: protocol,
    authority: authority,
    host: host,
    hostname: hostname,
    port: port,
    pathname: pathname,
    search: m[6] || '',
    hash: m[8] || '',
    origin: authority ? protocol + '//' + host : protocol
  };
}
function __moliResolveUrlText(url, base) {
  var text = String(url === undefined || url === null ? '' : url).trim();
  if (/^[a-zA-Z][a-zA-Z0-9+.-]*:/.test(text)) return text;
  if (base !== undefined && base !== null && String(base) !== '') {
    var baseText = String(base).trim();
    var parts = __moliParseUrlParts(baseText);
    if (text.indexOf('//') === 0) return (parts.protocol || 'https:') + text;
    if (text.charAt(0) === '/') return parts.origin + __moliNormalizePath(text);
    if (text.charAt(0) === '?') return parts.origin + parts.pathname + text;
    if (text.charAt(0) === '#') {
      return parts.origin + parts.pathname + parts.search + text;
    }
    if (text === '') return baseText;
    var dir = parts.pathname.replace(/[^/]*$/, '');
    return parts.origin + __moliNormalizePath(dir + text);
  }
  try {
    var resolved = String(__hostResolveUrl(text) || '');
    if (resolved) return resolved;
  } catch (e) {}
  return text;
}
java.toURL = function (url, base) {
  var href = __moliResolveUrlText(url, base);
  var parts = __moliParseUrlParts(href);
  var pairs = [];
  if (parts.search.length > 1) {
    var chunks = parts.search.substring(1).split('&');
    for (var i = 0; i < chunks.length; i++) {
      if (!chunks[i]) continue;
      var eq = chunks[i].indexOf('=');
      var name = eq < 0 ? chunks[i] : chunks[i].substring(0, eq);
      var value = eq < 0 ? '' : chunks[i].substring(eq + 1);
      try { name = decodeURIComponent(name.replace(/\+/g, ' ')); } catch (e) {}
      try { value = decodeURIComponent(value.replace(/\+/g, ' ')); } catch (e) {}
      pairs.push([name, value]);
    }
  }
  var obj = {
    href: href,
    protocol: parts.protocol,
    host: parts.host,
    hostname: parts.hostname,
    port: parts.port,
    pathname: parts.pathname,
    search: parts.search,
    hash: parts.hash,
    origin: parts.origin,
    searchParams: {
      get: function (name) {
        for (var i = 0; i < pairs.length; i++) {
          if (pairs[i][0] === String(name)) return pairs[i][1];
        }
        return null;
      },
      getAll: function (name) {
        var out = [];
        for (var i = 0; i < pairs.length; i++) {
          if (pairs[i][0] === String(name)) out.push(pairs[i][1]);
        }
        return out;
      },
      has: function (name) {
        for (var i = 0; i < pairs.length; i++) {
          if (pairs[i][0] === String(name)) return true;
        }
        return false;
      },
      toString: function () { return parts.search.replace(/^\?/, ''); }
    },
    getProtocol: function () { return parts.protocol.replace(/:$/, ''); },
    getHost: function () { return parts.hostname; },
    getPort: function () { return parts.port === '' ? -1 : Number(parts.port); },
    getPath: function () { return parts.pathname; },
    getQuery: function () {
      return parts.search ? parts.search.substring(1) : null;
    },
    getRef: function () { return parts.hash ? parts.hash.substring(1) : null; },
    getAuthority: function () { return parts.authority; },
    toString: function () { return href; },
    valueOf: function () { return href; },
    toJSON: function () { return href; }
  };
  return obj;
};

// --- Source accessors + jsLib resources.
java.getSource = function () { return source; };
java.getTag = function () { return source.getTag(); };
java.getJsLibResource = function (name) {
  var resources = globalThis.__moliJsLibResources;
  if (resources && typeof resources === 'object' &&
      Object.prototype.hasOwnProperty.call(resources, String(name))) {
    return resources[String(name)];
  }
  return null;
};

// java.webView(html, url, js, cacheFirst, delayTime): the five
// argument Legado Max form; delayTime reaches the host bridge.
java.webView = function (html, url, js, cacheFirst, delayTime) {
  if (typeof cacheFirst === 'number' && delayTime === undefined) {
    delayTime = cacheFirst;
    cacheFirst = null;
  }
  var r = __moliWebViewCall(html, url, js, null, null,
    delayTime === undefined ? null : delayTime, cacheFirst);
  if (r === null) return '';
  return r.body === undefined || r.body === null ? '' : String(r.body);
};

// java.upLoginData(null) resets the stored login info.
var __moliOrigUpLoginData = java.upLoginData;
java.upLoginData = function (data) {
  if (data === null) {
    try { source.putLoginInfo(''); } catch (e) {}
    globalThis.__moliUpLoginData = true;
    return;
  }
  return __moliOrigUpLoginData(data);
};

// --- CryptoJS subset (built-in library for Legado Max sources).
// Digests/HMAC run on the host; AES/DES run on the host symmetric
// cipher, TripleDES on the EDE construction above. A string key is
// the raw key text (UTF-8 bytes), matching Java-style Legado usage;
// CryptoJS's passphrase EVP KDF / OpenSSL Salted__ format is not
// emulated. WordArray keys go through a Latin-1 string because the
// host cipher takes a UTF-8 string key: key bytes below 0x80 (the
// usual Utf8.parse of an ASCII key) are exact, higher bytes are not.
function __moliWordArray(words, sigBytes) {
  this.words = words || [];
  this.sigBytes = sigBytes === undefined ? this.words.length * 4 : sigBytes;
  this.__moliWordArray = true;
}
__moliWordArray.prototype.toString = function (enc) {
  return (enc || CryptoJS.enc.Hex).stringify(this);
};
__moliWordArray.prototype.concat = function (other) {
  var bytes = __moliWordArrayBytes(this).concat(__moliWordArrayBytes(other));
  var merged = __moliWordArrayFromBytes(bytes);
  this.words = merged.words;
  this.sigBytes = merged.sigBytes;
  return this;
};
__moliWordArray.prototype.clamp = function () {
  var bytes = __moliWordArrayBytes(this);
  var clamped = __moliWordArrayFromBytes(bytes);
  this.words = clamped.words;
  this.sigBytes = clamped.sigBytes;
  return this;
};
__moliWordArray.create = function (words, sigBytes) {
  return new __moliWordArray(words, sigBytes);
};
__moliWordArray.random = function (nBytes) {
  var count = Math.max(0, Number(nBytes) || 0);
  var bytes = [];
  var i;
  try {
    if (typeof crypto !== 'undefined' && crypto &&
        typeof crypto.getRandomValues === 'function') {
      var buf = new Uint8Array(count);
      crypto.getRandomValues(buf);
      for (i = 0; i < count; i++) bytes.push(buf[i]);
      return __moliWordArrayFromBytes(bytes);
    }
  } catch (e) {}
  // No host CSPRNG in QuickJS: Math.random fallback (not secure).
  for (i = 0; i < count; i++) bytes.push(Math.floor(Math.random() * 256));
  return __moliWordArrayFromBytes(bytes);
};
function __moliWordArrayFromBytes(bytes) {
  var words = [];
  for (var i = 0; i < bytes.length; i++) {
    var w = i >> 2;
    if (words[w] === undefined) words[w] = 0;
    words[w] |= (bytes[i] & 255) << (24 - (i % 4) * 8);
  }
  for (var j = 0; j < words.length; j++) words[j] = words[j] | 0;
  return new __moliWordArray(words, bytes.length);
}
function __moliWordArrayBytes(wa) {
  var out = [];
  var words = wa.words || [];
  var count = wa.sigBytes === undefined ? words.length * 4 : wa.sigBytes;
  for (var i = 0; i < count; i++) {
    var word = words[i >> 2] || 0;
    out.push((word >>> (24 - (i % 4) * 8)) & 255);
  }
  return out;
}
function __moliIsValidUtf8(bytes) {
  var i = 0;
  while (i < bytes.length) {
    var c = bytes[i];
    if (c < 0x80) { i++; continue; }
    var need = c >= 0xF0 ? 3 : (c >= 0xE0 ? 2 : (c >= 0xC0 ? 1 : -1));
    if (need < 0 || i + need >= bytes.length + 1) return false;
    for (var j = 1; j <= need; j++) {
      if ((bytes[i + j] & 0xC0) !== 0x80) return false;
    }
    i += need + 1;
  }
  return true;
}
var CryptoJS = {
  lib: { WordArray: __moliWordArray },
  enc: {
    Hex: {
      stringify: function (wa) { return __moliBytesToHex(__moliWordArrayBytes(wa)); },
      parse: function (str) {
        return __moliWordArrayFromBytes(__moliHexToBytes(String(str || '')));
      }
    },
    Base64: {
      stringify: function (wa) { return __moliB64Encode(__moliWordArrayBytes(wa)); },
      parse: function (str) {
        return __moliWordArrayFromBytes(__moliB64Decode(String(str || '')));
      }
    },
    Base64url: {
      stringify: function (wa) {
        return __moliB64Encode(__moliWordArrayBytes(wa))
          .replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
      },
      parse: function (str) {
        return __moliWordArrayFromBytes(__moliB64Decode(String(str || '')));
      }
    },
    Utf8: {
      stringify: function (wa) {
        var bytes = __moliWordArrayBytes(wa);
        if (!__moliIsValidUtf8(bytes)) throw new Error('Malformed UTF-8 data');
        return __moliUtf8Decode(bytes);
      },
      parse: function (str) {
        return __moliWordArrayFromBytes(
          __moliUtf8Encode(str === undefined || str === null ? '' : String(str)));
      }
    },
    Latin1: {
      stringify: function (wa) { return __moliLatin1(__moliWordArrayBytes(wa)); },
      parse: function (str) {
        var text = str === undefined || str === null ? '' : String(str);
        var bytes = [];
        for (var i = 0; i < text.length; i++) bytes.push(text.charCodeAt(i) & 255);
        return __moliWordArrayFromBytes(bytes);
      }
    }
  },
  mode: {
    ECB: { __moliMode: 'ECB' },
    CBC: { __moliMode: 'CBC' },
    CFB: { __moliMode: 'CFB' },
    OFB: { __moliMode: 'OFB' },
    CTR: { __moliMode: 'CTR' }
  },
  pad: {
    Pkcs7: { __moliPad: 'PKCS5PADDING' },
    NoPadding: { __moliPad: 'NOPADDING' },
    ZeroPadding: { __moliPad: 'ZEROPADDING' }
  },
  format: {
    OpenSSL: {
      stringify: function (params) {
        return CryptoJS.enc.Base64.stringify(params.ciphertext);
      },
      parse: function (str) {
        return { ciphertext: CryptoJS.enc.Base64.parse(String(str || '')) };
      }
    },
    Hex: {
      stringify: function (params) {
        return CryptoJS.enc.Hex.stringify(params.ciphertext);
      },
      parse: function (str) {
        return { ciphertext: CryptoJS.enc.Hex.parse(String(str || '')) };
      }
    }
  }
};
function __moliCryptoDigest(alg) {
  return function (message) {
    var bytes = __moliBytesOf(message);
    var hex;
    if (alg === 'MD5' && typeof __hostDigest !== 'function') {
      hex = String(__hostMd5Hex(__moliBytesToHex(bytes)));
    } else {
      hex = __moliDigestCall('hex', alg, bytes);
    }
    return __moliWordArrayFromBytes(__moliHexToBytes(hex));
  };
}
function __moliCryptoHmac(alg) {
  return function (message, key) {
    var hex = String(__hostHmacHex(alg,
      __moliBytesToHex(__moliBytesOf(message)),
      __moliBytesToHex(__moliBytesOf(key))));
    return __moliWordArrayFromBytes(__moliHexToBytes(hex));
  };
}
CryptoJS.MD5 = __moliCryptoDigest('MD5');
CryptoJS.SHA1 = __moliCryptoDigest('SHA1');
CryptoJS.SHA224 = __moliCryptoDigest('SHA224');
CryptoJS.SHA256 = __moliCryptoDigest('SHA256');
CryptoJS.SHA384 = __moliCryptoDigest('SHA384');
CryptoJS.SHA512 = __moliCryptoDigest('SHA512');
CryptoJS.HmacMD5 = __moliCryptoHmac('HmacMD5');
CryptoJS.HmacSHA1 = __moliCryptoHmac('HmacSHA1');
CryptoJS.HmacSHA224 = __moliCryptoHmac('HmacSHA224');
CryptoJS.HmacSHA256 = __moliCryptoHmac('HmacSHA256');
CryptoJS.HmacSHA384 = __moliCryptoHmac('HmacSHA384');
CryptoJS.HmacSHA512 = __moliCryptoHmac('HmacSHA512');
function __moliCryptoCipher(algName) {
  var blockSize = algName === 'AES' ? 16 : 8;
  function parseOptions(options) {
    options = options || {};
    var mode = 'CBC';
    if (options.mode) {
      mode = typeof options.mode === 'string'
        ? options.mode.toUpperCase()
        : (options.mode.__moliMode || 'CBC');
    }
    var padding = 'PKCS5PADDING';
    if (options.padding) {
      padding = typeof options.padding === 'string'
        ? options.padding.toUpperCase().replace('PKCS7', 'PKCS5')
        : (options.padding.__moliPad || 'PKCS5PADDING');
    }
    var ivBytes = options.iv === undefined || options.iv === null
      ? [] : __moliBytesOf(options.iv);
    return { mode: mode, padding: padding, ivBytes: ivBytes, raw: options };
  }
  function run(encrypt, inputBytes, key, opts) {
    var data = inputBytes.slice();
    var hostPadding = opts.padding;
    if (opts.padding === 'ZEROPADDING') {
      hostPadding = 'NOPADDING';
      if (encrypt) {
        var rem = data.length % blockSize;
        if (rem !== 0) {
          for (var i = rem; i < blockSize; i++) data.push(0);
        }
      }
    }
    var iv = opts.ivBytes.slice();
    if (opts.mode !== 'ECB') {
      if (iv.length > blockSize) iv = iv.slice(0, blockSize);
      while (iv.length < blockSize) iv.push(0);
    }
    var trans = algName + '/' + opts.mode + '/' + hostPadding;
    var cipher = java.createSymmetricCrypto(trans, key, iv);
    var out = encrypt ? cipher.encrypt(data) : cipher.decrypt(data);
    if (!encrypt && opts.padding === 'ZEROPADDING') {
      while (out.length && out[out.length - 1] === 0) out.pop();
    }
    return out;
  }
  return {
    encrypt: function (message, key, options) {
      var opts = parseOptions(options);
      var cipherBytes = run(true, __moliBytesOf(message), key, opts);
      var params = {
        ciphertext: __moliWordArrayFromBytes(cipherBytes),
        key: __moliWordArrayFromBytes(__moliBytesOf(key)),
        iv: __moliWordArrayFromBytes(opts.ivBytes),
        algorithm: algName,
        mode: opts.raw.mode,
        padding: opts.raw.padding,
        toString: function (format) {
          if (format && typeof format.stringify === 'function') {
            return format.stringify(params);
          }
          return CryptoJS.enc.Base64.stringify(params.ciphertext);
        }
      };
      return params;
    },
    decrypt: function (ciphertext, key, options) {
      var opts = parseOptions(options);
      var cipherBytes;
      if (typeof ciphertext === 'string') {
        var text = ciphertext.replace(/\s+/g, '');
        if (text.indexOf('U2FsdGVkX1') === 0) {
          throw new Error(
            'CryptoJS passphrase (OpenSSL Salted__) 密文不受支持，请使用 WordArray 密钥');
        }
        cipherBytes = __moliB64Decode(text);
      } else if (ciphertext && ciphertext.ciphertext) {
        cipherBytes = __moliWordArrayBytes(ciphertext.ciphertext);
      } else {
        cipherBytes = __moliBytesOf(ciphertext);
      }
      var plain = run(false, cipherBytes, key, opts);
      return __moliWordArrayFromBytes(plain);
    }
  };
}
CryptoJS.AES = __moliCryptoCipher('AES');
CryptoJS.DES = __moliCryptoCipher('DES');
CryptoJS.TripleDES = __moliCryptoCipher('DESede');

// --- Packages whitelist expansion (safe subset only: no File,
// Runtime, reflection or network classes).
function __moliRegClass(pkg, name, cls) {
  pkg[name] = cls;
  if (!pkg.__classes) pkg.__classes = {};
  pkg.__classes[name] = cls;
  try { cls.__moliClassName = name; } catch (e) {}
  return cls;
}
var __moliLong = {
  MAX_VALUE: 9223372036854775807,
  MIN_VALUE: -9223372036854775808,
  parseLong: function (s, radix) { return parseInt(s, radix || 10); },
  valueOf: function (v) { return Number(v); },
  toString: function (n, radix) { return Number(n).toString(radix || 10); },
  toHexString: function (n) { return new __moliJavaString((Number(n) >>> 0).toString(16)); }
};
var __moliDouble = {
  MAX_VALUE: 1.7976931348623157e308,
  MIN_VALUE: 4.9e-324,
  NaN: NaN,
  POSITIVE_INFINITY: Infinity,
  NEGATIVE_INFINITY: -Infinity,
  parseDouble: function (s) { return parseFloat(s); },
  valueOf: function (v) { return Number(v); },
  isNaN: function (v) { return isNaN(Number(v)); },
  toString: function (v) { return String(Number(v)); }
};
var __moliBoolean = {
  TRUE: true,
  FALSE: false,
  parseBoolean: function (s) { return String(s).toLowerCase() === 'true'; },
  valueOf: function (v) {
    return typeof v === 'string' ? String(v).toLowerCase() === 'true' : !!v;
  },
  toString: function (v) { return v ? 'true' : 'false'; }
};
__moliRegClass(Packages.java.lang, 'Long', __moliLong);
__moliRegClass(Packages.java.lang, 'Double', __moliDouble);
__moliRegClass(Packages.java.lang, 'Boolean', __moliBoolean);
__moliRegClass(Packages.java.lang, 'Math', Math);

function __moliIterator(items) {
  var index = 0;
  return {
    hasNext: function () { return index < items.length; },
    next: function () {
      if (index >= items.length) throw new Error('NoSuchElementException');
      return items[index++];
    },
    remove: function () {}
  };
}
function __moliCollectionItems(coll) {
  if (!coll) return [];
  if (Array.isArray(coll)) return coll.slice();
  if (typeof coll.toArray === 'function') return coll.toArray();
  if (typeof coll.size === 'function' && typeof coll.get === 'function') {
    var out = [];
    for (var i = 0; i < coll.size(); i++) out.push(coll.get(i));
    return out;
  }
  return [];
}
function __moliDefaultCompare(a, b) {
  if (typeof a === 'number' && typeof b === 'number') return a - b;
  var sa = String(a), sb = String(b);
  return sa < sb ? -1 : (sa > sb ? 1 : 0);
}
function __moliArrayList(init) {
  var list = __moliCollectionItems(init);
  __moliHide(list, 'add', function (v) { list.push(v); return true; });
  __moliHide(list, 'addAll', function (coll) {
    var items = __moliCollectionItems(coll);
    for (var i = 0; i < items.length; i++) list.push(items[i]);
    return items.length > 0;
  });
  __moliHide(list, 'get', function (i) {
    return i >= 0 && i < list.length ? list[i] : null;
  });
  __moliHide(list, 'set', function (i, v) {
    var old = list[i];
    list[i] = v;
    return old === undefined ? null : old;
  });
  __moliHide(list, 'remove', function (arg) {
    if (typeof arg === 'number') {
      if (arg < 0 || arg >= list.length) return null;
      return list.splice(arg, 1)[0];
    }
    var at = list.indexOf(arg);
    if (at < 0) return false;
    list.splice(at, 1);
    return true;
  });
  __moliHide(list, 'size', function () { return list.length; });
  __moliHide(list, 'isEmpty', function () { return list.length === 0; });
  __moliHide(list, 'contains', function (v) { return list.indexOf(v) >= 0; });
  __moliHide(list, 'clear', function () { list.length = 0; });
  __moliHide(list, 'toArray', function () { return list.slice(); });
  __moliHide(list, 'iterator', function () { return __moliIterator(list.slice()); });
  __moliHide(list, 'subList', function (from, to) {
    return __moliArrayList(list.slice(from, to));
  });
  __moliHide(list, 'sortList', function (comparator) {
    list.sort(typeof comparator === 'function' ? comparator : __moliDefaultCompare);
  });
  return list;
}
function __moliLinkedList(init) {
  var list = __moliArrayList(init);
  __moliHide(list, 'addFirst', function (v) { list.unshift(v); });
  __moliHide(list, 'addLast', function (v) { list.push(v); });
  __moliHide(list, 'getFirst', function () { return list.length ? list[0] : null; });
  __moliHide(list, 'getLast', function () {
    return list.length ? list[list.length - 1] : null;
  });
  __moliHide(list, 'removeFirst', function () {
    return list.length ? list.shift() : null;
  });
  __moliHide(list, 'removeLast', function () {
    return list.length ? list.pop() : null;
  });
  __moliHide(list, 'offer', function (v) { list.push(v); return true; });
  __moliHide(list, 'poll', function () { return list.length ? list.shift() : null; });
  __moliHide(list, 'peek', function () { return list.length ? list[0] : null; });
  return list;
}
function __moliHashSet(init) {
  var items = [];
  var set = {};
  function add(v) {
    if (items.indexOf(v) >= 0) return false;
    items.push(v);
    return true;
  }
  var initial = __moliCollectionItems(init);
  for (var i = 0; i < initial.length; i++) add(initial[i]);
  set.add = add;
  set.addAll = function (coll) {
    var list = __moliCollectionItems(coll);
    var changed = false;
    for (var j = 0; j < list.length; j++) if (add(list[j])) changed = true;
    return changed;
  };
  set.contains = function (v) { return items.indexOf(v) >= 0; };
  set.remove = function (v) {
    var at = items.indexOf(v);
    if (at < 0) return false;
    items.splice(at, 1);
    return true;
  };
  set.size = function () { return items.length; };
  set.isEmpty = function () { return items.length === 0; };
  set.clear = function () { items.length = 0; };
  set.toArray = function () { return items.slice(); };
  set.iterator = function () { return __moliIterator(items.slice()); };
  set.forEach = function (fn) {
    for (var j = 0; j < items.length; j++) fn(items[j]);
  };
  set.toString = function () { return '[' + items.join(', ') + ']'; };
  return set;
}
function __moliLinkedHashMap(init) { return __moliMap(init); }
var __moliCollections = {
  sort: function (list, comparator) {
    var cmp = typeof comparator === 'function' ? comparator : __moliDefaultCompare;
    if (Array.isArray(list)) list.sort(cmp);
    return list;
  },
  reverse: function (list) { if (Array.isArray(list)) list.reverse(); return list; },
  shuffle: function (list) {
    if (!Array.isArray(list)) return list;
    for (var i = list.length - 1; i > 0; i--) {
      var j = Math.floor(Math.random() * (i + 1));
      var tmp = list[i]; list[i] = list[j]; list[j] = tmp;
    }
    return list;
  },
  emptyList: function () { return __moliArrayList(); },
  singletonList: function (v) { return __moliArrayList([v]); },
  unmodifiableList: function (list) {
    return __moliArrayList(__moliCollectionItems(list));
  },
  max: function (coll, comparator) {
    var items = __moliCollectionItems(coll);
    var cmp = typeof comparator === 'function' ? comparator : __moliDefaultCompare;
    var best = items.length ? items[0] : null;
    for (var i = 1; i < items.length; i++) if (cmp(items[i], best) > 0) best = items[i];
    return best;
  },
  min: function (coll, comparator) {
    var items = __moliCollectionItems(coll);
    var cmp = typeof comparator === 'function' ? comparator : __moliDefaultCompare;
    var best = items.length ? items[0] : null;
    for (var i = 1; i < items.length; i++) if (cmp(items[i], best) < 0) best = items[i];
    return best;
  },
  frequency: function (coll, v) {
    var items = __moliCollectionItems(coll);
    var count = 0;
    for (var i = 0; i < items.length; i++) if (items[i] === v) count++;
    return count;
  }
};
function __moliUuid(text) { this._text = text; }
__moliUuid.prototype.toString = function () { return this._text; };
__moliUuid.prototype.valueOf = function () { return this._text; };
__moliUuid.randomUUID = function () { return new __moliUuid(java.randomUUID()); };
__moliUuid.fromString = function (s) {
  var text = String(s || '').trim();
  if (!/^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$/.test(text)) {
    throw new Error('Invalid UUID string: ' + text);
  }
  return new __moliUuid(text.toLowerCase());
};
__moliRegClass(Packages.java.util, 'ArrayList', __moliArrayList);
__moliRegClass(Packages.java.util, 'LinkedList', __moliLinkedList);
__moliRegClass(Packages.java.util, 'HashSet', __moliHashSet);
__moliRegClass(Packages.java.util, 'LinkedHashMap', __moliLinkedHashMap);
__moliRegClass(Packages.java.util, 'Collections', __moliCollections);
__moliRegClass(Packages.java.util, 'UUID', __moliUuid);
__moliRegClass(Packages.java.util, 'Date', Date);
Packages.java.util.regex = {};
function __moliPattern(regex, flags) {
  if (!(this instanceof __moliPattern)) return new __moliPattern(regex, flags);
  this._source = String(regex === undefined || regex === null ? '' : regex);
  var jsFlags = '';
  var f = Number(flags) || 0;
  if (f & 2) jsFlags += 'i';
  if (f & 8) jsFlags += 'm';
  if (f & 32) jsFlags += 's';
  this._flags = jsFlags;
  // Compile once here so an invalid pattern fails at compile(),
  // like Java. Java-only constructs (possessive quantifiers,
  // \p{...}) are rejected by the JS engine at this point.
  new RegExp(this._source, jsFlags);
}
__moliPattern.CASE_INSENSITIVE = 2;
__moliPattern.MULTILINE = 8;
__moliPattern.DOTALL = 32;
__moliPattern.UNICODE_CASE = 64;
__moliPattern.compile = function (regex, flags) {
  return new __moliPattern(regex, flags);
};
__moliPattern.matches = function (regex, input) {
  return new __moliPattern(regex).matcher(input).matches();
};
__moliPattern.prototype.pattern = function () { return this._source; };
__moliPattern.prototype.matcher = function (input) {
  return new __moliMatcher(this, input === undefined || input === null ? '' : String(input));
};
__moliPattern.prototype.split = function (input) {
  return String(input === undefined || input === null ? '' : input)
    .split(new RegExp(this._source, this._flags));
};
function __moliMatcher(pattern, input) {
  this._pattern = pattern;
  this._input = input;
  this._re = new RegExp(pattern._source, pattern._flags + 'g');
  this._last = null;
}
__moliMatcher.prototype.find = function () {
  var m = this._re.exec(this._input);
  if (!m) { this._last = null; return false; }
  this._last = m;
  if (m[0] === '') this._re.lastIndex++;
  return true;
};
__moliMatcher.prototype.group = function (n) {
  if (!this._last) throw new Error('No match found');
  var value = this._last[n === undefined ? 0 : n];
  return value === undefined ? null : value;
};
__moliMatcher.prototype.groupCount = function () {
  return new RegExp(this._pattern._source + '|').exec('').length - 1;
};
__moliMatcher.prototype.start = function (n) {
  if (!this._last) throw new Error('No match found');
  if (!n) return this._last.index;
  var value = this._last[n];
  if (value === undefined) return -1;
  return this._last.index + this._last[0].indexOf(value);
};
__moliMatcher.prototype.end = function (n) {
  var start = this.start(n);
  if (start < 0) return -1;
  var value = this._last[n || 0];
  return start + (value === undefined ? 0 : value.length);
};
__moliMatcher.prototype.matches = function () {
  return new RegExp('^(?:' + this._pattern._source + ')$', this._pattern._flags)
    .test(this._input);
};
__moliMatcher.prototype.lookingAt = function () {
  return new RegExp('^(?:' + this._pattern._source + ')', this._pattern._flags)
    .test(this._input);
};
__moliMatcher.prototype.replaceAll = function (replacement) {
  return this._input.replace(
    new RegExp(this._pattern._source, this._pattern._flags + 'g'),
    String(replacement === undefined || replacement === null ? '' : replacement));
};
__moliMatcher.prototype.replaceFirst = function (replacement) {
  return this._input.replace(
    new RegExp(this._pattern._source, this._pattern._flags),
    String(replacement === undefined || replacement === null ? '' : replacement));
};
__moliMatcher.prototype.reset = function (input) {
  if (input !== undefined) this._input = String(input);
  this._re.lastIndex = 0;
  this._last = null;
  return this;
};
__moliRegClass(Packages.java.util.regex, 'Pattern', __moliPattern);
__moliRegClass(Packages.java.util.regex, 'Matcher', __moliMatcher);
Packages.java.net = {};
var __moliUrlEncoder = {
  encode: function (s, enc) { return java.encodeURI(s, enc); }
};
var __moliUrlDecoder = {
  decode: function (s, enc) {
    var text = String(s === undefined || s === null ? '' : s).replace(/\+/g, ' ');
    try { return decodeURIComponent(text); } catch (e) {}
    var bytes = [];
    for (var i = 0; i < text.length; i++) {
      if (text.charAt(i) === '%' && i + 2 < text.length + 0 &&
          /^[0-9a-fA-F]{2}$/.test(text.substr(i + 1, 2))) {
        bytes.push(parseInt(text.substr(i + 1, 2), 16));
        i += 2;
      } else {
        var encoded = __moliUtf8Encode(text.charAt(i));
        for (var j = 0; j < encoded.length; j++) bytes.push(encoded[j]);
      }
    }
    return __moliUtf8Decode(bytes);
  }
};
__moliRegClass(Packages.java.net, 'URLEncoder', __moliUrlEncoder);
__moliRegClass(Packages.java.net, 'URLDecoder', __moliUrlDecoder);
Packages.java.text = {};
function __moliSimpleDateFormat(pattern) {
  if (!(this instanceof __moliSimpleDateFormat)) {
    return new __moliSimpleDateFormat(pattern);
  }
  this._pattern = String(pattern || 'yyyy-MM-dd HH:mm:ss');
}
__moliSimpleDateFormat.prototype.format = function (date) {
  var d = date instanceof Date ? date : new Date(Number(date));
  return __moliFormatDatePattern(d, this._pattern, false);
};
__moliSimpleDateFormat.prototype.parse = function (str) {
  var text = String(str === undefined || str === null ? '' : str);
  var fields = [];
  var source = '^';
  var p = this._pattern;
  var i = 0;
  var specs = [
    ['yyyy', 'year', '(\\d{4})'], ['yy', 'year2', '(\\d{2})'],
    ['MM', 'month', '(\\d{1,2})'], ['M', 'month', '(\\d{1,2})'],
    ['dd', 'day', '(\\d{1,2})'], ['d', 'day', '(\\d{1,2})'],
    ['HH', 'hour', '(\\d{1,2})'], ['H', 'hour', '(\\d{1,2})'],
    ['hh', 'hour12', '(\\d{1,2})'], ['h', 'hour12', '(\\d{1,2})'],
    ['mm', 'minute', '(\\d{1,2})'], ['m', 'minute', '(\\d{1,2})'],
    ['ss', 'second', '(\\d{1,2})'], ['s', 'second', '(\\d{1,2})'],
    ['SSS', 'millis', '(\\d{1,3})']
  ];
  while (i < p.length) {
    var ch = p.charAt(i);
    if (ch === "'") {
      var end = p.indexOf("'", i + 1);
      var literal = end < 0 ? p.substring(i + 1) : p.substring(i + 1, end);
      source += literal.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
      i = end < 0 ? p.length : end + 1;
      continue;
    }
    var matched = false;
    for (var t = 0; t < specs.length; t++) {
      if (p.substr(i, specs[t][0].length) === specs[t][0]) {
        fields.push(specs[t][1]);
        source += specs[t][2];
        i += specs[t][0].length;
        matched = true;
        break;
      }
    }
    if (!matched) {
      source += ch.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
      i++;
    }
  }
  source += '$';
  var m = new RegExp(source).exec(text.trim());
  if (!m) throw new Error('Unparseable date: ' + text);
  var values = { year: 1970, month: 1, day: 1, hour: 0, minute: 0, second: 0, millis: 0 };
  for (var f = 0; f < fields.length; f++) {
    var num = parseInt(m[f + 1], 10);
    if (fields[f] === 'year2') values.year = 2000 + num;
    else if (fields[f] === 'hour12') values.hour = num % 12;
    else values[fields[f]] = num;
  }
  return new Date(values.year, values.month - 1, values.day,
    values.hour, values.minute, values.second, values.millis);
};
__moliSimpleDateFormat.prototype.toPattern = function () { return this._pattern; };
__moliRegClass(Packages.java.text, 'SimpleDateFormat', __moliSimpleDateFormat);

// javax.crypto: Mac + key/IV specs, and Cipher widened to the
// symmetric transformations (RSA keeps the original facade).
Packages.javax.crypto.spec = {};
function __moliSecretKeySpec(bytes, algorithm) {
  if (!(this instanceof __moliSecretKeySpec)) {
    return new __moliSecretKeySpec(bytes, algorithm);
  }
  this._bytes = __moliBytesOf(bytes);
  this._algorithm = String(algorithm || '');
}
__moliSecretKeySpec.prototype.getEncoded = function () { return this._bytes.slice(); };
__moliSecretKeySpec.prototype.getAlgorithm = function () { return this._algorithm; };
function __moliIvParameterSpec(bytes) {
  if (!(this instanceof __moliIvParameterSpec)) {
    return new __moliIvParameterSpec(bytes);
  }
  this._bytes = __moliBytesOf(bytes);
}
__moliIvParameterSpec.prototype.getIV = function () { return this._bytes.slice(); };
__moliRegClass(Packages.javax.crypto.spec, 'SecretKeySpec', __moliSecretKeySpec);
__moliRegClass(Packages.javax.crypto.spec, 'IvParameterSpec', __moliIvParameterSpec);
var __moliMac = {
  getInstance: function (algorithm) {
    var mac = {
      _algorithm: String(algorithm || 'HmacSHA256'),
      _key: [],
      _buf: [],
      init: function (key) {
        mac._key = key && typeof key.getEncoded === 'function'
          ? key.getEncoded() : __moliBytesOf(key);
        mac._buf = [];
      },
      update: function (data) {
        var bytes = __moliBytesOf(data);
        for (var i = 0; i < bytes.length; i++) mac._buf.push(bytes[i]);
      },
      doFinal: function (data) {
        if (data !== undefined) mac.update(data);
        var hex = String(__hostHmacHex(mac._algorithm,
          __moliBytesToHex(mac._buf), __moliBytesToHex(mac._key)));
        mac._buf = [];
        return __moliHexToBytes(hex);
      },
      getAlgorithm: function () { return mac._algorithm; },
      reset: function () { mac._buf = []; }
    };
    return mac;
  }
};
__moliRegClass(Packages.javax.crypto, 'Mac', __moliMac);
__moliRegClass(Packages.javax.crypto, 'SecretKeySpec', __moliSecretKeySpec);
__moliRegClass(Packages.javax.crypto, 'IvParameterSpec', __moliIvParameterSpec);
var __moliOrigCipher = __moliCipher;
__moliCipher = {
  DECRYPT_MODE: 2,
  ENCRYPT_MODE: 1,
  getInstance: function (transformation) {
    var t = String(transformation || '');
    var alg = t.split('/')[0].toUpperCase();
    if (alg === 'AES' || alg === 'DES' || alg === 'DESEDE' || alg === 'TRIPLEDES') {
      var mode = 1;
      var key = null;
      var iv = null;
      return {
        init: function (m, k, params) {
          mode = m;
          key = k;
          if (params && typeof params.getIV === 'function') iv = params.getIV();
          else if (Array.isArray(params)) iv = params;
        },
        doFinal: function (bytes) {
          var keyArg = key && typeof key.getEncoded === 'function'
            ? key.getEncoded() : key;
          var cipher = java.createSymmetricCrypto(t, keyArg, iv || '');
          return mode === 2 ? cipher.decrypt(bytes) : cipher.encrypt(bytes);
        }
      };
    }
    return __moliOrigCipher.getInstance(transformation);
  }
};
__moliRegClass(Packages.javax.crypto, 'Cipher', __moliCipher);

// android.text.TextUtils.
Packages.android.text = {};
var __moliTextUtils = {
  isEmpty: function (s) { return s === undefined || s === null || String(s) === ''; },
  join: function (delimiter, parts) {
    var items = __moliCollectionItems(parts);
    var out = [];
    for (var i = 0; i < items.length; i++) out.push(String(items[i]));
    return out.join(String(delimiter === undefined || delimiter === null ? '' : delimiter));
  },
  equals: function (a, b) {
    if (a === b) return true;
    if (a === undefined || a === null || b === undefined || b === null) return false;
    return String(a) === String(b);
  },
  isDigitsOnly: function (s) { return /^\d+$/.test(String(s || '')); }
};
__moliRegClass(Packages.android.text, 'TextUtils', __moliTextUtils);

// org.jsoup.Jsoup.parse: document facade over the rule bridge.
Packages.org = { jsoup: {} };
function __moliJsoupDocument(html, baseUri) {
  var doc = __moliElementFacade(html, null);
  doc.html = function () { return html; };
  doc.outerHtml = function () { return html; };
  doc.select = function (rule) {
    return __moliListWrap(java.getElements(rule, html));
  };
  doc.selectFirst = function (rule) {
    var hits = doc.select(rule);
    return hits.length ? hits[0] : null;
  };
  doc.body = function () {
    var hits = java.getElements('body', html);
    return hits.length ? hits[0] : __moliElementFacade(html, null);
  };
  doc.title = function () {
    var m = /<title[^>]*>([\s\S]*?)<\/title>/i.exec(html);
    return m ? java.htmlFormat(m[1]) : '';
  };
  doc.text = function () { return java.htmlFormat(html); };
  doc.baseUri = function () { return baseUri || ''; };
  return doc;
}
var __moliJsoup = {
  parse: function (html, baseUri) {
    return __moliJsoupDocument(
      html === undefined || html === null ? '' : String(html), baseUri);
  },
  parseBodyFragment: function (html, baseUri) {
    return __moliJsoupDocument(
      html === undefined || html === null ? '' : String(html), baseUri);
  }
};
__moliRegClass(Packages.org.jsoup, 'Jsoup', __moliJsoup);

// Probe stub for the Legado entity class: scripts that merely
// reference or construct it keep running; it carries no behaviour.
Packages.io = { legado: { app: { data: { entities: {} } } } };
function __moliBookSourceStub() {
  if (!(this instanceof __moliBookSourceStub)) return new __moliBookSourceStub();
}
__moliRegClass(
  Packages.io.legado.app.data.entities, 'BookSource', __moliBookSourceStub);
Packages.com = {};

// Rhino top-level package aliases.
var javax = Packages.javax;
var org = Packages.org;
var com = Packages.com;
var io = Packages.io;

// Rhino import helpers. importPackage/importClass copy classes
// into the global scope; JavaImporter keeps them scoped for with().
function importPackage(pkg) {
  if (pkg && pkg.__classes) {
    for (var k in pkg.__classes) {
      if (Object.prototype.hasOwnProperty.call(pkg.__classes, k)) {
        globalThis[k] = pkg.__classes[k];
      }
    }
  }
}
function importClass(cls) {
  if (cls && cls.__moliClassName) globalThis[cls.__moliClassName] = cls;
}
JavaImporter.prototype.importClass = function (cls) {
  if (cls && cls.__moliClassName) this[cls.__moliClassName] = cls;
  return this;
};
// Stamp class names on the pre-existing whitelist entries too.
(function __moliStampClassNames(node, depth) {
  if (!node || typeof node !== 'object' || depth > 8) return;
  if (node.__classes) {
    for (var name in node.__classes) {
      if (Object.prototype.hasOwnProperty.call(node.__classes, name)) {
        try { node.__classes[name].__moliClassName = name; } catch (e) {}
      }
    }
  }
  for (var key in node) {
    if (key !== '__classes' &&
        Object.prototype.hasOwnProperty.call(node, key)) {
      __moliStampClassNames(node[key], depth + 1);
    }
  }
})(Packages, 0);

// --- source.* forwarding to java.* (source.get/put keep their
// storage meaning) plus read-only book-source fields supplied by
// the host through __moliSourceFields.
var __moliSourceForward = [
  'ajax', 'connect', 'post', 'head', 'ajaxAll', 'getString',
  'getStringList', 'getElements', 'getElement', 'log', 'toast',
  'longToast', 'setContent', 'setBaseUrl', 'reLoginView', 'reUiView',
  'upLoginData', 'startBrowser', 'startBrowserAwait', 'webView',
  'webViewGetSource', 'getCookie', 'initUrl', 'getResponse',
  'searchBook', 'open', 'getJsLibResource', 'toURL', 'getTag'
];
for (var __moliFi = 0; __moliFi < __moliSourceForward.length; __moliFi++) {
  (function (name) {
    if (typeof source[name] === 'function') return;
    source[name] = function () {
      return java[name].apply(java, arguments);
    };
  })(__moliSourceForward[__moliFi]);
}
var __moliSourceFieldDefaults = {
  bookSourceUrl: '', bookSourceName: '', bookSourceGroup: '',
  bookSourceType: 0, searchUrl: '', exploreUrl: '', loginUrl: '',
  header: '', jsLib: '', concurrentRate: '', enabledCookieJar: false,
  loginCheckJs: '', respondTime: 0, weight: 0, mainJs: ''
};
for (var __moliField in __moliSourceFieldDefaults) {
  (function (name) {
    Object.defineProperty(source, name, {
      enumerable: true,
      configurable: true,
      get: function () {
        var fields = globalThis.__moliSourceFields;
        if (fields && typeof fields === 'object' &&
            Object.prototype.hasOwnProperty.call(fields, name)) {
          return fields[name];
        }
        return __moliSourceFieldDefaults[name];
      },
      set: function () {}
    });
  })(__moliField);
}
source.getTag = function () {
  var name = source.bookSourceName;
  return name ? String(name) : String(source.getKey() || '');
};
source.putConcurrent = function (rate) { source.setConcurrentRate(rate); };
var sourceApi = source;
''';
