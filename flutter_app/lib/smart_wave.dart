// «Minha Onda», built on this computer: radios of the liked and recent songs, turned
// by mood, character and new releases, without the songs and artists the person hid.
import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' show SnackBar, Text;

import 'artist_avatars.dart' show lookupArtistAvatar;
import 'client_album_resolver.dart' show catalogGetJson, fetchArtistAlbums, resolveAlbumBySummary;
import 'history.dart' show waveContext;
import 'i18n.dart' show tr;
import 'main.dart' show audio;
import 'new_releases.dart' show isRecentRelease;
import 'search_source_preset.dart' show loadArtist;
import 'spotify_mode.dart' show isEpisode, spotifyActive, spotifyLikes;
import 'src/rust/api/core.dart';
import 'src/rust/api/library.dart'
    show
        favorites,
        followed,
        getSetting,
        isFavorite,
        likeTracks,
        myWave,
        notInterested,
        setSetting,
        toggleFavorite,
        topArtists,
        unlikeTracks;
import 'src/rust/api/spotify.dart' show spotifyMatch, spotifyOpen, spotifySearch, spotifySetLiked;

class WaveStreakState {
  const WaveStreakState({this.streak = 0, this.best = 0});

  final int streak;
  final int best;
}

class WaveBanEntry {
  const WaveBanEntry({required this.ak, required this.name});
  final String ak;
  final String name;
}

class WaveArtistSuggestion {
  const WaveArtistSuggestion({
    required this.name,
    required this.ak,
    required this.source,
    this.avatar,
    required this.followed,
    required this.reason,
  });

  final String name;
  final String ak;
  final String source;
  final String? avatar;
  final bool followed;
  final String reason;

  WaveArtistSuggestion copyWith({bool? followed, String? reason, String? avatar}) => WaveArtistSuggestion(
        name: name,
        ak: ak,
        source: source,
        avatar: avatar ?? this.avatar,
        followed: followed ?? this.followed,
        reason: reason ?? this.reason,
      );
}

/// Persistent & live wave controls / telemetry.
final ValueNotifier<int> waveMood = ValueNotifier(0); // 0=qualquer, 1=triste, 2=animado, 3=calmo, 4=sombrio
final ValueNotifier<int> waveCharacter = ValueNotifier(0); // 0=tudo, 1=favoritas, 2=desconhecido, 3=popular
final ValueNotifier<bool> waveDurationFilter = ValueNotifier(true);
final ValueNotifier<bool> waveShowStreak = ValueNotifier(false);

final ValueNotifier<int> waveListenedCount = ValueNotifier(0);
final ValueNotifier<WaveStreakState> waveStreak = ValueNotifier(const WaveStreakState());
final ValueNotifier<List<WaveBanEntry>> waveBans = ValueNotifier(const []);

Future<void> initWaveSettings() async {
  try {
    final m = int.tryParse(await getSetting(key: 'wave_mood_v1') ?? '') ?? 0;
    waveMood.value = m.clamp(0, 4);
    final c = int.tryParse(await getSetting(key: 'wave_character_v1') ?? '') ?? 0;
    waveCharacter.value = c.clamp(0, 3);
    waveDurationFilter.value = (await getSetting(key: 'wave_dur_filter_v1')) != '0';
    waveShowStreak.value = (await getSetting(key: 'wave_show_streak_v1')) == '1';
    final [streak, best] =
        (await getSetting(key: _streakKey) ?? '0,0').split(',').map(int.parse).toList();
    waveStreak.value = WaveStreakState(streak: streak, best: best);
    waveBans.value = [
      for (final name in jsonDecode(await getSetting(key: _bansKey) ?? '[]') as List)
        WaveBanEntry(ak: _primaryArtistNorm(name as String), name: name),
    ];
    await refreshWaveState();
  } catch (_) {}
}

Future<void> setWaveMood(int v) async {
  final c = v.clamp(0, 4);
  waveMood.value = c;
  try {
    await setSetting(key: 'wave_mood_v1', value: '$c');
  } catch (_) {}
}

Future<void> setWaveCharacter(int v) async {
  final c = v.clamp(0, 3);
  waveCharacter.value = c;
  try {
    await setSetting(key: 'wave_character_v1', value: '$c');
  } catch (_) {}
}

Future<void> setWaveDurationFilter(bool v) async {
  waveDurationFilter.value = v;
  try {
    await setSetting(key: 'wave_dur_filter_v1', value: v ? '1' : '0');
  } catch (_) {}
}

Future<void> setWaveShowStreak(bool v) async {
  waveShowStreak.value = v;
  try {
    await setSetting(key: 'wave_show_streak_v1', value: v ? '1' : '0');
  } catch (_) {}
}

const _streakKey = 'wave_streak_v1';
const _bansKey = 'wave_bans_v1';

/// How many listens the wave can learn from.
Future<void> refreshWaveState() async {
  waveListenedCount.value = (await waveContext(0)).$2.length;
}

void _pruneBannedArtistsFromQueue(List<WaveBanEntry> bans) {
  if (bans.isEmpty) return;
  final norms = <String>{
    for (final b in bans)
      if (_primaryArtistNorm(b.name).isNotEmpty) _primaryArtistNorm(b.name),
  };
  if (norms.isEmpty) return;
  try {
    if (audio.isWave) {
      unawaited(
        audio.removeUpcomingWhere(
          (t) => norms.contains(_primaryArtistNorm(t.artist)),
        ),
      );
    } else {
      audio.removePendingWhere(
        (t) => norms.contains(_primaryArtistNorm(t.artist)),
      );
    }
  } catch (_) {}
}

Future<Set<String>> _hiddenTracks() async {
  try {
    return {
      for (final line in (await getSetting(key: 'flutter_not_interested_v1') ?? '').split('\n'))
        if (line.trim().isNotEmpty) line.trim(),
    };
  } catch (_) {
    return {};
  }
}

Set<String> _bannedNorms() => {
      for (final b in waveBans.value)
        if (_primaryArtistNorm(b.name).isNotEmpty) _primaryArtistNorm(b.name),
    };

/// Filters out tracks marked «Não tenho interesse» (`nope`) or by banned artists.
Future<List<Track>> filterWaveTracks(List<Track> tracks) async {
  if (tracks.isEmpty) return tracks;
  final hidden = await _hiddenTracks();
  final banned = _bannedNorms();
  if (hidden.isEmpty && banned.isEmpty) return tracks;
  return [
    for (final t in tracks)
      if (!hidden.contains('${t.source}:${t.id}') && !banned.contains(_primaryArtistNorm(t.artist))) t,
  ];
}

String _primaryArtistNorm(String artist) {
  var s = artist.trim().toLowerCase().replaceAll('ё', 'е');
  for (final sep in const [',', ';', ' & ', ' feat.', ' feat ', ' ft.', ' ft ', ' featuring ', ' vs.', ' x ', ' × ']) {
    final i = s.indexOf(sep);
    if (i > 0) s = s.substring(0, i);
  }
  return s.replaceAll(RegExp(r'\s+'), ' ').trim();
}

/// Counts songs of the wave heard one after another; a skip starts over.
void recordWaveOutcome(String outcome, {required bool inWave}) {
  waveListenedCount.value += outcome == 'complete' ? 1 : 0;
  if (!inWave || outcome == 'partial') return;
  final old = waveStreak.value;
  final next = outcome == 'complete' ? old.streak + 1 : 0;
  waveStreak.value = WaveStreakState(streak: next, best: math.max(old.best, next));
  unawaited(
    setSetting(key: _streakKey, value: '$next,${waveStreak.value.best}').catchError((_) {}),
  );
}

/// Liked in the app or, while Spotify mode is on, on the Spotify account.
Future<bool> isTrackLiked(Track t) async =>
    spotifyLikes.contains('${t.source}:${t.id}') || await isFavorite(source: t.source, id: t.id);

/// The `source:id` keys of every liked song, given the app's own [favs].
Set<String> likedKeysWith(Iterable<Track> favs) =>
    {for (final t in favs) '${t.source}:${t.id}', ...spotifyLikes};

/// The Spotify ids of [tracks], without the songs Spotify does not have.
Future<Set<String>> spotifyTrackIds(List<Track> tracks) async {
  final ids = <String>{};
  for (final t in tracks) {
    if (t.source == 'local' || isEpisode(t)) continue;
    final id = t.source == 'spotify' ? t.id : await spotifyMatch(source: t.source, id: t.id);
    if (id != null) ids.add(id);
  }
  return ids;
}

/// Likes or unlikes songs in the app and, while Spotify mode is on, on the
/// Spotify account first: when that fails nothing changes. Songs Spotify does
/// not have (local files too) only change in the app.
Future<void> setTracksLiked(List<Track> tracks, bool liked) async {
  if (spotifyActive.value) {
    final ids = await spotifyTrackIds(tracks);
    if (ids.isNotEmpty) {
      await spotifySetLiked(ids: ids.toList(), liked: liked);
      final keys = {for (final id in ids) 'spotify:$id'};
      spotifyLikes = liked ? {...spotifyLikes, ...keys} : spotifyLikes.difference(keys);
    }
  }
  await (liked ? likeTracks(tracks: tracks) : unlikeTracks(tracks: tracks));
}

Future<void> _lastToggle = Future.value();

/// One at a time: a second click must see what the first one did.
Future<bool> _toggleWithSpotify(Track t) {
  final run = _lastToggle.then((_) async {
    final liked = !await isTrackLiked(t);
    await setTracksLiked([t], liked);
    return liked;
  });
  _lastToggle = run.then<void>((_) {}, onError: (_) {});
  return run;
}

/// Toggles the like in the app and on Spotify; returns whether it is liked now.
Future<bool> toggleTrackFavoriteWithWave(Track t) async {
  if (isEpisode(t)) {
    audio.messenger?.showSnackBar(SnackBar(content: Text(tr('Só músicas podem ser curtidas'))));
    return false;
  }
  if (!spotifyActive.value) return toggleFavorite(track: t);
  try {
    return await _toggleWithSpotify(t);
  } catch (e) {
    debugPrint('spotify like: $e');
    audio.messenger?.showSnackBar(
      SnackBar(content: Text(tr('Não foi possível mudar a curtida no Spotify'))),
    );
    rethrow;
  }
}

/// Marks a track as «Não tenho interesse».
Future<void> markTrackNotInterested(Track t, {bool? inWave}) async {
  audio.suppressFinalizeFor(t);
  await notInterested(source: t.source, id: t.id);
  recordWaveOutcome('dislike', inWave: inWave ?? audio.isWave);
}

Future<void> _saveBans(List<WaveBanEntry> bans) async {
  await setSetting(key: _bansKey, value: jsonEncode([for (final b in bans) b.name]));
  waveBans.value = bans;
  clearLocalWaveCandidatePool();
}

/// Hides [artist] from «Minha Onda» until [unbanWaveArtist].
Future<void> banWaveArtist(String artist) async {
  final ak = _primaryArtistNorm(artist);
  if (ak.isEmpty || waveBans.value.any((b) => b.ak == ak)) return;
  await _saveBans([...waveBans.value, WaveBanEntry(ak: ak, name: artist.trim())]);
  _pruneBannedArtistsFromQueue(waveBans.value);
}

Future<void> unbanWaveArtist(String ak) =>
    _saveBans([for (final b in waveBans.value) if (b.ak != ak) b]);

/// «Agitar a onda»: the next batch starts from other songs.
void shakeSmartWave() => clearLocalWaveCandidatePool();

/// «Artistas favoritos»: the followed ones, the most played, artists of the last wave
/// and, for a new library, the most popular ones. With a [query], a search.
Future<({List<WaveArtistSuggestion> artists, int followedCount})> fetchWaveArtistSuggestions({
  String query = '',
  int limit = 28,
}) async {
  final mine = await followed();
  final followedNorms = {for (final f in mine) _primaryArtistNorm(f.name)};
  final out = <String, WaveArtistSuggestion>{};
  void add(String name, String reason, {String source = '', String? avatar}) {
    final ak = _primaryArtistNorm(name);
    if (ak.isEmpty || out.length >= limit) return;
    out.putIfAbsent(
      ak,
      () => WaveArtistSuggestion(
        name: name.trim(),
        ak: ak,
        source: source,
        avatar: avatar,
        followed: followedNorms.contains(ak),
        reason: followedNorms.contains(ak) ? tr('Selecionado') : reason,
      ),
    );
  }

  Future<void> addDeezer(String path, Map<String, String> params, String reason) async {
    final j = await catalogGetJson(Uri.https('api.deezer.com', path, params));
    for (final a in (j?['data'] as List? ?? const []).whereType<Map>()) {
      add('${a['name'] ?? ''}', reason, avatar: a['picture_medium'] as String?);
    }
  }

  final q = query.trim();
  if (q.isNotEmpty) {
    if (spotifyActive.value) {
      for (final a in (await spotifySearch(query: q)).artists) {
        add(a.name, '', source: 'spotify', avatar: a.artwork);
      }
    } else {
      await addDeezer('/search/artist', {'q': q, 'limit': '$limit'}, '');
    }
  } else {
    for (final f in mine) {
      add(f.name, '', source: f.source, avatar: f.avatar);
    }
    for (final (name, _) in await topArtists(limit: 12)) {
      add(name, tr('Seu top'));
    }
    for (final t in await readSavedSmartWaveCache()) {
      add(t.artist.split(',').first, tr('Descobertas'), source: t.source);
    }
    if (out.length < limit) {
      await addDeezer('/chart/0/artists', {'limit': '$limit'}, tr('Popular'));
    }
  }
  final artists = await Future.wait([
    for (final s in out.values)
      s.avatar != null
          ? Future.value(s)
          : lookupArtistAvatar(s.name, source: s.source.isEmpty ? null : s.source)
              .timeout(const Duration(seconds: 3))
              .then((avatar) => s.copyWith(avatar: avatar))
              .catchError((_) => s),
  ]);
  return (artists: artists, followedCount: followedNorms.length);
}

bool matchesArtistName(String a, String b) =>
    _primaryArtistNorm(a).isNotEmpty && _primaryArtistNorm(a) == _primaryArtistNorm(b);

Future<List<Track>>? _inFlightDefaultWave;

const Duration _localPoolTtl = Duration(minutes: 3);
List<Track>? _localPoolTracks;
int _localPoolAtMs = 0;
Future<List<Track>>? _localPoolInFlight;

void clearLocalWaveCandidatePool() {
  _localPoolTracks = null;
  _localPoolAtMs = 0;
  _localPoolInFlight = null;
}

/// Reads the persisted `wave_cache_v1` tracks (last smart wave batch) in parallel
/// without touching the network.
Future<List<Track>> readSavedSmartWaveCache() async {
  try {
    final raw = await getSetting(key: 'wave_cache_v1');
    if (raw == null || raw.trim().isEmpty) return const <Track>[];
    final decoded = jsonDecode(raw);
    if (decoded is! List || decoded.isEmpty) return const <Track>[];
    final futures = <Future<Track?>>[];
    for (final item in decoded.take(40)) {
      if (item is List && item.length >= 4) {
        final src = '${item[0]}';
        final id = '${item[1]}';
        if (src.isEmpty || id.isEmpty) continue;
        final title = '${item[2]}';
        final ar = '${item[3]}';
        final art = item.length > 4 && item[4] is String ? item[4] as String : null;
        final dur = item.length > 5 && item[5] is num ? (item[5] as num).toDouble() : 0.0;
        futures.add(
          trackFromJson({
            'source': src,
            'id': id,
            'title': title,
            'artist': ar,
            if (art != null && art.isNotEmpty) 'artwork': art,
            'duration_sec': dur,
          }),
        );
      }
    }
    if (futures.isEmpty) return const <Track>[];
    final built = await Future.wait<Track?>(futures);
    final out = <Track>[];
    final seen = <String>{};
    for (final t in built) {
      if (t != null && seen.add('${t.source}:${t.id}')) {
        out.add(t);
      }
    }
    return await filterWaveTracks(out);
  } catch (_) {
    return const <Track>[];
  }
}

bool _hasRadio(String source) =>
    source == 'youtube' ||
    source == 'soundcloud' ||
    (source == 'spotify' && spotifyActive.value);

/// Fast Client-First pool of related tracks gathered locally via Rust `related()`,
/// with early completion as soon as enough tracks arrive (`~350-1100ms` cold,
/// `0ms` when shared RAM pool is warm within 3 minutes).
Future<List<Track>> fastLocalRelatedPool({
  int target = 28,
  Duration maxWait = const Duration(milliseconds: 1100),
}) async {
  // A Spotify radio takes a few requests: match the song, get its playlist, read the tracks.
  if (spotifyActive.value) maxWait = const Duration(seconds: 6);
  final nowMs = DateTime.now().millisecondsSinceEpoch;
  if (_localPoolTracks != null &&
      _localPoolTracks!.isNotEmpty &&
      nowMs - _localPoolAtMs < _localPoolTtl.inMilliseconds) {
    return List<Track>.of(_localPoolTracks!);
  }
  if (_localPoolInFlight != null) {
    return _localPoolInFlight!;
  }

  Future<List<Track>> run() async {
    final nopeSet = await _hiddenTracks();
    final bannedNorms = _bannedNorms();
    final recent = (await waveContext(24)).$1;

    final seeds = <(String, String)>[];
    final seenSeeds = <String>{};
    final seenArtists = <String>{};
    const maxSeeds = 6;

    bool tryAddSeed(String source, String id, String artist) {
      if (seeds.length >= maxSeeds) return false;
      if (!_hasRadio(source)) return false;
      if (id.isEmpty) return false;
      final key = '$source:$id';
      if (nopeSet.contains(key)) return false;
      final norm = _primaryArtistNorm(artist);
      if (norm.isNotEmpty && bannedNorms.contains(norm)) return false;
      if (norm.isNotEmpty && !seenArtists.add(norm)) return false;
      if (!seenSeeds.add(key)) return false;
      seeds.add((source, id));
      return true;
    }

    // Load favorites & followed artists so we draw diverse multi-artist & multi-source seeds
    // instead of letting the last 1–2 SoundCloud tracks dominate the entire local pool.
    List<Track> favs = const <Track>[];
    Set<String> followedNorms = const <String>{};
    try {
      favs = List<Track>.of(await favorites());
    } catch (_) {}
    try {
      final flw = await followed();
      followedNorms = {
        for (final f in flw)
          if (_primaryArtistNorm(f.name).isNotEmpty) _primaryArtistNorm(f.name),
      };
    } catch (_) {}

    // At most 1 recent track when library exists (prevents single-artist recent hijacking)
    final recentCap = favs.isEmpty ? 3 : 1;
    var addedRecent = 0;
    for (final r in recent) {
      if (addedRecent >= recentCap || seeds.length >= maxSeeds) break;
      final s = r['source'] as String? ?? '';
      final id = r['id'] as String? ?? '';
      final ar = r['artist'] as String? ?? '';
      if (tryAddSeed(s, id, ar)) addedRecent++;
    }

    // Deduplicate favorites by artist FIRST so an artist with 30 likes never hogs the seed draw,
    // and interleave YouTube & SoundCloud seeds for true source diversity!
    if (seeds.length < maxSeeds && favs.isNotEmpty) {
      final rng = math.Random();
      final byArtist = <String, List<Track>>{};
      for (final f in favs) {
        if (!_hasRadio(f.source)) continue;
        final norm = _primaryArtistNorm(f.artist);
        if (norm.isEmpty || bannedNorms.contains(norm) || seenArtists.contains(norm)) {
          continue;
        }
        byArtist.putIfAbsent(norm, () => <Track>[]).add(f);
      }
      final flwPicks = <Track>[];
      final ytPicks = <Track>[];
      final scPicks = <Track>[];
      for (final entry in byArtist.entries) {
        final pick = entry.value[rng.nextInt(entry.value.length)];
        if (followedNorms.contains(entry.key)) {
          flwPicks.add(pick);
        } else if (pick.source == 'youtube') {
          ytPicks.add(pick);
        } else {
          scPicks.add(pick);
        }
      }
      flwPicks.shuffle(rng);
      ytPicks.shuffle(rng);
      scPicks.shuffle(rng);

      // Prioritize up to 2 followed-artist seeds first
      for (final t in flwPicks.take(2)) {
        if (seeds.length >= maxSeeds) break;
        tryAddSeed(t.source, t.id, t.artist);
      }
      // Interleave YouTube & SoundCloud favorites so neither source starves the other
      final maxLen = math.max(ytPicks.length, scPicks.length);
      for (var i = 0; i < maxLen && seeds.length < maxSeeds; i++) {
        if (i < ytPicks.length) tryAddSeed(ytPicks[i].source, ytPicks[i].id, ytPicks[i].artist);
        if (seeds.length >= maxSeeds) break;
        if (i < scPicks.length) tryAddSeed(scPicks[i].source, scPicks[i].id, scPicks[i].artist);
      }
      for (final t in flwPicks.skip(2)) {
        if (seeds.length >= maxSeeds) break;
        tryAddSeed(t.source, t.id, t.artist);
      }
    }
    if (seeds.isEmpty) return const <Track>[];

    final perSeedLists = List<List<Track>>.generate(seeds.length, (_) => <Track>[]);
    final completer = Completer<List<Track>>();
    var finished = 0;
    var nonEmptySeeds = 0;
    var totalRaw = 0;
    Timer? graceTimer;

    List<Track> interleaveAndCap() {
      final out = <Track>[];
      final seenOut = <String>{};
      final artistCnt = <String, int>{};
      final longest = perSeedLists.fold<int>(0, (m, l) => math.max(m, l.length));
      for (var i = 0; i < longest && out.length < 120; i++) {
        for (final list in perSeedLists) {
          if (i >= list.length) continue;
          final t = list[i];
          final key = '${t.source}:${t.id}';
          if (!seenOut.add(key)) continue;
          final norm = _primaryArtistNorm(t.artist);
          if (norm.isNotEmpty) {
            final c = artistCnt[norm] ?? 0;
            if (c >= 4) continue; // cap max 4 tracks per artist in local pool
            artistCnt[norm] = c + 1;
          }
          out.add(t);
          if (out.length >= 120) break;
        }
      }
      return out;
    }

    late final Timer hardTimer;
    void finishNow() {
      graceTimer?.cancel();
      hardTimer.cancel();
      if (!completer.isCompleted) completer.complete(interleaveAndCap());
    }

    hardTimer = Timer(maxWait, finishNow);
    final minDiverseSeeds = math.min(3, seeds.length);

    for (var sIdx = 0; sIdx < seeds.length; sIdx++) {
      final (src, id) = seeds[sIdx];
      unawaited(
        related(source: src, id: id)
            .timeout(maxWait)
            .catchError((_) => const <Track>[])
            .then((list) {
          if (completer.isCompleted) return;
          final bucket = perSeedLists[sIdx];
          final localArtistCnt = <String, int>{};
          for (final t in list) {
            if (!_hasRadio(t.source)) continue;
            if (t.id.isEmpty || t.title.trim().isEmpty || t.artist.trim().isEmpty) continue;
            final key = '${t.source}:${t.id}';
            if (nopeSet.contains(key)) continue;
            final norm = _primaryArtistNorm(t.artist);
            if (norm.isNotEmpty && bannedNorms.contains(norm)) continue;
            if (norm.isNotEmpty) {
              final c = localArtistCnt[norm] ?? 0;
              if (c >= 3) continue; // no single seed can dump 20 tracks of 1 artist
              localArtistCnt[norm] = c + 1;
            }
            bucket.add(t);
            totalRaw++;
            if (bucket.length >= 30) break;
          }
          if (bucket.isNotEmpty) nonEmptySeeds++;
          finished++;
          if (finished >= seeds.length) {
            finishNow();
          } else if (nonEmptySeeds >= minDiverseSeeds && totalRaw >= target) {
            // Give slower peer sources (e.g. YouTube alongside SoundCloud) 320ms to join cleanly.
            graceTimer ??= Timer(const Duration(milliseconds: 320), finishNow);
          }
        }),
      );
    }

    final result = await completer.future;
    graceTimer?.cancel();
    hardTimer.cancel();
    if (result.isNotEmpty) {
      _localPoolTracks = result;
      _localPoolAtMs = DateTime.now().millisecondsSinceEpoch;
    }
    return result;
  }

  late final Future<List<Track>> fut;
  fut = run().whenComplete(() {
    if (identical(_localPoolInFlight, fut)) _localPoolInFlight = null;
  });
  _localPoolInFlight = fut;
  return fut;
}

Future<Set<String>> _knownArtists(List<Track> liked) async => {
      for (final t in liked) _primaryArtistNorm(t.artist),
      for (final f in await followed()) _primaryArtistNorm(f.name),
      for (final (name, _) in await topArtists(limit: 200)) _primaryArtistNorm(name),
    };

Future<List<Track>> _likedSongs() async => [
      ...await favorites(),
      if (spotifyActive.value)
        ...await spotifyOpen(kind: 'playlist', id: 'collection')
            .then((c) => c.tracks)
            .catchError((_) => const <Track>[]),
    ];

const _moodQueries = <int, List<String>>{
  1: ['sad songs', 'músicas tristes', 'heartbreak'],
  2: ['party hits', 'workout energy', 'feel good'],
  3: ['chill', 'calm acoustic', 'relax'],
  4: ['dark ambient', 'darkwave', 'dark pop'],
};

/// Playlists of the mood on Spotify; elsewhere radios of songs found by its name.
Future<List<Track>> _moodWave(int mood, Set<String> known) async {
  final query = (List.of(_moodQueries[mood]!)..shuffle()).first;
  final List<List<Track>> lists;
  if (spotifyActive.value) {
    final found = (await spotifySearch(query: query)).playlists..shuffle();
    lists = await Future.wait([
      for (final p in found.take(3))
        spotifyOpen(kind: p.kind, id: p.id).then((c) => c.tracks).catchError((_) => const <Track>[]),
    ]);
  } else {
    final found = await Future.wait([
      for (final source in const ['youtube', 'soundcloud'])
        searchIn(query: query, source: source).catchError((_) => const <Track>[]),
    ]);
    // Results by a mood's name are often hour-long mixes: only songs start a radio.
    final seeds = [for (final l in found) ...l.where(isSongLength).take(3)];
    lists = [
      seeds,
      ...await Future.wait([
        for (final s in seeds)
          related(source: s.source, id: s.id)
              .timeout(const Duration(seconds: 8))
              .catchError((_) => const <Track>[]),
      ]),
    ];
  }
  final pool = [for (final l in lists) ...l]..shuffle();
  bool isKnown(Track t) => known.contains(_primaryArtistNorm(t.artist));
  return [...pool.where(isKnown).take(10), ...pool.where((t) => !isKnown(t))];
}

/// The most played songs of the artists around the person's taste.
Future<List<Track>> _popularWave() async {
  final artists = <String, Track>{
    for (final t in await fastLocalRelatedPool()) _primaryArtistNorm(t.artist): t,
  }.values.toList()
    ..shuffle();
  final lists = await Future.wait([
    for (final t in artists.take(12))
      loadArtist(source: t.source, name: t.artist.split(',').first.trim())
          .timeout(const Duration(seconds: 8))
          .then((a) => a.tracks.take(4).toList())
          .catchError((_) => const <Track>[]),
  ]);
  return [for (final l in lists) ...l]..shuffle();
}

/// This year's albums and singles of the followed and most played artists.
Future<List<Track>> _freshWave() async {
  final names = {
    for (final f in await followed()) f.name.trim(),
    for (final (name, _) in await topArtists(limit: 12)) name.trim(),
  }.toList()
    ..shuffle();
  final now = DateTime.now();
  final lists = await Future.wait([
    for (final name in names.take(8))
      () async {
        final albums = await fetchArtistAlbums(name);
        final recent = albums.where((a) => isRecentRelease(a, now)).firstOrNull;
        final album = recent == null ? null : await resolveAlbumBySummary(recent);
        return album?.tracks.take(5).toList() ?? const <Track>[];
      }()
          .timeout(const Duration(seconds: 20))
          .catchError((_) => const <Track>[]),
  ]);
  return [for (final l in lists) ...l]..shuffle();
}

/// Between one and ten minutes; unknown lengths pass.
bool isSongLength(Track t) => t.durationSec <= 0 || (t.durationSec >= 60 && t.durationSec <= 600);

/// Removes repeats and keeps two songs of one artist apart when there is another to play.
List<Track> spaceArtists(Iterable<Track> tracks) {
  final seen = <String>{};
  final left = [
    for (final t in tracks)
      if (seen.add('${t.source}:${t.id}') &&
          seen.add('${_primaryArtistNorm(t.artist)}|${t.title.trim().toLowerCase()}'))
        t,
  ];
  final out = <Track>[];
  while (left.isNotEmpty) {
    final last = out.isEmpty ? '' : _primaryArtistNorm(out.last.artist);
    final i = left.indexWhere((t) => _primaryArtistNorm(t.artist) != last);
    out.add(left.removeAt(i < 0 ? 0 : i));
  }
  return out;
}

/// One batch of the wave, or the radio of [seed].
///
/// The live wave uses the chosen mood and character; [moodOverride],
/// [characterOverride], [freshOnly] and [stateless] build the mixes without them.
Future<List<Track>> smartWave({
  Track? seed,
  int? moodOverride,
  int? characterOverride,
  bool freshOnly = false,
  bool stateless = false,
}) {
  final live = seed == null &&
      moodOverride == null &&
      characterOverride == null &&
      !freshOnly &&
      !stateless;
  if (!live) return _buildWave(seed, moodOverride ?? 0, characterOverride ?? 0, freshOnly);
  return _inFlightDefaultWave ??= () async {
    final tracks = await _buildWave(null, waveMood.value, waveCharacter.value, false);
    if (tracks.isNotEmpty) {
      await setSetting(
        key: 'wave_cache_v1',
        value: jsonEncode([
          for (final t in tracks.take(40)) [t.source, t.id, t.title, t.artist, t.artwork, t.durationSec],
        ]),
      ).catchError((_) {});
    }
    return tracks;
  }()
      .whenComplete(() => _inFlightDefaultWave = null);
}

Future<List<Track>> _buildWave(Track? seed, int mood, int character, bool freshOnly) async {
  if (seed != null) {
    return filterWaveTracks([
      for (final t in await related(source: seed.source, id: seed.id))
        if (t.source != seed.source || t.id != seed.id) t,
    ]);
  }
  final liked = await _likedSongs();
  final known = await _knownArtists(liked);
  bool isKnown(Track t) => known.contains(_primaryArtistNorm(t.artist));

  var tracks = switch ((freshOnly, mood, character)) {
    (true, _, _) => await _freshWave(),
    (_, > 0, _) => await _moodWave(mood, known),
    (_, _, 3) => await _popularWave(),
    _ => await myWave(),
  };
  // Without any taste yet every mix gets the same popular songs: vary the order.
  if (known.isEmpty) tracks = [...tracks]..shuffle();
  if (character == 1) {
    // A mood's songs by known artists come first; without a mood the liked songs lead.
    final familiar = tracks.where(isKnown).toList();
    tracks = mood > 0 ? familiar : [...(liked..shuffle()).take(20), ...familiar];
  } else if (character == 2) {
    tracks = [for (final t in tracks) if (!isKnown(t)) t];
  }
  tracks = await filterWaveTracks(tracks);
  if (waveDurationFilter.value) tracks = tracks.where(isSongLength).toList();
  // Songs just heard only come back when there is nothing else.
  final heard = {for (final e in (await waveContext(60)).$1) '${e['source']}:${e['id']}'};
  final unheard = [for (final t in tracks) if (!heard.contains('${t.source}:${t.id}')) t];
  return spaceArtists(unheard.length >= 10 ? unheard : tracks).take(40).toList();
}

/// A stored track → a playable one, keeping its length.
Future<Track?> trackFromJson(Map<String, dynamic> j) async {
  final source = j['source'] as String? ?? '';
  final id = j['id'] as String? ?? '';
  if (source.isEmpty || id.isEmpty) return null;
  final title = j['title'] as String? ?? '';
  final artist = j['artist'] as String? ?? '';
  final artwork = j['artwork'] as String?;
  final dur = (j['duration_sec'] as num?)?.toDouble() ?? 0.0;
  try {
    final res = await trackFromLink(source: source, id: id, title: title, artist: artist, artwork: artwork);
    if (res.durationSec <= 0 && dur > 0) {
      return Track(
        source: res.source,
        id: res.id,
        title: res.title,
        artist: res.artist,
        artwork: res.artwork ?? artwork,
        durationSec: dur,
        url: res.url,
      );
    }
    return res;
  } catch (_) {
    return null;
  }
}
