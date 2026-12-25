/// Volume-level heading recognition （卷/部/篇/集扉页）, shared by the TXT
/// importer, the EPUB importer, the reader (for books imported before
/// volume pages existed) and the contents sheet.
///
/// Aligned with the TXT parser's volume/grouping rules: a volume title
/// is a short standalone line such as `第一卷 风起`, `卷二`, `上卷`,
/// `番外卷`, `Part Two`. Prose that merely mentions a volume
/// (`第一卷叫“风起”。`, `他把第三卷放在桌上，…`) is not a volume title.
library;

final _volumePattern = RegExp(
  r'^(?:第[0-9０-９零〇一二三四五六七八九十百千万两]{1,8}[卷部篇集]'
  r'|卷[0-9０-９零〇一二三四五六七八九十百千万两]{1,8}'
  r'|[上下中][卷部篇]'
  r'|番外卷|正文卷'
  r'|(?:volume|part|book)\s+(?:[0-9]+|[ivxlc]+|one|two|three|four|five|six|seven|eight|nine|ten))'
  r'(?:\s*[:：·\-—–]\s*\S.*|\s+\S.*)?$',
  caseSensitive: false,
);

bool isVolumeTitle(String title) {
  final t = title.trim();
  if (t.isEmpty || t.length > 64) return false;
  // Sentence punctuation means prose, not a title page.
  if (RegExp(r'[。；;！？!?]$').hasMatch(t)) return false;
  final inner = t.substring(0, t.length - 1);
  if (RegExp(r'[。；;]').hasMatch(inner)) return false;
  // `第一卷叫… / 第二卷是…` discuss a volume; they are not it.
  if (RegExp(r'^第[0-9０-９零〇一二三四五六七八九十百千万两]+[卷部篇集](?:叫|是|为|的|在|有)').hasMatch(t)) {
    return false;
  }
  // A comma right after the volume marker with no separator is prose.
  if (t.contains('，') &&
      RegExp(r'^第[0-9０-９零〇一二三四五六七八九十百千万两]+[卷部篇集][^\s:：·\-—–]').hasMatch(t)) {
    return false;
  }
  return _volumePattern.hasMatch(t);
}

/// Chapter-level heading text （第X章/回/节， `1、…`, special headings),
/// used to spot the real chapter title hiding as the first block of a
/// legacy volume-titled chapter.
bool isChapterTitleText(String title) {
  final t = title.trim();
  if (t.isEmpty || t.length > 64) return false;
  if (isVolumeTitle(t)) return false;
  if (RegExp(r'[。；;]$').hasMatch(t)) return false;
  return RegExp(
        r'^第[0-9０-９零〇一二三四五六七八九十百千万两]{1,12}[章回节](?:\s*[:：·\-—–]\s*.*|\s+.*)?$',
      ).hasMatch(t) ||
      RegExp(r'^[0-9０-９]{1,4}\s*[、.．:：)）\-—]\s*\S.*$').hasMatch(t) ||
      RegExp(
        r'^(?:序章|序言|楔子|引子|前言|后记|尾声|终章|大结局|番外|外传|CHAPTER\s+[0-9IVXLC]+)',
        caseSensitive: false,
      ).hasMatch(t);
}
