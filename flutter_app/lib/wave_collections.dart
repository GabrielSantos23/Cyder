// Shared «Minha Onda» curated collections,
// instant local generators (On Repeat, Time Capsule, Moment of Day), daily
// cache, recommended artists, and playback/navigation helpers for Desktop & Mobile.
import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'artist_avatars.dart' show lookupArtistAvatar;
import 'audio.dart' show PolyAudioHandler;
import 'desktop/desktop_theme_tokens.dart' show DesktopNavScope;
import 'history.dart' show listenHistory, waveContext;
import 'i18n.dart' show tr;
import 'library_page.dart' show playlistsVersion;
import 'main.dart' show audio;
import 'offline_manager.dart' show OfflineManager;
import 'search_source_preset.dart' show loadArtist, normalizeArtistSource;
import 'smart_wave.dart'
    show
        fastLocalRelatedPool,
        filterWaveTracks,
        readSavedSmartWaveCache,
        smartWave,
        trackFromJson;
import 'src/rust/api/core.dart' show Track, artist, related, searchIn, trackFromLink;
import 'src/rust/api/library.dart'
    show
        PlaylistInfo,
        addTracksToPlaylist,
        cachedWave,
        createPlaylist,
        favorites,
        followed,
        getSetting,
        playlists,
        setSetting,
        topArtists;
import 'wave_collection_page.dart' show WaveCollectionPage;

bool _isWidgetTest() {
  try {
    return WidgetsBinding.instance.runtimeType.toString().contains('Test');
  } catch (_) {
    return false;
  }
}

PolyAudioHandler? _safeAudio() {
  try {
    return audio;
  } catch (_) {
    return null;
  }
}

/// Curated editorial mix, mood/activity station, or genre/era wave shared
/// across Desktop and Mobile.
class WaveCollection {
  const WaveCollection({
    required this.id,
    required this.title,
    required this.subtitle,
    required this.kicker,
    required this.accentColor,
    required this.secondaryColor,
    required this.icon,
    this.seedTracks = const [],
    this.artworks = const [],
    required this.loader,
    this.more,
    this.isWave = true,
    this.badge,
    this.needsRefresh = false,
  });

  final String id;
  final String title;
  final String subtitle;
  final String kicker;
  final Color accentColor;
  final Color secondaryColor;
  final IconData icon;
  final List<Track> seedTracks;
  final List<String> artworks;
  final Future<List<Track>> Function() loader;
  final Future<List<Track>> Function()? more;
  final bool isWave;
  final String? badge;

  /// True when [seedTracks] came from yesterday's cache (stale-while-revalidate)
  /// so opening/playing starts at 0ms while silently refreshing today's batch.
  final bool needsRefresh;

}

/// Artist pick for the «Artistas para você» shelf (top, followed, or similar).
class WaveArtistPick {
  const WaveArtistPick({
    required this.name,
    required this.subtitle,
    this.source,
    this.avatarUrl,
    this.isSimilar = false,
  });

  final String name;
  final String subtitle;
  final String? source;
  final String? avatarUrl;
  final bool isSimilar;
}

// ───────────────────────── Daily Cache + Stale-While-Revalidate + Fast Race ─────────────────────────

/// Bumped whenever any «Feito para você» daily mix is populated or upgraded in cache,
/// so Home cover collages and open collection pages refresh automatically.
final ValueNotifier<int> waveMixesCacheVersion = ValueNotifier<int>(0);

final Map<String, List<Track>> _dailyMemCache = {};
final Map<String, List<Track>> _staleMemCache = {};
final Map<String, Future<List<Track>>> _mixInFlight = {};
final Set<String> _prewarmedDays = {};
Timer? _prewarmTimer;

/// Optional overrides for deterministic speed/race unit tests.
@visibleForTesting
Duration? debugMixFastRaceBudget;

@visibleForTesting
Future<List<Track>> Function(String id)? debugFastLocalMixBuilder;

void clearDailyMixMemoryCache() {
  _dailyMemCache.clear();
  _staleMemCache.clear();
  _mixInFlight.clear();
  _prewarmedDays.clear();
  _prewarmTimer?.cancel();
  _prewarmTimer = null;
}

@visibleForTesting
void seedDailyMixCacheForTest(
  String id,
  List<Track> tracks, {
  bool freshToday = true,
}) {
  final today = _todayKey();
  if (freshToday) {
    _dailyMemCache['$today:$id'] = List<Track>.of(tracks);
  } else {
    _staleMemCache[id] = List<Track>.of(tracks);
  }
}

String _todayKey([DateTime? now]) {
  final d = now ?? DateTime.now();
  final y = d.year.toString().padLeft(4, '0');
  final m = d.month.toString().padLeft(2, '0');
  final day = d.day.toString().padLeft(2, '0');
  return '$y-$m-$day';
}

bool _isWithinRecentDays(String dayStr, int maxDays) {
  final parsed = DateTime.tryParse(dayStr);
  if (parsed == null) return false;
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final diff = today.difference(DateTime(parsed.year, parsed.month, parsed.day)).inDays;
  return diff >= 0 && diff <= maxDays;
}

String _dailySettingKey(String id) => 'wave_daily_mix_${id}_v2';

/// Clears both memory and persisted daily cache for [id] so refresh fetches fresh tracks.
Future<void> invalidateDailyMixCache(String id) async {
  final today = _todayKey();
  _dailyMemCache.remove('$today:$id');
  _staleMemCache.remove(id);
  try {
    await setSetting(key: _dailySettingKey(id), value: '');
  } catch (_) {}
}

Future<List<Track>> _hydrateStoredListParallel(List rawList) async {
  final dedupedMaps = <Map<String, dynamic>>[];
  final seen = <String>{};
  for (final item in rawList) {
    if (item is! Map) continue;
    final m = Map<String, dynamic>.from(item);
    final src = (m['source'] ?? m['s'] ?? '') as String;
    final tid = (m['id'] ?? m['i'] ?? '') as String;
    if (src.isEmpty || tid.isEmpty || !seen.add('$src:$tid')) continue;
    dedupedMaps.add(m);
    if (dedupedMaps.length >= 36) break;
  }
  if (dedupedMaps.isEmpty) return const [];
  final built = await Future.wait<Track?>([
    for (final m in dedupedMaps)
      _hydrateStoredTrack(
        source: (m['source'] ?? m['s'] ?? '') as String,
        id: (m['id'] ?? m['i'] ?? '') as String,
        title: (m['title'] ?? m['t'] ?? '') as String,
        artistName: (m['artist'] ?? m['a'] ?? '') as String,
        artwork: (m['artwork'] ?? m['w']) as String?,
        durationSec: ((m['duration_sec'] ?? m['d']) as num?)?.toDouble() ?? 0.0,
      ),
  ]);
  final out = <Track>[for (final t in built) ?t];
  return await filterWaveTracks(out);
}

/// Reads cached tracks for [id] without network calls, returning whether they are
/// fresh for today or stale (from the last 7 days, usable for instant 0ms startup).
Future<({List<Track> tracks, bool isFreshToday})> peekBestCachedMix(
  String id,
) async {
  final today = _todayKey();
  final memKey = '$today:$id';
  final mem = _dailyMemCache[memKey];
  if (mem != null && mem.isNotEmpty) {
    return (tracks: mem, isFreshToday: true);
  }
  final staleMem = _staleMemCache[id];
  if (staleMem != null && staleMem.isNotEmpty) {
    return (tracks: staleMem, isFreshToday: false);
  }
  try {
    final raw = await getSetting(key: _dailySettingKey(id));
    if (raw == null || raw.trim().isEmpty) {
      return (tracks: const <Track>[], isFreshToday: false);
    }
    final decoded = jsonDecode(raw);
    if (decoded is! Map) {
      return (tracks: const <Track>[], isFreshToday: false);
    }
    final day = '${decoded['day'] ?? ''}';
    final isToday = day == today;
    if (!isToday && !_isWithinRecentDays(day, 7)) {
      return (tracks: const <Track>[], isFreshToday: false);
    }
    final rawList = decoded['tracks'];
    if (rawList is! List || rawList.isEmpty) {
      return (tracks: const <Track>[], isFreshToday: false);
    }
    final filtered = await _hydrateStoredListParallel(rawList);
    if (filtered.isNotEmpty) {
      if (isToday) {
        _dailyMemCache[memKey] = filtered;
        _staleMemCache.remove(id);
      } else {
        _staleMemCache[id] = filtered;
      }
    }
    return (tracks: filtered, isFreshToday: isToday && filtered.isNotEmpty);
  } catch (_) {
    return (tracks: const <Track>[], isFreshToday: false);
  }
}

/// Reads today's cached tracks for [id] without making any network requests.
Future<List<Track>> peekDailyCachedMix(String id) async {
  final best = await peekBestCachedMix(id);
  return best.isFreshToday ? best.tracks : const [];
}

Future<void> _persistDailyMix(
  String id,
  List<Track> tracks,
) async {
  if (tracks.isEmpty) return;
  final trimmed = tracks.take(30).toList();
  final today = _todayKey();
  _dailyMemCache['$today:$id'] = trimmed;
  _staleMemCache.remove(id);
  waveMixesCacheVersion.value++;
  try {
    await setSetting(
      key: _dailySettingKey(id),
      value: jsonEncode({
        'day': today,
        'tracks': [
          for (final t in trimmed)
            {
              's': t.source,
              'i': t.id,
              't': t.title,
              'a': t.artist,
              if (t.artwork != null && t.artwork!.isNotEmpty) 'w': t.artwork,
              'd': t.durationSec,
            },
        ],
      }),
    );
  } catch (_) {}
}

/// Fast Client-First local mix generator (`~50ms-1000ms` cold) so a user never
/// stares at a spinner while the full mix is built.
Future<List<Track>> _buildFastLocalMix(String id) async {
  if (debugFastLocalMixBuilder != null) {
    return debugFastLocalMixBuilder!(id);
  }
  // The other mixes have a theme: any quick local songs would not follow it.
  if (id != 'daily' && id != 'dejavu') return const [];
  try {
    final parts = await Future.wait<List<Track>>([
      readSavedSmartWaveCache().catchError((_) => const <Track>[]),
      cachedWave().catchError((_) => const <Track>[]),
      favorites().catchError((_) => const <Track>[]),
      fastLocalRelatedPool(
        target: 24,
        maxWait: const Duration(milliseconds: 950),
      ).catchError((_) => const <Track>[]),
    ]);
    final savedWave = parts[0];
    final localCached = parts[1];
    final favs = parts[2];
    final relatedPool = parts[3];

    final favKeys = {for (final f in favs) '${f.source}:${f.id}'};
    final seedInt = '${_todayKey()}:$id'.hashCode;
    final rnd = math.Random(seedInt);

    List<Track> dedupePool(Iterable<Track> src) {
      final out = <Track>[];
      final seen = <String>{};
      for (final t in src) {
        if (t.source.isEmpty || t.id.isEmpty) continue;
        if (seen.add('${t.source}:${t.id}')) out.add(t);
      }
      return out;
    }

    final discoveryPool = dedupePool([
      ...relatedPool,
      ...savedWave,
      ...localCached,
    ]);
    final unfamiliarPool = [
      for (final t in discoveryPool)
        if (!favKeys.contains('${t.source}:${t.id}')) t,
    ];

    List<Track> picked;
    if (id == 'dejavu') {
      final base = unfamiliarPool.length >= 6 ? unfamiliarPool : discoveryPool;
      picked = List<Track>.of(base)..shuffle(rnd);
    } else {
      final wavePart = List<Track>.of(discoveryPool)..shuffle(rnd);
      final favPart = List<Track>.of(favs)..shuffle(math.Random(seedInt ^ 0x11));
      picked = <Track>[];
      final seen = <String>{};
      var wi = 0;
      var fi = 0;
      while (picked.length < 30 && (wi < wavePart.length || fi < favPart.length)) {
        for (var k = 0; k < 3 && wi < wavePart.length && picked.length < 30; k++, wi++) {
          final t = wavePart[wi];
          if (seen.add('${t.source}:${t.id}')) picked.add(t);
        }
        if (fi < favPart.length && picked.length < 30) {
          final t = favPart[fi++];
          if (seen.add('${t.source}:${t.id}')) picked.add(t);
        }
      }
    }

    if (picked.isEmpty && favs.isNotEmpty) {
      picked = List<Track>.of(favs)..shuffle(rnd);
    }
    return await filterWaveTracks(picked.take(30).toList());
  } catch (_) {
    return const [];
  }
}

Future<List<Track>> _startMixBuild(
  String id,
  Future<List<Track>> Function() fetcher,
) {
  final existing = _mixInFlight[id];
  if (existing != null) return existing;
  late final Future<List<Track>> fut;
  fut = () async {
    try {
      final fresh = await filterWaveTracks(await fetcher());
      if (fresh.isNotEmpty) {
        final trimmed = fresh.take(30).toList();
        await _persistDailyMix(id, trimmed);
        return trimmed;
      }
      return const <Track>[];
    } catch (_) {
      return const <Track>[];
    } finally {
      if (identical(_mixInFlight[id], fut)) {
        _mixInFlight.remove(id);
      }
    }
  }();
  _mixInFlight[id] = fut;
  return fut;
}

Future<List<Track>> _loadDailyCachedMix(
  String id,
  Future<List<Track>> Function() fetcher, {
  bool forceRefresh = false,
}) async {
  if (!forceRefresh) {
    final best = await peekBestCachedMix(id);
    if (best.tracks.isNotEmpty) {
      if (!best.isFreshToday) {
        // Stale-while-revalidate: return yesterday's mix in 0ms and refresh silently.
        unawaited(_startMixBuild(id, fetcher));
      }
      return best.tracks;
    }
  }

  // Build the full mix and the quick one in parallel.
  final mixFut = _startMixBuild(id, fetcher);
  final fastLocalFut =
      _buildFastLocalMix(id).catchError((_) => const <Track>[]);

  final budget = debugMixFastRaceBudget ?? const Duration(milliseconds: 1400);
  var mixDone = false;
  List<Track> mixResult = const [];
  final trackedMix = mixFut.then((list) {
    mixDone = true;
    mixResult = list;
    return list;
  });

  await Future.any<void>([
    trackedMix.then((_) {}),
    Future<void>.delayed(budget),
  ]);

  if (mixDone && mixResult.isNotEmpty) {
    return mixResult;
  }

  // Too slow: play the quick mix while the full one goes on and replaces today's cache.
  final fastLocal = await fastLocalFut;
  if (fastLocal.isNotEmpty) {
    return fastLocal;
  }

  // Themed mix or empty library: wait for the full one.
  return await trackedMix;
}

@visibleForTesting
Future<List<Track>> testLoadDailyCachedMix(
  String id,
  Future<List<Track>> Function() fetcher, {
  bool forceRefresh = false,
}) =>
    _loadDailyCachedMix(id, fetcher, forceRefresh: forceRefresh);

Future<Track?> _hydrateStoredTrack({
  required String source,
  required String id,
  required String title,
  required String artistName,
  String? artwork,
  double durationSec = 0.0,
}) async {
  if (source.isEmpty || id.isEmpty) return null;
  try {
    final stored = <String, dynamic>{
      'source': source,
      'id': id,
      'title': title,
      'artist': artistName,
      'artwork': artwork,
      'duration_sec': durationSec,
    };
    final res = await trackFromJson(stored);
    if (res != null) return res;
  } catch (_) {}
  try {
    final res = await trackFromLink(
      source: source,
      id: id,
      title: title,
      artist: artistName,
      artwork: artwork,
    );
    if (res.durationSec <= 0 && durationSec > 0) {
      return Track(
        source: res.source,
        id: res.id,
        title: res.title,
        artist: res.artist,
        artwork: res.artwork ?? artwork,
        durationSec: durationSec,
        url: res.url,
      );
    }
    return res;
  } catch (_) {
    return null;
  }
}

/// Extracts up to [max] unique non-empty artwork URLs from [tracks].
List<String> extractCollectionArtworks(List<Track> tracks, {int max = 4}) {
  final out = <String>[];
  final seen = <String>{};
  for (final t in tracks) {
    final art = t.artwork?.trim();
    if (art != null && art.isNotEmpty && seen.add(art)) {
      out.add(art);
      if (out.length >= max) break;
    }
  }
  return out;
}

// ───────────────────────── Instant Local Generators ─────────────────────────

/// Most-played tracks from `waveContext(400)` / `listen_log_v1` in the last 30 days,
/// sorted descending by play count (tie-broken by most recent play).
Future<List<Track>> computeOnRepeatTracks() async {
  try {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final cutoff30d = nowMs - const Duration(days: 30).inMilliseconds;

    // Prefer raw `listen_log_v1` for exact 30-day timestamps; fall back to `waveContext(400)`.
    final counts = <String, int>{};
    final latestAt = <String, int>{};
    final meta = <String, Map<String, dynamic>>{};

    var usedTimestampedLog = false;
    try {
      final rawLog = await getSetting(key: 'listen_log_v1');
      if (rawLog != null && rawLog.trim().isNotEmpty) {
        final decoded = jsonDecode(rawLog);
        if (decoded is List && decoded.isNotEmpty) {
          usedTimestampedLog = true;
          var seq = 0;
          for (final item in decoded) {
            if (item is! Map) continue;
            final at = (item['at'] as num?)?.toInt() ?? 0;
            if (at > 0 && at < cutoff30d) continue;
            final src = (item['s'] as String? ?? '').trim();
            final tid = (item['i'] as String? ?? '').trim();
            if (src.isEmpty || tid.isEmpty) continue;
            final key = '$src:$tid';
            counts[key] = (counts[key] ?? 0) + 1;
            latestAt[key] = math.max(latestAt[key] ?? 0, at > 0 ? at : ++seq);
            meta[key] = {
              'source': src,
              'id': tid,
              'title': item['t'] as String? ?? '',
              'artist': item['a'] as String? ?? '',
              'artwork': item['w'] as String?,
              'duration_sec': (item['d'] as num?)?.toDouble() ?? 0.0,
            };
          }
        }
      }
    } catch (_) {}

    if (!usedTimestampedLog || counts.isEmpty) {
      final (recent, _) = await waveContext(400);
      var rank = recent.length;
      for (final e in recent) {
        final src = (e['source'] as String? ?? '').trim();
        final tid = (e['id'] as String? ?? '').trim();
        if (src.isEmpty || tid.isEmpty) continue;
        final key = '$src:$tid';
        counts[key] = (counts[key] ?? 0) + 1;
        latestAt[key] = math.max(latestAt[key] ?? 0, rank);
        meta.putIfAbsent(key, () => e);
        rank--;
      }
    }

    if (counts.isEmpty) return const [];

    final keys = counts.keys.toList()
      ..sort((a, b) {
        final cmp = (counts[b] ?? 0).compareTo(counts[a] ?? 0);
        if (cmp != 0) return cmp;
        return (latestAt[b] ?? 0).compareTo(latestAt[a] ?? 0);
      });

    final hydrated = await Future.wait<Track?>([
      for (final key in keys.take(36))
        _hydrateStoredTrack(
          source: meta[key]!['source'] as String? ?? '',
          id: meta[key]!['id'] as String? ?? '',
          title: meta[key]!['title'] as String? ?? '',
          artistName: meta[key]!['artist'] as String? ?? '',
          artwork: meta[key]!['artwork'] as String?,
          durationSec: (meta[key]!['duration_sec'] as num?)?.toDouble() ?? 0.0,
        ),
    ]);
    final out = <Track>[for (final t in hydrated) ?t].take(30).toList();
    return await filterWaveTracks(out);
  } catch (_) {
    return const [];
  }
}

/// «Esconderijo / Favoritas esquecidas»: tracks from `favorites()` that haven't been played
/// in the last 14 days (fallback: oldest favorites if all were played recently).
Future<List<Track>> computeTimeCapsuleTracks() async {
  try {
    final favs = await favorites();
    if (favs.isEmpty) return const [];

    final cutoff14d = DateTime.now().subtract(const Duration(days: 14));
    final cutoffMs = cutoff14d.millisecondsSinceEpoch;
    final recent14 = <String>{};

    try {
      final hist = await listenHistory();
      for (final (t, at) in hist) {
        if (!at.isBefore(cutoff14d)) {
          recent14.add('${t.source}:${t.id}');
        }
      }
    } catch (_) {}

    try {
      final rawLog = await getSetting(key: 'listen_log_v1');
      if (rawLog != null && rawLog.trim().isNotEmpty) {
        final decoded = jsonDecode(rawLog);
        if (decoded is List) {
          for (final item in decoded) {
            if (item is! Map) continue;
            final at = (item['at'] as num?)?.toInt() ?? 0;
            if (at >= cutoffMs) {
              final src = item['s'] as String? ?? '';
              final tid = item['i'] as String? ?? '';
              if (src.isNotEmpty && tid.isNotEmpty) {
                recent14.add('$src:$tid');
              }
            }
          }
        }
      }
    } catch (_) {}

    // Oldest favorites first (favorites() defaults to newest-first).
    final oldestFirst = favs.reversed.toList();
    final forgotten = [
      for (final t in oldestFirst)
        if (!recent14.contains('${t.source}:${t.id}')) t,
    ];

    final pool = forgotten.isNotEmpty
        ? forgotten
        : oldestFirst.take(math.max(1, (oldestFirst.length / 2).ceil())).toList();

    // Deterministic daily shuffle so «Esconderijo» feels fresh each day without jittering.
    final seed = _todayKey().hashCode ^ 0x5A17;
    final shuffled = List<Track>.of(pool)..shuffle(math.Random(seed));
    return await filterWaveTracks(shuffled.take(30).toList());
  } catch (_) {
    return const [];
  }
}

/// Time-of-day dynamic preset adapting to local hour:
/// - 06..10: Energia da manhã
/// - 11..16: Foco do dia
/// - 17..21: Chill da noite
/// - 22..05: Drive noturno
({String id, String title, String subtitle, int mood, Color c1, Color c2, IconData icon})
    currentMomentPreset([DateTime? now]) {
  final h = (now ?? DateTime.now()).hour;
  if (h >= 6 && h < 11) {
    return (
      id: 'moment_morning',
      title: tr('Energia da manhã'),
      subtitle: tr('Um começo leve e ritmo animado para a manhã'),
      mood: 2,
      c1: const Color(0xFFFF8A3D),
      c2: const Color(0xFFC82864),
      icon: Icons.wb_sunny_rounded,
    );
  }
  if (h >= 11 && h < 17) {
    return (
      id: 'moment_focus',
      title: tr('Foco do dia'),
      subtitle: tr('Fluxo tranquilo para tarefas e concentração'),
      mood: 3,
      c1: const Color(0xFF1A9E8F),
      c2: const Color(0xFF194B94),
      icon: Icons.headphones_rounded,
    );
  }
  if (h >= 17 && h < 22) {
    return (
      id: 'moment_evening',
      title: tr('Chill da noite'),
      subtitle: tr('Faixas aconchegantes para relaxar depois do dia'),
      mood: 3,
      c1: const Color(0xFF9333EA),
      c2: const Color(0xFFBE185D),
      icon: Icons.nights_stay_rounded,
    );
  }
  return (
    id: 'moment_night',
    title: tr('Drive noturno'),
    subtitle: tr('Som profundo e as luzes da cidade à noite'),
    mood: 4,
    c1: const Color(0xFF4B36B8),
    c2: const Color(0xFF140E33),
    icon: Icons.dark_mode_rounded,
  );
}

// ───────────────────────── Flagship Personal Mixes ─────────────────────────

/// Builds the 6 flagship editorial collections for «Feito para você».
/// Instant local tracks & today's cached tracks/artworks are hydrated immediately
/// without blocking on network requests.
Future<List<WaveCollection>> buildPersonalMixes() async {
  final moment = currentMomentPreset();

  final bestResults = await Future.wait<({List<Track> tracks, bool isFreshToday})>([
    peekBestCachedMix('daily')
        .catchError((_) => (tracks: const <Track>[], isFreshToday: false)),
    peekBestCachedMix('dejavu')
        .catchError((_) => (tracks: const <Track>[], isFreshToday: false)),
    peekBestCachedMix('fresh')
        .catchError((_) => (tracks: const <Track>[], isFreshToday: false)),
    peekBestCachedMix(moment.id)
        .catchError((_) => (tracks: const <Track>[], isFreshToday: false)),
    peekBestCachedMix('energy_wave')
        .catchError((_) => (tracks: const <Track>[], isFreshToday: false)),
    peekBestCachedMix('calm_flow')
        .catchError((_) => (tracks: const <Track>[], isFreshToday: false)),
    peekBestCachedMix('deep_mood')
        .catchError((_) => (tracks: const <Track>[], isFreshToday: false)),
    peekBestCachedMix('dark_wave')
        .catchError((_) => (tracks: const <Track>[], isFreshToday: false)),
  ]);

  final localResults = await Future.wait<List<Track>>([
    computeOnRepeatTracks().catchError((_) => const <Track>[]),
    computeTimeCapsuleTracks().catchError((_) => const <Track>[]),
    favorites().catchError((_) => const <Track>[]),
    cachedWave().catchError((_) => const <Track>[]),
  ]);

  final dailyBest = bestResults[0];
  final dejavuBest = bestResults[1];
  final freshBest = bestResults[2];
  final momentBest = bestResults[3];

  final dailySeed = dailyBest.tracks;
  final dejavuSeed = dejavuBest.tracks;
  final onRepeatSeed = localResults[0];
  final capsuleSeed = localResults[1];
  final freshSeed = freshBest.tracks;
  final momentSeed = momentBest.tracks;
  final favs = localResults[2];
  final cached = localResults[3];

  // Fallback artwork slices from local library so uncached mixes still look lush.
  final fallbackPool = <String>[
    ...extractCollectionArtworks(favs, max: 12),
    ...extractCollectionArtworks(cached, max: 12),
  ];
  final uniqueFallback = <String>[];
  final seenArt = <String>{};
  for (final u in fallbackPool) {
    if (seenArt.add(u)) uniqueFallback.add(u);
  }

  List<String> artsFor(List<Track> seed, int offset) {
    final direct = extractCollectionArtworks(seed, max: 4);
    if (direct.isNotEmpty) return direct;
    if (uniqueFallback.isEmpty) return const [];
    final slice = <String>[];
    for (var i = 0; i < math.min(4, uniqueFallback.length); i++) {
      slice.add(uniqueFallback[(offset + i) % uniqueFallback.length]);
    }
    return slice;
  }

  Future<List<Track>> loadDaily() => _loadDailyCachedMix('daily', () async {
        final wave = await smartWave(characterOverride: 0, stateless: true)
            .catchError((_) => const <Track>[]);
        final localFavs = await favorites().catchError((_) => const <Track>[]);
        if (wave.isEmpty) return localFavs.take(25).toList();
        if (localFavs.isEmpty) return wave;
        // Blend 80% balanced wave with 20% familiar taste anchors.
        final rnd = math.Random(_todayKey().hashCode ^ 0x11);
        final favPick = List<Track>.of(localFavs)..shuffle(rnd);
        final out = <Track>[];
        final seen = <String>{};
        var wi = 0;
        var fi = 0;
        while (out.length < 30 && (wi < wave.length || fi < favPick.length)) {
          for (var k = 0; k < 4 && wi < wave.length && out.length < 30; k++, wi++) {
            final t = wave[wi];
            if (seen.add('${t.source}:${t.id}')) out.add(t);
          }
          if (fi < favPick.length && out.length < 30) {
            final t = favPick[fi++];
            if (seen.add('${t.source}:${t.id}')) out.add(t);
          }
        }
        return out;
      });

  Future<List<Track>> loadDejavu() => _loadDailyCachedMix('dejavu', () async {
        final wave = await smartWave(characterOverride: 2, stateless: true)
            .catchError((_) => const <Track>[]);
        if (wave.isNotEmpty) return wave;
        return await smartWave(stateless: true).catchError((_) => const <Track>[]);
      });

  Future<List<Track>> loadOnRepeat() async {
    final local = await computeOnRepeatTracks();
    if (local.length >= 6) return local;
    final favList = await favorites().catchError((_) => const <Track>[]);
    final seen = {for (final t in local) '${t.source}:${t.id}'};
    final merged = [
      ...local,
      for (final f in favList)
        if (seen.add('${f.source}:${f.id}')) f,
    ];
    if (merged.isNotEmpty) return merged.take(30).toList();
    return await smartWave(characterOverride: 1, stateless: true)
        .catchError((_) => const <Track>[]);
  }

  Future<List<Track>> loadCapsule() async {
    final local = await computeTimeCapsuleTracks();
    if (local.isNotEmpty) return local;
    final favList = await favorites().catchError((_) => const <Track>[]);
    if (favList.isNotEmpty) return favList.reversed.take(30).toList();
    return await smartWave(characterOverride: 1, stateless: true)
        .catchError((_) => const <Track>[]);
  }

  Future<List<Track>> loadFresh() => _loadDailyCachedMix('fresh', () async {
        final fresh = await smartWave(freshOnly: true, stateless: true)
            .catchError((_) => const <Track>[]);
        if (fresh.isNotEmpty) return fresh;
        return await smartWave(characterOverride: 2, stateless: true)
            .catchError((_) => const <Track>[]);
      });

  Future<List<Track>> loadMoment() => _loadDailyCachedMix(moment.id, () async {
        final tracks = await smartWave(moodOverride: moment.mood, stateless: true)
            .catchError((_) => const <Track>[]);
        if (tracks.isNotEmpty) return tracks;
        return await smartWave(stateless: true).catchError((_) => const <Track>[]);
      });

  Future<List<Track>> loadMoodMix(String id, int moodId) =>
      _loadDailyCachedMix(id, () async {
        final tracks = await smartWave(moodOverride: moodId, stateless: true)
            .catchError((_) => const <Track>[]);
        if (tracks.isNotEmpty) return tracks;
        return await smartWave(stateless: true).catchError((_) => const <Track>[]);
      });

  final energyBest = bestResults[4];
  final calmBest = bestResults[5];
  final deepBest = bestResults[6];
  final darkBest = bestResults[7];
  final energySeed = energyBest.tracks;
  final calmSeed = calmBest.tracks;
  final deepSeed = deepBest.tracks;
  final darkSeed = darkBest.tracks;

  return [
    WaveCollection(
      id: 'daily',
      title: tr('Playlist do dia'),
      subtitle: tr('Um equilíbrio novo dos seus gostos para hoje'),
      kicker: tr('Mix do dia'),
      accentColor: const Color(0xFF7B5CFF),
      secondaryColor: const Color(0xFF2B1768),
      icon: Icons.auto_awesome_rounded,
      seedTracks: dailySeed,
      artworks: artsFor(dailySeed, 0),
      loader: loadDaily,
      more: () => smartWave(characterOverride: 0, stateless: true),
      isWave: true,
      badge: tr('Atualizado todos os dias'),
      needsRefresh: !dailyBest.isFreshToday,
    ),
    WaveCollection(
      id: 'dejavu',
      title: tr('Déjà vu'),
      subtitle: tr('Faixas desconhecidas que você vai curtir'),
      kicker: tr('Descobertas'),
      accentColor: const Color(0xFF00BFA6),
      secondaryColor: const Color(0xFF0A4A57),
      icon: Icons.explore_rounded,
      seedTracks: dejavuSeed,
      artworks: artsFor(dejavuSeed, 2),
      loader: loadDejavu,
      more: () => smartWave(characterOverride: 2, stateless: true),
      isWave: true,
      badge: tr('Nomes novos'),
      needsRefresh: !dejavuBest.isFreshToday,
    ),
    WaveCollection(
      id: 'on_repeat',
      title: tr('No repeat'),
      subtitle: tr('As faixas que você mais tocou'),
      kicker: tr('Seus hits'),
      accentColor: const Color(0xFFFF5E62),
      secondaryColor: const Color(0xFF7F1634),
      icon: Icons.repeat_rounded,
      seedTracks: onRepeatSeed,
      artworks: artsFor(onRepeatSeed, 1),
      loader: loadOnRepeat,
      more: () => smartWave(characterOverride: 1, stateless: true),
      isWave: true,
    ),
    WaveCollection(
      id: 'capsule',
      title: tr('Esconderijo'),
      subtitle: tr('Faixas favoritas que você não toca há tempos'),
      kicker: tr('Favoritas esquecidas'),
      accentColor: const Color(0xFFF59E0B),
      secondaryColor: const Color(0xFF78280F),
      icon: Icons.diamond_rounded,
      seedTracks: capsuleSeed,
      artworks: artsFor(capsuleSeed, 3),
      loader: loadCapsule,
      more: () => smartWave(characterOverride: 1, stateless: true),
      isWave: true,
    ),
    WaveCollection(
      id: 'fresh',
      title: tr('Estreias'),
      subtitle: tr('Novidades nos seus gêneros favoritos'),
      kicker: tr('Lançamentos recentes'),
      accentColor: const Color(0xFFD946EF),
      secondaryColor: const Color(0xFF4A148C),
      icon: Icons.new_releases_rounded,
      seedTracks: freshSeed,
      artworks: artsFor(freshSeed, 4),
      loader: loadFresh,
      more: () => smartWave(freshOnly: true, stateless: true),
      isWave: true,
      badge: tr('Novidades'),
      needsRefresh: !freshBest.isFreshToday,
    ),
    WaveCollection(
      id: moment.id,
      title: moment.title,
      subtitle: moment.subtitle,
      kicker: tr('Para o momento'),
      accentColor: moment.c1,
      secondaryColor: moment.c2,
      icon: moment.icon,
      seedTracks: momentSeed,
      artworks: artsFor(momentSeed, 5),
      loader: loadMoment,
      more: () => smartWave(moodOverride: moment.mood, stateless: true),
      isWave: true,
      needsRefresh: !momentBest.isFreshToday,
    ),
    WaveCollection(
      id: 'energy_wave',
      title: tr('Energia'),
      subtitle: tr('Faixas animadas para movimento e energia'),
      kicker: tr('Humor'),
      accentColor: const Color(0xFFF97316),
      secondaryColor: const Color(0xFF7C2D12),
      icon: Icons.bolt_rounded,
      seedTracks: energySeed,
      artworks: artsFor(energySeed, 6),
      loader: () => loadMoodMix('energy_wave', 2),
      more: () => smartWave(moodOverride: 2, stateless: true),
      isWave: true,
      needsRefresh: !energyBest.isFreshToday,
    ),
    WaveCollection(
      id: 'calm_flow',
      title: tr('Fluxo calmo'),
      subtitle: tr('Som suave para foco e descanso'),
      kicker: tr('Humor'),
      accentColor: const Color(0xFF38BDF8),
      secondaryColor: const Color(0xFF0C4A6E),
      icon: Icons.spa_rounded,
      seedTracks: calmSeed,
      artworks: artsFor(calmSeed, 7),
      loader: () => loadMoodMix('calm_flow', 3),
      more: () => smartWave(moodOverride: 3, stateless: true),
      isWave: true,
      needsRefresh: !calmBest.isFreshToday,
    ),
    WaveCollection(
      id: 'deep_mood',
      title: tr('Nas profundezas'),
      subtitle: tr('Faixas atmosféricas e emotivas para o clima'),
      kicker: tr('Humor'),
      accentColor: const Color(0xFF6366F1),
      secondaryColor: const Color(0xFF1E1B4B),
      icon: Icons.water_drop_rounded,
      seedTracks: deepSeed,
      artworks: artsFor(deepSeed, 8),
      loader: () => loadMoodMix('deep_mood', 1),
      more: () => smartWave(moodOverride: 1, stateless: true),
      isWave: true,
      needsRefresh: !deepBest.isFreshToday,
    ),
    WaveCollection(
      id: 'dark_wave',
      title: tr('Onda sombria'),
      subtitle: tr('Som sombrio, denso e hipnótico'),
      kicker: tr('Humor'),
      accentColor: const Color(0xFF94A3B8),
      secondaryColor: const Color(0xFF0F172A),
      icon: Icons.dark_mode_rounded,
      seedTracks: darkSeed,
      artworks: artsFor(darkSeed, 9),
      loader: () => loadMoodMix('dark_wave', 4),
      more: () => smartWave(moodOverride: 4, stateless: true),
      isWave: true,
      needsRefresh: !darkBest.isFreshToday,
    ),
  ];
}

/// Silently pre-warms today's «Feito para você» daily mixes in the background
/// after Home renders, so clicking ANY tile opens and plays in 0ms.
void schedulePrewarmPersonalMixes(List<WaveCollection> mixes) {
  if (_isWidgetTest()) return;
  final today = _todayKey();
  final dayKey = '$today:${currentMomentPreset().id}';
  if (_prewarmedDays.contains(dayKey)) return;

  final targets = [
    for (final m in mixes)
      if (m.needsRefresh && m.id != 'on_repeat' && m.id != 'capsule') m,
  ];
  if (targets.isEmpty) {
    _prewarmedDays.add(dayKey);
    return;
  }

  _prewarmTimer?.cancel();
  _prewarmTimer = Timer(const Duration(milliseconds: 1200), () {
    _prewarmTimer = null;
    if (_prewarmedDays.contains(dayKey)) return;
    _prewarmedDays.add(dayKey);
    unawaited(() async {
      // Pre-warm shared local candidate pool once first so all mixes reuse it in 0ms.
      await fastLocalRelatedPool(
        target: 28,
        maxWait: const Duration(milliseconds: 1100),
      ).catchError((_) => const <Track>[]);
      // Order `daily` and `moment` first (most tapped), then `dejavu` and `fresh` 1-by-1.
      targets.sort((a, b) {
        int rank(String id) => id == 'daily'
            ? 0
            : (id.startsWith('moment_') ? 1 : (id == 'dejavu' ? 2 : 3));
        return rank(a.id).compareTo(rank(b.id));
      });
      for (final col in targets) {
        final alreadyFresh = await peekDailyCachedMix(col.id);
        if (alreadyFresh.isNotEmpty) continue;
        await col.loader().catchError((_) => const <Track>[]);
        final inflight = _mixInFlight[col.id];
        if (inflight != null) {
          await inflight.catchError((_) => const <Track>[]);
        }
      }
    }());
  });
}

// ───────────────────────── Recommended Artists Builder ─────────────────────────

/// Builds the «Artistas para você» shelf mixing `topArtists()`, `followed()` and
/// artists of the last wave the person does not know yet.
Future<List<WaveArtistPick>> buildRecommendedArtists({
  List<Track> fallbackTracks = const [],
}) async {
  final seen = <String>{};
  final out = <WaveArtistPick>[];
  final followedMap = <String, ({String source, String? avatar})>{};
  var followedList = const <dynamic>[];

  try {
    final flw = await followed();
    followedList = flw;
    for (final f in flw) {
      final norm = f.name.trim().toLowerCase();
      if (norm.isNotEmpty) {
        followedMap[norm] = (source: f.source, avatar: f.avatar);
      }
    }
  } catch (_) {}

  void addPick({
    required String name,
    required String subtitle,
    String? source,
    String? avatar,
    bool isSimilar = false,
  }) {
    final clean = name.trim();
    if (clean.isEmpty) return;
    final norm = clean.toLowerCase();
    if (!seen.add(norm)) return;
    final flw = followedMap[norm];
    out.add(
      WaveArtistPick(
        name: clean,
        subtitle: subtitle,
        source: source ?? flw?.source,
        avatarUrl: avatar ?? flw?.avatar,
        isSimilar: isSimilar,
      ),
    );
  }

  // 1. Top artists from local stats.
  try {
    final top = await topArtists(limit: 8);
    for (final (name, _) in top) {
      addPick(name: name, subtitle: tr('Seu top'));
    }
  } catch (_) {}

  // 2. Unknown artists of the last wave, between the known ones.
  try {
    var insertAt = math.min(2, out.length);
    var added = 0;
    for (final t in await readSavedSmartWaveCache()) {
      if (added == 6) break;
      final name = t.artist.split(',').first.trim();
      final norm = name.toLowerCase();
      if (name.isEmpty || followedMap.containsKey(norm) || !seen.add(norm)) continue;
      out.insert(
        insertAt,
        WaveArtistPick(name: name, subtitle: tr('Descobertas'), source: t.source, isSimilar: true),
      );
      insertAt = math.min(insertAt + 2, out.length);
      added++;
    }
  } catch (_) {}

  // 3. Followed artists not already listed (reuse single query from step 0).
  for (final f in followedList.take(8)) {
    addPick(
      name: f.name as String,
      subtitle: tr('Seguindo'),
      source: f.source as String?,
      avatar: f.avatar as String?,
    );
  }

  // 4. Derive from fallback tracks (e.g. wave / favorites) if still sparse.
  if (out.length < 4 && fallbackTracks.isNotEmpty) {
    for (final t in fallbackTracks) {
      if (out.length >= 8) break;
      final primary = t.artist.split(RegExp(r',|&|feat\.|ft\.', caseSensitive: false)).first.trim();
      if (primary.isNotEmpty) {
        addPick(name: primary, subtitle: tr('Para você'), source: t.source);
      }
    }
  }

  return out.take(14).toList();
}

/// Safe lazy avatar resolver that skips network lookups under widget tests.
Future<String?> safeLookupArtistAvatar(String name) async {
  if (_isWidgetTest() || name.trim().isEmpty) return null;
  try {
    return await lookupArtistAvatar(name);
  } catch (_) {
    return null;
  }
}

/// Loads local user playlists sorted with most populated / recent first (skipping empty).
Future<List<PlaylistInfo>> loadQuickAccessPlaylists({int minTracks = 2, int limit = 3}) async {
  try {
    final all = await playlists();
    final eligible = [
      for (final p in all)
        if (p.tracks.length >= minTracks) p,
    ];
    return eligible.take(limit).toList();
  } catch (_) {
    return const [];
  }
}

// ───────────────────────── Playback & Navigation Helpers ─────────────────────────

/// Loads (if needed) and starts playing [col] immediately, with infinite wave
/// continuation when [WaveCollection.more] is set.
Future<void> playWaveCollection(
  BuildContext context,
  WaveCollection col, {
  bool shuffle = false,
}) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final handler = _safeAudio();
  try {
    // Check live memory cache first so even a slightly older WaveCollection snapshot gets 0ms hits!
    final cached = await peekBestCachedMix(col.id);
    List<Track> tracks;
    if (cached.tracks.isNotEmpty) {
      tracks = cached.tracks;
      if (!cached.isFreshToday) {
        unawaited(col.loader().catchError((_) => const <Track>[]));
      }
    } else if (col.seedTracks.isNotEmpty) {
      tracks = col.seedTracks;
      if (col.needsRefresh) {
        unawaited(col.loader().catchError((_) => const <Track>[]));
      }
    } else {
      tracks = await col.loader();
    }
    if (tracks.isEmpty) {
      messenger?.showSnackBar(
        SnackBar(content: Text(tr('Não foi possível montar a seleção — verifique a internet'))),
      );
      return;
    }
    if (handler != null) {
      await handler.playList(
        tracks,
        0,
        shuffle: shuffle,
        more: col.more,
        wave: col.isWave,
      );
    }
  } catch (_) {
    messenger?.showSnackBar(
      SnackBar(content: Text(tr('Não foi possível montar a seleção — verifique a internet'))),
    );
  }
}

/// Starts an instant artist radio wave seeded from [artistName]'s tracks.
Future<void> playArtistWave(
  BuildContext context,
  String artistName, {
  String? source,
}) async {
  final clean = artistName.trim();
  if (clean.isEmpty) return;
  final messenger = ScaffoldMessenger.maybeOf(context);
  final handler = _safeAudio();
  messenger?.showSnackBar(
    SnackBar(
      content: Text(tr('Iniciando a onda: {name}').replaceAll('{name}', clean)),
      duration: const Duration(seconds: 2),
    ),
  );
  try {
    final primarySrc = normalizeArtistSource(source);
    List<Track> tracks = const [];
    try {
      final a = await loadArtist(source: primarySrc, name: clean)
          .timeout(const Duration(seconds: 6));
      tracks = a.tracks;
    } catch (_) {}
    if (tracks.isEmpty) {
      for (final altSrc in const ['soundcloud', 'youtube']) {
        if (altSrc == primarySrc) continue;
        try {
          final a = await artist(source: altSrc, name: clean)
              .timeout(const Duration(seconds: 6));
          if (a.tracks.isNotEmpty) {
            tracks = a.tracks;
            break;
          }
        } catch (_) {}
      }
    }
    if (tracks.isEmpty) {
      tracks = await searchIn(query: clean, source: 'all')
          .timeout(const Duration(seconds: 6))
          .catchError((_) => const <Track>[]);
    }
    tracks = await filterWaveTracks(tracks);
    if (tracks.isEmpty) {
      messenger?.showSnackBar(
        SnackBar(content: Text(tr('Não foi possível montar a seleção — verifique a internet'))),
      );
      return;
    }
    final seed = tracks.first;
    Future<List<Track>> moreRadio() async {
      return await filterWaveTracks(
        await related(source: seed.source, id: seed.id)
            .catchError((_) => const <Track>[]),
      );
    }

    if (handler != null) {
      await handler.playList(tracks, 0, more: moreRadio, wave: false);
    }
  } catch (_) {
    messenger?.showSnackBar(
      SnackBar(content: Text(tr('Não foi possível montar a seleção — verifique a internet'))),
    );
  }
}

/// Creates a local playlist from [tracks], bumps [playlistsVersion], and shows a confirmation SnackBar. Returns the created [PlaylistInfo]
/// or `null` if [tracks] is empty or creation failed.
Future<PlaylistInfo?> saveCollectionAsPlaylistWithResult(
  BuildContext context,
  String title,
  List<Track> tracks,
) async {
  if (tracks.isEmpty) return null;
  final messenger = ScaffoldMessenger.maybeOf(context);
  try {
    final p = await createPlaylist(name: title);
    await addTracksToPlaylist(id: p.id, tracks: tracks);
    playlistsVersion.value++;
    unawaited(
      OfflineManager.instance.onTracksAddedToPlaylist(
        tracks,
        playlistId: p.id,
        playlistName: p.name,
      ),
    );
    messenger?.showSnackBar(
      SnackBar(
        content: Text(
          tr('Playlist «{name}» salva na biblioteca').replaceAll('{name}', title),
        ),
      ),
    );
    return p;
  } catch (_) {
    messenger?.showSnackBar(
      SnackBar(content: Text(tr('Não foi possível salvar'))),
    );
    return null;
  }
}

/// Opens [col] inline on Desktop (via `DesktopNavController.openCollectionView`)
/// or pushes [WaveCollectionPage] on Mobile.
void openWaveCollection(BuildContext context, WaveCollection col) {
  final nav = DesktopNavScope.peek(context);
  if (nav != null) {
    nav.openCollectionView(col);
    return;
  }
  Navigator.of(context).push<void>(
    MaterialPageRoute<void>(builder: (_) => WaveCollectionPage(collection: col)),
  );
}
