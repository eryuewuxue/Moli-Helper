// Diagnostic importer for real books the user points to.
//
//   dart run tool/probe_samples.dart <epub/txt> [more files...]
//
// Read-only: it prints structural statistics and never writes book contents.
import 'dart:io';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:moli_reader/core/content_block.dart';
import 'package:moli_reader/import/epub_parser.dart';
import 'package:moli_reader/import/parsed_book.dart';
import 'package:moli_reader/import/txt_parser.dart';

void main(List<String> args) {
  for (final path in args) {
    final file = File(path);
    if (!file.existsSync()) {
      stdout.writeln('MISSING $path');
      continue;
    }
    final sw = Stopwatch()..start();
    final bytes = file.readAsBytesSync();
    final hash = sha256.convert(bytes).toString();
    try {
      final parsed = path.toLowerCase().endsWith('.epub')
          ? EpubParser.parse(
              bytes: Uint8List.fromList(bytes),
              fileName: path.split(Platform.pathSeparator).last,
              fileHash: hash,
            )
          : TxtParser.parse(
              bytes: Uint8List.fromList(bytes),
              fileName: path.split(Platform.pathSeparator).last,
              fileHash: hash,
            );
      final blocks = parsed.chapters.expand((c) => c.blocks).toList();
      final images = blocks.where((b) => b.type == BlockType.image).length;
      final assetsMb =
          parsed.assets.fold<int>(0, (s, a) => s + a.bytes.length) / 1048576;
      stdout.writeln(jsonEncode({
        'file': path.split(Platform.pathSeparator).last,
        'ok': true,
        'format': parsed.format,
        'title': parsed.title,
        'author': parsed.author,
        'chapters': parsed.chapters.length,
        'blocks': blocks.length,
        'chars': parsed.totalWords,
        'images': images,
        'assets': parsed.assets.length,
        'assetsMB': double.parse(assetsMb.toStringAsFixed(1)),
        'coverAssetIndex': parsed.coverAssetIndex,
        'firstTitles': parsed.chapters.take(5).map((c) => c.title).toList(),
        'lastTitles': parsed.chapters.reversed.take(3).map((c) => c.title).toList(),
        'firstBlocks': parsed.chapters.first.blocks.take(4).map((b) => b.type.name).toList(),
        'ms': sw.elapsedMilliseconds,
      }));
    } on BookImportException catch (e) {
      stdout.writeln(jsonEncode({
        'file': path.split(Platform.pathSeparator).last,
        'ok': false,
        'error': e.message,
        'ms': sw.elapsedMilliseconds,
      }));
    } catch (e, st) {
      stdout.writeln(jsonEncode({
        'file': path.split(Platform.pathSeparator).last,
        'ok': false,
        'error': '$e',
        'where': st.toString().split('\n').take(8).toList(),
        'ms': sw.elapsedMilliseconds,
      }));
    }
  }
}
