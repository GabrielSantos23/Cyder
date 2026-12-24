// The «Perfil» tab: everything the app already knows (account, local stats, playlists,
// liked tracks) assembled into a [Profile] and drawn by [ProfileView]. The page shows the
// finished profile; «Editar» switches on the edit affordances.
// Bio, showcase, banner and privacy are kept on the phone for now (settings keys below) —
// friends, followers and comments need the account server and stay empty until it has them.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';

import 'api.dart';
import 'app_gradient.dart' show AppGradient, appGradient;
import 'listen_buckets.dart';
import 'profile_model.dart';
import 'profile_rhythm_widget.dart' show rollingWeekToMonToSun;
import 'social.dart';
import 'src/rust/api/core.dart';
import 'src/rust/api/library.dart';
import 'sync.dart' show cacheLocalAccountMeta, loadCachedAccountMeta, syncNow;
import 'theme.dart' show resolveAccentColor, themeAccent, wallpaperSeed;
import 'tile_order.dart';

const _bioKey = 'profile_bio_v1';
const _showcaseKey = 'profile_showcase_v1'; // JSON list of "source:id"
const _showcaseMetaKey = 'profile_showcase_meta_v1'; // JSON map "source:id" -> ProfileTrack
const _bannerKey = 'profile_banner_v1'; // path of the banner picture on the phone
const _bannerRemoved = 'removed'; // _bannerKey while «Remover capa» is on its way to the server
const _privacyKey = 'profile_privacy_v1';
const _cachedOwnProfileKey = 'cached_own_profile_v1';
const _showcaseMax = 5;

/// Clears cached own profile bundles (e.g. on sign-out or session expiry).
void resetOwnProfileMemoryCache() {
}

Future<T?> _safeCall<T>(FutureOr<T?> Function() fn) async {
  try {
    return await fn();
  } catch (_) {
    return null;
  }
}

AppGradient _currentOwnTheme([List<Track> showcase = const []]) {
  final g = appGradient.value;
  final accId = themeAccent.value;
  final syncedAcc = accId == 'system' ? wallpaperSeed : resolveAccentColor(accId);
  var effective = g.copyWith(
    accent: syncedAcc,
    clearAccent: syncedAcc == null,
  );
  if (effective.mode == 'pinned') {
    final firstArt = showcase.firstOrNull?.artwork;
    if (firstArt != null && firstArt.startsWith('https://')) {
      effective = effective.copyWith(art: firstArt);
    }
  }
  return effective;
}

Map<String, ProfileTrack> _parseShowcaseMeta(String? raw) {
  if (raw == null || raw.isEmpty) return const {};
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! Map) return const {};
    final out = <String, ProfileTrack>{};
    for (final entry in decoded.entries) {
      if (entry.value is Map) {
        out[entry.key.toString()] = ProfileTrack.fromJson(
          Map<String, dynamic>.from(entry.value as Map),
        );
      }
    }
    return out;
  } catch (_) {
    return const {};
  }
}

Future<Track> _hydrateShowcaseTrack(ProfileTrack pt) async {
  final linked = await _safeCall(
    () => trackFromLink(
      source: pt.source,
      id: pt.id,
      title: pt.title,
      artist: pt.artist,
      artwork: pt.artwork,
    ),
  );
  if (linked != null) {
    if (linked.durationSec > 0 || pt.durationSec <= 0) return linked;
    return Track(
      source: linked.source,
      id: linked.id,
      title: linked.title,
      artist: linked.artist,
      artwork: linked.artwork ?? pt.artwork,
      durationSec: pt.durationSec,
      url: linked.url,
    );
  }
  return Track(
    source: pt.source,
    id: pt.id,
    title: pt.title,
    artist: pt.artist,
    artwork: pt.artwork,
    durationSec: pt.durationSec,
    url: '',
  );
}

/// Bumped when something shown on the profile changes outside the profile tab
/// (privacy edited in Settings).
final profileVersion = ValueNotifier<int>(0);

Future<ProfilePrivacy> loadPrivacy() async {
  try {
    final raw = await _safeCall(() => getSetting(key: _privacyKey));
    if (raw == null || raw.isEmpty) return const ProfilePrivacy();
    return ProfilePrivacy.fromJson(jsonDecode(raw) as Map<String, dynamic>);
  } catch (_) {
    return const ProfilePrivacy();
  }
}

Future<void> savePrivacy(ProfilePrivacy p) async {
  await _safeCall(() => setSetting(key: _privacyKey, value: jsonEncode(p.toJson())));
  profileVersion.value++;
  syncNow(); // the web version reads it from the account
}

/// The own profile assembled from local data.
@visibleForTesting
Future<Profile> loadOwnProfileForTest() async => (await _loadOwn(network: false)).profile;

/// [network] false: the server parts (friends, comments, block order) come from the
/// last saved answers — shown at once while the fresh ones load.
Future<_Own> _loadOwn({bool network = true}) async {
  var acc = Api.instance.account.value;
  if ((acc == null || (acc.id <= 0 && (acc.username == null || acc.username!.isEmpty))) && Api.instance.signedIn) {
    final cachedAcc = await loadCachedAccountMeta();
    if (cachedAcc != null) acc = cachedAcc;
  }
  acc ??= Account(const {'id': 0});
  if (acc.id > 0 || (acc.username != null && acc.username!.isNotEmpty)) {
    unawaited(cacheLocalAccountMeta(acc));
  }

  // Everything at once: these are independent (local DB, settings, server/cache calls).
  final stF = _safeCall(() => stats());
  final topF = _safeCall(() => topArtists(limit: 5));
  final plsF = _safeCall(() => playlists());
  final favsF = _safeCall(() => favorites());
  final flwF = _safeCall(() => followed());
  final bucketsF = _safeCall(() => listenBuckets());
  final bioF = _safeCall(() => getSetting(key: _bioKey));
  final bannerF = _safeCall(() => getSetting(key: _bannerKey));
  final privacyF = loadPrivacy();
  final pinnedF = _safeCall(() => getSetting(key: _showcaseKey));
  final showcaseMetaF = _safeCall(() => getSetting(key: _showcaseMetaKey));
  final cachedOwnRawF = _safeCall(() => getSetting(key: _cachedOwnProfileKey));

  // My profile as the server serves it: comments, friends, and the saved block layout.
  final myHandle = (acc.username != null && acc.username!.isNotEmpty)
      ? acc.username!
      : (acc.id > 0 ? 'id:${acc.id}' : null);

  var networkFailed = false;
  late final Future<Friends?> frF;
  late final Future<Map<String, dynamic>?> srvF;
  if (!network) {
    frF = _safeCall(() => loadFriends(cachedOnly: true));
    srvF = myHandle == null ? Future<Map<String, dynamic>?>.value() : _safeCall(() => Api.instance.cachedUser(myHandle));
  } else if (myHandle != null) {
    frF = () async {
      try {
        return await loadFriends(fallbackToCache: false);
      } catch (_) {
        networkFailed = true;
        return _safeCall(() => loadFriends(cachedOnly: true));
      }
    }();
    srvF = () async {
      try {
        return await Api.instance.user(myHandle, refresh: true, fallbackToCache: false);
      } catch (_) {
        networkFailed = true;
        return _safeCall(() => Api.instance.cachedUser(myHandle));
      }
    }();
  } else if (Api.instance.signedIn) {
    frF = () async {
      try {
        return await loadFriends(fallbackToCache: false);
      } catch (_) {
        networkFailed = true;
        return _safeCall(() => loadFriends(cachedOnly: true));
      }
    }();
    srvF = Future<Map<String, dynamic>?>.value();
  } else {
    frF = Future<Friends?>.value();
    srvF = Future<Map<String, dynamic>?>.value();
  }

  await _safeCall(() => TileOrder.instance.load());

  Profile? cachedOwnP;
  final rawCachedOwn = await cachedOwnRawF;
  if (rawCachedOwn != null && rawCachedOwn.isNotEmpty) {
    try {
      final decoded = jsonDecode(rawCachedOwn);
      if (decoded is Map) {
        final parsed = Profile.fromJson(Map<String, dynamic>.from(decoded));
        if (acc.id == 0 || parsed.id == 0 || parsed.id == acc.id) {
          cachedOwnP = parsed;
        }
      }
    } catch (_) {}
  }

  final st = await stF;
  final top = await topF ?? const <(String, int)>[];
  final plsLoaded = await plsF;
  final rawPls = plsLoaded ?? const <PlaylistInfo>[];
  final plOrder = {for (var i = 0; i < TileOrder.instance.order.length; i++) TileOrder.instance.order[i]: i};
  final pls = List<PlaylistInfo>.of(rawPls)
    ..sort((a, b) => (plOrder[a.id] ?? 9999).compareTo(plOrder[b.id] ?? 9999));
  final favs = await favsF ?? const <Track>[];
  final flwLoaded = await flwF;
  final flw = flwLoaded ?? const <FollowedArtist>[];
  final (week, parts) = await bucketsF ?? (null, null);
  final fr = await frF;
  final srv = await srvF;
  Profile? srvP;
  if (srv != null) {
    try {
      srvP = profileFromServer(srv);
    } catch (_) {}
  }
  final srvOrder = [for (final x in (srv?['block_order'] is List ? srv!['block_order'] as List : const [])) if (x is String) x];
  final bio = await bioF;
  final banner = await bannerF;
  final privacy = await privacyF;
  List<String> pinned;
  try {
    pinned = (jsonDecode(await pinnedF ?? '') as List).whereType<String>().toList();
  } catch (_) {
    pinned = const [];
  }

  final byKey = {for (final t in favs) '${t.source}:${t.id}': t};
  final persistedMeta = _parseShowcaseMeta(await showcaseMetaF);
  final metaLookup = <String, ProfileTrack>{};
  for (final pt in cachedOwnP?.showcase ?? const <ProfileTrack>[]) {
    metaLookup['${pt.source}:${pt.id}'] = pt;
  }
  for (final pt in srvP?.showcase ?? const <ProfileTrack>[]) {
    metaLookup['${pt.source}:${pt.id}'] = pt;
  }
  metaLookup.addAll(persistedMeta);

  final showcase = <Track>[];
  var metaNeedsPersist = false;
  for (final k in pinned) {
    if (showcase.length >= _showcaseMax) break;
    final fav = byKey[k];
    if (fav != null) {
      showcase.add(fav);
      continue;
    }
    final fallbackPt = metaLookup[k];
    if (fallbackPt != null) {
      showcase.add(await _hydrateShowcaseTrack(fallbackPt));
      if (!persistedMeta.containsKey(k)) {
        metaNeedsPersist = true;
      }
    }
  }
  if (metaNeedsPersist && showcase.isNotEmpty) {
    final mergedMeta = <String, dynamic>{
      for (final t in showcase) '${t.source}:${t.id}': _pt(t).toJson(),
    };
    unawaited(_safeCall(() => setSetting(key: _showcaseMetaKey, value: jsonEncode(mergedMeta))));
  }
  final localBannerOk = banner != null &&
      banner.isNotEmpty &&
      banner != _bannerRemoved &&
      banner.contains('/banner_') &&
      File(banner).existsSync();
  final serverBanner = acc.bannerUrl ?? srvP?.bannerUrl ?? cachedOwnP?.bannerUrl;
  final bannerUrl = banner == _bannerRemoved ? null : localBannerOk ? Uri.file(banner).toString() : serverBanner;

  final localPlaylists = [
    for (final p in pls)
      ProfilePlaylist(
        id: p.id,
        name: p.name,
        trackCount: p.tracks.length,
        artworks: switch (TileOrder.instance.playlistCover(p.id)) {
          final custom? when custom.startsWith('/') => ['$apiBase$custom'],
          final custom? => [custom],
          null => [for (final t in p.tracks) if (t.artwork != null) t.artwork!].take(4).toList(),
        },
      ),
  ];

  final profile = Profile(
    id: acc.id != 0 ? acc.id : (srvP?.id ?? cachedOwnP?.id ?? 0),
    name: acc.id != 0 || (acc.displayName != null && acc.displayName!.isNotEmpty) || (acc.username != null && acc.username!.isNotEmpty)
        ? acc.title
        : (srvP?.name ?? cachedOwnP?.name ?? acc.title),
    username: acc.username ?? srvP?.username ?? cachedOwnP?.username,
    avatarUrl: acc.avatarUrl ?? srvP?.avatarUrl ?? cachedOwnP?.avatarUrl,
    bannerUrl: bannerUrl,
    tester: acc.tester || (srvP?.tester ?? false) || (cachedOwnP?.tester ?? false),
    bio: bio ?? srvP?.bio ?? cachedOwnP?.bio,
    theme: _currentOwnTheme(showcase),
    activity: const ProfileActivity(kind: ActivityKind.online),
    showcase: showcase.isNotEmpty
        ? [for (final t in showcase) _pt(t)]
        : (pinned.isNotEmpty && cachedOwnP?.showcase != null ? cachedOwnP!.showcase : const []),
    stats: st != null
        ? ProfileStats(
            hours: st.hours,
            plays: st.plays,
            topArtists: top,
            weekHours: (week != null && week.length == 7
                    ? rollingWeekToMonToSun(week)
                    : null) ??
                srvP?.stats?.weekHours ??
                cachedOwnP?.stats?.weekHours,
            dayParts: parts ?? srvP?.stats?.dayParts ?? cachedOwnP?.stats?.dayParts,
          )
        : cachedOwnP?.stats,
    playlists: plsLoaded != null ? localPlaylists : (cachedOwnP?.playlists ?? const []),
    friends: fr?.friends ?? srvP?.friends ?? cachedOwnP?.friends ?? const [],
    followers: fr?.incoming ?? srvP?.followers ?? cachedOwnP?.followers ?? const [],
    followingUsers: fr?.outgoing ?? srvP?.followingUsers ?? cachedOwnP?.followingUsers ?? const [],
    friendsCount: fr?.friends.length ?? srvP?.friendsCount ?? cachedOwnP?.friendsCount ?? 0,
    // Like VK: requests sent to me are followers, my unanswered requests are follows.
    followersCount: fr?.incoming.length ?? srvP?.followersCount ?? cachedOwnP?.followersCount ?? 0,
    followingCount: fr?.outgoing.length ?? srvP?.followingCount ?? cachedOwnP?.followingCount ?? 0,
    comments: srvP?.comments ?? cachedOwnP?.comments ?? const [],
    commentsTotal: srvP?.commentsTotal ?? cachedOwnP?.commentsTotal ?? 0,
    canComment: myHandle != null,
    joinedAt: acc.createdAt ?? srvP?.joinedAt ?? cachedOwnP?.joinedAt,
    followedArtists: flwLoaded != null
        ? () {
            final seen = <String>{};
            final list = <ProfileArtist>[];
            for (final a in flw) {
              final k = a.name.trim().toLowerCase();
              if (k.isEmpty || !seen.add(k)) continue;
              list.add(ProfileArtist(source: a.source, name: a.name, avatar: a.avatar));
            }
            return list;
          }()
        : (cachedOwnP?.followedArtists ?? const []),
  );

  // Persist local stale-while-revalidate snapshot so next cold/offline open has full data.
  if (!networkFailed || cachedOwnP == null) {
    unawaited(_safeCall(() => setSetting(key: _cachedOwnProfileKey, value: jsonEncode(profile.toJson()))));
  }
  // Others see this profile through the server, as filtered here by my privacy settings.
  if (network && !networkFailed && myHandle != null) {
    unawaited(publishProfile(profile, privacy));
  }

  final out = _Own(
    profile,
    privacy,
    showcase,
    favs,
    fr?.incoming ?? const [],
    srvOrder,
    fr?.outgoing ?? const [],
    network && networkFailed,
  );
  return out;
}

ProfileTrack _pt(Track t) => ProfileTrack(
    source: t.source, id: t.id, title: t.title, artist: t.artist, artwork: t.artwork, durationSec: t.durationSec);

class _Own {
  _Own(
    this.profile,
    this.privacy,
    this.showcase,
    this.favorites, [
    this.requests = const [],
    this.serverOrder = const [],
    this.sent = const [],
    this.offline = false,
  ]);

  /// My friend requests nobody answered yet («Seguindo»).
  final List<ProfileUser> sent;
  /// The block layout saved on the server (a new phone starts from it).
  final List<String> serverOrder;
  /// Incoming friend requests.
  final List<ProfileUser> requests;
  final Profile profile;
  final ProfilePrivacy privacy;
  final List<Track> showcase;
  final List<Track> favorites;
  final bool offline;

}

