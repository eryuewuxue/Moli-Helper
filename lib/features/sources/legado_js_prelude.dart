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
        var hex = __hostMd5Hex(__moliBytesToHex(buf));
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

function JavaImporter() { this._imported = []; }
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
java.log = function () { __moliDebugPush(arguments); };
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
function __moliWebViewCall(html, url, js, sourceRegex, overrideUrlRegex, delayTime) {
  var raw = __hostWebView(JSON.stringify({
    html: html === undefined || html === null ? null : String(html),
    url: url === undefined || url === null ? null : String(url),
    js: js === undefined || js === null ? null : String(js),
    sourceRegex: sourceRegex === undefined || sourceRegex === null ? null : String(sourceRegex),
    overrideUrlRegex: overrideUrlRegex === undefined || overrideUrlRegex === null ? null : String(overrideUrlRegex),
    delayTime: delayTime === undefined || delayTime === null ? null : Number(delayTime) || 0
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
''';
