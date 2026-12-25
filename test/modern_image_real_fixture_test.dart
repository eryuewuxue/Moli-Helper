import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:moli_reader/core/image_format_support.dart';

Uint8List _read(String name) =>
    File('test/fixtures/modern_images/$name').readAsBytesSync();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('real libheif AVIF bytes are sniffed and actually decoded', (
    tester,
  ) async {
    final bytes = _read('example.avif');
    expect(sniffModernImageFormat(bytes), ModernImageFormat.avif);
    expect(sniffModernImageMimeType(bytes), 'image/avif');
    final size = await tester.runAsync(() async {
      final codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      final image = frame.image;
      final size = (image.width, image.height);
      image.dispose();
      codec.dispose();
      return size;
    });
    expect(size, (800, 533));
  });

  testWidgets('real libheif HEIC bytes are sniffed and actually decoded', (
    tester,
  ) async {
    final bytes = _read('example.heic');
    expect(sniffModernImageFormat(bytes), ModernImageFormat.heic);
    expect(sniffModernImageMimeType(bytes), 'image/heic');
    final size = await tester.runAsync(() async {
      final codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      final image = frame.image;
      final size = (image.width, image.height);
      image.dispose();
      codec.dispose();
      return size;
    });
    expect(size, (1280, 854));
  });
}
