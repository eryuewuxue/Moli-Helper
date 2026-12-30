import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;
import 'package:path/path.dart' as p;
import 'package:xml/xml.dart' as xml;

import '../core/content_block.dart';
import '../core/image_format_support.dart';
import '../core/volume_title.dart';
import 'diagnostic_log.dart';
import 'fd_file_handle.dart';
import 'text_encoding.dart';
import 'parsed_book.dart';
import 'txt_parser.dart';

/// Decompression budget checked against the ZIP central directory *before*
/// any entry is inflated, so a zip bomb is rejected from its declared sizes
/// instead of after allocating gigabytes. [ArchiveFile.size] is the central
/// directory `uncompressedSize`; the matching `compressedSize` is only on the
/// underlying [ZipFile] (`entry.rawContent`). The archive package also caps
/// inflation at the declared size, so a lying header cannot expand past the
/// sizes validated here.
///
/// The limits are deliberately generous: they exist to stop OOM, not to
/// reject large legitimate books. Real text compresses roughly 3-10:1 and
/// images are stored nearly 1:1, so a 100:1 total ratio (past a floor that
/// keeps small books exempt) is far outside anything a real EPUB does.
class EpubArchiveBudget {
  const EpubArchiveBudget({
    required this.maxEntries,
    required this.maxEntryBytes,
    required this.maxTotalBytes,
    required this.maxRatio,
    required this.ratioFloorBytes,
    this.maxEntryRatio = 200,
    this.entryRatioFloorBytes = 16 * 1024 * 1024,
  });

  final int maxEntries;
  final int maxEntryBytes;
  final int maxTotalBytes;
  final int maxRatio;
  final int ratioFloorBytes;
  final int maxEntryRatio;
  final int entryRatioFloorBytes;

  /// Eager path: everything is materialised in memory and copied into
  /// SQLite, so the total is capped well below phone OOM territory. A
  /// <=12 MB native EPUB (the eager ceiling) with real content stays far
  /// under these numbers.
  // 1.0.5 memory audit: the eager path materialises every chapter and
  // image in RAM (then copies them across an isolate and into SQLite),
  // so its decompressed ceiling is 128 MB, not 512 MB. Anything bigger
  // belongs on the lazy path, which keeps only the original file.
  static const eager = EpubArchiveBudget(
    maxEntries: 20000,
    maxEntryBytes: 64 * 1024 * 1024,
    maxTotalBytes: 128 * 1024 * 1024,
    maxRatio: 100,
    ratioFloorBytes: 16 * 1024 * 1024,
  );

  /// Lazy path: only metadata/cover are read at import and one chapter at a
  /// time afterwards, so a several-hundred-MB illustrated book (the 242 MB
  /// real sample included) passes easily; the caps only stop multi-GB
  /// bombs and single entries that would OOM when their chapter is opened.
  static const lazy = EpubArchiveBudget(
    maxEntries: 50000,
    maxEntryBytes: 256 * 1024 * 1024,
    maxTotalBytes: 8 * 1024 * 1024 * 1024,
    maxRatio: 100,
    ratioFloorBytes: 256 * 1024 * 1024,
  );

  /// A single XHTML/CSS/OPF entry larger than this is skipped (chapter) or
  /// treated as missing (manifest) instead of being handed to the HTML/XML
  /// parser, whose DOM would multiply its size several times over.
  static const int maxTextEntryBytes = 16 * 1024 * 1024;

  /// Covers larger than this are skipped at lazy-index time rather than
  /// allocated just to build a shelf thumbnail.
  static const int maxLazyCoverBytes = 32 * 1024 * 1024;

  /// Cumulative image bytes materialised for one lazily read chapter;
  /// further images in that chapter are skipped instead of OOMing.
  static const int maxLazyChapterAssetBytes = 96 * 1024 * 1024;

  /// Spine/manifest ceilings: real books have at most a few thousand
  /// chapters; beyond this the OPF is malformed or hostile and every
  /// downstream list (TOC, chapter rows) would balloon with it.
  static const int maxSpineItems = 10000;
  static const int maxManifestItems = 20000;

  /// Cumulative asset bytes materialised by one eager parse (ZIP entries
  /// are already budget-checked, but data-URI images/fonts are not).
  static const int maxEagerAssetBytes = 128 * 1024 * 1024;

  static String _mb(int bytes) => '${(bytes / (1024 * 1024)).round()} MB';

  void validate(Iterable<ArchiveFile> entries, {required int compressedBytes}) {
    var count = 0;
    var total = 0;
    for (final entry in entries) {
      if (!entry.isFile) continue;
      count++;
      if (count > maxEntries) {
        throw BookImportException(
          'EPUB 里的文件数量异常（超过 $maxEntries 个），已停止导入',
          kind: BookImportFailureKind.tooLarge,
        );
      }
      final size = entry.size;
      if (size < 0) {
        throw BookImportException('EPUB 条目大小异常，文件可能已损坏');
      }
      if (size > maxEntryBytes) {
        throw BookImportException(
          'EPUB 里有单个文件过大（约 ${_mb(size)}），为避免内存不足已停止导入',
          kind: BookImportFailureKind.tooLarge,
        );
      }
      total += size;
      if (total > maxTotalBytes) {
        throw BookImportException(
          'EPUB 解压后过大（超过 ${_mb(maxTotalBytes)}），为避免内存不足已停止导入',
          kind: BookImportFailureKind.tooLarge,
        );
      }
      final raw = entry.rawContent;
      if (raw is ZipFile) {
        if (raw.compressedSize < 0) {
          throw BookImportException('EPUB 条目大小异常，文件可能已损坏');
        }
        if (raw.compressedSize > 0 &&
            size > entryRatioFloorBytes &&
            size > raw.compressedSize * maxEntryRatio) {
          throw BookImportException(
            'EPUB 里有文件的压缩比异常（解压后约 ${_mb(size)}），'
            '疑似解压炸弹，已停止导入',
            kind: BookImportFailureKind.tooLarge,
          );
        }
      }
    }
    if (compressedBytes > 0 &&
        total > ratioFloorBytes &&
        total > compressedBytes * maxRatio) {
      throw BookImportException(
        'EPUB 压缩比异常（解压后约 ${_mb(total)}），疑似解压炸弹，已停止导入',
        kind: BookImportFailureKind.tooLarge,
      );
    }
  }
}

bool _isTextEntryPath(String path) {
  final lower = path.toLowerCase();
  return lower.endsWith('.xhtml') ||
      lower.endsWith('.html') ||
      lower.endsWith('.htm') ||
      lower.endsWith('.xml') ||
      lower.endsWith('.opf') ||
      lower.endsWith('.ncx') ||
      lower.endsWith('.css') ||
      lower.endsWith('.txt');
}

/// Metadata text from inside a book is untrusted and unbounded: strip
/// leftover entity references (`&xxe;` from a DOCTYPE the XML parser
/// rightly refuses to expand) and cap the length before it is stored
/// or laid out. Exposed for tests.
String cleanMetadataText(String value, {int maxChars = 512}) {
  final withoutEntities = value.replaceAll(
    RegExp(r'&(?:[A-Za-z][A-Za-z0-9._-]*);'),
    '',
  );
  return truncateMetadata(
    withoutEntities.replaceAll(RegExp(r'\s+'), ' '),
    maxChars,
  );
}

/// Removes a DOCTYPE internal subset (`<!DOCTYPE x [ <!ENTITY ...> ]>`)
/// from container/OPF/NCX text before XML parsing, so entity
/// declarations (external-file or expansion attacks) never reach the
/// parser. The package:xml parser does not expand them anyway; this is
/// defence in depth and keeps titles free of entity debris.
String stripXmlDoctype(String text) {
  final start = text.indexOf('<!DOCTYPE');
  if (start < 0) return text;
  final subsetStart = text.indexOf('[', start);
  final plainEnd = text.indexOf('>', start);
  if (subsetStart < 0 || (plainEnd >= 0 && plainEnd < subsetStart)) {
    return plainEnd < 0
        ? text.substring(0, start)
        : text.replaceRange(start, plainEnd + 1, '');
  }
  final subsetEnd = text.indexOf(']>', subsetStart);
  if (subsetEnd < 0) return text.substring(0, start);
  return text.replaceRange(start, subsetEnd + 2, '');
}

/// Dependency-light EPUB 2/3 importer.
///
/// The book is unpacked in memory, normalized into [ContentBlock]s and stored
/// with its images in SQLite. No WebView, scripting or network is involved.
class EpubParser {
  const EpubParser._();

  static const _skipTags = {
    'script',
    'style',
    'noscript',
    'template',
    'rt',
    'rp',
    'nav',
    'meta',
    'link',
    'title',
    'input',
    'select',
    'textarea',
    'button',
    'canvas',
    'map',
    'area',
  };

  static const _headingTags = {'h1', 'h2', 'h3', 'h4', 'h5', 'h6'};

  static ParsedBook parse({
    required Uint8List bytes,
    required String fileName,
    required String fileHash,
  }) {
    final Archive archive;
    try {
      // verify:false is load-bearing (zip-bomb defence): with
      // verify:true the decoder inflates every entry to check its
      // CRC32 *before* the budget below can reject the archive, so
      // a bomb inside the import size cap could allocate gigabytes
      // first. Directory-only decode + budget validation must come
      // before any entry is inflated (readBytes below); a corrupt
      // entry then fails its own inflate inside readBytes' guard
      // and degrades to a missing entry instead of a memory blowup.
      archive = ZipDecoder().decodeBytes(bytes, verify: false);
    } catch (error, stack) {
      logMoliDegradation('EPUB unzip (eager) failed', error, stackTrace: stack);
      throw BookImportException('EPUB 文件无法解包，可能已损坏或加密');
    }
    // Reject zip bombs from central-directory sizes before inflating
    // anything; with verify:false decodeBytes only reads the directory.
    EpubArchiveBudget.eager.validate(archive, compressedBytes: bytes.length);

    final files = <String, ArchiveFile>{};
    // Lower-case index built once: findKey is called per asset/link, and
    // a linear scan over every entry made illustrated books quadratic.
    final lowerFiles = <String, String>{};
    for (final entry in archive) {
      if (!entry.isFile) continue;
      final key = _normalizePath(entry.name);
      files[key] = entry;
      lowerFiles[key.toLowerCase()] = key;
    }
    String? findKey(String path) {
      final normalized = _normalizePath(path);
      if (files.containsKey(normalized)) return normalized;
      return lowerFiles[normalized.toLowerCase()];
    }

    Uint8List? readBytes(String path) {
      final key = findKey(path);
      if (key == null) return null;
      final entry = files[key]!;
      if (_isTextEntryPath(key) &&
          entry.size > EpubArchiveBudget.maxTextEntryBytes) {
        return null;
      }
      try {
        return entry.readBytes();
      } catch (error) {
        logMoliDegradation(
          'EPUB entry inflate failed (ext: ${p.posix.extension(key)})',
          error,
        );
        return null;
      }
    }

    String? readText(String path) {
      final data = readBytes(path);
      if (data == null) return null;
      // GBK/Big5 EPUBs decode via the TXT recogniser instead of
      // silent UTF-8 mojibake; CSS stays lenient (a garbled
      // comment must not fail the book).
      return decodeEpubText(data, strict: !path.toLowerCase().endsWith('.css'));
    }

    try {
      final containerText = readText('META-INF/container.xml');
      if (containerText == null) {
        throw BookImportException('不是有效的 EPUB：缺少 META-INF/container.xml');
      }
      final container = xml.XmlDocument.parse(stripXmlDoctype(containerText));
      final rootFile = container.descendants
          .whereType<xml.XmlElement>()
          .firstWhere(
            (e) => e.name.local == 'rootfile',
            orElse: () => throw BookImportException('EPUB 缺少内容清单'),
          );
      final opfPath = _normalizePath(
        _attr(rootFile, 'full-path') ?? 'OEBPS/content.opf',
      );
      final opfText = readText(opfPath);
      if (opfText == null) throw BookImportException('EPUB 内容清单缺失');
      final opf = xml.XmlDocument.parse(stripXmlDoctype(opfText));
      final opfDir = p.posix.dirname(opfPath);
      String resolveFromOpf(String href) =>
          _resolveRelative(opfDir == '.' ? '' : opfDir, href);

      final manifest = <String, _ManifestItem>{};
      for (final e in opf.descendants.whereType<xml.XmlElement>()) {
        if (e.name.local != 'item') continue;
        if (manifest.length >= EpubArchiveBudget.maxManifestItems) break;
        final id = _attr(e, 'id');
        final href = _attr(e, 'href');
        if (id == null || href == null || href.length > 2048) continue;
        manifest[id] = _ManifestItem(
          id: id,
          href: href,
          path: resolveFromOpf(href),
          mediaType: (_attr(e, 'media-type') ?? '').toLowerCase(),
          properties: _attr(e, 'properties') ?? '',
        );
      }

      final spineElement = opf.descendants
          .whereType<xml.XmlElement>()
          .where((e) => e.name.local == 'spine')
          .firstOrNull;
      final tocId = spineElement == null ? null : _attr(spineElement, 'toc');

      final title = _firstText(opf, 'title')?.trim();
      final creator = _firstText(opf, 'creator')?.trim();

      // --- Table of contents labels (EPUB 3 nav and EPUB 2 NCX) -------------
      final tocLabels = <String, String>{};
      final navItem = manifest.values
          .where((i) => i.properties.split(' ').contains('nav'))
          .firstOrNull;
      if (navItem != null) {
        String? navText;
        try {
          navText = readText(navItem.path);
        } catch (error) {
          logMoliDegradation('EPUB nav unreadable, toc labels skipped', error);
        }
        if (navText != null) {
          final navDoc = html_parser.parse(navText);
          final navs = navDoc.querySelectorAll('nav');
          dom.Element? tocNav;
          for (final nav in navs) {
            final type =
                nav.attributes.entries
                    .where(
                      (e) => e.key.toString().toLowerCase().endsWith('type'),
                    )
                    .map((e) => e.value)
                    .join(' ') +
                ' ' +
                (nav.attributes['role'] ?? '');
            if (type.contains('toc') || type.contains('doc-toc')) {
              tocNav = nav;
              break;
            }
          }
          tocNav ??= navs.isEmpty ? null : navs.first;
          if (tocNav != null) {
            final navDir = p.posix.dirname(navItem.path);
            for (final link in tocNav.querySelectorAll('a[href]')) {
              final href = link.attributes['href'];
              final label = cleanMetadataText(_normalizeInline(link.text));
              if (href == null || label.isEmpty) continue;
              final path = _resolveRelative(navDir == '.' ? '' : navDir, href);
              if (tocLabels.length < EpubArchiveBudget.maxSpineItems) {
                tocLabels[path] = label;
              }
            }
          }
        }
      }
      final ncxItem =
          (tocId == null ? null : manifest[tocId]) ??
          manifest.values
              .where((i) => i.mediaType == 'application/x-dtbncx+xml')
              .firstOrNull;
      if (ncxItem != null) {
        String? ncxText;
        try {
          ncxText = readText(ncxItem.path);
        } catch (error) {
          logMoliDegradation('EPUB NCX unreadable, toc labels skipped', error);
        }
        if (ncxText != null) {
          try {
            final ncx = xml.XmlDocument.parse(stripXmlDoctype(ncxText));
            final ncxDir = p.posix.dirname(ncxItem.path);
            for (final navPoint
                in ncx.descendants.whereType<xml.XmlElement>().where(
                  (e) => e.name.local == 'navPoint',
                )) {
              // Direct children only: scanning every descendant of
              // every (nested) navPoint is quadratic on a large NCX.
              final labelElement = navPoint.childElements
                  .where((e) => e.name.local == 'navLabel')
                  .firstOrNull;
              final label = cleanMetadataText(
                (labelElement ??
                            navPoint.childElements
                                .where((e) => e.name.local == 'text')
                                .firstOrNull)
                        ?.innerText
                        .trim() ??
                    '',
              );
              final content = navPoint.childElements
                  .where((e) => e.name.local == 'content')
                  .firstOrNull;
              final src = content == null ? null : _attr(content, 'src');
              if (label.isEmpty || src == null) continue;
              final path = _resolveRelative(ncxDir == '.' ? '' : ncxDir, src);
              if (tocLabels.length < EpubArchiveBudget.maxSpineItems) {
                tocLabels.putIfAbsent(path, () => label);
              }
            }
          } catch (error) {
            // A broken NCX should not prevent the book from opening.
            logMoliDegradation(
              'EPUB NCX parse failed, toc labels skipped',
              error,
            );
          }
        }
      }

      // --- Cover & reusable image assets ------------------------------------
      final assets = <ParsedAsset>[];
      final assetIndexByPath = <String, int>{};
      var assetBytesTotal = 0;

      _AssetRef? ensureAsset(String zipPath, {String? mimeHint}) {
        final key = findKey(zipPath);
        if (key == null) return null;
        final existing = assetIndexByPath[key];
        if (existing != null) {
          return (
            id: existing,
            mimeType: assets[existing].mimeType,
            aspectRatio: imageAspectRatioOf(assets[existing].bytes),
          );
        }
        final data = readBytes(key);
        if (data == null || data.isEmpty) return null;
        final mime = _imageMime(key, mimeHint, data);
        if (mime == null) return null;
        // SVG entries go through the same sanitiser as inline SVG
        // before they are stored/rendered (one cleaning path for all).
        final stored = mime == 'image/svg+xml' ? sanitiseSvgBytes(data) : data;
        if (stored.isEmpty ||
            assetBytesTotal + stored.length >
                EpubArchiveBudget.maxEagerAssetBytes) {
          return null;
        }
        assetBytesTotal += stored.length;
        final index = assets.length;
        assets.add(ParsedAsset(bytes: stored, mimeType: mime));
        assetIndexByPath[key] = index;
        return (
          id: index,
          mimeType: mime,
          aspectRatio: imageAspectRatioOf(stored),
        );
      }

      // Data-URI raster images have no ZIP entry; materialise them through
      // the same asset list (deduplicated by content) so they persist and
      // paginate exactly like file images.
      final byteAssetIndexByDigest = <String, int>{};
      _AssetRef? ensureBytesAsset(Uint8List data, String mimeType) {
        if (data.isEmpty) return null;
        final stored = mimeType == 'image/svg+xml'
            ? sanitiseSvgBytes(data)
            : data;
        if (stored.isEmpty) return null;
        final digest = '$mimeType:${crypto.sha256.convert(stored)}';
        final existing = byteAssetIndexByDigest[digest];
        if (existing != null)
          return (
            id: existing,
            mimeType: mimeType,
            aspectRatio: imageAspectRatioOf(assets[existing].bytes),
          );
        if (assetBytesTotal + stored.length >
            EpubArchiveBudget.maxEagerAssetBytes) {
          return null;
        }
        assetBytesTotal += stored.length;
        final index = assets.length;
        assets.add(ParsedAsset(bytes: stored, mimeType: mimeType));
        byteAssetIndexByDigest[digest] = index;
        return (
          id: index,
          mimeType: mimeType,
          aspectRatio: imageAspectRatioOf(stored),
        );
      }

      _ManifestItem? coverItem;
      for (final item in manifest.values) {
        if (item.properties.split(' ').contains('cover-image')) {
          coverItem = item;
          break;
        }
      }
      if (coverItem == null) {
        final meta = opf.descendants
            .whereType<xml.XmlElement>()
            .where(
              (e) =>
                  e.name.local == 'meta' &&
                  (_attr(e, 'name')?.toLowerCase() == 'cover'),
            )
            .firstOrNull;
        final id = meta == null ? null : _attr(meta, 'content');
        if (id != null) coverItem = manifest[id];
      }
      coverItem ??= manifest.values
          .where((i) => i.mediaType.startsWith('image/'))
          .firstOrNull;
      int? coverAssetIndex;
      if (coverItem != null) {
        coverAssetIndex = ensureAsset(
          coverItem.path,
          mimeHint: coverItem.mediaType,
        )?.id;
      }

      // --- Spine documents → chapters ---------------------------------------
      final spinePaths = <String>[];
      if (spineElement != null) {
        // Dedupe repeated references (a spine listing one document
        // thousands of times would re-parse it thousands of times) and
        // cap the chapter count.
        final seenSpinePaths = <String>{};
        for (final ref in spineElement.childElements.where(
          (e) => e.name.local == 'itemref',
        )) {
          if (spinePaths.length >= EpubArchiveBudget.maxSpineItems) break;
          if ((_attr(ref, 'linear') ?? 'yes').toLowerCase() == 'no') continue;
          final idref = _attr(ref, 'idref');
          final item = idref == null ? null : manifest[idref];
          if (item != null && seenSpinePaths.add(item.path)) {
            spinePaths.add(item.path);
          }
        }
      }
      if (spinePaths.isEmpty) {
        spinePaths.addAll(
          manifest.values
              .where(
                (i) =>
                    i.mediaType == 'application/xhtml+xml' ||
                    i.mediaType == 'text/html' ||
                    i.path.toLowerCase().endsWith('.html') ||
                    i.path.toLowerCase().endsWith('.xhtml'),
              )
              .map((i) => i.path)
              .toSet()
              .take(EpubArchiveBudget.maxSpineItems),
        );
      }

      final chapters = <ParsedChapter>[];
      final cssPaths = manifest.values
          .where(
            (i) =>
                i.mediaType == 'text/css' ||
                i.path.toLowerCase().endsWith('.css'),
          )
          .map((i) => i.path)
          .toList(growable: false);
      final cssBackgrounds = _collectCssBackgrounds(
        cssPaths: cssPaths,
        readText: readText,
        exists: (path) => findKey(path) != null,
      );
      // Rich-text stylesheet rules (colour, alignment, …) in manifest
      // order; each chapter's own <style> elements layer on top below.
      final cssRules = _CssRules.collect([
        for (final path in cssPaths)
          (
            readText(path) ?? '',
            p.posix.dirname(path) == '.' ? '' : p.posix.dirname(path),
          ),
      ]);
      // Embedded @font-face extraction: bytes join the asset list, the
      // family mapping travels on ParsedBook.fonts for the renderer to
      // register (with fallback on any failure).
      final fonts = <ParsedFont>[];
      final seenFontKeys = <String>{};
      void registerFont(_FontFace face) {
        final key = '${face.family}|${face.src}|${face.weight}|${face.italic}';
        if (!seenFontKeys.add(key)) return;
        final lower = face.src.toLowerCase();
        if (lower.startsWith('http:') ||
            lower.startsWith('https:') ||
            lower.startsWith('//')) {
          return; // Never fetch remote fonts.
        }
        Uint8List? data;
        var sourcePath = face.src;
        if (lower.startsWith('data:')) {
          final comma = face.src.indexOf(',');
          if (comma < 0) return;
          try {
            data = base64Decode(
              face.src.substring(comma + 1).replaceAll(RegExp(r'\s'), ''),
            );
          } catch (error) {
            logMoliDegradation(
              'EPUB embedded font data URI undecodable',
              error,
              level: 500,
            );
            return;
          }
          sourcePath = '';
        } else {
          sourcePath = _resolveRelative(face.baseDir, face.src);
          data = readBytes(sourcePath);
        }
        if (data == null || data.isEmpty || data.length > 32 * 1024 * 1024) {
          return;
        }
        final asset = ensureBytesAsset(
          data,
          _fontMime(sourcePath, face.format),
        );
        if (asset == null) return;
        fonts.add(
          ParsedFont(
            family: face.family,
            assetIndex: asset.id,
            locator: sourcePath.isEmpty ? null : sourcePath,
            weight: face.weight,
            italic: face.italic,
            format: _fontFormatOf(sourcePath, face.format),
          ),
        );
      }

      for (final face in cssRules.fontFaces) {
        registerFont(face);
      }
      for (final docPath in spinePaths) {
        final docText = readText(docPath);
        if (docText == null) continue;
        final doc = html_parser.parse(docText);
        final body = doc.body ?? doc.documentElement;
        if (body == null) continue;
        pruneDeepDom(body);
        final docDir = p.posix.dirname(docPath);

        final chapterCss = cssRules.withExtra([
          for (final style in doc.querySelectorAll('style'))
            (style.text, docDir == '.' ? '' : docDir),
        ]);
        // @font-face declared in a chapter <style> registers too.
        for (final face in chapterCss.fontFaces) {
          registerFont(face);
        }
        // 1.0.21: fixed-layout book, or this chapter alone declares a
        // fixed page (viewport meta / fixed body size).
        final fixedChapter =
            _isFixedLayout(opf) || _chapterFixedPage(doc, body, chapterCss);
        final blocks = <ContentBlock>[];
        final backgroundPath = _documentBackground(body, cssBackgrounds);
        if (backgroundPath != null) {
          final background = ensureAsset(backgroundPath);
          if (background != null) {
            blocks.add(
              ContentBlock.image(
                background.id,
                imageRole: 'background',
                imageMimeType: background.mimeType,
                fixedPage: fixedChapter,
              ),
            );
          }
        }
        _walkBody(
          body,
          blocks,
          env: _WalkEnv(
            docDir: docDir == '.' ? '' : docDir,
            ensureAsset: ensureAsset,
            ensureBytesAsset: ensureBytesAsset,
            css: chapterCss,
          ),
          ctx: _Ctx(
            docDir: docDir == '.' ? '' : docDir,
            fixedPage: fixedChapter,
          ),
        );
        _foldClearMarkers(blocks);
        if (blocks.isEmpty) continue;

        final firstHeadingIndex = blocks.indexWhere(
          (b) => b.type == BlockType.heading,
        );
        final firstHeadingText = firstHeadingIndex >= 0
            ? blocks[firstHeadingIndex].text
            : null;
        // Only titles actually present in the publication (nav/NCX, first
        // heading, or document <title>). Never fabricate “第 N 章”.
        final chapterTitle = cleanMetadataText(
          tocLabels[docPath] ??
              (firstHeadingText != null && firstHeadingText.trim().isNotEmpty
                  ? firstHeadingText.trim()
                  : _documentTitle(doc)?.trim()) ??
              '',
        );

        // The page already renders the chapter title; drop a duplicated leading
        // heading while keeping section sub-headings.
        if (firstHeadingIndex >= 0 &&
            firstHeadingText != null &&
            blocks.length > 1 &&
            _sameHeading(firstHeadingText, chapterTitle)) {
          blocks.removeAt(firstHeadingIndex);
        }

        if (blocks.isEmpty) continue;
        _reconcileChapterArtwork(blocks);
        if (blocks.isEmpty) continue;
        if (fixedChapter) {
          _promoteSingleImagePage(blocks);
        } else {
          _markSingleImageFixedPage(blocks);
        }
        // A volume title document （第一卷 …) with essentially no body
        // is a volume title page, not a chapter. A volume-titled
        // document with real body stays a chapter; the reader splits
        // the volume page from its content at display time.
        final bodyChars = blocks.fold<int>(
          0,
          (sum, b) => sum + (b.isText ? b.text.trim().length : 0),
        );
        final isVolumePage =
            isVolumeTitle(chapterTitle) &&
            bodyChars <= chapterTitle.length + 24;
        chapters.add(
          ParsedChapter(
            title: chapterTitle,
            blocks: blocks,
            locator: docPath,
            kind: isVolumePage ? 'volume' : 'chapter',
          ),
        );
      }

      if (chapters.isEmpty) {
        throw BookImportException('没有在 EPUB 里找到可阅读的正文');
      }

      var bookTitle = cleanMetadataText(title ?? '');
      if (bookTitle.isEmpty) bookTitle = TxtParser.titleFromFileName(fileName);
      final author = (creator == null || creator.isEmpty)
          ? '佚名'
          : cleanMetadataText(creator, maxChars: 256);

      return ParsedBook(
        id: fileHash,
        title: bookTitle,
        author: author,
        format: 'epub',
        fileName: truncateMetadata(p.basename(fileName), 255),
        chapters: chapters,
        assets: assets,
        coverAssetIndex: coverAssetIndex,
        fonts: fonts,
        fixedLayout: _isFixedLayout(opf),
      );
    } on BookImportException {
      rethrow;
    } on xml.XmlParserException {
      throw BookImportException('EPUB 的内容清单格式有误');
    } on FileSystemException {
      throw BookImportException(
        'EPUB 文件无法读取，请确认文件完整后重试',
        kind: BookImportFailureKind.unreadable,
      );
    } catch (error, stack) {
      logMoliDegradation('EPUB eager parse failed', error, stackTrace: stack);
      throw BookImportException('EPUB 解析失败，文件可能已损坏或加密');
    }
  }

  static String _normalizeInline(String input) {
    final replaced = input
        .replaceAll('\u00A0', ' ')
        .replaceAll('\u3000', ' ')
        .replaceAll(RegExp(r'[ \t\r\n\f]+', unicode: true), ' ')
        .trim();
    return replaced;
  }

  static bool _sameHeading(String a, String b) {
    String normalize(String s) =>
        s.replaceAll(RegExp(r'[\s\u3000:：·\-—–.、]+'), '').toLowerCase();
    final na = normalize(a);
    final nb = normalize(b);
    if (na.isEmpty || nb.isEmpty) return false;
    return na == nb || na.contains(nb) || nb.contains(na);
  }

  static String? _documentTitle(dom.Document doc) {
    final title = doc.querySelector('title')?.text;
    return title;
  }

  static String? _firstText(xml.XmlDocument doc, String localName) {
    final element = doc.descendants
        .whereType<xml.XmlElement>()
        .where((e) => e.name.local == localName)
        .firstOrNull;
    final text = element?.innerText;
    return text == null ? null : cleanMetadataText(text);
  }

  static String? _attr(xml.XmlElement element, String localName) {
    for (final attr in element.attributes) {
      if (attr.name.local == localName) return attr.value;
    }
    return null;
  }

  static String _normalizePath(String path) {
    final replaced = path.replaceAll('\\', '/');
    final parts = <String>[];
    for (final segment in replaced.split('/')) {
      if (segment.isEmpty || segment == '.') continue;
      if (segment == '..') {
        if (parts.isNotEmpty) parts.removeLast();
      } else {
        parts.add(segment);
      }
    }
    return parts.join('/');
  }

  static String _resolveRelative(String baseDir, String href) {
    var clean = href.trim();
    final hash = clean.indexOf('#');
    if (hash >= 0) clean = clean.substring(0, hash);
    final query = clean.indexOf('?');
    if (query >= 0) clean = clean.substring(0, query);
    try {
      clean = Uri.decodeComponent(clean);
    } catch (error) {
      // Keep the original text when it contains a literal percent sign.
      logMoliDegradation('EPUB href percent-decode skipped', error, level: 500);
    }
    if (clean.isEmpty) return _normalizePath(baseDir);
    if (baseDir.isEmpty) return _normalizePath(clean);
    return _normalizePath('$baseDir/$clean');
  }

  static String? _imageMime(String path, String? hint, Uint8List data) {
    final lowerHint = hint?.toLowerCase() ?? '';
    if (lowerHint.startsWith('image/svg')) return 'image/svg+xml';
    // AVIF/HEIC/HEIF share ISO-BMFF magic; trust the bytes over a wrong
    // manifest MIME (publishers often label them application/octet-stream).
    final modern = sniffModernImageFormat(data);
    if (modern != null) return modern.mimeType;
    if (lowerHint.startsWith('image/')) return lowerHint;
    final ext = p.posix.extension(path).toLowerCase();
    switch (ext) {
      case '.jpg':
      case '.jpeg':
        return 'image/jpeg';
      case '.png':
        return 'image/png';
      case '.gif':
        return 'image/gif';
      case '.webp':
        return 'image/webp';
      case '.bmp':
        return 'image/bmp';
      case '.svg':
        return 'image/svg+xml';
      case '.avif':
      case '.avifs':
        return 'image/avif';
      case '.heic':
        return 'image/heic';
      case '.heif':
      case '.hif':
        return 'image/heif';
    }
    if (data.length >= 4) {
      if (data[0] == 0x89 && data[1] == 0x50) return 'image/png';
      if (data[0] == 0xFF && data[1] == 0xD8) return 'image/jpeg';
      if (data[0] == 0x47 && data[1] == 0x49) return 'image/gif';
    }
    // Extensionless SVG: XML prolog / <svg> near the start of the entry.
    final head = utf8.decode(
      data.sublist(0, data.length > 1024 ? 1024 : data.length),
      allowMalformed: true,
    );
    if (head.contains('<svg')) return 'image/svg+xml';
    return null;
  }
}

class _ManifestItem {
  const _ManifestItem({
    required this.id,
    required this.href,
    required this.path,
    required this.mediaType,
    required this.properties,
  });

  final String id;
  final String href;
  final String path;
  final String mediaType;
  final String properties;
}

// ---------------------------------------------------------------------------
// Rich-text layer: CSS subset + HTML semantics -> ContentBlock style data
//
// Deliberately a small, well-defined subset instead of a browser engine:
// selectors are tag/.class/tag.class/#id/[attr]/[attr=value]/descendant/
// child/comma lists (pseudo-classes/@media supported since 1.0.19), declarations
// cover colour/background/border-colour, font weight/style/size,
// text-decoration, text-align, text-indent, vertical-align, list-style,
// display/visibility. Cascade: specificity, then source order, then inline
// style, then !important. Inherited properties (colour, font, alignment,
// indent) flow down through _Ctx; a block element's background/border
// becomes the colour box of every block it contains.
// ---------------------------------------------------------------------------

typedef _AssetRef = ({int id, String mimeType, double? aspectRatio});

class _WalkEnv {
  const _WalkEnv({
    required this.docDir,
    required this.ensureAsset,
    required this.ensureBytesAsset,
    required this.css,
    this.remoteAssets = false,
  });

  final String docDir;

  /// Extension HTML chapters (batch111): remote http(s) images and
  /// CSS background-images are kept as URLs on the blocks for the
  /// host to download through the extension channel. Local EPUB
  /// import keeps the never-fetch policy (placeholder / dropped).
  final bool remoteAssets;
  final _AssetRef? Function(String, {String? mimeHint}) ensureAsset;
  final _AssetRef? Function(Uint8List, String) ensureBytesAsset;
  final _CssRules css;
}

const _unset = Object();

/// Inherited presentation context while walking one chapter.
class _Ctx {
  const _Ctx({
    this.inline = const InlineStyle(),
    this.blockBackground,
    this.borderColor,
    this.align,
    this.indentEm,
    this.fontScale = 1.0,
    this.quote = false,
    this.listDepth = -1,
    this.anchorId,
    this.boxPaddingEm,
    this.boxPaddingHorizontalEm,
    this.boxPaddingTopEm,
    this.boxPaddingRightEm,
    this.boxPaddingBottomEm,
    this.boxPaddingLeftEm,
    this.marginHorizontalEm,
    this.boxRadiusEm,
    this.boxBorderWidthEm,
    this.borderStyle,
    this.borderSides,
    this.marginTopEm,
    this.marginRightEm,
    this.marginBottomEm,
    this.marginLeftEm,
    this.lineHeight,
    this.backgroundAssetId,
    this.backgroundImageUrl,
    this.darkBackgroundImageUrl,
    this.backgroundAspectRatio,
    this.footnote = false,
    this.vertical = false,
    this.rtl = false,
    this.pageBreakBefore = false,
    this.textTransform,
    this.preformatted = false,
    this.docDir = '',
    this.spaceBeforeEm,
    this.spaceAfterEm,
    this.backgroundSize,
    this.backgroundRepeat,
    this.backgroundPosition,
    this.floatSide,
    this.widthFraction,
    this.firstLetter,
    this.columnCount,
    this.positionMode,
    this.posTop,
    this.posLeft,
    this.posRight,
    this.posBottom,
    this.posTopEm,
    this.posBottomEm,
    this.boxGroupId,
    this.keepTogetherGroupId,
    this.fixedPage = false,
    this.darkColor,
    this.darkBackground,
    this.transform,
  });

  /// Inherited inline style (colour/bold/italic/… from ancestors).
  final InlineStyle inline;

  /// Colour-box background from the nearest block ancestor.
  final int? blockBackground;
  final int? borderColor;
  final ContentTextAlign? align;
  final double? indentEm;

  /// Accumulated block-level font-size factor.
  final double fontScale;
  final bool quote;

  /// Depth of the enclosing list, -1 outside any list.
  final int listDepth;

  /// Nearest ancestor element `id` (link target). Applied to blocks that
  /// have no id of their own; a renderer resolving `#anchor` takes the
  /// first matching block.
  final String? anchorId;

  /// Colour-box vertical padding / corner radius (em) from the box
  /// ancestor. Horizontal padding and horizontal margin ride along
  /// separately (1.0.26): collapsing `padding: 0 1em` to its first
  /// token stored 0 and the merged-box border painted over the text.
  final double? boxPaddingEm;
  final double? boxPaddingHorizontalEm;
  final double? boxPaddingTopEm;
  final double? boxPaddingRightEm;
  final double? boxPaddingBottomEm;
  final double? boxPaddingLeftEm;
  final double? marginHorizontalEm;
  final double? boxRadiusEm;
  final double? boxBorderWidthEm;
  final String? borderStyle;
  final List<BlockBorderSide?>? borderSides;
  final double? marginTopEm;
  final double? marginRightEm;
  final double? marginBottomEm;
  final double? marginLeftEm;
  final double? lineHeight;
  final int? backgroundAssetId;

  /// Remote CSS background-image URL + dark-scheme variant
  /// (batch111, extension HTML only; see _WalkEnv.remoteAssets).
  final String? backgroundImageUrl;
  final String? darkBackgroundImageUrl;

  /// Declared background-size aspect (390px 190px -> 390/190) for
  /// decorative page-header artwork sizing.
  final double? backgroundAspectRatio;
  final bool footnote;
  final bool vertical;
  final bool rtl;
  final bool pageBreakBefore;
  final String? textTransform;
  final bool preformatted;
  final double? spaceBeforeEm;
  final double? spaceAfterEm;
  final String? backgroundSize;
  final bool? backgroundRepeat;
  final String? backgroundPosition;
  final String? floatSide;
  final double? widthFraction;

  /// ::first-letter style for the next emitted paragraph (drop cap).
  final InlineStyle? firstLetter;

  /// 1.0.21 layout data: multi-column count, CSS position mode and
  /// page-fraction offsets, fixed-layout page flag. Column count
  /// inherits from a multi-column container; position/float do
  /// NOT inherit (1.0.30, see _ctxForElement).
  final int? columnCount;
  final String? positionMode;
  final double? posTop;
  final double? posLeft;
  final double? posRight;
  final double? posBottom;

  /// px/em top/bottom in em (1.0.33) + source container box
  /// instance id (see ContentBlock).
  final double? posTopEm;
  final double? posBottomEm;
  final int? boxGroupId;
  final int? keepTogetherGroupId;
  final bool fixedPage;
  final int? darkColor;
  final int? darkBackground;
  final TransformData? transform;

  /// Directory of the current document inside the container, for
  /// resolving internal link targets.
  final String docDir;

  _Ctx copyWith({
    InlineStyle? inline,
    Object? blockBackground = _unset,
    Object? borderColor = _unset,
    Object? align = _unset,
    Object? indentEm = _unset,
    double? fontScale,
    bool? quote,
    int? listDepth,
    Object? anchorId = _unset,
    Object? boxPaddingEm = _unset,
    Object? boxPaddingHorizontalEm = _unset,
    Object? boxPaddingTopEm = _unset,
    Object? boxPaddingRightEm = _unset,
    Object? boxPaddingBottomEm = _unset,
    Object? boxPaddingLeftEm = _unset,
    Object? marginHorizontalEm = _unset,
    Object? boxRadiusEm = _unset,
    Object? boxBorderWidthEm = _unset,
    Object? borderStyle = _unset,
    Object? borderSides = _unset,
    Object? marginTopEm = _unset,
    Object? marginRightEm = _unset,
    Object? marginBottomEm = _unset,
    Object? marginLeftEm = _unset,
    Object? lineHeight = _unset,
    Object? backgroundAssetId = _unset,
    Object? backgroundImageUrl = _unset,
    Object? darkBackgroundImageUrl = _unset,
    Object? backgroundAspectRatio = _unset,
    bool? footnote,
    bool? vertical,
    bool? rtl,
    bool? pageBreakBefore,
    Object? textTransform = _unset,
    bool? preformatted,
    Object? spaceBeforeEm = _unset,
    Object? spaceAfterEm = _unset,
    Object? backgroundSize = _unset,
    Object? backgroundRepeat = _unset,
    Object? backgroundPosition = _unset,
    Object? floatSide = _unset,
    Object? widthFraction = _unset,
    Object? firstLetter = _unset,
    Object? columnCount = _unset,
    Object? positionMode = _unset,
    Object? posTop = _unset,
    Object? posLeft = _unset,
    Object? posRight = _unset,
    Object? posBottom = _unset,
    Object? posTopEm = _unset,
    Object? posBottomEm = _unset,
    Object? boxGroupId = _unset,
    Object? keepTogetherGroupId = _unset,
    bool? fixedPage,
    Object? darkColor = _unset,
    Object? darkBackground = _unset,
    Object? transform = _unset,
  }) {
    return _Ctx(
      inline: inline ?? this.inline,
      blockBackground: identical(blockBackground, _unset)
          ? this.blockBackground
          : blockBackground as int?,
      borderColor: identical(borderColor, _unset)
          ? this.borderColor
          : borderColor as int?,
      align: identical(align, _unset) ? this.align : align as ContentTextAlign?,
      indentEm: identical(indentEm, _unset)
          ? this.indentEm
          : indentEm as double?,
      fontScale: fontScale ?? this.fontScale,
      quote: quote ?? this.quote,
      listDepth: listDepth ?? this.listDepth,
      anchorId: identical(anchorId, _unset)
          ? this.anchorId
          : anchorId as String?,
      boxPaddingEm: identical(boxPaddingEm, _unset)
          ? this.boxPaddingEm
          : boxPaddingEm as double?,
      boxPaddingHorizontalEm: identical(boxPaddingHorizontalEm, _unset)
          ? this.boxPaddingHorizontalEm
          : boxPaddingHorizontalEm as double?,
      boxPaddingTopEm: identical(boxPaddingTopEm, _unset)
          ? this.boxPaddingTopEm
          : boxPaddingTopEm as double?,
      boxPaddingRightEm: identical(boxPaddingRightEm, _unset)
          ? this.boxPaddingRightEm
          : boxPaddingRightEm as double?,
      boxPaddingBottomEm: identical(boxPaddingBottomEm, _unset)
          ? this.boxPaddingBottomEm
          : boxPaddingBottomEm as double?,
      boxPaddingLeftEm: identical(boxPaddingLeftEm, _unset)
          ? this.boxPaddingLeftEm
          : boxPaddingLeftEm as double?,
      marginHorizontalEm: identical(marginHorizontalEm, _unset)
          ? this.marginHorizontalEm
          : marginHorizontalEm as double?,
      boxRadiusEm: identical(boxRadiusEm, _unset)
          ? this.boxRadiusEm
          : boxRadiusEm as double?,
      boxBorderWidthEm: identical(boxBorderWidthEm, _unset)
          ? this.boxBorderWidthEm
          : boxBorderWidthEm as double?,
      borderStyle: identical(borderStyle, _unset)
          ? this.borderStyle
          : borderStyle as String?,
      borderSides: identical(borderSides, _unset)
          ? this.borderSides
          : borderSides as List<BlockBorderSide?>?,
      marginTopEm: identical(marginTopEm, _unset)
          ? this.marginTopEm
          : marginTopEm as double?,
      marginRightEm: identical(marginRightEm, _unset)
          ? this.marginRightEm
          : marginRightEm as double?,
      marginBottomEm: identical(marginBottomEm, _unset)
          ? this.marginBottomEm
          : marginBottomEm as double?,
      marginLeftEm: identical(marginLeftEm, _unset)
          ? this.marginLeftEm
          : marginLeftEm as double?,
      lineHeight: identical(lineHeight, _unset)
          ? this.lineHeight
          : lineHeight as double?,
      backgroundAssetId: identical(backgroundAssetId, _unset)
          ? this.backgroundAssetId
          : backgroundAssetId as int?,
      backgroundImageUrl: identical(backgroundImageUrl, _unset)
          ? this.backgroundImageUrl
          : backgroundImageUrl as String?,
      darkBackgroundImageUrl: identical(darkBackgroundImageUrl, _unset)
          ? this.darkBackgroundImageUrl
          : darkBackgroundImageUrl as String?,
      backgroundAspectRatio: identical(backgroundAspectRatio, _unset)
          ? this.backgroundAspectRatio
          : backgroundAspectRatio as double?,
      footnote: footnote ?? this.footnote,
      vertical: vertical ?? this.vertical,
      rtl: rtl ?? this.rtl,
      pageBreakBefore: pageBreakBefore ?? this.pageBreakBefore,
      textTransform: identical(textTransform, _unset)
          ? this.textTransform
          : textTransform as String?,
      preformatted: preformatted ?? this.preformatted,
      docDir: docDir,
      spaceBeforeEm: identical(spaceBeforeEm, _unset)
          ? this.spaceBeforeEm
          : spaceBeforeEm as double?,
      spaceAfterEm: identical(spaceAfterEm, _unset)
          ? this.spaceAfterEm
          : spaceAfterEm as double?,
      backgroundSize: identical(backgroundSize, _unset)
          ? this.backgroundSize
          : backgroundSize as String?,
      backgroundRepeat: identical(backgroundRepeat, _unset)
          ? this.backgroundRepeat
          : backgroundRepeat as bool?,
      backgroundPosition: identical(backgroundPosition, _unset)
          ? this.backgroundPosition
          : backgroundPosition as String?,
      floatSide: identical(floatSide, _unset)
          ? this.floatSide
          : floatSide as String?,
      widthFraction: identical(widthFraction, _unset)
          ? this.widthFraction
          : widthFraction as double?,
      firstLetter: identical(firstLetter, _unset)
          ? this.firstLetter
          : firstLetter as InlineStyle?,
      columnCount: identical(columnCount, _unset)
          ? this.columnCount
          : columnCount as int?,
      positionMode: identical(positionMode, _unset)
          ? this.positionMode
          : positionMode as String?,
      posTop: identical(posTop, _unset) ? this.posTop : posTop as double?,
      posLeft: identical(posLeft, _unset) ? this.posLeft : posLeft as double?,
      posRight: identical(posRight, _unset)
          ? this.posRight
          : posRight as double?,
      posBottom: identical(posBottom, _unset)
          ? this.posBottom
          : posBottom as double?,
      posTopEm: identical(posTopEm, _unset)
          ? this.posTopEm
          : posTopEm as double?,
      posBottomEm: identical(posBottomEm, _unset)
          ? this.posBottomEm
          : posBottomEm as double?,
      boxGroupId: identical(boxGroupId, _unset)
          ? this.boxGroupId
          : boxGroupId as int?,
      keepTogetherGroupId: identical(keepTogetherGroupId, _unset)
          ? this.keepTogetherGroupId
          : keepTogetherGroupId as int?,
      fixedPage: fixedPage ?? this.fixedPage,
      darkColor: identical(darkColor, _unset)
          ? this.darkColor
          : darkColor as int?,
      darkBackground: identical(darkBackground, _unset)
          ? this.darkBackground
          : darkBackground as int?,
      transform: identical(transform, _unset)
          ? this.transform
          : transform as TransformData?,
    );
  }
}

InlineStyle _inlineWith(
  InlineStyle s, {
  Object? color = _unset,
  Object? background = _unset,
  bool? bold,
  bool? italic,
  bool? underline,
  bool? strikethrough,
  bool? monospace,
  Object? fontScale = _unset,
  int? baselineShift,
  Object? linkHref = _unset,
  Object? linkKind = _unset,
  Object? fontFamily = _unset,
  Object? letterSpacingEm = _unset,
  Object? rubyText = _unset,
  Object? verticalAlign = _unset,
  Object? textShadows = _unset,
  Object? boxShadows = _unset,
  Object? inlineImage = _unset,
  Object? darkColor = _unset,
  Object? darkBackground = _unset,
}) {
  return InlineStyle(
    colorArgb: identical(color, _unset) ? s.colorArgb : color as int?,
    backgroundArgb: identical(background, _unset)
        ? s.backgroundArgb
        : background as int?,
    bold: bold ?? s.bold,
    italic: italic ?? s.italic,
    underline: underline ?? s.underline,
    strikethrough: strikethrough ?? s.strikethrough,
    monospace: monospace ?? s.monospace,
    fontScale: identical(fontScale, _unset)
        ? s.fontScale
        : fontScale as double?,
    baselineShift: baselineShift ?? s.baselineShift,
    linkHref: identical(linkHref, _unset) ? s.linkHref : linkHref as String?,
    linkKind: identical(linkKind, _unset) ? s.linkKind : linkKind as String?,
    fontFamily: identical(fontFamily, _unset)
        ? s.fontFamily
        : fontFamily as String?,
    letterSpacingEm: identical(letterSpacingEm, _unset)
        ? s.letterSpacingEm
        : letterSpacingEm as double?,
    rubyText: identical(rubyText, _unset) ? s.rubyText : rubyText as String?,
    verticalAlign: identical(verticalAlign, _unset)
        ? s.verticalAlign
        : verticalAlign as String?,
    textShadows: identical(textShadows, _unset)
        ? s.textShadows
        : textShadows as List<CssShadow>?,
    boxShadows: identical(boxShadows, _unset)
        ? s.boxShadows
        : boxShadows as List<CssShadow>?,
    inlineImage: identical(inlineImage, _unset)
        ? s.inlineImage
        : inlineImage as InlineImageData?,
    darkColorArgb: identical(darkColor, _unset)
        ? s.darkColorArgb
        : darkColor as int?,
    darkBackgroundArgb: identical(darkBackground, _unset)
        ? s.darkBackgroundArgb
        : darkBackground as int?,
  );
}

// --- CSS parsing ------------------------------------------------------------

class _Compound {
  String? tag;
  String? id;
  final classes = <String>[];
  final attrs = <(String, String?)>[];

  /// Structural pseudo-classes: first-child/last-child/nth-child(…)/…
  final pseudos = <String>[];

  /// Pseudo-element on the last compound (first-letter/first-line/marker).
  String? pseudoElement;

  (int, int, int) get specificity => (
    id == null ? 0 : 1,
    classes.length + attrs.length + pseudos.length,
    (tag == null ? 0 : 1) + (pseudoElement == null ? 0 : 1),
  );

  bool matches(dom.Element el) {
    if (tag != null && tag != '*' && el.localName?.toLowerCase() != tag) {
      return false;
    }
    if (id != null && el.attributes['id'] != id) return false;
    if (classes.isNotEmpty) {
      final have = (el.attributes['class'] ?? '').split(RegExp(r'\s+'));
      for (final c in classes) {
        if (!have.contains(c)) return false;
      }
    }
    for (final (name, value) in attrs) {
      final actual = el.attributes[name];
      if (actual == null) return false;
      if (value != null && actual != value) return false;
    }
    for (final pseudo in pseudos) {
      if (!_matchesPseudo(el, pseudo)) return false;
    }
    return true;
  }
}

bool _matchesPseudo(dom.Element el, String pseudo) {
  final parent = el.parent;
  if (parent == null) return false;
  final siblings = parent.children;
  final index = siblings.indexOf(el); // 0-based among elements
  if (index < 0) return false;
  final tag = el.localName?.toLowerCase();
  final ofType = siblings
      .where((e) => e.localName?.toLowerCase() == tag)
      .toList();
  final typeIndex = ofType.indexOf(el);
  bool nth(int position, String arg) {
    // position is 1-based; arg: odd/even/n/an+b
    final a = arg.trim().toLowerCase().replaceAll(' ', '');
    if (a == 'odd') return position.isOdd;
    if (a == 'even') return position.isEven;
    final plain = int.tryParse(a);
    if (plain != null) return position == plain;
    final m = RegExp(r'^([+-]?\d*)n([+-]\d+)?$').firstMatch(a);
    if (m == null) return false;
    final coefRaw = m.group(1)!;
    final coef = coefRaw == '' || coefRaw == '+'
        ? 1
        : coefRaw == '-'
        ? -1
        : int.parse(coefRaw);
    final offset = int.tryParse(m.group(2) ?? '0') ?? 0;
    if (coef == 0) return position == offset;
    final diff = position - offset;
    return diff % coef == 0 && diff ~/ coef >= 0;
  }

  if (pseudo == 'first-child') return index == 0;
  if (pseudo == 'last-child') return index == siblings.length - 1;
  if (pseudo == 'only-child') return siblings.length == 1;
  if (pseudo == 'first-of-type') return typeIndex == 0;
  if (pseudo == 'last-of-type') return typeIndex == ofType.length - 1;
  if (pseudo.startsWith('nth-child(')) {
    return nth(index + 1, pseudo.substring(10, pseudo.length - 1));
  }
  if (pseudo.startsWith('nth-of-type(')) {
    return nth(typeIndex + 1, pseudo.substring(12, pseudo.length - 1));
  }
  if (pseudo.startsWith('nth-last-child(')) {
    return nth(
      siblings.length - index,
      pseudo.substring(15, pseudo.length - 1),
    );
  }
  return false;
}

class _Selector {
  _Selector(this.compounds, this.childCombinator);

  /// Left-to-right; [childCombinator]`[i]` joins compounds i and i+1
  /// (0 descendant, 1 child `>`, 2 adjacent `+`, 3 general sibling `~`).
  final List<_Compound> compounds;
  final List<int> childCombinator;

  String? get pseudoElement => compounds.last.pseudoElement;

  (int, int, int) get specificity {
    var a = 0, b = 0, c = 0;
    for (final compound in compounds) {
      final s = compound.specificity;
      a += s.$1;
      b += s.$2;
      c += s.$3;
    }
    return (a, b, c);
  }

  bool matches(dom.Element el) {
    var index = compounds.length - 1;
    if (!compounds[index].matches(el)) return false;
    dom.Element? current = el;
    while (index > 0) {
      final target = compounds[index - 1];
      final combinator = childCombinator[index - 1];
      if (combinator == 1) {
        current = current?.parent;
        if (current == null || !target.matches(current)) return false;
      } else if (combinator == 2 || combinator == 3) {
        final parent = current?.parent;
        if (parent == null || current == null) return false;
        final siblings = parent.children;
        final pos = siblings.indexOf(current);
        dom.Element? found;
        for (var i = pos - 1; i >= 0; i--) {
          if (target.matches(siblings[i])) {
            found = siblings[i];
            break;
          }
          if (combinator == 2) break;
        }
        if (found == null) return false;
        current = found;
      } else {
        var ancestor = current?.parent;
        current = null;
        while (ancestor != null) {
          if (target.matches(ancestor)) {
            current = ancestor;
            break;
          }
          ancestor = ancestor.parent;
        }
        if (current == null) return false;
      }
      index--;
    }
    return true;
  }
}

_Selector? _parseSelector(String raw) {
  var text = raw.trim();
  if (text.isEmpty) return null;
  // Keep nth-child(2n+1) intact while spacing combinators.
  text = text
      .replaceAll('>', ' > ')
      .replaceAll('~', ' ~ ')
      .replaceAllMapped(RegExp(r'(?<!\()\+(?!\d)'), (_) => ' + ');
  final tokens = text.split(RegExp(r'\s+')).where((t) => t.isNotEmpty);
  final compounds = <_Compound>[];
  final combinators = <int>[];
  var pending = 0;
  for (final token in tokens) {
    if (token == '>' || token == '+' || token == '~') {
      pending = token == '>'
          ? 1
          : token == '+'
          ? 2
          : 3;
      continue;
    }
    final compound = _Compound();
    var rest = token;
    final tagMatch = RegExp(r'^(\*|[a-zA-Z][\w-]*)').firstMatch(rest);
    if (tagMatch != null) {
      compound.tag = tagMatch.group(1)!.toLowerCase();
      rest = rest.substring(tagMatch.end);
    }
    while (rest.isNotEmpty) {
      if (rest.startsWith('.')) {
        final m = RegExp(r'^\.([\w-]+)').firstMatch(rest);
        if (m == null) return null;
        compound.classes.add(m.group(1)!);
        rest = rest.substring(m.end);
      } else if (rest.startsWith('#')) {
        final m = RegExp(r'^#([\w-]+)').firstMatch(rest);
        if (m == null) return null;
        compound.id = m.group(1);
        rest = rest.substring(m.end);
      } else if (rest.startsWith('::')) {
        final m = RegExp(r'^::([\w-]+)').firstMatch(rest);
        if (m == null) return null;
        final name = m.group(1)!.toLowerCase();
        if (!const {'first-letter', 'first-line', 'marker'}.contains(name)) {
          return null;
        }
        compound.pseudoElement = name;
        rest = rest.substring(m.end);
      } else if (rest.startsWith(':')) {
        final m = RegExp(r'^:([\w-]+)(\([^)]*\))?').firstMatch(rest);
        if (m == null) return null;
        final name = m.group(1)!.toLowerCase();
        final arg = m.group(2);
        const plain = {
          'first-child',
          'last-child',
          'only-child',
          'first-of-type',
          'last-of-type',
        };
        const functional = {'nth-child', 'nth-of-type', 'nth-last-child'};
        if (plain.contains(name) && arg == null) {
          compound.pseudos.add(name);
        } else if (functional.contains(name) && arg != null) {
          compound.pseudos.add('$name$arg');
        } else if (const {'first-letter', 'first-line'}.contains(name)) {
          compound.pseudoElement = name;
        } else {
          return null; // :hover/:link/… unsupported
        }
        rest = rest.substring(m.end);
      } else if (rest.startsWith('[')) {
        final m = RegExp(
          r'''^\[\s*([\w-]+)\s*(?:=\s*(?:"([^"]*)"|'([^']*)'|([^\]]+)))?\]''',
        ).firstMatch(rest);
        if (m == null) return null;
        compound.attrs.add((
          m.group(1)!.toLowerCase(),
          (m.group(2) ?? m.group(3) ?? m.group(4))?.trim(),
        ));
        rest = rest.substring(m.end);
      } else {
        return null;
      }
    }
    if (compounds.isNotEmpty) combinators.add(pending);
    pending = 0;
    compounds.add(compound);
  }
  // Absurdly long selectors are dropped: matching walks ancestors per
  // compound, so an unbounded selector is a per-element tax.
  if (compounds.isEmpty || compounds.length > 16) return null;
  for (var i = 0; i < compounds.length - 1; i++) {
    if (compounds[i].pseudoElement != null) return null;
  }
  return _Selector(compounds, combinators);
}

class _CssRule {
  _CssRule(
    this.selectors,
    this.declarations,
    this.important,
    this.order, [
    this.media = 'always',
  ]);

  final List<_Selector> selectors;
  final Map<String, String> declarations;
  final Map<String, String> important;
  final int order;

  /// @media applicability: always / dark / light / never, evaluated
  /// against a nominal portrait phone viewport (400x800) at import;
  /// colour-scheme variants ride to the renderer as dark overrides.
  final String media;
}

/// Evaluates an @media query list. Returns always/dark/light/never.
String _mediaApplicability(String query) {
  final results = <String>{};
  for (final alt in query.split(',')) {
    results.add(_mediaAlternative(alt.trim()));
  }
  if (results.contains('always')) return 'always';
  if (results.contains('dark') && results.contains('light')) {
    return 'always';
  }
  if (results.contains('dark')) return 'dark';
  if (results.contains('light')) return 'light';
  return 'never';
}

String _mediaAlternative(String alt) {
  if (alt.isEmpty) return 'always';
  var scheme = 'always';
  final features = RegExp(r'\(([^)]+)\)').allMatches(alt);
  for (final f in features) {
    final body = f.group(1)!.trim();
    final colon = body.indexOf(':');
    final name = (colon < 0 ? body : body.substring(0, colon)).trim();
    final value = colon < 0 ? '' : body.substring(colon + 1).trim();
    double? px() {
      final m = RegExp(r'^([\d.]+)(px|em|rem)?$').firstMatch(value);
      if (m == null) return null;
      final n = double.parse(m.group(1)!);
      return (m.group(2) == 'em' || m.group(2) == 'rem') ? n * 16 : n;
    }

    switch (name) {
      case 'prefers-color-scheme':
        if (value == 'dark' || value == 'light') {
          if (scheme != 'always' && scheme != value) return 'never';
          scheme = value;
        } else {
          return 'never';
        }
      case 'max-width':
        if ((px() ?? -1) < 400) return 'never';
      case 'min-width':
        if ((px() ?? 1e9) > 400) return 'never';
      case 'max-height':
        if ((px() ?? -1) < 800) return 'never';
      case 'min-height':
        if ((px() ?? 1e9) > 800) return 'never';
      case 'orientation':
        if (value != 'portrait') return 'never';
      case 'hover':
        if (value != 'none') return 'never';
      case 'pointer':
        if (value != 'coarse') return 'never';
      case 'prefers-reduced-motion':
        if (value != 'no-preference') return 'never';
      default:
        return 'never'; // unknown feature: do not guess
    }
  }
  final words = alt
      .replaceAll(RegExp(r'\([^)]+\)'), ' ')
      .split(RegExp(r'\s+'))
      .where((w) => w.isNotEmpty && w != 'and' && w != 'only')
      .toList();
  var negate = false;
  for (final w in words) {
    if (w == 'not') {
      negate = true;
    } else if (w == 'print' ||
        w == 'speech' ||
        w == 'tv' ||
        w == 'projection') {
      return negate ? scheme : 'never';
    } else if (w != 'screen' && w != 'all') {
      return 'never';
    }
  }
  if (negate && scheme != 'always') {
    return scheme == 'dark' ? 'light' : 'dark';
  }
  return scheme;
}

String _combineMedia(String outer, String inner) {
  if (outer == 'never' || inner == 'never') return 'never';
  if (outer == 'always') return inner;
  if (inner == 'always') return outer;
  return outer == inner ? outer : 'never';
}

/// Parses a declaration block (`color:red; font-size:1.2em !important`).
(Map<String, String>, Map<String, String>) _parseDeclarations(String body) {
  final normal = <String, String>{};
  final important = <String, String>{};
  for (final part in body.split(';')) {
    final colon = part.indexOf(':');
    if (colon <= 0) continue;
    final prop = part.substring(0, colon).trim().toLowerCase();
    var value = part.substring(colon + 1).trim();
    if (prop.isEmpty || value.isEmpty) continue;
    var target = normal;
    final bang = RegExp(r'!\s*important\s*$', caseSensitive: false);
    if (bang.hasMatch(value)) {
      value = value.replaceAll(bang, '').trim();
      target = important;
    }
    target[prop] = value;
  }
  return (normal, important);
}

class _FontFace {
  const _FontFace({
    required this.family,
    required this.src,
    required this.baseDir,
    this.weight,
    this.italic = false,
    this.format,
  });

  final String family;

  /// Raw src url (relative path or data URI; remote urls are dropped
  /// at extraction time, never fetched).
  final String src;
  final String baseDir;
  final int? weight;
  final bool italic;
  final String? format;
}

class _CssRules {
  _CssRules(this._rules, [this.fontFaces = const []]);

  final List<_FontFace> fontFaces;

  final List<_CssRule> _rules;
  final _cache = <dom.Element, Map<String, String>>{};

  /// Rules bucketed by the rightmost compound of each selector, so a
  /// chapter with thousands of elements against a large stylesheet does
  /// not test every rule against every element.
  late final Map<String, List<_CssRule>> _index = () {
    final index = <String, List<_CssRule>>{};
    for (final rule in _rules) {
      final keys = <String>{};
      for (final selector in rule.selectors) {
        final last = selector.compounds.last;
        if (last.id != null) {
          keys.add('#${last.id}');
        } else if (last.classes.isNotEmpty) {
          keys.add('.${last.classes.first}');
        } else if (last.tag != null && last.tag != '*') {
          keys.add(last.tag!);
        } else {
          keys.add('*');
        }
      }
      for (final key in keys) {
        (index[key] ??= []).add(rule);
      }
    }
    return index;
  }();

  /// [sheets] are (css text, container directory of the sheet) pairs so
  /// @font-face src urls resolve against the stylesheet location.
  /// Stylesheet ceilings: a multi-megabyte sheet with hundreds of
  /// thousands of rules would make every element's cascade quadratic
  /// in practice and bloat memory; real book CSS is far below this.
  static const int maxRules = 20000;
  static const int maxFontFaces = 64;
  static const int maxSheetChars = 4 * 1024 * 1024;

  static _CssRules collect(Iterable<(String, String)> sheets) {
    final rules = <_CssRule>[];
    final faces = <_FontFace>[];
    var order = 0;
    for (final (sheet, baseDir) in sheets) {
      if (rules.length >= maxRules) break;
      order = _parseSheet(
        sheet.length > maxSheetChars
            ? sheet.substring(0, maxSheetChars)
            : sheet,
        rules,
        order,
        faces,
        baseDir,
      );
    }
    return _CssRules(rules, faces);
  }

  /// Book rules plus one chapter's `<style>` elements (later = wins ties).
  _CssRules withExtra(Iterable<(String, String)> sheets) {
    final extra = sheets.where((s) => s.$1.trim().isNotEmpty).toList();
    if (extra.isEmpty) return this;
    final rules = List<_CssRule>.of(_rules);
    final faces = List<_FontFace>.of(fontFaces);
    var order = rules.isEmpty ? 0 : rules.last.order + 1;
    for (final (sheet, baseDir) in extra) {
      if (rules.length >= maxRules) break;
      order = _parseSheet(
        sheet.length > maxSheetChars
            ? sheet.substring(0, maxSheetChars)
            : sheet,
        rules,
        order,
        faces,
        baseDir,
      );
    }
    return _CssRules(rules, faces);
  }

  static int _parseSheet(
    String sheet,
    List<_CssRule> out,
    int order,
    List<_FontFace> faces,
    String baseDir, [
    String media = 'always',
  ]) {
    var text = sheet.replaceAll(RegExp(r'/\*.*?\*/', dotAll: true), '');
    var i = 0;
    while (i < text.length) {
      final open = text.indexOf('{', i);
      final semi = text.indexOf(';', i);
      if (semi >= 0 && (open < 0 || semi < open)) {
        // @import/@charset or stray text: skip the statement.
        i = semi + 1;
        continue;
      }
      if (open < 0) break;
      final prelude = text.substring(i, open).trim();
      // Find the matching close brace (nested for @media etc.).
      var depth = 0;
      var j = open;
      while (j < text.length) {
        if (text[j] == '{') depth++;
        if (text[j] == '}') {
          depth--;
          if (depth == 0) break;
        }
        j++;
      }
      if (j >= text.length) break;
      final body = text.substring(open + 1, j);
      i = j + 1;
      if (prelude.toLowerCase().startsWith('@font-face')) {
        if (faces.length < maxFontFaces) {
          final face = _parseFontFace(body, baseDir);
          if (face != null) faces.add(face);
        }
        continue;
      }
      if (prelude.startsWith('@')) {
        final lower = prelude.toLowerCase();
        if (lower.startsWith('@media')) {
          final query = prelude.substring('@media'.length).trim();
          final combined = _combineMedia(
            media,
            _mediaApplicability(query.toLowerCase()),
          );
          if (combined != 'never') {
            order = _parseSheet(body, out, order, faces, baseDir, combined);
          }
        } else if (lower.startsWith('@supports')) {
          order = _parseSheet(body, out, order, faces, baseDir, media);
        }
        continue;
      }
      final selectors = <_Selector>[];
      for (final raw in prelude.split(',')) {
        final selector = _parseSelector(raw);
        if (selector != null) selectors.add(selector);
      }
      if (selectors.isEmpty) continue;
      final (normal, important) = _parseDeclarations(body);
      if (normal.isEmpty && important.isEmpty) continue;
      if (out.length >= maxRules) break;
      out.add(_CssRule(selectors, normal, important, order++, media));
    }
    return order;
  }

  /// Cascaded declarations for [el], including its inline `style`.
  Map<String, String> computedFor(dom.Element el) {
    final cached = _cache[el];
    if (cached != null) return cached;
    final candidates = <_CssRule>{
      ...?_index['*'],
      ...?_index[el.localName?.toLowerCase()],
      if (el.attributes['id'] != null) ...?_index['#${el.attributes['id']}'],
      for (final cls in (el.attributes['class'] ?? '').split(RegExp(r'\s+')))
        if (cls.isNotEmpty) ...?_index['.$cls'],
    };
    return _cascade(el, candidates, null);
  }

  /// Cascaded declarations for a pseudo-element (`first-letter`,
  /// `first-line`, `marker`) of [el]; empty when no rule targets it.
  Map<String, String> pseudoFor(dom.Element el, String pseudoElement) {
    final candidates = <_CssRule>{
      ...?_index['*'],
      ...?_index[el.localName?.toLowerCase()],
      if (el.attributes['id'] != null) ...?_index['#${el.attributes['id']}'],
      for (final cls in (el.attributes['class'] ?? '').split(RegExp(r'\s+')))
        if (cls.isNotEmpty) ...?_index['.$cls'],
    };
    return _cascade(el, candidates, pseudoElement);
  }

  Map<String, String> _cascade(
    dom.Element el,
    Set<_CssRule> candidates,
    String? pseudoElement,
  ) {
    final matched = <(_CssRule, (int, int, int))>[];
    for (final rule in candidates) {
      (int, int, int)? best;
      for (final selector in rule.selectors) {
        if (selector.pseudoElement != pseudoElement) continue;
        if (!selector.matches(el)) continue;
        final spec = selector.specificity;
        if (best == null ||
            spec.$1 > best.$1 ||
            (spec.$1 == best.$1 && spec.$2 > best.$2) ||
            (spec.$1 == best.$1 && spec.$2 == best.$2 && spec.$3 > best.$3)) {
          best = spec;
        }
      }
      if (best != null) matched.add((rule, best));
    }
    matched.sort((a, b) {
      final sa = a.$2, sb = b.$2;
      if (sa.$1 != sb.$1) return sa.$1 - sb.$1;
      if (sa.$2 != sb.$2) return sa.$2 - sb.$2;
      if (sa.$3 != sb.$3) return sa.$3 - sb.$3;
      return a.$1.order - b.$1.order;
    });
    Map<String, String> apply(Set<String> media) {
      final out = <String, String>{};
      for (final (rule, _) in matched) {
        if (media.contains(rule.media)) out.addAll(rule.declarations);
      }
      final inline = pseudoElement == null ? el.attributes['style'] : null;
      if (inline != null && inline.trim().isNotEmpty) {
        final (normal, important) = _parseDeclarations(inline);
        out.addAll(normal);
        for (final (rule, _) in matched) {
          if (media.contains(rule.media)) out.addAll(rule.important);
        }
        out.addAll(important);
      } else {
        for (final (rule, _) in matched) {
          if (media.contains(rule.media)) out.addAll(rule.important);
        }
      }
      return out;
    }

    final out = apply(const {'always', 'light'});
    // Dark-scheme variant: only colour/background differences ride
    // along (synthetic keys read by _ctxForElement); layout from a
    // dark query is not modelled.
    final dark = apply(const {'always', 'dark'});
    for (final key in const [
      'color',
      'background-color',
      'background',
      'background-image',
    ]) {
      if (dark[key] != null && dark[key] != out[key]) {
        out['@dark-$key'] = dark[key]!;
      }
    }
    if (pseudoElement == null) _cache[el] = out;
    return out;
  }
}

_FontFace? _parseFontFace(String body, String baseDir) {
  final (decls, _) = _parseDeclarations(body);
  final family = decls['font-family']
      ?.split(',')
      .first
      .trim()
      .replaceAll(RegExp(r'''^["']|["']$'''), '')
      .trim();
  final src = decls['src'];
  if (family == null || family.isEmpty || src == null) return null;
  // Prefer a format Flutter's FontLoader reliably takes
  // (truetype/opentype) over woff/woff2 when src lists several;
  // local(...) sources are not embedded.
  final urlMatches = RegExp(
    r'''url\(\s*(['"]?)(.*?)\1\s*\)(?:\s*format\(\s*(['"]?)([\w-]+)\3\s*\))?''',
  ).allMatches(src).toList();
  int rank(RegExpMatch m) {
    final format = (m.group(4) ?? '').toLowerCase();
    final path = (m.group(2) ?? '').toLowerCase();
    if (format == 'truetype' || format == 'opentype') return 0;
    if (path.endsWith('.ttf') || path.endsWith('.otf')) return 0;
    if (format == 'woff' || path.endsWith('.woff')) return 1;
    return 2;
  }

  urlMatches.sort((a, b) => rank(a) - rank(b));
  final urlMatch = urlMatches.firstOrNull;
  final url = urlMatch?.group(2)?.trim();
  if (url == null || url.isEmpty) return null;
  final weightRaw = decls['font-weight']?.trim().toLowerCase();
  final weight = switch (weightRaw) {
    'bold' || 'bolder' => 700,
    'normal' => 400,
    _ =>
      weightRaw == null
          ? null
          : int.tryParse(weightRaw.split(RegExp(r'\s+')).first),
  };
  final style = decls['font-style']?.trim().toLowerCase() ?? '';
  return _FontFace(
    family: family,
    src: url,
    baseDir: baseDir,
    weight: weight,
    italic: style.startsWith('italic') || style.startsWith('oblique'),
    format: urlMatch?.group(4)?.toLowerCase(),
  );
}

String _fontMime(String path, String? format) {
  final lower = path.toLowerCase();
  if (lower.endsWith('.woff2') || format == 'woff2') return 'font/woff2';
  if (lower.endsWith('.woff') || format == 'woff') return 'font/woff';
  if (lower.endsWith('.otf') || format == 'opentype') return 'font/otf';
  return 'font/ttf';
}

String? _fontFormatOf(String path, String? declared) {
  if (declared != null) return declared;
  final lower = path.toLowerCase();
  if (lower.endsWith('.woff2')) return 'woff2';
  if (lower.endsWith('.woff')) return 'woff';
  if (lower.endsWith('.otf')) return 'opentype';
  if (lower.endsWith('.ttf')) return 'truetype';
  return null;
}

/// Fixed-layout declaration in the OPF (`rendition:layout`).
bool _isFixedLayout(xml.XmlDocument opf) {
  for (final e in opf.descendants.whereType<xml.XmlElement>()) {
    if (e.name.local != 'meta') continue;
    final property = _attr(e, 'property')?.toLowerCase();
    final name = _attr(e, 'name')?.toLowerCase();
    final content = (_attr(e, 'content') ?? e.innerText).trim().toLowerCase();
    if (property == 'rendition:layout' && content == 'pre-paginated') {
      return true;
    }
    if (name == 'fixed-layout' && content == 'true') return true;
  }
  return false;
}

// --- CSS value parsing ------------------------------------------------------

/// Parses a CSS colour to ARGB. Returns 0 for `transparent`, null when the
/// value is not a colour we understand (`currentColor`, `inherit`, …).
int? _parseCssColor(String raw) {
  final value = raw.trim().toLowerCase();
  if (value == 'transparent') return 0;
  if (value.isEmpty ||
      value == 'inherit' ||
      value == 'initial' ||
      value == 'unset' ||
      value == 'currentcolor' ||
      value == 'none') {
    return null;
  }
  final named = _namedColors[value];
  if (named != null) return 0xFF000000 | named;
  if (value.startsWith('#')) {
    final hex = value.substring(1);
    if (!RegExp(r'^[0-9a-f]+$').hasMatch(hex)) return null;
    int pair(String s) => int.parse(s, radix: 16);
    switch (hex.length) {
      case 3:
        return 0xFF000000 |
            (pair(hex[0] * 2) << 16) |
            (pair(hex[1] * 2) << 8) |
            pair(hex[2] * 2);
      case 4:
        return (pair(hex[3] * 2) << 24) |
            (pair(hex[0] * 2) << 16) |
            (pair(hex[1] * 2) << 8) |
            pair(hex[2] * 2);
      case 6:
        return 0xFF000000 | pair(hex);
      case 8:
        return (pair(hex.substring(6)) << 24) | pair(hex.substring(0, 6));
      default:
        return null;
    }
  }
  final fn = RegExp(r'^(rgba?|hsla?)\((.*)\)$').firstMatch(value);
  if (fn != null) {
    final args = fn
        .group(2)!
        .replaceAll('/', ' ')
        .split(RegExp(r'[\s,]+'))
        .where((a) => a.isNotEmpty)
        .toList();
    if (args.length < 3) return null;
    double? channel(String s, double max) {
      if (s.endsWith('%')) {
        final v = double.tryParse(s.substring(0, s.length - 1));
        return v == null ? null : v / 100 * max;
      }
      return double.tryParse(s);
    }

    var alpha = 255;
    if (args.length >= 4) {
      final a = channel(args[3], 255);
      if (a == null) return null;
      // A bare number is 0..1, a percentage was scaled to 0..255 above.
      alpha = (args[3].endsWith('%') ? a : a * 255).round().clamp(0, 255);
    }
    if (fn.group(1)!.startsWith('rgb')) {
      final r = channel(args[0], 255);
      final g = channel(args[1], 255);
      final b = channel(args[2], 255);
      if (r == null || g == null || b == null) return null;
      return (alpha << 24) |
          (r.round().clamp(0, 255) << 16) |
          (g.round().clamp(0, 255) << 8) |
          b.round().clamp(0, 255);
    }
    // hsl: hue degrees, saturation/lightness percentages.
    var hue = double.tryParse(args[0].replaceAll('deg', ''));
    final sat = channel(args[1], 1);
    final light = channel(args[2], 1);
    if (hue == null || sat == null || light == null) return null;
    hue = ((hue % 360) + 360) % 360 / 360;
    final s = sat.clamp(0.0, 1.0);
    final l = light.clamp(0.0, 1.0);
    double component(double t) {
      var tt = t;
      if (tt < 0) tt += 1;
      if (tt > 1) tt -= 1;
      return _hslChannel(hue!, s, l, tt);
    }

    final r = (component(hue + 1 / 3) * 255).round().clamp(0, 255);
    final g = (component(hue) * 255).round().clamp(0, 255);
    final b = (component(hue - 1 / 3) * 255).round().clamp(0, 255);
    return (alpha << 24) | (r << 16) | (g << 8) | b;
  }
  return null;
}

double _hslChannel(double hue, double sat, double light, double t) {
  final m2 = light <= 0.5 ? light * (1 + sat) : light + sat - light * sat;
  final m1 = 2 * light - m2;
  if (t < 1 / 6) return m1 + (m2 - m1) * 6 * t;
  if (t < 1 / 2) return m2;
  if (t < 2 / 3) return m1 + (m2 - m1) * (2 / 3 - t) * 6;
  return m1;
}

/// Common CSS colour keywords (RGB). The full 148-keyword list is mostly
/// near-duplicates; anything outside this set plus hex/rgb()/hsl() is
/// treated as "no colour" rather than guessed.
const _namedColors = <String, int>{
  'black': 0x000000,
  'silver': 0xC0C0C0,
  'gray': 0x808080,
  'grey': 0x808080,
  'white': 0xFFFFFF,
  'maroon': 0x800000,
  'red': 0xFF0000,
  'purple': 0x800080,
  'fuchsia': 0xFF00FF,
  'magenta': 0xFF00FF,
  'green': 0x008000,
  'lime': 0x00FF00,
  'olive': 0x808000,
  'yellow': 0xFFFF00,
  'navy': 0x000080,
  'blue': 0x0000FF,
  'teal': 0x008080,
  'aqua': 0x00FFFF,
  'cyan': 0x00FFFF,
  'orange': 0xFFA500,
  'pink': 0xFFC0CB,
  'brown': 0xA52A2A,
  'gold': 0xFFD700,
  'beige': 0xF5F5DC,
  'ivory': 0xFFFFF0,
  'khaki': 0xF0E68C,
  'lavender': 0xE6E6FA,
  'salmon': 0xFA8072,
  'coral': 0xFF7F50,
  'crimson': 0xDC143C,
  'indigo': 0x4B0082,
  'violet': 0xEE82EE,
  'turquoise': 0x40E0D0,
  'tan': 0xD2B48C,
  'skyblue': 0x87CEEB,
  'steelblue': 0x4682B4,
  'royalblue': 0x4169E1,
  'darkblue': 0x00008B,
  'darkred': 0x8B0000,
  'darkgreen': 0x006400,
  'darkgray': 0xA9A9A9,
  'darkgrey': 0xA9A9A9,
  'lightgray': 0xD3D3D3,
  'lightgrey': 0xD3D3D3,
  'lightblue': 0xADD8E6,
  'lightgreen': 0x90EE90,
  'lightyellow': 0xFFFFE0,
  'lightpink': 0xFFB6C1,
  'hotpink': 0xFF69B4,
  'deeppink': 0xFF1493,
  'mediumblue': 0x0000CD,
  'midnightblue': 0x191970,
  'forestgreen': 0x228B22,
  'seagreen': 0x2E8B57,
  'slategray': 0x708090,
  'slategrey': 0x708090,
  'dimgray': 0x696969,
  'dimgrey': 0x696969,
  'gainsboro': 0xDCDCDC,
  'whitesmoke': 0xF5F5F5,
  'snow': 0xFFFAFA,
  'aliceblue': 0xF0F8FF,
  'antiquewhite': 0xFAEBD7,
  'azure': 0xF0FFFF,
  'bisque': 0xFFE4C4,
  'blanchedalmond': 0xFFEBCD,
  'burlywood': 0xDEB887,
  'cadetblue': 0x5F9EA0,
  'chartreuse': 0x7FFF00,
  'chocolate': 0xD2691E,
  'cornflowerblue': 0x6495ED,
  'cornsilk': 0xFFF8DC,
  'darkcyan': 0x008B8B,
  'darkgoldenrod': 0xB8860F,
  'darkkhaki': 0xBDB76B,
  'darkmagenta': 0x8B008B,
  'darkolivegreen': 0x556B2F,
  'darkorange': 0xFF8C00,
  'darkorchid': 0x9932CC,
  'darksalmon': 0xE9967A,
  'darkseagreen': 0x8FBC8F,
  'darkslateblue': 0x483D8B,
  'darkslategray': 0x2F4F4F,
  'darkturquoise': 0x00CED1,
  'darkviolet': 0x9400D3,
  'deepskyblue': 0x00BFFF,
  'dodgerblue': 0x1E90FF,
  'firebrick': 0xB22222,
  'floralwhite': 0xFFFAF0,
  'ghostwhite': 0xF8F8FF,
  'goldenrod': 0xDAA520,
  'greenyellow': 0xADFF2F,
  'honeydew': 0xF0FFF0,
  'indianred': 0xCD5C5C,
  'lawngreen': 0x7CFC00,
  'lemonchiffon': 0xFFFACD,
  'lightcoral': 0xF08080,
  'lightcyan': 0xE0FFFF,
  'lightgoldenrodyellow': 0xFAFAD2,
  'lightsalmon': 0xFFA07A,
  'lightseagreen': 0x20B2AA,
  'lightskyblue': 0x87CEFA,
  'lightslategray': 0x778899,
  'lightsteelblue': 0xB0C4DE,
  'limegreen': 0x32CD32,
  'linen': 0xFAF0E6,
  'mediumaquamarine': 0x66CDAA,
  'mediumorchid': 0xBA55D3,
  'mediumpurple': 0x9370DB,
  'mediumseagreen': 0x3CB371,
  'mediumslateblue': 0x7B68EE,
  'mediumspringgreen': 0x00FA9A,
  'mediumturquoise': 0x48D1CC,
  'mediumvioletred': 0xC71585,
  'mintcream': 0xF5FFFA,
  'mistyrose': 0xFFE4E1,
  'moccasin': 0xFFE4B5,
  'navajowhite': 0xFFDEAD,
  'oldlace': 0xFDF5E6,
  'olivedrab': 0x6B8E23,
  'orangered': 0xFF4500,
  'orchid': 0xDA70D6,
  'palegoldenrod': 0xE8D8A0,
  'palegreen': 0x98FB98,
  'paleturquoise': 0xAFEEEE,
  'palevioletred': 0xDB7093,
  'papayawhip': 0xFFEFD5,
  'peachpuff': 0xFFDAB9,
  'peru': 0xCD853F,
  'plum': 0xDDA0DD,
  'powderblue': 0xB0E0E6,
  'rosybrown': 0xBC8F8F,
  'saddlebrown': 0x8B4513,
  'sandybrown': 0xF4A460,
  'seashell': 0xFFF5EE,
  'sienna': 0xA0522D,
  'slateblue': 0x6A5ACD,
  'springgreen': 0x00FF7F,
  'thistle': 0xD8BFD8,
  'tomato': 0xFF6347,
  'wheat': 0xF5DEB3,
  'yellowgreen': 0x9ACD32,
  'rebeccapurple': 0x663399,
};

/// Relative font-size factor, or null when unrecognised. Absolute units are
/// read against a 16px base (the EPUB default), so `12pt`/`16px` = 1.0.
double? _fontSizeFactor(String raw) {
  final value = raw.trim().toLowerCase();
  const keywords = {
    'xx-small': 0.6,
    'x-small': 0.75,
    'small': 0.89,
    'medium': 1.0,
    'large': 1.13,
    'x-large': 1.5,
    'xx-large': 2.0,
    'smaller': 0.83,
    'larger': 1.2,
  };
  final keyword = keywords[value];
  if (keyword != null) return keyword;
  final m = RegExp(r'^([\d.]+)(em|rem|%|px|pt|ex|ch)?$').firstMatch(value);
  if (m == null) return null;
  final n = double.tryParse(m.group(1)!);
  if (n == null || n <= 0) return null;
  switch (m.group(2)) {
    case 'em':
    case 'rem':
      return n;
    case '%':
      return n / 100;
    case 'px':
      return n / 16;
    case 'pt':
      return n * 96 / 72 / 16;
    case 'ex':
      return n * 0.5;
    case 'ch':
      return n * 0.5;
    default:
      return null;
  }
}

double _clampScale(double scale) => scale.clamp(0.4, 4.0);

/// text-indent in em (px/pt read against 16px). Percentages depend on the
/// line width and are ignored; negative (hanging) indents clamp to 0.
double? _indentEm(String raw) {
  final value = raw.trim().toLowerCase();
  final m = RegExp(r'^(-?[\d.]+)(em|rem|px|pt)?$').firstMatch(value);
  if (m == null) return null;
  final n = double.tryParse(m.group(1)!);
  if (n == null) return null;
  final em = switch (m.group(2)) {
    'px' => n / 16,
    'pt' => n * 96 / 72 / 16,
    _ => n,
  };
  return em.clamp(0.0, 4.0);
}

/// A CSS length in em (px/pt read against 16px); null for %/auto/etc.
double? _lengthEm(String raw) {
  final m = RegExp(r'^(-?[\d.]+)(em|rem|px|pt)?$')
      .firstMatch(raw.trim().toLowerCase());
  if (m == null) return null;
  final n = double.tryParse(m.group(1)!);
  if (n == null) return null;
  return switch (m.group(2)) {
    'px' => n / 16,
    'pt' => n * 96 / 72 / 16,
    _ => n,
  };
}

/// Box-model length (padding/margin side) in em: [_lengthEm] plus
/// percentages, which CSS resolves against the containing width —
/// read against the nominal 400px page (25em), so `5%` is 1.25em.
/// `auto`/keywords parse to null.
double? _boxLengthEm(String raw) {
  final value = raw.trim().toLowerCase();
  if (value.endsWith('%')) {
    final n = double.tryParse(value.substring(0, value.length - 1));
    return n == null ? null : n * 0.25;
  }
  return _lengthEm(value);
}

/// CSS box shorthand (`padding`/`margin`) expanded to its four
/// sides: 1 value = all sides, 2 = vertical/horizontal, 3 = top/
/// horizontal/bottom, 4 = top/right/bottom/left. Unparseable sides
/// (e.g. `auto`) stay null instead of poisoning the whole value.
({double? top, double? right, double? bottom, double? left}) _boxSides(
  String raw,
) {
  final tokens = raw
      .trim()
      .split(RegExp(r'\s+'))
      .where((t) => t.isNotEmpty)
      .take(4)
      .map(_boxLengthEm)
      .toList();
  if (tokens.isEmpty) {
    return (top: null, right: null, bottom: null, left: null);
  }
  final top = tokens[0];
  final right = tokens.length > 1 ? tokens[1] : top;
  final bottom = tokens.length > 2 ? tokens[2] : top;
  final left = tokens.length > 3 ? tokens[3] : right;
  return (top: top, right: right, bottom: bottom, left: left);
}

/// Horizontal margins declared on this element itself. CSS margins are not
/// inherited; the box model above deliberately carries a container's
/// horizontal inset to its merged box, but an inline image has a replacement
/// box of its own. Reading that inherited context here would give e.g. an
/// emoji inside `div.others { margin: 1em }` a 1em gap on both sides.
({double? left, double? right}) _ownHorizontalMargins(
  Map<String, String> decls,
) {
  double? side(String? raw) => raw == null
      ? null
      : _boxLengthEm(raw.trim().split(RegExp(r'\s+')).first)?.clamp(-4.0, 4.0);

  double? left;
  double? right;
  final margin = decls['margin'];
  if (margin != null) {
    final sides = _boxSides(margin);
    left = sides.left?.clamp(-4.0, 4.0);
    right = sides.right?.clamp(-4.0, 4.0);
  }
  left = side(decls['margin-left']) ?? left;
  right = side(decls['margin-right']) ?? right;
  return (left: left, right: right);
}

ContentTextAlign? _parseAlign(String raw) {
  switch (raw.trim().toLowerCase()) {
    case 'left':
    case 'start':
      return ContentTextAlign.start;
    case 'center':
    case 'centre':
      return ContentTextAlign.center;
    case 'right':
    case 'end':
      return ContentTextAlign.end;
    case 'justify':
      return ContentTextAlign.justify;
    default:
      return null;
  }
}

/// First colour token inside a shorthand value (`background: #eee url(x)`,
/// `border: 1px solid red`), or null. `transparent` yields 0.
int? _colorInShorthand(String value) {
  // Try progressively: whole value, then each whitespace token, then
  // rgb()/hsl() functions which may contain spaces.
  final fn = RegExp(r'(?:rgba?|hsla?)\([^)]*\)').firstMatch(value);
  if (fn != null) {
    final parsed = _parseCssColor(fn.group(0)!);
    if (parsed != null) return parsed;
  }
  for (final token in value.split(RegExp(r'[\s,]+'))) {
    final parsed = _parseCssColor(token);
    if (parsed != null) return parsed;
  }
  return null;
}

bool _isHidden(dom.Element el, Map<String, String> decls) {
  if (el.attributes.containsKey('hidden')) return true;
  final display = decls['display']?.trim().toLowerCase();
  if (display == 'none') return true;
  final visibility = decls['visibility']?.trim().toLowerCase();
  return visibility == 'hidden' || visibility == 'collapse';
}

/// Splits a comma-separated CSS list without breaking rgb(...)/calc(...).
List<String> _splitCssList(String raw) {
  final out = <String>[];
  var start = 0;
  var depth = 0;
  for (var i = 0; i < raw.length; i++) {
    final c = raw[i];
    if (c == '(') depth++;
    if (c == ')') depth = depth > 0 ? depth - 1 : 0;
    if (c == ',' && depth == 0) {
      out.add(raw.substring(start, i));
      start = i + 1;
    }
  }
  out.add(raw.substring(start));
  return out;
}

/// text-shadow / box-shadow: lengths are em relative to the run font.
/// Returns [] for the explicit `none` keyword, null when nothing parsed.
List<CssShadow>? _parseCssShadows(String raw) {
  final value = raw.trim().toLowerCase();
  if (value.isEmpty || value == 'inherit') return null;
  if (value == 'none') return const [];
  final parsed = <CssShadow>[];
  final tokenRe = RegExp(r'rgba?\([^)]*\)|[^\s]+');
  for (final part in _splitCssList(value)) {
    final tokens = tokenRe.allMatches(part).map((m) => m.group(0)!).toList();
    if (tokens.isEmpty) continue;
    final lengths = <double>[];
    var color = 0xFF000000;
    for (final token in tokens) {
      final length = _lengthEm(token);
      if (length != null && (RegExp(r'^-?[\d.]').hasMatch(token))) {
        lengths.add(length);
      } else {
        final c = _parseCssColor(token);
        if (c != null) color = c;
      }
    }
    if (lengths.length < 2) continue;
    parsed.add(
      CssShadow(
        dxEm: lengths[0].clamp(-2.0, 2.0),
        dyEm: lengths[1].clamp(-2.0, 2.0),
        blurEm: (lengths.length > 2 ? lengths[2] : 0.0).clamp(0.0, 2.0),
        spreadEm: (lengths.length > 3 ? lengths[3] : 0.0).clamp(-1.0, 1.0),
        colorArgb: color,
      ),
    );
  }
  return parsed.isEmpty ? null : List<CssShadow>.unmodifiable(parsed);
}

/// CSS transform subset parser: rotate(deg/rad/turn), scale(x[,y]),
/// scaleX/Y, translate(x[,y]) / translateX/Y (lengths in em, % read
/// against a nominal 10em box). matrix()/skew/perspective unsupported.
TransformData? _parseTransform(String raw) {
  var rotate = 0.0, scaleX = 1.0, scaleY = 1.0, tx = 0.0, ty = 0.0;
  var any = false;
  double? num(String s) => double.tryParse(s.trim());
  double? lenEm(String s) {
    s = s.trim();
    if (s.endsWith('%')) {
      final n = num(s.substring(0, s.length - 1));
      return n == null ? null : n / 100 * 10;
    }
    return _lengthEm(s) ?? num(s)?.let((n) => n / 16);
  }

  for (final m in RegExp(r'([a-z]+)\(([^)]*)\)').allMatches(raw)) {
    final fn = m.group(1)!;
    final args = m
        .group(2)!
        .split(RegExp(r'[,\s]+'))
        .where((a) => a.isNotEmpty)
        .toList();
    switch (fn) {
      case 'rotate':
        if (args.isEmpty) break;
        final a = args.first;
        final n = num(a.replaceAll(RegExp(r'(deg|rad|turn)$'), ''));
        if (n == null) break;
        rotate += a.endsWith('rad')
            ? n * 57.29578
            : a.endsWith('turn')
            ? n * 360
            : n;
        any = true;
      case 'scale':
        if (args.isEmpty) break;
        final x = num(args.first.replaceAll('%', ''));
        if (x == null) break;
        final xv = args.first.endsWith('%') ? x / 100 : x;
        var yv = xv;
        if (args.length > 1) {
          final y = num(args[1].replaceAll('%', ''));
          if (y != null) yv = args[1].endsWith('%') ? y / 100 : y;
        }
        scaleX *= xv.clamp(0.1, 4.0);
        scaleY *= yv.clamp(0.1, 4.0);
        any = true;
      case 'scalex':
        final x = args.isEmpty ? null : num(args.first);
        if (x != null) {
          scaleX *= x.clamp(0.1, 4.0);
          any = true;
        }
      case 'scaley':
        final y = args.isEmpty ? null : num(args.first);
        if (y != null) {
          scaleY *= y.clamp(0.1, 4.0);
          any = true;
        }
      case 'translate':
        if (args.isNotEmpty) tx += lenEm(args.first) ?? 0;
        if (args.length > 1) ty += lenEm(args[1]) ?? 0;
        any = true;
      case 'translatex':
        if (args.isNotEmpty) tx += lenEm(args.first) ?? 0;
        any = true;
      case 'translatey':
        if (args.isNotEmpty) ty += lenEm(args.first) ?? 0;
        any = true;
    }
  }
  if (!any) return null;
  return TransformData(
    rotateDeg: rotate.clamp(-360.0, 360.0),
    scaleX: scaleX,
    scaleY: scaleY,
    translateXEm: tx.clamp(-8.0, 8.0),
    translateYEm: ty.clamp(-8.0, 8.0),
  );
}

extension on double {
  double let(double Function(double) f) => f(this);
}

/// Context for [el]'s children: tag defaults first, presentational
/// attributes next, cascaded CSS last (so CSS always wins). [block] tells
/// whether background/border/font-size land on the block box or on the
/// inline run.
_Ctx _ctxForElement(
  _Ctx ctx,
  dom.Element el,
  Map<String, String> decls, {
  required bool block,
  _WalkEnv? env,
}) {
  final tag = el.localName?.toLowerCase() ?? '';
  var inline = ctx.inline;
  var blockBackground = ctx.blockBackground;
  var borderColor = ctx.borderColor;
  var align = ctx.align;
  var indentEm = ctx.indentEm;
  var fontScale = ctx.fontScale;
  var boxPaddingEm = ctx.boxPaddingEm;
  var boxPaddingHorizontalEm = ctx.boxPaddingHorizontalEm;
  var boxPaddingTopEm = ctx.boxPaddingTopEm;
  var boxPaddingRightEm = ctx.boxPaddingRightEm;
  var boxPaddingBottomEm = ctx.boxPaddingBottomEm;
  var boxPaddingLeftEm = ctx.boxPaddingLeftEm;
  var marginHorizontalEm = ctx.marginHorizontalEm;
  var boxRadiusEm = ctx.boxRadiusEm;
  var boxBorderWidthEm = ctx.boxBorderWidthEm;
  var borderStyle = ctx.borderStyle;
  var borderSides = ctx.borderSides;
  // Vertical margins are per-block (not inherited); horizontal margins stay
  // inherited together with the merged box, as before.
  double? marginTopEm;
  double? marginBottomEm;
  var marginRightEm = ctx.marginRightEm;
  var marginLeftEm = ctx.marginLeftEm;
  // This element's own declared horizontal margins (before ancestor
  // accumulation); duokan-bleed below needs to know whether a declared
  // margin wins over the bleed.
  double? ownMarginLeftEm;
  double? ownMarginRightEm;
  var lineHeight = ctx.lineHeight;
  var backgroundAssetId = ctx.backgroundAssetId;
  var backgroundImageUrl = ctx.backgroundImageUrl;
  var darkBackgroundImageUrl = ctx.darkBackgroundImageUrl;
  var backgroundAspectRatio = ctx.backgroundAspectRatio;
  var footnote = ctx.footnote;
  var vertical = ctx.vertical;
  var rtl = ctx.rtl;
  var pageBreakBefore = ctx.pageBreakBefore;
  var textTransform = ctx.textTransform;
  var preformatted = ctx.preformatted;
  // Vertical margins are NOT inherited (1.0.31): margin is not
  // an inherited CSS property. Inheriting a container's
  // margin-top/bottom stamped it on every descendant block, so
  // each paragraph inside a boxed div paid the container's
  // margin again (device screenshot: headings ~2em apart).
  // The declaring element's own direct text keeps its margin
  // (its ctx is built here); descendants start at null and
  // only their own decls set it. Horizontal margin stays
  // inherited: it insets every child of the merged box alike.
  double? spaceBeforeEm;
  double? spaceAfterEm;
  var backgroundSize = ctx.backgroundSize;
  var backgroundRepeat = ctx.backgroundRepeat;
  var backgroundPosition = ctx.backgroundPosition;
  // position/float are NOT inherited (1.0.30): they apply to the declaring
  // element alone. Inheriting them stamped every leaf under a positioned/
  // floated container as overlay/float — one absolute title container turned
  // its whole bordered box into zero-height overlays that cut the frame run
  // and painted over the text. Each element starts static/in-flow; its own
  // decls below may position/float it. Direct text of the declaring container
  // still carries its ctx; descendants reset. A float-only container whose
  // whole content is one block lends its float to that block after the walk
  // (see the container branch of _walkNodes) — never to every descendant.
  String? floatSide;
  var widthFraction = ctx.widthFraction;
  var columnCount = ctx.columnCount;
  String? positionMode;
  double? posTop;
  double? posLeft;
  double? posRight;
  double? posBottom;
  double? posTopEm;
  double? posBottomEm;
  var boxGroupId = ctx.boxGroupId;
  var keepTogetherGroupId = ctx.keepTogetherGroupId;
  var darkColor = ctx.darkColor;
  var darkBackground = ctx.darkBackground;
  // transform applies to the declaring element alone (like position).
  TransformData? transformData;

  void applyBackground(int? color) {
    if (color == null) return;
    if (block) {
      blockBackground = color == 0 ? null : color;
    } else {
      inline = _inlineWith(inline, background: color == 0 ? null : color);
    }
  }

  void applyFontFactor(double factor) {
    if (block) {
      fontScale = _clampScale(fontScale * factor);
      // Inline relative size restarts from the new block size.
      inline = _inlineWith(inline, fontScale: null);
    } else {
      final current = inline.fontScale ?? 1.0;
      inline = _inlineWith(inline, fontScale: _clampScale(current * factor));
    }
  }

  // --- Tag defaults ---------------------------------------------------------
  switch (tag) {
    case 'b':
    case 'strong':
    case 'th':
    case 'dt':
    case 'summary':
      inline = _inlineWith(inline, bold: true);
    case 'i':
    case 'em':
    case 'cite':
    case 'dfn':
    case 'var':
    case 'address':
      inline = _inlineWith(inline, italic: true);
    case 'u':
    case 'ins':
      inline = _inlineWith(inline, underline: true);
    case 's':
    case 'strike':
    case 'del':
      inline = _inlineWith(inline, strikethrough: true);
    case 'sub':
      inline = _inlineWith(inline, baselineShift: -1);
    case 'sup':
      inline = _inlineWith(inline, baselineShift: 1);
    case 'small':
      applyFontFactor(0.85);
    case 'big':
      applyFontFactor(1.15);
    case 'code':
    case 'kbd':
    case 'samp':
    case 'tt':
      inline = _inlineWith(inline, monospace: true);
    case 'mark':
      // Browser default highlight; CSS below can override it.
      if (inline.backgroundArgb == null) {
        inline = _inlineWith(inline, background: 0xFFFFF59D);
      }
    case 'a':
      final href = el.attributes['href']?.trim();
      if (href != null && href.isNotEmpty) {
        final resolved = _resolveLinkHref(href, ctx.docDir);
        inline = _inlineWith(
          inline,
          linkHref: resolved.$1,
          linkKind: _isNoteref(el) ? 'footnote' : resolved.$2,
          underline: true,
        );
      }
    case 'center':
      align = ContentTextAlign.center;
    case 'figcaption':
    case 'caption':
      align = ContentTextAlign.center;
      applyFontFactor(0.9);
  }
  if (tag == 'th') align ??= ContentTextAlign.center;

  // --- Semantic attributes (footnote / direction / writing mode) ----------
  if (_isFootnoteBody(el)) footnote = true;
  final dir = el.attributes['dir']?.trim().toLowerCase();
  if (dir == 'rtl') rtl = true;
  if (dir == 'ltr') rtl = false;

  // --- Presentational attributes ---------------------------------------------
  final alignAttr = el.attributes['align'];
  if (alignAttr != null) align = _parseAlign(alignAttr) ?? align;
  final bgcolor = el.attributes['bgcolor'];
  if (bgcolor != null) applyBackground(_parseCssColor(bgcolor));
  if (tag == 'font') {
    final color = el.attributes['color'];
    if (color != null) {
      final parsed = _parseCssColor(color);
      if (parsed != null && parsed != 0) {
        inline = _inlineWith(inline, color: parsed);
      }
    }
    final size = el.attributes['size']?.trim();
    if (size != null && size.isNotEmpty) {
      // Legacy 1..7 scale (3 = normal), +/- relative to 3.
      const scales = [0.63, 0.83, 1.0, 1.17, 1.5, 2.0, 3.0];
      int? level;
      if (size.startsWith('+') || size.startsWith('-')) {
        final delta = int.tryParse(size);
        if (delta != null) level = 3 + delta;
      } else {
        level = int.tryParse(size);
      }
      if (level != null) {
        applyFontFactor(scales[level.clamp(1, 7) - 1]);
      }
    }
  }
  if (tag == 'td' || tag == 'th' || tag == 'hr') {
    final color = el.attributes['color'];
    if (color != null) {
      final parsed = _parseCssColor(color);
      if (parsed != null && parsed != 0) {
        inline = _inlineWith(inline, color: parsed);
      }
    }
  }

  // --- Cascaded CSS ------------------------------------------------------------
  // `font` shorthand first so longhands below override it.
  final fontShorthand = decls['font'];
  if (fontShorthand != null) {
    final lower = fontShorthand.toLowerCase();
    if (lower.contains('italic') || lower.contains('oblique')) {
      inline = _inlineWith(inline, italic: true);
    }
    if (RegExp(r'\b(bold|bolder|[6-9]00)\b').hasMatch(lower)) {
      inline = _inlineWith(inline, bold: true);
    }
    final sizeToken = RegExp(
      r'([\d.]+(?:em|rem|%|px|pt))(?:/[\d.]+(?:em|rem|%|px|pt)?)?',
    ).firstMatch(lower);
    if (sizeToken != null) {
      final factor = _fontSizeFactor(sizeToken.group(1)!);
      if (factor != null) applyFontFactor(factor);
    }
  }
  final colorValue = decls['color'];
  if (colorValue != null) {
    final parsed = _parseCssColor(colorValue);
    if (parsed != null && parsed != 0) {
      inline = _inlineWith(inline, color: parsed);
    }
  }
  final bgValue = decls['background-color'];
  if (bgValue != null) applyBackground(_parseCssColor(bgValue));
  final bgShorthand = decls['background'];
  if (bgShorthand != null && bgValue == null) {
    applyBackground(_colorInShorthand(bgShorthand));
  }
  if (block && env != null) {
    // Per-block background image (colour-box artwork). The url is
    // resolved against the document directory; stylesheet-relative urls
    // in a different directory may miss and simply not apply.
    final bgImage = decls['background-image'] ?? bgShorthand;
    final url = bgImage == null
        ? null
        : RegExp(r'''url\(\s*(['"]?)(.*?)\1\s*\)''')
              .firstMatch(bgImage)
              ?.group(2)
              ?.trim();
    if (url != null && url.isNotEmpty && !url.startsWith('data:')) {
      if (url.startsWith('http:') ||
          url.startsWith('https:') ||
          url.startsWith('//')) {
        // Extension HTML (batch111): keep the remote artwork URL;
        // the host downloads it. Local EPUB never fetches.
        if (env.remoteAssets) {
          backgroundImageUrl = url.startsWith('//') ? 'https:$url' : url;
        }
      } else {
        final asset = env.ensureAsset(
          EpubParser._resolveRelative(env.docDir, url),
        );
        if (asset != null) backgroundAssetId = asset.id;
      }
    }
    // Dark-scheme background artwork variant (batch111).
    final darkBgImage =
        decls['@dark-background-image'] ?? decls['@dark-background'];
    final darkUrl = darkBgImage == null
        ? null
        : RegExp(r'''url\(\s*(['"]?)(.*?)\1\s*\)''')
              .firstMatch(darkBgImage)
              ?.group(2)
              ?.trim();
    if (darkUrl != null &&
        darkUrl.isNotEmpty &&
        env.remoteAssets &&
        (darkUrl.startsWith('http:') ||
            darkUrl.startsWith('https:') ||
            darkUrl.startsWith('//'))) {
      darkBackgroundImageUrl = darkUrl.startsWith('//')
          ? 'https:$darkUrl'
          : darkUrl;
    }
    // Declared background-size in px gives decorative artwork its
    // aspect (pageBg 390px 190px); calc()/keywords keep null.
    final bgSizeDecl = decls['background-size']?.trim().toLowerCase();
    if (bgSizeDecl != null) {
      final m = RegExp(
        r'^([\d.]+)px\s+([\d.]+)px$',
      ).firstMatch(bgSizeDecl);
      if (m != null) {
        final w = double.tryParse(m.group(1)!);
        final h = double.tryParse(m.group(2)!);
        if (w != null && h != null && w > 0 && h > 0) {
          backgroundAspectRatio = w / h;
        }
      }
    }
  }
  if (block) {
    // Per-side cascade (top, right, bottom, left). The first declared
    // edge materialises all four sides; inherited legacy borders seed a
    // uniform starting point and explicit `none` cancels only that side.
    List<BlockBorderSide?> writableSides() {
      final existing = borderSides;
      if (existing != null) {
        final copy = List<BlockBorderSide?>.from(existing);
        borderSides = copy;
        return copy;
      }
      final copy = <BlockBorderSide?>[
        for (var i = 0; i < 4; i++)
          ctx.borderColor == null
              ? null
              : BlockBorderSide(
                  colorArgb: ctx.borderColor,
                  widthEm: ctx.boxBorderWidthEm,
                  style: ctx.borderStyle,
                ),
      ];
      borderSides = copy;
      return copy;
    }

    BlockBorderSide mergeBorderSide(BlockBorderSide? base, String value) {
      final lower = value.trim().toLowerCase();
      if (lower.isEmpty) return base ?? const BlockBorderSide();
      var color = base?.colorArgb;
      var width = base?.widthEm;
      var style = base?.style;
      final parsedColor = _colorInShorthand(value);
      if (parsedColor != null && parsedColor != 0) color = parsedColor;
      for (final rawToken in lower.split(RegExp(r'\s+'))) {
        final token = rawToken.replaceAll(';', '');
        if (token == 'none' || token == 'hidden') {
          style = 'none';
          continue;
        }
        if (const {
          'solid',
          'dashed',
          'dotted',
          'double',
          'groove',
          'ridge',
          'inset',
          'outset',
        }.contains(token)) {
          style = token;
        }
        final em = _lengthEm(token);
        if (em != null) width = em.clamp(0.0, 1.0);
      }
      return BlockBorderSide(colorArgb: color, widthEm: width, style: style);
    }

    void setBorderSide(int index, BlockBorderSide side) {
      writableSides()[index] = side;
    }

    // Shorthand / all-side properties first; the directional longhands
    // below override only their own physical side.
    for (final prop in const [
      'border',
      'border-color',
      'border-width',
      'border-style',
      'border-top',
      'border-right',
      'border-bottom',
      'border-left',
    ]) {
      final value = decls[prop];
      if (value == null) continue;
      if (prop == 'border-top') {
        setBorderSide(0, mergeBorderSide(writableSides()[0], value));
      } else if (prop == 'border-right') {
        setBorderSide(1, mergeBorderSide(writableSides()[1], value));
      } else if (prop == 'border-bottom') {
        setBorderSide(2, mergeBorderSide(writableSides()[2], value));
      } else if (prop == 'border-left') {
        setBorderSide(3, mergeBorderSide(writableSides()[3], value));
      } else {
        final sides = writableSides();
        for (var i = 0; i < 4; i++) {
          final base = sides[i];
          if (prop == 'border-color') {
            final parsed = _colorInShorthand(value);
            if (parsed != null && parsed != 0) {
              sides[i] = BlockBorderSide(
                colorArgb: parsed,
                widthEm: base?.widthEm,
                style: base?.style,
              );
            }
          } else if (prop == 'border-width') {
            final em = _lengthEm(value.trim());
            if (em != null) {
              sides[i] = BlockBorderSide(
                colorArgb: base?.colorArgb,
                widthEm: em.clamp(0.0, 1.0),
                style: base?.style,
              );
            }
          } else if (prop == 'border-style') {
            sides[i] = BlockBorderSide(
              colorArgb: base?.colorArgb,
              widthEm: base?.widthEm,
              style: value.trim().toLowerCase(),
            );
          } else {
            sides[i] = mergeBorderSide(base, value);
          }
        }
      }
    }
    if (borderSides != null) {
      // Keep the old uniform projection populated for legacy readers/tests;
      // the per-side list, when present, is authoritative in layout.
      final visible = borderSides!
          .whereType<BlockBorderSide>()
          .where((s) => s.isVisible)
          .toList();
      if (visible.isNotEmpty) {
        borderColor = visible.first.colorArgb;
        boxBorderWidthEm = visible.first.widthEm;
        borderStyle = visible.first.style;
      } else {
        borderColor = null;
      }
    }
    // duokan-text-indent is the Duokan spelling of text-indent;
    // standard declaration wins when both are present.
    final indent = decls['text-indent'] ?? decls['duokan-text-indent'];
    if (indent != null) indentEm = _indentEm(indent) ?? indentEm;
    // Colour-box geometry (1.0.26): padding shorthand per CSS
    // (1 value all sides, 2 = vertical/horizontal, 3 = top/
    // horizontal/bottom, 4 = top/right/bottom/left), then the
    // padding-* longhands override their side. The merged-box
    // model paints symmetric padding, so each axis keeps the
    // larger of its two sides — never the smaller, which is how
    // `padding: 0 1em` used to store 0 and press the border into
    // the glyphs. Border-radius keeps its first value.
    double? sideEm(String? raw) =>
        raw == null ? null : _boxLengthEm(raw.trim());
    double axisMax(double? a, double? b, double? current) {
      final values = [?a, ?b];
      if (values.length == 2) {
        return values.reduce((x, y) => x > y ? x : y).clamp(0.0, 3.0);
      }
      final single = values.single;
      final other = current ?? single;
      return (single > other ? single : other).clamp(0.0, 3.0);
    }

    final padding = decls['padding'];
    if (padding != null) {
      final sides = _boxSides(padding);
      // 1.0.28: exact per-side CSS values, no axis-max merging.
      if (sides.top != null) boxPaddingTopEm = sides.top!.clamp(0.0, 3.0);
      if (sides.right != null) {
        boxPaddingRightEm = sides.right!.clamp(0.0, 3.0);
      }
      if (sides.bottom != null) {
        boxPaddingBottomEm = sides.bottom!.clamp(0.0, 3.0);
      }
      if (sides.left != null) boxPaddingLeftEm = sides.left!.clamp(0.0, 3.0);
      if (sides.top != null || sides.bottom != null) {
        boxPaddingEm = axisMax(sides.top, sides.bottom, null);
      }
      if (sides.left != null || sides.right != null) {
        boxPaddingHorizontalEm = axisMax(sides.left, sides.right, null);
      }
    }
    final padTop = sideEm(decls['padding-top']);
    if (padTop != null) boxPaddingTopEm = padTop.clamp(0.0, 3.0);
    final padBottom = sideEm(decls['padding-bottom']);
    if (padBottom != null) boxPaddingBottomEm = padBottom.clamp(0.0, 3.0);
    if (padTop != null || padBottom != null) {
      boxPaddingEm = axisMax(padTop, padBottom, boxPaddingEm);
    }
    final padLeft = sideEm(decls['padding-left']);
    if (padLeft != null) boxPaddingLeftEm = padLeft.clamp(0.0, 3.0);
    final padRight = sideEm(decls['padding-right']);
    if (padRight != null) boxPaddingRightEm = padRight.clamp(0.0, 3.0);
    if (padLeft != null || padRight != null) {
      boxPaddingHorizontalEm = axisMax(
        padLeft,
        padRight,
        boxPaddingHorizontalEm,
      );
    }
    final radius = decls['border-radius'];
    if (radius != null) {
      final first = radius
          .split('/')
          .first
          .trim()
          .split(RegExp(r'\s+'))
          .firstOrNull;
      final em = first == null ? null : _lengthEm(first);
      if (em != null) boxRadiusEm = em.clamp(0.0, 2.0);
    }
  }
  final weight = decls['font-weight']?.trim().toLowerCase();
  if (weight != null) {
    final numeric = int.tryParse(weight);
    if (weight == 'bold' || weight == 'bolder' || (numeric ?? 0) >= 600) {
      inline = _inlineWith(inline, bold: true);
    } else if (weight == 'normal' ||
        weight == 'lighter' ||
        (numeric != null && numeric <= 500)) {
      inline = _inlineWith(inline, bold: false);
    }
  }
  final fontStyle = decls['font-style']?.trim().toLowerCase();
  if (fontStyle != null) {
    if (fontStyle.startsWith('italic') || fontStyle.startsWith('oblique')) {
      inline = _inlineWith(inline, italic: true);
    } else if (fontStyle == 'normal') {
      inline = _inlineWith(inline, italic: false);
    }
  }
  final decoration = (decls['text-decoration-line'] ?? decls['text-decoration'])
      ?.trim()
      .toLowerCase();
  if (decoration != null) {
    if (decoration == 'none') {
      inline = _inlineWith(inline, underline: false, strikethrough: false);
    } else {
      if (decoration.contains('underline')) {
        inline = _inlineWith(inline, underline: true);
      }
      if (decoration.contains('line-through')) {
        inline = _inlineWith(inline, strikethrough: true);
      }
    }
  }
  final sizeValue = decls['font-size'];
  if (sizeValue != null) {
    final factor = _fontSizeFactor(sizeValue);
    if (factor != null) applyFontFactor(factor);
  }
  final alignValue = decls['text-align'];
  if (alignValue != null) align = _parseAlign(alignValue) ?? align;
  final verticalAlign = decls['vertical-align']?.trim().toLowerCase();
  if (verticalAlign != null) {
    if (verticalAlign == 'super') {
      inline = _inlineWith(inline, baselineShift: 1, verticalAlign: null);
    } else if (verticalAlign == 'sub') {
      inline = _inlineWith(inline, baselineShift: -1, verticalAlign: null);
    } else if (verticalAlign == 'baseline') {
      inline = _inlineWith(inline, baselineShift: 0, verticalAlign: null);
    } else if (const {
      'middle',
      'top',
      'bottom',
      'text-top',
      'text-bottom',
    }.contains(verticalAlign)) {
      inline = _inlineWith(
        inline,
        baselineShift: 0,
        verticalAlign: verticalAlign,
      );
    }
  }
  final textShadowValue = decls['text-shadow'];
  if (textShadowValue != null) {
    final parsed = _parseCssShadows(textShadowValue);
    if (parsed != null) inline = _inlineWith(inline, textShadows: parsed);
  }
  final boxShadowValue = decls['box-shadow'];
  if (boxShadowValue != null) {
    final parsed = _parseCssShadows(boxShadowValue);
    if (parsed != null) inline = _inlineWith(inline, boxShadows: parsed);
  }
  final family = decls['font-family'];
  if (family != null) {
    // Fallback chain: first named (non-generic) family wins, so
    // `font-family: serif, "My Font"` still reaches the embedded face.
    final candidates = family
        .split(',')
        .map((f) => f.trim().replaceAll(RegExp(r'''^["']|["']$'''), '').trim())
        .where((f) => f.isNotEmpty)
        .toList();
    const genericFamilies = {
      'serif',
      'sans-serif',
      'cursive',
      'fantasy',
      'system-ui',
      'inherit',
      'initial',
    };
    final first = candidates.firstWhere(
      (f) => !genericFamilies.contains(f.toLowerCase()),
      orElse: () => candidates.isEmpty ? '' : candidates.first,
    );
    final lower = first.toLowerCase();
    if (const {
      'monospace',
      'courier',
      'courier new',
      'consolas',
      'menlo',
    }.contains(lower)) {
      inline = _inlineWith(inline, monospace: true, fontFamily: null);
    } else if (const {
      'serif',
      'sans-serif',
      'cursive',
      'fantasy',
      'system-ui',
      'inherit',
      'initial',
    }.contains(lower)) {
      // Generic families map to the reader's own font choice.
      inline = _inlineWith(inline, fontFamily: null);
    } else if (first.isNotEmpty) {
      inline = _inlineWith(inline, fontFamily: first);
    }
  }
  final lineHeightValue = decls['line-height']?.trim().toLowerCase();
  if (lineHeightValue != null && lineHeightValue != 'normal') {
    final unitless = double.tryParse(lineHeightValue);
    if (unitless != null && unitless > 0) {
      lineHeight = unitless.clamp(0.8, 3.0);
    } else {
      final factor = _fontSizeFactor(lineHeightValue);
      if (factor != null) lineHeight = factor.clamp(0.8, 3.0);
    }
  }
  final letterSpacing = decls['letter-spacing'];
  if (letterSpacing != null) {
    final em = _lengthEm(letterSpacing);
    if (em != null) {
      inline = _inlineWith(inline, letterSpacingEm: em.clamp(-0.2, 1.0));
    }
  }
  final transform = decls['text-transform']?.trim().toLowerCase();
  if (transform != null) {
    textTransform = transform == 'none' ? null : transform;
  }
  final whiteSpace = decls['white-space']?.trim().toLowerCase();
  if (whiteSpace != null) {
    preformatted =
        whiteSpace == 'pre' ||
        whiteSpace == 'pre-wrap' ||
        whiteSpace == 'pre-line';
  }
  final writingMode = (decls['writing-mode'] ?? decls['-epub-writing-mode'])
      ?.trim()
      .toLowerCase();
  if (writingMode != null) {
    vertical = writingMode.startsWith('vertical');
  }
  final direction = decls['direction']?.trim().toLowerCase();
  if (direction == 'rtl') rtl = true;
  if (direction == 'ltr') rtl = false;
  final breakBefore = (decls['break-before'] ?? decls['page-break-before'])
      ?.trim()
      .toLowerCase();
  if (breakBefore == 'page' ||
      breakBefore == 'always' ||
      breakBefore == 'left' ||
      breakBefore == 'right') {
    pageBreakBefore = true;
  }
  // break-inside: avoid (1.0.34): chat bubbles (div.others /
  // div.me) are atomic cards — avatar, name and bubble must
  // not split across pages. Each avoid container gets its own
  // keep-together group id inherited by its blocks.
  final breakInside =
      (decls['break-inside'] ??
              decls['page-break-inside'] ??
              decls['-webkit-column-break-inside'])
          ?.trim()
          .toLowerCase();
  if (block && breakInside == 'avoid') {
    keepTogetherGroupId = _nextBoxGroupId++;
  }

  if (block) {
    // Block margins (em) add to the reader's own paragraph gaps;
    // horizontal margins inset the whole block box (1.0.26 — they
    // were dropped, so `margin: 0 1em` boxes sat flush to the page
    // edge). `auto` sides parse to null and keep the inherited
    // value: auto centring needs a declared width, which the
    // merged-box model does not carry.
    double? marginSide(String? raw) {
      if (raw == null) return null;
      final em = _boxLengthEm(raw.trim().split(RegExp(r'\s+')).first);
      return em?.clamp(-4.0, 4.0);
    }

    // Horizontal margins ACCUMULATE down the tree: the flat block model
    // stamps a container's inset onto its leaves, so a child's own
    // margin sits INSIDE that inset (CSS: content x = ancestor margins
    // + own margin). Replacing instead dropped the container inset
    // whenever a generic rule declared a margin — chat EPUBs declare
    // `div.others{margin:1em}` around `p.name{margin:0}` whose avatar
    // hangs at `margin-left:-3em`; with the 1em container inset lost,
    // the avatar slot sat at the page edge and the negative margin
    // pushed its left half off-screen (device screenshot). Vertical
    // margins keep replace semantics (CSS margin collapsing).
    // Absolutely/fixed positioned boxes are their own containing
    // block: their declared margin does not add the ancestor inset.
    final inheritedMarginLeftEm = marginLeftEm;
    final inheritedMarginRightEm = marginRightEm;
    void acceptMarginSides({
      double? top,
      double? right,
      double? bottom,
      double? left,
    }) {
      if (top != null) {
        marginTopEm = top.clamp(-4.0, 4.0);
        // Legacy positive spacing is still populated; negative spacing is
        // read from marginTopEm directly by the paginator.
        spaceBeforeEm = top >= 0 ? top.clamp(0.0, 4.0) : null;
      }
      if (bottom != null) {
        marginBottomEm = bottom.clamp(-4.0, 4.0);
        spaceAfterEm = bottom >= 0 ? bottom.clamp(0.0, 4.0) : null;
      }
      // Longhand after shorthand overrides that side of the shorthand;
      // accumulation onto the ancestor inset happens once, below.
      if (right != null) ownMarginRightEm = right.clamp(-4.0, 4.0);
      if (left != null) ownMarginLeftEm = left.clamp(-4.0, 4.0);
    }

    final margin = decls['margin'];
    if (margin != null) {
      final sides = _boxSides(margin);
      acceptMarginSides(
        top: sides.top,
        right: sides.right,
        bottom: sides.bottom,
        left: sides.left,
      );
    }
    acceptMarginSides(
      top: marginSide(decls['margin-top']),
      right: marginSide(decls['margin-right']),
      bottom: marginSide(decls['margin-bottom']),
      left: marginSide(decls['margin-left']),
    );
    final positionDecl = decls['position']?.trim().toLowerCase();
    final ownContainingBlock =
        positionDecl == 'absolute' || positionDecl == 'fixed';
    if (ownMarginLeftEm != null) {
      marginLeftEm =
          ((ownContainingBlock ? 0.0 : (inheritedMarginLeftEm ?? 0.0)) +
                  ownMarginLeftEm!)
              .clamp(-4.0, 4.0);
    }
    if (ownMarginRightEm != null) {
      marginRightEm =
          ((ownContainingBlock ? 0.0 : (inheritedMarginRightEm ?? 0.0)) +
                  ownMarginRightEm!)
              .clamp(-4.0, 4.0);
    }
    if (ownMarginLeftEm != null || ownMarginRightEm != null) {
      final horizontal = [
        ?marginLeftEm,
        ?marginRightEm,
      ].map((v) => v.clamp(0.0, 3.0)).toList();
      if (horizontal.isNotEmpty) {
        marginHorizontalEm = horizontal.reduce((a, b) => a > b ? a : b);
      }
    }
    final floatValue = decls['float']?.trim().toLowerCase();
    if (floatValue == 'left' || floatValue == 'right') {
      floatSide = floatValue;
    } else if (floatValue == 'none') {
      floatSide = null;
    }
    final widthValue = decls['width'] ?? decls['max-width'];
    if (widthValue != null) {
      widthFraction = _widthFraction(widthValue) ?? widthFraction;
    }
    final bgRepeat = decls['background-repeat']?.trim().toLowerCase();
    if (bgRepeat != null) {
      backgroundRepeat = !bgRepeat.contains('no-repeat');
    } else if (bgShorthand != null) {
      // Shorthand carries repeat too: `background: url(x) no-repeat
      // center / contain` (1.0.22 — ignoring it left decorative
      // plates at the reader's tiling/cropping defaults).
      final lower = bgShorthand.toLowerCase();
      if (lower.contains('no-repeat')) {
        backgroundRepeat = false;
      } else if (RegExp(r'\brepeat(-x|-y)?\b').hasMatch(lower)) {
        backgroundRepeat = true;
      }
    }
    final bgPos = decls['background-position']?.trim().toLowerCase();
    if (bgPos != null && bgPos.isNotEmpty) backgroundPosition = bgPos;
    // Gradient backgrounds approximate to their first colour stop
    // when no solid background colour is declared (1.0.19).
    final bgImageDecl = decls['background-image'] ?? decls['background'];
    if (bgImageDecl != null &&
        bgImageDecl.contains('gradient(') &&
        blockBackground == null) {
      blockBackground = _colorInShorthand(bgImageDecl);
    }
    final bgSize = decls['background-size']?.trim().toLowerCase();
    if (bgSize != null) {
      if (bgSize.contains('contain')) {
        backgroundSize = 'contain';
      } else if (bgSize.contains('cover')) {
        backgroundSize = 'cover';
      }
    } else if (bgShorthand != null) {
      // Shorthand size follows the position slash: `center / contain`.
      final withoutUrl = bgShorthand.toLowerCase().replaceAll(
        RegExp(r'url\([^)]*\)'),
        '',
      );
      final slash = withoutUrl.split('/').skip(1).join('/');
      if (slash.contains('contain')) {
        backgroundSize = 'contain';
      } else if (slash.contains('cover')) {
        backgroundSize = 'cover';
      }
    }
    // 1.0.21 layout: multi-column + positioned boxes. `columns` is the
    // shorthand (count and/or width); longhand column-count wins when
    // both are declared. Vendor-prefixed spellings occur in the wild.
    final columnsValue =
        decls['columns'] ?? decls['-epub-columns'] ?? decls['-webkit-columns'];
    if (columnsValue != null) {
      columnCount = _parseColumnsShorthand(columnsValue);
    }
    final columnCountValue =
        decls['column-count'] ??
        decls['-epub-column-count'] ??
        decls['-webkit-column-count'];
    if (columnCountValue != null) {
      columnCount = _parseColumnCount(columnCountValue);
    }
    final positionValue = decls['position']?.trim().toLowerCase();
    if (positionValue != null) {
      if (const {'absolute', 'relative', 'fixed'}.contains(positionValue)) {
        positionMode = positionValue;
        // A newly positioned box does not inherit an ancestor's
        // offsets; its own top/left/... below refill them.
        posTop = null;
        posLeft = null;
        posRight = null;
        posBottom = null;
        posTopEm = null;
        posBottomEm = null;
        if (positionValue != 'relative') {
          // An absolute/fixed element is its OWN box (1.0.32):
          // border/padding/radius/margin/width/background are
          // not inherited properties in CSS. The merged-frame
          // model stamps a container's box onto its in-flow
          // leaves, but stamping div.cha's 3px double border
          // onto #cha_name (which declares only background +
          // padding:3px 6px) turned the small title pill into
          // a giant bordered block. Whatever this element does
          // not declare itself starts empty; its descendants
          // still inherit from it. (Stored books keep the old
          // fields; pagination's exact overlay geometry makes
          // the pill small without re-import.)
          bool declares(List<String> props) => props.any(decls.containsKey);
          if (!declares(const [
            'border',
            'border-color',
            'border-width',
            'border-style',
            'border-top',
            'border-right',
            'border-bottom',
            'border-left',
          ])) {
            borderColor = null;
            boxBorderWidthEm = null;
            borderStyle = null;
            borderSides = null;
          }
          if (!declares(const [
            'padding',
            'padding-top',
            'padding-right',
            'padding-bottom',
            'padding-left',
          ])) {
            boxPaddingEm = null;
            boxPaddingHorizontalEm = null;
            boxPaddingTopEm = null;
            boxPaddingRightEm = null;
            boxPaddingBottomEm = null;
            boxPaddingLeftEm = null;
          }
          if (!decls.containsKey('border-radius')) boxRadiusEm = null;
          if (!declares(const ['margin', 'margin-left', 'margin-right'])) {
            marginHorizontalEm = null;
            marginLeftEm = null;
            marginRightEm = null;
          }
          // width:auto is shrink-to-fit, not the ancestor's width.
          if (!declares(const ['width', 'max-width']) ||
              decls['width']?.trim().toLowerCase() == 'auto') {
            widthFraction = null;
          }
          if (!declares(const [
            'background',
            'background-color',
            'background-image',
          ])) {
            blockBackground = null;
            backgroundAssetId = null;
            backgroundImageUrl = null;
            darkBackgroundImageUrl = null;
            backgroundAspectRatio = null;
            backgroundSize = null;
            backgroundRepeat = null;
            backgroundPosition = null;
          }
        }
      } else {
        // static/sticky/unknown: back to in-flow, offsets inert.
        positionMode = null;
        posTop = null;
        posLeft = null;
        posRight = null;
        posBottom = null;
        posTopEm = null;
        posBottomEm = null;
      }
    }
    // Box instance identity (1.0.33): an element declaring its
    // own border/background is a new source container — every
    // div.cha gets its own id so identical frames never merge
    // into one box. Absolute/fixed children keep the
    // CONTAINING box's id (anchor ownership); their own
    // decoration was already un-stamped above. Nested
    // containers override outer ones, matching the stamped
    // box model.
    if (positionMode != 'absolute' && positionMode != 'fixed') {
      bool declaresBox() {
        for (final prop in const [
          'border',
          'border-color',
          'border-width',
          'border-style',
          'border-top',
          'border-right',
          'border-bottom',
          'border-left',
        ]) {
          final value = decls[prop]?.trim().toLowerCase();
          if (value != null &&
              value.isNotEmpty &&
              value != 'none' &&
              value != '0' &&
              !value.startsWith('0 ')) {
            return true;
          }
        }
        for (final prop in const [
          'background',
          'background-color',
          'background-image',
        ]) {
          final value = decls[prop]?.trim().toLowerCase();
          if (value != null &&
              value.isNotEmpty &&
              value != 'none' &&
              value != 'transparent') {
            return true;
          }
        }
        return false;
      }

      if (declaresBox()) boxGroupId = _nextBoxGroupId++;
    }
    if (decls.containsKey('top')) {
      posTop = _posFraction(decls['top']!, vertical: true);
      posTopEm = _posEm(decls['top']!);
    }
    if (decls.containsKey('bottom')) {
      posBottom = _posFraction(decls['bottom']!, vertical: true);
      posBottomEm = _posEm(decls['bottom']!);
    }
    if (decls.containsKey('left')) {
      posLeft = _posFraction(decls['left']!, vertical: false);
    }
    if (decls.containsKey('right')) {
      posRight = _posFraction(decls['right']!, vertical: false);
    }
  }
  final fontVariant = decls['font-variant']?.trim().toLowerCase();
  if (fontVariant != null && fontVariant.contains('small-caps')) {
    // Approximate small caps: uppercase at a slightly reduced size.
    textTransform = 'uppercase';
    applyFontFactor(0.9);
  }
  final opacity = double.tryParse(decls['opacity']?.trim() ?? '');
  if (opacity != null && opacity < 1) {
    final alpha = (opacity.clamp(0.0, 1.0) * 255).round();
    int? fade(int? color) =>
        color == null ? null : (alpha << 24) | (color & 0x00FFFFFF);
    inline = _inlineWith(inline, color: fade(inline.colorArgb));
    blockBackground = fade(blockBackground);
  }

  // <legend> sits ON its fieldset's border in browsers; in our
  // merged-box model it must not inherit that border, or the
  // legend alone gets painted as an empty bordered box with the
  // title overlapping its edge (1.0.17 device report: orange
  // 联盟 over a blue rounded frame). The legend renders as its
  // own title line; the following siblings carry the border and
  // merge into the one box under it.
  if (tag == 'legend') {
    borderColor = null;
    borderSides = null;
  }

  // @media dark-scheme colour overrides (synthetic cascade keys).
  final darkColorValue = decls['@dark-color'];
  if (darkColorValue != null) {
    final parsed = _parseCssColor(darkColorValue);
    if (parsed != null && parsed != 0) {
      darkColor = parsed;
      inline = _inlineWith(inline, darkColor: parsed);
    }
  }
  final darkBgValue =
      decls['@dark-background-color'] ?? decls['@dark-background'];
  if (darkBgValue != null) {
    final parsed =
        _parseCssColor(darkBgValue) ?? _colorInShorthand(darkBgValue);
    if (parsed != null) {
      darkBackground = parsed == 0 ? null : parsed;
      if (!block) {
        inline = _inlineWith(
          inline,
          darkBackground: parsed == 0 ? null : parsed,
        );
      }
    }
  }

  if (block) {
    // duokan-bleed: extend the box to the named page edges. Modelled
    // as negative margins (the painter already bleeds negative-margin
    // boxes past the content column); ~1em approximates the reader
    // page margin. Declared margins win.
    final bleed = decls['duokan-bleed']?.trim().toLowerCase();
    if (bleed != null && bleed != 'none') {
      // Bleed reaches the page edge: it overrides any accumulated
      // ancestor inset, but a margin declared on this element wins.
      if (bleed.contains('left') && ownMarginLeftEm == null) {
        marginLeftEm = -1.0;
      }
      if (bleed.contains('right') && ownMarginRightEm == null) {
        marginRightEm = -1.0;
      }
      if (bleed.contains('top') && marginTopEm == null) {
        marginTopEm = -1.0;
        spaceBeforeEm = null;
      }
      if (bleed.contains('bottom') && marginBottomEm == null) {
        marginBottomEm = -1.0;
        spaceAfterEm = null;
      }
      final horizontal = [?marginLeftEm, ?marginRightEm];
      if (horizontal.isNotEmpty) {
        marginHorizontalEm = horizontal
            .map((v) => v.clamp(0.0, 3.0))
            .reduce((a, b) => a > b ? a : b);
      }
    }
    // CSS transform subset: rotate/scale/translate. Scale folds into
    // font size / width fraction so flow height stays honest; the
    // stored transform keeps rotate/translate for the painter.
    final transformValue = decls['transform']?.trim().toLowerCase();
    if (transformValue != null && transformValue != 'none') {
      final parsed = _parseTransform(transformValue);
      if (parsed != null) {
        if (parsed.scaleY != 1) {
          fontScale = _clampScale(fontScale * parsed.scaleY);
        }
        if (parsed.scaleX != 1) {
          widthFraction = ((widthFraction ?? 1.0) * parsed.scaleX).clamp(
            0.05,
            1.0,
          );
        }
        final visual = TransformData(
          rotateDeg: parsed.rotateDeg,
          translateXEm: parsed.translateXEm,
          translateYEm: parsed.translateYEm,
        );
        transformData = visual.isIdentity ? null : visual;
      }
    }
  }

  return ctx.copyWith(
    inline: inline,
    blockBackground: blockBackground,
    borderColor: borderColor,
    align: align,
    indentEm: indentEm,
    fontScale: fontScale,
    boxPaddingEm: boxPaddingEm,
    boxPaddingHorizontalEm: boxPaddingHorizontalEm,
    boxPaddingTopEm: boxPaddingTopEm,
    boxPaddingRightEm: boxPaddingRightEm,
    boxPaddingBottomEm: boxPaddingBottomEm,
    boxPaddingLeftEm: boxPaddingLeftEm,
    marginHorizontalEm: marginHorizontalEm,
    boxRadiusEm: boxRadiusEm,
    boxBorderWidthEm: boxBorderWidthEm,
    borderStyle: borderStyle,
    borderSides: borderSides,
    marginTopEm: marginTopEm,
    marginRightEm: marginRightEm,
    marginBottomEm: marginBottomEm,
    marginLeftEm: marginLeftEm,
    lineHeight: lineHeight,
    backgroundAssetId: backgroundAssetId,
    backgroundImageUrl: backgroundImageUrl,
    darkBackgroundImageUrl: darkBackgroundImageUrl,
    backgroundAspectRatio: backgroundAspectRatio,
    footnote: footnote,
    vertical: vertical,
    rtl: rtl,
    pageBreakBefore: pageBreakBefore,
    textTransform: textTransform,
    preformatted: preformatted,
    spaceBeforeEm: spaceBeforeEm,
    spaceAfterEm: spaceAfterEm,
    backgroundSize: backgroundSize,
    backgroundRepeat: backgroundRepeat,
    backgroundPosition: backgroundPosition,
    floatSide: floatSide,
    widthFraction: widthFraction,
    columnCount: columnCount,
    positionMode: positionMode,
    posTop: posTop,
    posLeft: posLeft,
    posRight: posRight,
    posBottom: posBottom,
    posTopEm: posTopEm,
    posBottomEm: posBottomEm,
    boxGroupId: boxGroupId,
    keepTogetherGroupId: keepTogetherGroupId,
    darkColor: darkColor,
    darkBackground: darkBackground,
    transform: transformData,
  );
}

/// `column-count` value: an integer >= 2 (clamped to a phone-sane 6),
/// or null for `auto`/1/invalid (single column flow).
int? _parseColumnCount(String raw) {
  final n = int.tryParse(raw.trim().toLowerCase());
  if (n == null || n < 2) return null;
  return n.clamp(2, 6);
}

/// `columns` shorthand: `3`, `200px`, `12em 3`, `auto`. An explicit
/// integer count wins; a lone width is read against the nominal 400px
/// page width (floor, at least 2 when it divides the page at all).
int? _parseColumnsShorthand(String raw) {
  int? count;
  double? widthPx;
  for (final token in raw.trim().toLowerCase().split(RegExp(r'\s+'))) {
    if (token.isEmpty || token == 'auto') continue;
    final asInt = int.tryParse(token);
    if (asInt != null) {
      count = asInt;
      continue;
    }
    final em = _lengthEm(token);
    if (em != null && em > 0) widthPx = em * 16;
  }
  if (count != null) return count < 2 ? null : count.clamp(2, 6);
  if (widthPx == null || widthPx <= 0) return null;
  final derived = (400 / widthPx).floor();
  return derived < 2 ? null : derived.clamp(2, 6);
}

/// CSS offset (`top`/`left`/...) as a fraction of the nominal page:
/// % directly, px/em/rem/pt against nominal height 800 (vertical) or
/// width 400 (horizontal), vw/vh as %. `auto`/invalid = null.
/// Clamped to -0.2..1 so a wild offset cannot park a block off-page.
/// Source container box instance counter (1.0.33). Uniqueness
/// only needs to hold within a chapter (signatures compare
/// neighbouring blocks), so a process-wide counter is exact.
int _nextBoxGroupId = 1;

/// CSS px/em/rem/pt offset in em (1.0.33): px converts /16,
/// exactly like padding, so top:-13px paints at -13/16 em.
/// Percentages return null (they stay page fractions).
double? _posEm(String raw) {
  final value = raw.trim().toLowerCase();
  final m = RegExp(r'^(-?[\d.]+)(px|em|rem|pt)?$').firstMatch(value);
  if (m == null) return null;
  final n = double.tryParse(m.group(1)!);
  if (n == null) return null;
  final em = switch (m.group(2)) {
    'em' || 'rem' => n,
    'pt' => n / 12,
    _ => n / 16, // px or bare number
  };
  return em.clamp(-4.0, 8.0);
}

double? _posFraction(String raw, {required bool vertical}) {
  final value = raw.trim().toLowerCase();
  if (value.isEmpty || value == 'auto') return null;
  final m = RegExp(r'^(-?[\d.]+)(%|px|em|rem|pt|vw|vh)?$').firstMatch(value);
  if (m == null) return null;
  final n = double.tryParse(m.group(1)!);
  if (n == null) return null;
  final nominal = vertical ? 800.0 : 400.0;
  final fraction = switch (m.group(2)) {
    '%' || 'vw' || 'vh' => n / 100,
    'em' || 'rem' => n * 16 / nominal,
    'pt' => n * 96 / 72 / nominal,
    _ => n / nominal, // px, or a bare number read as px
  };
  return fraction.clamp(-0.2, 1.0);
}

/// Fixed-layout chapter signals decidable at parse time: a viewport
/// meta with numeric width/height (`width=600, height=800`, the
/// pre-paginated signature; `width=device-width` is reflowable), or
/// html/body carrying both a fixed width and a fixed height.
bool _chapterFixedPage(dom.Document doc, dom.Element body, _CssRules css) {
  for (final meta in doc.querySelectorAll('meta')) {
    if ((meta.attributes['name'] ?? '').trim().toLowerCase() != 'viewport') {
      continue;
    }
    final content = (meta.attributes['content'] ?? '').toLowerCase();
    if (RegExp(r'(?:width|height)\s*=\s*[\d.]+').hasMatch(content)) {
      return true;
    }
  }
  bool fixedSize(dom.Element? el) {
    if (el == null) return false;
    final decls = css.computedFor(el);
    bool fixedLength(String? raw) {
      if (raw == null) return false;
      final em = _lengthEm(raw.trim().split(RegExp(r'\s+')).first);
      return em != null && em > 0;
    }

    return fixedLength(decls['width']) && fixedLength(decls['height']);
  }

  return fixedSize(body) || fixedSize(doc.documentElement);
}

/// CSS width to a fraction of the text column: % directly, em/px
/// against a nominal 24em column. Null for auto/none.
double? _widthFraction(String raw) {
  final value = raw.trim().toLowerCase();
  if (value.endsWith('%')) {
    final n = double.tryParse(value.substring(0, value.length - 1));
    if (n == null || n <= 0) return null;
    return (n / 100).clamp(0.05, 1.0);
  }
  final em = _lengthEm(value);
  if (em == null || em <= 0) return null;
  return (em / 24).clamp(0.05, 1.0);
}

/// epub:type / role / class markers for footnote references and bodies.
String _semanticMarkers(dom.Element el) {
  final parts = <String>[];
  for (final entry in el.attributes.entries) {
    final key = entry.key.toString().toLowerCase();
    if (key.endsWith('type') || key == 'role' || key == 'class') {
      parts.add(entry.value.toLowerCase());
    }
  }
  return parts.join(' ');
}

bool _isNoteref(dom.Element el) {
  final markers = _semanticMarkers(el);
  return markers.contains('noteref') ||
      markers.contains('doc-noteref') ||
      markers.contains('footnote-ref') ||
      markers.contains('endnote-ref');
}

bool _isFootnoteBody(dom.Element el) {
  final markers = _semanticMarkers(el);
  return markers.contains('footnote') ||
      markers.contains('endnote') ||
      markers.contains('doc-footnote') ||
      markers.contains('doc-endnote');
}

/// Resolves an internal href to `container/path#fragment`; returns the
/// href to store and its kind (`internal`/`external`).
(String, String) _resolveLinkHref(String href, String docDir) {
  final lower = href.toLowerCase();
  if (lower.startsWith('http:') ||
      lower.startsWith('https:') ||
      lower.startsWith('mailto:') ||
      lower.startsWith('//')) {
    return (href, 'external');
  }
  if (href.startsWith('#')) return (href, 'internal');
  final hash = href.indexOf('#');
  final path = hash >= 0 ? href.substring(0, hash) : href;
  final fragment = hash >= 0 ? href.substring(hash) : '';
  if (path.isEmpty) return (href, 'internal');
  final resolved = EpubParser._resolveRelative(docDir, path);
  return ('$resolved$fragment', 'internal');
}

String _applyTextTransform(String text, String? transform) {
  switch (transform) {
    case 'uppercase':
      return text.toUpperCase();
    case 'lowercase':
      return text.toLowerCase();
    case 'capitalize':
      return text.replaceAllMapped(
        RegExp(r'(^|\s)(\S)'),
        (m) => '${m.group(1)}${m.group(2)!.toUpperCase()}',
      );
    default:
      return text;
  }
}

// --- Inline text accumulation -------------------------------------------------

class _Seg {
  const _Seg(this.text, this.style, {this.isBreak = false});

  final String text;
  final InlineStyle style;
  final bool isBreak;
}

/// Collects styled inline segments and normalises whitespace the way HTML
/// rendering does (runs collapse to one space, `<br>` stays a newline),
/// while tracking which style each surviving character carries.
class _InlineBuilder {
  final _segs = <_Seg>[];

  bool get isEmpty => _segs.isEmpty;

  void add(String text, InlineStyle style) {
    if (text.isEmpty) return;
    _segs.add(_Seg(text, style));
  }

  void addBreak() => _segs.add(const _Seg('\n', InlineStyle(), isBreak: true));

  void clear() => _segs.clear();

  ({String text, List<InlineSpanData> spans}) build() {
    final chars = <int>[];
    final styles = <InlineStyle>[];
    var pendingSpace = false;
    var pendingStyle = const InlineStyle();
    void push(int unit, InlineStyle style) {
      chars.add(unit);
      styles.add(style);
    }

    for (final seg in _segs) {
      if (seg.isBreak) {
        pendingSpace = false;
        if (chars.isEmpty) continue;
        // At most one blank line from consecutive <br>.
        final trailingBreaks = chars.reversed
            .takeWhile((c) => c == 0x0A)
            .length;
        if (trailingBreaks < 2) push(0x0A, const InlineStyle());
        continue;
      }
      for (final unit in seg.text.codeUnits) {
        final isSpace =
            unit == 0x20 ||
            unit == 0x09 ||
            unit == 0x0A ||
            unit == 0x0D ||
            unit == 0x0C ||
            unit == 0x3000;
        if (isSpace) {
          if (chars.isNotEmpty && chars.last != 0x0A && !pendingSpace) {
            pendingSpace = true;
            pendingStyle = seg.style;
          }
          continue;
        }
        if (pendingSpace) {
          push(0x20, pendingStyle);
          pendingSpace = false;
        }
        push(unit, seg.style);
      }
    }
    while (chars.isNotEmpty && chars.last == 0x0A) {
      chars.removeLast();
      styles.removeLast();
    }
    // A plain space between two runs of the same style (e.g. a highlight
    // split by a nested tag) adopts that style so the run stays whole.
    for (var i = 1; i + 1 < chars.length; i++) {
      if (chars[i] == 0x20 &&
          styles[i].isPlain &&
          styles[i - 1] == styles[i + 1] &&
          !styles[i - 1].isPlain) {
        styles[i] = styles[i - 1];
      }
    }
    return _charsToSpans(chars, styles);
  }

  /// `<pre>`: whitespace is significant; only the framing newlines go.
  ({String text, List<InlineSpanData> spans}) buildPreformatted() {
    final chars = <int>[];
    final styles = <InlineStyle>[];
    for (final seg in _segs) {
      final text = seg.isBreak ? '\n' : seg.text;
      for (final unit in text.codeUnits) {
        chars.add(unit);
        styles.add(seg.style);
      }
    }
    while (chars.isNotEmpty && (chars.first == 0x0A || chars.first == 0x0D)) {
      chars.removeAt(0);
      styles.removeAt(0);
    }
    while (chars.isNotEmpty &&
        (chars.last == 0x0A || chars.last == 0x0D || chars.last == 0x20)) {
      chars.removeLast();
      styles.removeLast();
    }
    return _charsToSpans(chars, styles);
  }
}

({String text, List<InlineSpanData> spans}) _charsToSpans(
  List<int> chars,
  List<InlineStyle> styles,
) {
  final spans = <InlineSpanData>[];
  var runStart = 0;
  for (var i = 1; i <= chars.length; i++) {
    if (i == chars.length || styles[i] != styles[runStart]) {
      final style = styles[runStart];
      if (!style.isPlain && i > runStart) {
        spans.add(InlineSpanData(start: runStart, end: i, style: style));
      }
      runStart = i;
    }
  }
  return (text: String.fromCharCodes(chars), spans: spans);
}

/// Drops span colour/background that merely repeats the block's own, so a
/// red `<div>` is one block colour instead of a span over every character.
List<InlineSpanData> _stripBlockStyle(
  List<InlineSpanData> spans, {
  int? blockColor,
  int? blockBackground,
  String? blockFontFamily,
}) {
  if (spans.isEmpty ||
      (blockColor == null &&
          blockBackground == null &&
          blockFontFamily == null)) {
    return spans;
  }
  final out = <InlineSpanData>[];
  for (final span in spans) {
    var style = span.style;
    if (style.colorArgb != null && style.colorArgb == blockColor) {
      style = _inlineWith(style, color: null);
    }
    if (style.backgroundArgb != null &&
        style.backgroundArgb == blockBackground) {
      style = _inlineWith(style, background: null);
    }
    if (style.fontFamily != null && style.fontFamily == blockFontFamily) {
      style = _inlineWith(style, fontFamily: null);
    }
    if (!style.isPlain) {
      out.add(InlineSpanData(start: span.start, end: span.end, style: style));
    }
  }
  return out;
}

double? _scaleOrNull(double scale) =>
    (scale - 1.0).abs() < 0.001 ? null : scale;

// --- Block walking ------------------------------------------------------------

const _inlineTags = {
  'a',
  'abbr',
  'b',
  'bdi',
  'bdo',
  'big',
  'cite',
  'code',
  'data',
  'del',
  'dfn',
  'em',
  'font',
  'i',
  'ins',
  'kbd',
  'label',
  'mark',
  'q',
  'ruby',
  's',
  'samp',
  'small',
  'span',
  'strike',
  'strong',
  'sub',
  'sup',
  'time',
  'tt',
  'u',
  'var',
  'wbr',
};

const _containerTags = {
  'address',
  'article',
  'aside',
  'center',
  'details',
  'dialog',
  'div',
  'fieldset',
  'figure',
  'footer',
  'form',
  'header',
  'hgroup',
  'legend',
  'main',
  'section',
  'summary',
};

String? _anchorOf(dom.Element el) {
  final id = el.attributes['id']?.trim();
  return (id == null || id.isEmpty) ? null : id;
}

/// Emits one text block from accumulated inline content. Returns false when
/// the content was empty/whitespace so callers can skip placeholders.
bool _emitTextBlock(
  List<ContentBlock> out,
  _InlineBuilder builder,
  _Ctx ctx, {
  BlockType type = BlockType.paragraph,
  int? level,
  String? anchorId,
  bool preformatted = false,
  String? codeLanguage,
}) {
  final effectivePre = preformatted || ctx.preformatted;
  final built = effectivePre ? builder.buildPreformatted() : builder.build();
  if (built.text.trim().isEmpty) return false;
  final blockColor = ctx.inline.colorArgb;
  final spans = _stripBlockStyle(
    built.spans,
    blockColor: blockColor,
    blockBackground: ctx.blockBackground,
    blockFontFamily: ctx.inline.fontFamily,
  );
  final align = ctx.align;
  // Centred/right-aligned lines and quotes take no first-line indent
  // unless the source explicitly asked for one.
  final indent =
      ctx.indentEm ??
      ((align == ContentTextAlign.center ||
              align == ContentTextAlign.end ||
              type == BlockType.quote ||
              type == BlockType.heading)
          ? 0.0
          : null);
  final fontScale = _scaleOrNull(ctx.fontScale);
  anchorId ??= ctx.anchorId;
  var effectiveSpans = spans;
  final firstLetter = ctx.firstLetter;
  if (firstLetter != null && built.text.isNotEmpty) {
    // Drop cap: restyle the first grapheme (surrogate-safe).
    var end = 1;
    final unit = built.text.codeUnitAt(0);
    if (unit >= 0xD800 && unit <= 0xDBFF && built.text.length > 1) end = 2;
    effectiveSpans = [
      InlineSpanData(start: 0, end: end, style: firstLetter),
      for (final span in spans)
        if (span.end > end)
          InlineSpanData(
            start: span.start < end ? end : span.start,
            end: span.end,
            style: span.style,
          ),
    ];
  }
  switch (type) {
    case BlockType.heading:
      out.add(
        ContentBlock.heading(
          built.text,
          level: level ?? 2,
          spans: effectiveSpans,
          align: align,
          colorArgb: blockColor,
          backgroundArgb: ctx.blockBackground,
          borderColorArgb: ctx.borderColor,
          borderSides: ctx.borderSides,
          boxShadows: ctx.inline.boxShadows,
          marginTopEm: ctx.marginTopEm,
          marginRightEm: ctx.marginRightEm,
          marginBottomEm: ctx.marginBottomEm,
          marginLeftEm: ctx.marginLeftEm,
          boxPaddingEm: ctx.boxPaddingEm,
          boxPaddingHorizontalEm: ctx.boxPaddingHorizontalEm,
          boxPaddingTopEm: ctx.boxPaddingTopEm,
          boxPaddingRightEm: ctx.boxPaddingRightEm,
          boxPaddingBottomEm: ctx.boxPaddingBottomEm,
          boxPaddingLeftEm: ctx.boxPaddingLeftEm,
          marginHorizontalEm: ctx.marginHorizontalEm,
          boxRadiusEm: ctx.boxRadiusEm,
          boxBorderWidthEm: ctx.boxBorderWidthEm,
          borderStyle: ctx.borderStyle,
          lineHeight: ctx.lineHeight,
          fontFamily: ctx.inline.fontFamily,
          backgroundAssetId: ctx.backgroundAssetId,
        backgroundImageUrl: ctx.backgroundImageUrl,
        darkBackgroundImageUrl: ctx.darkBackgroundImageUrl,
          isFootnote: ctx.footnote,
          verticalText: ctx.vertical,
          rtl: ctx.rtl,
          pageBreakBefore: ctx.pageBreakBefore,
          fontScale: fontScale,
          anchorId: anchorId,
          spaceBeforeEm: ctx.spaceBeforeEm,
          spaceAfterEm: ctx.spaceAfterEm,
          backgroundSize: ctx.backgroundSize,
          backgroundRepeat: ctx.backgroundRepeat,
          backgroundPosition: ctx.backgroundPosition,
          columnCount: ctx.columnCount,
          floatSide: ctx.floatSide,
          widthFraction: ctx.widthFraction,
          positionMode: ctx.positionMode,
          posTop: ctx.posTop,
          posLeft: ctx.posLeft,
          posRight: ctx.posRight,
          posBottom: ctx.posBottom,
          posTopEm: ctx.posTopEm,
          posBottomEm: ctx.posBottomEm,
          boxGroupId: ctx.boxGroupId,
          keepTogetherGroupId: ctx.keepTogetherGroupId,
          fixedPage: ctx.fixedPage,
          transform: ctx.transform,
          darkColorArgb: ctx.darkColor,
          darkBackgroundArgb: ctx.darkBackground,
        ),
      );
    case BlockType.quote:
      out.add(
        ContentBlock.quote(
          built.text,
          spans: effectiveSpans,
          align: align,
          colorArgb: blockColor,
          backgroundArgb: ctx.blockBackground,
          borderColorArgb: ctx.borderColor,
          borderSides: ctx.borderSides,
          boxShadows: ctx.inline.boxShadows,
          marginTopEm: ctx.marginTopEm,
          marginRightEm: ctx.marginRightEm,
          marginBottomEm: ctx.marginBottomEm,
          marginLeftEm: ctx.marginLeftEm,
          boxPaddingEm: ctx.boxPaddingEm,
          boxPaddingHorizontalEm: ctx.boxPaddingHorizontalEm,
          boxPaddingTopEm: ctx.boxPaddingTopEm,
          boxPaddingRightEm: ctx.boxPaddingRightEm,
          boxPaddingBottomEm: ctx.boxPaddingBottomEm,
          boxPaddingLeftEm: ctx.boxPaddingLeftEm,
          marginHorizontalEm: ctx.marginHorizontalEm,
          boxRadiusEm: ctx.boxRadiusEm,
          boxBorderWidthEm: ctx.boxBorderWidthEm,
          borderStyle: ctx.borderStyle,
          lineHeight: ctx.lineHeight,
          fontFamily: ctx.inline.fontFamily,
          backgroundAssetId: ctx.backgroundAssetId,
        backgroundImageUrl: ctx.backgroundImageUrl,
        darkBackgroundImageUrl: ctx.darkBackgroundImageUrl,
          isFootnote: ctx.footnote,
          verticalText: ctx.vertical,
          rtl: ctx.rtl,
          pageBreakBefore: ctx.pageBreakBefore,
          fontScale: fontScale,
          firstLineIndentEm: indent,
          anchorId: anchorId,
          spaceBeforeEm: ctx.spaceBeforeEm,
          spaceAfterEm: ctx.spaceAfterEm,
          backgroundSize: ctx.backgroundSize,
          backgroundRepeat: ctx.backgroundRepeat,
          backgroundPosition: ctx.backgroundPosition,
          columnCount: ctx.columnCount,
          floatSide: ctx.floatSide,
          widthFraction: ctx.widthFraction,
          positionMode: ctx.positionMode,
          posTop: ctx.posTop,
          posLeft: ctx.posLeft,
          posRight: ctx.posRight,
          posBottom: ctx.posBottom,
          posTopEm: ctx.posTopEm,
          posBottomEm: ctx.posBottomEm,
          boxGroupId: ctx.boxGroupId,
          keepTogetherGroupId: ctx.keepTogetherGroupId,
          fixedPage: ctx.fixedPage,
          transform: ctx.transform,
          darkColorArgb: ctx.darkColor,
          darkBackgroundArgb: ctx.darkBackground,
        ),
      );
    default:
      out.add(
        ContentBlock.paragraph(
          built.text,
          spans: effectiveSpans,
          align: align,
          colorArgb: blockColor,
          backgroundArgb: ctx.blockBackground,
          borderColorArgb: ctx.borderColor,
          borderSides: ctx.borderSides,
          boxShadows: ctx.inline.boxShadows,
          marginTopEm: ctx.marginTopEm,
          marginRightEm: ctx.marginRightEm,
          marginBottomEm: ctx.marginBottomEm,
          marginLeftEm: ctx.marginLeftEm,
          boxPaddingEm: ctx.boxPaddingEm,
          boxPaddingHorizontalEm: ctx.boxPaddingHorizontalEm,
          boxPaddingTopEm: ctx.boxPaddingTopEm,
          boxPaddingRightEm: ctx.boxPaddingRightEm,
          boxPaddingBottomEm: ctx.boxPaddingBottomEm,
          boxPaddingLeftEm: ctx.boxPaddingLeftEm,
          marginHorizontalEm: ctx.marginHorizontalEm,
          boxRadiusEm: ctx.boxRadiusEm,
          boxBorderWidthEm: ctx.boxBorderWidthEm,
          borderStyle: ctx.borderStyle,
          lineHeight: ctx.lineHeight,
          fontFamily: ctx.inline.fontFamily,
          backgroundAssetId: ctx.backgroundAssetId,
        backgroundImageUrl: ctx.backgroundImageUrl,
        darkBackgroundImageUrl: ctx.darkBackgroundImageUrl,
          isFootnote: ctx.footnote,
          verticalText: ctx.vertical,
          rtl: ctx.rtl,
          pageBreakBefore: ctx.pageBreakBefore,
          fontScale: fontScale,
          firstLineIndentEm: indent,
          preformatted: effectivePre,
          codeLanguage: codeLanguage,
          anchorId: anchorId,
          spaceBeforeEm: ctx.spaceBeforeEm,
          spaceAfterEm: ctx.spaceAfterEm,
          backgroundSize: ctx.backgroundSize,
          backgroundRepeat: ctx.backgroundRepeat,
          backgroundPosition: ctx.backgroundPosition,
          columnCount: ctx.columnCount,
          floatSide: ctx.floatSide,
          widthFraction: ctx.widthFraction,
          positionMode: ctx.positionMode,
          posTop: ctx.posTop,
          posLeft: ctx.posLeft,
          posRight: ctx.posRight,
          posBottom: ctx.posBottom,
          posTopEm: ctx.posTopEm,
          posBottomEm: ctx.posBottomEm,
          boxGroupId: ctx.boxGroupId,
          keepTogetherGroupId: ctx.keepTogetherGroupId,
          fixedPage: ctx.fixedPage,
          transform: ctx.transform,
          darkColorArgb: ctx.darkColor,
          darkBackgroundArgb: ctx.darkBackground,
        ),
      );
  }
  return true;
}

String? _codeLanguageOf(dom.Element pre) {
  String? fromClass(String? cls) {
    if (cls == null) return null;
    for (final token in cls.split(RegExp(r'\s+'))) {
      if (token.startsWith('language-')) return token.substring(9);
      if (token.startsWith('lang-')) return token.substring(5);
    }
    return null;
  }

  final own = fromClass(pre.attributes['class']);
  if (own != null) return own;
  for (final child in pre.children) {
    final found = fromClass(child.attributes['class']);
    if (found != null) return found;
  }
  return null;
}

/// Maximum element nesting the chapter walker will recurse into.
/// Real EPUB XHTML nests maybe 30 deep; thousands of nested `<div>`s
/// (broken converters, hostile files) would stack-overflow the
/// recursive walker/collector. Subtrees deeper than this are replaced
/// by their text, iteratively, so no prose is lost.
const int maxDomDepth = 256;

void pruneDeepDom(dom.Element root) {
  // Iterative DFS with explicit depth; collect too-deep elements first
  // so mutating the tree does not disturb the traversal.
  final tooDeep = <dom.Element>[];
  final stack = <(dom.Element, int)>[(root, 0)];
  while (stack.isNotEmpty) {
    final (element, depth) = stack.removeLast();
    if (depth > maxDomDepth) {
      tooDeep.add(element);
      continue;
    }
    for (final child in element.children) {
      stack.add((child, depth + 1));
    }
  }
  for (final element in tooDeep) {
    final parent = element.parent;
    if (parent == null) continue;
    final text = _iterativeText(element);
    final index = parent.nodes.indexOf(element);
    element.remove();
    if (text.trim().isNotEmpty && index >= 0) {
      parent.nodes.insert(index, dom.Text(text));
    }
  }
}

String _iterativeText(dom.Element root) {
  final buffer = StringBuffer();
  final stack = <dom.Node>[root];
  while (stack.isNotEmpty) {
    final node = stack.removeLast();
    if (node is dom.Text) {
      buffer.write(node.data);
      buffer.write(' ');
    } else if (node is dom.Element) {
      final tag = node.localName?.toLowerCase() ?? '';
      if (EpubParser._skipTags.contains(tag)) continue;
      stack.addAll(node.nodes.reversed);
    }
  }
  return buffer.toString();
}

/// Moves CSS `clear` requests from empty marker blocks onto the next real
/// block and removes the markers. Folding after the walk keeps block
/// indexes dense (fragments/readers never see an empty pseudo-paragraph).
/// A marker at the very end of a chapter has nothing to clear and is
/// dropped; adjacent requests are combined so `both` is never weakened.
void _foldClearMarkers(List<ContentBlock> blocks) {
  final folded = <ContentBlock>[];
  String? pending;
  for (final block in blocks) {
    final clear = block.cssClear;
    if (clear != null && block.text.trim().isEmpty) {
      pending = pending == null || pending == clear ? clear : 'both';
      continue;
    }
    if (pending == null) {
      folded.add(block);
      continue;
    }
    final own = block.cssClear;
    folded.add(
      block.copyWith(
        cssClear: own == null || own == pending ? (own ?? pending) : 'both',
      ),
    );
    pending = null;
  }
  blocks
    ..clear()
    ..addAll(folded);
}

/// Converts a standalone HTML document to rich [ContentBlock]s with the same
/// DOM walker [EpubParser.parse] uses for EPUB spine documents, without
/// needing an EPUB container.
///
/// This is the integration hook for formats that rebuild HTML themselves
/// (MOBI/AZW3). [docDir] is the directory relative URLs resolve against;
/// [cssSheets] are `(css text, container directory of the sheet)` pairs
/// layered below the document's own `<style>` elements. [ensureAsset] maps a
/// resolved relative URL to an asset index (`null` = missing);
/// [ensureBytesAsset] stores an inline `data:` image. The caller owns
/// chapter splitting and titles. Returns the flat block list (possibly empty);
/// headings stay heading blocks, so callers can split on them.
List<ContentBlock> htmlToContentBlocks(
  String htmlText, {
  String docDir = '',
  Iterable<(String, String)> cssSheets = const [],
  required ({int id, String mimeType, double? aspectRatio})? Function(
    String, {
    String? mimeHint,
  })
  ensureAsset,
  required ({int id, String mimeType, double? aspectRatio})? Function(
    Uint8List,
    String,
  )
  ensureBytesAsset,
  bool fixedLayout = false,
  bool remoteAssets = false,
}) {
  final doc = html_parser.parse(htmlText);
  final body = doc.body ?? doc.documentElement;
  if (body == null) return <ContentBlock>[];
  pruneDeepDom(body);
  final dir = docDir == '.' ? '' : docDir;
  final rules = _CssRules.collect(cssSheets).withExtra([
    for (final style in doc.querySelectorAll('style')) (style.text, dir),
  ]);
  final blocks = <ContentBlock>[];
  _walkBody(
    body,
    blocks,
    env: _WalkEnv(
      docDir: dir,
      ensureAsset: ensureAsset,
      ensureBytesAsset: ensureBytesAsset,
      css: rules,
      remoteAssets: remoteAssets,
    ),
    ctx: _Ctx(docDir: dir, fixedPage: fixedLayout),
  );
  _foldClearMarkers(blocks);
  return blocks;
}

/// Flex container spec parsed from declarations, null when the
/// element is not display:flex/inline-flex.
typedef _FlexSpec = ({
  String direction,
  bool reverse,
  String justify,
  String align,
  double gapEm,
  double? heightFraction,
  double? heightEm,
});

_FlexSpec? _flexSpecOf(Map<String, String> decls) {
  final display = decls['display']?.trim().toLowerCase();
  if (display != 'flex' && display != 'inline-flex') return null;
  final dir = decls['flex-direction']?.trim().toLowerCase() ?? 'row';
  final direction = dir.startsWith('column') ? 'column' : 'row';
  String keyword(String? raw, Set<String> allowed, String fallback) {
    final v = raw?.trim().toLowerCase();
    return v != null && allowed.contains(v) ? v : fallback;
  }

  double gapOf(String? raw) => raw == null
      ? 0
      : (_lengthEm(raw.trim().split(RegExp(r'\s+')).last) ?? 0).clamp(0.0, 4.0);
  // gap shorthand: row-gap column-gap; direction picks its axis.
  final gapRaw = decls['gap'];
  var gap = 0.0;
  if (gapRaw != null) {
    final parts = gapRaw.trim().split(RegExp(r'\s+'));
    gap = gapOf(direction == 'column' ? parts.first : parts.last);
  }
  final axisGap = direction == 'column'
      ? decls['row-gap']
      : decls['column-gap'];
  if (axisGap != null) gap = gapOf(axisGap);
  double? heightFraction;
  double? heightEm;
  final heightRaw = (decls['height'] ?? decls['min-height'])
      ?.trim()
      .toLowerCase();
  if (heightRaw != null) {
    if (heightRaw.endsWith('%') || heightRaw.endsWith('vh')) {
      final n = double.tryParse(heightRaw.replaceAll(RegExp(r'(%|vh)$'), ''));
      if (n != null && n > 0) heightFraction = (n / 100).clamp(0.05, 1.0);
    } else {
      final em = _lengthEm(heightRaw);
      if (em != null && em > 0) heightEm = em.clamp(0.0, 80.0);
    }
  }
  return (
    direction: direction,
    reverse: dir.endsWith('reverse'),
    justify: keyword(decls['justify-content'], const {
      'flex-start',
      'center',
      'flex-end',
      'space-between',
      'space-around',
      'space-evenly',
    }, 'flex-start'),
    align: keyword(decls['align-items'], const {
      'stretch',
      'center',
      'flex-start',
      'flex-end',
      'baseline',
    }, 'stretch'),
    gapEm: gap,
    heightFraction: heightFraction,
    heightEm: heightEm,
  );
}

/// Walks a flex container's children item by item, stamping every
/// produced block with its flex membership. Blocks already stamped
/// by a nested flex container keep the inner stamp (the inner
/// distribution is the one that shapes them).
void _walkFlexChildren(
  Iterable<dom.Node> nodes,
  List<ContentBlock> out, {
  required _WalkEnv env,
  required _Ctx ctx,
  required _FlexSpec spec,
}) {
  final groupId = _nextBoxGroupId++;
  final items = <List<ContentBlock>>[];
  for (final node in nodes) {
    if (node is dom.Text && node.data.trim().isEmpty) continue;
    final inner = <ContentBlock>[];
    _walkNodes([node], inner, env: env, ctx: ctx);
    if (inner.isEmpty) continue;
    // Item-level flex properties from the child element itself.
    var grow = 0.0;
    double? basis;
    var align = spec.align;
    if (node is dom.Element) {
      final decls = env.css.computedFor(node);
      final flexShort = decls['flex']?.trim().toLowerCase();
      if (flexShort != null && flexShort != 'none' && flexShort != 'auto') {
        final parts = flexShort.split(RegExp(r'\s+'));
        grow = double.tryParse(parts.first) ?? 0;
        if (parts.length >= 3) basis = _widthFraction(parts[2]);
      }
      final growRaw = decls['flex-grow'];
      if (growRaw != null) grow = double.tryParse(growRaw.trim()) ?? grow;
      final basisRaw = decls['flex-basis'];
      if (basisRaw != null && basisRaw.trim() != 'auto') {
        basis = _widthFraction(basisRaw) ?? basis;
      }
      basis ??= decls['width'] == null ? null : _widthFraction(decls['width']!);
      final alignSelf = decls['align-self']?.trim().toLowerCase();
      if (alignSelf != null && alignSelf != 'auto') align = alignSelf;
    }
    final itemIndex = items.length;
    items.add([
      for (final block in inner)
        block.flex != null
            ? block
            : block.copyWith(
                flex: FlexData(
                  groupId: groupId,
                  itemIndex: itemIndex,
                  direction: spec.direction,
                  justify: spec.justify,
                  align: align,
                  gapEm: spec.gapEm,
                  heightFraction: spec.heightFraction,
                  heightEm: spec.heightEm,
                  grow: grow.clamp(0.0, 10.0),
                  basisFraction: basis,
                ),
              ),
    ]);
  }
  final ordered = spec.reverse ? items.reversed : items;
  for (final item in ordered) {
    out.addAll(item);
  }
}

/// Chapter body entry: a flex body (title pages declare
/// `body.fy{display:flex;...}`) walks as a flex container; anything
/// else keeps the ordinary walk with the untouched context.
void _walkBody(
  dom.Element body,
  List<ContentBlock> out, {
  required _WalkEnv env,
  required _Ctx ctx,
}) {
  final decls = env.css.computedFor(body);
  final spec = _flexSpecOf(decls);
  if (spec == null) {
    _walkNodes(body.nodes, out, env: env, ctx: ctx);
    return;
  }
  final bodyCtx = _ctxForElement(ctx, body, decls, block: true, env: env);
  _walkFlexChildren(body.nodes, out, env: env, ctx: bodyCtx, spec: spec);
}

void _walkNodes(
  Iterable<dom.Node> nodes,
  List<ContentBlock> out, {
  required _WalkEnv env,
  required _Ctx ctx,
}) {
  final builder = _InlineBuilder();
  void flush() {
    _emitTextBlock(
      out,
      builder,
      ctx,
      type: ctx.quote ? BlockType.quote : BlockType.paragraph,
    );
    builder.clear();
  }

  for (final node in nodes) {
    if (node is dom.Text) {
      builder.add(
        _applyTextTransform(node.data, ctx.textTransform),
        ctx.inline,
      );
      continue;
    }
    if (node is! dom.Element) continue;
    final tag = node.localName?.toLowerCase() ?? '';
    if (EpubParser._skipTags.contains(tag)) continue;
    final decls = env.css.computedFor(node);
    if (_isHidden(node, decls)) continue;

    // CSS clear markers (`<div class="clear"></div>`) carry no text but
    // decide whether the NEXT block may wrap beside the active float.
    // The chat bubbles in the reference book put one after every message;
    // without this the next member's avatar/name is squeezed beside the
    // previous bubble. Keep an empty marker only until the per-chapter
    // fold below attaches its request to the following real block.
    final clearValue = decls['clear']?.trim().toLowerCase();
    if ((clearValue == 'left' ||
            clearValue == 'right' ||
            clearValue == 'both') &&
        node.text.trim().isEmpty) {
      flush();
      out.add(ContentBlock.paragraph('', cssClear: clearValue));
      continue;
    }

    if (EpubParser._headingTags.contains(tag)) {
      flush();
      final headingCtx = _ctxForElement(
        ctx,
        node,
        decls,
        block: true,
        env: env,
      );
      final headingBuilder = _InlineBuilder();
      final trailing = <ContentBlock>[];
      _collectInline(
        node.nodes,
        headingBuilder,
        env: env,
        ctx: headingCtx,
        onBlock: trailing.add,
      );
      _emitTextBlock(
        out,
        headingBuilder,
        headingCtx,
        type: BlockType.heading,
        level: int.tryParse(tag.substring(1)) ?? 2,
        anchorId: _anchorOf(node),
      );
      out.addAll(trailing);
      continue;
    }
    if (tag == 'p') {
      flush();
      _emitParagraph(node, out, env: env, ctx: ctx, decls: decls);
      continue;
    }
    if (tag == 'blockquote') {
      flush();
      final quoteCtx = _ctxForElement(
        ctx,
        node,
        decls,
        block: true,
      ).copyWith(quote: true);
      final inner = <ContentBlock>[];
      _walkNodes(node.nodes, inner, env: env, ctx: quoteCtx);
      _mergeQuoteBlocks(inner, out, quoteCtx, _anchorOf(node));
      continue;
    }
    if (tag == 'ul' || tag == 'ol') {
      flush();
      _emitList(node, out, env: env, ctx: ctx, decls: decls);
      continue;
    }
    if (tag == 'dl') {
      flush();
      _emitDefinitionList(node, out, env: env, ctx: ctx, decls: decls);
      continue;
    }
    if (tag == 'table') {
      flush();
      _emitTable(node, out, env: env, ctx: ctx, decls: decls);
      continue;
    }
    if (tag == 'pre') {
      flush();
      final preCtx = _ctxForElement(ctx, node, decls, block: true, env: env);
      final preBuilder = _InlineBuilder();
      _collectInline(
        node.nodes,
        preBuilder,
        env: env,
        ctx: _inlineWithMono(preCtx),
        onBlock: out.add,
      );
      _emitTextBlock(
        out,
        preBuilder,
        preCtx,
        type: ctx.quote ? BlockType.quote : BlockType.paragraph,
        anchorId: _anchorOf(node),
        preformatted: true,
        codeLanguage: _codeLanguageOf(node),
      );
      continue;
    }
    if (tag == 'hr') {
      flush();
      final hrCtx = _ctxForElement(ctx, node, decls, block: true, env: env);
      out.add(
        ContentBlock.divider(
          colorArgb:
              hrCtx.borderColor ??
              hrCtx.inline.colorArgb ??
              hrCtx.blockBackground,
          anchorId: _anchorOf(node),
          columnCount: hrCtx.columnCount,
          positionMode: hrCtx.positionMode,
          posTop: hrCtx.posTop,
          posLeft: hrCtx.posLeft,
          posRight: hrCtx.posRight,
          posBottom: hrCtx.posBottom,
          posTopEm: hrCtx.posTopEm,
          posBottomEm: hrCtx.posBottomEm,
          boxGroupId: hrCtx.boxGroupId,
          keepTogetherGroupId: hrCtx.keepTogetherGroupId,
          fixedPage: hrCtx.fixedPage,
          transform: hrCtx.transform,
          darkColorArgb: hrCtx.darkColor,
          darkBackgroundArgb: hrCtx.darkBackground,
        ),
      );
      continue;
    }
    if (tag == 'img' ||
        tag == 'image' ||
        tag == 'svg' ||
        tag == 'picture' ||
        tag == 'object' ||
        tag == 'embed') {
      flush();
      final block = _imageBlockForElement(node, env: env, ctx: ctx);
      if (block != null) out.add(block);
      continue;
    }
    if (tag == 'video' || tag == 'audio') {
      flush();
      final poster = node.attributes['poster'];
      if (poster != null && poster.trim().isNotEmpty) {
        final block = _imageBlockForSrc(
          poster.trim(),
          node.attributes['title'] ?? '',
          env: env,
          ctx: ctx,
        );
        if (block != null) out.add(block);
      }
      // No poster: media playback is out of scope for the offline reader;
      // fallback children are usually a "your browser…" notice, so the
      // element is dropped rather than shown as body text.
      continue;
    }
    if (tag == 'figure') {
      flush();
      _emitFigure(node, out, env: env, ctx: ctx, decls: decls);
      continue;
    }
    if (tag == 'figcaption' || tag == 'caption') {
      flush();
      final captionCtx = _ctxForElement(
        ctx,
        node,
        decls,
        block: true,
        env: env,
      );
      final captionBuilder = _InlineBuilder();
      _collectInline(
        node.nodes,
        captionBuilder,
        env: env,
        ctx: captionCtx,
        onBlock: out.add,
      );
      _emitTextBlock(
        out,
        captionBuilder,
        captionCtx,
        anchorId: _anchorOf(node),
      );
      continue;
    }
    if (tag == 'br') {
      builder.addBreak();
      continue;
    }
    if (tag == 'li' ||
        tag == 'dt' ||
        tag == 'dd' ||
        tag == 'td' ||
        tag == 'th' ||
        tag == 'tr') {
      // Stray list/table parts outside their parent: keep the text.
      flush();
      final strayCtx = _ctxForElement(ctx, node, decls, block: true, env: env);
      _walkNodes(node.nodes, out, env: env, ctx: strayCtx);
      continue;
    }
    if (_inlineTags.contains(tag)) {
      _collectInline(
        [node],
        builder,
        env: env,
        ctx: ctx,
        onBlock: (block) {
          flush();
          out.add(block);
        },
      );
      continue;
    }
    if (tag == 'math') {
      final alt = node.attributes['alttext']?.trim();
      builder.add(
        (alt != null && alt.isNotEmpty) ? alt : node.text,
        ctx.inline,
      );
      continue;
    }
    // Empty decorative background element (batch111): 番茄 pageBg
    // `<div class="pageBg"></div>` carries only a CSS
    // background-image (bd-page-background header artwork). Keep
    // it as a pageHeader image block the reader paints behind the
    // first page's title area instead of dropping the artwork.
    if (node.text.trim().isEmpty && node.children.isEmpty) {
      final decoCtx = _ctxForElement(ctx, node, decls, block: true, env: env);
      final decoUrl = decoCtx.backgroundImageUrl;
      final isPageBg =
          decls.containsKey('bd-page-background') || env.remoteAssets;
      if (isPageBg && decoUrl != null && decoUrl.isNotEmpty) {
        flush();
        out.add(
          ContentBlock.image(
            null,
            imageUrl: decoUrl,
            darkBackgroundImageUrl: decoCtx.darkBackgroundImageUrl,
            imageRole: 'pageHeader',
            aspectRatio: decoCtx.backgroundAspectRatio,
            backgroundSize: decoCtx.backgroundSize,
            backgroundPosition: decoCtx.backgroundPosition,
            anchorId: _anchorOf(node),
          ),
        );
        continue;
      }
    }
    // Containers (div/section/figure/…) and unknown elements with block
    // children: recurse with this element's box style applied. Unknown
    // leaf elements are treated as inline so their text is not lost.
    if (_containerTags.contains(tag) || _hasBlockChildren(node)) {
      flush();
      var childCtx = _ctxForElement(ctx, node, decls, block: true, env: env);
      final flexSpec = _flexSpecOf(decls);
      if (flexSpec != null) {
        final anchor = _anchorOf(node);
        if (anchor != null) childCtx = childCtx.copyWith(anchorId: anchor);
        _walkFlexChildren(
          node.nodes,
          out,
          env: env,
          ctx: childCtx,
          spec: flexSpec,
        );
        continue;
      }
      final anchor = _anchorOf(node);
      if (anchor != null) childCtx = childCtx.copyWith(anchorId: anchor);
      if (childCtx.floatSide != null) {
        // CSS floats the container box, not every block below it. The
        // flattened block model has no container node to float, so a
        // container whose whole content is one floatable block (e.g.
        // div.news > p in the reference chat bubbles) lends its float and
        // shrink-to-fit width to that single block. Multiple child blocks
        // keep the 1.0.30 non-inheritance rule below: they are not each
        // turned into independent floats.
        final inner = <ContentBlock>[];
        _walkNodes(node.nodes, inner, env: env, ctx: childCtx);
        if (inner.length == 1 &&
            inner.single.floatSide == null &&
            (inner.single.type == BlockType.paragraph ||
                inner.single.type == BlockType.quote ||
                inner.single.type == BlockType.heading ||
                inner.single.type == BlockType.image)) {
          inner[0] = inner.single.copyWith(
            floatSide: childCtx.floatSide,
            widthFraction: inner.single.widthFraction ?? childCtx.widthFraction,
          );
        }
        out.addAll(inner);
      } else {
        _walkNodes(node.nodes, out, env: env, ctx: childCtx);
      }
      continue;
    }
    _collectInline(
      [node],
      builder,
      env: env,
      ctx: ctx,
      onBlock: (block) {
        flush();
        out.add(block);
      },
    );
  }
  flush();
}

_Ctx _inlineWithMono(_Ctx ctx) =>
    ctx.copyWith(inline: _inlineWith(ctx.inline, monospace: true));

bool _hasBlockChildren(dom.Element el) {
  for (final child in el.children) {
    final tag = child.localName?.toLowerCase() ?? '';
    if (_containerTags.contains(tag) ||
        EpubParser._headingTags.contains(tag) ||
        const {
          'p',
          'blockquote',
          'ul',
          'ol',
          'dl',
          'table',
          'pre',
          'hr',
          'figure',
          'figcaption',
          'li',
        }.contains(tag)) {
      return true;
    }
  }
  return false;
}

/// Fixed-layout / comic page: a chapter that is one image (plus at
/// most a caption) is a whole page, not an inline illustration.
/// Promote it to the background role so the reader scales it to
/// the full page (contain) instead of the inline image cap.
int _singleImagePageIndex(List<ContentBlock> blocks) {
  final images = blocks.where((b) => b.type == BlockType.image).toList();
  if (images.length != 1) return -1;
  // A publisher-declared small width (title-page logo `width:50%`)
  // is a sized illustration, not a whole-page plate, even when the
  // chapter's only other content is a short title/author line.
  final fraction = images.first.widthFraction;
  if (fraction != null && fraction < 0.85) return -1;
  final others = blocks.where((b) => b.type != BlockType.image);
  if (others.any((b) => b.text.trim().length > 80)) return -1;
  return blocks.indexOf(images.first);
}

void _promoteSingleImagePage(List<ContentBlock> blocks) {
  final index = _singleImagePageIndex(blocks);
  if (index < 0) return;
  blocks[index] = blocks[index].withImageRole('background').withFixedPage(true);
}

/// Reflowable book, but this chapter is still one whole-page image:
/// stamp [ContentBlock.fixedPage] without changing its image role
/// (role promotion stays a fixed-layout-book decision).
void _markSingleImageFixedPage(List<ContentBlock> blocks) {
  final index = _singleImagePageIndex(blocks);
  if (index < 0) return;
  blocks[index] = blocks[index].withFixedPage(true);
}

/// Chapter-level artwork reconciliation (1.0.22 device report:
/// cover/production pages ghosted the same artwork two-three
/// times). One asset can reach the page through three routes —
/// the page-plate background block, a block-box background
/// inherited from a wrapper, and a foreground `<img>` — and each
/// route painted it again at a different scale. Rules, applied
/// once the whole chapter is known:
///
/// * A foreground image wins: drop a page-plate block and any
///   block-box background referencing the same asset.
/// * A surviving page plate wins over block-box copies of itself.
/// * Undeclared size/repeat on block-box artwork normalises to
///   contain + no-repeat (CSS's repeat default is for textures;
///   an explicit repeat/cover declaration is kept verbatim).
/// * Non-repeat artwork inherited by a consecutive run of blocks
///   (one wrapper box) stays on the first block only — repainting
///   the whole plate behind every paragraph read as tiling.
///   Explicit-repeat textures keep painting every box.
/// * A decorative watermark overlay (short, giant, faint) demotes
///   to clamped in-flow text when the chapter carries real
///   in-flow text and no foreground artwork to sit behind.
void _reconcileChapterArtwork(List<ContentBlock> blocks) {
  final foregroundIds = <int>{
    for (final b in blocks)
      if (b.type == BlockType.image &&
          b.imageRole != 'background' &&
          b.assetId != null)
        b.assetId!,
  };
  blocks.removeWhere(
    (b) =>
        b.type == BlockType.image &&
        b.imageRole == 'background' &&
        b.assetId != null &&
        foregroundIds.contains(b.assetId),
  );
  final plateIds = <int>{
    for (final b in blocks)
      if (b.type == BlockType.image &&
          b.imageRole == 'background' &&
          b.assetId != null)
        b.assetId!,
  };
  final hasInFlowText = blocks.any(
    (b) =>
        b.isText &&
        b.text.trim().isNotEmpty &&
        b.positionMode != 'absolute' &&
        b.positionMode != 'fixed',
  );
  int? previousBoxAsset;
  for (var i = 0; i < blocks.length; i++) {
    var block = blocks[i];
    final bgId = block.backgroundAssetId;
    if (bgId != null) {
      final duplicate =
          foregroundIds.contains(bgId) ||
          plateIds.contains(bgId) ||
          bgId == block.assetId;
      final runRepaint =
          !duplicate &&
          block.backgroundRepeat != true &&
          previousBoxAsset == bgId;
      if (duplicate || runRepaint) {
        block = block.copyWith(
          backgroundAssetId: null,
          backgroundSize: null,
          backgroundRepeat: null,
          backgroundPosition: null,
        );
      } else if (block.backgroundRepeat != true) {
        block = block.copyWith(
          backgroundSize: block.backgroundSize ?? 'contain',
          backgroundRepeat: false,
        );
      }
    }
    // Track the pre-strip id so a run of 3+ keeps painting once.
    previousBoxAsset = bgId;
    if (hasInFlowText &&
        foregroundIds.isEmpty &&
        isDecorativeWatermarkBlock(block)) {
      block = block.copyWith(
        positionMode: null,
        posTop: null,
        posLeft: null,
        posRight: null,
        posBottom: null,
        fontScale: (block.fontScale ?? 1.0).clamp(0.4, 1.3),
        spans: [
          for (final span in block.spans)
            InlineSpanData(
              start: span.start,
              end: span.end,
              style: span.style.fontScale == null
                  ? span.style
                  : span.style.copyWith(
                      fontScale: span.style.fontScale!.clamp(0.4, 1.3),
                    ),
            ),
        ],
      );
    }
    blocks[i] = block;
  }
}

/// Figure: image(s) plus a figcaption become image blocks carrying
/// [ContentBlock.imageCaption]; anything more complex walks as flow.
void _emitFigure(
  dom.Element el,
  List<ContentBlock> out, {
  required _WalkEnv env,
  required _Ctx ctx,
  required Map<String, String> decls,
}) {
  final figureCtx = _ctxForElement(ctx, el, decls, block: true, env: env);
  final inner = <ContentBlock>[];
  String? caption;
  for (final child in el.children) {
    final childTag = child.localName?.toLowerCase() ?? '';
    if (childTag == 'figcaption') {
      final captionCtx = _ctxForElement(
        figureCtx,
        child,
        env.css.computedFor(child),
        block: true,
        env: env,
      );
      final builder = _InlineBuilder();
      _collectInline(
        child.nodes,
        builder,
        env: env,
        ctx: captionCtx,
        onBlock: inner.add,
      );
      final built = builder.build();
      if (built.text.trim().isNotEmpty) caption = built.text.trim();
      continue;
    }
    _walkNodes([child], inner, env: env, ctx: figureCtx);
  }
  final images = inner.where((b) => b.type == BlockType.image).toList();
  if (caption != null && images.isNotEmpty && inner.length == images.length) {
    for (var i = 0; i < inner.length; i++) {
      out.add(i == inner.length - 1 ? inner[i].withCaption(caption) : inner[i]);
    }
    return;
  }
  out.addAll(inner);
  if (caption != null) {
    out.add(
      ContentBlock.paragraph(
        caption,
        align: ContentTextAlign.center,
        fontScale: 0.9,
        firstLineIndentEm: 0,
        columnCount: figureCtx.columnCount,
        positionMode: figureCtx.positionMode,
        posTop: figureCtx.posTop,
        posLeft: figureCtx.posLeft,
        posRight: figureCtx.posRight,
        posBottom: figureCtx.posBottom,
        posTopEm: figureCtx.posTopEm,
        posBottomEm: figureCtx.posBottomEm,
        boxGroupId: figureCtx.boxGroupId,
        keepTogetherGroupId: figureCtx.keepTogetherGroupId,
        fixedPage: figureCtx.fixedPage,
      ),
    );
  }
}

/// One `<p>`: text and any images inside it keep source order — an image
/// mid-paragraph splits it into before/image/after blocks, since the
/// reader has no inline-image layout.
void _emitParagraph(
  dom.Element el,
  List<ContentBlock> out, {
  required _WalkEnv env,
  required _Ctx ctx,
  required Map<String, String> decls,
}) {
  var pCtx = _ctxForElement(ctx, el, decls, block: true, env: env);
  final firstLetterDecls = env.css.pseudoFor(el, 'first-letter');
  if (firstLetterDecls.isNotEmpty) {
    final flCtx = _ctxForElement(pCtx, el, firstLetterDecls, block: false);
    final scale = _fontSizeFactor(firstLetterDecls['font-size'] ?? '');
    pCtx = pCtx.copyWith(
      firstLetter: InlineStyle(
        colorArgb: flCtx.inline.colorArgb,
        backgroundArgb: flCtx.inline.backgroundArgb,
        bold: flCtx.inline.bold,
        italic: flCtx.inline.italic,
        fontScale: (scale ?? 2.4).clamp(1.0, 4.0),
        fontFamily: flCtx.inline.fontFamily,
      ),
      // Drop caps replace the first-line indent in print layout.
      indentEm: 0.0,
    );
  }
  final builder = _InlineBuilder();
  var emitted = false;
  void flushPart() {
    if (_emitTextBlock(
      out,
      builder,
      emitted ? pCtx.copyWith(firstLetter: null) : pCtx,
      type: ctx.quote ? BlockType.quote : BlockType.paragraph,
      anchorId: emitted ? null : _anchorOf(el),
    )) {
      emitted = true;
    }
    builder.clear();
  }

  _collectInline(
    el.nodes,
    builder,
    env: env,
    ctx: pCtx,
    onBlock: (block) {
      flushPart();
      out.add(block);
      emitted = true;
    },
  );
  flushPart();
}

/// Merges the simple case — a blockquote of plain paragraphs — into the
/// single quote block the model has always used (lines joined by `\n`,
/// span offsets shifted). Quotes containing lists/tables/images keep
/// their inner blocks as-is.
void _mergeQuoteBlocks(
  List<ContentBlock> inner,
  List<ContentBlock> out,
  _Ctx quoteCtx,
  String? anchorId,
) {
  if (inner.isEmpty) return;
  final allQuotes = inner.every((b) => b.type == BlockType.quote);
  if (!allQuotes || inner.length == 1) {
    out.addAll(inner);
    return;
  }
  final text = StringBuffer();
  final spans = <InlineSpanData>[];
  for (var i = 0; i < inner.length; i++) {
    final block = inner[i];
    if (i > 0) text.write('\n');
    final offset = text.length;
    text.write(block.text);
    for (final span in block.spans) {
      spans.add(
        InlineSpanData(
          start: span.start + offset,
          end: span.end + offset,
          style: span.style,
        ),
      );
    }
  }
  final first = inner.first;
  out.add(
    ContentBlock.quote(
      text.toString(),
      spans: spans,
      align: first.align,
      colorArgb: first.colorArgb ?? quoteCtx.inline.colorArgb,
      backgroundArgb: first.backgroundArgb ?? quoteCtx.blockBackground,
      borderColorArgb: first.borderColorArgb ?? quoteCtx.borderColor,
      borderSides: first.borderSides ?? quoteCtx.borderSides,
      marginTopEm: first.marginTopEm ?? quoteCtx.marginTopEm,
      marginRightEm: first.marginRightEm ?? quoteCtx.marginRightEm,
      marginBottomEm: first.marginBottomEm ?? quoteCtx.marginBottomEm,
      marginLeftEm: first.marginLeftEm ?? quoteCtx.marginLeftEm,
      fontScale: first.fontScale,
      firstLineIndentEm: first.firstLineIndentEm ?? 0,
      anchorId: anchorId ?? first.anchorId,
      columnCount: first.columnCount ?? quoteCtx.columnCount,
      positionMode: first.positionMode ?? quoteCtx.positionMode,
      posTop: first.posTop ?? quoteCtx.posTop,
      posLeft: first.posLeft ?? quoteCtx.posLeft,
      posRight: first.posRight ?? quoteCtx.posRight,
      posBottom: first.posBottom ?? quoteCtx.posBottom,
      posTopEm: quoteCtx.posTopEm,
      posBottomEm: quoteCtx.posBottomEm,
      boxGroupId: quoteCtx.boxGroupId,
      keepTogetherGroupId: quoteCtx.keepTogetherGroupId,
      fixedPage: first.fixedPage || quoteCtx.fixedPage,
    ),
  );
}

/// Collects inline content into [builder]. Block-level finds (images, SVG)
/// are handed to [onBlock] in source order; nested block tags inside a
/// paragraph are flattened with line breaks.
void _collectInline(
  Iterable<dom.Node> nodes,
  _InlineBuilder builder, {
  required _WalkEnv env,
  required _Ctx ctx,
  required void Function(ContentBlock) onBlock,
}) {
  for (final node in nodes) {
    if (node is dom.Text) {
      builder.add(
        _applyTextTransform(node.data, ctx.textTransform),
        ctx.inline,
      );
      continue;
    }
    if (node is! dom.Element) continue;
    final tag = node.localName?.toLowerCase() ?? '';
    if (EpubParser._skipTags.contains(tag)) continue;
    final decls = env.css.computedFor(node);
    if (_isHidden(node, decls)) continue;
    if (tag == 'br') {
      builder.addBreak();
      continue;
    }
    if (tag == 'wbr') continue;
    if (tag == 'img' ||
        tag == 'image' ||
        tag == 'svg' ||
        tag == 'picture' ||
        tag == 'object' ||
        tag == 'embed') {
      final block = _imageBlockForElement(node, env: env, ctx: ctx);
      if (block != null) {
        // Small icons/avatars/badges are text: keep one paragraph and carry
        // the image as a placeholder run instead of emitting a block between
        // the surrounding characters (which split a chat line in three).
        final inlineCtx = _ctxForElement(
          ctx,
          node,
          decls,
          block: false,
          env: env,
        );
        final fraction = block.widthFraction;
        final isSmallInline =
            block.floatSide == null &&
            block.positionMode == null &&
            fraction != null &&
            fraction > 0 &&
            fraction <= 0.45 &&
            (block.assetId != null || block.svgText != null);
        if (isSmallInline) {
          // Only the image element's own margin belongs on its inline box;
          // block.marginLeftEm/RightEm may still carry an ancestor box inset.
          final ownMargins = _ownHorizontalMargins(decls);
          builder.add(
            '\uFFFC',
            _inlineWith(
              inlineCtx.inline,
              inlineImage: InlineImageData(
                assetId: block.assetId,
                svgText: block.svgText,
                imageMimeType: block.imageMimeType,
                alt: block.text.trim().isEmpty ? null : block.text.trim(),
                widthFraction: fraction,
                aspectRatio: block.aspectRatio,
                marginLeftEm: ownMargins.left,
                marginRightEm: ownMargins.right,
              ),
            ),
          );
        } else {
          onBlock(block);
        }
      }
      continue;
    }
    if (tag == 'math') {
      final alt = node.attributes['alttext']?.trim();
      builder.add(
        (alt != null && alt.isNotEmpty) ? alt : node.text,
        ctx.inline,
      );
      continue;
    }
    if (tag == 'ruby') {
      final rubyCtx = _ctxForElement(ctx, node, decls, block: false, env: env);
      final baseBuilder = _InlineBuilder();
      String? annotation;
      for (final child in node.nodes) {
        if (child is dom.Element && (child.localName?.toLowerCase() == 'rt')) {
          final text = EpubParser._normalizeInline(child.text);
          if (text.isNotEmpty) annotation = text;
          continue;
        }
        if (child is dom.Element && (child.localName?.toLowerCase() == 'rp')) {
          continue;
        }
        _collectInline(
          [child],
          baseBuilder,
          env: env,
          ctx: rubyCtx,
          onBlock: onBlock,
        );
      }
      final base = baseBuilder.build();
      if (base.text.isNotEmpty) {
        builder.add(
          base.text,
          _inlineWith(rubyCtx.inline, rubyText: annotation),
        );
      }
      continue;
    }
    final isBlockish =
        _containerTags.contains(tag) ||
        const {
          'p',
          'li',
          'blockquote',
          'figcaption',
          'dt',
          'dd',
        }.contains(tag) ||
        EpubParser._headingTags.contains(tag);
    final childCtx = _ctxForElement(ctx, node, decls, block: false, env: env);
    if (isBlockish) builder.addBreak();
    _collectInline(
      node.nodes,
      builder,
      env: env,
      ctx: childCtx,
      onBlock: onBlock,
    );
    if (isBlockish) builder.addBreak();
  }
}

// --- Lists --------------------------------------------------------------------

String _listStyleType(dom.Element el, Map<String, String> decls, bool ordered) {
  var type = decls['list-style-type']?.trim().toLowerCase();
  if (type == null) {
    final shorthand = decls['list-style']?.toLowerCase() ?? '';
    for (final known in const [
      'none',
      'disc',
      'circle',
      'square',
      'decimal-leading-zero',
      'decimal',
      'lower-alpha',
      'upper-alpha',
      'lower-latin',
      'upper-latin',
      'lower-roman',
      'upper-roman',
      'cjk-ideographic',
      'cjk-decimal',
      'hiragana',
      'katakana',
    ]) {
      if (RegExp('\\b$known\\b').hasMatch(shorthand)) {
        type = known;
        break;
      }
    }
  }
  if (type != null) return type;
  final typeAttr = el.attributes['type']?.trim();
  if (ordered) {
    switch (typeAttr) {
      case 'a':
        return 'lower-alpha';
      case 'A':
        return 'upper-alpha';
      case 'i':
        return 'lower-roman';
      case 'I':
        return 'upper-roman';
      default:
        return 'decimal';
    }
  }
  switch (typeAttr?.toLowerCase()) {
    case 'circle':
      return 'circle';
    case 'square':
      return 'square';
    default:
      return 'disc';
  }
}

String _alphaMarker(int index, bool upper) {
  if (index <= 0) return '$index.';
  var n = index;
  final letters = <int>[];
  while (n > 0) {
    n--;
    letters.add(0x61 + n % 26);
    n ~/= 26;
  }
  final text = String.fromCharCodes(letters.reversed);
  return '${upper ? text.toUpperCase() : text}.';
}

String _romanMarker(int index, bool upper) {
  if (index <= 0 || index >= 4000) return '$index.';
  const table = [
    (1000, 'm'),
    (900, 'cm'),
    (500, 'd'),
    (400, 'cd'),
    (100, 'c'),
    (90, 'xc'),
    (50, 'l'),
    (40, 'xl'),
    (10, 'x'),
    (9, 'ix'),
    (5, 'v'),
    (4, 'iv'),
    (1, 'i'),
  ];
  var n = index;
  final buffer = StringBuffer();
  for (final (value, glyph) in table) {
    while (n >= value) {
      buffer.write(glyph);
      n -= value;
    }
  }
  final text = buffer.toString();
  return '${upper ? text.toUpperCase() : text}.';
}

String _cjkMarker(int index) {
  const digits = ['零', '一', '二', '三', '四', '五', '六', '七', '八', '九'];
  if (index <= 0 || index >= 10000) return '$index';
  if (index < 10) return digits[index];
  if (index < 20) return '十${index == 10 ? '' : digits[index - 10]}';
  if (index < 100) {
    return '${digits[index ~/ 10]}十${index % 10 == 0 ? '' : digits[index % 10]}';
  }
  final rest = index % 100;
  return '${digits[index ~/ 100]}百${rest == 0 ? '' : _cjkMarker(rest)}';
}

String _kanaMarker(int index, bool katakana) {
  const hira = 'あいうえおかきくけこさしすせそたちつてとなにぬねのはひふへほ';
  const kata = 'アイウエオカキクケコサシスセソタチツテトナニヌネノハヒフヘホ';
  final table = katakana ? kata : hira;
  if (index <= 0) return '$index';
  var n = index;
  final chars = <String>[];
  while (n > 0) {
    n--;
    chars.add(table[n % table.length]);
    n ~/= table.length;
  }
  return chars.reversed.join();
}

String _markerFor(String styleType, int index) {
  switch (styleType) {
    case 'none':
      return '';
    case 'disc':
      return '•';
    case 'circle':
      return '◦';
    case 'square':
      return '▪';
    case 'decimal-leading-zero':
      return '${index.toString().padLeft(2, '0')}.';
    case 'lower-alpha':
    case 'lower-latin':
      return _alphaMarker(index, false);
    case 'upper-alpha':
    case 'upper-latin':
      return _alphaMarker(index, true);
    case 'lower-roman':
      return _romanMarker(index, false);
    case 'upper-roman':
      return _romanMarker(index, true);
    case 'cjk-ideographic':
    case 'cjk-decimal':
      return '${_cjkMarker(index)}、';
    case 'hiragana':
      return '${_kanaMarker(index, false)}、';
    case 'katakana':
      return '${_kanaMarker(index, true)}、';
    default:
      return '$index.';
  }
}

void _emitList(
  dom.Element el,
  List<ContentBlock> out, {
  required _WalkEnv env,
  required _Ctx ctx,
  required Map<String, String> decls,
}) {
  final ordered = el.localName?.toLowerCase() == 'ol';
  final depth = ctx.listDepth + 1;
  final listCtx = _ctxForElement(
    ctx,
    el,
    decls,
    block: true,
  ).copyWith(listDepth: depth);
  final styleType = _listStyleType(el, decls, ordered);
  final items = el.children
      .where((c) => c.localName?.toLowerCase() == 'li')
      .toList(growable: false);
  final reversed = el.attributes.containsKey('reversed');
  var counter =
      int.tryParse(el.attributes['start'] ?? '') ??
      (reversed ? items.length : 1);
  final step = reversed ? -1 : 1;

  for (final child in el.children) {
    final childTag = child.localName?.toLowerCase() ?? '';
    if (childTag != 'li') {
      // Stray content inside a list keeps its place in the flow.
      _walkNodes([child], out, env: env, ctx: listCtx);
      continue;
    }
    final liDecls = env.css.computedFor(child);
    if (_isHidden(child, liDecls)) {
      counter += step;
      continue;
    }
    final value = int.tryParse(child.attributes['value'] ?? '');
    if (value != null) counter = value;
    final itemIndex = counter;
    counter += step;
    final liStyle =
        liDecls.containsKey('list-style-type') ||
            liDecls.containsKey('list-style')
        ? _listStyleType(child, liDecls, ordered)
        : styleType;
    final liCtx = _ctxForElement(
      listCtx,
      child,
      liDecls,
      block: true,
      env: env,
    );

    // The item's own text is one listItem block; nested lists and other
    // block children follow it in source order.
    final builder = _InlineBuilder();
    var itemEmitted = false;
    void flushItem() {
      if (itemEmitted) {
        // Continuation text after a nested block: plain paragraph at the
        // item's indent level, no second marker.
        _emitTextBlock(out, builder, liCtx);
        builder.clear();
        return;
      }
      final built = builder.build();
      builder.clear();
      if (built.text.trim().isEmpty) return;
      itemEmitted = true;
      final blockColor = liCtx.inline.colorArgb;
      out.add(
        ContentBlock.listItem(
          built.text,
          kind: ordered ? ListKind.ordered : ListKind.unordered,
          depth: depth,
          marker: _markerFor(liStyle, itemIndex),
          markerColorArgb: _parseCssColor(
            env.css.pseudoFor(child, 'marker')['color'] ?? '',
          ),
          index: ordered ? itemIndex : null,
          spans: _stripBlockStyle(
            built.spans,
            blockColor: blockColor,
            blockBackground: liCtx.blockBackground,
            blockFontFamily: liCtx.inline.fontFamily,
          ),
          align: liCtx.align,
          colorArgb: blockColor,
          backgroundArgb: liCtx.blockBackground,
          borderColorArgb: liCtx.borderColor,
          borderSides: liCtx.borderSides,
          boxShadows: liCtx.inline.boxShadows,
          marginTopEm: liCtx.marginTopEm,
          marginRightEm: liCtx.marginRightEm,
          marginBottomEm: liCtx.marginBottomEm,
          marginLeftEm: liCtx.marginLeftEm,
          boxPaddingEm: liCtx.boxPaddingEm,
          boxPaddingHorizontalEm: liCtx.boxPaddingHorizontalEm,
          boxPaddingTopEm: liCtx.boxPaddingTopEm,
          boxPaddingRightEm: liCtx.boxPaddingRightEm,
          boxPaddingBottomEm: liCtx.boxPaddingBottomEm,
          boxPaddingLeftEm: liCtx.boxPaddingLeftEm,
          marginHorizontalEm: liCtx.marginHorizontalEm,
          boxRadiusEm: liCtx.boxRadiusEm,
          boxBorderWidthEm: liCtx.boxBorderWidthEm,
          borderStyle: liCtx.borderStyle,
          lineHeight: liCtx.lineHeight,
          fontFamily: liCtx.inline.fontFamily,
          backgroundAssetId: liCtx.backgroundAssetId,
          backgroundImageUrl: liCtx.backgroundImageUrl,
          darkBackgroundImageUrl: liCtx.darkBackgroundImageUrl,
          isFootnote: liCtx.footnote,
          verticalText: liCtx.vertical,
          rtl: liCtx.rtl,
          pageBreakBefore: liCtx.pageBreakBefore,
          fontScale: _scaleOrNull(liCtx.fontScale),
          anchorId: _anchorOf(child),
          columnCount: liCtx.columnCount,
          floatSide: liCtx.floatSide,
          widthFraction: liCtx.widthFraction,
          positionMode: liCtx.positionMode,
          posTop: liCtx.posTop,
          posLeft: liCtx.posLeft,
          posRight: liCtx.posRight,
          posBottom: liCtx.posBottom,
          posTopEm: liCtx.posTopEm,
          posBottomEm: liCtx.posBottomEm,
          boxGroupId: liCtx.boxGroupId,
          keepTogetherGroupId: liCtx.keepTogetherGroupId,
          fixedPage: liCtx.fixedPage,
        ),
      );
    }

    for (final node in child.nodes) {
      if (node is dom.Text) {
        builder.add(
          _applyTextTransform(node.data, liCtx.textTransform),
          liCtx.inline,
        );
        continue;
      }
      if (node is! dom.Element) continue;
      final tag = node.localName?.toLowerCase() ?? '';
      if (EpubParser._skipTags.contains(tag)) continue;
      if (tag == 'ul' || tag == 'ol') {
        flushItem();
        _emitList(
          node,
          out,
          env: env,
          ctx: liCtx,
          decls: env.css.computedFor(node),
        );
        continue;
      }
      if (const {
            'table',
            'blockquote',
            'figure',
            'pre',
            'hr',
            'dl',
          }.contains(tag) ||
          EpubParser._headingTags.contains(tag)) {
        flushItem();
        _walkNodes([node], out, env: env, ctx: liCtx);
        continue;
      }
      // Inline content and inner <p>/<div>: flattened into the item,
      // paragraphs separated by a line break.
      _collectInline(
        [node],
        builder,
        env: env,
        ctx: liCtx,
        onBlock: (block) {
          flushItem();
          out.add(block);
        },
      );
    }
    flushItem();
  }
}

void _emitDefinitionList(
  dom.Element el,
  List<ContentBlock> out, {
  required _WalkEnv env,
  required _Ctx ctx,
  required Map<String, String> decls,
}) {
  final dlCtx = _ctxForElement(ctx, el, decls, block: true, env: env);
  for (final child in el.children) {
    final tag = child.localName?.toLowerCase() ?? '';
    if (tag != 'dt' && tag != 'dd') {
      _walkNodes([child], out, env: env, ctx: dlCtx);
      continue;
    }
    final childDecls = env.css.computedFor(child);
    if (_isHidden(child, childDecls)) continue;
    var childCtx = _ctxForElement(
      dlCtx,
      child,
      childDecls,
      block: true,
      env: env,
    );
    if (tag == 'dd' && childCtx.indentEm == null) {
      childCtx = childCtx.copyWith(indentEm: 2.0);
    }
    final builder = _InlineBuilder();
    _collectInline(
      child.nodes,
      builder,
      env: env,
      ctx: childCtx,
      onBlock: out.add,
    );
    _emitTextBlock(out, builder, childCtx, anchorId: _anchorOf(child));
  }
}

// --- Tables -------------------------------------------------------------------

void _emitTable(
  dom.Element el,
  List<ContentBlock> out, {
  required _WalkEnv env,
  required _Ctx ctx,
  required Map<String, String> decls,
}) {
  final tableCtx = _ctxForElement(ctx, el, decls, block: true, env: env);

  // Caption becomes a centred bold paragraph above the grid.
  for (final child in el.children) {
    if (child.localName?.toLowerCase() != 'caption') continue;
    final captionCtx = _ctxForElement(
      tableCtx,
      child,
      env.css.computedFor(child),
      block: true,
      env: env,
    );
    final builder = _InlineBuilder();
    _collectInline(
      child.nodes,
      builder,
      env: env,
      ctx: captionCtx.copyWith(
        inline: _inlineWith(captionCtx.inline, bold: true),
      ),
      onBlock: out.add,
    );
    _emitTextBlock(out, builder, captionCtx);
  }

  final rowElements = <(dom.Element, bool)>[];
  void collectRows(dom.Element parent, bool inHead) {
    for (final child in parent.children) {
      final tag = child.localName?.toLowerCase() ?? '';
      if (tag == 'tr') {
        rowElements.add((child, inHead));
      } else if (const {'thead', 'tbody', 'tfoot'}.contains(tag)) {
        collectRows(child, tag == 'thead');
      }
      // Nested tables inside cells are flattened into cell text instead.
    }
  }

  collectRows(el, false);

  // <colgroup><col style="width:30%"> declared column widths.
  final colWidths = <double?>[];
  for (final child in el.children) {
    if (child.localName?.toLowerCase() != 'colgroup') continue;
    for (final col in child.children) {
      if (col.localName?.toLowerCase() != 'col') continue;
      final span = (int.tryParse(col.attributes['span'] ?? '') ?? 1).clamp(
        1,
        64,
      );
      final colDecls = env.css.computedFor(col);
      final width =
          _widthFraction(colDecls['width'] ?? '') ??
          _widthFraction(col.attributes['width'] ?? '');
      for (var i = 0; i < span; i++) {
        colWidths.add(width);
      }
    }
  }

  final rows = <TableRowData>[];
  // Rowspan occupancy (1.0.33): colgroup width fallback must
  // use the cell's real column, skipping columns held by
  // rowspans from earlier rows — naive counting recorded
  // row 5's cells under the wrong columns.
  final occupied = <int, Set<int>>{};
  var rowIndex = -1;
  for (final (tr, inHead) in rowElements) {
    final trDecls = env.css.computedFor(tr);
    if (_isHidden(tr, trDecls)) continue;
    rowIndex++;
    final trCtx = _ctxForElement(tableCtx, tr, trDecls, block: true, env: env);
    final cells = <TableCellData>[];
    var columnIndex = 0;
    for (final cell in tr.children) {
      final tag = cell.localName?.toLowerCase() ?? '';
      if (tag != 'td' && tag != 'th') continue;
      final cellDecls = env.css.computedFor(cell);
      if (_isHidden(cell, cellDecls)) continue;
      final cellCtx = _ctxForElement(
        trCtx,
        cell,
        cellDecls,
        block: true,
        env: env,
      );
      final builder = _InlineBuilder();
      _collectInline(
        cell.nodes,
        builder,
        env: env,
        ctx: cellCtx,
        onBlock: (block) {
          // Images inside cells cannot join the grid; keep their alt
          // text so the cell is not silently empty.
          if (block.text.trim().isNotEmpty) {
            builder.add(' ${block.text.trim()} ', cellCtx.inline);
          }
        },
      );
      final built = builder.build();
      final cellColor = cellCtx.inline.colorArgb;
      while (occupied[rowIndex]?.contains(columnIndex) ?? false) {
        columnIndex++;
      }
      final colSpan = (int.tryParse(cell.attributes['colspan'] ?? '') ?? 1)
          .clamp(1, 64);
      final rowSpan = (int.tryParse(cell.attributes['rowspan'] ?? '') ?? 1)
          .clamp(1, 256);
      // Declared cell padding from the cell's OWN declarations
      // (1.0.33): td{padding:10px} / th{padding:5px} scale
      // with the whole table; inherited container padding must
      // not stamp onto cells.
      double? padH;
      double? padV;
      final padDecl = cellDecls['padding'];
      if (padDecl != null) {
        final sides = _boxSides(padDecl);
        padV = sides.top ?? sides.bottom;
        padH = sides.left ?? sides.right;
      }
      double? padSide(String prop) {
        final raw = cellDecls[prop];
        return raw == null ? null : _boxLengthEm(raw.trim());
      }

      padV = padSide('padding-top') ?? padSide('padding-bottom') ?? padV;
      padH = padSide('padding-left') ?? padSide('padding-right') ?? padH;
      cells.add(
        TableCellData(
          text: built.text,
          spans: _stripBlockStyle(
            built.spans,
            blockColor: cellColor,
            blockBackground: cellCtx.blockBackground,
            blockFontFamily: cellCtx.inline.fontFamily,
          ),
          header: tag == 'th',
          colSpan: colSpan,
          rowSpan: rowSpan,
          align: cellCtx.align,
          colorArgb: cellColor,
          backgroundArgb: cellCtx.blockBackground,
          fontScale: _scaleOrNull(
            cellCtx.fontScale /
                (tableCtx.fontScale == 0 ? 1 : tableCtx.fontScale),
          ),
          widthFraction:
              _widthFraction(cellDecls['width'] ?? '') ??
              _widthFraction(cell.attributes['width'] ?? '') ??
              (columnIndex < colWidths.length ? colWidths[columnIndex] : null),
          verticalAlign: switch ((cellDecls['vertical-align'] ??
                  trDecls['vertical-align'] ??
                  decls['vertical-align'])
              ?.trim()
              .toLowerCase()) {
            'middle' || 'center' => 'middle',
            'bottom' => 'bottom',
            'top' => 'top',
            _ => null,
          },
          paddingHorizontalEm: padH?.clamp(0.0, 2.0),
          paddingVerticalEm: padV?.clamp(0.0, 2.0),
          fontFamily: cellCtx.inline.fontFamily,
        ),
      );
      for (var dr = 1; dr < rowSpan; dr++) {
        for (var dc = 0; dc < colSpan; dc++) {
          (occupied[rowIndex + dr] ??= <int>{}).add(columnIndex + dc);
        }
      }
      columnIndex += colSpan;
    }
    if (cells.isNotEmpty) {
      rows.add(TableRowData(cells, header: inHead));
    }
  }

  if (rows.isEmpty) {
    // Malformed table: fall back to walking its children as flow content.
    _walkNodes(el.nodes, out, env: env, ctx: tableCtx);
    return;
  }
  final borderAttr = int.tryParse(el.attributes['border'] ?? '') ?? 0;
  out.add(
    ContentBlock.table(
      rows,
      colorArgb: tableCtx.inline.colorArgb,
      backgroundArgb: tableCtx.blockBackground,
      borderColorArgb:
          tableCtx.borderColor ?? (borderAttr > 0 ? 0xFF9E9E9E : null),
      fontScale: _scaleOrNull(tableCtx.fontScale),
      boxPaddingEm: tableCtx.boxPaddingEm,
      boxPaddingHorizontalEm: tableCtx.boxPaddingHorizontalEm,
      boxPaddingTopEm: tableCtx.boxPaddingTopEm,
      boxPaddingRightEm: tableCtx.boxPaddingRightEm,
      boxPaddingBottomEm: tableCtx.boxPaddingBottomEm,
      boxPaddingLeftEm: tableCtx.boxPaddingLeftEm,
      marginHorizontalEm: tableCtx.marginHorizontalEm,
      boxRadiusEm: tableCtx.boxRadiusEm,
      boxBorderWidthEm: tableCtx.boxBorderWidthEm,
      borderStyle: tableCtx.borderStyle,
      borderSides: tableCtx.borderSides,
      marginTopEm: tableCtx.marginTopEm,
      marginRightEm: tableCtx.marginRightEm,
      marginBottomEm: tableCtx.marginBottomEm,
      marginLeftEm: tableCtx.marginLeftEm,
      lineHeight: tableCtx.lineHeight,
      fontFamily: tableCtx.inline.fontFamily,
      backgroundAssetId: tableCtx.backgroundAssetId,
      backgroundImageUrl: tableCtx.backgroundImageUrl,
      darkBackgroundImageUrl: tableCtx.darkBackgroundImageUrl,
      isFootnote: tableCtx.footnote,
      verticalText: tableCtx.vertical,
      rtl: tableCtx.rtl,
      pageBreakBefore: tableCtx.pageBreakBefore,
      anchorId: _anchorOf(el),
      spaceBeforeEm: tableCtx.spaceBeforeEm,
      spaceAfterEm: tableCtx.spaceAfterEm,
      backgroundSize: tableCtx.backgroundSize,
      backgroundRepeat: tableCtx.backgroundRepeat,
      backgroundPosition: tableCtx.backgroundPosition,
      columnCount: tableCtx.columnCount,
      positionMode: tableCtx.positionMode,
      posTop: tableCtx.posTop,
      posLeft: tableCtx.posLeft,
      posRight: tableCtx.posRight,
      posBottom: tableCtx.posBottom,
      posTopEm: tableCtx.posTopEm,
      posBottomEm: tableCtx.posBottomEm,
      boxGroupId: tableCtx.boxGroupId,
      keepTogetherGroupId: tableCtx.keepTogetherGroupId,
      tableBorderCollapse:
          decls['border-collapse']?.trim().toLowerCase() == 'collapse',
      fixedPage: tableCtx.fixedPage,
    ),
  );
}

// --- Images & SVG ---------------------------------------------------------------

String? _firstSrcsetCandidate(String? srcset) {
  if (srcset == null) return null;
  for (final candidate in srcset.split(',')) {
    final url = candidate.trim().split(RegExp(r'\s+')).firstOrNull;
    if (url != null && url.isNotEmpty && !url.startsWith('data:')) return url;
  }
  return null;
}

double? _aspectFromAttrs(dom.Element el) {
  double? dimension(String? raw) {
    if (raw == null) return null;
    final m = RegExp(r'^([\d.]+)').firstMatch(raw.trim());
    return m == null ? null : double.tryParse(m.group(1)!);
  }

  final width = dimension(el.attributes['width']);
  final height = dimension(el.attributes['height']);
  if (width != null && height != null && width > 0 && height > 0) {
    return width / height;
  }
  final viewBox = el.attributes['viewBox'] ?? el.attributes['viewbox'];
  if (viewBox != null) {
    final parts = viewBox
        .split(RegExp(r'[\s,]+'))
        .map(double.tryParse)
        .toList();
    if (parts.length == 4 && parts[2] != null && parts[3] != null) {
      final w = parts[2]!, h = parts[3]!;
      if (w > 0 && h > 0) return w / h;
    }
  }
  return null;
}

/// Real width/height ratio from the image header (PNG/JPEG/GIF/WebP/
/// BMP), so pagination reserves the true height instead of the 0.86
/// estimate. Header-only: no decode, bounded scan for JPEG markers.
double? imageAspectRatioOf(Uint8List b) {
  double? ratio(int w, int h) =>
      (w > 0 && h > 0) ? (w / h).clamp(0.05, 20.0) : null;
  int be32(int o) =>
      (b[o] << 24) | (b[o + 1] << 16) | (b[o + 2] << 8) | b[o + 3];
  int be16(int o) => (b[o] << 8) | b[o + 1];
  int le16(int o) => b[o] | (b[o + 1] << 8);
  int le32(int o) =>
      b[o] | (b[o + 1] << 8) | (b[o + 2] << 16) | (b[o + 3] << 24);
  if (b.length >= 24 &&
      b[0] == 0x89 &&
      b[1] == 0x50 &&
      b[2] == 0x4E &&
      b[3] == 0x47) {
    return ratio(be32(16), be32(20)); // PNG IHDR
  }
  if (b.length >= 10 && b[0] == 0x47 && b[1] == 0x49 && b[2] == 0x46) {
    return ratio(le16(6), le16(8)); // GIF
  }
  if (b.length >= 26 && b[0] == 0x42 && b[1] == 0x4D) {
    return ratio(le32(18).abs(), le32(22).abs()); // BMP
  }
  if (b.length >= 30 &&
      b[0] == 0x52 &&
      b[1] == 0x49 &&
      b[2] == 0x46 &&
      b[3] == 0x46 &&
      b[8] == 0x57 &&
      b[9] == 0x45 &&
      b[10] == 0x42 &&
      b[11] == 0x50) {
    final kind = String.fromCharCodes(b.sublist(12, 16));
    if (kind == 'VP8X' && b.length >= 30) {
      int le24(int o) => b[o] | (b[o + 1] << 8) | (b[o + 2] << 16);
      return ratio(le24(24) + 1, le24(27) + 1);
    }
    if (kind == 'VP8L' && b.length >= 25) {
      final bits = le32(21);
      return ratio((bits & 0x3FFF) + 1, ((bits >> 14) & 0x3FFF) + 1);
    }
    if (kind == 'VP8 ' && b.length >= 30) {
      return ratio(le16(26) & 0x3FFF, le16(28) & 0x3FFF);
    }
    return null;
  }
  if (b.length >= 4 && b[0] == 0xFF && b[1] == 0xD8) {
    var o = 2;
    while (o + 9 < b.length && o < 1024 * 1024) {
      if (b[o] != 0xFF) {
        o++;
        continue;
      }
      final marker = b[o + 1];
      if (marker == 0xD8 ||
          marker == 0x01 ||
          (marker >= 0xD0 && marker <= 0xD7)) {
        o += 2;
        continue;
      }
      final len = be16(o + 2);
      if (len < 2) return null;
      // SOF0/1/2 carry precision(1) height(2) width(2).
      if (marker == 0xC0 || marker == 0xC1 || marker == 0xC2) {
        return ratio(be16(o + 7), be16(o + 5));
      }
      o += 2 + len;
    }
  }
  return null;
}

ContentBlock? _imageBlockForElement(
  dom.Element el, {
  required _WalkEnv env,
  required _Ctx ctx,
}) {
  final tag = el.localName?.toLowerCase() ?? '';
  // float/width on the image itself (or inherited from a floated
  // figure) side-aligns and scales it in the reader.
  final ownDecls = env.css.computedFor(el);
  if (ownDecls.containsKey('float') ||
      ownDecls.containsKey('width') ||
      ownDecls.containsKey('max-width') ||
      ownDecls.containsKey('position') ||
      ownDecls.containsKey('top') ||
      ownDecls.containsKey('left') ||
      ownDecls.containsKey('right') ||
      ownDecls.containsKey('bottom') ||
      ownDecls.containsKey('column-count') ||
      ownDecls.containsKey('columns')) {
    ctx = _ctxForElement(ctx, el, ownDecls, block: true, env: env);
  }
  final widthAttr = el.attributes['width']?.trim();
  if (ctx.widthFraction == null && widthAttr != null) {
    ctx = ctx.copyWith(widthFraction: _widthFraction(widthAttr));
  }
  if (tag == 'svg') return _svgBlock(el, env: env, ctx: ctx);
  if (tag == 'picture') {
    for (final child in el.children) {
      final childTag = child.localName?.toLowerCase() ?? '';
      if (childTag == 'img') {
        return _imageBlockForElement(child, env: env, ctx: ctx);
      }
      if (childTag == 'source') {
        final src =
            _firstSrcsetCandidate(child.attributes['srcset']) ??
            child.attributes['src'];
        if (src != null && src.trim().isNotEmpty) {
          return _imageBlockForSrc(
            src.trim(),
            el.attributes['alt'] ?? '',
            env: env,
            ctx: ctx,
            anchorId: _anchorOf(el),
          );
        }
      }
    }
    return null;
  }
  String? src;
  if (tag == 'object') {
    src = el.attributes['data'];
  } else if (tag == 'embed') {
    src = el.attributes['src'];
  } else {
    src =
        el.attributes['src'] ??
        _firstSrcsetCandidate(el.attributes['srcset']) ??
        el.attributes['data-src'];
    if (src == null || src.trim().isEmpty) {
      // SVG <image xlink:href> and friends.
      for (final entry in el.attributes.entries) {
        final key = entry.key.toString().toLowerCase();
        if (key == 'href' || key.endsWith(':href')) {
          src = entry.value;
          break;
        }
      }
    }
  }
  if (src == null || src.trim().isEmpty) return null;
  final alt = (el.attributes['alt'] ?? el.attributes['title'] ?? '').trim();
  return _imageBlockForSrc(
    src.trim(),
    alt,
    env: env,
    ctx: ctx,
    aspectRatio: _aspectFromAttrs(el),
    anchorId: _anchorOf(el),
  );
}

ContentBlock? _imageBlockForSrc(
  String src,
  String alt, {
  required _WalkEnv env,
  required _Ctx ctx,
  double? aspectRatio,
  String? anchorId,
}) {
  if (src.startsWith('data:')) {
    return _dataUriImageBlock(src, alt, env: env, ctx: ctx);
  }
  if (src.startsWith('http:') ||
      src.startsWith('https:') ||
      src.startsWith('//')) {
    // Never fetched in a local reader; keep a placeholder block so the
    // renderer can show the alt text instead of a silent gap.
    // Extension HTML (batch111) keeps the URL for host download.
    return ContentBlock.image(
      null,
      text: alt.isEmpty ? (env.remoteAssets ? '' : '图片') : alt,
      imageUrl: env.remoteAssets
          ? (src.startsWith('//') ? 'https:$src' : src)
          : null,
      imageCaption: env.remoteAssets && alt.isNotEmpty && alt != '图片'
          ? alt
          : null,
      backgroundArgb: ctx.blockBackground,
      anchorId: anchorId,
      floatSide: ctx.floatSide,
      widthFraction: ctx.widthFraction,
      columnCount: ctx.columnCount,
      positionMode: ctx.positionMode,
      posTop: ctx.posTop,
      posLeft: ctx.posLeft,
      posRight: ctx.posRight,
      posBottom: ctx.posBottom,
      posTopEm: ctx.posTopEm,
      posBottomEm: ctx.posBottomEm,
      boxGroupId: ctx.boxGroupId,
      keepTogetherGroupId: ctx.keepTogetherGroupId,
      fixedPage: ctx.fixedPage,
      transform: ctx.transform,
      darkColorArgb: ctx.darkColor,
      darkBackgroundArgb: ctx.darkBackground,
      borderSides: ctx.borderSides,
      boxShadows: ctx.inline.boxShadows,
      marginTopEm: ctx.marginTopEm,
      marginRightEm: ctx.marginRightEm,
      marginBottomEm: ctx.marginBottomEm,
      marginLeftEm: ctx.marginLeftEm,
    );
  }
  final zipPath = EpubParser._resolveRelative(env.docDir, src);
  final asset = env.ensureAsset(zipPath);
  if (asset == null) return null;
  return ContentBlock.image(
    asset.id,
    text: alt,
    imageMimeType: asset.mimeType,
    aspectRatio: aspectRatio ?? asset.aspectRatio,
    backgroundArgb: ctx.blockBackground,
    anchorId: anchorId,
    floatSide: ctx.floatSide,
    widthFraction: ctx.widthFraction,
    columnCount: ctx.columnCount,
    positionMode: ctx.positionMode,
    posTop: ctx.posTop,
    posLeft: ctx.posLeft,
    posRight: ctx.posRight,
    posBottom: ctx.posBottom,
    posTopEm: ctx.posTopEm,
    posBottomEm: ctx.posBottomEm,
    boxGroupId: ctx.boxGroupId,
    keepTogetherGroupId: ctx.keepTogetherGroupId,
    fixedPage: ctx.fixedPage,
    transform: ctx.transform,
    darkColorArgb: ctx.darkColor,
    darkBackgroundArgb: ctx.darkBackground,
    borderSides: ctx.borderSides,
    boxShadows: ctx.inline.boxShadows,
    marginTopEm: ctx.marginTopEm,
    marginRightEm: ctx.marginRightEm,
    marginBottomEm: ctx.marginBottomEm,
    marginLeftEm: ctx.marginLeftEm,
  );
}

ContentBlock? _dataUriImageBlock(
  String src,
  String alt, {
  required _WalkEnv env,
  required _Ctx ctx,
}) {
  final comma = src.indexOf(',');
  if (comma < 0) return null;
  final meta = src.substring(5, comma).toLowerCase();
  final payload = src.substring(comma + 1);
  final mime = meta.split(';').first.trim();
  if (!mime.startsWith('image/')) return null;
  final isBase64 = meta.contains('base64');
  if (mime == 'image/svg+xml') {
    String markup;
    try {
      markup = isBase64
          ? utf8.decode(base64Decode(payload.replaceAll(RegExp(r'\s'), '')))
          : Uri.decodeComponent(payload);
    } catch (error) {
      logMoliDegradation('EPUB data-URI SVG undecodable', error, level: 500);
      return null;
    }
    return _svgTextBlock(markup, alt, ctx: ctx);
  }
  if (!isBase64) return null;
  // Cap inline raster payloads; anything bigger belongs in a file entry
  // where the archive budget already accounted for it.
  if (payload.length > 16 * 1024 * 1024) {
    return ContentBlock.image(
      null,
      text: alt,
      imageMimeType: mime,
      columnCount: ctx.columnCount,
      positionMode: ctx.positionMode,
      posTop: ctx.posTop,
      posLeft: ctx.posLeft,
      posRight: ctx.posRight,
      posBottom: ctx.posBottom,
      posTopEm: ctx.posTopEm,
      posBottomEm: ctx.posBottomEm,
      boxGroupId: ctx.boxGroupId,
      keepTogetherGroupId: ctx.keepTogetherGroupId,
      fixedPage: ctx.fixedPage,
      transform: ctx.transform,
      darkColorArgb: ctx.darkColor,
      darkBackgroundArgb: ctx.darkBackground,
      borderSides: ctx.borderSides,
      boxShadows: ctx.inline.boxShadows,
      marginTopEm: ctx.marginTopEm,
      marginRightEm: ctx.marginRightEm,
      marginBottomEm: ctx.marginBottomEm,
      marginLeftEm: ctx.marginLeftEm,
    );
  }
  try {
    final bytes = base64Decode(payload.replaceAll(RegExp(r'\s'), ''));
    final asset = env.ensureBytesAsset(bytes, mime);
    if (asset == null) return null;
    return ContentBlock.image(
      asset.id,
      text: alt,
      imageMimeType: mime,
      aspectRatio: imageAspectRatioOf(bytes),
      backgroundArgb: ctx.blockBackground,
      columnCount: ctx.columnCount,
      positionMode: ctx.positionMode,
      posTop: ctx.posTop,
      posLeft: ctx.posLeft,
      posRight: ctx.posRight,
      posBottom: ctx.posBottom,
      posTopEm: ctx.posTopEm,
      posBottomEm: ctx.posBottomEm,
      boxGroupId: ctx.boxGroupId,
      keepTogetherGroupId: ctx.keepTogetherGroupId,
      fixedPage: ctx.fixedPage,
      transform: ctx.transform,
      darkColorArgb: ctx.darkColor,
      darkBackgroundArgb: ctx.darkBackground,
      borderSides: ctx.borderSides,
      boxShadows: ctx.inline.boxShadows,
      marginTopEm: ctx.marginTopEm,
      marginRightEm: ctx.marginRightEm,
      marginBottomEm: ctx.marginBottomEm,
      marginLeftEm: ctx.marginLeftEm,
    );
  } catch (error) {
    logMoliDegradation('EPUB data-URI image undecodable', error, level: 500);
    return null;
  }
}

/// Inline `<svg>`: a lone `<image>` child (the common cover-page pattern)
/// becomes that raster image; anything else is carried as sanitised
/// markup for the renderer's SVG engine.
ContentBlock? _svgBlock(
  dom.Element el, {
  required _WalkEnv env,
  required _Ctx ctx,
}) {
  final title = _svgTitleText(el);
  final drawingTags = el.children
      .map((c) => c.localName?.toLowerCase() ?? '')
      .where((t) => !const {'title', 'desc', 'defs', 'metadata'}.contains(t))
      .toList(growable: false);
  if (drawingTags.length == 1 && drawingTags.first == 'image') {
    final image = el.children.firstWhere(
      (c) => c.localName?.toLowerCase() == 'image',
    );
    final block = _imageBlockForElement(image, env: env, ctx: ctx);
    if (block != null) return block;
  }
  return _svgTextBlock(
    el.outerHtml,
    title,
    ctx: ctx,
    aspectRatio: _aspectFromAttrs(el),
    anchorId: _anchorOf(el),
  );
}

String _svgTitleText(dom.Element el) {
  for (final tag in const ['title', 'desc']) {
    for (final child in el.children) {
      if (child.localName?.toLowerCase() == tag) {
        final text = EpubParser._normalizeInline(child.text);
        if (text.isNotEmpty) return text;
      }
    }
  }
  final aria = el.attributes['aria-label']?.trim();
  if (aria != null && aria.isNotEmpty) return aria;
  final text = EpubParser._normalizeInline(el.text);
  return text.length > 80 ? text.substring(0, 80) : text;
}

ContentBlock _svgTextBlock(
  String markup,
  String alt, {
  required _Ctx ctx,
  double? aspectRatio,
  String? anchorId,
}) {
  if (alt.trim().isEmpty) alt = '插图';
  final sanitised = _sanitiseSvg(markup);
  // Oversized inline SVG (detailed maps, traced art) would bloat every
  // stored copy of the chapter; degrade to a labelled placeholder.
  if (utf8.encode(sanitised).length > 1024 * 1024) {
    return ContentBlock.image(
      null,
      text: alt,
      imageMimeType: 'image/svg+xml',
      aspectRatio: aspectRatio,
      backgroundArgb: ctx.blockBackground,
      anchorId: anchorId,
      floatSide: ctx.floatSide,
      widthFraction: ctx.widthFraction,
      columnCount: ctx.columnCount,
      positionMode: ctx.positionMode,
      posTop: ctx.posTop,
      posLeft: ctx.posLeft,
      posRight: ctx.posRight,
      posBottom: ctx.posBottom,
      posTopEm: ctx.posTopEm,
      posBottomEm: ctx.posBottomEm,
      boxGroupId: ctx.boxGroupId,
      keepTogetherGroupId: ctx.keepTogetherGroupId,
      fixedPage: ctx.fixedPage,
      transform: ctx.transform,
      darkColorArgb: ctx.darkColor,
      darkBackgroundArgb: ctx.darkBackground,
      borderSides: ctx.borderSides,
      boxShadows: ctx.inline.boxShadows,
      marginTopEm: ctx.marginTopEm,
      marginRightEm: ctx.marginRightEm,
      marginBottomEm: ctx.marginBottomEm,
      marginLeftEm: ctx.marginLeftEm,
    );
  }
  return ContentBlock.image(
    null,
    text: alt,
    imageMimeType: 'image/svg+xml',
    svgText: sanitised,
    aspectRatio: aspectRatio,
    backgroundArgb: ctx.blockBackground,
    anchorId: anchorId,
    floatSide: ctx.floatSide,
    widthFraction: ctx.widthFraction,
    columnCount: ctx.columnCount,
    positionMode: ctx.positionMode,
    posTop: ctx.posTop,
    posLeft: ctx.posLeft,
    posRight: ctx.posRight,
    posBottom: ctx.posBottom,
    posTopEm: ctx.posTopEm,
    posBottomEm: ctx.posBottomEm,
    boxGroupId: ctx.boxGroupId,
    keepTogetherGroupId: ctx.keepTogetherGroupId,
    fixedPage: ctx.fixedPage,
    transform: ctx.transform,
    darkColorArgb: ctx.darkColor,
    darkBackgroundArgb: ctx.darkBackground,
    borderSides: ctx.borderSides,
    boxShadows: ctx.inline.boxShadows,
    marginTopEm: ctx.marginTopEm,
    marginRightEm: ctx.marginRightEm,
    marginBottomEm: ctx.marginBottomEm,
    marginLeftEm: ctx.marginLeftEm,
  );
}

/// Strips anything that could execute or reach outside the book from SVG
/// markup before it is stored/rendered: script & foreignObject elements,
/// event-handler attributes, javascript:/external hrefs, and style
/// attributes referencing external resources. Internal `#fragment` and
/// `data:image/` references survive.
Uint8List sanitiseSvgBytes(Uint8List data) {
  final markup = decodeEpubText(data, strict: false);
  if (!markup.contains('<svg')) return Uint8List(0);
  return Uint8List.fromList(utf8.encode(_sanitiseSvg(markup)));
}

String _sanitiseSvg(String markup) {
  var out = stripXmlDoctype(markup);
  // Elements that can embed or navigate outside the book.
  out = out.replaceAll(
    RegExp(
      r'<(iframe|embed|object|link|meta|base|form|input|button)\b[^>]*>(?:.*?</\1\s*>)?',
      caseSensitive: false,
      dotAll: true,
    ),
    '',
  );
  out = out.replaceAll(
    RegExp(
      r'<script\b[^>]*>.*?</script\s*>',
      caseSensitive: false,
      dotAll: true,
    ),
    '',
  );
  out = out.replaceAll(RegExp(r'<script\b[^>]*/>', caseSensitive: false), '');
  out = out.replaceAll(
    RegExp(
      r'<foreignObject\b[^>]*>.*?</foreignObject\s*>',
      caseSensitive: false,
      dotAll: true,
    ),
    '',
  );
  out = out.replaceAll(
    RegExp(
      r'''\son\w+\s*=\s*("[^"]*"|'[^']*'|[^\s>]+)''',
      caseSensitive: false,
    ),
    '',
  );
  out = out.replaceAllMapped(
    RegExp(
      r'''(\s(?:xlink:)?(?:href|src)\s*=\s*)("[^"]*"|'[^']*'|[^\s>]+)''',
      caseSensitive: false,
    ),
    (m) {
      var value = m.group(2)!.trim();
      if (value.length >= 2 &&
          (value.startsWith('"') || value.startsWith("'"))) {
        value = value.substring(1, value.length - 1).trim();
      }
      // Entity/whitespace-obfuscated schemes (`java&#115;cript:`) do
      // not start with # or data:image/, so they are blanked too.
      final lower = value.toLowerCase();
      final safe = value.startsWith('#') || lower.startsWith('data:image/');
      return safe ? m.group(0)! : '${m.group(1)}""';
    },
  );
  out = out.replaceAllMapped(
    RegExp(
      r'<style\b[^>]*>(.*?)</style\s*>',
      caseSensitive: false,
      dotAll: true,
    ),
    (m) {
      var css = m.group(1)!;
      if (css.toLowerCase().contains('@import')) return '';
      // Remove each external url(...) individually; a sheet mixing
      // url(#gradient) with url(http://…) must not keep the latter.
      css = css.replaceAllMapped(
        RegExp(r'''url\(\s*(['"]?)(.*?)\1\s*\)''', caseSensitive: false),
        (u) => (u.group(2) ?? '').trim().startsWith('#') ? u.group(0)! : 'none',
      );
      return '<style>$css</style>';
    },
  );
  out = out.replaceAllMapped(
    RegExp(r'''(\sstyle\s*=\s*)("[^"]*"|'[^']*')''', caseSensitive: false),
    (m) {
      final value = m.group(2)!.toLowerCase();
      // Scan url(...) targets in code, not with a (?!#) lookahead:
      // the regex \s* can backtrack to zero width, so the lookahead
      // saw the space in url( #gradient) instead of the # and the
      // whole style attribute was stripped from legitimate SVG.
      var hasExternalUrl = false;
      for (final u in RegExp(
        r'''url\(\s*(['"]?)(.*?)\1\s*\)''',
      ).allMatches(value)) {
        if (!(u.group(2) ?? '').trim().startsWith('#')) {
          hasExternalUrl = true;
          break;
        }
      }
      final unsafe =
          hasExternalUrl ||
          value.contains('expression(') ||
          value.contains('javascript:');
      return unsafe ? '' : m.group(0)!;
    },
  );
  return out;
}

// ---------------------------------------------------------------------------
// Lazy EPUB path (used for large files)
//
// The up-front eager importer above is great for ordinary novels: it produces
// everything in well under a second. For big illustrated books, however,
// materialising every chapter, every image and a full decompressed archive in
// memory can crash a phone. The classes below keep the original file once and
// read only the small OPF/TOC at import; a chapter (and its images) is read
// from the ZIP on demand when it is actually opened.
// ---------------------------------------------------------------------------

/// Extracts simple `class { background[-image]: url(...) }` rules from an
/// EPUB's stylesheets. Only images that really exist inside the container are
/// returned. This deliberately implements a small, well-defined CSS subset
/// (class/tag selectors) instead of pretending to be a full browser renderer.
Map<String, String> _collectCssBackgrounds({
  required Iterable<String> cssPaths,
  required String? Function(String path) readText,
  required bool Function(String path) exists,
}) {
  final rules = <String, String>{};
  final simpleClass = RegExp(r'^(?:[a-zA-Z][\w-]*)?\.([A-Za-z_][\w-]*)$');
  final simpleTag = RegExp(r'^(?:html|body)$', caseSensitive: false);
  final declaration = RegExp(
    r'background(?:-image)?\s*:\s*([^;]+)',
    caseSensitive: false,
  );
  final urlPattern = RegExp(r'''url\(\s*(['"]?)(.*?)\1\s*\)''');
  for (final cssPath in cssPaths) {
    var text = readText(cssPath);
    if (text == null || text.isEmpty) continue;
    if (text.length > _CssRules.maxSheetChars) {
      text = text.substring(0, _CssRules.maxSheetChars);
    }
    if (rules.length >= _CssRules.maxRules) break;
    text = text.replaceAll(RegExp(r'/\*.*?\*/', dotAll: true), '');
    final dir = p.posix.dirname(cssPath);
    for (final block in RegExp(r'([^{}]+)\{([^{}]*)\}').allMatches(text)) {
      final declarations = block.group(2) ?? '';
      final decls = declaration.allMatches(declarations);
      if (decls.isEmpty) continue;
      String? imagePath;
      for (final decl in decls) {
        final url = urlPattern.firstMatch(decl.group(1) ?? '');
        if (url == null) continue;
        final raw = (url.group(2) ?? '').trim();
        if (raw.isEmpty ||
            raw.startsWith('data:') ||
            raw.startsWith('http:') ||
            raw.startsWith('https:') ||
            raw.startsWith('//')) {
          continue;
        }
        final resolved = _resolveRelative(dir == '.' ? '' : dir, raw);
        if (exists(resolved)) {
          imagePath = resolved;
          break;
        }
      }
      if (imagePath == null) continue;
      for (final rawSelector in (block.group(1) ?? '').split(',')) {
        final selector = rawSelector.trim();
        if (selector.startsWith('@')) continue;
        final cls = simpleClass.firstMatch(selector);
        if (cls != null) {
          rules['.${cls.group(1)}'] = imagePath;
        } else if (simpleTag.hasMatch(selector)) {
          rules['tag:${selector.toLowerCase()}'] = imagePath;
        }
      }
    }
  }
  return rules;
}

String? _backgroundForElement(dom.Element? element, Map<String, String> rules) {
  if (element == null) return null;
  final classes = element.attributes['class'];
  if (classes != null) {
    for (final token in classes.split(RegExp(r'\s+'))) {
      if (token.isEmpty) continue;
      final hit = rules['.$token'];
      if (hit != null) return hit;
    }
  }
  return null;
}

/// Page-plate background: the body/root itself, or a descendant that
/// wraps the whole document (sole element child at every level —
/// the cover/title-page `<body><div class="cover">…` shape). Any
/// other descendant's class background is a local box decoration;
/// promoting it to a whole-page plate painted nested note icons
/// full-screen behind the chapter (1.0.22 device report). Local
/// backgrounds still reach their blocks via _ctxForElement.
String? _documentBackground(dom.Element? body, Map<String, String> rules) {
  if (body == null || rules.isEmpty) return null;
  final rootHit =
      _backgroundForElement(body, rules) ??
      rules['tag:body'] ??
      rules['tag:html'];
  if (rootHit != null) return rootHit;
  var current = body;
  while (true) {
    final children = current.children
        .where((el) {
          final tag = el.localName?.toLowerCase() ?? '';
          return tag != 'script' && tag != 'style';
        })
        .toList(growable: false);
    if (children.length != 1) return null;
    // Non-whitespace text beside the sole child means the child
    // does not wrap the whole page.
    final hasOwnText = current.nodes.any(
      (n) => n is dom.Text && n.data.trim().isNotEmpty,
    );
    if (hasOwnText) return null;
    current = children.single;
    final hit = _backgroundForElement(current, rules);
    if (hit != null) return hit;
  }
}

class EpubLazyChapterRef {
  const EpubLazyChapterRef({
    required this.index,
    required this.title,
    required this.locator,
  });

  final int index;
  final String title;

  /// ZIP entry path of the XHTML document in the original file.
  final String locator;
}

class EpubLazyIndex {
  EpubLazyIndex({
    required this.title,
    required this.author,
    required this.fileName,
    required List<EpubLazyChapterRef> chapters,
    this.coverBytes,
    this.coverMimeType,
    this.fixedLayout = false,
    List<ParsedFont> fonts = const [],
  }) : chapters = List.unmodifiable(chapters),
       fonts = List.unmodifiable(fonts);

  final String title;
  final String author;
  final String fileName;
  final List<EpubLazyChapterRef> chapters;
  final Uint8List? coverBytes;
  final String? coverMimeType;
  final bool fixedLayout;

  /// @font-face descriptors (locator only; bytes are extracted per
  /// chapter read into EpubLazyChapterContent).
  final List<ParsedFont> fonts;
}

class EpubLazyChapterContent {
  EpubLazyChapterContent({
    required this.blocks,
    required this.assets,
    this.fonts = const [],
  });

  /// Embedded fonts extracted for this chapter; assetIndex keys into
  /// [assets]. Register once per book and cache by family.
  final List<ParsedFont> fonts;

  final List<ContentBlock> blocks;

  /// Image bytes needed by this chapter only, keyed by the local id stored in
  /// [ContentBlock.assetId]. Kept in memory by the reader; never persisted as a
  /// duplicate library of hundreds of MB.
  final Map<int, Uint8List> assets;
}

// The eager parser keeps these helpers as private static methods. The lazy
// path lives outside that class, so expose thin file-local forwarders.
String _normalizePath(String path) => EpubParser._normalizePath(path);
String _resolveRelative(String baseDir, String href) =>
    EpubParser._resolveRelative(baseDir, href);
String _normalizeInline(String input) => EpubParser._normalizeInline(input);
bool _sameHeading(String a, String b) => EpubParser._sameHeading(a, b);
String? _firstText(xml.XmlDocument doc, String localName) =>
    EpubParser._firstText(doc, localName);
String? _attr(xml.XmlElement element, String localName) =>
    EpubParser._attr(element, localName);
String? _imageMime(String path, String? hint, Uint8List data) =>
    EpubParser._imageMime(path, hint, data);

class _LazyZipArchive {
  _LazyZipArchive._(this._input, this.files, this.lowerFiles);

  final InputFileStream _input;
  final Map<String, ArchiveFile> files;
  final Map<String, String> lowerFiles;

  static _LazyZipArchive open(String path) {
    // InputFileStream opens the file in its constructor, so it must
    // be inside the try: an unopenable path throws right there, and
    // that is exactly the unreadable case classified below.
    InputFileStream? input;
    try {
      input = InputFileStream(path, bufferSize: 64 * 1024);
      return _decode(input, compressedBytes: File(path).lengthSync());
    } on BookImportException {
      input?.closeSync();
      rethrow;
    } on FileSystemException {
      input?.closeSync();
      throw BookImportException(
        'EPUB 文件所在的位置不支持直接读取',
        kind: BookImportFailureKind.unreadable,
      );
    } catch (error, stack) {
      logMoliDegradation('EPUB lazy unzip failed', error, stackTrace: stack);
      input?.closeSync();
      throw BookImportException('EPUB 无法解包，文件可能已损坏或加密');
    }
  }

  /// Opens the archive over an already-open descriptor — a
  /// referenced SAF document read in place (1.0.8). The descriptor
  /// is duplicated by [FdFileHandle] and read with `pread`; the
  /// document's path is never reopened (Android refuses that for
  /// files outside app storage, which is what forced the 1.0.7
  /// copy fallback). Ownership of the duplicate passes to the
  /// archive: [close] closes it. The caller's descriptor stays
  /// the caller's to close.
  static _LazyZipArchive openFd(int fd, {required int size}) {
    InputFileStream? input;
    FdFileHandle? handle;
    try {
      // Keep a reference to the handle (which dups the descriptor
      // in its constructor): if withFileHandle throws, closing
      // only `input` (still null) would leak the duplicated fd.
      handle = FdFileHandle(fd, size);
      input = InputFileStream.withFileHandle(handle);
      return _decode(input, compressedBytes: size);
    } on BookImportException {
      if (input != null) {
        input.closeSync();
      } else {
        handle?.closeSync();
      }
      rethrow;
    } on FileSystemException {
      if (input != null) {
        input.closeSync();
      } else {
        handle?.closeSync();
      }
      throw BookImportException(
        'EPUB 文件所在的位置不支持直接读取',
        kind: BookImportFailureKind.unreadable,
      );
    } catch (error, stack) {
      logMoliDegradation('EPUB lazy unzip failed', error, stackTrace: stack);
      if (input != null) {
        input.closeSync();
      } else {
        handle?.closeSync();
      }
      throw BookImportException('EPUB 无法解包，文件可能已损坏或加密');
    }
  }

  static _LazyZipArchive _decode(
    InputFileStream input, {
    required int compressedBytes,
  }) {
    final archive = ZipDecoder().decodeStream(input, verify: false);
    EpubArchiveBudget.lazy.validate(archive, compressedBytes: compressedBytes);
    final files = <String, ArchiveFile>{};
    final lower = <String, String>{};
    for (final entry in archive) {
      if (!entry.isFile) continue;
      final key = _normalizePath(entry.name);
      files[key] = entry;
      lower[key.toLowerCase()] = key;
    }
    return _LazyZipArchive._(input, files, lower);
  }

  String? findKey(String path) {
    final normalized = _normalizePath(path);
    if (files.containsKey(normalized)) return normalized;
    return lowerFiles[normalized.toLowerCase()];
  }

  bool contains(String path) => findKey(path) != null;

  /// Declared uncompressed size from the central directory, if present.
  int? entrySize(String path) {
    final key = findKey(path);
    return key == null ? null : files[key]!.size;
  }

  Uint8List? readBytes(String path) {
    final key = findKey(path);
    if (key == null) return null;
    final entry = files[key]!;
    if (_isTextEntryPath(key) &&
        entry.size > EpubArchiveBudget.maxTextEntryBytes) {
      return null;
    }
    try {
      return entry.readBytes();
    } catch (error) {
      logMoliDegradation(
        'EPUB entry inflate failed (lazy, ext: ${p.posix.extension(key)})',
        error,
      );
      return null;
    }
  }

  String? readText(String path) {
    final data = readBytes(path);
    if (data == null) return null;
    return decodeEpubText(data, strict: !path.toLowerCase().endsWith('.css'));
  }

  /// [readText] for optional metadata (nav document, chapter-title
  /// peek): an unrecognised encoding degrades to "absent" instead
  /// of failing the whole lazy index, mirroring the eager path.
  String? readTextOrNull(String path) {
    try {
      return readText(path);
    } on BookImportException catch (error) {
      logMoliDegradation(
        'EPUB optional entry unreadable (lazy, ext: '
        '${p.posix.extension(path)})',
        error,
        level: 500,
      );
      return null;
    }
  }

  void close() {
    try {
      _input.closeSync();
    } catch (error) {
      // Already closed / malformed streams are harmless at cleanup time.
      logMoliDegradation('EPUB lazy archive close failed', error, level: 500);
    }
  }
}

/// Bounded title peek for one lazy spine document: only small entries,
/// only the head of the markup, nothing retained.
String _peekLazyChapterTitle(_LazyZipArchive archive, String path) {
  final size = archive.entrySize(path) ?? 0;
  if (size == 0 || size > 1024 * 1024) return '';
  final text = archive.readTextOrNull(path);
  if (text == null) return '';
  final head = text.length > 65536 ? text.substring(0, 65536) : text;
  for (final tag in const ['h1', 'h2', 'h3', 'title']) {
    final match = RegExp(
      '<$tag\\b[^>]*>(.*?)</$tag\\s*>',
      caseSensitive: false,
      dotAll: true,
    ).firstMatch(head);
    if (match == null) continue;
    final label = cleanMetadataText(
      _normalizeInline(match.group(1)!.replaceAll(RegExp(r'<[^>]+>'), ' ')),
    );
    if (label.isNotEmpty) return label;
  }
  return '';
}

/// Reads only metadata, manifest, spine, navigation labels and the cover from a
/// large EPUB. Chapter XHTML is not opened here (beyond the bounded
/// title peek above for documents without a TOC label).
EpubLazyIndex indexEpubFileLazily(File file, {required String fileName}) =>
    _indexEpubLazily(_LazyZipArchive.open(file.path), fileName: fileName);

/// Lazy index over a referenced document's descriptor (1.0.8):
/// same metadata-only read, zero bytes copied into app storage.
EpubLazyIndex indexEpubFdLazily(
  int fd, {
  required int size,
  required String fileName,
}) => _indexEpubLazily(
  _LazyZipArchive.openFd(fd, size: size),
  fileName: fileName,
);

EpubLazyIndex _indexEpubLazily(
  _LazyZipArchive archive, {
  required String fileName,
}) {
  try {
    final containerText = archive.readText('META-INF/container.xml');
    if (containerText == null) {
      throw BookImportException('不是有效的 EPUB：缺少 META-INF/container.xml');
    }
    final container = xml.XmlDocument.parse(stripXmlDoctype(containerText));
    final rootFile = container.descendants
        .whereType<xml.XmlElement>()
        .firstWhere(
          (e) => e.name.local == 'rootfile',
          orElse: () => throw BookImportException('EPUB 缺少内容清单'),
        );
    final opfPath = _normalizePath(
      _attr(rootFile, 'full-path') ?? 'OEBPS/content.opf',
    );
    final opfText = archive.readText(opfPath);
    if (opfText == null) throw BookImportException('EPUB 内容清单缺失');
    final opf = xml.XmlDocument.parse(stripXmlDoctype(opfText));
    final opfDir = p.posix.dirname(opfPath);
    String resolveFromOpf(String href) =>
        _resolveRelative(opfDir == '.' ? '' : opfDir, href);

    final manifest = <String, _ManifestItem>{};
    for (final e in opf.descendants.whereType<xml.XmlElement>()) {
      if (e.name.local != 'item') continue;
      if (manifest.length >= EpubArchiveBudget.maxManifestItems) break;
      final id = _attr(e, 'id');
      final href = _attr(e, 'href');
      if (id == null || href == null || href.length > 2048) continue;
      manifest[id] = _ManifestItem(
        id: id,
        href: href,
        path: resolveFromOpf(href),
        mediaType: (_attr(e, 'media-type') ?? '').toLowerCase(),
        properties: _attr(e, 'properties') ?? '',
      );
    }
    final spineElement = opf.descendants
        .whereType<xml.XmlElement>()
        .where((e) => e.name.local == 'spine')
        .firstOrNull;
    final tocId = spineElement == null ? null : _attr(spineElement, 'toc');

    // Navigation labels (EPUB 3 nav + EPUB 2 NCX), metadata only.
    final tocLabels = <String, String>{};
    final navItem = manifest.values
        .where((i) => i.properties.split(' ').contains('nav'))
        .firstOrNull;
    if (navItem != null) {
      final navText = archive.readTextOrNull(navItem.path);
      if (navText != null) {
        try {
          final navDoc = html_parser.parse(navText);
          final navs = navDoc.querySelectorAll('nav');
          dom.Element? tocNav;
          for (final nav in navs) {
            final type =
                nav.attributes.entries
                    .where(
                      (e) => e.key.toString().toLowerCase().endsWith('type'),
                    )
                    .map((e) => e.value)
                    .join(' ') +
                ' ' +
                (nav.attributes['role'] ?? '');
            if (type.contains('toc') || type.contains('doc-toc')) {
              tocNav = nav;
              break;
            }
          }
          tocNav ??= navs.isEmpty ? null : navs.first;
          if (tocNav != null) {
            final dir = p.posix.dirname(navItem.path);
            for (final link in tocNav.querySelectorAll('a[href]')) {
              final href = link.attributes['href'];
              final label = cleanMetadataText(_normalizeInline(link.text));
              if (href == null || label.isEmpty) continue;
              final path = _resolveRelative(dir == '.' ? '' : dir, href);
              if (tocLabels.length < EpubArchiveBudget.maxSpineItems) {
                tocLabels[path] = label;
              }
            }
          }
        } catch (error) {
          // A broken nav should not stop the index.
          logMoliDegradation('EPUB nav parse failed (lazy index)', error);
        }
      }
    }
    final ncxItem =
        (tocId == null ? null : manifest[tocId]) ??
        manifest.values
            .where((i) => i.mediaType == 'application/x-dtbncx+xml')
            .firstOrNull;
    if (ncxItem != null) {
      String? ncxText;
      try {
        ncxText = archive.readText(ncxItem.path);
      } catch (error) {
        logMoliDegradation('EPUB NCX unreadable, toc labels skipped', error);
      }
      if (ncxText != null) {
        try {
          final ncx = xml.XmlDocument.parse(stripXmlDoctype(ncxText));
          final dir = p.posix.dirname(ncxItem.path);
          for (final navPoint
              in ncx.descendants.whereType<xml.XmlElement>().where(
                (e) => e.name.local == 'navPoint',
              )) {
            // Direct children only: scanning every descendant of every
            // (nested) navPoint is quadratic on a large NCX.
            final labelElement = navPoint.childElements
                .where((e) => e.name.local == 'navLabel')
                .firstOrNull;
            final label = cleanMetadataText(
              (labelElement ??
                          navPoint.childElements
                              .where((e) => e.name.local == 'text')
                              .firstOrNull)
                      ?.innerText
                      .trim() ??
                  '',
            );
            final content = navPoint.childElements
                .where((e) => e.name.local == 'content')
                .firstOrNull;
            final src = content == null ? null : _attr(content, 'src');
            if (label.isEmpty || src == null) continue;
            final path = _resolveRelative(dir == '.' ? '' : dir, src);
            if (tocLabels.length < EpubArchiveBudget.maxSpineItems) {
              tocLabels.putIfAbsent(path, () => label);
            }
          }
        } catch (error) {
          // Ignore a malformed NCX; outer document titles can still be read.
          logMoliDegradation('EPUB NCX parse failed (lazy index)', error);
        }
      }
    }

    // Cover only (not the hundreds of in-book images).
    _ManifestItem? coverItem;
    for (final item in manifest.values) {
      if (item.properties.split(' ').contains('cover-image')) {
        coverItem = item;
        break;
      }
    }
    if (coverItem == null) {
      final meta = opf.descendants
          .whereType<xml.XmlElement>()
          .where(
            (e) =>
                e.name.local == 'meta' &&
                (_attr(e, 'name')?.toLowerCase() == 'cover'),
          )
          .firstOrNull;
      final id = meta == null ? null : _attr(meta, 'content');
      if (id != null) coverItem = manifest[id];
    }
    coverItem ??= manifest.values
        .where(
          (item) =>
              item.mediaType.startsWith('image/') &&
              (item.id.toLowerCase().contains('cover') ||
                  p.posix.basename(item.path).toLowerCase().contains('cover')),
        )
        .firstOrNull;
    Uint8List? coverBytes;
    String? coverMime;
    if (coverItem != null &&
        (archive.entrySize(coverItem.path) ?? 0) <=
            EpubArchiveBudget.maxLazyCoverBytes) {
      final data = archive.readBytes(coverItem.path);
      final mime = data == null
          ? null
          : _imageMime(coverItem.path, coverItem.mediaType, data);
      if (data != null && mime != null) {
        coverBytes = mime == 'image/svg+xml' ? sanitiseSvgBytes(data) : data;
        coverMime = mime;
        if (coverBytes.isEmpty) {
          coverBytes = null;
          coverMime = null;
        }
      }
    }

    final spinePaths = <String>[];
    if (spineElement != null) {
      final seenSpinePaths = <String>{};
      for (final ref in spineElement.childElements.where(
        (e) => e.name.local == 'itemref',
      )) {
        if (spinePaths.length >= EpubArchiveBudget.maxSpineItems) break;
        if ((_attr(ref, 'linear') ?? 'yes').toLowerCase() == 'no') continue;
        final idref = _attr(ref, 'idref');
        final item = idref == null ? null : manifest[idref];
        if (item != null &&
            archive.contains(item.path) &&
            seenSpinePaths.add(item.path)) {
          spinePaths.add(item.path);
        }
      }
    }
    if (spinePaths.isEmpty) {
      spinePaths.addAll(
        manifest.values
            .where(
              (i) =>
                  archive.contains(i.path) &&
                  (i.mediaType == 'application/xhtml+xml' ||
                      i.mediaType == 'text/html' ||
                      i.path.toLowerCase().endsWith('.html') ||
                      i.path.toLowerCase().endsWith('.xhtml')),
            )
            .map((i) => i.path)
            .toSet()
            .take(EpubArchiveBudget.maxSpineItems),
      );
    }
    if (spinePaths.isEmpty) {
      throw BookImportException('EPUB 里没有找到可阅读的章节');
    }
    final chapters = <EpubLazyChapterRef>[];
    for (var i = 0; i < spinePaths.length; i++) {
      final path = spinePaths[i];
      var chapterTitle = cleanMetadataText(tocLabels[path] ?? '');
      if (chapterTitle.isEmpty) {
        // No nav/NCX label: peek at the document head (bounded entry
        // size, one document at a time, discarded immediately) so lazy
        // books still get real chapter titles instead of blanks. This
        // matters more since the lazy threshold was lowered.
        chapterTitle = _peekLazyChapterTitle(archive, path);
      }
      chapters.add(
        EpubLazyChapterRef(index: i, title: chapterTitle, locator: path),
      );
    }
    var title = cleanMetadataText(_firstText(opf, 'title') ?? '');
    if (title.isEmpty) title = TxtParser.titleFromFileName(fileName);
    final creator = _firstText(opf, 'creator')?.trim();
    final indexCss = _CssRules.collect([
      for (final item in manifest.values.where(
        (i) =>
            i.mediaType == 'text/css' || i.path.toLowerCase().endsWith('.css'),
      ))
        (
          archive.readText(item.path) ?? '',
          p.posix.dirname(item.path) == '.' ? '' : p.posix.dirname(item.path),
        ),
    ]);
    return EpubLazyIndex(
      fixedLayout: _isFixedLayout(opf),
      fonts: [
        for (final face in indexCss.fontFaces)
          if (!face.src.toLowerCase().startsWith('http'))
            ParsedFont(
              family: face.family,
              locator: face.src.toLowerCase().startsWith('data:')
                  ? null
                  : _resolveRelative(face.baseDir, face.src),
              weight: face.weight,
              italic: face.italic,
              format: _fontFormatOf(face.src, face.format),
            ),
      ],
      title: title,
      author: (creator == null || creator.isEmpty)
          ? '佚名'
          : cleanMetadataText(creator, maxChars: 256),
      fileName: truncateMetadata(fileName, 255),
      chapters: chapters,
      coverBytes: coverBytes,
      coverMimeType: coverMime,
    );
  } on BookImportException {
    rethrow;
  } on FileSystemException {
    throw BookImportException(
      'EPUB 文件所在的位置不支持直接读取',
      kind: BookImportFailureKind.unreadable,
    );
  } on xml.XmlParserException {
    throw BookImportException('EPUB 的内容清单格式有误');
  } catch (error, stack) {
    logMoliDegradation('EPUB lazy index failed', error, stackTrace: stack);
    throw BookImportException('EPUB 解析失败，文件可能已损坏或加密');
  } finally {
    archive.close();
  }
}

// ---------------------------------------------------------------------------
// Lazy archive cache
//
// Reading a chapter used to reopen the ZIP, rescan its central directory
// and re-read every stylesheet to rebuild the CSS background map. Keep the
// most recently read book's archive (directory + CSS map) in a single slot:
// turning pages in one book reuses it, opening another book evicts and
// closes it. The key is the book id when the caller supplies one, plus the
// stored path (lazy originals are named by digest, so the path identifies
// the book either way); size/mtime are revalidated on every read so a
// deleted or replaced file is never served stale.
// ---------------------------------------------------------------------------

class _LazyCacheEntry {
  _LazyCacheEntry({
    required this.key,
    required this.length,
    required this.modifiedMillis,
    required this.archive,
  });

  final String key;
  final int length;
  final int modifiedMillis;
  final _LazyZipArchive archive;
  Map<String, String>? cssBackgrounds;
  _CssRules? cssRules;
}

_LazyCacheEntry? _lazyCache;

/// Number of lazy archives actually opened; exposed for cache tests.
int lazyEpubArchiveOpenCount = 0;

void clearLazyEpubCache() {
  _lazyCache?.archive.close();
  _lazyCache = null;
}

_LazyCacheEntry _acquireLazyCache(File file, {String? cacheKey}) {
  final stat = file.statSync();
  if (stat.type == FileSystemEntityType.notFound) {
    clearLazyEpubCache();
    throw BookImportException('找不到这本书的源文件');
  }
  final key = cacheKey ?? file.absolute.path;
  final cached = _lazyCache;
  if (cached != null &&
      cached.key == key &&
      cached.length == stat.size &&
      cached.modifiedMillis == stat.modified.millisecondsSinceEpoch) {
    return cached;
  }
  clearLazyEpubCache();
  final archive = _LazyZipArchive.open(file.path);
  lazyEpubArchiveOpenCount++;
  final entry = _LazyCacheEntry(
    key: key,
    length: stat.size,
    modifiedMillis: stat.modified.millisecondsSinceEpoch,
    archive: archive,
  );
  _lazyCache = entry;
  return entry;
}

/// Fd twin of [_acquireLazyCache] for referenced books. The cache
/// key is the caller's stable book/source identity — never the fd
/// number, which the OS recycles — and the declared size is
/// revalidated on every read, so a replaced document reopens.
/// On a hit the passed descriptor is not duplicated (the caller
/// still closes its own); on a miss [_LazyZipArchive.openFd] dups
/// it and the cache owns that duplicate until eviction, an error,
/// or [clearLazyEpubCache] closes it.
_LazyCacheEntry _acquireLazyCacheFd(
  int fd, {
  required int size,
  required String cacheKey,
}) {
  final cached = _lazyCache;
  if (cached != null && cached.key == cacheKey && cached.length == size) {
    return cached;
  }
  clearLazyEpubCache();
  final archive = _LazyZipArchive.openFd(fd, size: size);
  lazyEpubArchiveOpenCount++;
  final entry = _LazyCacheEntry(
    key: cacheKey,
    length: size,
    modifiedMillis: 0,
    archive: archive,
  );
  _lazyCache = entry;
  return entry;
}

EpubLazyChapterContent _readLazyEpubChapter(
  _LazyCacheEntry cacheEntry, {
  required String locator,
  required String chapterTitle,
}) {
  final archive = cacheEntry.archive;
  try {
    final docText = archive.readText(locator);
    if (docText == null) throw BookImportException('找不到这一章的源文件');
    final doc = html_parser.parse(docText);
    final body = doc.body ?? doc.documentElement;
    if (body == null) throw BookImportException('这一章没有正文');
    pruneDeepDom(body);
    final assets = <int, Uint8List>{};
    final pathToRef = <String, _AssetRef>{};
    var assetBytesTotal = 0;
    _AssetRef? ensureAsset(String zipPath, {String? mimeHint}) {
      final key = archive.findKey(zipPath);
      if (key == null) return null;
      final existing = pathToRef[key];
      if (existing != null) return existing;
      final declared = archive.entrySize(key) ?? 0;
      if (assetBytesTotal + declared >
          EpubArchiveBudget.maxLazyChapterAssetBytes) {
        return null;
      }
      final data = archive.readBytes(key);
      if (data == null || data.isEmpty) return null;
      final mime = _imageMime(key, mimeHint, data);
      if (mime == null || !mime.startsWith('image/')) return null;
      final stored = mime == 'image/svg+xml' ? sanitiseSvgBytes(data) : data;
      if (stored.isEmpty) return null;
      assetBytesTotal += stored.length;
      final ref = (
        id: assets.length,
        mimeType: mime,
        aspectRatio: imageAspectRatioOf(stored),
      );
      assets[ref.id] = stored;
      pathToRef[key] = ref;
      return ref;
    }

    final digestToRef = <String, _AssetRef>{};
    _AssetRef? ensureBytesAsset(Uint8List data, String mimeType) {
      if (mimeType == 'image/svg+xml') data = sanitiseSvgBytes(data);
      if (data.isEmpty ||
          assetBytesTotal + data.length >
              EpubArchiveBudget.maxLazyChapterAssetBytes) {
        return null;
      }
      final digest = '$mimeType:${crypto.sha256.convert(data)}';
      final existing = digestToRef[digest];
      if (existing != null) return existing;
      assetBytesTotal += data.length;
      final ref = (
        id: assets.length,
        mimeType: mimeType,
        aspectRatio: imageAspectRatioOf(data),
      );
      assets[ref.id] = data;
      digestToRef[digest] = ref;
      return ref;
    }

    final blocks = <ContentBlock>[];
    final docDir = p.posix.dirname(locator);
    final cssPaths =
        archive.files.keys
            .where((path) => path.toLowerCase().endsWith('.css'))
            .toList()
          ..sort();
    final cssBackgrounds = cacheEntry.cssBackgrounds ??= _collectCssBackgrounds(
      cssPaths: cssPaths,
      readText: archive.readText,
      exists: archive.contains,
    );
    final cssRules = cacheEntry.cssRules ??= _CssRules.collect([
      for (final path in cssPaths)
        (
          archive.readText(path) ?? '',
          p.posix.dirname(path) == '.' ? '' : p.posix.dirname(path),
        ),
    ]);
    final chapterCss = cssRules.withExtra([
      for (final style in doc.querySelectorAll('style'))
        (style.text, docDir == '.' ? '' : docDir),
    ]);
    // 1.0.21: the lazy path has no OPF fixed-layout flag; the chapter's
    // own viewport/body-size declaration is the signal here.
    final fixedChapter = _chapterFixedPage(doc, body, chapterCss);
    final backgroundPath = _documentBackground(body, cssBackgrounds);
    if (backgroundPath != null) {
      final background = ensureAsset(backgroundPath);
      if (background != null) {
        blocks.add(
          ContentBlock.image(
            background.id,
            imageRole: 'background',
            imageMimeType: background.mimeType,
            fixedPage: fixedChapter,
          ),
        );
      }
    }
    // Embedded fonts for this chapter (register once per book in the
    // renderer; bytes ride the same per-chapter asset budget).
    final chapterFonts = <ParsedFont>[];
    final seenFaces = <String>{};
    for (final face in chapterCss.fontFaces) {
      final key = '${face.family}|${face.src}|${face.weight}|${face.italic}';
      if (!seenFaces.add(key)) continue;
      final lower = face.src.toLowerCase();
      if (lower.startsWith('http:') ||
          lower.startsWith('https:') ||
          lower.startsWith('//')) {
        continue;
      }
      Uint8List? data;
      var sourcePath = face.src;
      if (lower.startsWith('data:')) {
        final comma = face.src.indexOf(',');
        if (comma < 0) continue;
        try {
          data = base64Decode(
            face.src.substring(comma + 1).replaceAll(RegExp(r'\s'), ''),
          );
        } catch (error) {
          logMoliDegradation(
            'EPUB embedded font data URI undecodable (lazy)',
            error,
            level: 500,
          );
          continue;
        }
        sourcePath = '';
      } else {
        sourcePath = _resolveRelative(face.baseDir, face.src);
        if ((archive.entrySize(sourcePath) ?? 0) > 32 * 1024 * 1024) {
          continue;
        }
        data = archive.readBytes(sourcePath);
      }
      if (data == null || data.isEmpty || data.length > 32 * 1024 * 1024) {
        continue;
      }
      final asset = ensureBytesAsset(data, _fontMime(sourcePath, face.format));
      if (asset == null) continue;
      chapterFonts.add(
        ParsedFont(
          family: face.family,
          assetIndex: asset.id,
          locator: sourcePath.isEmpty ? null : sourcePath,
          weight: face.weight,
          italic: face.italic,
          format: _fontFormatOf(sourcePath, face.format),
        ),
      );
    }
    _walkBody(
      body,
      blocks,
      env: _WalkEnv(
        docDir: docDir == '.' ? '' : docDir,
        ensureAsset: ensureAsset,
        ensureBytesAsset: ensureBytesAsset,
        css: chapterCss,
      ),
      ctx: _Ctx(docDir: docDir == '.' ? '' : docDir, fixedPage: fixedChapter),
    );
    // The walker turns a lone <svg><image …/></svg> (the cover-page
    // pattern) into that raster image itself, so no fallback pass is
    // needed here any more.
    if (blocks.isEmpty) throw BookImportException('这一章没有可显示的正文');
    final firstHeadingIndex = blocks.indexWhere(
      (b) => b.type == BlockType.heading,
    );
    if (firstHeadingIndex >= 0 &&
        blocks.length > 1 &&
        chapterTitle.isNotEmpty &&
        _sameHeading(blocks[firstHeadingIndex].text, chapterTitle)) {
      blocks.removeAt(firstHeadingIndex);
    }
    _reconcileChapterArtwork(blocks);
    if (blocks.isEmpty) throw BookImportException('这一章没有可显示的正文');
    // Same rule as the eager path (1.0.22): role promotion to a
    // page plate is a fixed-layout decision; a reflowable
    // single-image chapter keeps its foreground image in flow,
    // marked whole-page, instead of painting it behind its text.
    if (fixedChapter) {
      _promoteSingleImagePage(blocks);
    } else {
      _markSingleImageFixedPage(blocks);
    }
    return EpubLazyChapterContent(
      blocks: blocks,
      assets: assets,
      fonts: chapterFonts,
    );
  } on BookImportException {
    // A failed read may leave the shared stream mid-entry; do not keep a
    // possibly poisoned archive cached for the next chapter.
    clearLazyEpubCache();
    rethrow;
  } on FileSystemException {
    clearLazyEpubCache();
    throw BookImportException(
      '原书文件无法读取，可能已被移动或授权已失效，请重新选择文件恢复',
      kind: BookImportFailureKind.unreadable,
    );
  } catch (error, stack) {
    logMoliDegradation(
      'EPUB lazy chapter parse failed',
      error,
      stackTrace: stack,
    );
    clearLazyEpubCache();
    throw BookImportException('这一章解析失败，文件可能已损坏');
  }
  // On success the archive stays in the single-slot cache (see above) and
  // is closed when another book is opened or the cache is cleared.
}

// ---------------------------------------------------------------------------
// Long-lived lazy-chapter worker isolate
//
// The single-slot cache above only helps within one isolate, but
// chapter reads used to run in a one-shot Isolate.run per chapter:
// every chapter of a lazily indexed book — referenced (fd) or
// app-storage copy — reopened the ZIP, rescanned the central
// directory and rebuilt the CSS maps from scratch. This worker is
// spawned once and kept: it owns the cache (and, for referenced
// books, the duplicated descriptor) across chapters, evicting and
// closing the previous book when a different one is opened.
//
// Fd lifecycle: the caller opens a fresh descriptor per chapter
// and closes it after the read, exactly as before. On a cache
// miss the worker dups that descriptor and keeps the duplicate;
// on a hit it does not dup at all. The duplicate is closed on
// eviction, on any read error (poisoned-stream guard in
// _readLazyEpubChapter), on clearLazyEpubWorkerCache, and before
// shutdownLazyEpubWorker kills the isolate (killing an isolate
// does not close process fds, so the clear must land first).
// ---------------------------------------------------------------------------

void _lazyWorkerMain(SendPort replyPort) {
  final inbox = ReceivePort();
  replyPort.send(inbox.sendPort);
  inbox.listen((message) {
    final request = message as List<Object?>;
    final kind = request[0] as String;
    final id = request[1] as int;
    try {
      if (kind == 'clear') {
        clearLazyEpubCache();
        replyPort.send(['ok', id, null, lazyEpubArchiveOpenCount]);
        return;
      }
      final cacheKey = request[2] as String;
      final filePath = request[3] as String?;
      final fd = request[4] as int?;
      final size = request[5] as int;
      final locator = request[6] as String;
      final chapterTitle = request[7] as String;
      final entry = fd != null
          ? _acquireLazyCacheFd(fd, size: size, cacheKey: cacheKey)
          : _acquireLazyCache(File(filePath!), cacheKey: cacheKey);
      final content = _readLazyEpubChapter(
        entry,
        locator: locator,
        chapterTitle: chapterTitle,
      );
      replyPort.send(['ok', id, content, lazyEpubArchiveOpenCount]);
    } on BookImportException catch (error) {
      replyPort.send([
        'error',
        id,
        error.message,
        error.kind.index,
        lazyEpubArchiveOpenCount,
      ]);
    } catch (error, stack) {
      logMoliDegradation(
        'EPUB lazy worker request failed',
        error,
        stackTrace: stack,
      );
      clearLazyEpubCache();
      replyPort.send([
        'error',
        id,
        '这一章解析失败，文件可能已损坏',
        BookImportFailureKind.parse.index,
        lazyEpubArchiveOpenCount,
      ]);
    }
  });
}

Isolate? _lazyWorkerIsolate;
SendPort? _lazyWorkerPort;
ReceivePort? _lazyWorkerReplies;
ReceivePort? _lazyWorkerExit;
Future<void>? _lazyWorkerStarting;
int _lazyWorkerNextId = 0;
final Map<int, Completer<Object?>> _lazyWorkerPending = {};

Future<void> _ensureLazyWorker() {
  if (_lazyWorkerPort != null) return Future.value();
  return _lazyWorkerStarting ??= () async {
    final replies = ReceivePort();
    final exit = ReceivePort();
    final ready = Completer<SendPort>();
    _lazyWorkerReplies = replies;
    _lazyWorkerExit = exit;
    replies.listen((message) {
      if (message is SendPort) {
        if (!ready.isCompleted) ready.complete(message);
        return;
      }
      final reply = message as List<Object?>;
      final id = reply[1] as int;
      final completer = _lazyWorkerPending.remove(id);
      if (completer == null || completer.isCompleted) return;
      if (reply[0] == 'ok') {
        lazyEpubArchiveOpenCount = reply[3] as int;
        completer.complete(reply[2]);
      } else {
        lazyEpubArchiveOpenCount = reply[4] as int;
        completer.completeError(
          BookImportException(
            reply[2] as String,
            kind: BookImportFailureKind.values[reply[3] as int],
          ),
        );
      }
    });
    exit.listen((_) {
      // Worker died (OOM kill, fatal error): fail every waiter
      // instead of hanging, and let the next read respawn it. Its
      // cached duplicate fd dies with the process-wide descriptor
      // table only if the whole process goes; an isolate exit
      // leaks that one dup, which is why errors clear the cache
      // eagerly instead of relying on isolate death.
      final pending = _lazyWorkerPending.values.toList();
      _lazyWorkerPending.clear();
      _lazyWorkerPort = null;
      _lazyWorkerIsolate = null;
      _lazyWorkerStarting = null;
      replies.close();
      exit.close();
      for (final completer in pending) {
        if (!completer.isCompleted) {
          completer.completeError(
            BookImportException(
              '这一章解析失败，文件可能已损坏',
              kind: BookImportFailureKind.parse,
            ),
          );
        }
      }
    });
    try {
      _lazyWorkerIsolate = await Isolate.spawn(
        _lazyWorkerMain,
        replies.sendPort,
        onExit: exit.sendPort,
        errorsAreFatal: false,
      );
      _lazyWorkerPort = await ready.future;
    } catch (error) {
      _lazyWorkerStarting = null;
      replies.close();
      exit.close();
      rethrow;
    }
  }();
}

Future<Object?> _lazyWorkerRequest(List<Object?> request) async {
  await _ensureLazyWorker();
  final id = _lazyWorkerNextId++;
  final completer = Completer<Object?>();
  _lazyWorkerPending[id] = completer;
  _lazyWorkerPort!.send([request[0], id, ...request.skip(1)]);
  return completer.future;
}

/// Reads one lazy chapter through the long-lived worker, reusing
/// the cached archive/CSS of the most recently read book instead
/// of reopening the ZIP per chapter. Exactly one of [filePath]
/// (app-storage copy) and [fd] (referenced document, with its
/// declared [size]) must be given. [cacheKey] is the caller's
/// stable book/source identity (e.g. `bookId|source`); it must
/// change when the underlying document changes.
Future<EpubLazyChapterContent> readLazyEpubChapterCached({
  String? filePath,
  int? fd,
  int size = 0,
  required String cacheKey,
  required String locator,
  required String chapterTitle,
}) async {
  assert((filePath == null) != (fd == null));
  final result = await _lazyWorkerRequest([
    'read',
    cacheKey,
    filePath,
    fd,
    size,
    locator,
    chapterTitle,
  ]);
  return result as EpubLazyChapterContent;
}

/// Evicts the worker's cached archive, closing its duplicated
/// descriptor. Call when the cached book is deleted or rebound so
/// a stale document is never served. No-op if the worker was
/// never started.
Future<void> clearLazyEpubWorkerCache() async {
  if (_lazyWorkerPort == null && _lazyWorkerStarting == null) return;
  await _lazyWorkerRequest(['clear']);
}

/// Clears the worker cache (closing the duplicated fd) and then
/// kills the worker isolate. For tests and app teardown.
Future<void> shutdownLazyEpubWorker() async {
  if (_lazyWorkerPort == null && _lazyWorkerStarting == null) return;
  try {
    await clearLazyEpubWorkerCache();
  } finally {
    _lazyWorkerIsolate?.kill(priority: Isolate.immediate);
    _lazyWorkerIsolate = null;
    _lazyWorkerPort = null;
    _lazyWorkerStarting = null;
    _lazyWorkerReplies?.close();
    _lazyWorkerExit?.close();
    _lazyWorkerReplies = null;
    _lazyWorkerExit = null;
  }
}
