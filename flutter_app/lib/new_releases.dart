// New albums and singles of the followed artists: a check at start and every few
// hours compares each artist's discography with the one seen before.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show ValueNotifier;

import 'client_album_resolver.dart' show ArtistAlbumSummary, fetchArtistAlbums;
import 'client_catalog_utils.dart' show normName;
import 'src/rust/api/library.dart' show followed, getSetting, setSetting;

class NewRelease {
  const NewRelease(this.album, this.foundAt);

  final ArtistAlbumSummary album;
  final DateTime foundAt;

  Map<String, dynamic> toJson() => {
        'id': album.id,
        'source': album.source,
        'catalog': album.catalogId,
        'title': album.title,
        'artist': album.artist,
        'artwork': album.artwork,
        'year': album.year,
        'kind': album.kind,
        'at': foundAt.millisecondsSinceEpoch,
      };

  static NewRelease fromJson(Map<String, dynamic> j) => NewRelease(
        ArtistAlbumSummary(
          id: j['id'] as String,
          source: j['source'] as String,
          catalogId: j['catalog'] as String,
          title: j['title'] as String,
          artist: j['artist'] as String,
          artwork: j['artwork'] as String?,
          year: j['year'] as int?,
          kind: j['kind'] as String,
        ),
        DateTime.fromMillisecondsSinceEpoch(j['at'] as int),
      );
}

/// Newest first.
final ValueNotifier<List<NewRelease>> newReleases = ValueNotifier(const []);

/// The number on the bell.
final ValueNotifier<int> unreadNotifications = ValueNotifier(0);

const _listKey = 'new_releases_v1';
const _seenKey = 'new_releases_seen_v1'; // artist → titles already known
const _unreadKey = 'new_releases_unread_v1';
const _keep = 60;
Future<void>? _running;

/// Titles are compared, not ids: the ids change with Spotify mode.
String releaseKey(ArtistAlbumSummary a) => normName(a.title);

/// Catalogs also add old albums; only this year's count (last year's until March).
bool isRecentRelease(ArtistAlbumSummary a, DateTime now) =>
    (a.year ?? 0) >= (now.month < 3 ? now.year - 1 : now.year);

/// What is new in [albums] against the titles in [seen]; null on an artist's first check.
List<ArtistAlbumSummary> pickNewReleases(
  List<ArtistAlbumSummary> albums,
  Set<String>? seen,
  DateTime now,
) =>
    seen == null
        ? const []
        : [
            for (final a in albums)
              if (!seen.contains(releaseKey(a)) && isRecentRelease(a, now)) a,
          ];

Future<void> loadNewReleases() async {
  try {
    final list = jsonDecode(await getSetting(key: _listKey) ?? '[]') as List;
    newReleases.value = [for (final j in list) NewRelease.fromJson(j as Map<String, dynamic>)];
  } catch (_) {
    newReleases.value = const [];
  }
  unreadNotifications.value = int.tryParse(await getSetting(key: _unreadKey) ?? '') ?? 0;
}

Future<void> markNotificationsRead() async {
  unreadNotifications.value = 0;
  await setSetting(key: _unreadKey, value: '0');
}

/// Asks every followed artist's discography. Calls that come while one runs join it.
Future<void> checkNewReleases() => _running ??= _check().whenComplete(() => _running = null);

Future<void> _check() async {
  Map<String, dynamic> seen;
  try {
    seen = jsonDecode(await getSetting(key: _seenKey) ?? '{}') as Map<String, dynamic>;
  } catch (_) {
    seen = {};
  }
  final names = {for (final a in await followed()) a.name.trim().toLowerCase(): a.name.trim()};
  final now = DateTime.now();
  final found = <NewRelease>[];
  // One by one: the catalogs limit how many requests they take.
  for (final MapEntry(key: key, value: name) in names.entries) {
    final List<ArtistAlbumSummary> albums;
    try {
      albums = await fetchArtistAlbums(name, forceRefresh: true);
    } catch (_) {
      continue;
    }
    // Empty also means the catalog did not answer: the next check decides.
    if (albums.isEmpty) continue;
    final known = (seen[key] as List?)?.cast<String>().toSet();
    found.addAll([for (final a in pickNewReleases(albums, known, now)) NewRelease(a, now)]);
    seen[key] = {...?known, for (final a in albums) releaseKey(a)}.toList();
  }
  seen.removeWhere((k, _) => !names.containsKey(k));
  if (found.isNotEmpty) {
    newReleases.value = [...found, ...newReleases.value].take(_keep).toList();
    unreadNotifications.value += found.length;
    await setSetting(key: _listKey, value: jsonEncode(newReleases.value));
    await setSetting(key: _unreadKey, value: '${unreadNotifications.value}');
  }
  await setSetting(key: _seenKey, value: jsonEncode(seen));
}

/// Loads what was found before, then checks shortly after the start and every six hours.
Future<void> startNewReleaseChecks() async {
  await loadNewReleases();
  void check() => unawaited(checkNewReleases().catchError((_) {}));
  Timer(const Duration(seconds: 20), check);
  Timer.periodic(const Duration(hours: 6), (_) => check());
}
