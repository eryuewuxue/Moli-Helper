import 'dart:convert';

import 'package:archive/archive.dart';

import '../core/content_block.dart';

/// On-disk encoding for `chapters.blocks_json` (1.0.6 storage governance).
///
/// The column stays TEXT and no schema change is needed:
/// * legacy / small chapters keep the plain blocks JSON exactly as
///   before (`[{"t":"paragraph","x":"…"}]`), so every pre-1.0.6 row
///   reads back unchanged;
/// * larger chapters store `'\u0001z:' + base64(zlib(utf8(json)))`.
///   The marker can never collide with legacy JSON (which starts with
///   `[`) or with the empty string used by lazily indexed EPUB rows.
///
/// Why compress: a TXT book's blocks JSON in UTF-8 is *larger* than the
/// source file (JSON escaping + per-block overhead), so the database
/// grew by more than the imported file even though no original is
/// kept. Per-chapter zlib (level 3, the speed/ratio knee) + base64
/// brings the stored text well under the source size for real prose
/// while keeping chapter reads independent (one chapter decompresses
/// in well under a millisecond; see test/fix_1_0_6_storage_test.dart).
/// Compression only happens when it actually shrinks the stored
/// string, so incompressible chapters never grow.
///
/// Downgrade note: a pre-1.0.6 build opening this database will fail
/// to decode compressed chapters (the rows are intact, just in a
/// format it does not know). The schema version is unchanged, so this
/// is a one-way format upgrade for chapter text; progress, bookmarks
/// and highlights are unaffected.
const String compressedChapterPrefix = '\u0001z:';

/// Chapters whose JSON is shorter than this stay plain: zlib + base64
/// overhead would eat the saving, and plain rows keep tiny books
/// (and volume pages) byte-identical to the legacy format.
const int chapterCompressionMinJsonChars = 1024;

bool isCompressedStoredChapter(String stored) =>
    stored.startsWith(compressedChapterPrefix);

/// Encodes [blocks] into the stored `blocks_json` string.
String encodeStoredChapterBlocks(List<ContentBlock> blocks) =>
    compressStoredChapterJson(encodeBlocks(blocks));

/// Compresses an already-encoded blocks JSON string for storage.
/// Returns the input unchanged when it is small or does not shrink.
String compressStoredChapterJson(String json) {
  if (json.length < chapterCompressionMinJsonChars) return json;
  if (isCompressedStoredChapter(json)) return json;
  final jsonBytes = utf8.encode(json);
  final compressed = const ZLibEncoder().encode(jsonBytes, level: 3);
  final stored = '$compressedChapterPrefix${base64Encode(compressed)}';
  // Base64 costs +33%; only keep the compressed form when it is
  // genuinely smaller *in SQLite bytes*. Comparing against the JSON
  // character count instead would reject almost every Chinese
  // chapter: its JSON is ~3 UTF-8 bytes per character, while the
  // compressed ASCII form is 1 byte per character.
  return stored.length < jsonBytes.length ? stored : json;
}

/// Recovers the plain blocks JSON from a stored string (either form).
String storedChapterJson(String stored) {
  if (!isCompressedStoredChapter(stored)) return stored;
  final bytes = base64Decode(stored.substring(compressedChapterPrefix.length));
  return utf8.decode(const ZLibDecoder().decodeBytes(bytes));
}

/// Decodes a stored chapter string (either form) into blocks.
/// Empty stored strings (lazy EPUB rows) decode to no blocks.
List<ContentBlock> decodeStoredChapterBlocks(String stored) {
  if (stored.isEmpty) return const [];
  return decodeBlocks(storedChapterJson(stored));
}

/// Byte size the stored string occupies in SQLite (UTF-8). Used by
/// storage accounting / migration reports; the compressed form is
/// ASCII, so its char count already equals its byte count.
int storedChapterBytes(String stored) => isCompressedStoredChapter(stored)
    ? stored.length
    : utf8.encode(stored).length;
