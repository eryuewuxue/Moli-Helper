import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import '../../data/library_repository.dart';

/// 书籍封面字节：重读库取最新 coverAssetId（入架前旧快照可能为空），
/// 落库字节优先。无封面返回 null（调用方用生成图/系统默认图兜底）。
Future<Uint8List?> loadBookCoverBytes(
  LibraryRepository repository,
  Book book,
) async {
  try {
    final fresh = await repository.getBook(book.id);
    final assetId = fresh?.coverAssetId ?? book.coverAssetId;
    if (assetId == null) return null;
    final bytes = (await repository.getAssetBytesForIds([assetId]))[assetId];
    return bytes != null && bytes.isNotEmpty ? bytes : null;
  } catch (_) {
    return null;
  }
}

/// 封面地址兜底下载（扩展章节封面）：带请求头、限时限量，
/// 失败返回 null 不阻断播放。
Future<Uint8List?> downloadCoverBytes(
  String? url, {
  Map<String, String> headers = const {},
}) async {
  final uri = Uri.tryParse(url?.trim() ?? '');
  if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
    return null;
  }
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
  try {
    final request = await client.getUrl(uri);
    headers.forEach(request.headers.set);
    final response = await request.close().timeout(const Duration(seconds: 10));
    if (response.statusCode < 200 || response.statusCode >= 300) return null;
    final chunks = <int>[];
    await for (final chunk in response) {
      chunks.addAll(chunk);
      if (chunks.length > 4 * 1024 * 1024) return null;
    }
    return chunks.isEmpty ? null : Uint8List.fromList(chunks);
  } catch (_) {
    return null;
  } finally {
    client.close(force: true);
  }
}

/// 岛/通知 artwork 字节：原图过大时解码缩到 512 宽 PNG，
/// 避免 MethodChannel/Intent 传输超限；小图原样传。
Future<Uint8List?> artworkBytes(Uint8List? bytes) async {
  if (bytes == null || bytes.isEmpty) return null;
  if (bytes.length <= 700 * 1024) return bytes;
  try {
    final codec = await ui.instantiateImageCodec(bytes, targetWidth: 512);
    final frame = await codec.getNextFrame();
    final data = await frame.image.toByteData(format: ui.ImageByteFormat.png);
    frame.image.dispose();
    codec.dispose();
    return data?.buffer.asUint8List() ?? bytes;
  } catch (_) {
    return null;
  }
}
