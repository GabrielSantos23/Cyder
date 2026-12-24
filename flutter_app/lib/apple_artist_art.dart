// The artist's own wordmark and wide picture, as Apple Music shows them. They
// come from the public pages: iTunes search gives the artist, and the artist's
// page on music.apple.com carries the pictures. No key or account is needed.
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

class AppleArtistArt {
  const AppleArtistArt({this.hero, this.heroColor, this.logo, this.darkLogo = false});

  final String? hero;

  /// Main colour of [hero], `0xRRGGBB`.
  final int? heroColor;

  /// The name as the artist writes it, on a transparent background.
  final String? logo;

  /// The wordmark is too dark to be read over the picture as it is.
  final bool darkLogo;
}

@visibleForTesting
http.Client? debugAppleArtHttp;

final http.Client _http = http.Client();
final Map<String, Future<AppleArtistArt?>> _cache = {};

/// Null when Apple has no artist with this very name, or can't be reached.
Future<AppleArtistArt?> appleArtistArt(String name) {
  final key = _fold(name);
  if (key.isEmpty) return Future.value();
  return _cache[key] ??= _load(name, key)
      .timeout(const Duration(seconds: 6))
      .then<AppleArtistArt?>((art) => art, onError: (Object e) {
    debugPrint('apple artist art: $e');
    _cache.remove(key); // tried again next time
    return null;
  });
}

// shortcut: two artists with the same name share the first result; match by
// album titles if a wrong picture shows up.
Future<AppleArtistArt?> _load(String name, String key) async {
  final found = jsonDecode(await _get(Uri.https('itunes.apple.com', '/search', {
    'term': name,
    'entity': 'musicArtist',
    'limit': '5',
  }))) as Map<String, dynamic>;
  for (final r in (found['results'] as List).cast<Map<String, dynamic>>()) {
    if (_fold('${r['artistName']}') != key) continue;
    return parseAppleArtistPage(
      await _get(Uri.https('music.apple.com', '/us/artist/${r['artistId']}')),
    );
  }
  return null;
}

Future<String> _get(Uri uri) async {
  final r = await (debugAppleArtHttp ?? _http).get(uri, headers: const {
    // The page is made for browsers.
    'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
        '(KHTML, like Gecko) Chrome/140.0 Safari/537.36',
  });
  if (r.statusCode != 200) throw http.ClientException('HTTP ${r.statusCode}', uri);
  return utf8.decode(r.bodyBytes);
}

final _pageData = RegExp(
  r'<script[^>]*id="serialized-server-data"[^>]*>(.*?)</script>',
  dotAll: true,
);

@visibleForTesting
AppleArtistArt? parseAppleArtistPage(String html) {
  final json = _pageData.firstMatch(html)?.group(1);
  if (json == null) return null;
  final dynamic header =
      jsonDecode(json)['data'][0]['data']['sections'][0]['items'][0];
  Map<String, dynamic>? picture(String field) =>
      header[field]?['dictionary'] as Map<String, dynamic>?;

  final video = picture('wideVideoArtwork')?.values.first as Map<String, dynamic>?;
  final hero = picture('wideArtwork') ??
      video?['previewFrame'] as Map<String, dynamic>? ??
      picture('artwork');
  final logo = picture('artistLogo');
  return AppleArtistArt(
    hero: _url(hero, 2400, 'jpg'),
    heroColor: _rgb(hero),
    logo: _url(logo, 1000, 'png'),
    darkLogo: _isDark(_rgb(logo)),
  );
}

/// Apple's addresses are templates: `…/{w}x{h}{c}.{f}`; `bb` fits without cropping.
String? _url(Map<String, dynamic>? picture, int side, String format) =>
    (picture?['url'] as String?)
        ?.replaceAll('{w}', '$side')
        .replaceAll('{h}', '$side')
        .replaceAll('{c}', 'bb')
        .replaceAll('{f}', format);

/// Apple's `bgColor`: the main colour, which in a wordmark is that of the letters.
int? _rgb(Map<String, dynamic>? picture) =>
    int.tryParse(picture?['bgColor'] as String? ?? '', radix: 16);

bool _isDark(int? rgb) {
  if (rgb == null) return false;
  return 0.299 * (rgb >> 16 & 255) + 0.587 * (rgb >> 8 & 255) + 0.114 * (rgb & 255) < 90;
}

const _accents = 'àáâãäåçèéêëìíîïñòóôõöøùúûüýÿ';
const _plain = 'aaaaaaceeeeiiiinoooooouuuuyy';

String _fold(String name) => name
    .toLowerCase()
    .split('')
    .map((c) => _accents.contains(c) ? _plain[_accents.indexOf(c)] : c)
    .join()
    .replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), '');
