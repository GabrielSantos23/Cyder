// The artist's own wordmark and wide picture, and the moving cover of an album,
// as Apple Music shows them. They
// come from the public pages: iTunes search gives the artist, and the artist's
// page on music.apple.com carries the pictures. No key or account is needed.
import 'dart:convert';

import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

class AppleArtistArt {
  const AppleArtistArt({this.hero, this.heroVideo, this.heroColor, this.logo, this.darkLogo = false});

  final String? hero;

  /// List of the sizes of the video [hero] is the first picture of, for [appleVideoFile].
  final Uri? heroVideo;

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

/// What the page's header is drawn from.
Map<String, dynamic>? _header(String html) {
  final json = _pageData.firstMatch(html)?.group(1);
  if (json == null) return null;
  return jsonDecode(json)['data'][0]['data']['sections'][0]['items'][0] as Map<String, dynamic>;
}

@visibleForTesting
AppleArtistArt? parseAppleArtistPage(String html) {
  final header = _header(html);
  if (header == null) return null;
  Map<String, dynamic>? picture(String field) =>
      header[field]?['dictionary'] as Map<String, dynamic>?;

  final videos = picture('wideVideoArtwork');
  final video = (videos?['motionArtistWide16x9'] ?? videos?.values.first) as Map<String, dynamic>?;
  final address = video?['video'] as String?;
  // The video's own picture first, so it starts to move without a jump.
  final hero = video?['previewFrame'] as Map<String, dynamic>? ??
      picture('wideArtwork') ??
      picture('artwork');
  final logo = picture('artistLogo');
  return AppleArtistArt(
    hero: _url(hero, 2400, 'jpg'),
    heroVideo: address == null ? null : Uri.parse(address),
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

final Map<String, Future<Uri?>> _motionCache = {};

/// The square, silent video (MP4) Apple shows as the cover of the album [title],
/// or of an album with the [song] of that title. Null when it has none, which is
/// the case for most.
Future<Uri?> appleAlbumMotion(String title, String artist, {bool song = false}) {
  final name = _fold(title.replaceAll(_extra, '')), by = _fold(artist);
  if (name.isEmpty || by.isEmpty) return Future.value();
  final key = '$song $by $name';
  return _motionCache[key] ??= _loadMotion('$artist $title', name, by, song)
      .timeout(const Duration(seconds: 15))
      .then<Uri?>((uri) => uri, onError: (Object e) {
    debugPrint('apple album motion: $e');
    _motionCache.remove(key); // tried again next time
    return null;
  });
}

/// What only one of the shops may add to a name.
final _extra = RegExp(
  r'\s*[(\[](feat|ft|with)\b[^)\]]*[)\]]|\s+-\s+(single|ep)$',
  caseSensitive: false,
);

// shortcut: for a song any album with it will do, so the video can be of another
// edition than the one playing; match the album's name once tracks carry it.
Future<Uri?> _loadMotion(String term, String name, String by, bool song) async {
  final found = jsonDecode(await _get(Uri.https('itunes.apple.com', '/search', {
    'term': term,
    'entity': song ? 'song' : 'album',
    'limit': '10',
  }))) as Map<String, dynamic>;
  final albums = {
    for (final r in (found['results'] as List).cast<Map<String, dynamic>>())
      if (_fold('${r[song ? 'trackName' : 'collectionName']}'.replaceAll(_extra, '')) == name &&
          _fold('${r['artistName']}').startsWith(by))
        r['collectionId'],
  };
  for (final id in albums.take(3)) {
    final header = _header(await _get(Uri.https('music.apple.com', '/us/album/$id')));
    final motion = header?['videoArtwork']?['dictionary'] as Map<String, dynamic>?;
    final address = motion?.values.first['video'] as String?;
    if (address != null) return appleVideoFile(Uri.parse(address), 960);
  }
  return null;
}

/// Apple lists each size apart (HLS). Each is one plain MP4 file underneath, so
/// that file is used and nothing has to understand HLS: the lightest one of the
/// largest size up to [maxWidth].
Future<Uri?> appleVideoFile(Uri list, int maxWidth) async {
  Uri? best;
  var bestWidth = 0, bestRate = 0;
  final lines = const LineSplitter().convert(await _get(list));
  for (var i = 0; i + 1 < lines.length; i++) {
    final line = lines[i];
    // H.264 plays on every Windows; HEVC needs an extension from the Store.
    if (!line.startsWith('#EXT-X-STREAM-INF:') || !line.contains('"avc1')) continue;
    int read(String field) =>
        int.parse(RegExp('[:,]$field=(\\d+)').firstMatch(line)?.group(1) ?? '0');
    final width = read('RESOLUTION'), rate = read('BANDWIDTH');
    if (width > maxWidth) continue;
    if (width > bestWidth || (width == bestWidth && rate < bestRate)) {
      bestWidth = width;
      bestRate = rate;
      best = list.resolve(lines[i + 1]);
    }
  }
  if (best == null) return null;
  final file = RegExp(r'#EXT-X-MAP:URI="([^"]+)"').firstMatch(await _get(best))?.group(1);
  return file == null ? null : best.resolve(file);
}

/// Apple's videos start at 10 s on their own clock. Windows seeks to 0 to repeat
/// them and holds the picture for those 10 s, so the clock is moved to 0.
void startMotionAtZero(Uint8List mp4) {
  final data = ByteData.sublistView(mp4);
  int? start;
  // moof > traf > tfdt holds the time of each piece.
  void walk(int from, int end) {
    for (var at = from; at + 8 <= end;) {
      final size = data.getUint32(at);
      if (size < 8 || at + size > end) return;
      final kind = String.fromCharCodes(mp4, at + 4, at + 8);
      if (kind == 'moof' || kind == 'traf') walk(at + 8, at + size);
      if (kind == 'tfdt' && size >= (mp4[at + 8] == 0 ? 16 : 20)) {
        final long = mp4[at + 8] != 0;
        final time = long ? data.getUint64(at + 12) : data.getUint32(at + 12);
        final moved = time - (start ??= time);
        long ? data.setUint64(at + 12, moved) : data.setUint32(at + 12, moved);
      }
      at += size;
    }
  }

  walk(0, mp4.length);
}

const _accents = 'àáâãäåçèéêëìíîïñòóôõöøùúûüýÿ';
const _plain = 'aaaaaaceeeeiiiinoooooouuuuyy';

String _fold(String name) => name
    .toLowerCase()
    .split('')
    .map((c) => _accents.contains(c) ? _plain[_accents.indexOf(c)] : c)
    .join()
    .replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), '');
