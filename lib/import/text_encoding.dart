import 'dart:convert';
import 'dart:typed_data';

import 'package:fast_gbk/fast_gbk.dart';

import 'diagnostic_log.dart';
import 'parsed_book.dart';

part 'text_encoding_tables.dart';

/// Encoding detection/decoding for imported TXT books.
///
/// Supported: UTF-8, UTF-16LE/BE, UTF-32LE/BE (BOM or zero-lane pattern),
/// GBK/GB18030 (including four-byte sequences), Big5, and windows-1252
/// for mostly-ASCII western text. When several legacy encodings could
/// claim the same bytes (GBK vs Big5 overlap heavily), the candidates are
/// scored by how much of the decoded text looks like real Chinese prose
/// instead of silently picking one and shelving mojibake. If every
/// candidate decodes to mostly replacement/control/private-use noise the
/// import is rejected with a clear message rather than storing garbage.
String decodeBookText(Uint8List bytes) {
  if (bytes.isEmpty) return '';

  // --- Explicit BOMs. UTF-32LE's BOM starts with UTF-16LE's, so the
  // four-byte marks must be tested first.
  if (bytes.length >= 4 &&
      bytes[0] == 0xFF &&
      bytes[1] == 0xFE &&
      bytes[2] == 0x00 &&
      bytes[3] == 0x00) {
    return _checked(
      _decodeUtf32(bytes.sublist(4), littleEndian: true),
      'UTF-32',
    );
  }
  if (bytes.length >= 4 &&
      bytes[0] == 0x00 &&
      bytes[1] == 0x00 &&
      bytes[2] == 0xFE &&
      bytes[3] == 0xFF) {
    return _checked(
      _decodeUtf32(bytes.sublist(4), littleEndian: false),
      'UTF-32',
    );
  }
  if (bytes.length >= 3 &&
      bytes[0] == 0xEF &&
      bytes[1] == 0xBB &&
      bytes[2] == 0xBF) {
    return _checked(
      _stripBom(utf8.decode(bytes.sublist(3), allowMalformed: true)),
      'UTF-8',
    );
  }
  if (bytes.length >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE) {
    return _checked(
      _stripBom(_decodeUtf16(bytes.sublist(2), littleEndian: true)),
      'UTF-16',
    );
  }
  if (bytes.length >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF) {
    return _checked(
      _stripBom(_decodeUtf16(bytes.sublist(2), littleEndian: false)),
      'UTF-16',
    );
  }

  // --- BOM-less UTF-32: BMP text leaves two zero lanes in every group
  // of four bytes.
  final utf32 = _sniffUtf32(bytes);
  if (utf32 != null) {
    return _checked(_decodeUtf32(bytes, littleEndian: utf32), 'UTF-32');
  }

  // --- BOM-less UTF-16: many zero bytes in one lane.
  if (bytes.length >= 8) {
    var evenZeros = 0;
    var oddZeros = 0;
    final sample = bytes.length.clamp(0, 4096);
    for (var i = 0; i + 1 < sample; i += 2) {
      if (bytes[i] == 0) evenZeros++;
      if (bytes[i + 1] == 0) oddZeros++;
    }
    final pairs = sample ~/ 2;
    if (pairs > 0 && oddZeros / pairs > 0.35 && evenZeros / pairs < 0.1) {
      return _checked(
        _stripBom(_decodeUtf16(bytes, littleEndian: true)),
        'UTF-16',
      );
    }
    if (pairs > 0 && evenZeros / pairs > 0.35 && oddZeros / pairs < 0.1) {
      return _checked(
        _stripBom(_decodeUtf16(bytes, littleEndian: false)),
        'UTF-16',
      );
    }
  }

  // --- Strict UTF-8 wins outright; real UTF-8 Chinese is unambiguous.
  // Sniff head/middle/tail slices first (1.0.6): a GBK book used to
  // pay a full-file strict decode attempt that throws, on top of the
  // legacy decode. Slices are cut on newline boundaries, which are
  // character boundaries in UTF-8, so a valid UTF-8 book can never
  // fail the sniff; an invalid slice proves it is not UTF-8.
  if (_utf8SniffPasses(bytes)) {
    try {
      return _checked(
        _stripBom(utf8.decode(bytes, allowMalformed: false)),
        'UTF-8',
      );
    } on FormatException {
      // Sample was clean but the body is not: legacy candidates.
    } on BookImportException {
      rethrow;
    }
  }

  // --- Legacy candidates, scored against each other.
  final sample = _legacySample(bytes);
  final candidates = <_Candidate>[
    _scoreCandidate('GB18030', _decodeGb18030(sample), _simplifiedSet),
    _scoreCandidate('Big5', _decodeBig5(sample), _traditionalSet),
    if (_asciiRatio(sample) > 0.85)
      _scoreCandidate('windows-1252', _decodeWindows1252(sample), const {}),
  ]..sort((a, b) => b.score.compareTo(a.score));
  final best = candidates.first;
  if (best.garbleRatio > 0.02 || best.score <= 0) {
    throw BookImportException(
      '无法识别这个 TXT 的编码，解出来会是乱码。'
      '请把文件另存为 UTF-8 或 GBK 编码后重新导入',
    );
  }
  // Decode the whole file with the winning codec (the sample above only
  // decided which one). A whole-file garble check still applies: a clean
  // head followed by binary junk must not slip through.
  final full = switch (best.name) {
    'Big5' => _decodeBig5(bytes),
    'windows-1252' => _decodeWindows1252(bytes),
    _ => _decodeGb18030(bytes),
  };
  return _checked(full.text, best.name, invalid: full.invalid);
}

/// Decodes one EPUB text entry (container/OPF/nav/NCX/XHTML/CSS).
///
/// EPUBs in the wild are not all UTF-8: older Chinese tooling emits
/// GBK/GB2312 (sometimes honestly declared in the XML prolog,
/// sometimes mislabelled UTF-8). Decoding those with
/// `utf8.decode(allowMalformed: true)` — the old behaviour —
/// shelved silent mojibake. Now:
/// * a declared legacy encoding (XML `encoding=` / HTML
///   `charset=`), a UTF-16/32 BOM, or bytes that are not strict
///   UTF-8 go through the same scored recogniser as TXT
///   ([decodeBookText]: GB18030/Big5/windows-1252/UTF-16/32);
/// * clean UTF-8 (the overwhelming majority) takes the strict
///   fast path, byte-identical to before;
/// * when no candidate decodes cleanly, [strict] entries (markup,
///   OPF, chapters) throw a clear [BookImportException] instead of
///   storing garble, while non-strict entries (CSS/SVG, where a
///   garbled comment is harmless) log and degrade to lossy UTF-8.
String decodeEpubText(Uint8List bytes, {bool strict = true}) {
  if (bytes.isEmpty) return '';
  final declared = _declaredMarkupEncoding(bytes);
  final hasWideBom =
      (bytes.length >= 2 &&
          ((bytes[0] == 0xFF && bytes[1] == 0xFE) ||
              (bytes[0] == 0xFE && bytes[1] == 0xFF))) ||
      (bytes.length >= 4 &&
          bytes[0] == 0x00 &&
          bytes[1] == 0x00 &&
          bytes[2] == 0xFE &&
          bytes[3] == 0xFF);
  if (!hasWideBom && !_isLegacyEncodingName(declared)) {
    try {
      return _stripBom(utf8.decode(bytes, allowMalformed: false));
    } on FormatException {
      // Mislabelled or undeclared legacy bytes: recogniser below.
    }
  }
  try {
    return decodeBookText(bytes);
  } on BookImportException catch (error) {
    logMoliDegradation(
      'EPUB text entry encoding unrecognised '
      '(declared: ${declared ?? 'none'}, strict: $strict)',
      error,
    );
    if (strict) {
      throw BookImportException(
        '这本 EPUB 的文本编码无法识别（可能是 GBK/Big5 之外的编码），'
        '为避免乱码已停止导入，请用其他工具转成 UTF-8 后重试',
      );
    }
    return _stripBom(utf8.decode(bytes, allowMalformed: true));
  }
}

/// Encoding named by the XML prolog (`<?xml ... encoding="gbk"?>`)
/// or an HTML `<meta charset=...>`, lower-cased; null when absent.
/// Only the ASCII head is inspected — the declaration itself is
/// ASCII in every encoding we support.
String? _declaredMarkupEncoding(Uint8List bytes) {
  final headLength = bytes.length > 1024 ? 1024 : bytes.length;
  final head = String.fromCharCodes([
    for (var i = 0; i < headLength; i++) bytes[i] < 0x80 ? bytes[i] : 0x20,
  ]).toLowerCase();
  final xmlDecl = RegExp(r"""encoding\s*=\s*["']([\w.\-]+)["']""")
      .firstMatch(head);
  if (xmlDecl != null) return xmlDecl.group(1);
  final meta = RegExp(r"""charset\s*=\s*["']?([\w.\-]+)""").firstMatch(head);
  return meta?.group(1);
}

bool _isLegacyEncodingName(String? name) {
  if (name == null) return false;
  return !(name == 'utf-8' ||
      name == 'utf8' ||
      name == 'us-ascii' ||
      name == 'ascii');
}

final Set<int> _cjkPunctuation = '，。！？：；、·…—「」『』《》〈〉【】“”‘’'.codeUnits.toSet();

class _Decoded {
  const _Decoded(this.text, this.invalid);
  final String text;

  /// Byte sequences that had no mapping (rendered as U+FFFD).
  final int invalid;
}

class _Candidate {
  const _Candidate(this.name, this.score, this.garbleRatio);
  final String name;
  final double score;
  final double garbleRatio;
}

/// Scoring sample: head + middle + tail slices (cut on ASCII boundaries
/// where possible) so a long book is judged by its body, not just its
/// preamble, without decoding megabytes three times.
Uint8List _legacySample(Uint8List bytes) {
  const slice = 64 * 1024;
  if (bytes.length <= slice * 3) return bytes;
  final out = BytesBuilder(copy: false);
  void add(int start) {
    var s = start;
    // Back up to a newline so a slice does not start mid-character.
    while (s > 0 && bytes[s] != 0x0A && start - s < 4096) {
      s--;
    }
    if (bytes[s] == 0x0A) s++;
    out.add(
      Uint8List.sublistView(bytes, s, (s + slice).clamp(0, bytes.length)),
    );
    out.addByte(0x0A);
  }

  add(0);
  add(bytes.length ~/ 2);
  add(bytes.length - slice);
  return out.takeBytes();
}

/// Head/middle/tail UTF-8 validity sniff. Each slice is trimmed to
/// newline boundaries (character boundaries in UTF-8 and in the
/// legacy encodings, whose trail bytes are never 0x0A), so slices
/// never split a character. Returns false only when a slice is
/// provably not UTF-8; inconclusive books (no newlines, tiny files)
/// return true and take the full strict decode as before.
bool _utf8SniffPasses(Uint8List bytes) {
  const slice = 32 * 1024;
  if (bytes.length <= slice * 2) return true;
  bool sliceValid(int start, int end) {
    var s = start;
    var e = end.clamp(0, bytes.length);
    if (s > 0) {
      // Start just after the first newline in the window.
      final nl = bytes.indexOf(0x0A, s);
      if (nl < 0 || nl + 1 >= e) return true; // inconclusive
      s = nl + 1;
    }
    if (e < bytes.length) {
      // End at the last newline in the window.
      var nl = e - 1;
      while (nl > s && bytes[nl] != 0x0A) {
        nl--;
      }
      if (bytes[nl] != 0x0A) return true; // inconclusive
      e = nl;
    }
    if (e <= s) return true;
    try {
      utf8.decode(Uint8List.sublistView(bytes, s, e));
      return true;
    } on FormatException {
      return false;
    }
  }

  return sliceValid(0, slice) &&
      sliceValid(bytes.length ~/ 2, bytes.length ~/ 2 + slice) &&
      sliceValid(bytes.length - slice, bytes.length);
}

double _asciiRatio(Uint8List bytes) {
  if (bytes.isEmpty) return 1;
  var ascii = 0;
  for (final b in bytes) {
    if (b < 0x80) ascii++;
  }
  return ascii / bytes.length;
}

// Frequent characters shared by both scripts plus script-distinctive
// ones. A GBK file mis-decoded as Big5 (or vice versa) yields valid but
// essentially random CJK, which almost never hits these.
const String _sharedCommon =
    '的一是了不在有他这中大来上国个到说们为子和你地出道也时年得就那要下以生会自着去之过家学对可她里后小么心多天而能好都然没日于起还发成事只作当想看文无开手十用主行方又如前所本见经头面公同三已老从动两长知民样现分将外但身些与高意进把法此好应';
const String _simplifiedCommon =
    '$_sharedCommon这国时们个为来对开关系现发经还进过运远边达选适逻郑邓邮邻里钟钢钱铁银铜镜门问间闻阅队阳阴阵阶阻际陆陈随难雪云电雾静非面革音页顶项顺须顾顿领频题颜风飞饭饮馆马验骑惊鱼鸟鸡鸣黄黑默龙龟书画写军农冯冲决况冻净凉减凑几凤凭凯击凿刘则刚创删别剂剑剧劝办务动劲劳势勋匀勾勿化北区医华协单卖卢卫却厂厅历厉压厌参双变叙叠号叹后向吕吗听启吴员周味呼命咄和响哑哗哟哩哪哭哲哩唠唐唧售唯唱商啊啧啪啰啸啼喳喵喷喽嗓嗔嗡嗯嗜嗝嗞嗤嗥嗦嗨嗪嗬嗯嗲嗳嗵嗷嘀嘁嘂嘃嘄嘅嘆嘇嘈嘉嘊嘋嘌嘍嘎嘏嘐嘑嘒嘓嘔嘕嘖嘗嘘嘙嘚嘛嘜嘝嘞嘟嘠嘡嘢嘣嘤嘥嘦嘧嘨嘩嘪嘫嘬嘭嘮嘯嘰嘱嘲嘳嘴嘵嘶嘷嘸嘹嘺嘻嘼嘽嘾嘿噀噁噂噃噄噅噆噇噈噉噊噋噌噍噎噏噐噑噒噓噔噕噖噗噘噙噚噛噜噝噞噟噠噡噢噣噤噥噦噧噩噪噫噬噭噮噯噰噱噲噳噴噵噶噷噸噹噺噻噼噽噾噿嚀嚁嚂嚃嚄嚅嚆嚇嚈嚉嚊嚋嚌嚍嚎嚏嚐嚑嚒嚓嚔嚕嚖嚗嚘嚙嚚嚛嚜嚝嚞嚟嚠嚡嚢嚣嚤嚥嚦嚧嚨嚩嚪嚫嚬嚭嚮嚯嚰嚱嚲嚳嚴嚵嚶嚷嚸嚹嚺嚻嚼嚽嚾嚿囀囁囂囃囄囅囆囇囈囉囊囋囌囍囎囏囐囑囒囓囔囕囖囗囘囙囚四囜囝回囟因囡团囤囥囦囧囨囩囪囫囬园囮囯困囱囲図囵囶囷囸囹固囻囼国图囿圀圁圂圃圄圅圆圇圈圉圊國圌圍圎圏圐圑園圓圔圕圖圗團圙圚圛圜圝圞土圠圡圢圣圤圥圦圧在圩圪圫圬圭圮圯地圱圲圳圴圵圶圷圸圹场圻圼圽圾圿';
const String _traditionalCommon =
    '$_sharedCommon這國時們個為來對開關係現發經還進過運遠邊達選適邏鄭鄧郵鄰裡鐘鋼錢鐵銀銅鏡門問間聞閱隊陽陰陣階阻際陸陳隨難雪雲電霧靜非面革音頁頂項順須顧頓領頻題顏風飛飯飲館馬驗騎驚魚鳥雞鳴黃黑默龍龜書畫寫軍農馮衝決況凍淨涼減湊幾鳳憑凱擊鑿劉則剛創刪別劑劍劇勸辦務動勁勞勢勳勻勾勿化北區醫華協單賣盧衛卻廠廳歷厲壓厭參雙變敘疊號嘆後向呂嗎聽啟吳員週味呼命咄和響啞嘩喲哩哪哭哲哩嘮唐嘰售唯唱商啊嘖啪囉嘯啼喳喵噴嘍嗓嗔嗡嗯嗜嗝嗞嗤嗥嗦嗨嗪嗬嗯嗲噯嗵嗷嘀嘁嘂嘃嘄嘅嘆嘇嘈嘉嘊嘋嘌嘍嘎嘏嘐嘑嘒嘓嘔嘕嘖嘗嘘嘙嘚嘛嘜嘝嘞嘟嘠嘡嘢嘣嚶嘥嘦嘧嘨嘩嘪嘫嘬嘭嘮嘯嘰嘱嘲嘳嘴嘵嘶嘷嘸嘹嘺嘻嘼嘽嘾嘿噀噁噂噃噄噅噆噇噈噉噊噋噌噍噎噏噐噑噒噓噔噕噖噗噘噙噚噛嚕嘝噞噟噠噡噢噣噤噥噦噧噩噪噫噬噭噮噯噰噱噲噳噴噵噶噷噸噹噺噻噼噽噾噿嚀嚁嚂嚃嚄嚅嚆嚇嚈嚉嚊嚋嚌嚍嚎嚏嚐嚑嚒嚓嚔嚕嚖嚗嚘嚙嚚嚛嚜嚝嚞嚟嚠嚡嚢嚣嚤嚥嚦嚧嚨嚩嚪嚫嚬嚭嚮嚯嚰嚱嚲嚳嚴嚵嚶嚷嚸嚹嚺嚻嚼嚽嚾嚿囀囁囂囃囄囅囆囇囈囉囊囋囌囍囎囏囐囑囒囓囔囕囖囗囘囙囚四囜囝回囟因囡團囤囥囦囧囨囩囪囫囬園囮囯困囱囲図囵囶囷囸囹固囻囼國圖囿圀圁圂圃圄圅圓圇圈圉圊國圌圍圎圏圐圑園圓圔圕圖圗團圙圚圛圜圝圞土圠圡圢聖圤圥圦圧在圩圪圫圬圭圮圯地圱圲圳圴圵圶圷圸圹場圻圼圽圾圿';

// Built once; rebuilding these sets from the long common-character
// strings on every import was pure waste.
final Set<int> _simplifiedSet = _simplifiedCommon.codeUnits.toSet();
final Set<int> _traditionalSet = _traditionalCommon.codeUnits.toSet();

_Candidate _scoreCandidate(String name, _Decoded decoded, Set<int> commonSet) {
  final text = decoded.text;
  if (text.isEmpty) return _Candidate(name, -1, 1);
  var commonHits = 0;
  var cjk = 0;
  var punctuation = 0;
  var garble = decoded.invalid;
  var asciiLetters = 0;
  for (final unit in text.codeUnits) {
    if (commonSet.contains(unit)) commonHits++;
    if (unit >= 0x4E00 && unit <= 0x9FFF) cjk++;
    if (unit == 0xFFFD ||
        (unit < 0x20 && unit != 0x09 && unit != 0x0A && unit != 0x0D) ||
        (unit >= 0x7F && unit <= 0x9F) ||
        (unit >= 0xE000 && unit <= 0xF8FF)) {
      garble++;
    }
    if (_cjkPunctuation.contains(unit)) {
      punctuation++;
    }
    if ((unit >= 0x41 && unit <= 0x5A) || (unit >= 0x61 && unit <= 0x7A)) {
      asciiLetters++;
    }
  }
  final length = text.length;
  final score =
      (commonHits * 4 +
          cjk +
          punctuation * 2 +
          asciiLetters * 0.5 -
          garble * 24) /
      length;
  return _Candidate(name, score, garble / length);
}

/// Rejects decoded text that is mostly noise. A few stray replacement or
/// private-use characters occur in real books and are tolerated.
String _checked(String text, String encoding, {int invalid = 0}) {
  final stripped = _stripBom(text);
  if (stripped.isEmpty) return stripped;
  var garble = invalid;
  for (final unit in stripped.codeUnits) {
    if (unit == 0xFFFD ||
        (unit < 0x20 && unit != 0x09 && unit != 0x0A && unit != 0x0D) ||
        (unit >= 0x7F && unit <= 0x9F)) {
      garble++;
    }
  }
  if (garble / stripped.length > 0.02 && garble > 8) {
    throw BookImportException(
      // Neutral wording: this check also runs for EPUB text
      // entries via decodeEpubText, not only TXT files.
      '这本书的$encoding内容疑似损坏或乱码，已停止导入。'
      '请确认文件完整，或另存为 UTF-8 后重新导入',
    );
  }
  return stripped;
}

String _stripBom(String value) =>
    value.startsWith('\uFEFF') ? value.substring(1) : value;

bool? _sniffUtf32(Uint8List bytes) {
  if (bytes.length < 16) return null;
  final sample = bytes.length.clamp(0, 4096) & ~3;
  var le = 0;
  var be = 0;
  var groups = 0;
  for (var i = 0; i + 3 < sample; i += 4) {
    groups++;
    if (bytes[i + 2] == 0 && bytes[i + 3] == 0 && bytes[i + 1] != 0) le++;
    if (bytes[i] == 0 && bytes[i + 1] == 0 && bytes[i + 2] != 0) be++;
  }
  if (groups == 0) return null;
  if (le / groups > 0.3 && be == 0) return true;
  if (be / groups > 0.3 && le == 0) return false;
  return null;
}

String _decodeUtf32(Uint8List bytes, {required bool littleEndian}) {
  final data = ByteData.sublistView(bytes);
  final count = bytes.length ~/ 4;
  final runes = List<int>.filled(count, 0);
  for (var n = 0; n < count; n++) {
    final i = n * 4;
    final cp = littleEndian
        ? data.getUint32(i, Endian.little)
        : data.getUint32(i);
    runes[n] = (cp > 0x10FFFF || (cp >= 0xD800 && cp <= 0xDFFF)) ? 0xFFFD : cp;
  }
  return String.fromCharCodes(runes);
}

String _decodeUtf16(Uint8List bytes, {required bool littleEndian}) {
  final data = ByteData.sublistView(bytes);
  final count = bytes.length ~/ 2;
  final units = Uint16List(count);
  for (var n = 0; n < count; n++) {
    units[n] = littleEndian
        ? data.getUint16(n * 2, Endian.little)
        : data.getUint16(n * 2);
  }
  return String.fromCharCodes(units);
}

/// GB18030: ASCII, 0x80 = €, two-byte GBK (via fast_gbk) and the
/// four-byte range that covers all of Unicode.
///
/// Fast path (1.0.6): decode in ~512 KB chunks cut on newline
/// boundaries (0x0A is never a GBK trail byte nor part of a four-byte
/// sequence, so chunks never split a character). A chunk whose bulk
/// GBK decode contains no U+FFFD is provably exact — 0x80, four-byte
/// sequences and invalid pairs all surface as U+FFFD in the bulk
/// decoder — so the per-byte scan only runs on chunks that actually
/// contain something unusual. A clean GBK novel therefore decodes at
/// bulk speed instead of paying a Dart loop over every byte.
_Decoded _decodeGb18030(Uint8List bytes) {
  const chunkTarget = 512 * 1024;
  if (bytes.length <= chunkTarget) return _decodeGb18030Precise(bytes);
  final out = StringBuffer();
  var invalid = 0;
  var start = 0;
  while (start < bytes.length) {
    var end = start + chunkTarget;
    if (end >= bytes.length) {
      end = bytes.length;
    } else {
      final nl = bytes.indexOf(0x0A, end);
      end = nl < 0 ? bytes.length : nl + 1;
    }
    final chunk = Uint8List.sublistView(bytes, start, end);
    final decoded = gbk.decode(chunk, allowMalformed: true);
    if (!decoded.contains('\uFFFD')) {
      out.write(decoded);
    } else {
      final precise = _decodeGb18030Precise(chunk);
      out.write(precise.text);
      invalid += precise.invalid;
    }
    start = end;
  }
  return _Decoded(out.toString(), invalid);
}

_Decoded _decodeGb18030Precise(Uint8List bytes) {
  final out = StringBuffer();
  var invalid = 0;
  var runStart = 0;
  var i = 0;

  void flushRun(int end) {
    if (end <= runStart) return;
    final decoded = gbk.decode(
      Uint8List.sublistView(bytes, runStart, end),
      allowMalformed: true,
    );
    var at = decoded.indexOf('\uFFFD');
    while (at >= 0) {
      invalid++;
      at = decoded.indexOf('\uFFFD', at + 1);
    }
    out.write(decoded);
  }

  while (i < bytes.length) {
    final b1 = bytes[i];
    if (b1 == 0x80) {
      flushRun(i);
      out.write('€');
      i++;
      runStart = i;
      continue;
    }
    if (b1 >= 0x81 &&
        b1 <= 0xFE &&
        i + 3 < bytes.length &&
        bytes[i + 1] >= 0x30 &&
        bytes[i + 1] <= 0x39 &&
        bytes[i + 2] >= 0x81 &&
        bytes[i + 2] <= 0xFE &&
        bytes[i + 3] >= 0x30 &&
        bytes[i + 3] <= 0x39) {
      flushRun(i);
      final index =
          (((b1 - 0x81) * 10 + (bytes[i + 1] - 0x30)) * 126 +
                  (bytes[i + 2] - 0x81)) *
              10 +
          (bytes[i + 3] - 0x30);
      final cp = _gb18030FourByteCodePoint(index);
      if (cp == null) {
        out.write('�');
        invalid++;
      } else {
        out.writeCharCode(cp);
      }
      i += 4;
      runStart = i;
      continue;
    }
    // ASCII or a two-byte lead: part of the bulk GBK run. A truncated
    // final lead byte is left for the bulk decoder to flag.
    i += b1 < 0x80 ? 1 : 2;
    if (i > bytes.length) i = bytes.length;
  }
  flushRun(bytes.length);
  return _Decoded(out.toString(), invalid);
}

int? _gb18030FourByteCodePoint(int index) {
  var lo = 0;
  var hi = _gb18030FourByteRanges.length ~/ 3 - 1;
  while (lo <= hi) {
    final mid = (lo + hi) ~/ 2;
    final start = _gb18030FourByteRanges[mid * 3];
    final length = _gb18030FourByteRanges[mid * 3 + 2];
    if (index < start) {
      hi = mid - 1;
    } else if (index >= start + length) {
      lo = mid + 1;
    } else {
      return _gb18030FourByteRanges[mid * 3 + 1] + (index - start);
    }
  }
  return null;
}

Uint16List? _big5TableCache;

Uint16List get _big5Table {
  final cached = _big5TableCache;
  if (cached != null) return cached;
  final raw = base64Decode(_big5TableBase64);
  final table = Uint16List(raw.length ~/ 2);
  final data = ByteData.sublistView(raw);
  for (var i = 0; i < table.length; i++) {
    table[i] = data.getUint16(i * 2, Endian.little);
  }
  return _big5TableCache = table;
}

_Decoded _decodeBig5(Uint8List bytes) {
  final table = _big5Table;
  // Preallocated code-unit buffer instead of StringBuffer.writeCharCode
  // per character (Big5 maps into the BMP, one unit per character).
  final units = Uint16List(bytes.length);
  var count = 0;
  var invalid = 0;
  var i = 0;
  while (i < bytes.length) {
    final b1 = bytes[i];
    if (b1 < 0x80) {
      units[count++] = b1;
      i++;
      continue;
    }
    if (b1 >= 0x81 && b1 <= 0xFE && i + 1 < bytes.length) {
      final b2 = bytes[i + 1];
      final trailIndex = b2 >= 0x40 && b2 <= 0x7E
          ? b2 - 0x40
          : b2 >= 0xA1 && b2 <= 0xFE
          ? 63 + (b2 - 0xA1)
          : -1;
      if (trailIndex >= 0) {
        final cp = table[(b1 - 0x81) * 157 + trailIndex];
        if (cp != 0) {
          units[count++] = cp;
          i += 2;
          continue;
        }
      }
    }
    units[count++] = 0xFFFD;
    invalid++;
    i++;
  }
  return _Decoded(
    String.fromCharCodes(Uint16List.sublistView(units, 0, count)),
    invalid,
  );
}

const List<int> _windows1252High = [
  0x20AC,
  0x0081,
  0x201A,
  0x0192,
  0x201E,
  0x2026,
  0x2020,
  0x2021,
  0x02C6,
  0x2030,
  0x0160,
  0x2039,
  0x0152,
  0x008D,
  0x017D,
  0x008F,
  0x0090,
  0x2018,
  0x2019,
  0x201C,
  0x201D,
  0x2022,
  0x2013,
  0x2014,
  0x02DC,
  0x2122,
  0x0161,
  0x203A,
  0x0153,
  0x009D,
  0x017E,
  0x0178,
];

_Decoded _decodeWindows1252(Uint8List bytes) {
  final units = Uint16List(bytes.length);
  for (var i = 0; i < bytes.length; i++) {
    final b = bytes[i];
    units[i] = b >= 0x80 && b < 0xA0 ? _windows1252High[b - 0x80] : b;
  }
  return _Decoded(String.fromCharCodes(units), 0);
}
