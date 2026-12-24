// Client-First multi-provider lyrics engine (Variant A autonomy).
//
// Runs directly on native devices (Android, Windows, Linux, macOS) with zero
// dependency on the Waveform server:
//   - Stage 1 (parallel, until no source still running could win): Better Lyrics
//     (with QQ Music and KuGou), Unison, BiniLyrics, Spotify (in Spotify mode),
//     LRCLIB, Musixmatch keyless, NetEase, YouTube Music MPLY
//   - Stage 2 (when Stage 1 lacks a strong synced match or `alt > 0`): Genius
//   - The order, and which sources are on, come from `lyric_sources.dart`
//   - 7-day persistent on-disk LRU cache (`poly_lyrics_cache_v1.json`, 256 entries)
//   - Short-lived in-memory ranked candidate pool so `alt` cycling (`0 -> 1 -> 2`)
//     switches between distinct providers cleanly without redundant requests
import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data' show BytesBuilder;

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import 'client_catalog_utils.dart';
import 'lyric_hit.dart'
    show
        LyricsData,
        LyricLine,
        alignLyrics,
        formatLyricsProvider,
        lyricsTrackKey,
        mergeNearbyLyricsLines,
        parseLrcContent;
import 'lyric_sources.dart';
import 'spotify_mode.dart' show spotifyActive;
import 'src/rust/api/core.dart' show Track;
import 'src/rust/api/spotify.dart' show spotifyIsrc, spotifyLyrics, spotifyMatch;
import 'word_lyrics.dart';

const String _kLrclibUa = 'Waveform/1.4';
const String _kDiskCacheFileName = 'poly_lyrics_cache_v1.json';
const int _kDiskCacheVersion = 3;
const int _kDiskCacheMaxEntries = 256;
const int _kDiskHitTtlMs = 7 * 24 * 60 * 60 * 1000;
const int _kPoolCacheMaxTracks = 32;
const int _kPoolCacheTtlMs = 10 * 60 * 1000;
const int _kMxmTokenTtlMs = 30 * 60 * 1000;
const int _kMxmBreakerTtlMs = 15 * 60 * 1000;

/// Optional HTTP client override for deterministic unit tests.
@visibleForTesting
http.Client? debugClientLyricsHttp;

/// Disables reading/writing the persistent on-disk cache in unit tests.
@visibleForTesting
bool debugDisableClientLyricsDiskCache = false;

/// Optional candidate-provider override for deterministic provider-switching tests.
@visibleForTesting
Future<List<(LyricsData, String)>?> Function(Track t, {required bool stage2})?
    debugClientLyricsCandidatesOverride;

final http.Client _sharedLyricsHttp = http.Client();
http.Client get _http => debugClientLyricsHttp ?? _sharedLyricsHttp;

// ───────────────────────── Musixmatch token cache & circuit breaker

String? _mxmToken;
int _mxmTokenExpMs = 0;
int _mxmBlockedUntilMs = 0;
Future<String?>? _mxmTokenInFlight;

// ───────────────────────── Ranked candidate pool cache (for fast `alt` cycling)

class _LyricsCandidate {
  const _LyricsCandidate({
    required this.provider,
    required this.data,
    required this.score,
    this.wordKind = LyricKind.syllable,
  });

  final String provider;
  final LyricsData data;
  final double score;

  /// What the source calls its finest timing.
  final LyricKind wordKind;

  bool get isSynced => data.synced.isNotEmpty;
  LyricKind get kind => !isSynced
      ? LyricKind.plain
      : hasWordTiming(data.synced)
          ? wordKind
          : LyricKind.line;
  String get label => formatLyricsProvider(data.provider ?? provider) ?? provider;
}

class _PoolCacheEntry {
  const _PoolCacheEntry(this.candidates, this.hasStage2, this.storedAtMs);
  final List<_LyricsCandidate> candidates;
  final bool hasStage2;
  final int storedAtMs;
}

final LinkedHashMap<String, _PoolCacheEntry> _candidatePoolCache =
    LinkedHashMap<String, _PoolCacheEntry>();

// ───────────────────────── Persistent disk cache

class _DiskLyricsEntry {
  const _DiskLyricsEntry(this.data, this.storedAtMs);
  final LyricsData data;
  final int storedAtMs;
}

final LinkedHashMap<String, _DiskLyricsEntry> _diskCache =
    LinkedHashMap<String, _DiskLyricsEntry>();
bool _diskLoaded = false;
Future<void>? _diskLoadFuture;
Timer? _diskFlushTimer;
Future<void> _diskFlushChain = Future<void>.value();
int _diskFlushSeq = 0;

@visibleForTesting
void clearClientLyricsResolverState() {
  _mxmToken = null;
  _mxmTokenExpMs = 0;
  _mxmBlockedUntilMs = 0;
  _mxmTokenInFlight = null;
  _candidatePoolCache.clear();
  _diskCache.clear();
  _diskLoaded = false;
  _diskLoadFuture = null;
  _diskFlushTimer?.cancel();
  _diskFlushTimer = null;
  debugClientLyricsCandidatesOverride = null;
}

int _sourcesGeneration = 0;

/// Forgets every stored result, as after a change of the sources' order.
Future<void> forgetResolvedLyrics() async {
  _sourcesGeneration++;
  _candidatePoolCache.clear();
  await _ensureDiskCacheLoaded();
  _diskCache.clear();
  _scheduleDiskFlush();
}

/// Returns the number of unique providers/variants currently cached in the warm
/// full (Stage 1 + Stage 2) candidate pool for [t], or `null` if not built yet.
int? peekClientLyricsPoolCount(Track t) {
  final trackKey = lyricsTrackKey(t);
  final pooled = _candidatePoolCache[trackKey];
  if (pooled == null || !pooled.hasStage2) return null;
  final now = DateTime.now().millisecondsSinceEpoch;
  if (now - pooled.storedAtMs > _kPoolCacheTtlMs) {
    _candidatePoolCache.remove(trackKey);
    return null;
  }
  return pooled.candidates.length;
}

/// True when [t] has a fresh full (Stage 1 + Stage 2) candidate pool in RAM.
bool isClientLyricsPoolWarm(Track t) => peekClientLyricsPoolCount(t) != null;

Future<File?> _diskCacheFile() async {
  if (debugDisableClientLyricsDiskCache) return null;
  try {
    final dir = await getApplicationSupportDirectory();
    return File('${dir.path}${Platform.pathSeparator}$_kDiskCacheFileName');
  } catch (_) {
    return null;
  }
}

Map<String, dynamic> _serializeLyrics(LyricsData d) => {
      'plain': d.plain,
      'synced': [
        for (final l in d.synced) lyricLineToJson(l),
      ],
      'instrumental': d.instrumental,
      if (d.duration != null) 'duration': d.duration,
      if (d.provider != null) 'provider': d.provider,
      'speed_scaled': d.speedScaled,
      'aligned': d.aligned,
    };

Future<void> _ensureDiskCacheLoaded() {
  if (_diskLoaded || debugDisableClientLyricsDiskCache) {
    _diskLoaded = true;
    return Future<void>.value();
  }
  return _diskLoadFuture ??= () async {
    try {
      final file = await _diskCacheFile();
      if (file == null || !await file.exists()) return;
      final raw = await file.readAsString();
      final decoded = jsonDecode(raw);
      if (decoded is! Map || decoded['v'] != _kDiskCacheVersion) return;
      final entries = decoded['entries'];
      if (entries is! Map) return;
      final now = DateTime.now().millisecondsSinceEpoch;
      for (final e in entries.entries) {
        final key = '${e.key}';
        final val = e.value;
        if (key.isEmpty || val is! Map) continue;
        final ts = (val['ts'] as num?)?.toInt() ?? 0;
        if (now - ts > _kDiskHitTtlMs) continue;
        final payload = val['data'];
        if (payload is! Map) continue;
        final parsed = LyricsData.fromJson(Map<String, dynamic>.from(payload));
        if (parsed.isNotEmpty) {
          _diskCache[key] = _DiskLyricsEntry(parsed, ts);
        }
      }
      while (_diskCache.length > _kDiskCacheMaxEntries) {
        _diskCache.remove(_diskCache.keys.first);
      }
    } catch (_) {
      // Corrupt or unreadable cache file: start fresh silently.
    } finally {
      _diskLoaded = true;
      _diskLoadFuture = null;
    }
  }();
}

void _scheduleDiskFlush() {
  if (debugDisableClientLyricsDiskCache) return;
  _diskFlushTimer?.cancel();
  _diskFlushTimer = Timer(const Duration(milliseconds: 800), () {
    _diskFlushTimer = null;
    final map = <String, dynamic>{
      'v': _kDiskCacheVersion,
      'entries': {
        for (final e in _diskCache.entries)
          e.key: {
            'ts': e.value.storedAtMs,
            'data': _serializeLyrics(e.value.data),
          },
      },
    };
    final encoded = jsonEncode(map);
    _diskFlushChain = _diskFlushChain.then((_) async {
      try {
        final file = await _diskCacheFile();
        if (file == null) return;
        await file.parent.create(recursive: true);
        final tmp = File('${file.path}.${_diskFlushSeq++}.tmp');
        try {
          await tmp.writeAsString(encoded, flush: true);
          if (await file.exists()) {
            await file.delete();
          }
          await tmp.rename(file.path);
        } catch (_) {
          try {
            if (await tmp.exists()) await tmp.delete();
          } catch (_) {}
        }
      } catch (_) {}
    });
  });
}

Future<LyricsData?> _readDiskLyrics(String key) async {
  await _ensureDiskCacheLoaded();
  final entry = _diskCache[key];
  if (entry == null) return null;
  final now = DateTime.now().millisecondsSinceEpoch;
  if (now - entry.storedAtMs > _kDiskHitTtlMs) {
    _diskCache.remove(key);
    return null;
  }
  // Promote MRU.
  _diskCache.remove(key);
  _diskCache[key] = entry;
  return entry.data;
}

Future<void> _writeDiskLyrics(String key, LyricsData data) async {
  if (debugDisableClientLyricsDiskCache || data.isEmpty) return;
  // Always hydrate existing disk entries first so a `refresh: true` first call
  // never overwrites the 7-day cache with a single entry.
  await _ensureDiskCacheLoaded();
  _diskCache.remove(key);
  while (_diskCache.length >= _kDiskCacheMaxEntries) {
    _diskCache.remove(_diskCache.keys.first);
  }
  _diskCache[key] = _DiskLyricsEntry(
    data,
    DateTime.now().millisecondsSinceEpoch,
  );
  _scheduleDiskFlush();
}

// ───────────────────────── Candidate scoring helpers

double _durationAlignmentBonus(
  double targetDur,
  double? candDur,
  CatalogSpeedHint speed,
) {
  if (targetDur <= 0 || candDur == null || candDur <= 0) return 0.0;
  final ratio = targetDur / candDur;
  if (speed == CatalogSpeedHint.spedUp && ratio >= 0.48 && ratio <= 0.97) {
    return 0.14;
  }
  if (speed == CatalogSpeedHint.slowed && ratio >= 1.03 && ratio <= 2.10) {
    return 0.14;
  }
  final diff = (targetDur - candDur).abs();
  if (diff <= 3.0) return 0.22;
  if (diff <= 8.0) return 0.14;
  // MV / SoundCloud outro tail (`targetDur > candDur && diff <= 40s`) is valid.
  if (targetDur > candDur && (targetDur - candDur) <= 40.0 && speed != CatalogSpeedHint.slowed) {
    return 0.0;
  }
  if (diff <= 20.0) return -0.10;
  if (diff <= 45.0) return -0.25;
  return -0.50;
}

double? _scoreLyricsMetadata({
  required CleanedTrackQuery q,
  required String candTitle,
  required String candArtist,
  required double targetDur,
  required double? candDur,
  required bool hasSynced,
  required bool isInstrumental,
}) {
  final cleanCand = cleanLyricPart(candTitle);
  final coreCand = cleanCoreTitle(candTitle);
  final coreTarget = cleanCoreTitle(q.track);
  final t1 = crossScriptSim(cleanCand, q.track);
  final t2 = crossScriptSim(coreCand, coreTarget) * 0.96;
  final titleSim = math.max(t1, t2);
  if (titleSim < 0.62) return null;

  var artistSim = 0.0;
  if (q.artist.isNotEmpty) {
    artistSim = scoreArtistMatch(q, candArtist);
    if (!artistPassesGate(q, artistSim, candArtist)) {
      return null;
    }
  }

  final structPen = structuralPenalty(q.structural, candTitle);
  if (structPen == null || structPen >= 0.60) return null;

  final durBonus = _durationAlignmentBonus(targetDur, candDur, q.speed);
  var score = titleSim * 0.65 + artistSim * 0.35 - structPen + durBonus;
  if (hasSynced) {
    score += 0.35;
  } else if (isInstrumental) {
    score += 0.25;
  }
  return score;
}

String _lyricsContentFingerprint(LyricsData d) {
  if (d.instrumental) return 'instrumental';
  final src = d.synced.isNotEmpty
      ? d.synced.take(6).map((l) => l.text).join(' ')
      : d.plain.split('\n').take(6).join(' ');
  final norm = normName(src);
  return norm.length > 96 ? norm.substring(0, 96) : norm;
}

// ───────────────────────── Spotify mode: the song's id there, its ISRC and lyrics

const Duration _kSpotifyTimeout = Duration(seconds: 6);

Future<String?> _spotifyIdOf(Track t) async {
  if (!spotifyActive.value) return null;
  try {
    return await spotifyMatch(source: t.source, id: t.id).timeout(_kSpotifyTimeout);
  } catch (e) {
    debugPrint('spotify lyrics match: $e');
    return null;
  }
}

Future<List<_LyricsCandidate>> _fetchSpotifyCandidate(Track t, Future<String?> spotifyId) async {
  final id = await spotifyId;
  if (id == null) return const [];
  try {
    final found = await spotifyLyrics(id: id).timeout(_kSpotifyTimeout);
    final data = LyricsData.fromSongLyrics(
      found,
      duration: t.durationSec > 0 ? t.durationSec : null,
      provider: 'spotify',
    );
    // Made for this very recording, so above any search by name.
    return [if (data.isNotEmpty) _LyricsCandidate(provider: 'spotify', data: data, score: 1.8)];
  } catch (e) {
    debugPrint('spotify lyrics: $e');
    return const [];
  }
}

// ───────────────────────── BiniLyrics (Apple Music's TTML, by syllable or line)

Future<List<Map<dynamic, dynamic>>> _biniHits(Map<String, String> query) async {
  final resp = await _http.get(
    Uri.https('lyrics-api.binimum.org', '/', query),
    headers: const {'User-Agent': kCatalogDesktopUa},
  ).timeout(const Duration(seconds: 5));
  if (resp.statusCode != 200) return const [];
  final body = jsonDecode(utf8.decode(resp.bodyBytes));
  final hits = body is Map ? body['results'] : null;
  return hits is List ? hits.whereType<Map<dynamic, dynamic>>().toList() : const [];
}

/// By the recording's ISRC, or by name, with the length matching within 2 s.
Future<List<_LyricsCandidate>> _fetchBiniCandidate(
  Track t,
  CleanedTrackQuery q,
  Future<String?> spotifyId,
) async {
  if (t.durationSec <= 0) return const [];
  String? isrc;
  final id = await spotifyId;
  if (id != null) {
    try {
      isrc = await spotifyIsrc(id: id).timeout(_kSpotifyTimeout);
    } catch (e) {
      debugPrint('spotify isrc: $e');
    }
  }
  double off(Map<dynamic, dynamic> h) {
    final d = h['duration'];
    return d is num ? (d - t.durationSec).abs() : double.infinity;
  }

  Future<List<(Map<dynamic, dynamic>, double)>> search(
    Map<String, String> query,
    double? Function(Map<dynamic, dynamic>) score,
  ) async =>
      [
        for (final h in await _biniHits(query))
          if (off(h) <= 2.0)
            if (score(h) case final s?) (h, s),
      ];

  try {
    var hits = isrc == null
        ? <(Map<dynamic, dynamic>, double)>[]
        : await search({'isrc': isrc}, (_) => 1.9);
    if (hits.isEmpty) {
      hits = await search(
        {
          'track': q.track,
          if (q.artist.isNotEmpty) 'artist': q.artist,
          'duration': '${t.durationSec.round()}',
        },
        (h) => _scoreLyricsMetadata(
          q: q,
          candTitle: '${h['track_name'] ?? ''}',
          candArtist: '${h['artist_name'] ?? ''}',
          targetDur: t.durationSec,
          candDur: (h['duration'] as num).toDouble(),
          hasSynced: true,
          isInstrumental: false,
        ),
      );
    }
    int plain(Map<dynamic, dynamic> h) => h['timing_type'] == 'word' ? 0 : 1;
    hits.sort((a, b) {
      final byWord = plain(a.$1).compareTo(plain(b.$1));
      return byWord != 0 ? byWord : off(a.$1).compareTo(off(b.$1));
    });
    for (final (h, score) in hits.take(3)) {
      final uri = Uri.tryParse('${h['lyricsUrl']}');
      if (uri == null || uri.scheme != 'https') continue;
      final resp = await _http
          .get(uri, headers: const {'User-Agent': kCatalogDesktopUa})
          .timeout(const Duration(seconds: 5));
      if (resp.statusCode != 200) continue;
      final raw = utf8.decode(resp.bodyBytes, allowMalformed: true);
      final lines = parseTtml(raw);
      final data = LyricsData(
        plain: lines.isEmpty ? ttmlPlain(raw) : lines.map((l) => l.text).join('\n'),
        synced: lines,
        duration: (h['duration'] as num).toDouble(),
        provider: 'bini',
      );
      if (data.isEmpty) continue;
      return [_LyricsCandidate(provider: 'bini', data: alignLyrics(data, t), score: score)];
    }
  } catch (e) {
    debugPrint('binilyrics: $e');
  }
  return const [];
}

// ───────────────────────── Provider 1: LRCLIB

Future<List<_LyricsCandidate>> _fetchLrclibCandidates(
  Track t,
  CleanedTrackQuery q,
) async {
  final out = <_LyricsCandidate>[];
  final seenIds = <int>{};
  final headers = const {'User-Agent': _kLrclibUa, 'Accept': 'application/json'};

  void ingestRecord(Map<String, dynamic> rec, {required bool fromExactGet}) {
    final recId = (rec['id'] as num?)?.toInt();
    if (recId != null && !seenIds.add(recId)) return;

    final trackName = (rec['trackName'] as String? ?? '').trim();
    final artistName = (rec['artistName'] as String? ?? '').trim();
    final recDur = (rec['duration'] as num?)?.toDouble();
    final instrumental = rec['instrumental'] == true;
    final rawSynced = (rec['syncedLyrics'] as String? ?? '').trim();
    final rawPlain = (rec['plainLyrics'] as String? ?? '').trim();

    if (!instrumental && rawSynced.isEmpty && rawPlain.isEmpty) return;

    LyricsData? parsed;
    if (rawSynced.isNotEmpty) {
      final lrc = parseLrcContent(
        rawSynced,
        trackDurationSec: t.durationSec > 0 ? t.durationSec : null,
      );
      if (lrc != null && lrc.isNotEmpty) {
        parsed = lrc.copyWith(
          plain: rawPlain.isNotEmpty ? rawPlain : lrc.plain,
          duration: recDur ?? lrc.duration,
          provider: 'lrclib',
        );
      }
    }
    if (parsed == null) {
      if (instrumental) {
        parsed = LyricsData(
          instrumental: true,
          duration: recDur,
          provider: 'lrclib',
        );
      } else if (rawPlain.isNotEmpty) {
        parsed = LyricsData(
          plain: rawPlain,
          duration: recDur,
          provider: 'lrclib',
        );
      }
    }
    if (parsed == null || parsed.isEmpty) return;

    final aligned = alignLyrics(parsed, t);
    if (aligned.isEmpty) return;

    double? score;
    if (fromExactGet) {
      score = _scoreLyricsMetadata(
            q: q,
            candTitle: trackName.isNotEmpty ? trackName : q.track,
            candArtist: artistName.isNotEmpty ? artistName : q.artist,
            targetDur: t.durationSec,
            candDur: recDur,
            hasSynced: aligned.synced.isNotEmpty,
            isInstrumental: aligned.instrumental,
          ) ??
          (aligned.synced.isNotEmpty ? 1.05 : 0.80);
      score += 0.08;
    } else {
      score = _scoreLyricsMetadata(
        q: q,
        candTitle: trackName,
        candArtist: artistName,
        targetDur: t.durationSec,
        candDur: recDur,
        hasSynced: aligned.synced.isNotEmpty,
        isInstrumental: aligned.instrumental,
      );
    }
    if (score == null) return;
    out.add(_LyricsCandidate(provider: 'lrclib', data: aligned, score: score));
  }

  // 1a. Fast exact `/api/get` when artist & duration are known.
  if (q.artist.isNotEmpty && t.durationSec > 0 && q.speed == CatalogSpeedHint.none) {
    try {
      final uri = Uri.https('lrclib.net', '/api/get', {
        'track_name': q.track,
        'artist_name': q.artist,
        'duration': '${t.durationSec.round()}',
      });
      final resp = await _http
          .get(uri, headers: headers)
          .timeout(const Duration(seconds: 4));
      if (resp.statusCode == 200) {
        final decoded = jsonDecode(utf8.decode(resp.bodyBytes));
        if (decoded is Map<String, dynamic>) {
          ingestRecord(decoded, fromExactGet: true);
        }
      }
    } catch (_) {}
  }

  // If `/api/get` already yielded a synced match, skip extra search call.
  if (out.any((c) => c.isSynced && c.score >= 1.0)) {
    return out;
  }

  // 1b. Structured search `/api/search` with track_name + artist_name (or q fallback).
  final searchQueries = <Map<String, String>>[];
  if (q.artist.isNotEmpty) {
    searchQueries.add({
      'track_name': q.track,
      'artist_name': q.artist,
    });
    final core = cleanCoreTitle(q.track);
    if (core.isNotEmpty && core.toLowerCase() != q.track.toLowerCase()) {
      searchQueries.add({
        'track_name': core,
        'artist_name': q.artist,
      });
    }
    final foldedTrack = foldYo(q.track);
    final foldedArtist = foldYo(q.artist);
    if (foldedTrack != q.track || foldedArtist != q.artist) {
      searchQueries.add({
        'track_name': foldedTrack,
        'artist_name': foldedArtist,
      });
    }
  }
  final combinedQ = q.artist.isNotEmpty ? '${q.artist} ${q.track}' : q.track;
  searchQueries.add({'q': combinedQ});

  for (final params in searchQueries) {
    try {
      final uri = Uri.https('lrclib.net', '/api/search', params);
      final resp = await _http
          .get(uri, headers: headers)
          .timeout(const Duration(seconds: 4));
      if (resp.statusCode != 200) continue;
      final decoded = jsonDecode(utf8.decode(resp.bodyBytes));
      if (decoded is! List) continue;
      for (final item in decoded.take(15)) {
        if (item is Map<String, dynamic>) {
          ingestRecord(item, fromExactGet: false);
        } else if (item is Map) {
          ingestRecord(Map<String, dynamic>.from(item), fromExactGet: false);
        }
      }
      if (out.any((c) => c.isSynced && c.score >= 0.90)) break;
    } catch (_) {}
  }

  return out;
}

// ───────────────────────── Provider 2: Musixmatch Keyless

bool _isMxmBlockedStatus(int? code, String? hint) {
  if (code == 401 || code == 402 || code == 403 || code == 429) return true;
  final h = (hint ?? '').toLowerCase();
  return h.contains('captcha') || h.contains('unauthorized');
}

/// Cleans Musixmatch lyrics body by removing commercial-use disclaimer footers
/// and rejecting truncated free-tier previews.
@visibleForTesting
String? cleanMusixmatchLyrics(String raw) {
  final normalized = raw.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  final hasCommercialBanner = normalized.contains('NOT for Commercial use') ||
      normalized.contains('*******');
  final lines = <String>[];
  for (final rawLine in normalized.split('\n')) {
    final line = rawLine.trim();
    if (line.contains('NOT for Commercial use') || line.startsWith('*******')) {
      break;
    }
    if (RegExp(r'^\(\d{8,}\)$').hasMatch(line)) {
      continue;
    }
    lines.add(rawLine.trimRight());
  }
  while (lines.isNotEmpty && lines.first.trim().isEmpty) {
    lines.removeAt(0);
  }
  while (lines.isNotEmpty && lines.last.trim().isEmpty) {
    lines.removeLast();
  }
  final nonEmptyCount = lines.where((l) => l.trim().isNotEmpty).length;
  // Musixmatch truncates free-tier plain previews around ~30% (typically 5-10 lines).
  if (hasCommercialBanner && nonEmptyCount < 12) {
    return null;
  }
  final joined = lines.join('\n').trim();
  return joined.length >= 20 ? joined : null;
}

Future<String?> _getMusixmatchToken() async {
  final now = DateTime.now().millisecondsSinceEpoch;
  if (now < _mxmBlockedUntilMs) return null;
  if (_mxmToken != null && now < _mxmTokenExpMs) return _mxmToken;

  return _mxmTokenInFlight ??= () async {
    try {
      final uri = Uri.https(
        'apic-desktop.musixmatch.com',
        '/ws/1.1/token.get',
        const {
          'app_id': 'web-desktop-app-v1.0',
          'format': 'json',
        },
      );
      final resp = await _http.get(
        uri,
        headers: const {
          'User-Agent': kCatalogDesktopUa,
          'Cookie': 'x-mxm-token-guid=undefined',
          'Accept': 'application/json',
        },
      ).timeout(const Duration(seconds: 4));

      if (_isMxmBlockedStatus(resp.statusCode, null)) {
        _mxmBlockedUntilMs =
            DateTime.now().millisecondsSinceEpoch + _kMxmBreakerTtlMs;
        return null;
      }
      if (resp.statusCode != 200) return null;

      final decoded = jsonDecode(utf8.decode(resp.bodyBytes));
      if (decoded is! Map) return null;
      final message = decoded['message'];
      if (message is! Map) return null;
      final header = message['header'];
      final hdrCode = (header is Map) ? (header['status_code'] as num?)?.toInt() : null;
      final hdrHint = (header is Map) ? header['hint'] as String? : null;
      if (_isMxmBlockedStatus(hdrCode, hdrHint)) {
        _mxmBlockedUntilMs =
            DateTime.now().millisecondsSinceEpoch + _kMxmBreakerTtlMs;
        return null;
      }
      final body = message['body'];
      final tok = (body is Map) ? (body['user_token'] as String? ?? '').trim() : '';
      if (tok.isEmpty || tok.toLowerCase().contains('upgrade')) {
        _mxmBlockedUntilMs =
            DateTime.now().millisecondsSinceEpoch + _kMxmBreakerTtlMs;
        return null;
      }
      _mxmToken = tok;
      _mxmTokenExpMs = DateTime.now().millisecondsSinceEpoch + _kMxmTokenTtlMs;
      return tok;
    } catch (_) {
      return null;
    } finally {
      _mxmTokenInFlight = null;
    }
  }();
}

Future<_LyricsCandidate?> _fetchMusixmatchCandidate(
  Track t,
  CleanedTrackQuery q,
) async {
  if (q.track.isEmpty) return null;
  final token = await _getMusixmatchToken();
  if (token == null) return null;

  try {
    final params = <String, String>{
      'format': 'json',
      'namespace': 'lyrics_richsynched',
      'subtitle_format': 'lrc',
      'app_id': 'web-desktop-app-v1.0',
      'q_track': q.track,
      if (q.artist.isNotEmpty) 'q_artist': q.artist,
      'usertoken': token,
      if (t.durationSec > 0 && q.speed == CatalogSpeedHint.none) ...{
        'f_subtitle_length': '${t.durationSec.round()}',
        'f_subtitle_length_max_deviation': '40',
      },
    };
    final uri = Uri.https(
      'apic-desktop.musixmatch.com',
      '/ws/1.1/macro.subtitles.get',
      params,
    );
    final resp = await _http.get(
      uri,
      headers: const {
        'User-Agent': kCatalogDesktopUa,
        'Cookie': 'x-mxm-token-guid=undefined',
        'Accept': 'application/json',
      },
    ).timeout(const Duration(seconds: 5));

    if (_isMxmBlockedStatus(resp.statusCode, null)) {
      _mxmToken = null;
      _mxmBlockedUntilMs =
          DateTime.now().millisecondsSinceEpoch + _kMxmBreakerTtlMs;
      return null;
    }
    if (resp.statusCode != 200) return null;

    final decoded = jsonDecode(utf8.decode(resp.bodyBytes));
    if (decoded is! Map) return null;
    final message = decoded['message'];
    if (message is! Map) return null;
    final header = message['header'];
    final hdrCode = (header is Map) ? (header['status_code'] as num?)?.toInt() : null;
    final hdrHint = (header is Map) ? header['hint'] as String? : null;
    if (_isMxmBlockedStatus(hdrCode, hdrHint)) {
      _mxmToken = null;
      _mxmBlockedUntilMs =
          DateTime.now().millisecondsSinceEpoch + _kMxmBreakerTtlMs;
      return null;
    }

    final body = message['body'];
    final calls = (body is Map) ? body['macro_calls'] : null;
    if (calls is! Map) return null;

    // Validate matched track metadata so Musixmatch fuzzy search never slips a wrong track.
    String candTitle = q.track;
    String candArtist = q.artist;
    double? candDur;
    bool isInstrumental = false;

    final trackCall = calls['matcher.track.get'];
    if (trackCall is Map) {
      final tMsg = trackCall['message'];
      final tBody = (tMsg is Map) ? tMsg['body'] : null;
      final trk = (tBody is Map) ? tBody['track'] : null;
      if (trk is Map) {
        final tn = (trk['track_name'] as String? ?? '').trim();
        final an = (trk['artist_name'] as String? ?? '').trim();
        if (tn.isNotEmpty) candTitle = tn;
        if (an.isNotEmpty) candArtist = an;
        final tl = (trk['track_length'] as num?)?.toDouble();
        if (tl != null && tl > 0) candDur = tl;
        if ((trk['instrumental'] as num?)?.toInt() == 1) {
          isInstrumental = true;
        }
      }
    }

    // Extract synced LRC subtitle body if present.
    String? subtitleBody;
    double? subDur;
    final subCall = calls['track.subtitles.get'];
    if (subCall is Map) {
      final sMsg = subCall['message'];
      final sBody = (sMsg is Map) ? sMsg['body'] : null;
      final subList = (sBody is Map) ? sBody['subtitle_list'] : null;
      if (subList is List && subList.isNotEmpty && subList.first is Map) {
        final subObj = (subList.first as Map)['subtitle'];
        if (subObj is Map) {
          final sb = (subObj['subtitle_body'] as String? ?? '').trim();
          if (sb.isNotEmpty) subtitleBody = sb;
          final sl = (subObj['subtitle_length'] as num?)?.toDouble();
          if (sl != null && sl > 0) subDur = sl;
        }
      }
    }

    // Extract plain lyrics body if present.
    String? plainBody;
    final lyrCall = calls['track.lyrics.get'];
    if (lyrCall is Map) {
      final lMsg = lyrCall['message'];
      final lBody = (lMsg is Map) ? lMsg['body'] : null;
      final lyr = (lBody is Map) ? lBody['lyrics'] : null;
      if (lyr is Map) {
        if ((lyr['instrumental'] as num?)?.toInt() == 1) {
          isInstrumental = true;
        }
        final rawPlain = (lyr['lyrics_body'] as String? ?? '').trim();
        if (rawPlain.isNotEmpty) {
          plainBody = cleanMusixmatchLyrics(rawPlain);
        }
      }
    }

    LyricsData? parsed;
    if (subtitleBody != null && subtitleBody.isNotEmpty) {
      final lrc = parseLrcContent(
        subtitleBody,
        trackDurationSec: t.durationSec > 0 ? t.durationSec : null,
      );
      if (lrc != null && lrc.isNotEmpty) {
        parsed = lrc.copyWith(
          plain: (plainBody != null && plainBody.isNotEmpty)
              ? plainBody
              : lrc.plain,
          duration: subDur ?? candDur ?? lrc.duration,
          provider: 'musixmatch',
        );
      }
    }
    if (parsed == null) {
      if (isInstrumental) {
        parsed = LyricsData(
          instrumental: true,
          duration: candDur,
          provider: 'musixmatch',
        );
      } else if (plainBody != null && plainBody.isNotEmpty) {
        parsed = LyricsData(
          plain: plainBody,
          duration: candDur,
          provider: 'musixmatch',
        );
      }
    }
    if (parsed == null || parsed.isEmpty) return null;

    final aligned = alignLyrics(parsed, t);
    if (aligned.isEmpty) return null;

    final score = _scoreLyricsMetadata(
      q: q,
      candTitle: candTitle,
      candArtist: candArtist,
      targetDur: t.durationSec,
      candDur: subDur ?? candDur,
      hasSynced: aligned.synced.isNotEmpty,
      isInstrumental: aligned.instrumental,
    );
    if (score == null) return null;

    return _LyricsCandidate(provider: 'musixmatch', data: aligned, score: score);
  } catch (_) {
    return null;
  }
}

// ───────────────────────── Provider 3: YouTube Music MPLY

String? _findMplyBrowseId(dynamic node) {
  if (node is Map) {
    final be = node['browseEndpoint'];
    if (be is Map) {
      final bid = be['browseId'];
      if (bid is String && bid.startsWith('MPLY')) return bid;
    }
    for (final v in node.values) {
      final found = _findMplyBrowseId(v);
      if (found != null) return found;
    }
  } else if (node is List) {
    for (final item in node) {
      final found = _findMplyBrowseId(item);
      if (found != null) return found;
    }
  }
  return null;
}

void _collectYtmTimedAndPlain(
  dynamic node,
  List<LyricLine> timedOut,
  List<String> plainOut,
) {
  if (node is Map) {
    final timed = node['timedLyricsData'];
    if (timed is List) {
      for (final item in timed) {
        if (item is! Map) continue;
        final text = (item['lyricLine'] as String? ?? '').trim();
        final cue = item['cueRange'];
        if (cue is! Map) continue;
        final startMsRaw = cue['startTimeMilliseconds'];
        final startMs = startMsRaw is num
            ? startMsRaw.toDouble()
            : double.tryParse('$startMsRaw');
        if (startMs == null || startMs < 0) continue;
        timedOut.add(
          LyricLine(
            timeSec: (startMs / 1000.0 * 1000.0).round() / 1000.0,
            text: text,
          ),
        );
      }
    }

    final shelf = node['musicDescriptionShelfRenderer'];
    if (shelf is Map) {
      final desc = shelf['description'];
      final runs = (desc is Map) ? desc['runs'] : null;
      if (runs is List) {
        final buf = StringBuffer();
        for (final r in runs) {
          if (r is Map && r['text'] is String) {
            buf.write(r['text'] as String);
          }
        }
        final text = buf.toString().trim();
        if (text.isNotEmpty) plainOut.add(text);
      }
    }

    for (final v in node.values) {
      _collectYtmTimedAndPlain(v, timedOut, plainOut);
    }
  } else if (node is List) {
    for (final item in node) {
      _collectYtmTimedAndPlain(item, timedOut, plainOut);
    }
  }
}

/// Parses a YouTube Music `browse` response for an `MPLY...` lyrics endpoint.
@visibleForTesting
LyricsData? parseYtmLyricsBrowsePayload(Map<String, dynamic> browse) {
  final timed = <LyricLine>[];
  final plains = <String>[];
  _collectYtmTimedAndPlain(browse, timed, plains);

  if (timed.isNotEmpty) {
    final merged = mergeNearbyLyricsLines(timed);
    final nonEmpty =
        merged.map((l) => l.text.trim()).where((s) => s.isNotEmpty).toList();
    if (nonEmpty.isNotEmpty) {
      return LyricsData(
        plain: nonEmpty.join('\n'),
        synced: merged,
        provider: 'ytm',
        aligned: true,
      );
    }
  }

  if (plains.isNotEmpty) {
    final raw = plains.first.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    final lines = raw.split('\n').toList();
    while (lines.isNotEmpty) {
      final last = lines.last.trim().toLowerCase();
      if (last.isEmpty ||
          last.startsWith('source:') ||
          last.startsWith('источник:')) {
        lines.removeLast();
      } else {
        break;
      }
    }
    final cleaned = lines.join('\n').trim();
    if (cleaned.length >= 20) {
      return LyricsData(
        plain: cleaned,
        provider: 'ytm',
      );
    }
  }
  return null;
}

bool _looksLikeYouTubeId(String id) =>
    RegExp(r'^[A-Za-z0-9_-]{11}$').hasMatch(id.trim());

const Map<String, String> _kYtmHeaders = {
  'Content-Type': 'application/json',
  'User-Agent': kCatalogDesktopUa,
  'Origin': 'https://music.youtube.com',
  'Referer': 'https://music.youtube.com/',
  'X-YouTube-Client-Name': '67',
  'X-YouTube-Client-Version': '1.20250115.01.00',
};
const Map<String, Object> _kYtmContext = {
  'client': {
    'clientName': 'WEB_REMIX',
    'clientVersion': '1.20250115.01.00',
    'hl': 'en',
    'gl': 'US',
  },
};

/// The song's own YouTube id, or the one of the same recording on YouTube Music:
/// some sources only know songs by it.
Future<String?> _youtubeIdOf(Track t, CleanedTrackQuery q) async {
  if (t.source == 'youtube' && _looksLikeYouTubeId(t.id)) return t.id.trim();
  // A sped-up or slowed-down edit has no twin with the same times.
  if (t.durationSec <= 0 || q.artist.isEmpty || q.speed != CatalogSpeedHint.none) return null;
  try {
    final resp = await _http
        .post(
          Uri.parse('https://music.youtube.com/youtubei/v1/search?prettyPrint=false'),
          headers: _kYtmHeaders,
          body: jsonEncode({
            'context': _kYtmContext,
            'query': '${q.track} ${q.artist}',
            // Songs only.
            'params': 'EgWKAQIIAWoKEAkQBRAKEAMQBA==',
          }),
        )
        .timeout(const Duration(seconds: 4));
    if (resp.statusCode != 200) return null;
    for (final (:id, :title, :artist, :seconds)
        in parseYtmSongs(jsonDecode(utf8.decode(resp.bodyBytes)))) {
      if ((seconds - t.durationSec).abs() > 3.0) continue;
      final score = _scoreLyricsMetadata(
        q: q,
        candTitle: title,
        candArtist: artist,
        targetDur: t.durationSec,
        candDur: seconds,
        hasSynced: false,
        isInstrumental: false,
      );
      if (score != null) return id;
    }
  } catch (e) {
    debugPrint('youtube twin: $e');
  }
  return null;
}

/// The songs of a YouTube Music search, best first.
@visibleForTesting
List<({String id, String title, String artist, double seconds})> parseYtmSongs(Object? node) {
  final out = <({String id, String title, String artist, double seconds})>[];
  void walk(Object? n) {
    if (n is List) return n.forEach(walk);
    if (n is! Map) return;
    final item = n['musicResponsiveListItemRenderer'];
    if (item is! Map) return n.values.forEach(walk);
    String column(int i) {
      final columns = item['flexColumns'];
      if (columns is! List || columns.length <= i) return '';
      final runs = columns[i]?['musicResponsiveListItemFlexColumnRenderer']?['text']?['runs'];
      return runs is List ? runs.map((r) => '${r['text'] ?? ''}').join() : '';
    }

    final id = item['playlistItemData']?['videoId'];
    final parts = column(1).split(' • ');
    var seconds = 0.0;
    for (final p in parts.last.split(':')) {
      seconds = seconds * 60 + (int.tryParse(p) ?? 0);
    }
    if (id is String && _looksLikeYouTubeId(id) && seconds > 0) {
      out.add((id: id, title: column(0), artist: parts.first, seconds: seconds));
    }
  }

  walk(node);
  return out;
}

Future<_LyricsCandidate?> _fetchYtmLyricsCandidate(Future<String?> youtubeId) async {
  final id = await youtubeId;
  if (id == null) return null;

  try {
    final nextResp = await _http
        .post(
          Uri.parse('https://music.youtube.com/youtubei/v1/next?prettyPrint=false'),
          headers: _kYtmHeaders,
          body: jsonEncode({
            'context': _kYtmContext,
            'videoId': id,
            'isAudioOnly': true,
          }),
        )
        .timeout(const Duration(seconds: 4));
    if (nextResp.statusCode != 200) return null;
    final nextJson = jsonDecode(utf8.decode(nextResp.bodyBytes));
    final mplyId = _findMplyBrowseId(nextJson);
    if (mplyId == null || mplyId.isEmpty) return null;

    final browseResp = await _http
        .post(
          Uri.parse(
            'https://music.youtube.com/youtubei/v1/browse?prettyPrint=false',
          ),
          headers: _kYtmHeaders,
          body: jsonEncode({
            'context': _kYtmContext,
            'browseId': mplyId,
          }),
        )
        .timeout(const Duration(seconds: 4));
    if (browseResp.statusCode != 200) return null;
    final browseJson = jsonDecode(utf8.decode(browseResp.bodyBytes));
    if (browseJson is! Map) return null;

    final parsed = parseYtmLyricsBrowsePayload(
      Map<String, dynamic>.from(browseJson),
    );
    if (parsed == null || parsed.isEmpty) return null;

    final score = parsed.synced.isNotEmpty ? 1.32 : 0.92;
    return _LyricsCandidate(provider: 'ytm', data: parsed, score: score);
  } catch (_) {
    return null;
  }
}

// ───────────────────────── Better Lyrics, with QQ Music and KuGou on the same stream

/// Lyrics that arrive without the name of the song they are for: only the length can
/// tell a wrong one.
_LyricsCandidate? _byId(
  Track t,
  String provider,
  LyricsData? data, {
  LyricKind wordKind = LyricKind.syllable,
}) {
  if (data == null || data.isEmpty) return null;
  if (data.synced.isNotEmpty &&
      t.durationSec > 0 &&
      data.synced.last.timeSec > t.durationSec + 8.0) {
    return null;
  }
  return _LyricsCandidate(
    provider: provider,
    data: data.copyWith(
      duration: t.durationSec > 0 ? t.durationSec : null,
      aligned: true,
    ),
    score: 1.2,
    wordKind: wordKind,
  );
}

LyricsData _ofLines(String provider, List<LyricLine> lines, {String plain = ''}) => LyricsData(
      plain: lines.isEmpty ? plain : lines.map((l) => l.text).join('\n'),
      synced: lines,
      provider: provider,
    );

/// Reads the proxy's event stream: one `provider` event per source.
@visibleForTesting
Map<String, Map<String, dynamic>> parseLyricsStream(String raw) {
  final out = <String, Map<String, dynamic>>{};
  for (final block in raw.replaceAll('\r\n', '\n').split('\n\n')) {
    final lines = block.split('\n');
    if (!lines.any((l) => l.trim() == 'event: provider')) continue;
    try {
      final data = jsonDecode([
        for (final l in lines)
          if (l.startsWith('data:')) l.substring(5),
      ].join('\n'));
      if (data case {'provider': final String name, 'results': final Map<String, dynamic> results}) {
        out[name] = results;
      }
    } on FormatException {
      // Cut short by the time limit.
    }
  }
  return out;
}

const int _kMaxLyricsStreamChars = 4 * 1024 * 1024;

Future<List<_LyricsCandidate>> _fetchBetterCandidates(
  Track t,
  CleanedTrackQuery q,
  Future<String?> youtubeId,
) async {
  final id = await youtubeId;
  if (id == null) return const [];
  final raw = StringBuffer();
  try {
    final req = http.Request(
      'POST',
      Uri.parse('https://ytm-rs-lyrics.grapedjuice.workers.dev/v2/lyrics'),
    )
      ..headers['User-Agent'] = _kLrclibUa
      ..bodyFields = {
        'videoId': id,
        'song': q.track,
        'artist': q.artist,
        if (t.durationSec > 0) 'duration': '${t.durationSec.round()}',
        'alwaysFetchMetadata': 'false',
      };
    final resp = await _http.send(req).timeout(const Duration(seconds: 6));
    if (resp.statusCode != 200) {
      unawaited(resp.stream.drain<void>().catchError((_) {}));
      return const [];
    }
    final done = Completer<void>();
    final sub = resp.stream.transform(const Utf8Decoder(allowMalformed: true)).listen(
      (chunk) {
        raw.write(chunk);
        if (raw.length > _kMaxLyricsStreamChars && !done.isCompleted) done.complete();
      },
      onError: (Object _) {
        if (!done.isCompleted) done.complete();
      },
      onDone: () {
        if (!done.isCompleted) done.complete();
      },
    );
    // What came before the time limit still counts.
    await done.future.timeout(const Duration(seconds: 7), onTimeout: () {});
    unawaited(sub.cancel());
  } catch (e) {
    debugPrint('better lyrics: $e');
  }

  final found = parseLyricsStream('$raw');
  // Most answers hold another JSON document in `lyrics`.
  String inner(String provider, String key) {
    final text = found[provider]?['lyrics'];
    if (text is! String) return '';
    try {
      final decoded = jsonDecode(text);
      final value = decoded is Map ? decoded[key] : null;
      return value is String ? value : '';
    } on FormatException {
      return '';
    }
  }

  final ttml = inner('golyrics', 'ttml');
  final bini = found['binimum']?['lyrics'];
  final kugou = parseLrcContent(
    inner('kugou', 'lyrics'),
    trackDurationSec: t.durationSec > 0 ? t.durationSec : null,
  );
  return [
    ?_byId(t, 'better', _ofLines('better', parseTtml(ttml), plain: ttmlPlain(ttml))),
    if (bini is String) ?_byId(t, 'bini', _ofLines('bini', parseTtml(bini))),
    ?_byId(
      t,
      'qq',
      _ofLines('qq', parseQrc(inner('qq', 'lyrics'), title: q.track, artist: q.artist)),
      wordKind: LyricKind.word,
    ),
    ?_byId(t, 'kugou', kugou?.copyWith(provider: 'kugou')),
  ];
}

// ───────────────────────── Unison

Future<_LyricsCandidate?> _fetchUnisonCandidate(
  Track t,
  CleanedTrackQuery q,
  Future<String?> youtubeId,
) async {
  final id = await youtubeId;
  if (id == null) return null;
  try {
    final resp = await _http.get(
      Uri.https('unison.betterlyrics.org', '/lyrics', {
        'v': id,
        'song': q.track,
        'artist': q.artist,
        if (t.durationSec > 0) 'duration': '${t.durationSec.round()}',
      }),
      headers: const {'User-Agent': _kLrclibUa},
    ).timeout(const Duration(seconds: 6));
    if (resp.statusCode != 200) return null;
    final body = jsonDecode(utf8.decode(resp.bodyBytes));
    final data = body is Map ? body['data'] : null;
    if (data is! Map) return null;
    final text = data['lyrics'];
    if (text is! String) return null;
    // Unison asks for the person who sent the lyrics to be named.
    final by = data['submitter'];
    final name = by is Map && by['displayName'] is String ? (by['displayName'] as String).trim() : '';
    final label = name.isEmpty || name.length > 40 ? 'unison' : 'Unison · $name';
    return switch (data['format']) {
      'ttml' => _byId(t, 'unison', _ofLines(label, parseTtml(text), plain: ttmlPlain(text))),
      'lrc' when data['syncType'] == 'richsync' =>
        _byId(t, 'unison', _ofLines(label, parseWordLrc(text)), wordKind: LyricKind.word),
      'lrc' => _byId(
          t,
          'unison',
          parseLrcContent(text, trackDurationSec: t.durationSec > 0 ? t.durationSec : null)
              ?.copyWith(provider: label),
        ),
      'plain' => _byId(t, 'unison', LyricsData(plain: text.trim(), provider: label)),
      _ => null,
    };
  } catch (e) {
    debugPrint('unison: $e');
    return null;
  }
}

// ───────────────────────── NetEase Cloud Music

const Map<String, String> _kNeteaseHeaders = {
  'User-Agent': kCatalogDesktopUa,
  'Referer': 'https://music.163.com/',
  'Accept': 'application/json',
};

Future<List<_LyricsCandidate>> _fetchNeteaseCandidates(Track t, CleanedTrackQuery q) async {
  if (q.track.isEmpty) return const [];
  try {
    final searchResp = await _http
        .get(
          Uri.https('music.163.com', '/api/cloudsearch/pc', {
            's': q.artist.isNotEmpty ? '${q.artist} ${q.track}' : q.track,
            'type': '1',
            'limit': '10',
          }),
          headers: _kNeteaseHeaders,
        )
        .timeout(const Duration(seconds: 5));
    if (searchResp.statusCode != 200) return const [];
    final search = jsonDecode(utf8.decode(searchResp.bodyBytes, allowMalformed: true));
    final result = search is Map ? search['result'] : null;
    final songs = result is Map ? result['songs'] : null;
    if (songs is! List) return const [];

    int? bestId;
    var bestScore = double.negativeInfinity;
    double? bestDur;
    for (final song in songs) {
      if (song is! Map) continue;
      final id = song['id'];
      final artists = song['ar'];
      final ms = song['dt'];
      if (id is! int) continue;
      final dur = ms is num && ms > 0 ? ms / 1000 : null;
      final score = _scoreLyricsMetadata(
        q: q,
        candTitle: '${song['name'] ?? ''}',
        candArtist: [
          if (artists is List)
            for (final a in artists)
              if (a is Map && a['name'] is String) a['name'],
        ].join(', '),
        targetDur: t.durationSec,
        candDur: dur,
        hasSynced: false,
        isInstrumental: false,
      );
      if (score != null && score > bestScore) (bestId, bestScore, bestDur) = (id, score, dur);
    }
    if (bestId == null) return const [];

    final resp = await _http
        .get(
          Uri.https('music.163.com', '/api/song/lyric/v1', {
            'id': '$bestId',
            for (final k in const ['lv', 'tv', 'rv', 'yv']) k: '-1',
          }),
          headers: _kNeteaseHeaders,
        )
        .timeout(const Duration(seconds: 5));
    if (resp.statusCode != 200) return const [];
    final body = jsonDecode(utf8.decode(resp.bodyBytes));
    if (body is! Map || body['uncollected'] == true) return const [];
    // Credits come as JSON lines among the lyrics.
    String text(String key) {
      final v = body[key];
      final raw = v is Map && v['lyric'] is String ? v['lyric'] as String : '';
      return raw.split('\n').where((l) => !l.trimLeft().startsWith('{')).join('\n').trim();
    }

    final lrc = text('lrc');
    if (body['pureMusic'] == true || body['nolyric'] == true || lrc.contains('纯音乐，请欣赏')) {
      return [
        _LyricsCandidate(
          provider: 'netease',
          data: LyricsData(instrumental: true, duration: bestDur, provider: 'netease'),
          score: bestScore + 0.18,
        ),
      ];
    }
    final out = <_LyricsCandidate>[];
    for (final data in [
      _ofLines('netease', parseYrc(text('yrc'))),
      parseLrcContent(lrc, trackDurationSec: t.durationSec > 0 ? t.durationSec : null),
    ]) {
      if (data == null || data.plain.split('\n').where((l) => l.trim().isNotEmpty).length < 3) {
        continue;
      }
      final aligned = alignLyrics(data.copyWith(duration: bestDur, provider: 'netease'), t);
      if (aligned.isEmpty) continue;
      out.add(_LyricsCandidate(
        provider: 'netease',
        data: aligned,
        score: bestScore + (aligned.synced.isNotEmpty ? 0.30 : 0.0),
        wordKind: LyricKind.word,
      ));
    }
    return out;
  } catch (e) {
    debugPrint('netease: $e');
    return const [];
  }
}

// ───────────────────────── Genius Keyless HTML Extractor

const List<String> _kGeniusPseudoArtists = [
  'genius english translations',
  'genius romanizations',
  'genius translations',
  'genius russian translations',
  'genius tr',
  'genius brasil',
  'genius france',
  'genius deutschland',
  'genius italia',
  'genius polska',
  'genius japan',
  'genius korea',
  'genius türkçe',
  'genius espana',
  'genius español',
];

bool _isGeniusPseudoArtist(String artist) {
  final low = artist.trim().toLowerCase();
  if (low.isEmpty) return false;
  for (final p in _kGeniusPseudoArtists) {
    if (low == p || low.contains(p)) return true;
  }
  return low.startsWith('genius ') &&
      (low.contains('translation') || low.contains('romanization'));
}

const int _kMaxGeniusHtmlBytes = 2 * 1024 * 1024;

bool _isAllowedGeniusSongUrl(String raw) {
  final s = raw.trim();
  if (s.isEmpty || s.length > 1024) return false;
  for (final cu in s.codeUnits) {
    if (cu <= 0x20 || cu == 0x7F) return false;
  }
  final uri = Uri.tryParse(s);
  if (uri == null || uri.scheme.toLowerCase() != 'https') return false;
  if (uri.userInfo.isNotEmpty) return false;
  if (uri.hasPort && uri.port != 443) return false;
  final host = uri.host.toLowerCase();
  if (host.isEmpty || host.endsWith('.') || host.contains(':')) return false;
  return host == 'genius.com' || host.endsWith('.genius.com');
}

@visibleForTesting
bool isAllowedGeniusSongUrlForTest(String raw) => _isAllowedGeniusSongUrl(raw);

final RegExp _geniusContainerStartRe = RegExp(
  r'<div\b[^>]*data-lyrics-container\s*=\s*"true"[^>]*>',
  caseSensitive: false,
);
final RegExp _geniusDivTagRe = RegExp(r'<(/?)div\b([^>]*)>', caseSensitive: false);
final RegExp _geniusBrTagRe = RegExp(r'<br\s*/?>', caseSensitive: false);
final RegExp _geniusBlockEndRe = RegExp(r'</(p|div|li|h[1-6])>', caseSensitive: false);
final RegExp _geniusAnyTagRe = RegExp(r'<[^>]+>');

/// Extracts clean plain lyrics from a Genius song HTML page (`data-lyrics-container="true"`),
/// handling nested `<div>` blocks, skipping `data-exclude-from-selection="true"` headers,
/// decoding HTML entities, and stripping Genius contributor/Embed boilerplate.
@visibleForTesting
String? extractGeniusLyricsFromHtml(String html) {
  final chunks = <String>[];
  var searchFrom = 0;

  while (searchFrom < html.length) {
    final startIter = _geniusContainerStartRe.allMatches(html, searchFrom).iterator;
    if (!startIter.moveNext()) break;
    final startMatch = startIter.current;
    final contentStart = startMatch.end;

    // Walk nested divs zero-copy via `allMatches` to find the matching closing
    // `</div>`, skipping excluded subtrees in O(N) total time.
    var depth = 1;
    var excludeDepth = 0;
    var cursor = contentStart;
    final sb = StringBuffer();

    for (final tagMatch in _geniusDivTagRe.allMatches(html, contentStart)) {
      if (excludeDepth == 0) {
        sb.write(html.substring(cursor, tagMatch.start));
      }

      final isClose = tagMatch.group(1) == '/';
      final attrs = (tagMatch.group(2) ?? '').toLowerCase();
      if (!isClose) {
        depth++;
        if (excludeDepth > 0) {
          excludeDepth++;
        } else if (attrs.contains('data-exclude-from-selection="true"') ||
            attrs.contains("data-exclude-from-selection='true'")) {
          excludeDepth = 1;
        }
      } else {
        depth--;
        if (excludeDepth > 0) {
          excludeDepth--;
        } else if (depth > 0) {
          sb.write('\n');
        }
      }
      cursor = tagMatch.end;
      if (depth == 0) break;
    }

    if (depth > 0) {
      if (excludeDepth == 0 && cursor < html.length) {
        sb.write(html.substring(cursor));
      }
      cursor = html.length;
    }

    searchFrom = cursor;

    var rawBlock = sb.toString();
    rawBlock = rawBlock.replaceAll(_geniusBrTagRe, '\n');
    rawBlock = rawBlock.replaceAll(_geniusBlockEndRe, '\n');
    rawBlock = rawBlock.replaceAll(_geniusAnyTagRe, '');
    rawBlock = decodeHtmlEntities(rawBlock);
    final trimmed = rawBlock.trim();
    if (trimmed.isNotEmpty) chunks.add(trimmed);
  }

  if (chunks.isEmpty) return null;

  final combined = chunks
      .join('\n')
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n');

  final outLines = <String>[];
  var nonEmptyCount = 0;

  for (var line in combined.split('\n')) {
    line = line.replaceAll('\u00A0', ' ').trim();
    if (line.isEmpty) {
      if (outLines.isNotEmpty && outLines.last.isNotEmpty) {
        outLines.add('');
      }
      continue;
    }

    // Strip Genius header banner (`12 ContributorsSong Title Lyrics` or `Read More`).
    if (nonEmptyCount < 3) {
      if (RegExp(r'^\d+\s+Contributors\b', caseSensitive: false).hasMatch(line) ||
          line.toLowerCase() == 'translations' ||
          line.toLowerCase() == 'read more' ||
          line.toLowerCase().endsWith(' lyrics')) {
        continue;
      }
    }

    // Strip inline or standalone trailing `You might also like` / `123Embed`.
    if (line.toLowerCase() == 'you might also like' ||
        line.toLowerCase() == 'see live' ||
        line.toLowerCase().startsWith('get tickets as low as')) {
      continue;
    }
    line = line.replaceFirst(RegExp(r'\d*Embed$'), '').trim();
    if (line.isEmpty) continue;

    outLines.add(line);
    nonEmptyCount++;
  }

  while (outLines.isNotEmpty && outLines.last.isEmpty) {
    outLines.removeLast();
  }

  if (nonEmptyCount < 3 || nonEmptyCount > 180) return null;
  final text = outLines.join('\n').trim();
  if (text.length < 20) return null;
  return text;
}

Future<_LyricsCandidate?> _fetchGeniusCandidate(
  Track t,
  CleanedTrackQuery q,
) async {
  if (q.track.isEmpty) return null;
  final searchTerm = q.artist.isNotEmpty ? '${q.artist} ${q.track}' : q.track;
  const jsonHeaders = {
    'User-Agent': kCatalogDesktopUa,
    'Accept': 'application/json',
  };

  List<Map<String, dynamic>> extractHits(dynamic decoded) {
    final hits = <Map<String, dynamic>>[];
    if (decoded is! Map) return hits;
    final resp = decoded['response'];
    if (resp is! Map) return hits;
    final sections = resp['sections'];
    if (sections is List) {
      for (final sec in sections) {
        if (sec is! Map) continue;
        final secType = (sec['type'] as String? ?? '').toLowerCase();
        if (secType.isNotEmpty && secType != 'song' && secType != 'top_hit') {
          continue;
        }
        final secHits = sec['hits'];
        if (secHits is! List) continue;
        for (final h in secHits) {
          if (h is! Map) continue;
          if (h['type'] != null && h['type'] != 'song') continue;
          final res = h['result'];
          if (res is Map) {
            hits.add(Map<String, dynamic>.from(res));
          }
        }
      }
    }
    final directHits = resp['hits'];
    if (directHits is List) {
      for (final h in directHits) {
        if (h is Map && h['result'] is Map) {
          hits.add(Map<String, dynamic>.from(h['result'] as Map));
        }
      }
    }
    return hits;
  }

  try {
    var hits = <Map<String, dynamic>>[];
    for (final ep in const ['/api/search/song', '/api/search/multi']) {
      final resp = await _http
          .get(
            Uri.https('genius.com', ep, {'q': searchTerm}),
            headers: jsonHeaders,
          )
          .timeout(const Duration(seconds: 5));
      if (resp.statusCode != 200) continue;
      final decoded = jsonDecode(utf8.decode(resp.bodyBytes));
      hits = extractHits(decoded);
      if (hits.isNotEmpty) break;
    }
    if (hits.isEmpty) return null;

    String? bestUrl;
    double bestScore = -999.0;

    for (final hit in hits.take(10)) {
      final url = (hit['url'] as String? ?? '').trim();
      if (!_isAllowedGeniusSongUrl(url)) continue;

      final title = (hit['title'] as String? ??
              hit['title_with_featured'] as String? ??
              '')
          .trim();
      final primaryArtist = (hit['primary_artist'] is Map)
          ? ((hit['primary_artist'] as Map)['name'] as String? ?? '').trim()
          : '';
      final artistNames = (hit['artist_names'] as String? ?? primaryArtist).trim();

      if (title.isEmpty) continue;
      if (_isGeniusPseudoArtist(primaryArtist) ||
          _isGeniusPseudoArtist(artistNames)) {
        continue;
      }

      final sc = _scoreLyricsMetadata(
        q: q,
        candTitle: title,
        candArtist: artistNames.isNotEmpty ? artistNames : primaryArtist,
        targetDur: t.durationSec,
        candDur: null,
        hasSynced: false,
        isInstrumental: false,
      );
      if (sc != null && sc > bestScore) {
        bestScore = sc;
        bestUrl = url;
      }
    }

    if (bestUrl == null) return null;

    String? currentUrl = bestUrl;
    List<int>? pageBytes;
    for (var hop = 0; hop < 4; hop++) {
      if (currentUrl == null || !_isAllowedGeniusSongUrl(currentUrl)) {
        return null;
      }
      final uri = Uri.parse(currentUrl);
      final req = http.Request('GET', uri)
        ..followRedirects = false
        ..headers.addAll(const {
          'User-Agent': kCatalogDesktopUa,
          'Accept': 'text/html,application/xhtml+xml',
        });
      final res = await _http.send(req).timeout(const Duration(seconds: 6));
      final status = res.statusCode;
      if (status == 301 ||
          status == 302 ||
          status == 303 ||
          status == 307 ||
          status == 308) {
        unawaited(res.stream.drain<void>().catchError((_) {}));
        final loc = res.headers['location']?.trim();
        if (loc == null || loc.isEmpty) return null;
        currentUrl = uri.resolve(loc).toString();
        continue;
      }
      if (status != 200) {
        unawaited(res.stream.drain<void>().catchError((_) {}));
        return null;
      }
      final contentLength = res.contentLength;
      if (contentLength != null && contentLength > _kMaxGeniusHtmlBytes) {
        unawaited(res.stream.drain<void>().catchError((_) {}));
        return null;
      }
      final builder = BytesBuilder(copy: false);
      var total = 0;
      await for (final chunk in res.stream.timeout(const Duration(seconds: 6))) {
        total += chunk.length;
        if (total > _kMaxGeniusHtmlBytes) return null;
        builder.add(chunk);
      }
      pageBytes = builder.takeBytes();
      break;
    }
    if (pageBytes == null || pageBytes.isEmpty) return null;

    final html = utf8.decode(pageBytes, allowMalformed: true);
    final extracted = extractGeniusLyricsFromHtml(html);
    if (extracted == null) return null;

    return _LyricsCandidate(
      provider: 'genius',
      data: LyricsData(plain: extracted, provider: 'genius'),
      score: bestScore,
    );
  } catch (_) {
    return null;
  }
}

// ───────────────────────── Orchestrator (Stage 1 -> optional Stage 2 -> ranking)

/// The candidate's place in the user's order. With its own row off it may still serve
/// a coarser one that is on; null when nothing fits.
(int, _LyricsCandidate)? _placed(_LyricsCandidate c) {
  if (c.data.speedScaled && c.isSynced) {
    final rank = lyricSourceRank(kLyricOriginal, LyricKind.line);
    return rank == null ? null : (rank, c);
  }
  final own = lyricSourceRank(c.provider, c.kind);
  if (own != null) return (own, c);
  _LyricsCandidate as(List<LyricLine> synced) => _LyricsCandidate(
        provider: c.provider,
        data: c.data.copyWith(synced: synced),
        score: c.score,
        wordKind: c.wordKind,
      );
  final on = lyricSources.value.where((e) => e.$2 && e.$1.provider == c.provider);
  for (final kind in LyricKind.values.skip(c.kind.index + 1)) {
    if (!on.any((e) => e.$1.kind == kind)) continue;
    final rank = lyricSourceRank(c.provider, kind)!;
    if (kind == LyricKind.line) {
      return (
        rank,
        as([for (final l in c.data.synced) LyricLine(timeSec: l.timeSec, text: l.text)]),
      );
    }
    if (kind == LyricKind.plain && c.data.plain.trim().isNotEmpty) return (rank, as(const []));
  }
  return null;
}

bool _doubtful(_LyricsCandidate c) => c.isSynced && c.score < 0.85;

/// In the user's order, doubtful matches last.
List<_LyricsCandidate> _rankAndDedupe(List<_LyricsCandidate> raw) {
  if (raw.isEmpty) return const [];
  final placed = [for (final c in raw) ?_placed(c)]
    ..sort((a, b) {
      if (_doubtful(a.$2) != _doubtful(b.$2)) return _doubtful(a.$2) ? 1 : -1;
      final rank = a.$1.compareTo(b.$1);
      return rank != 0 ? rank : b.$2.score.compareTo(a.$2.score);
    });
  final sorted = [for (final (_, c) in placed) c];

  final primaryByProvider = <_LyricsCandidate>[];
  final secondaryByProvider = <_LyricsCandidate>[];
  final seenProviderKindFp = <String>{};
  final seenProvider = <String>{};

  for (final c in sorted) {
    final fp = _lyricsContentFingerprint(c.data);
    final kind = c.isSynced
        ? 's'
        : (c.data.instrumental ? 'i' : 'p');
    if (!seenProviderKindFp.add('${c.provider}|$kind|$fp')) continue;
    // Place the best candidate from each distinct provider ahead of secondary
    // variants from the same provider so `alt` cycling switches providers first.
    if (seenProvider.add(c.provider)) {
      primaryByProvider.add(c);
    } else {
      secondaryByProvider.add(c);
    }
  }
  return <_LyricsCandidate>[...primaryByProvider, ...secondaryByProvider];
}

void _putPoolCache(
  String trackKey,
  List<_LyricsCandidate> candidates,
  bool hasStage2,
) {
  _candidatePoolCache.remove(trackKey);
  while (_candidatePoolCache.length >= _kPoolCacheMaxTracks) {
    _candidatePoolCache.remove(_candidatePoolCache.keys.first);
  }
  _candidatePoolCache[trackKey] = _PoolCacheEntry(
    candidates,
    hasStage2,
    DateTime.now().millisecondsSinceEpoch,
  );
}

String _candidateKindKey(LyricsData data) =>
    data.synced.isNotEmpty ? 's' : (data.instrumental ? 'i' : 'p');

/// Ensures that the lyrics originally displayed on `alt == 0` stay pinned at
/// index `0` of the full Stage 1+2 pool so cycling `0 -> 1 -> ... -> 0` ALWAYS
/// yields genuinely different providers first and returns bit-for-bit to the
/// original lyrics on wrap-around.
List<_LyricsCandidate> _pinInitialCandidateAtZero(
  List<_LyricsCandidate> ranked,
  (LyricsData, String?)? anchorInitial,
) {
  if (anchorInitial == null || anchorInitial.$1.isEmpty) return ranked;
  final anchorData = anchorInitial.$1;
  final anchorKind = _candidateKindKey(anchorData);
  final anchorFp = _lyricsContentFingerprint(anchorData);
  final anchorProv = (anchorData.provider ?? anchorInitial.$2 ?? 'lrclib')
      .trim()
      .toLowerCase();

  final matchIdx = ranked.indexWhere((c) {
    final kind = _candidateKindKey(c.data);
    final fp = _lyricsContentFingerprint(c.data);
    return kind == anchorKind && fp == anchorFp;
  });

  if (matchIdx == 0) return ranked;
  if (matchIdx > 0) {
    final list = List<_LyricsCandidate>.from(ranked);
    final matched = list.removeAt(matchIdx);
    list.insert(0, matched);
    return list;
  }
  return <_LyricsCandidate>[
    _LyricsCandidate(
      provider: anchorProv.isEmpty ? 'lrclib' : anchorProv,
      data: anchorData,
      score: 99.0,
    ),
    ...ranked,
  ];
}

/// Resolves lyrics directly on the client device across every source of
/// `lyric_sources.dart` that is on — with 7-day persistent caching
/// and deterministic `alt` cycling across ranked providers.
///
/// Returns `(LyricsData, providerLabel)` or `null` if no client provider matched.
Future<(LyricsData, String?)?> resolveLyricsLocally(
  Track t, {
  bool refresh = false,
  int alt = 0,
  (LyricsData, String?)? anchorInitial,
  bool forceNetworkReload = false,
}) async {
  if (t.title.trim().isEmpty && t.artist.trim().isEmpty) return null;
  await loadLyricSources();

  final generation = _sourcesGeneration;
  final trackKey = lyricsTrackKey(t);
  final normalizedAlt = alt < 0 ? 0 : alt;

  // 1. Persistent 7-day disk cache hit (only on initial `alt == 0` non-refresh calls).
  if (!refresh && !forceNetworkReload && normalizedAlt == 0) {
    final diskHit = await _readDiskLyrics(trackKey);
    if (diskHit != null && diskHit.isNotEmpty) {
      final aligned = alignLyrics(diskHit, t);
      if (aligned.isNotEmpty) {
        final label = formatLyricsProvider(aligned.provider) ?? 'LRCLIB';
        return (aligned, label);
      }
    }
  }

  // 2. Reuse warm full (Stage 1 + Stage 2) candidate pool for ANY `alt` —
  //    including wrapping back to `alt == 0` — so returning to the original
  //    provider is instant, deterministic, and never corrupts the lyrics or cache.
  final now = DateTime.now().millisecondsSinceEpoch;
  if (!forceNetworkReload) {
    final pooled = _candidatePoolCache[trackKey];
    if (pooled != null &&
        now - pooled.storedAtMs <= _kPoolCacheTtlMs &&
        pooled.hasStage2 &&
        pooled.candidates.isNotEmpty) {
      final chosen = pooled.candidates[normalizedAlt % pooled.candidates.length];
      final aligned = alignLyrics(chosen.data, t);
      final outData = aligned.isNotEmpty ? aligned : chosen.data;
      return (
        outData,
        chosen.label,
      );
    }
  }

  final q = analyzeTrackQuery(t.title, t.artist);
  if (q.track.isEmpty) return null;

  // Test hook for deterministic multi-provider switching tests.
  final testOverride = debugClientLyricsCandidatesOverride;
  if (testOverride != null) {
    final stage1Raw = await testOverride(t, stage2: false) ?? const [];
    var collected = <_LyricsCandidate>[
      for (var i = 0; i < stage1Raw.length; i++)
        _LyricsCandidate(
          provider: stage1Raw[i].$2,
          data: alignLyrics(stage1Raw[i].$1, t),
          score: 1.0 - i * 0.05,
        ),
    ];
    collected = collected.where((c) => c.data.isNotEmpty).toList();
    var ranked = _rankAndDedupe(collected);
    if (normalizedAlt == 0 && !forceNetworkReload && ranked.isNotEmpty && ranked.first.isSynced) {
      _putPoolCache(trackKey, ranked, false);
      final top = ranked.first;
      return (top.data, top.label);
    }
    final stage2Raw = await testOverride(t, stage2: true) ?? const [];
    for (var i = 0; i < stage2Raw.length; i++) {
      final aligned = alignLyrics(stage2Raw[i].$1, t);
      if (aligned.isNotEmpty) {
        collected.add(_LyricsCandidate(
          provider: stage2Raw[i].$2,
          data: aligned,
          score: 0.9 - i * 0.05,
        ));
      }
    }
    ranked = _pinInitialCandidateAtZero(_rankAndDedupe(collected), anchorInitial);
    _putPoolCache(trackKey, ranked, true);
    if (ranked.isEmpty) return null;
    final chosen = ranked[normalizedAlt % ranked.length];
    return (chosen.data, chosen.label);
  }

  // Remember any Stage-1 fast-exit top candidate as an implicit anchor if the
  // caller did not provide one explicitly.
  final existingPooled = _candidatePoolCache[trackKey];
  final effectiveAnchor = anchorInitial ??
      (normalizedAlt > 0 &&
              existingPooled != null &&
              existingPooled.candidates.isNotEmpty
          ? (
              existingPooled.candidates.first.data,
              existingPooled.candidates.first.label,
            )
          : null);

  // 3. Stage 1 (parallel), without the sources that are off.
  final spotifyId = _spotifyIdOf(t);
  late final youtubeId = _youtubeIdOf(t, q);
  Future<List<_LyricsCandidate>> one(Future<_LyricsCandidate?> f) async => [?await f];
  final collected = await _untilSettled([
    (['bini'], () => _fetchBiniCandidate(t, q, spotifyId)),
    (['spotify'], () => _fetchSpotifyCandidate(t, spotifyId)),
    (['lrclib', kLyricOriginal], () => _fetchLrclibCandidates(t, q)),
    (['musixmatch', kLyricOriginal], () => one(_fetchMusixmatchCandidate(t, q))),
    (['netease', kLyricOriginal], () => _fetchNeteaseCandidates(t, q)),
    (['better', 'qq', 'kugou'], () => _fetchBetterCandidates(t, q, youtubeId)),
    (['unison'], () => one(_fetchUnisonCandidate(t, q, youtubeId))),
    (['ytm'], () => one(_fetchYtmLyricsCandidate(youtubeId))),
  ], waitForAll: normalizedAlt > 0);
  var ranked = _rankAndDedupe(collected);

  final hasStrongSynced =
      ranked.isNotEmpty && ranked.first.isSynced && ranked.first.score >= 0.85;
  final hasStrongInstrumental = ranked.isNotEmpty &&
      ranked.first.data.instrumental &&
      ranked.first.score >= 0.90;

  final geniusRank = bestLyricSourceRank('genius');
  final geniusFirst = geniusRank != null && ranked.isNotEmpty && geniusRank < _placed(ranked.first)!.$1;

  // Fast exit on `alt == 0` when Stage 1 already found strong synced/instrumental lyrics.
  if (normalizedAlt == 0 && !geniusFirst && (hasStrongSynced || hasStrongInstrumental)) {
    final top = ranked.first;
    // The order may have changed meanwhile: then this result is not worth keeping.
    if (generation == _sourcesGeneration) {
      _putPoolCache(trackKey, ranked, false);
      await _writeDiskLyrics(trackKey, top.data);
    }
    return (top.data, top.label);
  }

  // 4. Stage 2: Genius.
  if (geniusRank != null) collected.addAll(await one(_fetchGeniusCandidate(t, q)));

  ranked = _pinInitialCandidateAtZero(_rankAndDedupe(collected), effectiveAnchor);
  if (generation == _sourcesGeneration) _putPoolCache(trackKey, ranked, true);

  if (ranked.isEmpty) return null;

  if (normalizedAlt == 0) {
    final top = ranked.first;
    if (generation == _sourcesGeneration) await _writeDiskLyrics(trackKey, top.data);
    return (top.data, top.label);
  }

  final chosen = ranked[normalizedAlt % ranked.length];
  return (chosen.data, chosen.label);
}

/// Runs the fetchers whose providers are on, together. Unless [waitForAll], stops
/// waiting once none of those still running could take a better place.
Future<List<_LyricsCandidate>> _untilSettled(
  List<(List<String>, Future<List<_LyricsCandidate>> Function())> fetchers, {
  required bool waitForAll,
}) {
  final found = <_LyricsCandidate>[];
  final done = Completer<List<_LyricsCandidate>>();
  final running = <Object, int>{};

  void check() {
    if (done.isCompleted) return;
    if (running.isNotEmpty) {
      if (waitForAll) return;
      final best = _rankAndDedupe(found).firstOrNull;
      if (best == null || !best.isSynced || _doubtful(best)) return;
      if (running.values.reduce(math.min) < _placed(best)!.$1) return;
    }
    done.complete([...found]);
  }

  for (final (providers, fetch) in fetchers) {
    // The first name is the source itself; it decides whether to ask at all.
    final ranks = [
      for (final p in providers)
        if (p != kLyricOriginal) ?bestLyricSourceRank(p),
    ];
    if (ranks.isEmpty) continue;
    if (providers.contains(kLyricOriginal)) {
      if (bestLyricSourceRank(kLyricOriginal) case final r?) ranks.add(r);
    }
    final key = Object();
    running[key] = ranks.reduce(math.min);
    unawaited(fetch().catchError((Object e) {
      debugPrint('lyrics: $e');
      return const <_LyricsCandidate>[];
    }).then((list) {
      running.remove(key);
      found.addAll(list);
      check();
    }));
  }
  check();
  return done.future;
}
