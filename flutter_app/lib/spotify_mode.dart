// Spotify mode: while Soloist is on and a Spotify account is signed in, every
// search, artist, album, playlist and radio comes from Spotify (through librespot)
// and every track plays from there. Otherwise the app keeps its usual sources.
import 'dart:async' show StreamSubscription, Timer, unawaited;

import 'package:flutter/foundation.dart';

import 'client_album_resolver.dart' show ArtistAlbumSummary;
import 'desktop/soloist.dart' show SoloistService;
import 'i18n.dart' show tr;
import 'player_extras.dart' show favoritesVersion;
import 'src/rust/api/spotify.dart';

/// The signed-in Spotify user.
final ValueNotifier<String?> spotifyUser = ValueNotifier<String?>(null);

/// Waiting for the user to finish on Spotify's page in the browser.
final ValueNotifier<bool> spotifySigningIn = ValueNotifier<bool>(false);
int _loginRun = 0;

final ValueNotifier<bool> spotifyActive = ValueNotifier<bool>(false);

/// The account's liked songs and playlists; null until they arrive.
final ValueNotifier<List<SpotifyItem>?> spotifyLibrary = ValueNotifier<List<SpotifyItem>?>(null);
final ValueNotifier<bool> spotifyLibraryFailed = ValueNotifier<bool>(false);

/// The `source:id` keys of the songs liked on the account.
Set<String> spotifyLikes = {};

Future<void> loadSpotifyLibrary() async {
  if (!spotifyActive.value) return;
  final user = spotifyUser.value;
  bool current() => spotifyActive.value && spotifyUser.value == user;
  spotifyLibraryFailed.value = false;
  try {
    final list = await spotifyPlaylists();
    if (current()) spotifyLibrary.value = list;
  } catch (e) {
    debugPrint('spotify library: $e');
    if (current()) spotifyLibraryFailed.value = spotifyLibrary.value == null;
  }
  try {
    final ids = await spotifyLikedIds();
    if (!current()) return;
    spotifyLikes = {for (final id in ids) 'spotify:$id'};
    favoritesVersion.value++;
  } catch (e) {
    debugPrint('spotify likes: $e');
  }
}

/// What the account plays and on which devices; null while unknown.
final ValueNotifier<SpotifyPlayback?> spotifyPlayback = ValueNotifier<SpotifyPlayback?>(null);
StreamSubscription<SpotifyPlayback>? _watch;
Timer? _rewatch;

void _watchPlayback() {
  _rewatch?.cancel();
  unawaited(_watch?.cancel());
  _watch = null;
  spotifyPlayback.value = null;
  if (spotifyUser.value == null) return;
  _watch = spotifyWatch().listen(
    (p) => spotifyPlayback.value = p,
    onDone: () {
      spotifyPlayback.value = null;
      _rewatch = Timer(const Duration(seconds: 30), _watchPlayback);
    },
  );
}

/// The device that plays the account's music now, unless it is this one ([here]).
SpotifyDevice? listeningElsewhere(SpotifyPlayback? p, {required bool here}) =>
    here || p == null || !p.playing ? null : p.devices.where((d) => d.active).firstOrNull;

Future<void> initSpotifyMode(String supportDir) async {
  spotifyUser.value = await spotifyInit(dir: '$supportDir/spotify');
  spotifyUser.addListener(_update);
  spotifyUser.addListener(_watchPlayback);
  _watchPlayback();
  SoloistService.instance.addListener(_update);
  _update();
}

void _update() {
  final on = SoloistService.instance.enabled && spotifyUser.value != null;
  if (on == spotifyActive.value) return;
  // The core switches first: listeners reload from it right away.
  spotifySetActive(active: on);
  spotifyLibrary.value = null;
  spotifyLikes = {};
  spotifyActive.value = on;
  if (!on) favoritesVersion.value++;
  unawaited(loadSpotifyLibrary());
}

/// Opens Spotify's sign-in page; calling it again replaces the login before it.
/// Returns false when it failed.
Future<bool> signInToSpotify() async {
  final run = ++_loginRun;
  spotifySigningIn.value = true;
  try {
    spotifyUser.value = await spotifyLogin();
    // Without Soloist on, a signed-in account changes nothing in the app.
    final soloist = SoloistService.instance;
    if (!soloist.enabled) {
      unawaited(soloist.setEnabled(true).catchError((Object e) => debugPrint('soloist: $e')));
    }
    return true;
  } catch (e) {
    debugPrint('spotify login: $e');
    return run != _loginRun;
  } finally {
    if (run == _loginRun) spotifySigningIn.value = false;
  }
}

/// The user's recommended rows, chosen by Spotify for the local hour.
Future<List<SpotifyShelf>> spotifyRecommendations() =>
    spotifyHome(timeZone: etcTimeZone(DateTime.now().timeZoneOffset));

/// The whole-hour IANA zone of an offset (`Etc` names have the sign inverted).
String etcTimeZone(Duration offset) {
  final h = offset.inHours;
  return h == 0 ? 'Etc/GMT' : 'Etc/GMT${h < 0 ? '+' : '-'}${h.abs()}';
}

Future<void> signOutOfSpotify() async {
  await spotifyLogout();
  spotifyUser.value = null;
}

/// A Spotify album or playlist as the app's album screens know it.
ArtistAlbumSummary spotifySummary(SpotifyItem i) => ArtistAlbumSummary(
      id: 'spotify:${i.kind}:${i.id}',
      source: 'spotify',
      catalogId: i.id,
      title: i.name.isEmpty ? tr('Músicas curtidas') : i.name,
      artist: i.by,
      artwork: i.artwork,
      year: i.year,
      kind: i.kind,
    );
