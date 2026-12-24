// Playlists that fill themselves from what was listened to and liked.
import 'dart:convert';

import 'package:flutter/material.dart';

import 'i18n.dart' show tr;
import 'smart_wave.dart' show likedKeysWith, trackFromJson;
import 'spotify_mode.dart' show spotifyActive, spotifyLikes;
import 'src/rust/api/core.dart' show Track;
import 'src/rust/api/library.dart' show favorites, getSetting;
import 'src/rust/api/spotify.dart' show spotifyOpen;
import 'wave_collections.dart' show WaveCollection;
import 'year_archive.dart' show listenLogSettingKey, readYearStatsArchive;

const int _size = 50;

/// Listens in a month that make a song worth suggesting for a like.
const int _unlikedPlays = 3;

typedef _Entry = Map<String, dynamic>;

String _keyOf(_Entry e) => '${e['s']}:${e['i']}';

/// The songs of [log] (oldest first) heard since [since], the most played first and
/// the latest first among equals, with how many times each was played.
@visibleForTesting
List<(Map<String, dynamic>, int)> mostPlayed(List<Map<String, dynamic>> log, DateTime since) {
  final from = since.millisecondsSinceEpoch;
  final found = <String, (_Entry, int)>{};
  for (final e in log) {
    if (((e['at'] as num?) ?? 0) < from) continue;
    // Taken out and put back, so the map's order is that of the last listen.
    final n = found.remove(_keyOf(e))?.$2 ?? 0;
    found[_keyOf(e)] = (e, n + 1);
  }
  final latestFirst = found.values.toList().reversed.indexed.toList()
    ..sort((a, b) {
      final plays = b.$2.$2.compareTo(a.$2.$2);
      return plays != 0 ? plays : a.$1.compareTo(b.$1);
    });
  return [for (final (_, e) in latestFirst) e];
}

Future<List<_Entry>> _log() async {
  try {
    return (jsonDecode(await getSetting(key: listenLogSettingKey) ?? '[]') as List)
        .cast<_Entry>();
  } catch (e) {
    debugPrint('listen log: $e');
    return const [];
  }
}

Set<String>? _likedFor;
List<Track> _spotifyLiked = const [];

/// Newest first. The account's list is asked for again only when its likes change.
Future<List<Track>> _liked() async {
  if (!spotifyActive.value) return favorites();
  final likes = spotifyLikes;
  if (!identical(likes, _likedFor)) {
    _spotifyLiked = (await spotifyOpen(kind: 'playlist', id: 'collection')).tracks;
    _likedFor = likes;
  }
  return _spotifyLiked;
}

Future<List<Track>> _tracks(Iterable<_Entry> entries) async => [
      for (final t in await Future.wait([
        for (final e in entries.take(_size))
          trackFromJson({
            'source': e['s'],
            'id': e['i'],
            'title': e['t'],
            'artist': e['a'],
            'artwork': e['w'],
            'duration_sec': e['d'],
          }),
      ]))
        ?t,
    ];

Future<List<Track>> _year() async {
  final year = (await readYearStatsArchive())['${DateTime.now().year}'];
  final tracks = year is Map ? year['tracks'] : null;
  if (tracks is! Map) return const [];
  final entries = tracks.values.whereType<Map>().map(_Entry.from).toList()
    ..sort((a, b) => ((b['n'] as num?) ?? 0).compareTo((a['n'] as num?) ?? 0));
  return _tracks(entries);
}

/// The playlists that have songs now, already filled.
Future<List<WaveCollection>> buildAutoPlaylists() async {
  final log = await _log();
  final month = mostPlayed(log, DateTime.now().subtract(const Duration(days: 30)));
  // Null when the account's list can't be read: the lists that need it are left out.
  List<Track>? liked;
  try {
    liked = await _liked();
  } catch (e) {
    debugPrint('liked songs: $e');
  }
  final likedKeys = likedKeysWith(liked ?? const []);
  final heard = {for (final e in log) _keyOf(e)};

  final made = [
    _collection(
      'auto_month',
      tr('Mais ouvidas do mês'),
      tr('Últimos 30 dias'),
      Icons.trending_up_rounded,
      await _tracks(month.map((e) => e.$1)),
    ),
    _collection(
      'auto_year',
      tr('Mais ouvidas do ano'),
      '${DateTime.now().year}',
      Icons.calendar_today_rounded,
      await _year(),
    ),
    if (liked != null) ...[
      _collection(
        'auto_unliked',
        tr('Ouvidas e não curtidas'),
        tr('3 vezes ou mais no mês'),
        Icons.favorite_border_rounded,
        await _tracks([
          for (final (e, n) in month)
            if (n >= _unlikedPlays && !likedKeys.contains(_keyOf(e))) e,
        ]),
      ),
      _collection(
        'auto_forgotten',
        tr('Curtidas esquecidas'),
        tr('Não tocadas nas últimas 5 semanas'),
        Icons.history_rounded,
        // Without any listen on record there is no telling which ones were forgotten.
        heard.isEmpty
            ? const []
            : liked.reversed
                .where((t) => !heard.contains('${t.source}:${t.id}'))
                .take(_size)
                .toList(),
      ),
    ],
  ];
  return [for (final c in made) if (c.seedTracks.isNotEmpty) c];
}

WaveCollection _collection(
  String id,
  String title,
  String subtitle,
  IconData icon,
  List<Track> tracks,
) =>
    WaveCollection(
      id: id,
      title: title,
      subtitle: subtitle,
      kicker: tr('Playlist automática'),
      accentColor: const Color(0xFF7B5CFF),
      secondaryColor: const Color(0xFF2B1768),
      icon: icon,
      seedTracks: tracks,
      loader: () async => [
        for (final c in await buildAutoPlaylists())
          if (c.id == id) ...c.seedTracks,
      ],
      isWave: false,
    );
