import 'dart:convert';
import 'dart:io';

/// One stored cookie. Identity follows RFC 6265: (name, domain, path).
class _StoredCookie {
  _StoredCookie({
    required this.name,
    required this.value,
    required this.domain,
    required this.hostOnly,
    required this.path,
    required this.secure,
    required this.httpOnly,
    required this.expiresAt,
    required this.created,
  });

  final String name;
  final String value;
  final String domain;
  final bool hostOnly;
  final String path;
  final bool secure;
  final bool httpOnly;

  /// Null for a session cookie.
  DateTime? expiresAt;
  final int created;

  String get key => '$name\n$domain\n$path';
}

/// Small dependency-free RFC 6265-style cookie jar.
///
/// * Host-only cookies never match subdomains; `Domain` cookies match only the
///   domain itself or names on a label boundary (never `evil-example.com`).
/// * `Path`, `Secure`, `Max-Age` and `Expires` are enforced. `HttpOnly` is
///   parsed and kept (this is not a browser; Dart cannot be scripted by page
///   JavaScript).
/// * Public-suffix rejection beyond "Domain must contain a dot" is not
///   implemented; book sources share one jar, as before.
class SourceCookieJar {
  final List<_StoredCookie> _cookies = <_StoredCookie>[];
  int _nextCreated = 0;

  /// Persistence hook (Legado keeps login cookies across
  /// restarts): called with the serialized jar after changes.
  void Function(String json)? onChanged;

  void _notify() => onChanged?.call(serialize());

  String serialize() {
    final now = DateTime.now().toUtc();
    return jsonEncode([
      for (final c in _cookies)
        if (c.expiresAt == null || c.expiresAt!.isAfter(now))
          {
            'name': c.name,
            'value': c.value,
            'domain': c.domain,
            'hostOnly': c.hostOnly,
            'path': c.path,
            'secure': c.secure,
            'httpOnly': c.httpOnly,
            'expiresAt': c.expiresAt?.millisecondsSinceEpoch,
            'created': c.created,
          },
    ]);
  }

  void restore(String? json) {
    _cookies.clear();
    if (json == null || json.trim().isEmpty) return;
    try {
      final decoded = jsonDecode(json);
      if (decoded is! List) return;
      final now = DateTime.now().toUtc();
      for (final raw in decoded) {
        if (raw is! Map) continue;
        final expiresMs = raw['expiresAt'];
        final expiresAt = expiresMs is num
            ? DateTime.fromMillisecondsSinceEpoch(
                expiresMs.toInt(),
                isUtc: true,
              )
            : null;
        if (expiresAt != null && !expiresAt.isAfter(now)) continue;
        final created = raw['created'] is num
            ? (raw['created'] as num).toInt()
            : _nextCreated;
        if (created >= _nextCreated) _nextCreated = created + 1;
        _cookies.add(
          _StoredCookie(
            name: (raw['name'] ?? '').toString(),
            value: (raw['value'] ?? '').toString(),
            domain: (raw['domain'] ?? '').toString(),
            hostOnly: raw['hostOnly'] == true,
            path: (raw['path'] ?? '/').toString(),
            secure: raw['secure'] == true,
            httpOnly: raw['httpOnly'] == true,
            expiresAt: expiresAt,
            created: created,
          ),
        );
      }
    } catch (_) {
      _cookies.clear();
    }
  }

  /// Parses `Set-Cookie` header values received from [uri] and updates the jar.
  /// Expired cookies, foreign domains and invalid values are ignored.
  void store(Uri uri, List<String> setCookieHeaders) {
    _store(uri, setCookieHeaders);
    _notify();
  }

  void _store(Uri uri, List<String> setCookieHeaders) {
    if (setCookieHeaders.isEmpty) return;
    final now = DateTime.now().toUtc();
    final requestHost = _canonicalHost(uri.host);
    if (requestHost.isEmpty) return;
    final requestIsIp = _isIp(requestHost);
    final requestPath = uri.path.isEmpty ? '/' : uri.path;

    for (final raw in setCookieHeaders) {
      final parts = raw.split(';');
      final first = parts.first.trim();
      final eq = first.indexOf('=');
      if (eq <= 0) continue;
      final name = first.substring(0, eq).trim();
      final value = first.substring(eq + 1).trim();
      if (name.isEmpty) continue;

      String? domainAttribute;
      String? pathAttribute;
      bool secure = false;
      bool httpOnly = false;
      String? maxAgeAttribute;
      String? expiresAttribute;
      for (final part in parts.skip(1)) {
        final i = part.indexOf('=');
        final attrName = (i < 0 ? part : part.substring(0, i))
            .trim()
            .toLowerCase();
        final attrValue = i < 0 ? '' : _unquote(part.substring(i + 1).trim());
        switch (attrName) {
          case 'domain':
            domainAttribute = attrValue;
          case 'path':
            pathAttribute = attrValue;
          case 'secure':
            secure = true;
          case 'httponly':
            httpOnly = true;
          case 'max-age':
            maxAgeAttribute = attrValue;
          case 'expires':
            expiresAttribute = attrValue;
        }
      }

      // A Secure cookie must not be created by an insecure response.
      if (secure && uri.scheme.toLowerCase() != 'https') continue;

      var domain = requestHost;
      var hostOnly = true;
      if (domainAttribute != null) {
        var d = domainAttribute.toLowerCase();
        while (d.startsWith('.')) {
          d = d.substring(1);
        }
        if (d.isEmpty || d.endsWith('.')) continue;
        if (requestIsIp) {
          // For an IP literal only the exact host is acceptable; host-only.
          if (d != requestHost) continue;
        } else {
          // Reject single-label domains such as "com", and unrelated hosts.
          if (!d.contains('.') || !_domainMatches(requestHost, d)) continue;
          domain = d;
          hostOnly = false;
        }
      }

      final path = pathAttribute != null && pathAttribute.startsWith('/')
          ? pathAttribute
          : _defaultPath(requestPath);

      DateTime? expiresAt;
      var delete = false;
      final maxAge = maxAgeAttribute == null
          ? null
          : int.tryParse(maxAgeAttribute.trim());
      if (maxAge != null) {
        if (maxAge <= 0) {
          delete = true;
        } else {
          // Avoid DateTime overflow for absurd values; 400 days matches
          // contemporary browser caps and keeps "forever" cookies practical.
          expiresAt = now.add(
            Duration(seconds: maxAge > 34560000 ? 34560000 : maxAge),
          );
        }
      } else if (expiresAttribute != null) {
        try {
          final parsed = HttpDate.parse(expiresAttribute);
          if (!parsed.toUtc().isAfter(now)) {
            delete = true;
          } else {
            expiresAt = parsed.toUtc();
          }
        } catch (_) {
          // Invalid Expires is ignored, leaving a session cookie.
        }
      }

      final cookie = _StoredCookie(
        name: name,
        value: value,
        domain: domain,
        hostOnly: hostOnly,
        path: path,
        secure: secure,
        httpOnly: httpOnly,
        expiresAt: expiresAt,
        created: _nextCreated++,
      );
      _cookies.removeWhere((c) => c.key == cookie.key);
      if (!delete) _cookies.add(cookie);
    }
    _purgeExpired(now);
  }

  /// Cookie header value for a request to [uri], or an empty string.
  String headerFor(Uri uri) {
    final now = DateTime.now().toUtc();
    _purgeExpired(now);
    final host = _canonicalHost(uri.host);
    final isSecure = uri.scheme.toLowerCase() == 'https';
    final requestPath = uri.path.isEmpty ? '/' : uri.path;
    final matched = <_StoredCookie>[];
    for (final c in _cookies) {
      if (c.secure && !isSecure) continue;
      if (c.hostOnly) {
        if (host != c.domain) continue;
      } else if (!_domainMatches(host, c.domain)) {
        continue;
      }
      if (!_pathMatches(requestPath, c.path)) continue;
      matched.add(c);
    }
    matched.sort((a, b) {
      final byPath = b.path.length.compareTo(a.path.length);
      return byPath != 0 ? byPath : a.created.compareTo(b.created);
    });
    return matched.map((c) => '${c.name}=${c.value}').join('; ');
  }

  /// Stores cookies set from source JS (`cookie.setCookie(url, s)`).
  ///
  /// [cookieString] may be a single `name=value`, several pairs
  /// (`a=1; b=2`, as Legado sources pass), or a full Set-Cookie
  /// value with attributes (`a=1; Path=/; Max-Age=3600`). Pairs
  /// whose name is a known attribute belong to the preceding
  /// cookie; other `name=value` pairs start a new cookie. Domain
  /// scoping follows [store]: cookies are bound to [uri]'s host
  /// unless a valid `Domain` attribute says otherwise. Legado's
  /// `cookie.setCookie(url, value)` has no implicit request path, so a
  /// cookie without a `Path` attribute belongs to the whole origin
  /// (`/`), rather than inheriting the URL's directory as an HTTP
  /// `Set-Cookie` would. HTTP response cookies still use the RFC
  /// directory default in [store].
  void storeFromJs(Uri uri, String cookieString) {
    final s = cookieString.trim();
    if (s.isEmpty) return;
    const attributeNames = <String>{
      'domain',
      'path',
      'secure',
      'httponly',
      'max-age',
      'expires',
      'samesite',
    };
    final headers = <String>[];
    for (final rawPart in s.split(';')) {
      final part = rawPart.trim();
      if (part.isEmpty) continue;
      final eq = part.indexOf('=');
      final name = (eq < 0 ? part : part.substring(0, eq)).trim().toLowerCase();
      if (headers.isNotEmpty && attributeNames.contains(name)) {
        headers[headers.length - 1] = '${headers.last}; $part';
      } else if (eq > 0) {
        headers.add(part);
      }
    }
    final jsHeaders = [
      for (final header in headers)
        if (RegExp(r'(^|;\s*)path\s*=', caseSensitive: false).hasMatch(header))
          header
        else
          '$header; Path=/',
    ];
    store(uri, jsHeaders);
  }

  /// Cookie string for source JS (`cookie.getCookie(url)`): the
  /// same value that would be sent as the Cookie header.
  String cookieForJs(Uri uri) => headerFor(uri);

  /// Drops every cookie that would be sent to [uri]
  /// (`cookie.removeCookie(url)`).
  void removeFor(Uri uri) {
    final host = _canonicalHost(uri.host);
    _cookies.removeWhere(
      (c) => c.hostOnly ? host == c.domain : _domainMatches(host, c.domain),
    );
    _notify();
  }

  void clear() {
    _cookies.clear();
    _nextCreated = 0;
  }

  int get length {
    _purgeExpired(DateTime.now().toUtc());
    return _cookies.length;
  }

  void _purgeExpired(DateTime now) {
    _cookies.removeWhere(
      (c) => c.expiresAt != null && !c.expiresAt!.isAfter(now),
    );
  }

  static String _unquote(String value) {
    if (value.length >= 2 && value.startsWith('"') && value.endsWith('"')) {
      return value.substring(1, value.length - 1);
    }
    return value;
  }

  static String _canonicalHost(String host) {
    var h = host.toLowerCase();
    while (h.endsWith('.')) {
      h = h.substring(0, h.length - 1);
    }
    return h;
  }

  static bool _isIp(String host) => InternetAddress.tryParse(host) != null;

  /// True when [host] equals [domain] or is a subdomain on a dot boundary.
  static bool _domainMatches(String host, String domain) {
    if (domain.isEmpty) return false;
    return host == domain || host.endsWith('.$domain');
  }

  static String _defaultPath(String requestPath) {
    if (!requestPath.startsWith('/') || requestPath == '/') return '/';
    final last = requestPath.lastIndexOf('/');
    if (last <= 0) return '/';
    return requestPath.substring(0, last);
  }

  static bool _pathMatches(String requestPath, String cookiePath) {
    if (requestPath == cookiePath) return true;
    if (!requestPath.startsWith(cookiePath)) return false;
    return cookiePath.endsWith('/') ||
        requestPath.codeUnitAt(cookiePath.length) == 0x2f;
  }
}
