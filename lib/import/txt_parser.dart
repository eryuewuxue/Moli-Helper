import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../core/content_block.dart';
import '../core/volume_title.dart';
import '../data/chapter_codec.dart';
import 'parsed_book.dart';
import 'text_encoding.dart';

/// Parses plain-text novels with zero network access.
///
/// Supports UTF-8 / UTF-16 (BOM or zero-byte pattern) and falls back to GBK,
/// which covers the vast majority of Chinese `.txt` novels in the wild.
///
/// Chapter recognition is deliberately conservative about *plain* numbered
/// lines (in-book lists such as thank-you rolls look exactly like
/// `1、… 2、…`), but tolerant of the conventions compiled TXT files use:
///
/// * Decorative emoji/symbol prefixes (`🍋 1070、…`, `🔑 完本感言：…`,
///   `★第一章 …`, `◆后记`) are recognised and stripped from the displayed
///   title. Meaningful punctuation inside a title (`《》「」？！·—` …) is
///   kept. Body text is never rewritten.
/// * A numbering restart (`…1070、…` then `番外` then `1、… 2、…`) is
///   accepted after a grouping marker （番外/卷/部/篇/正文/作品相关 …),
///   when the restarted titles carry a decorative marker, or when the
///   following `2、…` confirms a real sequence with a chapter-sized body
///   in between. The suspended main sequence is remembered, so an inserted
///   side-story numbering can hand back to `1031、…` afterwards.
/// * A small forward gap (`403、… 405、…`, a skipped/removed chapter)
///   resynchronises instead of merging the rest of the book; a large jump
///   needs sequence confirmation, otherwise a decorated title is kept as a
///   standalone chapter without disturbing the main sequence.
/// * Special headings （番外、番外篇：…、完本感言、后记、尾声、新书预告 …)
///   become their own chapters, with or without a decorative prefix.
/// * An unnumbered decorated title (`🔑 单章：…`) is only treated as a
///   heading when the same marker recurs on short lines through the book —
///   the compiler's heading convention — so one-off emoji prose lines and
///   chat nicknames are not split.
class TxtParser {
  const TxtParser._();

  /// Hard ceiling for one TXT book. Decoding + chapter splitting holds
  /// the text several times over (bytes, decoded string, lines, blocks),
  /// so an unbounded file is an OOM, not a book. 100 MB of plain text is
  /// already far beyond any real novel (tens of millions of characters).
  static const int maxBytes = 100 * 1024 * 1024;

  static final _chapterPattern = RegExp(
    r'^第[0-9０-９零〇一二三四五六七八九十百千万两]{1,12}[章回节卷部篇集][^\n]{0,48}$',
  );

  /// Volume/group headings that may restart arabic numbering after them.
  static final _volumeHeading = RegExp(
    r'^(?:第[0-9０-９零〇一二三四五六七八九十百千万两]{1,8}[卷部篇集]'
    r'|卷[0-9０-９零〇一二三四五六七八九十百千万两]{1,8}'
    r'|[上下中][卷部篇]|番外卷|正文卷)'
    r'(?:\s*[:：·\-—–]\s*.*|\s+.*)?$',
  );

  static final _specialHeading = RegExp(
    r'^(?:序章|序言|楔子|引子|前言|后记|尾声|终章|大结局|'
    r'完本感言|完结感言|上架感言|新书预告|作者的话|作者说|感谢信|单章|'
    r'作品相关|正文卷|番外卷|番外(?:篇)?|外传|外篇|别传|后传|前传|正文)'
    r'[0-9０-９零〇一二三四五六七八九十]{0,4}'
    r'(?:\s*(?:[:：·\-—–、.．]|之)\s*.*|\s+.*)?$',
  );

  /// Grouping dividers (as opposed to a special chapter with its own body,
  /// e.g. `番外篇：那些年`): numbering may restart after these.
  static final _groupingHeading = RegExp(r'^(?:番外|番外篇|番外卷|正文|正文卷|作品相关|相关作品)$');

  static final _englishHeading = RegExp(
    r'^CHAPTER\s+[0-9IVXLC]+(?:[ \t:.\-—].*)?$',
    caseSensitive: false,
  );

  /// Decorative run at the start/end of a heading: emoji and symbols
  /// (🍋 🔑 ★ ☆ ◆ ● ■ ※ ❀ ♥ ♪ …), variation selectors / ZWJ / skin tones,
  /// and ASCII ornaments (`#`, `*`, `>`, `•`, `·` …). Letters, digits and
  /// meaningful title punctuation (`《》「」？！—` …) are never in this set,
  /// so only the ornament is removed from the displayed title.
  static final _decorativeRun = RegExp(
    r'(?:[\p{So}\p{Sk}\p{Sm}]|※|•|·|・|'
    r'[\u2460-\u24FF\uFE0F\u200D\u{1F3FB}-\u{1F3FF}]|'
    r'[#*~^_=+|\\<>@%&$`])+',
    unicode: true,
  );

  /// Common in compiled web novels: `1、喝酒不开车`, `2、你是谁？`, also
  /// `1. 旧日来信`, `1：标题`, `1）标题`, `1 标题` and bare `1` lines.
  /// Applied to the title *after* any decorative prefix is stripped.
  /// Numbers are accepted only in a plausible sequence (see [parse]) so
  /// that numbered acknowledgements or lists inside the text do not
  /// become chapters.
  static final _arabicHeading = RegExp(
    r'^([0-9０-９]{1,4})\s*([、.．:：)）\-—]|\s)\s*(\S.*)$',
  );
  static final _arabicChapterSuffix = RegExp(
    r'^([0-9０-９]{1,4})\s*章(?![鱼节程印])\s*(?:[:：·\-—–]\s*)?(.*)$',
  );
  static final _bareNumberHeading = RegExp(r'^([0-9０-９]{1,4})$');
  static final _numberedChapterHeading = RegExp(
    r'^第([0-9０-９零〇一二三四五六七八九十百千万两]{1,12})[章回节]',
  );

  // Every pattern below used to be constructed inside the per-line
  // helpers. RegExp construction + unicode-property matching per line
  // dominated large-TXT import (1.0.6 profile: the decorative-suffix
  // pattern alone was ~70% of parse time on a 12 MB book), so all of
  // them are precompiled once and the hot paths pre-screen by first /
  // last code unit before touching a regex at all.
  static final _decorativeSuffix = RegExp(
    r'(?:[\p{So}\p{Sk}]|※|[\uFE0F\u200D\u{1F3FB}-\u{1F3FF}])+$',
    unicode: true,
  );
  static final _symbolicMarker = RegExp(r'^[\p{So}\p{Sk}※]$', unicode: true);
  static final _trailingContinuation = RegExp(r'[，,、；;：:]$');
  static final _volumeDiscussed = RegExp(
    r'^第[0-9０-９零〇一二三四五六七八九十百千万两]+[卷部篇集](?:叫|是|为|的|在|有)',
  );
  static final _chapterCommaProse = RegExp(
    r'^第[0-9０-９零〇一二三四五六七八九十百千万两]+[章回节卷部篇集][^\s:：·\-—–]',
  );
  static final _hasLetterOrDigit = RegExp(r'[\p{L}\p{N}]', unicode: true);
  static final _allDigits = RegExp(r'^[0-9０-９]+$');
  static final _enumerationRest = RegExp(r'^[0-9０-９]+\s*[、.．]');
  static final _fullWidthDigit = RegExp(r'[０-９]');
  static final _titleWhitespace = RegExp(r'[ \t　]+');
  static final _loneCarriageReturn = RegExp(r'\r(?!\n)');
  static final _preambleTitle = RegExp(r'^书\s*名\s*[:：]\s*(.+)$');
  static final _preambleAuthor = RegExp(r'^作\s*者\s*[:：]\s*(.+)$');
  static final _quotedTitle = RegExp(r'^《(.+)》$');

  /// First characters a chapter/volume/special/English heading can
  /// start with (union of the anchored patterns above). Anything else
  /// is prose and never reaches the heading regexes.
  static const String _headingFirstChars = '第卷上下中序楔引前后尾终大完新作感单品正番外别Cc';

  /// First characters a volume title page can start with.
  static const String _volumeFirstChars = '第卷上下中番正VvPpBb';

  /// Parse + encode/compress chapters for storage in one call. This is
  /// what the import isolate runs for TXT: the payload that crosses
  /// back to the UI isolate is flat strings (already the exact
  /// `blocks_json` values), so JSON encoding, compression and the
  /// block object graph never block a UI frame (1.0.6).
  static EncodedParsedBook parseEncoded({
    required Uint8List bytes,
    required String fileName,
    required String fileHash,
  }) {
    final parsed = parse(bytes: bytes, fileName: fileName, fileHash: fileHash);
    return EncodedParsedBook(
      id: parsed.id,
      title: parsed.title,
      author: parsed.author,
      format: parsed.format,
      fileName: parsed.fileName,
      chapters: [
        for (final chapter in parsed.chapters)
          EncodedChapter(
            title: chapter.title,
            storedBlocks: encodeStoredChapterBlocks(chapter.blocks),
            wordCount: chapter.wordCount,
            locator: chapter.locator,
            kind: chapter.kind,
          ),
      ],
    );
  }

  static ParsedBook parse({
    required Uint8List bytes,
    required String fileName,
    required String fileHash,
  }) {
    if (bytes.isEmpty) {
      throw BookImportException(
        '这个 TXT 文件是空的',
        kind: BookImportFailureKind.empty,
      );
    }
    if (bytes.length > maxBytes) {
      throw BookImportException(
        '这个 TXT 太大了（约 ${(bytes.length / (1024 * 1024)).round()} MB），'
        '超过 ${maxBytes ~/ (1024 * 1024)} MB 上限，为避免内存不足已停止导入。'
        '可以把文件拆成几部分再分别导入',
        kind: BookImportFailureKind.tooLarge,
      );
    }

    final text = decodeText(bytes);
    final metadata = _metadataFromPreamble(
      text,
      metadataFromFileName(fileName),
    );
    // Only pay for the newline-normalising copies when the file uses
    // lone-CR line endings. LF and CRLF books split directly on '\n'
    // (the per-line trim removes the trailing '\r'), so a CRLF novel
    // no longer copies its whole text twice before splitting.
    final normalised = _loneCarriageReturn.hasMatch(text)
        ? text.replaceAll('\r\n', '\n').replaceAll('\r', '\n')
        : text;
    final lines = <String>[];
    // The line's own shape is metadata, not text. `indents[i]` is the
    // measured leading whitespace of source line i (null when there was
    // none); `blankBefore[i]` records an empty source line between it and
    // the preceding non-empty line. Both are needed to reflow wrapped
    // prose without erasing a real paragraph boundary.
    final indents = <double?>[];
    final blankBefore = <bool>[];
    var sawBlank = true;
    for (final raw in normalised.split('\n')) {
      // Trim ends only. Interior runs of spaces (including U+3000 and
      // tabs) belong to the text and must survive unchanged.
      final line = raw.trim();
      if (line.isEmpty) {
        sawBlank = true;
        continue;
      }
      lines.add(line);
      indents.add(_leadingIndentEm(raw));
      blankBefore.add(sawBlank);
      sawBlank = false;
    }

    // Pre-classify numeric-chapter candidates (needed for lookahead)
    // and count decorative markers. The stripped title / decorated
    // flag per line are recomputed in the main loop instead of being
    // retained in parallel lists — for a large book those lists held
    // a second copy of every line.
    final numeric = <({int number, String title, bool bare})?>[];
    final markerCounts = <String, int>{};
    for (final line in lines) {
      final clean = _stripDecorativeAffixes(line);
      // Numeric headings start with a digit; skip the regexes for the
      // overwhelming majority of prose lines.
      numeric.add(
        _startsWithDigit(clean.title)
            ? _numericChapterOf(clean.title, decorated: clean.decorated)
            : null,
      );
      if (clean.symbolic &&
          clean.title.isNotEmpty &&
          clean.title.length <= 64) {
        markerCounts.update(clean.marker, (v) => v + 1, ifAbsent: () => 1);
      }
    }

    // Does a later `number + 1` candidate confirm this candidate as the
    // start of a real sequence? A chapter body between the two is long;
    // consecutive list items (`1、甲` `2、乙` in a thank-you roll) are not.
    bool sequenceConfirmed(int index, int number) {
      var bodyChars = 0;
      var bodyLines = 0;
      final limit = (index + 800).clamp(0, lines.length);
      for (var j = index + 1; j < limit; j++) {
        final candidate = numeric[j];
        if (candidate != null && candidate.number == number + 1) {
          return bodyChars >= 300 && bodyLines >= 3;
        }
        bodyChars += lines[j].length;
        bodyLines++;
      }
      return false;
    }

    // A real chapter that happens to follow a rejected list run
    // (`1、… 2、…` list, then chapter `3、…`) is confirmed by its own
    // `4、…` successor after a chapter-sized body — unless another
    // candidate with the same number intervenes, which marks this one
    // as the list item and the later one as the chapter.
    bool listRunOverrideConfirmed(int index, int number) {
      var bodyChars = 0;
      var bodyLines = 0;
      final limit = (index + 800).clamp(0, lines.length);
      for (var j = index + 1; j < limit; j++) {
        final candidate = numeric[j];
        if (candidate != null && candidate.number == number) return false;
        if (candidate != null && candidate.number == number + 1) {
          return bodyChars >= 300 && bodyLines >= 3;
        }
        bodyChars += lines[j].length;
        bodyLines++;
      }
      return false;
    }

    final chapters = <ParsedChapter>[];
    var currentTitle = '';
    var currentBlocks = <ContentBlock>[];
    // Readable-character count accumulated as blocks are added, so
    // finishing a chapter never recounts by regex-stripping every
    // paragraph (countReadableCharacters) a second time.
    var currentWordCount = 0;
    var numericSequenceStarted = false;
    var lastNumericChapter = 0;
    // Main sequences suspended by a restart, innermost last. Lets an
    // inserted `番外 1、… 2、…` hand back to the continuing main number.
    final suspendedSequences = <int>[];
    // A grouping marker （番外/第二卷/…) permits a numbering restart, but
    // the permission decays once a chapter-sized body has passed: a list
    // deep inside `番外篇：那些年` is still a list.
    var restartPending = false;
    var bodyCharsSinceGrouping = 0;
    // A run of rejected numbered lines is an in-book list; its next item
    // must not be accepted just because it coincides with `last + 1`
    // (chapter 2 followed by a `1、2、3、` list is the classic trap).
    int? lastRejectedNumber;
    var bodyCharsSinceRejected = 0;
    var bodyLinesSinceRejected = 0;

    // Physical TXT lines are wrapped by an editor, not by the author. A
    // paragraph therefore grows across consecutive body lines until a real
    // boundary arrives. The source counters above keep updating per line;
    // only the emitted block waits for the paragraph to be complete.
    final pendingParagraph = StringBuffer();
    var pendingParagraphTail = '';
    double? pendingParagraphIndent;

    void flushParagraph() {
      if (pendingParagraph.isEmpty) return;
      currentWordCount += _addParagraphBlocks(
        pendingParagraph.toString(),
        currentBlocks,
        firstLineIndentEm: pendingParagraphIndent,
      );
      pendingParagraph.clear();
      pendingParagraphTail = '';
      pendingParagraphIndent = null;
    }

    void finishChapter() {
      // Headings/chapter endings are boundaries: never leave prose from
      // the previous chapter in a pending reflow buffer.
      flushParagraph();
      if (currentTitle.isNotEmpty && currentBlocks.isEmpty) {
        // A section marker with no body before another heading (e.g. the lone
        // “番外” divider followed by “🍋 1、…” subsections). The numbered
        // subsections are the real TOC entries; never rename them.
        currentTitle = '';
        currentBlocks = <ContentBlock>[];
        currentWordCount = 0;
        return;
      }
      if (currentBlocks.isNotEmpty) {
        final blocks = List<ContentBlock>.from(currentBlocks);
        // An unnamed body after a volume page keeps an empty title
        // (the volume name must not masquerade as its chapter title);
        // only a leading preamble borrows the book title.
        final chapterTitle = currentTitle.isEmpty
            ? (chapters.isEmpty ? metadata.title : '')
            : currentTitle;
        chapters.add(
          ParsedChapter.withWordCount(
            // Never invent labels such as “正文” or “第 N 节”. A section
            // without a source heading simply uses the book's own title;
            // everything else is typeset exactly as found in the file.
            title: chapterTitle,
            blocks: blocks,
            wordCount: currentWordCount,
          ),
        );
      }
      currentBlocks = <ContentBlock>[];
      currentTitle = '';
      currentWordCount = 0;
    }

    void startChapter(String title) {
      finishChapter();
      // Collapse whitespace runs only when one is actually present;
      // most titles are already single-spaced.
      final needsCollapse =
          title.contains('\t') || title.contains('　') || title.contains('  ');
      currentTitle = truncateMetadata(
        needsCollapse
            ? title.replaceAll(_titleWhitespace, ' ').trim()
            : title.trim(),
        512,
      );
      lastRejectedNumber = null;
    }

    void addBodyLine(
      String line, {
      double? firstLineIndentEm,
      bool afterBlank = false,
      bool forceNewParagraph = false,
    }) {
      if (restartPending) bodyCharsSinceGrouping += line.length;
      if (lastRejectedNumber != null) {
        bodyCharsSinceRejected += line.length;
        bodyLinesSinceRejected++;
      }
      // A decorative rule is a block-level row, never prose: close the
      // paragraph before it and let the next source line start afresh.
      if (_isDividerLine(line)) {
        flushParagraph();
        currentWordCount += _addParagraphBlocks(line, currentBlocks);
        return;
      }
      if (afterBlank || forceNewParagraph) flushParagraph();
      if (pendingParagraph.isNotEmpty &&
          !_continuesWrappedParagraph(
            pendingParagraphTail,
            line,
            nextIndentEm: firstLineIndentEm,
          )) {
        flushParagraph();
      }
      if (pendingParagraph.isEmpty) {
        pendingParagraphIndent = firstLineIndentEm;
        pendingParagraph.write(line);
        pendingParagraphTail = _paragraphTail(line);
      } else {
        final joinSpace = _needsAsciiJoinSpace(pendingParagraphTail, line);
        if (joinSpace) pendingParagraph.write(' ');
        pendingParagraph.write(line);
        pendingParagraphTail = _paragraphTail(
          pendingParagraphTail + (joinSpace ? ' ' : '') + line,
        );
      }
    }

    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      final clean = _stripDecorativeAffixes(line);
      final title = clean.title;
      final candidate = numeric[i];

      if (candidate != null) {
        // Candidate acceptance below asks whether the current chapter
        // already has body blocks; commit reflowed prose first so that
        // question sees the same state it did before reflow existed.
        flushParagraph();
        final number = candidate.number;
        final isDecorated = clean.decorated;
        final inListRun =
            !isDecorated &&
            lastRejectedNumber != null &&
            number == lastRejectedNumber! + 1 &&
            bodyCharsSinceRejected < 300 &&
            bodyLinesSinceRejected < 4 &&
            !listRunOverrideConfirmed(i, number);
        final restartAllowed = restartPending && bodyCharsSinceGrouping < 1500;

        // Decide how this number relates to the running sequence.
        // `resync` moves the sequence to this number; `standalone` splits
        // the chapter without touching the sequence (decorated side
        // chapters such as `🔑 7、8月份感谢信` between 835 and 836).
        var accepted = false;
        var resync = false;
        var suspendCurrent = false;
        var resumeSuspended = false;

        if (inListRun) {
          accepted = false;
        } else if (!numericSequenceStarted) {
          // First numbered title in the book. `1、…` is a chapter by
          // convention; a higher start (an excerpt) needs a decorative
          // marker, a grouping heading, sequence confirmation, or to sit
          // right at the top of the file with a clean short title.
          accepted =
              number <= 1 ||
              isDecorated ||
              candidate.bare ||
              restartAllowed ||
              sequenceConfirmed(i, number) ||
              (i < 20 && title.length <= 48);
          resync = accepted;
        } else if (number == lastNumericChapter + 1) {
          accepted = true;
          resync = true;
        } else if (suspendedSequences.isNotEmpty &&
            number == suspendedSequences.last + 1) {
          // Main sequence resumes after an inserted restarted numbering.
          accepted = true;
          resync = true;
          resumeSuspended = true;
        } else if (number > lastNumericChapter + 1) {
          final gap = number - lastNumericChapter;
          if (gap <= 10 && title.length <= 64) {
            // Skipped/removed chapters (`403、… 405、…`): resynchronise
            // instead of merging everything that follows.
            accepted = true;
            resync = true;
          } else if (sequenceConfirmed(i, number)) {
            // A confirmed new sequence at a higher number.
            accepted = true;
            resync = true;
            suspendCurrent = true;
          } else if (isDecorated && currentBlocks.isNotEmpty) {
            accepted = true; // standalone, sequence preserved
          }
        } else if (number == 1 ||
            (number == 0 && (isDecorated || restartAllowed))) {
          // Numbering restart: after 番外/卷/篇 grouping, with a decorative
          // marker (`🍋 1、婚礼和婚戒` after 1070), or confirmed by `2、…`.
          // A bare `1` line is a heading in its own right; list items
          // are essentially never bare numbers.
          accepted =
              restartAllowed ||
              isDecorated ||
              candidate.bare ||
              sequenceConfirmed(i, number);
          resync = accepted;
          suspendCurrent = accepted;
        } else if (number < lastNumericChapter &&
            number <= 10 &&
            restartAllowed) {
          // A volume/extra numbering that does not start exactly at 1.
          accepted = true;
          resync = true;
          suspendCurrent = true;
        } else if (isDecorated && currentBlocks.isNotEmpty) {
          // Decorated duplicate/rewound number: a side chapter in the
          // compiler's marking convention, not a list item. Split it but
          // keep the main sequence for the chapter that follows.
          accepted = true;
        }

        if (accepted) {
          startChapter(candidate.title);
          if (resync) {
            if (suspendCurrent &&
                numericSequenceStarted &&
                lastNumericChapter > 0 &&
                lastNumericChapter != number - 1) {
              suspendedSequences.add(lastNumericChapter);
            }
            if (resumeSuspended && suspendedSequences.isNotEmpty) {
              suspendedSequences.removeLast();
            }
            numericSequenceStarted = true;
            lastNumericChapter = number;
            restartPending = false;
            bodyCharsSinceGrouping = 0;
          }
          continue;
        }
        // A duplicate/rewound/list number is ordinary prose. Remember it
        // so the next list item cannot slip in as `last + 1`.
        lastRejectedNumber = number;
        bodyCharsSinceRejected = 0;
        bodyLinesSinceRejected = 0;
        // Rejected numbering is an in-book list item: keep it its own
        // paragraph instead of gluing it to adjacent prose.
        addBodyLine(
          line,
          firstLineIndentEm: indents[i],
          afterBlank: blankBefore[i],
          forceNewParagraph: true,
        );
        // addBodyLine counted this line towards the list run; the run
        // body is what comes *between* list items, so reset it again.
        bodyCharsSinceRejected = 0;
        bodyLinesSinceRejected = 0;
        continue;
      }

      // Volume title page （卷扉页）: its own entry with no body, never
      // dropped and never merged into the following chapter (which
      // keeps its own chapter title). Consecutive volume lines merge
      // into one title page instead of producing blank pages.
      if (title.length <= 64 &&
          title.isNotEmpty &&
          _volumeFirstChars.contains(title[0]) &&
          isVolumeTitle(title)) {
        finishChapter();
        if (chapters.isNotEmpty &&
            chapters.last.isVolume &&
            chapters.last.blocks.isEmpty) {
          final previous = chapters.removeLast();
          chapters.add(
            ParsedChapter(
              title: '${previous.title}\n$title',
              blocks: const [],
              kind: 'volume',
            ),
          );
        } else {
          chapters.add(
            ParsedChapter(title: title, blocks: const [], kind: 'volume'),
          );
        }
        currentTitle = '';
        currentBlocks = <ContentBlock>[];
        currentWordCount = 0;
        restartPending = true;
        bodyCharsSinceGrouping = 0;
        lastRejectedNumber = null;
        continue;
      }

      if (_looksLikeChapterHeading(title, decorated: clean.decorated)) {
        startChapter(title);
        if (_groupingHeading.hasMatch(title) ||
            _volumeHeading.hasMatch(title)) {
          restartPending = true;
          bodyCharsSinceGrouping = 0;
        }
        // `第1070章 …` (or 第十一章) keeps the arabic sequence in sync so a
        // following `1071、…` or a 番外 restart is judged correctly. A
        // rewound chapter number (番外第一章) does not disturb it.
        final numbered = _numberedChapterHeading.firstMatch(title);
        if (numbered != null) {
          final n = _parseChapterNumber(numbered.group(1)!);
          if (n != null && n > 0) {
            if (suspendedSequences.isNotEmpty &&
                n == suspendedSequences.last + 1) {
              suspendedSequences.removeLast();
              lastNumericChapter = n;
              restartPending = false;
            } else if (!numericSequenceStarted || n == lastNumericChapter + 1) {
              numericSequenceStarted = true;
              lastNumericChapter = n;
              restartPending = false;
            } else if (n != lastNumericChapter) {
              // A rewound （番外第一章） or far-forward chapter number is a
              // new sequence; suspend the old one so it can resume.
              if (lastNumericChapter > 0) {
                suspendedSequences.add(lastNumericChapter);
              }
              numericSequenceStarted = true;
              lastNumericChapter = n;
              restartPending = false;
            }
          }
        }
        continue;
      }

      // Unnumbered decorated title, e.g. `🔑 单章：感谢…` or
      // `🔑 新书《…》已经发布`. Only when the same marker recurs on short
      // lines (the compiler's heading convention) and the remainder does
      // not read as a sentence of prose.
      if (clean.symbolic &&
          (markerCounts[clean.marker] ?? 0) >= 3 &&
          _looksLikeDecoratedTitle(title)) {
        startChapter(title);
        continue;
      }

      addBodyLine(
        line,
        firstLineIndentEm: indents[i],
        afterBlank: blankBefore[i],
      );
    }
    finishChapter();

    if (chapters.isEmpty) {
      throw BookImportException('没有在 TXT 里找到可阅读的文字');
    }

    return ParsedBook(
      id: fileHash,
      title: metadata.title,
      author: metadata.author,
      format: 'txt',
      fileName: p.basename(fileName),
      // No synthetic sectioning: if there are no chapter markers, the source
      // is kept as one chapter. Only whitespace/line formatting is applied.
      chapters: chapters,
    );
  }

  static bool _looksLikeChapterHeading(
    String title, {
    required bool decorated,
  }) {
    if (title.isEmpty || title.length > 64) return false;
    // Fast pre-screen: every heading pattern is anchored on one of
    // these first characters, so prose lines skip all regexes.
    if (!_headingFirstChars.contains(title[0])) return false;
    // A heading may contain ，、： and end with ！？ (real titles do), but
    // a sentence break in the middle or a trailing continuation mark
    // means prose. A plain heading ending in 。 is a prose sentence
    // (`第一章正文。`, `第一卷叫“…” 。`); decorated titles keep theirs.
    if (_trailingContinuation.hasMatch(title)) return false;
    if (!decorated && title.endsWith('。')) return false;
    if (_hasInnerSentenceBreak(title)) return false;
    if (!decorated) {
      // `第一卷叫…` / `第二卷是…` discuss a volume; they are not it.
      if (_volumeDiscussed.hasMatch(title)) return false;
      // A comma in a `第…章` line with no separator after 章 is a prose
      // sentence (`第一章正文，…`), not a subtitled heading.
      if (title.contains('，') && _chapterCommaProse.hasMatch(title)) {
        return false;
      }
    }
    return _chapterPattern.hasMatch(title) ||
        _volumeHeading.hasMatch(title) ||
        _specialHeading.hasMatch(title) ||
        _englishHeading.hasMatch(title);
  }

  /// A `。`/`；`/`;` anywhere before the final character.
  static bool _hasInnerSentenceBreak(String title) {
    final limit = title.length - 1;
    for (final mark in const ['。', '；', ';']) {
      final at = title.indexOf(mark);
      if (at >= 0 && at < limit) return true;
    }
    return false;
  }

  static bool _startsWithDigit(String title) {
    if (title.isEmpty) return false;
    final unit = title.codeUnitAt(0);
    return (unit >= 0x30 && unit <= 0x39) || (unit >= 0xFF10 && unit <= 0xFF19);
  }

  static bool _looksLikeDecoratedTitle(String title) {
    if (title.length < 2 || title.length > 56) return false;
    if (!_hasLetterOrDigit.hasMatch(title)) return false;
    if (_trailingContinuation.hasMatch(title)) return false;
    if (_hasInnerSentenceBreak(title)) return false;
    // A quoted line of dialogue is prose, not a title.
    if (title.startsWith('“') && title.endsWith('”')) return false;
    return true;
  }

  /// Removes a decorative emoji/symbol run from both ends of a heading
  /// (`🍋 1070、…` → `1070、…`, `★第一章 晴天 ★` → `第一章 晴天`).
  /// Internal punctuation — `《》「」？！·—` and friends — is untouched.
  /// Code units that can never start a decorative run: CJK / kana /
  /// hangul letters, ASCII and full-width alphanumerics, and the
  /// opening quotes/brackets real titles use. Lines starting and
  /// ending with safe units are returned untouched without touching
  /// the unicode-property regexes — this runs twice per line, and
  /// the suffix pattern's full-line scan was the single hottest spot
  /// in large-TXT import (1.0.6 profile).
  static bool _safeAffixStart(int unit) =>
      (unit >= 0x3400 && unit <= 0x9FFF) ||
      (unit >= 0xF900 && unit <= 0xFAFF) ||
      (unit >= 0x3040 && unit <= 0x30FF) ||
      (unit >= 0xAC00 && unit <= 0xD7AF) ||
      (unit >= 0x30 && unit <= 0x39) ||
      (unit >= 0x41 && unit <= 0x5A) ||
      (unit >= 0x61 && unit <= 0x7A) ||
      (unit >= 0xFF10 && unit <= 0xFF19) ||
      (unit >= 0xFF21 && unit <= 0xFF3A) ||
      (unit >= 0xFF41 && unit <= 0xFF5A) ||
      unit == 0x300A || // 《
      unit == 0x300C || // 「
      unit == 0x300E || // 『
      unit == 0x201C || // “
      unit == 0x2018 || // ‘
      unit == 0xFF08 || // （
      unit == 0x3010 || // 【
      unit == 0x3008; // 〈

  /// Code units that can never end a symbolic-ornament suffix:
  /// letters/digits as above plus ordinary sentence punctuation.
  static bool _safeAffixEnd(int unit) =>
      _safeAffixStart(unit) ||
      unit == 0x3002 || // 。
      unit == 0xFF01 || // ！
      unit == 0xFF1F || // ？
      unit == 0xFF1A || // ：
      unit == 0xFF1B || // ；
      unit == 0x3001 || // 、
      unit == 0xFF0C || // ，
      unit == 0x2026 || // …
      unit == 0x2014 || // —
      unit == 0x300B || // 》
      unit == 0x300D || // 」
      unit == 0x300F || // 』
      unit == 0x201D || // ”
      unit == 0x2019 || // ’
      unit == 0xFF09 || // ）
      unit == 0x3011 || // 】
      unit == 0x3009 || // 〉
      unit == 0x2E || // .
      unit == 0x2C || // ,
      unit == 0x21 || // !
      unit == 0x3F || // ?
      unit == 0x3B || // ;
      unit == 0x3A; // :

  static ({String title, bool decorated, bool symbolic, String marker})
  _stripDecorativeAffixes(String line) {
    // Callers pass already-trimmed lines.
    if (line.isNotEmpty &&
        _safeAffixStart(line.codeUnitAt(0)) &&
        _safeAffixEnd(line.codeUnitAt(line.length - 1))) {
      return (title: line, decorated: false, symbolic: false, marker: '');
    }
    var title = line.trim();
    var marker = '';
    var symbolic = false;
    final prefix = _decorativeRun.matchAsPrefix(title);
    if (prefix != null && prefix.end < title.length) {
      final run = title.substring(0, prefix.end).trim();
      // The recurring-marker key is the first ornament, so `🍋 1、…`
      // and `🍋◆ 2、…` count as the same convention. ASCII ornaments
      // (`# 第一章`, `*他笑了*`) are stripped for pattern matching but
      // never count as a symbolic heading marker on their own.
      marker = String.fromCharCode(run.runes.first);
      symbolic = _symbolicMarker.hasMatch(marker);
      title = title.substring(prefix.end).trim();
    }
    // Only a symbolic ornament is stripped from the end; a trailing
    // `~`, `·`, `—`, `？`, `！` is part of the title as written. The
    // pattern scans the whole line, so only run it when the final
    // code unit could actually be part of an ornament.
    if (title.isNotEmpty &&
        !_safeAffixEnd(title.codeUnitAt(title.length - 1))) {
      final suffix = _decorativeSuffix.firstMatch(title);
      if (suffix != null && suffix.start > 0) {
        title = title.substring(0, suffix.start).trim();
      }
    }
    return (
      title: title,
      decorated: marker.isNotEmpty,
      symbolic: symbolic,
      marker: marker,
    );
  }

  static ({int number, String title, bool bare})? _numericChapterOf(
    String title, {
    required bool decorated,
  }) {
    if (title.isEmpty) return null;
    // Real chapter titles are short; long numbered lines are list items
    // or prose (thank-you rolls run to 70+ characters in the wild).
    if (title.length > (decorated ? 80 : 64)) return null;

    final bare = _bareNumberHeading.firstMatch(title);
    if (bare != null) {
      final number = _parseArabic(bare.group(1)!);
      if (number == null) return null;
      return (number: number, title: title, bare: true);
    }

    final suffix = _arabicChapterSuffix.firstMatch(title);
    final match = suffix ?? _arabicHeading.firstMatch(title);
    if (match == null) return null;
    final number = _parseArabic(match.group(1)!);
    if (number == null) return null;
    final rest =
        (suffix != null ? match.group(2) : match.group(3))?.trim() ?? '';
    if (suffix == null && rest.isEmpty) return null;
    if (_allDigits.hasMatch(rest)) return null;
    // A bare space separator (`3 个人走了`) is weak evidence: only a
    // short title-like remainder qualifies.
    if (suffix == null &&
        (match.group(2) ?? '').trim().isEmpty &&
        title.length > 36) {
      return null;
    }
    // Countdowns and ranges (`“5、4、3、2、1······”`, `24、25岁左右…`)
    // start their remainder with another enumeration.
    if (_enumerationRest.hasMatch(rest)) return null;
    if (!decorated) {
      // A plain numbered sentence is prose/enumeration, not a title.
      // Decorated titles are exempt: compilers keep `…。`/`…！` endings
      // and commas inside real chapter names.
      if (_trailingContinuation.hasMatch(title)) return null;
      if (_hasInnerSentenceBreak(title)) return null;
    }
    return (number: number, title: title, bare: false);
  }

  static int? _parseArabic(String digits) {
    // Plain ASCII digits are the overwhelmingly common case.
    var asciiOnly = digits.isNotEmpty;
    for (var i = 0; i < digits.length; i++) {
      final unit = digits.codeUnitAt(i);
      if (unit < 0x30 || unit > 0x39) {
        asciiOnly = false;
        break;
      }
    }
    if (asciiOnly) return int.tryParse(digits);
    if (!_fullWidthDigit.hasMatch(digits)) return null;
    final ascii = digits.replaceAllMapped(
      _fullWidthDigit,
      (m) => String.fromCharCode(m.group(0)!.codeUnitAt(0) - 0xFF10 + 0x30),
    );
    return int.tryParse(ascii);
  }

  /// Parses `1070`, `１０７０` and Chinese numerals (`十一`, `一百零三`,
  /// `一千零七十`) as used in `第…章` headings.
  static int? _parseChapterNumber(String raw) {
    final arabic = _parseArabic(raw);
    if (arabic != null) return arabic;
    const digits = {
      '零': 0,
      '〇': 0,
      '一': 1,
      '二': 2,
      '两': 2,
      '三': 3,
      '四': 4,
      '五': 5,
      '六': 6,
      '七': 7,
      '八': 8,
      '九': 9,
    };
    const units = {'十': 10, '百': 100, '千': 1000, '万': 10000};
    var total = 0;
    var section = 0;
    var current = 0;
    var seen = false;
    for (final char in raw.split('')) {
      if (digits.containsKey(char)) {
        current = digits[char]!;
        seen = true;
      } else if (units.containsKey(char)) {
        final unit = units[char]!;
        if (unit == 10000) {
          section = (section + current) * unit;
          total += section;
          section = 0;
        } else {
          section += (current == 0 ? 1 : current) * unit;
        }
        current = 0;
        seen = true;
      } else {
        return null;
      }
    }
    return seen ? total + section + current : null;
  }

  /// Readable characters in [text]: length minus whitespace, matching
  /// countReadableCharacters' `\s` definition exactly, without
  /// regex-stripping (and copying) the whole paragraph.
  static int _readableCount(String text) {
    var count = 0;
    for (var i = 0; i < text.length; i++) {
      final unit = text.codeUnitAt(i);
      final isWhitespace =
          unit == 0x20 ||
          (unit >= 0x09 && unit <= 0x0D) ||
          unit == 0xA0 ||
          unit == 0x1680 ||
          (unit >= 0x2000 && unit <= 0x200A) ||
          unit == 0x2028 ||
          unit == 0x2029 ||
          unit == 0x202F ||
          unit == 0x205F ||
          unit == 0x3000 ||
          unit == 0xFEFF;
      if (!isWhitespace) count++;
    }
    return count;
  }

  static double? _leadingIndentEm(String raw) {
    var em = 0.0;
    for (var i = 0; i < raw.length; i++) {
      final unit = raw.codeUnitAt(i);
      if (!_isIndentSpace(unit)) break;
      if (unit == 0x3000) {
        em += 1.0; // one full-width space == one em
      } else if (unit == 0x09) {
        em += 2.0; // conventional tab stop worth two ideographs
      } else {
        em += 0.5; // ASCII and other Unicode spaces: one half-em
      }
    }
    if (em <= 0) return null;
    return em > 4.0 ? 4.0 : em;
  }

  static bool _isIndentSpace(int unit) {
    return unit == 0x20 ||
        unit == 0x09 ||
        unit == 0xA0 ||
        unit == 0x1680 ||
        (unit >= 0x2000 && unit <= 0x200A) ||
        unit == 0x2028 ||
        unit == 0x2029 ||
        unit == 0x202F ||
        unit == 0x205F ||
        unit == 0x3000 ||
        unit == 0xFEFF;
  }

  /// Only the tail is needed for line-break decisions. Keeping it bounded
  /// prevents a long paragraph from becoming quadratic when it is reflowed.
  static String _paragraphTail(String value) {
    const maxUnits = 80;
    if (value.length <= maxUnits) return value;
    var start = value.length - maxUnits;
    final first = value.codeUnitAt(start);
    if (first >= 0xDC00 && first <= 0xDFFF) start++;
    return value.substring(start);
  }

  /// A line break after these marks is a wrap unless the next source line
  /// opens a new, indented paragraph. Closing quotes/brackets are ignored
  /// so a terminal stop inside them still counts as a sentence ending.
  static bool _endsSentence(String tail) {
    var end = tail.length;
    while (end > 0 && _isClosingMark(tail.codeUnitAt(end - 1))) {
      end--;
    }
    if (end == 0) return false;
    final unit = tail.codeUnitAt(end - 1);
    return unit == 0x3002 || // full stop
        unit == 0xFF01 ||
        unit == 0xFF1F ||
        unit == 0x21 ||
        unit == 0x3F ||
        unit == 0x2E ||
        unit == 0xFF0E ||
        unit == 0xFF61 ||
        unit == 0x2026 || // ellipsis: prefer a boundary over merging paragraphs
        unit == 0x203C ||
        unit == 0x2047 ||
        unit == 0x2048 ||
        unit == 0x2049;
  }

  static bool _isClosingMark(int unit) {
    return unit == 0x22 || // ascii double quote
        unit == 0x27 || // ascii single quote
        unit == 0x29 ||
        unit == 0x5D ||
        unit == 0x7D ||
        unit == 0xBB ||
        unit == 0x2019 ||
        unit == 0x201D ||
        unit == 0x203A ||
        unit == 0x3009 ||
        unit == 0x300B ||
        unit == 0x300D ||
        unit == 0x300F ||
        unit == 0x3011 ||
        unit == 0x3015 ||
        unit == 0x3017 ||
        unit == 0x3019 ||
        unit == 0x301B ||
        unit == 0x301E ||
        unit == 0x301F ||
        unit == 0xFF09 ||
        unit == 0xFF3D ||
        unit == 0xFF5D ||
        unit == 0xFF60 ||
        unit == 0xFF63;
  }

  static bool _isContinuationPunctuation(int rune) {
    return _isClosingMark(rune) ||
        rune == 0x2C ||
        rune == 0x2E ||
        rune == 0x3B ||
        rune == 0x3A ||
        rune == 0x21 ||
        rune == 0x3F ||
        rune == 0x3001 ||
        rune == 0x3002 ||
        rune == 0xFF0C ||
        rune == 0xFF0E ||
        rune == 0xFF1B ||
        rune == 0xFF1A ||
        rune == 0xFF01 ||
        rune == 0xFF1F ||
        rune == 0xFF61 ||
        rune == 0x2026 ||
        rune == 0x2025;
  }

  static bool _continuesWrappedParagraph(
    String previousTail,
    String next, {
    required double? nextIndentEm,
  }) {
    if (next.isEmpty) return false;
    // A positive source indent is the author's new-paragraph signal; it
    // wins even when the preceding line lacked terminal punctuation.
    if (nextIndentEm != null && nextIndentEm > 0) return false;
    final first = next.runes.first;
    // A closing quote or punctuation mark stranded at the beginning of
    // the next physical line belongs to the sentence before it.
    if (_isContinuationPunctuation(first)) return true;
    return !_endsSentence(previousTail);
  }

  static bool _isAsciiAlnum(int unit) {
    return (unit >= 0x30 && unit <= 0x39) ||
        (unit >= 0x41 && unit <= 0x5A) ||
        (unit >= 0x61 && unit <= 0x7A);
  }

  /// Reflow joins two physical lines of one paragraph. CJK needs no
  /// separator, but an English word split across the wrap does. Only add
  /// a single ordinary space at an ASCII word/punctuation boundary.
  static bool _needsAsciiJoinSpace(String previousTail, String next) {
    if (next.isEmpty || !_isAsciiAlnum(next.codeUnitAt(0))) return false;
    var end = previousTail.length;
    while (end > 0 && _isClosingMark(previousTail.codeUnitAt(end - 1))) {
      end--;
    }
    if (end == 0) return false;
    final last = previousTail.codeUnitAt(end - 1);
    return _isAsciiAlnum(last) ||
        last == 0x2C ||
        last == 0x2E ||
        last == 0x3B ||
        last == 0x3A ||
        last == 0x21 ||
        last == 0x3F;
  }

  static const _asciiDividerGlyphs = <int>{
    0x2A, 0x2D, 0x5F, 0x3D, 0x2B, 0x7E, 0x23, 0x5E, // * - _ = + ~ # ^
    0x7C, 0x2F, 0x5C, 0x3C, 0x3E, 0x40, 0x25, 0x26, // | / backslash < > @ % &
    0x24, 0x60, // $ backtick
  };

  static bool _isStrongDividerGlyph(int rune) {
    final normalized = rune >= 0xFF01 && rune <= 0xFF5E ? rune - 0xFEE0 : rune;
    if (_asciiDividerGlyphs.contains(normalized)) return true;
    if (rune == 0xB7 ||
        rune == 0x2020 ||
        rune == 0x2021 ||
        rune == 0x2022 ||
        rune == 0x2027 ||
        rune == 0x203B ||
        rune == 0x203D ||
        rune == 0x2042 ||
        rune == 0x2043 ||
        rune == 0x3005 ||
        rune == 0x3013 ||
        rune == 0x301C ||
        rune == 0x3030 ||
        rune == 0x30FB ||
        rune == 0xFF65 ||
        rune == 0x2E3A ||
        rune == 0x2E3B) {
      return true;
    }
    if (rune >= 0x2010 && rune <= 0x2015) return true; // dash family
    if (rune >= 0x2190 && rune <= 0x2BFF) return true; // arrows, shapes, stars
    if (rune >= 0x1F000 && rune <= 0x1FAFF) return true; // decorative emoji
    return false;
  }

  static bool _isWeakDividerGlyph(int rune) {
    // Dots alone are too often ordinary ellipses; they only support a
    // richer ornament line, they can never make one by themselves.
    return rune == 0x2E ||
        rune == 0xFF0E ||
        rune == 0x2026 ||
        rune == 0x2025 ||
        rune == 0x3002;
  }

  static bool _isDividerLine(String line) {
    var visible = 0;
    var hasStrong = false;
    for (final rune in line.runes) {
      if (_isIndentSpace(rune) ||
          rune == 0xFE0E ||
          rune == 0xFE0F ||
          rune == 0x200D ||
          (rune >= 0x1F3FB && rune <= 0x1F3FF)) {
        continue;
      }
      if (_isStrongDividerGlyph(rune)) {
        visible++;
        hasStrong = true;
      } else if (_isWeakDividerGlyph(rune)) {
        visible++;
      } else {
        return false;
      }
    }
    return visible >= 3 && hasStrong;
  }

  /// Adds paragraph/divider blocks for a completed paragraph. Returns the
  /// readable character count added (dividers count 0).
  ///
  /// A paragraph is never split just because it is long: content stays one
  /// semantic block and the reader paginates it. Internal whitespace is part
  /// of the source text and is preserved exactly; only its leading indent is
  /// carried separately as firstLineIndentEm.
  static int _addParagraphBlocks(
    String line,
    List<ContentBlock> out, {
    double? firstLineIndentEm,
  }) {
    if (line.isEmpty) return 0;
    if (_isDividerLine(line)) {
      out.add(const ContentBlock.divider());
      return 0;
    }
    out.add(ContentBlock.paragraph(line, firstLineIndentEm: firstLineIndentEm));
    return _readableCount(line);
  }

  /// Detects the most likely encoding without asking the platform:
  /// UTF-8/16/32, GBK/GB18030, Big5, windows-1252. Ambiguous legacy
  /// bytes are scored, and undecodable garbage is rejected instead of
  /// being shelved as mojibake (see text_encoding.dart).
  static String decodeText(Uint8List bytes) => decodeBookText(bytes);

  static String titleFromFileName(String fileName) {
    return metadataFromFileName(fileName).title;
  }

  /// Metadata lines embedded by many TXT compilers, e.g.
  /// `书名：河清海晏` / `作者：橘子不酸`. Only used when present in the file.
  static ({String title, String author}) _metadataFromPreamble(
    String text,
    ({String title, String author}) fallback,
  ) {
    var title = fallback.title;
    var author = fallback.author;
    // Head slice only: splitting the whole book just to read the
    // first 40 lines duplicated every line string.
    final headText = text.length > 65536 ? text.substring(0, 65536) : text;
    final head = headText
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n')
        .split('\n')
        .take(40);
    for (final raw in head) {
      final line = raw.trim();
      if (line.isEmpty) continue;
      final titleMatch = _preambleTitle.firstMatch(line);
      if (titleMatch != null) {
        var value = titleMatch.group(1)!.trim();
        final quoted = _quotedTitle.firstMatch(value);
        if (quoted != null) value = quoted.group(1)!.trim();
        if (value.isNotEmpty) title = value;
      }
      final authorMatch = _preambleAuthor.firstMatch(line);
      if (authorMatch != null) {
        final value = authorMatch.group(1)!.trim();
        if (value.isNotEmpty) author = value;
      }
    }
    return (
      title: truncateMetadata(title, 512),
      author: truncateMetadata(author, 256),
    );
  }

  /// Extracts a clean title and, when present, an author from common file
  /// naming patterns: `《书名》`, `书名 作者：某某`, `书名 - 某某`.
  static ({String title, String author}) metadataFromFileName(String fileName) {
    var name = p.basenameWithoutExtension(fileName).trim();
    name = name
        .replaceAll(RegExp(r'[_]+'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ');
    name = name.replaceFirst(RegExp(r'\s*\(\d+\)\s*$'), '').trim();
    var title = name;
    var author = '佚名';

    final tagged = RegExp(r'^(.*?)\s*作者\s*[：:]\s*(.+)$').firstMatch(name);
    if (tagged != null) {
      title = tagged.group(1)!.trim();
      author = tagged.group(2)!.trim();
    } else {
      final dashed = RegExp(r'^(.+?)\s+[-—–]\s+(.+)$').firstMatch(name);
      if (dashed != null) {
        title = dashed.group(1)!.trim();
        author = dashed.group(2)!.trim();
      }
    }
    // If the file name contains 《书名》, prefer that clean title.
    final quoted = RegExp(r'《([^《》]+)》').firstMatch(title);
    if (quoted != null && quoted.group(1)!.trim().isNotEmpty) {
      title = quoted.group(1)!.trim();
    }
    if (title.isEmpty) title = '未命名书籍';
    if (author.isEmpty) author = '佚名';
    return (
      title: truncateMetadata(title, 512),
      author: truncateMetadata(author, 256),
    );
  }
}
