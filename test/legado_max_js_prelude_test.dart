import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/features/sources/legado_js_prelude.dart';

/// Legado Max JS prelude batch (CryptoJS subset, source.* forwarding,
/// extra java.* helpers, wider Packages whitelist).
///
/// The cloud environment has no QuickJS native library, but the
/// prelude is plain JS: these tests run it under Node with host
/// stubs that mirror the Dart __host* functions (Node crypto stands
/// in for LegadoCrypto, including its key handling: UTF-8 string
/// keys, AES 16/24/32-byte keys verbatim, DES first 8 bytes).
/// Skipped entirely when Node is unavailable.

bool _nodeAvailable() {
  try {
    final result = Process.runSync('node', ['--version']);
    return result.exitCode == 0;
  } catch (_) {
    return false;
  }
}

final String? _nodeSkip = _nodeAvailable() ? null : '需要 Node.js 验证 JS prelude';

Future<void> _runPrelude(String assertions) async {
  final script = '$_hostStubs\n$legadoJsPrelude\n$assertions';
  // The prelude alone exceeds the single-argument exec limit, so the
  // script runs from a temp file instead of `node -e`.
  final dir = await Directory.systemTemp.createTemp('moli_prelude_test');
  try {
    final file = File('${dir.path}/run.js');
    await file.writeAsString(script);
    final result = await Process.run('node', [file.path]);
    expect(
      result.exitCode,
      0,
      reason: 'node stdout:\n${result.stdout}\nnode stderr:\n${result.stderr}',
    );
    expect(result.stdout, contains('MOLI_PASS'));
  } finally {
    await dir.delete(recursive: true);
  }
}

void main() {
  test('CryptoJS subset and java small APIs', () async {
    await _runPrelude(_cryptoAndJavaAssertions);
  }, skip: _nodeSkip);

  test('source forwarding and Packages whitelist', () async {
    await _runPrelude(_sourceAndPackagesAssertions);
  }, skip: _nodeSkip);

  test('pre-existing prelude behaviour does not regress', () async {
    await _runPrelude(_regressionAssertions);
  }, skip: _nodeSkip);
}

const String _hostStubs = r'''
// Node host stubs mirroring the Dart __host* functions.
var __nodeCrypto = require('crypto');
var __nodeZlib = require('zlib');
function __hexToBuf(hex) { return Buffer.from(String(hex || ''), 'hex'); }
function __digestName(alg) {
  var n = String(alg || '').toUpperCase().replace(/-/g, '').replace('HMAC', '');
  return { MD5: 'md5', SHA1: 'sha1', SHA224: 'sha224', SHA256: 'sha256', SHA384: 'sha384', SHA512: 'sha512' }[n];
}
globalThis.__hostMd5Hex = function (hex) {
  return __nodeCrypto.createHash('md5').update(__hexToBuf(hex)).digest('hex');
};
globalThis.__hostDigest = function (kind, alg, dataHex, keyHex) {
  if (kind === 'hmacBase64') {
    return __nodeCrypto.createHmac(__digestName(alg), __hexToBuf(keyHex))
      .update(__hexToBuf(dataHex)).digest('base64');
  }
  var d = __nodeCrypto.createHash(__digestName(alg)).update(__hexToBuf(dataHex));
  return kind === 'base64' ? d.digest('base64') : d.digest('hex');
};
globalThis.__hostHmacHex = function (alg, dataHex, keyHex) {
  return __nodeCrypto.createHmac(__digestName(alg), __hexToBuf(keyHex))
    .update(__hexToBuf(dataHex)).digest('hex');
};
globalThis.__hostSymmetricCrypto = function (transformation, key, encrypt, format, inputHex, ivHex) {
  var parts = String(transformation).toUpperCase().split('/');
  var alg = parts[0];
  var mode = parts[1] || 'ECB';
  var padding = parts[2] || 'PKCS5PADDING';
  var rawKey = Buffer.from(String(key || ''), 'utf8');
  var keyBytes;
  var nodeAlg;
  if (alg === 'DES') {
    keyBytes = Buffer.alloc(8);
    rawKey.copy(keyBytes, 0, 0, Math.min(8, rawKey.length));
    // Single DES via 3DES with K1=K2=K3 (OpenSSL 3 dropped DES).
    keyBytes = Buffer.concat([keyBytes, keyBytes, keyBytes]);
    nodeAlg = 'des-ede3' + (mode === 'ECB' ? '-ecb' : '-cbc');
  } else if (alg === 'AES') {
    if ([16, 24, 32].indexOf(rawKey.length) >= 0) keyBytes = rawKey;
    else keyBytes = __nodeCrypto.createHash('sha256').update(rawKey).digest().subarray(0, 16);
    nodeAlg = 'aes-' + (keyBytes.length * 8) + '-' + mode.toLowerCase();
  } else {
    throw new Error('Unsupported cipher: ' + alg);
  }
  var blockSize = alg === 'DES' ? 8 : 16;
  var iv = null;
  if (mode !== 'ECB') {
    iv = Buffer.alloc(blockSize);
    if (ivHex) __hexToBuf(ivHex).copy(iv);
  }
  var data = __hexToBuf(inputHex);
  var cipher = encrypt
    ? __nodeCrypto.createCipheriv(nodeAlg, keyBytes, iv)
    : __nodeCrypto.createDecipheriv(nodeAlg, keyBytes, iv);
  cipher.setAutoPadding(padding !== 'NOPADDING');
  var out = Buffer.concat([cipher.update(data), cipher.final()]);
  return format === 'base64' ? out.toString('base64') : out.toString('hex');
};
var __rsaPair = __nodeCrypto.generateKeyPairSync('rsa', { modulusLength: 2048 });
globalThis.__testPrivB64 = __rsaPair.privateKey
  .export({ type: 'pkcs8', format: 'der' }).toString('base64');
globalThis.__testPubPem = __rsaPair.publicKey
  .export({ type: 'spki', format: 'pem' });
globalThis.__hostRsaSign = function (pkcs8B64, message, algorithm) {
  var name = String(algorithm || 'SHA1WithRSA').toUpperCase().replace(/-/g, '');
  var map = { SHA1WITHRSA: 'RSA-SHA1', SHA256WITHRSA: 'RSA-SHA256', MD5WITHRSA: 'RSA-MD5' };
  var key = __nodeCrypto.createPrivateKey({
    key: Buffer.from(String(pkcs8B64), 'base64'), format: 'der', type: 'pkcs8'
  });
  return __nodeCrypto.sign(map[name] || 'RSA-SHA1',
    Buffer.from(String(message), 'utf8'), key).toString('base64');
};
globalThis.__hostRsaDecrypt = function () { throw new Error('not stubbed'); };
globalThis.__hostAsymmetricCrypto = function () { throw new Error('not stubbed'); };
globalThis.__hostAjax = function (json) {
  var req = JSON.parse(json);
  if (req.kind === 'ajax') return 'ajax-body:' + req.url;
  return JSON.stringify({
    url: req.url, code: 200, statusCode: 200, body: 'resp-body',
    message: 'OK', headers: {}, headerValues: {}, callTime: 1,
    method: req.kind.toUpperCase()
  });
};
globalThis.__hostGetStrResponse = function (url) {
  return JSON.stringify({ url: url || '', code: 200, body: 'str', headers: {}, headerValues: {} });
};
globalThis.__hostCookieGet = function () { return 'a=1; b=2'; };
globalThis.__hostCookieSet = function () {};
globalThis.__hostCookieRemove = function () {};
globalThis.__hostCookieReplace = function () {};
var __loginInfo = '';
var __loginHeader = '';
var __variable = '';
var __concurrentRate = '';
globalThis.__hostGetLoginInfo = function () { return __loginInfo; };
globalThis.__hostPutLoginInfo = function (v) { __loginInfo = String(v || ''); };
globalThis.__hostGetLoginHeader = function () { return __loginHeader; };
globalThis.__hostPutLoginHeader = function (v) { __loginHeader = String(v || ''); };
globalThis.__hostGetVariable = function () { return __variable; };
globalThis.__hostSetVariable = function (v) { __variable = String(v || ''); };
globalThis.__hostGetConcurrentRate = function () { return __concurrentRate; };
globalThis.__hostSetConcurrentRate = function (v) { __concurrentRate = String(v || ''); };
globalThis.__hostSourceGet = function () { return ''; };
globalThis.__hostSourcePut = function () {};
var __ruleVars = {};
globalThis.__hostRuleVariableGet = function (k) {
  return JSON.stringify({ hit: k in __ruleVars, value: __ruleVars[k] || '' });
};
globalThis.__hostRuleVariablePut = function (k, v) { __ruleVars[k] = v; return v; };
globalThis.__hostGetHeaderMap = function () { return '{}'; };
globalThis.__hostSetHeader = function () {};
globalThis.__hostToast = function () {};
globalThis.__hostAndroidId = function () { return 'test-android-id'; };
globalThis.__hostCurrentUrl = function () { return 'https://example.com/list?page=1'; };
globalThis.__hostGetResponse = function () { return ''; };
globalThis.__hostResolveUrl = function (url) {
  if (/^https?:\/\//.test(url)) return url;
  return new URL(url, 'https://example.com/list/').href;
};
globalThis.__hostTimeFormat = function (ms) { return new Date(ms).toISOString(); };
globalThis.__hostHtmlFormat = function (html) {
  return String(html).replace(/<[^>]+>/g, '').trim();
};
globalThis.__hostChineseConvert = function (v) { return v; };
var __cacheStore = {};
globalThis.__hostCache = function (json) {
  var req = JSON.parse(json);
  if (req.op.indexOf('put') === 0) { __cacheStore[req.key] = req.value; return req.value; }
  if (req.op.indexOf('remove') === 0 || req.op.indexOf('delete') === 0) {
    delete __cacheStore[req.key];
    return '';
  }
  return __cacheStore[req.key] || '';
};
globalThis.__hostFile = function () {
  return JSON.stringify({ ok: false, error: 'not stubbed' });
};
globalThis.__hostStartBrowser = function () { return 'true'; };
globalThis.__lastWebView = null;
globalThis.__hostWebView = function (json) {
  globalThis.__lastWebView = JSON.parse(json);
  return JSON.stringify({
    url: __lastWebView.url || '', code: 200, body: 'webview-body',
    headers: {}, headerValues: {}
  });
};
globalThis.__hostVerificationCode = function () { return ''; };
globalThis.__hostRule = function (json) {
  var req = JSON.parse(json);
  if (req.kind === 'getStringList') {
    return JSON.stringify({ ok: true, value: ['alpha', 'beta'] });
  }
  if (req.kind === 'getElements') {
    return JSON.stringify({
      ok: true,
      value: [{ __moliElement: true, html: '<p class="x" id="p1">hi</p>', text: 'hi' }]
    });
  }
  if (req.kind === 'getElement') {
    return JSON.stringify({
      ok: true,
      value: { __moliElement: true, html: '<p class="x" id="p1">hi</p>', text: 'hi' }
    });
  }
  if (req.kind === 'setContent') return JSON.stringify({ ok: true, value: null });
  return JSON.stringify({ ok: true, value: 'rule-value' });
};
globalThis.__moliSourceKey = 'https://example.com';
globalThis.__moliSourceFields = {
  bookSourceUrl: 'https://example.com',
  bookSourceName: '测试源',
  bookSourceGroup: '分组',
  bookSourceType: 0,
  searchUrl: 'https://example.com/search?q={{key}}',
  exploreUrl: 'https://example.com/explore',
  loginUrl: 'https://example.com/login',
  header: '{"User-Agent":"UA"}',
  jsLib: '',
  concurrentRate: '1000',
  enabledCookieJar: true,
  loginCheckJs: '',
  respondTime: 123,
  weight: 5,
  mainJs: ''
};
globalThis.__moliJsLibResources = { 'data.txt': 'resource-content' };
var __assertCount = 0;
function assert(cond, msg) {
  __assertCount++;
  if (!cond) throw new Error('ASSERT FAILED: ' + msg);
}
function assertEq(actual, expected, msg) {
  __assertCount++;
  if (actual !== expected) {
    throw new Error('ASSERT FAILED: ' + msg + ' expected=' +
      JSON.stringify(expected) + ' actual=' + JSON.stringify(actual));
  }
}
''';

const String _cryptoAndJavaAssertions = r'''
// CryptoJS subset.
assertEq(CryptoJS.MD5('abc').toString(), '900150983cd24fb0d6963f7d28e17f72', 'CryptoJS MD5');
assertEq(CryptoJS.SHA1('abc').toString(), 'a9993e364706816aba3e25717850c26c9cd0d89d', 'CryptoJS SHA1');
assertEq(CryptoJS.SHA256('abc').toString(),
  'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad', 'CryptoJS SHA256');
assertEq(CryptoJS.SHA512('abc').toString(),
  'ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a' +
  '2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f', 'CryptoJS SHA512');
assertEq(CryptoJS.HmacSHA256('data', 'key').toString(),
  __nodeCrypto.createHmac('sha256', 'key').update('data').digest('hex'), 'HmacSHA256');
assertEq(CryptoJS.HmacMD5('data', CryptoJS.enc.Utf8.parse('key')).toString(),
  __nodeCrypto.createHmac('md5', 'key').update('data').digest('hex'), 'HmacMD5 WA key');
assertEq(CryptoJS.enc.Hex.parse('00ff10').toString(CryptoJS.enc.Hex), '00ff10', 'enc.Hex roundtrip');
assertEq(CryptoJS.enc.Base64.parse('aGVsbG8=').toString(CryptoJS.enc.Utf8), 'hello', 'enc.Base64->Utf8');
assertEq(CryptoJS.enc.Utf8.parse('héllo').toString(CryptoJS.enc.Base64),
  Buffer.from('héllo', 'utf8').toString('base64'), 'enc.Utf8->Base64');
assertEq(CryptoJS.enc.Latin1.parse('abc').toString(CryptoJS.enc.Latin1), 'abc', 'enc.Latin1');
assertEq(CryptoJS.lib.WordArray.random(16).sigBytes, 16, 'WordArray.random length');
assertEq(CryptoJS.lib.WordArray.create([0x61626364], 3).toString(CryptoJS.enc.Utf8), 'abc', 'WordArray words/sigBytes');

// AES: WordArray key + iv, CBC (oracle: Node crypto).
var aesKey = CryptoJS.enc.Utf8.parse('1234567890123456');
var aesIv = CryptoJS.enc.Utf8.parse('abcdef1234567890');
var aesEnc = CryptoJS.AES.encrypt('hello legado max', aesKey, {
  iv: aesIv, mode: CryptoJS.mode.CBC, padding: CryptoJS.pad.Pkcs7
});
var nodeCipher = __nodeCrypto.createCipheriv('aes-128-cbc',
  Buffer.from('1234567890123456'), Buffer.from('abcdef1234567890'));
var nodeCipherB64 = Buffer.concat([
  nodeCipher.update('hello legado max', 'utf8'), nodeCipher.final()
]).toString('base64');
assertEq(aesEnc.toString(), nodeCipherB64, 'AES CBC ciphertext matches Node');
assertEq(aesEnc.ciphertext.toString(CryptoJS.enc.Base64), nodeCipherB64, 'CipherParams.ciphertext');
assertEq(CryptoJS.AES.decrypt(aesEnc.toString(), aesKey, { iv: aesIv })
  .toString(CryptoJS.enc.Utf8), 'hello legado max', 'AES CBC decrypt base64 string');
assertEq(CryptoJS.AES.decrypt(aesEnc, aesKey, { iv: aesIv })
  .toString(CryptoJS.enc.Utf8), 'hello legado max', 'AES CBC decrypt CipherParams');
// AES: string key, ECB, NoPadding.
var ecbEnc = CryptoJS.AES.encrypt('0123456789abcdef', '1234567890123456', {
  mode: CryptoJS.mode.ECB, padding: CryptoJS.pad.NoPadding
});
assertEq(CryptoJS.AES.decrypt(ecbEnc.toString(), '1234567890123456', {
  mode: CryptoJS.mode.ECB, padding: CryptoJS.pad.NoPadding
}).toString(CryptoJS.enc.Utf8), '0123456789abcdef', 'AES ECB string key roundtrip');
// DES + TripleDES roundtrips (TripleDES oracle: Node des-ede3-cbc).
var desEnc = CryptoJS.DES.encrypt('des text!', CryptoJS.enc.Utf8.parse('12345678'), {
  iv: CryptoJS.enc.Utf8.parse('87654321')
});
assertEq(CryptoJS.DES.decrypt(desEnc.toString(), CryptoJS.enc.Utf8.parse('12345678'), {
  iv: CryptoJS.enc.Utf8.parse('87654321')
}).toString(CryptoJS.enc.Utf8), 'des text!', 'DES CBC roundtrip');
var tdesEnc = CryptoJS.TripleDES.encrypt('triple des text', '123456789012345678901234', {
  iv: CryptoJS.enc.Utf8.parse('87654321')
});
var nodeTdes = __nodeCrypto.createCipheriv('des-ede3-cbc',
  Buffer.from('123456789012345678901234'), Buffer.from('87654321'));
assertEq(tdesEnc.toString(), Buffer.concat([
  nodeTdes.update('triple des text', 'utf8'), nodeTdes.final()
]).toString('base64'), 'TripleDES CBC matches Node des-ede3-cbc');
assertEq(CryptoJS.TripleDES.decrypt(tdesEnc.toString(), '123456789012345678901234', {
  iv: CryptoJS.enc.Utf8.parse('87654321')
}).toString(CryptoJS.enc.Utf8), 'triple des text', 'TripleDES decrypt roundtrip');

// java small APIs.
assertEq(java.toNumChapter('第一百零三章'), 103, 'toNumChapter 103');
assertEq(java.toNumChapter('第十章'), 10, 'toNumChapter 10');
assertEq(java.toNumChapter('第二十章'), 20, 'toNumChapter 20');
assertEq(java.toNumChapter('第一千零一章'), 1001, 'toNumChapter 1001');
assertEq(java.toNumChapter('第两百章'), 200, 'toNumChapter 两百');
assertEq(java.toNumChapter('第103章'), 103, 'toNumChapter arabic');
assertEq(java.toNumChapter('序章'), 0, 'toNumChapter none');
assertEq(java.timeFormatUTC(0, 'yyyy-MM-dd HH:mm:ss', 8),
  '1970-01-01 08:00:00', 'timeFormatUTC +8');
assertEq(java.timeFormatUTC(0, 'yyyy-MM-dd HH:mm:ss', 0),
  '1970-01-01 00:00:00', 'timeFormatUTC +0');
assertEq(java.getCookie('https://example.com', 'b'), '2', 'getCookie two args');
assertEq(java.getCookie('https://example.com'), 'a=1; b=2', 'getCookie one arg');
assertEq(java.log('logged'), 'logged', 'java.log returns argument');
assertEq(java.logType([1, 2]).length, 2, 'logType single arg returns value');
java.logType('tag', 'message');
var cookieMap = cookie.cookieToMap('a=1; b=2');
assertEq(cookieMap.get('a'), '1', 'cookieToMap');
assertEq(cookie.mapToCookie(cookieMap), 'a=1; b=2', 'mapToCookie');
cache.put('n', '42');
assertEq(cache.getInt('n'), 42, 'cache.getInt');
assertEq(cache.getLong('missing', 7), 7, 'cache.getLong default');
cache.put('f', '1.5');
assertEq(cache.getDouble('f'), 1.5, 'cache.getDouble');
assertEq(cache.getFloat('f'), 1.5, 'cache.getFloat');
cache.putByteArray('bytes', [1, 2, 250]);
assertEq(JSON.stringify(cache.getByteArray('bytes')), '[1,2,250]', 'cache byte array roundtrip');
// gzip: our writer is readable by zlib; zlib output readable by us.
var gz = java.gzipUtf8ToBase64('gzip hello gzip hello');
assertEq(__nodeZlib.gunzipSync(Buffer.from(gz, 'base64')).toString('utf8'),
  'gzip hello gzip hello', 'gzipUtf8ToBase64 readable by zlib');
var bigText = '';
for (var gi = 0; gi < 200; gi++) bigText += '茉莉阅读 legado max ' + gi + ' ';
var nodeGz = __nodeZlib.gzipSync(Buffer.from(bigText, 'utf8'), { level: 9 })
  .toString('base64');
assertEq(java.decompressBase64ToUtf8(nodeGz), bigText, 'decompress zlib gzip (dynamic Huffman)');
assertEq(java.decompressBase64ToUtf8(java.gzipUtf8ToBase64(bigText)), bigText, 'gzip roundtrip');
// createSign.
var signer = java.createSign('SHA256WithRSA').setPrivateKey(__testPrivB64);
var sigBytes = signer.sign('sign me');
assert(__nodeCrypto.verify('RSA-SHA256', Buffer.from('sign me'),
  __testPubPem, Buffer.from(sigBytes)), 'createSign sign verifies');
assertEq(signer.signHex('sign me'), Buffer.from(sigBytes).toString('hex'), 'createSign signHex');
// Symmetric cipher byte forms + byte key/iv.
var sym = java.createSymmetricCrypto('AES/CBC/PKCS5Padding',
  java.strToBytes('1234567890123456'), java.strToBytes('abcdef1234567890'));
var symCipherBytes = sym.encrypt('byte form');
assertEq(sym.decryptStr(symCipherBytes), 'byte form', 'symmetric encrypt/decryptStr bytes');
assertEq(java.bytesToStr(sym.decrypt(symCipherBytes)), 'byte form', 'symmetric decrypt bytes');
assertEq(sym.decryptStr(java.base64Encode('x') && sym.encryptBase64('b64 form')),
  'b64 form', 'symmetric base64 roundtrip');
// Legacy aes/des family.
var legacyAes = java.aesEncodeToBase64String('legacy', '1234567890123456', 'abcdef1234567890');
assertEq(java.aesDecodeToString(legacyAes, '1234567890123456', 'abcdef1234567890'),
  'legacy', 'aesEncode/Decode');
var legacyAesSwapped = java.aesEncodeToBase64String(
  'legacy', '1234567890123456', 'AES/CBC/PKCS5Padding', 'abcdef1234567890');
assertEq(legacyAesSwapped, legacyAes, 'aes swapped arg order');
var legacyDes = java.desEncodeToBase64String('legacy', '12345678', '87654321');
assertEq(java.desDecodeToString(legacyDes, '12345678', '87654321'), 'legacy', 'desEncode/Decode');
var legacyTdes = java.tripleDESEncodeToBase64String(
  'legacy', '123456789012345678901234', '87654321');
assertEq(java.tripleDESDecodeToString(legacyTdes, '123456789012345678901234', '87654321'),
  'legacy', 'tripleDESEncode/Decode');
// toURL.
var parsedUrl = java.toURL('/book/1.html?x=1&y=two', 'https://example.com/list/index.html');
assertEq(parsedUrl.href, 'https://example.com/book/1.html?x=1&y=two', 'toURL href');
assertEq(parsedUrl.host, 'example.com', 'toURL host');
assertEq(parsedUrl.origin, 'https://example.com', 'toURL origin');
assertEq(parsedUrl.pathname, '/book/1.html', 'toURL pathname');
assertEq(parsedUrl.search, '?x=1&y=two', 'toURL search');
assertEq(parsedUrl.protocol, 'https:', 'toURL protocol');
assertEq(parsedUrl.searchParams.get('y'), 'two', 'toURL searchParams.get');
assertEq(String(parsedUrl), parsedUrl.href, 'toURL toString');
assertEq(java.toURL('next.html', 'https://example.com/a/b.html').href,
  'https://example.com/a/next.html', 'toURL relative merge');
// Misc java helpers.
assertEq(java.getSource(), source, 'java.getSource');
assertEq(java.getTag(), '测试源', 'java.getTag');
assertEq(java.getJsLibResource('data.txt'), 'resource-content', 'getJsLibResource');
assertEq(java.getJsLibResource('missing'), null, 'getJsLibResource missing');
assertEq(java.webView(null, 'https://example.com', null, true, 1500),
  'webview-body', 'webView five args');
assertEq(__lastWebView.delayTime, 1500, 'webView delayTime passthrough');
assertEq(__lastWebView.cacheFirst, true, 'webView cacheFirst passthrough');
java.upLoginData({ user: 'u1' });
assertEq(JSON.parse(source.getLoginInfo()).user, 'u1', 'upLoginData merge');
java.upLoginData(null);
assertEq(source.getLoginInfo(), '', 'upLoginData(null) resets');
// getStringList / element facade.
var stringList = java.getStringList('rule');
assertEq(stringList.size(), 2, 'getStringList size()');
assertEq(stringList.get(1), 'beta', 'getStringList get(i)');
assertEq(JSON.stringify(stringList), '["alpha","beta"]', 'getStringList JSON clean');
var elements = java.getElements('p');
assertEq(elements.size(), 1, 'getElements size()');
assertEq(elements[0].tagName(), 'p', 'element tagName');
assertEq(elements[0].id(), 'p1', 'element id');
assertEq(elements[0].className(), 'x', 'element className');
assertEq(elements[0].parent(), null, 'element parent approx null');
assertEq(elements[0].select('p').size(), 1, 'element select forwards');
process.stdout.write('MOLI_PASS ' + __assertCount + '\n');
''';

const String _sourceAndPackagesAssertions = r'''
// source.* forwarding + read-only fields.
assertEq(source.ajax('https://example.com/x'), 'ajax-body:https://example.com/x', 'source.ajax forwards');
assertEq(String(source.connect('https://example.com').body), 'resp-body', 'source.connect forwards');
assertEq(source.post('https://example.com', 'body').body(), 'resp-body', 'source.post forwards');
assertEq(source.head('https://example.com').statusCode(), 200, 'source.head forwards');
assertEq(source.ajaxAll(['https://a.example', 'https://b.example']).length, 2, 'source.ajaxAll forwards');
assertEq(source.getString('rule'), 'rule-value', 'source.getString forwards');
assertEq(source.getStringList('rule').size(), 2, 'source.getStringList forwards');
assertEq(source.log('via source'), 'via source', 'source.log forwards');
source.toast('toast');
assertEq(source.bookSourceUrl, 'https://example.com', 'source field bookSourceUrl');
assertEq(source.bookSourceName, '测试源', 'source field bookSourceName');
assertEq(source.bookSourceGroup, '分组', 'source field bookSourceGroup');
assertEq(source.searchUrl, 'https://example.com/search?q={{key}}', 'source field searchUrl');
assertEq(source.exploreUrl, 'https://example.com/explore', 'source field exploreUrl');
assertEq(source.loginUrl, 'https://example.com/login', 'source field loginUrl');
assertEq(source.header, '{"User-Agent":"UA"}', 'source field header');
assertEq(source.concurrentRate, '1000', 'source field concurrentRate');
assertEq(source.enabledCookieJar, true, 'source field enabledCookieJar');
assertEq(source.respondTime, 123, 'source field respondTime');
assertEq(source.weight, 5, 'source field weight');
source.bookSourceName = '改名尝试';
assertEq(source.bookSourceName, '测试源', 'source fields are read-only');
assertEq(source.getTag(), '测试源', 'source.getTag');
source.putConcurrent('2000');
assertEq(source.getConcurrentRate(), '2000', 'source.putConcurrent');
assertEq(sourceApi, source, 'sourceApi alias');
assertEq(sourceApi.bookSourceName, '测试源', 'sourceApi fields');

// Packages whitelist expansion.
assertEq(Packages.java.lang.Long.parseLong('42'), 42, 'Long.parseLong');
assertEq(Packages.java.lang.Double.parseDouble('1.25'), 1.25, 'Double.parseDouble');
assertEq(Packages.java.lang.Boolean.parseBoolean('true'), true, 'Boolean.parseBoolean');
assertEq(Packages.java.lang.Math.max(3, 9), 9, 'java.lang.Math forwards');
var arrayList = new Packages.java.util.ArrayList();
arrayList.add('a');
arrayList.add('b');
assertEq(arrayList.size(), 2, 'ArrayList size');
assertEq(arrayList.get(1), 'b', 'ArrayList get');
assertEq(arrayList[0], 'a', 'ArrayList index access');
arrayList.remove(0);
assertEq(arrayList.get(0), 'b', 'ArrayList remove index');
assertEq(JSON.stringify(arrayList), '["b"]', 'ArrayList JSON clean');
var linkedList = new Packages.java.util.LinkedList(['x']);
linkedList.addFirst('first');
linkedList.addLast('last');
assertEq(linkedList.getFirst(), 'first', 'LinkedList getFirst');
assertEq(linkedList.poll(), 'first', 'LinkedList poll');
var hashSet = new Packages.java.util.HashSet();
assertEq(hashSet.add('a'), true, 'HashSet add');
assertEq(hashSet.add('a'), false, 'HashSet dedupe');
assertEq(hashSet.size(), 1, 'HashSet size');
assert(hashSet.contains('a'), 'HashSet contains');
var linkedMap = new Packages.java.util.LinkedHashMap();
linkedMap.put('k', 'v');
assertEq(linkedMap.get('k'), 'v', 'LinkedHashMap get');
var nums = new Packages.java.util.ArrayList([3, 1, 2]);
Packages.java.util.Collections.sort(nums);
assertEq(JSON.stringify(nums), '[1,2,3]', 'Collections.sort numeric');
var uuid = Packages.java.util.UUID.randomUUID();
assert(/^[0-9a-f-]{36}$/.test(String(uuid)), 'UUID.randomUUID shape');
assertEq(String(Packages.java.util.UUID.fromString(String(uuid))), String(uuid), 'UUID.fromString');
var utilDate = new Packages.java.util.Date(0);
assertEq(utilDate.getTime(), 0, 'java.util.Date');
assertEq(Packages.java.net.URLEncoder.encode('a b&c', 'UTF-8'), 'a+b%26c', 'URLEncoder.encode');
assertEq(Packages.java.net.URLDecoder.decode('a+b%26c', 'UTF-8'), 'a b&c', 'URLDecoder.decode');
var pattern = Packages.java.util.regex.Pattern.compile('(\\d+)-(\\d+)');
var matcher = pattern.matcher('id 12-34 and 56-78');
assert(matcher.find(), 'Matcher.find');
assertEq(matcher.group(1), '12', 'Matcher.group(1)');
assertEq(matcher.groupCount(), 2, 'Matcher.groupCount');
assert(matcher.find(), 'Matcher.find second');
assertEq(matcher.group(0), '56-78', 'Matcher.group(0)');
assertEq(Packages.java.util.regex.Pattern.compile('\\d+').matcher('123').matches(),
  true, 'Matcher.matches');
assertEq(matcher.replaceAll('$2/$1'), 'id 34/12 and 78/56', 'Matcher.replaceAll');
var mac = Packages.javax.crypto.Mac.getInstance('HmacSHA256');
mac.init(new Packages.javax.crypto.spec.SecretKeySpec(
  java.strToBytes('key'), 'HmacSHA256'));
var macBytes = mac.doFinal(java.strToBytes('data'));
assertEq(java.bytesToStr([]) + macBytes.map(function (b) {
  return (b < 16 ? '0' : '') + b.toString(16);
}).join(''), __nodeCrypto.createHmac('sha256', 'key').update('data').digest('hex'),
  'Mac HmacSHA256 bytes exact');
var cipher = Packages.javax.crypto.Cipher.getInstance('AES/CBC/PKCS5Padding');
cipher.init(Packages.javax.crypto.Cipher.ENCRYPT_MODE,
  new Packages.javax.crypto.spec.SecretKeySpec(java.strToBytes('1234567890123456'), 'AES'),
  new Packages.javax.crypto.spec.IvParameterSpec(java.strToBytes('abcdef1234567890')));
var cipherBytes = cipher.doFinal(java.strToBytes('cipher text'));
var decipher = Packages.javax.crypto.Cipher.getInstance('AES/CBC/PKCS5Padding');
decipher.init(Packages.javax.crypto.Cipher.DECRYPT_MODE,
  new Packages.javax.crypto.spec.SecretKeySpec(java.strToBytes('1234567890123456'), 'AES'),
  new Packages.javax.crypto.spec.IvParameterSpec(java.strToBytes('abcdef1234567890')));
assertEq(java.bytesToStr(decipher.doFinal(cipherBytes)), 'cipher text', 'Cipher AES roundtrip');
var sdf = new Packages.java.text.SimpleDateFormat('yyyy-MM-dd HH:mm:ss');
var parsed = sdf.parse('2026-12-27 01:02:03');
assertEq(sdf.format(parsed), '2026-12-27 01:02:03', 'SimpleDateFormat roundtrip');
assertEq(Packages.android.text.TextUtils.isEmpty(''), true, 'TextUtils.isEmpty');
assertEq(Packages.android.text.TextUtils.join(',', ['a', 'b']), 'a,b', 'TextUtils.join');
assertEq(Packages.android.text.TextUtils.equals('a', 'a'), true, 'TextUtils.equals');
var doc = Packages.org.jsoup.Jsoup.parse(
  '<html><head><title>T</title></head><body><p>hi</p></body></html>');
assertEq(doc.title(), 'T', 'Jsoup.parse title');
assertEq(doc.select('p').size(), 1, 'Jsoup select forwards to getElements');
assertEq(doc.select('p').get(0).text(), 'hi', 'Jsoup select element text');
var bookSourceStub = new Packages.io.legado.app.data.entities.BookSource();
assert(bookSourceStub !== null && typeof bookSourceStub === 'object', 'BookSource probe stub');
assertEq(javax.crypto.Mac, Packages.javax.crypto.Mac, 'javax alias');
assertEq(org.jsoup.Jsoup, Packages.org.jsoup.Jsoup, 'org alias');
assert(typeof com === 'object', 'com alias');
// JavaImporter constructor arguments + with().
var importer = new JavaImporter(Packages.java.util, Packages.java.lang);
var importedSize = 0;
with (importer) {
  var importedList = new ArrayList();
  importedList.add('one');
  importedSize = importedList.size();
  assertEq(Long.parseLong('7'), 7, 'JavaImporter ctor imports java.lang');
}
assertEq(importedSize, 1, 'JavaImporter ctor imports java.util');
// importClass / importPackage globals.
importClass(Packages.java.util.HashSet);
assertEq(typeof HashSet, 'function', 'importClass global');
importPackage(Packages.java.net);
assertEq(URLEncoder.encode('a b'), 'a+b', 'importPackage global');
// Element children approximation (facade from getElement stub is a
// single <p>; build one through Jsoup document body instead).
var container = Packages.org.jsoup.Jsoup.parse(
  '<div><p>one</p><span>two</span><br></div>');
var kids = container.children();
assertEq(kids.size(), 1, 'document children top level');

var innerKids = kids.get(0).children();
assertEq(innerKids.size(), 3, 'element children split');
assertEq(innerKids.get(1).tagName(), 'span', 'element children tagName');
var shaDigest = Packages.java.security.MessageDigest.getInstance('SHA-256');
shaDigest.update(java.strToBytes('abc'));
assertEq(shaDigest.digest().map(function (b) {
  return (b < 16 ? '0' : '') + b.toString(16);
}).join(''), 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
  'MessageDigest SHA-256');
var classImporter = new JavaImporter();
classImporter.importClass(Packages.java.util.UUID);
assertEq(typeof classImporter.UUID, 'function', 'JavaImporter.importClass');
// Safe degradation when the host provides no source fields/resources.
delete globalThis.__moliSourceFields;
assertEq(source.bookSourceName, '', 'source field default without host fields');
assertEq(source.getTag(), 'https://example.com', 'getTag falls back to source key');
delete globalThis.__moliJsLibResources;
assertEq(java.getJsLibResource('data.txt'), null, 'getJsLibResource without resources');
process.stdout.write('MOLI_PASS ' + __assertCount + '\n');
''';

const String _regressionAssertions = r'''
// Pre-existing prelude behaviour must not regress.
var legacyMap = new Packages.java.util.HashMap();
legacyMap.put('k', 'v');
assertEq(legacyMap.get('k'), 'v', 'legacy HashMap');
var legacyBuilder = new Packages.java.lang.StringBuilder('ab');
legacyBuilder.append('c');
assertEq(String(legacyBuilder.toString()), 'abc', 'legacy StringBuilder');
assertEq(String(new Packages.java.math.BigInteger('123').multiply(
  new Packages.java.math.BigInteger('10'))), '1230', 'legacy BigInteger');
assertEq(java.md5Encode('abc'), '900150983cd24fb0d6963f7d28e17f72', 'legacy md5Encode');
assertEq(java.base64Decode(java.base64Encode('hello')), 'hello', 'legacy base64');
var legacySym = java.createSymmetricCrypto('AES/ECB/PKCS5Padding', '1234567890123456');
assertEq(legacySym.decryptBase64(legacySym.encryptBase64('old form')), 'old form',
  'legacy createSymmetricCrypto base64');
assertEq(legacySym.decryptHex(legacySym.encryptHex('old hex')), 'old hex',
  'legacy createSymmetricCrypto hex');
var legacyImporter = new JavaImporter();
legacyImporter.importPackage(Packages.java.util);
with (legacyImporter) {
  assertEq(typeof HashMap, 'function', 'legacy JavaImporter.importPackage');
}
assertEq(java.ajax('https://example.com/old'), 'ajax-body:https://example.com/old',
  'legacy java.ajax');
assertEq(source.getVariable(), '', 'legacy source.getVariable');
source.setVariable('var-value');
assertEq(source.getVariable(), 'var-value', 'legacy source.setVariable');
assertEq(typeof CryptoJS, 'object', 'CryptoJS global present');
process.stdout.write('MOLI_PASS ' + __assertCount + '\n');
''';
