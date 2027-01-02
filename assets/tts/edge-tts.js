// 微软 Edge 在线 TTS 规则：软件内置（batch302），设置「TTS 规则」可见可启停，不用导入、不用填 Key。
// 音色为 Edge 大声朗读接口官方列表全部中文音色，朗读页直接选。
// 需要软件含 moli.wsRequest（batch301 起）；旧版软件导入后合成会报错。
var config = {
  id: "edge-tts",
  name: "微软 Edge",
  type: "tts",
  fields: [],
  voiceLayout: { panel: { columns: 2 }, selection: { columns: 1 } },
  voices: [
    { id: "zh-CN-XiaoxiaoNeural", name: "晓晓", role: "female", description: "女声 · 温暖自然" },
    { id: "zh-CN-XiaoyiNeural", name: "晓伊", role: "female", description: "女声 · 活泼明快" },
    { id: "zh-CN-YunxiNeural", name: "云希", role: "male", description: "男声 · 阳光清爽" },
    { id: "zh-CN-YunyangNeural", name: "云扬", role: "narrator", description: "男声 · 专业播报" },
    { id: "zh-CN-YunjianNeural", name: "云健", role: "male", description: "男声 · 浑厚有力" },
    { id: "zh-CN-YunxiaNeural", name: "云夏", role: "male", description: "男声 · 少年感" },
    { id: "zh-CN-liaoning-XiaobeiNeural", name: "晓北（东北）", role: "female", description: "女声 · 东北口音" },
    { id: "zh-CN-shaanxi-XiaoniNeural", name: "晓妮（陕西）", role: "female", description: "女声 · 陕西口音" },
    { id: "zh-TW-HsiaoChenNeural", name: "晓臻（台湾）", role: "female", description: "女声 · 台湾口音" },
    { id: "zh-TW-HsiaoYuNeural", name: "晓雨（台湾）", role: "female", description: "女声 · 台湾口音" },
    { id: "zh-TW-YunJheNeural", name: "云哲（台湾）", role: "male", description: "男声 · 台湾口音" },
    { id: "zh-HK-HiuGaaiNeural", name: "晓佳（粤语）", role: "female", description: "女声 · 粤语" },
    { id: "zh-HK-HiuMaanNeural", name: "晓曼（粤语）", role: "female", description: "女声 · 粤语" },
    { id: "zh-HK-WanLungNeural", name: "云龙（粤语）", role: "male", description: "男声 · 粤语" },
  ],
};

var EDGE_TOKEN = "6A5AA1D4EAFF4E9FB37E23D68491D6F4";
var EDGE_VERSION = "143.0.3650.75";

function edgeUuid() {
  var bytes = new Uint8Array(16);
  crypto.getRandomValues(bytes);
  var out = "";
  for (var i = 0; i < 16; i++) out += ("0" + bytes[i].toString(16)).slice(-2);
  return out;
}

function edgeDate() {
  var d = new Date();
  var days = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"];
  var mons = ["Jan", "Feb", "Mar", "Apr", "May", "Jun",
    "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
  function p(n) { return ("0" + n).slice(-2); }
  return days[d.getUTCDay()] + " " + mons[d.getUTCMonth()] + " " +
    p(d.getUTCDate()) + " " + d.getUTCFullYear() + " " +
    p(d.getUTCHours()) + ":" + p(d.getUTCMinutes()) + ":" +
    p(d.getUTCSeconds()) + " GMT+0000 (Coordinated Universal Time)";
}

// Sec-MS-GEC v2 令牌：CS64 + 带版权前缀的 SHA-256，与软件内置
// Edge 客户端同一算法（2026-10 起服务端只认 v2）。
var EDGE_COEFF = [
  [0xE82E91B1, 0xB32700D0], [0x44DE24C6, 0x88DFF51D],
  [0x3BEB65BC, 0x29514038], [0xC89C5933, 0xB328CBDF],
  [0x8D1EC211, 0xD405B4D5], [0x314EF5D5, 0x26E55F3C],
  [0xE92491B1, 0x607801C6], [0xF0A5B9D5, 0x82B2C1FB],
  [0x06064CF3, 0xFA51A3DA], [0xDA79FA60, 0x207CC464],
  [0xBED20560, 0x3C3C74F3], [0x89F9C9F8, 0xD2D14B61],
  [0x35FA38C6, 0xBB04A2C1], [0xCB49E3C6, 0xC5626167],
].map(function (pair) { return [pair[0] | 0, pair[1] | 0]; });

function edgeRol16(x) { return ((x << 16) | (x >>> 16)) | 0; }

function edgeCs64(data, digest) {
  function le32(o) {
    return (digest[o] | (digest[o + 1] << 8) |
      (digest[o + 2] << 16) | (digest[o + 3] << 24)) | 0;
  }
  var keyA = le32(0) | 1;
  var keyB = le32(4) | 1;
  var factors = [Math.imul(keyA, 0x82893933 | 0),
    Math.imul(keyB, 0x82893933 | 0)];
  var terms = [];
  var offsets = [];
  EDGE_COEFF.forEach(function (pair, i) {
    terms.push(Math.imul(pair[0], factors[i % 2]));
    offsets.push(pair[1]);
  });
  var prefixed = new Uint8Array(data.length + 1);
  prefixed.set(data, 1);
  var wordCount = Math.ceil(prefixed.length / 4);
  var words = new Array(wordCount % 2 === 1 ? wordCount + 1 : wordCount).fill(0);
  for (var i = 0; i < wordCount; i++) {
    var w = 0;
    for (var j = 0; j < 4; j++) {
      var at = i * 4 + j;
      if (at < prefixed.length) w |= prefixed[at] << (j * 8);
    }
    words[i] = w | 0;
  }
  words.forEach(function (word, idx) {
    var term = Math.imul(word, idx % 2 === 0 ? keyA : keyB);
    var offset = Math.imul(edgeRol16(word),
      idx % 2 === 0 ? (0xEF0569FB | 0) : (0xC31713DB | 0));
    if (idx === 0) {
      term = (term + Math.imul(0xF2F90B1A | 0, factors[0])) | 0;
      offset = (offset + 0x0B1A0000) | 0;
    }
    terms.push(term);
    offsets.push(offset);
  });
  var swapAcc = 0;
  var swapLast = 0;
  var state = 0;
  var acc = 0;
  for (var k = 0; k < terms.length; k += 2) {
    var x = terms[k];
    var y = terms[k + 1];
    var t = edgeRol16((offsets[k] + x) | 0);
    var q = Math.imul(t, 0x76F50F34);
    swapAcc = (swapAcc + Math.imul(edgeRol16(q), 0xC3EFEA97 | 0) + q) | 0;
    t = edgeRol16((offsets[k + 1] + y) | 0);
    q = Math.imul(t, 0x1881CE3C);
    swapLast = (Math.imul(edgeRol16(q), 0x35BD1EC9) + q) | 0;
    swapAcc = (swapAcc + swapLast) | 0;
    state = (Math.imul(state, keyA) + x) | 0;
    [0xCF98B111, 0x87085B9F, 0x12CEB96D, 0x257E1D83].forEach(function (c) {
      state = Math.imul(edgeRol16(state), c | 0);
    });
    acc = (acc + state) | 0;
    t = (Math.imul(state, keyB) + y) | 0;
    t = Math.imul(edgeRol16(t), 0xA27416F5 | 0);
    t = Math.imul(edgeRol16(t), 0xD38396FF | 0);
    state = Math.imul(
      edgeRol16(Math.imul(edgeRol16(t), 0x7C932B89)), 0xBFA49F69 | 0);
    acc = (acc + state) | 0;
  }
  var out = new Uint8Array(8);
  var view = new DataView(out.buffer);
  view.setInt32(0, (swapLast ^ state) | 0, true);
  view.setInt32(4, (swapAcc ^ acc) | 0, true);
  return out;
}

function edgeHex(bytes) {
  var out = "";
  for (var i = 0; i < bytes.length; i++) {
    out += ("0" + bytes[i].toString(16)).slice(-2);
  }
  return out.toUpperCase();
}

async function edgeSecMsGec() {
  var ticks = Math.floor(Date.now() / 1000) + 11644473600;
  ticks -= ticks % 300;
  // ticks * 10^7 超过 JS 安全整数，用 BigInt 拼 exact 字符串。
  var payloadText = (BigInt(ticks) * 10000000n).toString() + EDGE_TOKEN;
  var payload = new TextEncoder().encode(payloadText);
  var prefix = new TextEncoder().encode(
    "Copyright (C) Microsoft Corporation. All rights reserved.");
  var joined = new Uint8Array(prefix.length + payload.length);
  joined.set(prefix, 0);
  joined.set(payload, prefix.length);
  var digest = new Uint8Array(
    await crypto.subtle.digest("SHA-256", joined));
  return edgeHex(edgeCs64(payload, digest)) + "-" + edgeHex(digest);
}

function edgeEscapeSsml(text) {
  return String(text)
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&apos;")
    .replace(/[\u0000-\u0008\u000B\u000C\u000E-\u001F]/g, " ");
}

async function synthesize({ text, voice, role }) {
  var preset = {
    narrator: "zh-CN-YunyangNeural",
    male: "zh-CN-YunxiNeural",
    female: "zh-CN-XiaoxiaoNeural",
    unknown: "zh-CN-YunyangNeural",
  };
  var known = {};
  config.voices.forEach(function (v) { known[v.id] = true; });
  var voiceName = known[voice] ? voice : (preset[voice] || preset[role] ||
    preset.narrator);
  if (typeof moli === "undefined" || !moli.wsRequest) {
    throw new Error("当前软件版本不支持 moli.wsRequest，请更新软件后再用微软 Edge 规则");
  }
  var url = "wss://speech.platform.bing.com/consumer/speech/synthesize" +
    "/readaloud/edge/v1?TrustedClientToken=" + EDGE_TOKEN +
    "&Sec-MS-GEC=" + (await edgeSecMsGec()) +
    "&Sec-MS-GEC-Version=2-" + EDGE_VERSION +
    "&ConnectionId=" + edgeUuid();
  var date = edgeDate();
  var ssml = "<speak version='1.0' " +
    "xmlns='http://www.w3.org/2001/10/synthesis' xml:lang='en-US'>" +
    "<voice name='" + voiceName + "'>" +
    "<prosody pitch='+0Hz' rate='+0%' volume='+0%'>" +
    edgeEscapeSsml(text) +
    "</prosody></voice></speak>";
  var result = await moli.wsRequest({
    url: url,
    headers: {
      "User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) " +
        "AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 " +
        "Safari/537.36 Edg/143.0.0.0",
      Origin: "chrome-extension://jdiccldimpdaibmpdkjnbmckianbfold",
      Pragma: "no-cache",
      "Cache-Control": "no-cache",
      "Accept-Language": "en-US,en;q=0.9",
      Cookie: "muid=" + edgeUuid().toUpperCase() + ";",
    },
    messages: [
      "X-Timestamp:" + date + "\r\n" +
        "Content-Type:application/json; charset=utf-8\r\n" +
        "Path:speech.config\r\n\r\n" +
        "{\"context\":{\"synthesis\":{\"audio\":{" +
        "\"metadataoptions\":{\"sentenceBoundaryEnabled\":\"false\"," +
        "\"wordBoundaryEnabled\":\"false\"}," +
        "\"outputFormat\":\"audio-24khz-48kbitrate-mono-mp3\"}}}}",
      "X-RequestId:" + edgeUuid() + "\r\n" +
        "Content-Type:application/ssml+xml\r\n" +
        "X-Timestamp:" + date + "Z\r\n" +
        "Path:ssml\r\n\r\n" + ssml,
    ],
    stopIncludes: "Path:turn.end",
    timeoutMs: 60000,
  });
  var chunks = [];
  var total = 0;
  (result.frames || []).forEach(function (frame) {
    if (frame.type !== "binary" || !frame.dataBase64) return;
    var binary = atob(frame.dataBase64);
    var bytes = new Uint8Array(binary.length);
    for (var i = 0; i < binary.length; i++) bytes[i] = binary.charCodeAt(i);
    if (bytes.length < 2) return;
    var headerLength = (bytes[0] << 8) | bytes[1];
    if (bytes.length <= 2 + headerLength) return;
    var header = new TextDecoder().decode(
      bytes.subarray(2, 2 + headerLength));
    if (header.indexOf("Path:audio") < 0) return;
    var audio = bytes.subarray(2 + headerLength);
    chunks.push(audio);
    total += audio.length;
  });
  if (!total) throw new Error("微软语音没有返回音频");
  var merged = new Uint8Array(total);
  var offset = 0;
  chunks.forEach(function (chunk) {
    merged.set(chunk, offset);
    offset += chunk.length;
  });
  var binary = "";
  for (var i = 0; i < merged.length; i += 0x8000) {
    binary += String.fromCharCode.apply(
      null, merged.subarray(i, i + 0x8000));
  }
  return { dataBase64: btoa(binary), format: "mp3" };
}
