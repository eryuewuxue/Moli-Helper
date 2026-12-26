import 'dart:convert';

import 'package:html/parser.dart' as html_parser;

/// In-memory image returned by the engine's guarded image HTTP fetch.
class LegadoImagePayload {
  const LegadoImagePayload(this.bytes, this.mimeType);

  final List<int> bytes;
  final String mimeType;
}

typedef LegadoImageFetcher = Future<LegadoImagePayload?> Function(
  Uri uri,
  Map<String, String> headers,
);

const int legadoMaxInlineImages = 20;
const int legadoMaxImageBytes = 5 * 1024 * 1024;
const int legadoMaxTotalImageBytes = 12 * 1024 * 1024;

/// Downloads the raster images used by an online chapter and replaces their
/// `src` with bounded base64 data URIs.
///
/// The existing offline/EPUB HTML importer already turns such data URIs into
/// real asset rows through `ensureBytesAsset`. Keeping this conversion here
/// means online chapters need no separate reader asset source. A failed, too
/// large, or unknown-type image is left exactly as it was, so it can never
/// fail the chapter or remove its original text.
///
/// [pageUrl] must be the final URL after redirects. Relative and protocol-
/// relative image addresses resolve against it. [baseHeaders] are the source
/// and per-request headers; credentials are only forwarded to the same origin,
/// while the cookie jar remains available to the fetcher for each image host.
Future<String> inlineLegadoChapterImages(
  String html, {
  required Uri pageUrl,
  Map<String, String> baseHeaders = const <String, String>{},
  required LegadoImageFetcher fetchImage,
  int maxImages = legadoMaxInlineImages,
  int maxImageBytes = legadoMaxImageBytes,
  int maxTotalBytes = legadoMaxTotalImageBytes,
}) async {
  if (html.isEmpty || !RegExp(r'<img\b', caseSensitive: false).hasMatch(html)) {
    return html;
  }
  final fragment = html_parser.parseFragment(html);
  final images = fragment.querySelectorAll('img');
  if (images.isEmpty) return html;

  final cached = <Uri, LegadoImagePayload?>{};
  var replaced = 0;
  var storedBytes = 0;

  for (final image in images) {
    if (replaced >= maxImages || storedBytes >= maxTotalBytes) break;
    final attributes = image.attributes;
    final initial = (attributes['src'] ?? '').trim();
    String raw = initial;
    // Common Chinese novel sites lazy-load an image behind a tiny placeholder
    // or an empty src. Prefer the real address only in that case.
    final isPlaceholder =
        initial.isEmpty ||
        initial.toLowerCase().startsWith('data:image/gif') ||
        initial.toLowerCase().startsWith('data:image/svg');
    if (isPlaceholder) {
      const lazyNames = <String>[
        'data-src',
        'data-original',
        'data-lazy-src',
        'data-url',
      ];
      for (final name in lazyNames) {
        final value = (attributes[name] ?? '').trim();
        if (value.isNotEmpty) {
          raw = value;
          break;
        }
      }
    }
    if (raw.isEmpty) continue;
    final lower = raw.toLowerCase();
    if (lower.startsWith('data:') ||
        lower.startsWith('blob:') ||
        lower.startsWith('javascript:')) {
      continue;
    }
    final Uri resolved;
    try {
      resolved = pageUrl.resolve(raw);
    } catch (_) {
      continue;
    }
    if (resolved.scheme != 'http' && resolved.scheme != 'https') continue;

    var payload = cached[resolved];
    if (!cached.containsKey(resolved)) {
      try {
        payload = await fetchImage(
          resolved,
          legadoImageRequestHeaders(resolved, pageUrl, baseHeaders),
        );
      } catch (_) {
        payload = null;
      }
      cached[resolved] = payload;
    }
    if (payload == null) continue;
    final mime = payload.mimeType.trim().toLowerCase();
    final size = payload.bytes.length;
    if (!mime.startsWith('image/') ||
        size == 0 ||
        size > maxImageBytes ||
        storedBytes + size > maxTotalBytes) {
      continue;
    }
    final encoded = base64Encode(payload.bytes);
    // The offline importer rejects an individual inline payload above this
    // length. Our byte limits normally keep us well below it.
    if (encoded.length > 16 * 1024 * 1024) continue;
    image.attributes['src'] = 'data:$mime;base64,$encoded';
    replaced++;
    storedBytes += size;
  }
  if (replaced == 0) return html;
  return fragment.outerHtml;
}

/// Headers used for one chapter image. The page itself is the Referer, matching
/// how a browser would request an embedded illustration. Never forward a
/// source's explicit credentials or entity headers to a different origin.
Map<String, String> legadoImageRequestHeaders(
  Uri imageUrl,
  Uri pageUrl,
  Map<String, String> baseHeaders,
) {
  final sameOrigin = _origin(imageUrl) == _origin(pageUrl);
  const entityHeaders = <String>{
    'host',
    'content-type',
    'content-length',
    'transfer-encoding',
    'content-encoding',
    'connection',
    'proxy-connection',
    'referer',
  };
  const credentialHeaders = <String>{
    'cookie',
    'authorization',
    'proxy-authorization',
  };
  final out = <String, String>{};
  baseHeaders.forEach((name, value) {
    final lower = name.trim().toLowerCase();
    if (lower.isEmpty || entityHeaders.contains(lower)) return;
    if (!sameOrigin && credentialHeaders.contains(lower)) return;
    out[name] = value;
  });
  out['Referer'] = pageUrl.toString();
  return out;
}

String _origin(Uri uri) =>
    '${uri.scheme.toLowerCase()}://${uri.host.toLowerCase()}:${uri.port}';
