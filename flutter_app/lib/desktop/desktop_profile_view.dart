// «Perfil»: the person's picture, showcase, playlists and rhythm, all kept on this computer.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import '../artist_names.dart' show ArtistNames, splitArtists;
import '../poly_liquid_loader.dart' show PolyLiquidLoader;

import '../app_gradient.dart' show appGradient, saveAppGradient;
import '../art.dart';
import '../artist_avatars.dart' show lookupArtistAvatar;
import '../artist_page.dart' show showTrackMenu;
import '../confirm_dialog.dart';
import '../crop_page.dart';
import '../flow_surface.dart'
    show FlowTextVeil;
import '../history.dart' show WeekData, historyVersion, listenHistory, weekSummary;
import '../i18n.dart';
import '../library_page.dart'
    show
        favTileCoverWidget,
        newPlaylistDialog,
        playlistCoverWidget,
        playlistsVersion,
        tracksWord;
import '../listen_buckets.dart' show listenBuckets;
import '../local_profile.dart';
import '../main.dart' show audio;
import '../player_extras.dart' show favoritesVersion;
import '../profile_model.dart';
import '../profile_rhythm_widget.dart'
    show ProfileWeeklyRhythm, rollingWeekToMonToSun;
import '../search_source_preset.dart'
    show artistSourceDisplayLabel, searchWithSelectedSource;
import '../settings_page.dart' show tick;
import '../smart_wave.dart' show likedKeysWith, toggleTrackFavoriteWithWave;
import '../spotify_mode.dart' show spotifyUser;
import '../src/rust/api/core.dart';
import '../src/rust/api/library.dart';
import '../tile_order.dart' show TileOrder, favTileId;
import 'desktop_dialogs.dart' show desktopSolidDialogTheme;
import 'desktop_motion.dart' show DesktopCascadeItem;
import 'desktop_theme_tokens.dart'
    show DesktopNavController, DesktopNavTab, DesktopTokens;

/// Notifies [DesktopShell] whether the currently displayed profile has a
/// custom photo banner so the background halftone plasma suppresses itself
/// instead of colliding on top of the user's photo (and acts as a clean live
/// fallback backdrop when no banner is set).
final ValueNotifier<bool> desktopProfileHasBanner = ValueNotifier<bool>(false);

const int showcaseMax = 5;
const _bioKey = 'profile_bio_v1';
const _showcaseKey = 'profile_showcase_v1';
const _showcaseMetaKey = 'profile_showcase_meta_v1';
const _bannerKey = 'profile_banner_v1';

class _ProfileBundle {
  const _ProfileBundle({
    required this.profile,
    this.showcaseTracks = const [],
    this.favorites = const [],
    this.playlists = const [],
    this.orderedTileIds = const [],
    this.followed = const [],
    this.weekData,
    this.dayParts,
  });

  final Profile profile;
  final List<Track> showcaseTracks;
  final List<Track> favorites;
  final List<PlaylistInfo> playlists;
  final List<String> orderedTileIds;

  /// Each artist once, whatever the source.
  final List<FollowedArtist> followed;
  final WeekData? weekData;
  final List<double>? dayParts;

  _ProfileBundle copyWith({
    Profile? profile,
    List<Track>? showcaseTracks,
    WeekData? weekData,
    List<double>? dayParts,
  }) {
    return _ProfileBundle(
      profile: profile ?? this.profile,
      showcaseTracks: showcaseTracks ?? this.showcaseTracks,
      favorites: favorites,
      playlists: playlists,
      orderedTileIds: orderedTileIds,
      followed: followed,
      weekData: weekData ?? this.weekData,
      dayParts: dayParts ?? this.dayParts,
    );
  }
}

class DesktopProfileView extends StatefulWidget {
  const DesktopProfileView({
    super.key,
    required this.nav,
  });

  final DesktopNavController nav;

  @override
  State<DesktopProfileView> createState() => _DesktopProfileViewState();
}

class _DesktopProfileViewState extends State<DesktopProfileView> {
  static const int _maxArtistAvatars = 128;

  static _ProfileBundle? _memOwn;
  static final Map<String, String?> _artistAvatars = {};

  static void _putArtistAvatar(String name, String? url) {
    _artistAvatars.remove(name);
    _artistAvatars[name] = url;
    while (_artistAvatars.length > _maxArtistAvatars) {
      _artistAvatars.remove(_artistAvatars.keys.first);
    }
  }

  _ProfileBundle _bundle = _memOwn ??
      _ProfileBundle(profile: Profile(name: profileName), orderedTileIds: const [favTileId]);
  int _loadSeq = 0;

  Set<String> _likedKeys = const {};
  String? _playingKey;
  bool _isPlaying = false;

  final ScrollController _scrollCtrl = ScrollController();
  final ValueNotifier<bool> _heroWaveVisible = ValueNotifier<bool>(true);
  StreamSubscription<MediaItem?>? _mediaSub;
  StreamSubscription<bool>? _playingSub;

  void _onProfileScroll() {
    if (!_scrollCtrl.hasClients) return;
    final visible = _scrollCtrl.offset < 380.0;
    if (_heroWaveVisible.value != visible) {
      _heroWaveVisible.value = visible;
    }
  }

  bool get _inTest =>
      WidgetsBinding.instance.runtimeType.toString().contains('Test');

  Future<T?> _safeCall<T>(FutureOr<T?> Function() fn) async {
    try {
      return await fn();
    } catch (_) {
      return null;
    }
  }

  void _syncAudioState() {
    try {
      final cur = audio.current;
      _playingKey = cur == null ? null : '${cur.source}:${cur.id}';
      _isPlaying = audio.player.playing;
    } catch (_) {
      _playingKey = null;
      _isPlaying = false;
    }
  }

  void _hookAudio() {
    try {
      _mediaSub = audio.mediaItem.listen((_) {
        if (!mounted) return;
        setState(_syncAudioState);
      });
      _playingSub = audio.player.playingStream.listen((_) {
        if (!mounted) return;
        setState(_syncAudioState);
      });
    } catch (_) {
      // Headless widget tests without initialized audio handler.
    }
  }

  void _onLocalDataChanged() {
    if (!mounted) return;
    unawaited(_loadProfile());
  }

  void _onHistoryChanged() {
    if (!mounted) return;
    unawaited(_refreshOwnStatsOnly());
  }

  Future<void> _refreshOwnStatsOnly() async {
    final seq = _loadSeq;
    final stF = _safeCall(() => stats());
    final topF = _safeCall(() => topArtists(limit: 8));
    final histF = _safeCall(() => listenHistory());
    final weekF = _safeCall(() => weekSummary());
    final bucketsF = _safeCall(() => listenBuckets());

    final st = await stF;
    final top = await topF ?? const <(String, int)>[];
    final hist = await histF ?? const <(Track, DateTime)>[];
    final wk = await weekF;
    final (bucketWeek, bucketParts) = await bucketsF ?? (null, null);
    if (!mounted || seq != _loadSeq) {
      return;
    }

    final latest = _bundle;

    var dayParts = bucketParts;
    if (dayParts == null && hist.isNotEmpty) {
      final counts = [0.0, 0.0, 0.0, 0.0];
      for (final (_, at) in hist) {
        counts[at.hour ~/ 6] += 1.0;
      }
      final sum = counts.fold<double>(0, (a, b) => a + b);
      if (sum > 0) {
        dayParts = [for (final c in counts) c / sum];
      }
    }

    final prevStats = latest.profile.stats;
    final wkMonToSun = wk != null
        ? rollingWeekToMonToSun(wk.days, from: wk.from)
        : (bucketWeek != null && bucketWeek.length == 7
            ? rollingWeekToMonToSun(bucketWeek)
            : null);
    final nextStats = ProfileStats(
      hours: st?.hours ?? prevStats.hours,
      plays: st?.plays ?? prevStats.plays,
      topArtists: top.isNotEmpty ? top : prevStats.topArtists,
      weekHours: wkMonToSun ?? prevStats.weekHours,
    );
    final nextProfile = latest.profile.copyWith(stats: nextStats);
    final nextBundle = latest.copyWith(
      profile: nextProfile,
      weekData: wk ?? latest.weekData,
      dayParts: dayParts ?? latest.dayParts,
    );
    _memOwn = nextBundle;
    setState(() => _bundle = nextBundle);
    _prefetchArtistAvatars(nextStats.topArtists);
  }

  void _onProfileVersionChanged() {
    if (!mounted) return;
    unawaited(_loadProfile());
  }

  @override
  void initState() {
    super.initState();
    _scrollCtrl.addListener(_onProfileScroll);
    _syncAudioState();
    _hookAudio();
    profileVersion.addListener(_onProfileVersionChanged);
    favoritesVersion.addListener(_onLocalDataChanged);
    playlistsVersion.addListener(_onLocalDataChanged);
    historyVersion.addListener(_onHistoryChanged);
    spotifyUser.addListener(_onLocalDataChanged);

    unawaited(_loadLikes());
    unawaited(_loadProfile());
  }

  @override
  void dispose() {
    _scrollCtrl.removeListener(_onProfileScroll);
    _scrollCtrl.dispose();
    _heroWaveVisible.dispose();
    profileVersion.removeListener(_onProfileVersionChanged);
    favoritesVersion.removeListener(_onLocalDataChanged);
    playlistsVersion.removeListener(_onLocalDataChanged);
    historyVersion.removeListener(_onHistoryChanged);
    _mediaSub?.cancel();
    _playingSub?.cancel();
    spotifyUser.removeListener(_onLocalDataChanged);
    if (desktopProfileHasBanner.value) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        desktopProfileHasBanner.value = false;
      });
    }
    super.dispose();
  }

  void _syncProfileBannerFlag(Profile profile) {
    final hasBanner = profile.bannerUrl != null;
    if (desktopProfileHasBanner.value == hasBanner) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) desktopProfileHasBanner.value = hasBanner;
    });
  }

  Future<void> _loadLikes() async {
    final favs = await _safeCall(() => favorites()) ?? const <Track>[];
    if (!mounted) return;
    setState(() {
      _likedKeys = likedKeysWith(favs);
    });
  }

  Future<void> _loadProfile() async {
    final seq = ++_loadSeq;
    final stF = _safeCall(() => stats());
    final topF = _safeCall(() => topArtists(limit: 8));
    final plsF = _safeCall(() => playlists());
    final favsF = _safeCall(() => favorites());
    final flwF = _safeCall(() => followed());
    final histF = _safeCall(() => listenHistory());
    final weekF = _safeCall(() => weekSummary());
    final bucketsF = _safeCall(() => listenBuckets());
    final bioF = _safeCall(() => getSetting(key: _bioKey));
    final bannerF = _safeCall(() => getSetting(key: _bannerKey));
    final pinnedF = _safeCall(() => getSetting(key: _showcaseKey));
    final showcaseMetaF = _safeCall(() => getSetting(key: _showcaseMetaKey));
    if (!_inTest) {
      await _safeCall(() => TileOrder.instance.load());
    }

    final st = await stF;
    final top = await topF ?? const <(String, int)>[];
    final rawPls = await plsF ?? const <PlaylistInfo>[];
    final pls = List<PlaylistInfo>.of(rawPls);
    if (!_inTest) {
      final plOrder = {
        for (var i = 0; i < TileOrder.instance.order.length; i++)
          TileOrder.instance.order[i]: i,
      };
      pls.sort(
        (a, b) => (plOrder[a.id] ?? 9999).compareTo(plOrder[b.id] ?? 9999),
      );
    }
    final favs = await favsF ?? const <Track>[];
    final flw = await flwF ?? const <FollowedArtist>[];
    final hist = await histF ?? const <(Track, DateTime)>[];
    final wk = await weekF;
    final (bucketWeek, bucketParts) = await bucketsF ?? (null, null);
    final bio = await bioF;
    final banner = await bannerF;

    List<String> pinned;
    try {
      pinned = (jsonDecode(await pinnedF ?? '') as List)
          .whereType<String>()
          .toList();
    } catch (_) {
      pinned = const [];
    }

    // Tracks pinned from a search are in neither list: their saved details stand in.
    final lookup = <String, Track>{};
    for (final (ht, _) in hist) {
      lookup.putIfAbsent('${ht.source}:${ht.id}', () => ht);
    }
    for (final t in favs) {
      lookup['${t.source}:${t.id}'] = t;
    }
    final persistedMeta = _parseShowcaseMeta(await showcaseMetaF);
    final showcaseTracks = <Track>[];
    for (final k in pinned) {
      if (showcaseTracks.length >= showcaseMax) break;
      final localTrack = lookup[k];
      if (localTrack != null) {
        showcaseTracks.add(localTrack);
        continue;
      }
      final fallbackPt = persistedMeta[k];
      if (fallbackPt != null) {
        showcaseTracks.add(await _hydrateTrackFromProfileTrack(fallbackPt));
      }
    }
    if (!mounted || seq != _loadSeq) {
      return;
    }
    // Compute dayParts from listenBuckets or history timestamps.
    var dayParts = bucketParts;
    if (dayParts == null && hist.isNotEmpty) {
      final counts = [0.0, 0.0, 0.0, 0.0];
      for (final (_, at) in hist) {
        counts[at.hour ~/ 6] += 1.0;
      }
      final sum = counts.fold<double>(0, (a, b) => a + b);
      if (sum > 0) {
        dayParts = [for (final c in counts) c / sum];
      }
    }

    // Earlier versions saved a plain path.
    final bannerUrl = switch (banner) {
      final b? when b.startsWith('file:') => b,
      final b? when b.contains('/banner_') && await File(b).exists() => Uri.file(b).toString(),
      _ => null,
    };
    if (!mounted || seq != _loadSeq) {
      return;
    }

    final arrangedIds = _inTest
        ? <String>[favTileId, for (final p in pls) p.id]
        : TileOrder.instance.arrange({
            favTileId: favs.length,
            for (final p in pls) p.id: p.tracks.length,
          });

    final seenArtists = <String>{};
    final dedupFollowed = [
      for (final a in flw)
        if (a.name.trim().isNotEmpty && seenArtists.add(a.name.trim().toLowerCase())) a,
    ];

    final curTrack = () {
      try {
        final t = audio.current;
        if (t == null) return null;
        return ProfileTrack(
          source: t.source,
          id: t.id,
          title: t.title,
          artist: t.artist,
          artwork: t.artwork,
          durationSec: t.durationSec,
        );
      } catch (_) {
        return null;
      }
    }();

    final weekHours = (wk != null
            ? rollingWeekToMonToSun(wk.days, from: wk.from)
            : null) ??
        (bucketWeek != null && bucketWeek.length == 7
            ? rollingWeekToMonToSun(bucketWeek)
            : null);

    final profile = Profile(
      name: profileName,
      avatarUrl: profileAvatar,
      bannerUrl: bannerUrl,
      bio: bio,
      currentTrack: curTrack,
      showcase: [for (final t in showcaseTracks) _toProfileTrack(t)],
      stats: ProfileStats(
        hours: st?.hours ?? 0,
        plays: st?.plays ?? 0,
        topArtists: top,
        weekHours: weekHours,
      ),
    );

    if (!mounted || seq != _loadSeq) {
      return;
    }

    final nextBundle = _ProfileBundle(
      profile: profile,
      showcaseTracks: showcaseTracks,
      favorites: favs,
      playlists: pls,
      orderedTileIds: arrangedIds,
      followed: dedupFollowed,
      weekData: wk,
      dayParts: dayParts,
    );

    _memOwn = nextBundle;

    setState(() {
      _bundle = nextBundle;
      _likedKeys = likedKeysWith(favs);
    });
    _prefetchArtistAvatars(profile.stats.topArtists);
  }

  void _prefetchArtistAvatars(List<(String, int)> artists) {
    if (_inTest || artists.isEmpty) return;
    for (final (name, _) in artists.take(8)) {
      if (_artistAvatars.containsKey(name)) continue;
      unawaited(
        lookupArtistAvatar(name).then((url) {
          _putArtistAvatar(name, url);
          if (mounted && url != null && url.isNotEmpty) {
            setState(() {});
          }
        }).catchError((_) {
          if (!_artistAvatars.containsKey(name)) {
            _putArtistAvatar(name, null);
          }
        }),
      );
    }
  }

  ProfileTrack _toProfileTrack(Track t) => ProfileTrack(
        source: t.source,
        id: t.id,
        title: t.title,
        artist: t.artist,
        artwork: t.artwork,
        durationSec: t.durationSec,
      );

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

  Future<Track> _hydrateTrackFromProfileTrack(ProfileTrack pt) async {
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

  Future<Track?> _resolveTrack(ProfileTrack pt) async {
    final k = '${pt.source}:${pt.id}';
    for (final t in [..._bundle.showcaseTracks, ..._bundle.favorites]) {
      if ('${t.source}:${t.id}' == k) return t;
    }
    return _safeCall(
      () => trackFromLink(
        source: pt.source,
        id: pt.id,
        title: pt.title,
        artist: pt.artist,
        artwork: pt.artwork,
      ),
    );
  }

  Future<void> _playShowcase(
    List<ProfileTrack> list, {
    int startIndex = 0,
    bool shuffle = false,
  }) async {
    if (list.isEmpty) return;
    tick();
    final clampedStart = startIndex.clamp(0, list.length - 1);
    final target = list[clampedStart];
    final targetKey = '${target.source}:${target.id}';
    if (!shuffle && _playingKey == targetKey) {
      try {
        if (_isPlaying) {
          await audio.pause();
        } else {
          await audio.play();
        }
        return;
      } catch (_) {}
    }

    final resolved = <Track>[];
    int? resolvedStartIdx;
    for (var i = 0; i < list.length; i++) {
      final t = await _resolveTrack(list[i]);
      if (t != null) {
        if (i == clampedStart) resolvedStartIdx = resolved.length;
        resolved.add(t);
      }
    }
    if (resolved.isEmpty) return;
    final matchedIdx = resolvedStartIdx ??
        resolved.indexWhere((t) => '${t.source}:${t.id}' == targetKey);
    final idx =
        matchedIdx >= 0 ? matchedIdx : clampedStart.clamp(0, resolved.length - 1);
    try {
      await audio.playList(resolved, idx, shuffle: shuffle);
    } catch (_) {}
  }

  Future<void> _playSingleProfileTrack(ProfileTrack pt) async {
    tick();
    final t = await _resolveTrack(pt);
    if (t == null) return;
    try {
      await audio.playList([t], 0);
    } catch (_) {}
  }

  Future<void> _toggleShowcaseLike(ProfileTrack pt) async {
    tick();
    final key = '${pt.source}:${pt.id}';
    final wasLiked = _likedKeys.contains(key);
    final t = await _resolveTrack(pt);
    if (!mounted || t == null) return;
    setState(() {
      final next = Set<String>.of(_likedKeys);
      wasLiked ? next.remove(key) : next.add(key);
      _likedKeys = next;
    });
    try {
      final liked = await toggleTrackFavoriteWithWave(t);
      favoritesVersion.value++;
      if (mounted) {
        setState(() {
          final next = Set<String>.of(_likedKeys);
          liked ? next.add(key) : next.remove(key);
          _likedKeys = next;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          final next = Set<String>.of(_likedKeys);
          wasLiked ? next.add(key) : next.remove(key);
          _likedKeys = next;
        });
      }
    }
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _openEditProfileDialog(_ProfileBundle b) => showDialog<void>(
        context: context,
        builder: (ctx) => _EditProfileDialog(
          initialBio: b.profile.bio ?? '',
          initialBannerUrl: b.profile.bannerUrl,
        ),
      );

  Future<void> _openShowcasePickerDialog(_ProfileBundle b) async {
    final seq = _loadSeq;
    final picked = await showDialog<List<Track>>(
      context: context,
      builder: (ctx) => _ShowcasePickerDialog(
        initialPicked: b.showcaseTracks,
        initialFavorites: b.favorites,
      ),
    );
    if (picked == null ||
        !mounted ||
        seq != _loadSeq) {
      return;
    }

    final keys = [for (final t in picked) '${t.source}:${t.id}'];
    final meta = <String, dynamic>{
      for (final t in picked)
        '${t.source}:${t.id}': _toProfileTrack(t).toJson(),
    };
    await _safeCall(() => setSetting(key: _showcaseKey, value: jsonEncode(keys)));
    await _safeCall(
      () => setSetting(key: _showcaseMetaKey, value: jsonEncode(meta)),
    );
    if (appGradient.value.mode == 'pinned') {
      final firstArt = picked.firstOrNull?.artwork;
      final valid = firstArt != null && firstArt.startsWith('https://');
      await _safeCall(
        () => saveAppGradient(
          appGradient.value.copyWith(
            art: valid ? firstArt : null,
            clearArt: !valid,
          ),
        ),
      );
    }
    if (!mounted ||
        seq != _loadSeq) {
      return;
    }

    final updatedProfile = b.profile.copyWith(
      showcase: [for (final t in picked) _toProfileTrack(t)],
    );
    setState(() {
      _bundle = b.copyWith(
        profile: updatedProfile,
        showcaseTracks: picked,
      );
    });
    _memOwn = _bundle;
    profileVersion.value++;
    _snack(tr('Vitrine atualizada'));
  }

  Future<void> _openFollowedDialog(_ProfileBundle b) => showDialog<void>(
        context: context,
        builder: (ctx) => _FollowedArtistsDialog(artists: b.followed, nav: widget.nav),
      );

  @override
  Widget build(BuildContext context) {
    final b = _bundle;
    _syncProfileBannerFlag(b.profile);

    return _buildProfileBody(
      context,
      b,
      showAmbientGlow: DesktopTokens.isGlass(),
    );
  }

  Widget _buildProfileBody(
    BuildContext context,
    _ProfileBundle b, {
    required bool showAmbientGlow,
  }) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final canvasBg = isDark ? const Color(0xFF000000) : const Color(0xFFF4F3EE);
    final p = b.profile;
    final banUrl = p.bannerUrl;
    final hasBanner = banUrl != null && banUrl.trim().isNotEmpty;

    return SingleChildScrollView(
      controller: _scrollCtrl,
      padding: const EdgeInsets.only(bottom: DesktopTokens.pageEndPadding),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Full-bleed V7 fashion-minimalism Hero (clean banner OR transparent plasma fallback)
          DesktopCascadeItem(
            index: 0,
            child: _buildHeroCard(
              context,
              b,
              canvasBg: canvasBg,
              hasBanner: hasBanner,
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(34, 0, 34, 0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                DesktopCascadeItem(
                  index: 1,
                  child: _buildMetaStrip(context, b),
                ),
                DesktopCascadeItem(
                  index: 2,
                  child: _buildEditorialSpread(context, b),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ─────────────────────────────────── 1. Full-Bleed Fashion-Minimalism Hero
  Widget _buildHeroCard(
    BuildContext context,
    _ProfileBundle b, {
    required Color canvasBg,
    required bool hasBanner,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final ink = isDark ? const Color(0xFFF6F6F8) : const Color(0xFF111214);
    final hairline = ink.withValues(alpha: isDark ? 0.085 : 0.11);
    final p = b.profile;
    final banUrl = p.bannerUrl;

    return LayoutBuilder(
      builder: (context, c) {
        final compact = c.maxWidth < 740;
        final banH = hasBanner ? (compact ? 170.0 : 210.0) : 0.0;
        final avatarSize = compact ? 84.0 : 108.0;
        final padH = compact ? 22.0 : 34.0;
        final topMinH = hasBanner ? (compact ? 56.0 : 84.0) : 36.0;

        final avatar = _buildHeroAvatar(
          context,
          p,
          size: avatarSize,
          ringColor: canvasBg,
        );
        final identity = _buildHeroIdentity(
          context,
          b,
          compact: compact,
          hasBanner: hasBanner,
        );

        return Stack(
          clipBehavior: Clip.none,
          children: [
            if (hasBanner && banUrl != null)
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                height: banH,
                child: _buildBannerStrip(context, banUrl, canvasBg: canvasBg),
              ),
            Padding(
              padding: EdgeInsets.fromLTRB(padH, 10, padH, 0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: EdgeInsets.only(bottom: hasBanner ? 0 : 8),
                    child: ConstrainedBox(
                      constraints: BoxConstraints(minHeight: topMinH),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Spacer(),
                            MouseRegion(
                              cursor: SystemMouseCursors.click,
                              child: GestureDetector(
                                onTap: () => _openEditProfileDialog(b),
                                child: Container(
                                  height: 28,
                                  padding: const EdgeInsets.symmetric(horizontal: 12),
                                  decoration: BoxDecoration(
                                    color: canvasBg.withValues(alpha: isDark ? 0.54 : 0.76),
                                    borderRadius: BorderRadius.circular(999),
                                    border: Border.all(
                                      color: ink.withValues(alpha: 0.16),
                                      width: 1,
                                    ),
                                  ),
                                  alignment: Alignment.center,
                                  child: Text(
                                    tr('Editar'),
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w500,
                                      color: ink.withValues(alpha: 0.84),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.only(bottom: 20),
                    decoration: BoxDecoration(
                      border: Border(bottom: BorderSide(color: hairline, width: 1)),
                    ),
                    child: compact
                        ? Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                crossAxisAlignment: CrossAxisAlignment.end,
                                children: [
                                  avatar,
                                  const SizedBox(width: 18),
                                  Expanded(child: identity),
                                ],
                              ),
                            ],
                          )
                        : Row(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              avatar,
                              const SizedBox(width: 24),
                              Expanded(child: identity),
                            ],
                          ),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildBannerStrip(
    BuildContext context,
    String bannerUrl, {
    required Color canvasBg,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return RepaintBoundary(
      child: ClipRect(
        child: ShaderMask(
          blendMode: BlendMode.dstIn,
          shaderCallback: (bounds) => LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              Colors.white.withValues(alpha: isDark ? 0.76 : 0.86),
              Colors.white.withValues(alpha: isDark ? 0.86 : 0.92),
              Colors.white.withValues(alpha: 0.14),
              Colors.transparent,
              Colors.transparent,
            ],
            stops: const [0.0, 0.34, 0.76, 0.91, 1.0],
          ).createShader(bounds),
          child: Image(
            image: artProvider(bannerUrl, size: 1200),
            fit: BoxFit.cover,
            alignment: const Alignment(0, -0.15),
            filterQuality: FilterQuality.medium,
            gaplessPlayback: true,
            errorBuilder: (_, _, _) => const SizedBox.shrink(),
          ),
        ),
      ),
    );
  }

  Widget _buildHeroAvatar(
    BuildContext context,
    Profile p, {
    required double size,
    required Color ringColor,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final ink = isDark ? const Color(0xFFF6F6F8) : const Color(0xFF111214);
    final hasArt = p.avatarUrl.isNotEmpty;
    final fallbackBg = isDark ? const Color(0xFF121215) : const Color(0xFFE4E2DC);
    final letter =
        (p.name.isEmpty ? '?' : p.name).characters.first.toUpperCase();
    final isLive = p.currentTrack != null;
    final fallbackChild = ColoredBox(
      color: fallbackBg,
      child: Center(
        child: Text(
          letter,
          style: TextStyle(
            fontSize: size * 0.36,
            fontWeight: FontWeight.w700,
            color: ink,
          ),
        ),
      ),
    );

    // Pure monochrome flush circular avatar: crisp 1px rim directly hugging photo (zero double halo).
    return SizedBox.square(
      dimension: size,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Container(
            width: size,
            height: size,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: fallbackBg,
            ),
            foregroundDecoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(
                color: ink.withValues(alpha: isDark ? 0.16 : 0.12),
                width: 1.0,
              ),
            ),
            clipBehavior: Clip.antiAlias,
            child: hasArt
                ? SizedBox.expand(
                    child: Image(
                      image: artProvider(p.avatarUrl, size: size),
                      fit: BoxFit.cover,
                      gaplessPlayback: true,
                      errorBuilder: (_, _, _) => fallbackChild,
                    ),
                  )
                : fallbackChild,
          ),
          if (isLive)
            Positioned(
              right: 3,
              bottom: 3,
              child: Container(
                width: 13,
                height: 13,
                decoration: BoxDecoration(
                  color: const Color(0xFF7FDCA4),
                  shape: BoxShape.circle,
                  border: Border.all(color: ringColor, width: 2.2),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildHeroIdentity(
    BuildContext context,
    _ProfileBundle b, {
    required bool compact,
    bool hasBanner = false,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final ink = isDark ? const Color(0xFFF6F6F8) : const Color(0xFF111214);
    final ink2 = ink.withValues(alpha: isDark ? 0.54 : 0.60);
    final p = b.profile;
    return FlowTextVeil(
      enabled: !hasBanner,
      padX: 26,
      padY: 14,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: Text(
                  p.name.isEmpty ? 'Waveform' : p.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: compact ? 26 : 34,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -1.1,
                    height: 1.06,
                    color: ink,
                  ),
                ),
              ),
            ],
          ),
          if (p.bio != null && p.bio!.trim().isNotEmpty) ...[
            const SizedBox(height: 6),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: Text(
                p.bio!.trim(),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13.2,
                  height: 1.4,
                  color: ink2,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildMetaStrip(BuildContext context, _ProfileBundle b) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final ink = isDark ? const Color(0xFFF6F6F8) : const Color(0xFF111214);
    final ink2 = ink.withValues(alpha: isDark ? 0.54 : 0.60);
    final hairline = ink.withValues(alpha: isDark ? 0.085 : 0.11);
    final p = b.profile;
    final liveTrack = p.currentTrack;
    final counters = _buildHeroCounters(context, b);

    if (counters.isEmpty && liveTrack == null) {
      return const SizedBox.shrink();
    }

    return Container(
      padding: const EdgeInsets.symmetric(vertical: 14),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: hairline, width: 1)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Wrap(
              spacing: 26,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: counters,
            ),
          ),
          if (liveTrack != null) ...[
            const SizedBox(width: 16),
            MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                onTap: () => _playSingleProfileTrack(liveTrack),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.graphic_eq_rounded, size: 15, color: ink),
                    const SizedBox(width: 8),
                    _TrackCoverThumb(
                      url: liveTrack.artwork,
                      size: 22,
                      borderRadius: 4,
                    ),
                    const SizedBox(width: 8),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 240),
                      child: Text.rich(
                        TextSpan(
                          children: [
                            TextSpan(
                              text: liveTrack.title,
                              style: TextStyle(
                                fontSize: 12.2,
                                fontWeight: FontWeight.w600,
                                color: ink,
                              ),
                            ),
                            if (liveTrack.artist.isNotEmpty)
                              TextSpan(
                                text: ' · ${liveTrack.artist}',
                                style: TextStyle(
                                  fontSize: 12.2,
                                  color: ink2,
                                ),
                              ),
                          ],
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  List<Widget> _buildHeroCounters(BuildContext context, _ProfileBundle b) => [
        _CounterPill(
          count: b.followed.length,
          label: tr('seguindo'),
          onTap: () => _openFollowedDialog(b),
        ),
        _CounterPill(
          count: b.favorites.length,
          label: tr('nas curtidas'),
          onTap: () {
            tick();
            widget.nav.selectTab(DesktopNavTab.favorites);
          },
        ),
      ];

  // ─────────────────────────────────── 2. Editorial 2-Column Spread (Zero boxes, dynamic flow!)
  Widget _buildEditorialSpread(BuildContext context, _ProfileBundle b) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final ink = isDark ? const Color(0xFFF6F6F8) : const Color(0xFF111214);
    final hairline = ink.withValues(alpha: isDark ? 0.085 : 0.11);

    final leftItems = <Widget>[
      _buildShowcaseSection(context, b),
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 20),
        child: Divider(height: 1, thickness: 1, color: hairline),
      ),
      _buildPlaylistsSection(context, b),
    ];

    final rightItems = <Widget>[_buildWeeklyRhythmSection(context, b)];

    return LayoutBuilder(
      builder: (context, c) {
        final wide = c.maxWidth >= 820;
        if (!wide) {
          return Padding(
            padding: const EdgeInsets.only(top: 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                ...leftItems,
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 20),
                    child: Divider(height: 1, thickness: 1, color: hairline),
                  ),
                ...rightItems,
              ],
            ),
          );
        }

        // No IntrinsicHeight! LayoutBuilder inside IntrinsicHeight under-reports height
        // and clips playlists under the footer. CustomPaint draws the 1px vertical
        // hairline cleanly across whichever column is taller while scrolling 100% smoothly.
        final leftFrac = c.maxWidth >= 1560
            ? 0.60
            : (c.maxWidth >= 1240 ? 0.57 : 0.54);
        final leftW = ((c.maxWidth - 1) * leftFrac).floorToDouble();
        final rightW = c.maxWidth - 1 - leftW;
        final colPad = c.maxWidth >= 1360 ? 34.0 : 28.0;
        return CustomPaint(
          foregroundPainter: _VerticalHairlinePainter(
            x: leftW,
            color: hairline,
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: leftW,
                child: Padding(
                  padding: EdgeInsets.only(top: 20, right: colPad),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: leftItems,
                  ),
                ),
              ),
              const SizedBox(width: 1),
              SizedBox(
                width: rightW,
                child: Padding(
                  padding: EdgeInsets.only(top: 20, left: colPad),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: rightItems,
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildWeeklyRhythmSection(BuildContext context, _ProfileBundle b) {
    final p = b.profile;
    final s = p.stats;
    final wkHours = b.weekData != null
        ? rollingWeekToMonToSun(b.weekData!.days, from: b.weekData!.from)
        : s.weekHours;
    final days = (wkHours != null && wkHours.length == 7)
        ? wkHours
        : const [0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0];

    final dpRaw = b.dayParts;
    String? peakPart;
    if (dpRaw != null && dpRaw.length == 4) {
      final maxDp = dpRaw.fold<double>(0, math.max);
      if (maxDp > 0) {
        var peakIdx = 0;
        for (var i = 1; i < 4; i++) {
          if (dpRaw[i] > dpRaw[peakIdx]) peakIdx = i;
        }
        final names = [tr('Madrugada'), tr('Manhã'), tr('Tarde'), tr('Noite')];
        peakPart = names[peakIdx];
      }
    }

    final topA = s.topArtists.firstOrNull;
    final topName = topA?.$1;

    return ProfileWeeklyRhythm(
      days: days,
      playsCount: s.plays,
      peakDayPart: peakPart,
      topArtistName: topName,
      rows: 7,
      matrixHeight: 72,
      onTapWeek: () {
              tick();
              widget.nav.selectTab(DesktopNavTab.week);
            },
      onTapArtist: topName != null && topName.isNotEmpty
          ? () {
              tick();
              widget.nav.openArtistView(topName);
            }
          : null,
    );
  }

  Widget _sectionHeader(
    BuildContext context, {
    required String title,
    String? metaText,
    Widget? trailing,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final ink = isDark ? const Color(0xFFF6F6F8) : const Color(0xFF111214);
    final ink3 = ink.withValues(alpha: isDark ? 0.34 : 0.44);
    return Row(
      children: [
        Text(
          title,
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w700,
            letterSpacing: -0.2,
            color: ink,
          ),
        ),
        const Spacer(),
        if (metaText != null && metaText.isNotEmpty)
          Text(
            metaText,
            style: TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.w600,
              letterSpacing: 1.25,
              color: ink3,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        if (trailing != null) ...[
          if (metaText != null && metaText.isNotEmpty) const SizedBox(width: 8),
          trailing,
        ],
      ],
    );
  }

  // ── Left Column Top: Vitrine (zero grey box, dynamically shrinks if few tracks!)
  Widget _buildShowcaseSection(BuildContext context, _ProfileBundle b) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final ink = isDark ? const Color(0xFFF6F6F8) : const Color(0xFF111214);
    final ink2 = ink.withValues(alpha: isDark ? 0.54 : 0.60);
    final hairline = ink.withValues(alpha: isDark ? 0.085 : 0.11);
    final list = b.profile.showcase.take(showcaseMax).toList();

    final metaStr = list.isEmpty
        ? null
        : '01 / ${list.length.toString().padLeft(2, '0')}';

    final actions = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (list.length > 1)
          IconButton(
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints.tightFor(width: 28, height: 28),
            padding: EdgeInsets.zero,
            tooltip: tr('Aleatório'),
            onPressed: () => _playShowcase(list, startIndex: 0, shuffle: true),
            icon: Icon(Icons.shuffle_rounded, size: 15, color: ink2),
          ),
        IconButton(
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints.tightFor(width: 28, height: 28),
            padding: EdgeInsets.zero,
            tooltip: tr('Editar vitrine'),
            onPressed: () => _openShowcasePickerDialog(b),
            icon: Icon(Icons.edit_outlined, size: 15, color: ink2),
          ),
      ],
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        _sectionHeader(
          context,
          title: tr('Vitrine'),
          metaText: metaStr,
          trailing: actions,
        ),
        const SizedBox(height: 12),
        if (list.isEmpty)
          // Compact single-row prompt so Playlists immediately slide up with ZERO void!
          InkWell(
            onTap: () => _openShowcasePickerDialog(b),
            child: Container(
              padding: const EdgeInsets.symmetric(vertical: 12),
              decoration: BoxDecoration(
                border: Border(
                  top: BorderSide(color: hairline),
                  bottom: BorderSide(color: hairline),
                ),
              ),
              child: Row(
                children: [
                  Icon(Icons.push_pin_outlined, size: 16, color: ink2),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      tr('Fixe até {n} faixas favoritas')
                          .replaceAll('{n}', '$showcaseMax'),
                      style: TextStyle(fontSize: 12.8, color: ink2),
                    ),
                  ),
                  Text(
                    tr('Escolher').toUpperCase(),
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 1.1,
                      color: ink,
                    ),
                  ),
                ],
              ),
            ),
          )
        else ...[
          _ShowcaseHeroCard(
            track: list.first,
            solo: list.length == 1,
            inTest: _inTest,
            isCurrent:
                _playingKey == '${list.first.source}:${list.first.id}',
            isPlaying: _isPlaying &&
                _playingKey == '${list.first.source}:${list.first.id}',
            isLiked: _likedKeys.contains(
              '${list.first.source}:${list.first.id}',
            ),
            onPlay: () => _playShowcase(list, startIndex: 0),
            onToggleLike: () => _toggleShowcaseLike(list.first),
            onArtistTap: (name) {
              if (list.first.artist.trim().isNotEmpty) {
                widget.nav.openArtistView(
                  name,
                  source: list.first.source,
                );
              }
            },
            onMenu: () => _openTrackMenu(list.first),
          ),
          for (var i = 1; i < list.length; i++) ...[
            Divider(height: 1, thickness: 1, color: hairline),
            _ShowcaseRankRow(
              rank: i + 1,
              track: list[i],
              isCurrent: _playingKey == '${list[i].source}:${list[i].id}',
              isPlaying: _isPlaying &&
                  _playingKey == '${list[i].source}:${list[i].id}',
              isLiked: _likedKeys.contains(
                '${list[i].source}:${list[i].id}',
              ),
              onPlay: () => _playShowcase(list, startIndex: i),
              onToggleLike: () => _toggleShowcaseLike(list[i]),
              onArtistTap: (name) {
                if (list[i].artist.trim().isNotEmpty) {
                  widget.nav.openArtistView(
                    name,
                    source: list[i].source,
                  );
                }
              },
              onMenu: () => _openTrackMenu(list[i]),
            ),
          ],
          if (list.length < showcaseMax) ...[
            Divider(height: 1, thickness: 1, color: hairline),
            _ShowcaseAddSlot(
              currentCount: list.length,
              maxCount: showcaseMax,
              onTap: () => _openShowcasePickerDialog(b),
            ),
          ],
        ],
      ],
    );
  }

  Future<void> _openTrackMenu(ProfileTrack pt) async {
    final t = await _resolveTrack(pt);
    if (mounted && t != null) showTrackMenu(context, t);
  }

  // ─────────────────────────────────── 4. Borderless Playlists (zero boxes!)
  Widget _buildPlaylistsSection(BuildContext context, _ProfileBundle b) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final ink2 = (isDark ? const Color(0xFFF6F6F8) : const Color(0xFF111214))
        .withValues(alpha: isDark ? 0.54 : 0.60);
    final cards = <Widget>[];

    {
      final byId = {for (final pl in b.playlists) pl.id: pl};
      final ids = b.orderedTileIds.isNotEmpty
          ? b.orderedTileIds
          : <String>[favTileId, for (final pl in b.playlists) pl.id];

      for (final id in ids) {
        if (id == favTileId) {
          cards.add(
            _ProfilePlaylistCard(
              title: tr('Curtidas'),
              subtitle: tracksWord(b.favorites.length),
              cover: favTileCoverWidget(context),
              canPlay: b.favorites.isNotEmpty,
              onTap: () {
                tick();
                widget.nav.selectTab(DesktopNavTab.favorites);
              },
              onPlay: () {
                if (b.favorites.isEmpty) return;
                tick();
                try {
                  audio.playList(b.favorites, 0, shuffle: false);
                } catch (_) {}
              },
            ),
          );
        } else {
          final pl = byId[id];
          if (pl == null) continue;
          cards.add(
            _ProfilePlaylistCard(
              title: pl.name,
              subtitle: tracksWord(pl.tracks.length),
              cover: playlistCoverWidget(context, pl),
              canPlay: pl.tracks.isNotEmpty,
              onTap: () {
                tick();
                widget.nav.openPlaylist(pl.id);
              },
              onPlay: () {
                if (pl.tracks.isEmpty) return;
                tick();
                try {
                  audio.playList(pl.tracks, 0, shuffle: false);
                } catch (_) {}
              },
            ),
          );
        }
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        _sectionHeader(
          context,
          title: tr('Playlists'),
          metaText: cards.isNotEmpty ? '${tr('TODAS').toUpperCase()} ${cards.length}' : null,
          trailing: IconButton(
                  visualDensity: VisualDensity.compact,
                  constraints: const BoxConstraints.tightFor(width: 26, height: 26),
                  padding: EdgeInsets.zero,
                  tooltip: tr('Nova playlist'),
                  onPressed: () => unawaited(newPlaylistDialog(context)),
                  icon: Icon(Icons.add_rounded, size: 17, color: ink2),
                ),
        ),
        const SizedBox(height: 12),
        if (cards.isEmpty)
          Text(
            tr('Ainda não há playlists'),
            style: TextStyle(fontSize: 12.5, color: ink2),
          )
        else
          LayoutBuilder(
            builder: (context, c) {
              final cols = (c.maxWidth / 138).floor().clamp(2, 6);
              final rows = <Widget>[];
              for (var i = 0; i < cards.length; i += cols) {
                if (i > 0) rows.add(const SizedBox(height: 16));
                rows.add(
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (var j = 0; j < cols; j++) ...[
                        if (j > 0) const SizedBox(width: 14),
                        if (i + j < cards.length)
                          Expanded(child: cards[i + j])
                        else
                          const Expanded(child: SizedBox.shrink()),
                      ],
                    ],
                  ),
                );
              }
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: rows,
              );
            },
          ),
      ],
    );
  }

}

// ─────────────────────────────────── Small UI Components

class _VerticalHairlinePainter extends CustomPainter {
  const _VerticalHairlinePainter({required this.x, required this.color});

  final double x;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.height <= 0) return;
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1.0;
    canvas.drawLine(Offset(x + 0.5, 0), Offset(x + 0.5, size.height), paint);
  }

  @override
  bool shouldRepaint(covariant _VerticalHairlinePainter oldDelegate) =>
      oldDelegate.x != x || oldDelegate.color != color;
}

class _CounterPill extends StatelessWidget {
  const _CounterPill({
    required this.count,
    required this.label,
    required this.onTap,
  });

  final int count;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final ink = isDark ? const Color(0xFFF6F6F8) : const Color(0xFF111214);
    final ink3 = ink.withValues(alpha: isDark ? 0.36 : 0.46);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Text.rich(
            TextSpan(
              children: [
                TextSpan(
                  text: '$count ',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: ink,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                TextSpan(
                  text: label.toUpperCase(),
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 1.2,
                    color: ink3,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ShowcaseHeroCard extends StatefulWidget {
  const _ShowcaseHeroCard({
    required this.track,
    required this.solo,
    required this.inTest,
    required this.isCurrent,
    required this.isPlaying,
    required this.isLiked,
    required this.onPlay,
    required this.onToggleLike,
    required this.onArtistTap,
    required this.onMenu,
  });

  final ProfileTrack track;
  final bool solo;
  final bool inTest;
  final bool isCurrent;
  final bool isPlaying;
  final bool isLiked;
  final VoidCallback onPlay;
  final VoidCallback onToggleLike;
  final ValueChanged<String> onArtistTap;
  final VoidCallback onMenu;

  @override
  State<_ShowcaseHeroCard> createState() => _ShowcaseHeroCardState();
}

class _ShowcaseHeroCardState extends State<_ShowcaseHeroCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final ink = isDark ? const Color(0xFFF6F6F8) : const Color(0xFF111214);
    final ink2 = ink.withValues(alpha: isDark ? 0.54 : 0.60);
    final ink3 = ink.withValues(alpha: isDark ? 0.34 : 0.44);
    final ctaBg = ink;
    final ctaFg = isDark ? const Color(0xFF050506) : const Color(0xFFF4F3EE);
    final t = widget.track;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onPlay,
        onSecondaryTap: widget.onMenu,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          padding: const EdgeInsets.symmetric(vertical: 12),
          color: _hovered ? ink.withValues(alpha: 0.03) : Colors.transparent,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              _TrackCoverThumb(
                url: t.artwork,
                size: 74,
                borderRadius: 5,
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      t.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 18.5,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.45,
                        height: 1.18,
                        color: ink,
                      ),
                    ),
                    const SizedBox(height: 3),
                    if (t.artist.trim().isEmpty)
                      Text(
                        tr('Desconhecido'),
                        style: TextStyle(fontSize: 12.6, color: ink2),
                      )
                    else
                      ArtistNames(
                        names: splitArtists(t.artist),
                        onTap: widget.onArtistTap,
                        style: TextStyle(fontSize: 12.6, color: ink2),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              SizedBox(
                width: 28,
                height: 28,
                child: (_hovered || widget.isLiked)
                    ? IconButton(
                        style: IconButton.styleFrom(
                          fixedSize: const Size.square(28),
                          minimumSize: const Size.square(28),
                          padding: EdgeInsets.zero,
                        ),
                        tooltip: widget.isLiked
                            ? tr('Remover das curtidas')
                            : tr('Curtir'),
                        onPressed: widget.onToggleLike,
                        icon: Icon(
                          widget.isLiked
                              ? Icons.favorite_rounded
                              : Icons.favorite_border_rounded,
                          size: 15,
                          color: widget.isLiked ? const Color(0xFFEF4444) : ink2,
                        ),
                      )
                    : null,
              ),
              const SizedBox(width: 6),
              SizedBox(
                width: 40,
                child: Text(
                  t.durationSec > 0 ? _fmtDur(t.durationSec) : '',
                  textAlign: TextAlign.right,
                  style: TextStyle(
                    fontSize: 11.5,
                    color: ink3,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
              const SizedBox(width: 10),
              AnimatedScale(
                scale: _hovered ? 1.06 : 1.0,
                duration: const Duration(milliseconds: 140),
                child: Material(
                  color: ctaBg,
                  shape: const CircleBorder(),
                  elevation: 0,
                  child: InkWell(
                    customBorder: const CircleBorder(),
                    onTap: widget.onPlay,
                    child: SizedBox.square(
                      dimension: 38,
                      child: Icon(
                        widget.isPlaying
                            ? Icons.pause_rounded
                            : Icons.play_arrow_rounded,
                        size: 20,
                        color: ctaFg,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ShowcaseRankRow extends StatefulWidget {
  const _ShowcaseRankRow({
    required this.rank,
    required this.track,
    required this.isCurrent,
    required this.isPlaying,
    required this.isLiked,
    required this.onPlay,
    required this.onToggleLike,
    required this.onArtistTap,
    required this.onMenu,
  });

  final int rank;
  final ProfileTrack track;
  final bool isCurrent;
  final bool isPlaying;
  final bool isLiked;
  final VoidCallback onPlay;
  final VoidCallback onToggleLike;
  final ValueChanged<String> onArtistTap;
  final VoidCallback onMenu;

  @override
  State<_ShowcaseRankRow> createState() => _ShowcaseRankRowState();
}

class _ShowcaseRankRowState extends State<_ShowcaseRankRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final ink = isDark ? const Color(0xFFF6F6F8) : const Color(0xFF111214);
    final ink2 = ink.withValues(alpha: isDark ? 0.54 : 0.60);
    final ink3 = ink.withValues(alpha: isDark ? 0.34 : 0.44);
    final t = widget.track;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onPlay,
        onSecondaryTap: widget.onMenu,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          padding: const EdgeInsets.symmetric(vertical: 8),
          color: _hovered ? ink.withValues(alpha: 0.035) : Colors.transparent,
          child: Row(
            children: [
              SizedBox(
                width: 22,
                child: widget.isCurrent
                    ? Icon(
                        widget.isPlaying
                            ? Icons.graphic_eq_rounded
                            : Icons.play_arrow_rounded,
                        size: 14,
                        color: ink,
                      )
                    : (_hovered
                        ? Icon(Icons.play_arrow_rounded, size: 15, color: ink)
                        : Text(
                            widget.rank.toString().padLeft(2, '0'),
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: ink3,
                              fontFeatures: const [FontFeature.tabularFigures()],
                            ),
                          )),
              ),
              const SizedBox(width: 10),
              _TrackCoverThumb(
                url: t.artwork,
                size: 38,
                borderRadius: 4,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      t.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13.2,
                        fontWeight: FontWeight.w600,
                        color: ink,
                      ),
                    ),
                    const SizedBox(height: 1),
                    if (t.artist.trim().isEmpty)
                      Text(
                        tr('Desconhecido'),
                        style: TextStyle(fontSize: 11.5, color: ink2),
                      )
                    else
                      ArtistNames(
                        names: splitArtists(t.artist),
                        onTap: widget.onArtistTap,
                        style: TextStyle(fontSize: 11.5, color: ink2),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              SizedBox(
                width: 28,
                height: 28,
                child: (widget.isLiked || _hovered)
                    ? IconButton(
                        style: IconButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          fixedSize: const Size.square(28),
                          minimumSize: const Size.square(28),
                          padding: EdgeInsets.zero,
                        ),
                        tooltip: widget.isLiked
                            ? tr('Remover das curtidas')
                            : tr('Curtir'),
                        onPressed: widget.onToggleLike,
                        icon: Icon(
                          widget.isLiked
                              ? Icons.favorite_rounded
                              : Icons.favorite_border_rounded,
                          size: 15,
                          color: widget.isLiked ? const Color(0xFFEF4444) : ink2,
                        ),
                      )
                    : null,
              ),
              const SizedBox(width: 6),
              SizedBox(
                width: 40,
                child: Text(
                  t.durationSec > 0 ? _fmtDur(t.durationSec) : '',
                  textAlign: TextAlign.right,
                  style: TextStyle(
                    fontSize: 11.5,
                    color: ink3,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
              const SizedBox(width: 10),
              SizedBox(
                width: 38,
                height: 28,
                child: Center(
                  child: _hovered
                      ? IconButton(
                          style: IconButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            fixedSize: const Size.square(28),
                            minimumSize: const Size.square(28),
                            padding: EdgeInsets.zero,
                          ),
                          tooltip: tr('Mais'),
                          onPressed: widget.onMenu,
                          icon: Icon(Icons.more_horiz_rounded, size: 16, color: ink2),
                        )
                      : null,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ShowcaseAddSlot extends StatefulWidget {
  const _ShowcaseAddSlot({
    required this.currentCount,
    required this.maxCount,
    required this.onTap,
  });

  final int currentCount;
  final int maxCount;
  final VoidCallback onTap;

  @override
  State<_ShowcaseAddSlot> createState() => _ShowcaseAddSlotState();
}

class _ShowcaseAddSlotState extends State<_ShowcaseAddSlot> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final ink = isDark ? const Color(0xFFF6F6F8) : const Color(0xFF111214);
    final ink3 = ink.withValues(alpha: isDark ? 0.36 : 0.46);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 9),
          child: Row(
            children: [
              SizedBox(
                width: 22,
                child: Icon(
                  Icons.add_rounded,
                  size: 15,
                  color: _hovered ? ink : ink3,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  tr('Adicionar faixa à vitrine'),
                  style: TextStyle(
                    fontSize: 12.2,
                    fontWeight: FontWeight.w500,
                    color: _hovered ? ink : ink3,
                  ),
                ),
              ),
              Text(
                '${widget.currentCount} / ${widget.maxCount}',
                style: TextStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w600,
                  color: ink3,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ProfilePlaylistCard extends StatefulWidget {
  const _ProfilePlaylistCard({
    required this.title,
    required this.subtitle,
    required this.cover,
    required this.canPlay,
    required this.onTap,
    this.onPlay,
  });

  final String title;
  final String subtitle;
  final Widget cover;
  final bool canPlay;
  final VoidCallback onTap;
  final VoidCallback? onPlay;

  @override
  State<_ProfilePlaylistCard> createState() => _ProfilePlaylistCardState();
}

class _ProfilePlaylistCardState extends State<_ProfilePlaylistCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final ink = isDark ? const Color(0xFFF6F6F8) : const Color(0xFF111214);
    final ink2 = ink.withValues(alpha: isDark ? 0.54 : 0.60);
    final ctaBg = ink;
    final ctaFg = isDark ? const Color(0xFF050506) : const Color(0xFFF4F3EE);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedSlide(
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOutCubic,
          offset: _hovered ? const Offset(0, -0.015) : Offset.zero,
          child: RepaintBoundary(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                AspectRatio(
                  aspectRatio: 1,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(5),
                        child: SizedBox.expand(child: widget.cover),
                      ),
                      if (widget.canPlay && widget.onPlay != null)
                        Positioned(
                          right: 7,
                          bottom: 7,
                          child: AnimatedOpacity(
                            duration: const Duration(milliseconds: 140),
                            opacity: _hovered ? 1.0 : 0.0,
                            child: IgnorePointer(
                              ignoring: !_hovered,
                              child: Material(
                                color: ctaBg,
                                elevation: 2,
                                shape: const CircleBorder(),
                                child: InkWell(
                                  customBorder: const CircleBorder(),
                                  onTap: widget.onPlay,
                                  child: SizedBox.square(
                                    dimension: 34,
                                    child: Icon(
                                      Icons.play_arrow_rounded,
                                      size: 20,
                                      color: ctaFg,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  widget.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.6,
                    fontWeight: FontWeight.w600,
                    color: ink,
                  ),
                ),
                const SizedBox(height: 1),
                Text(
                  widget.subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: ink2),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ProfileCircleAvatar extends StatelessWidget {
  const _ProfileCircleAvatar({
    required this.url,
    required this.size,
    required this.letter,
    this.borderColor,
    this.borderWidth = 1.0,
  });

  final String? url;
  final double size;
  final String letter;
  final Color? borderColor;
  final double borderWidth;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final hasArt = url != null && url!.isNotEmpty;
    final bg = isDark ? const Color(0xFF16181F) : const Color(0xFFE5E3DB);
    final artBg = isDark ? const Color(0xFF14161C) : const Color(0xFFE6E4DC);
    final letterBox = ColoredBox(
      color: bg,
      child: Center(
        child: Text(
          letter,
          style: TextStyle(
            fontSize: size * 0.37,
            fontWeight: FontWeight.w700,
            color: cs.onSurface,
          ),
        ),
      ),
    );

    return SizedBox.square(
      dimension: size,
      child: Container(
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: hasArt ? artBg : bg,
        ),
        foregroundDecoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(
            color: borderColor ??
                (isDark ? Colors.white : Colors.black).withValues(alpha: 0.09),
            width: borderWidth,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: EdgeInsets.all(math.max(0.0, borderWidth - 0.5)),
          child: ClipOval(
            child: hasArt
                ? SizedBox.expand(
                    child: Image(
                      image: artProvider(url!, size: size),
                      fit: BoxFit.cover,
                      gaplessPlayback: true,
                      errorBuilder: (_, _, _) => letterBox,
                    ),
                  )
                : letterBox,
          ),
        ),
      ),
    );
  }
}

class _TrackCoverThumb extends StatelessWidget {
  const _TrackCoverThumb({
    required this.url,
    required this.size,
    this.borderRadius = 12.0,
  });
  final String? url;
  final double size;
  final double borderRadius;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final tileBg = isDark ? const Color(0xFF14161C) : const Color(0xFFE6E4DC);
    final hasArt = url != null && url!.isNotEmpty;
    final radius = BorderRadius.circular(borderRadius);
    final fallback = ColoredBox(
      color: tileBg,
      child: Center(
        child: Icon(
          Icons.music_note_rounded,
          size: size * 0.42,
          color: cs.onSurfaceVariant,
        ),
      ),
    );
    return SizedBox.square(
      dimension: size,
      child: Container(
        decoration: BoxDecoration(
          color: tileBg,
          borderRadius: radius,
        ),
        foregroundDecoration: BoxDecoration(
          borderRadius: radius,
          border: Border.all(
            color: (isDark ? Colors.white : Colors.black).withValues(alpha: 0.09),
            width: 1.0,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.all(0.5),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(math.max(0.0, borderRadius - 0.5)),
            child: hasArt
                ? SizedBox.expand(
                    child: Image(
                      image: artProvider(url!, size: size),
                      fit: BoxFit.cover,
                      gaplessPlayback: true,
                      errorBuilder: (_, _, _) => fallback,
                    ),
                  )
                : fallback,
          ),
        ),
      ),
    );
  }
}

ThemeData _opaqueProfileDialogTheme(BuildContext context) =>
    desktopSolidDialogTheme(context);

// ─────────────────────────────────── Dialog 1: Edit Profile

class _EditProfileDialog extends StatefulWidget {
  const _EditProfileDialog({
    required this.initialBio,
    required this.initialBannerUrl,
  });

  final String initialBio;
  final String? initialBannerUrl;

  @override
  State<_EditProfileDialog> createState() => _EditProfileDialogState();
}

class _EditProfileDialogState extends State<_EditProfileDialog> {
  late final TextEditingController _nameCtrl = TextEditingController(
    text: ownerName,
  );
  late final TextEditingController _bioCtrl = TextEditingController(
    text: widget.initialBio,
  );

  late String? _bannerUrl = widget.initialBannerUrl;
  bool _uploadingMedia = false;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _nameCtrl.dispose();
    _bioCtrl.dispose();
    super.dispose();
  }

  Future<void> _changeMedia(Future<void> Function() change) async {
    setState(() {
      _uploadingMedia = true;
      _error = null;
    });
    try {
      await change();
    } catch (_) {
      if (mounted) setState(() => _error = tr('Não foi possível abrir a imagem'));
    } finally {
      if (mounted) setState(() => _uploadingMedia = false);
    }
  }

  Future<void> _pickAvatar() => _changeMedia(() async {
        final path = await pickAndCrop(
          context,
          shape: CropShape.circle,
          maxWidth: 512,
          maxHeight: 512,
        );
        try {
          if (path != null) await saveProfileAvatar(File(path));
        } finally {
          await cleanupTempCropFile(path);
        }
      });

  Future<void> _removeAvatar() async {
    final ok = await showPolyConfirmDialog(
      context,
      title: tr('Remover a foto do perfil?'),
      message: tr('O avatar atual será excluído.'),
    );
    if (ok && mounted) await _changeMedia(() => saveProfileAvatar(null));
  }

  Future<void> _saveBanner(File? picked) async {
    final old = _bannerUrl;
    final url = picked == null ? '' : await keepProfileImage(picked, 'banner');
    await setSetting(key: _bannerKey, value: url);
    if (mounted) setState(() => _bannerUrl = url.isEmpty ? null : url);
    profileVersion.value++;
    if (old != null) await deleteProfileImage(old);
  }

  Future<void> _pickBanner() => _changeMedia(() async {
        final path = await pickAndCrop(
          context,
          shape: CropShape.rect,
          aspectRatio: 3,
          maxWidth: 1024,
          maxHeight: 1024,
        );
        try {
          if (path != null) await _saveBanner(File(path));
        } finally {
          await cleanupTempCropFile(path);
        }
      });

  Future<void> _removeBanner() async {
    final ok = await showPolyConfirmDialog(
      context,
      title: tr('Remover a capa do perfil?'),
      message: tr('A capa atual do perfil será excluída.'),
    );
    if (ok && mounted) await _changeMedia(() => _saveBanner(null));
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await setSetting(key: _bioKey, value: _bioCtrl.text.trim());
      final name = _nameCtrl.text.trim();
      if (name != ownerName) {
        await saveProfileName(name);
      } else {
        profileVersion.value++;
      }
      if (mounted) Navigator.of(context).pop();
    } catch (_) {
      if (mounted) setState(() => _error = tr('Não foi possível salvar'));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final dialogBg = DesktopTokens.dialogSurface(context);
    final avatarUrl = profileAvatar;
    final hasBanner = _bannerUrl != null;
    final hasAvatar = avatarUrl.isNotEmpty;
    final letter = profileName.characters.first.toUpperCase();

    return Theme(
      data: _opaqueProfileDialogTheme(context),
      child: Dialog(
        backgroundColor: dialogBg,
        surfaceTintColor: Colors.transparent,
        shape: DesktopTokens.dialogShape(context),
        clipBehavior: Clip.antiAlias,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(24, 22, 24, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        tr('Editar perfil'),
                        style: const TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: tr('Fechar'),
                      onPressed: () => Navigator.of(context).pop(),
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                // .ep-media preview card
                ClipRRect(
                  borderRadius: BorderRadius.circular(20),
                  child: SizedBox(
                    height: 124,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        if (hasBanner)
                          Image(
                            image: artProvider(_bannerUrl!, size: 600),
                            fit: BoxFit.cover,
                            errorBuilder: (_, _, _) => ColoredBox(
                              color: isDark
                                  ? const Color(0xFF14161C)
                                  : const Color(0xFFE5E3DB),
                            ),
                          )
                        else
                          DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topLeft,
                                end: Alignment.bottomRight,
                                colors: [
                                  isDark
                                      ? const Color(0xFF181B24)
                                      : const Color(0xFFE8E6DE),
                                  isDark
                                      ? const Color(0xFF0E1015)
                                      : const Color(0xFFDCD9CF),
                                ],
                              ),
                            ),
                          ),
                        Positioned(
                          left: 16,
                          bottom: 14,
                          child: Stack(
                            clipBehavior: Clip.none,
                            children: [
                              _ProfileCircleAvatar(
                                url: avatarUrl,
                                size: 72,
                                letter: letter,
                                borderColor: dialogBg,
                                borderWidth: 3.0,
                              ),
                            Positioned(
                              right: -4,
                              bottom: -4,
                              child: Material(
                                color: cs.primary,
                                shape: const CircleBorder(),
                                child: InkWell(
                                  customBorder: const CircleBorder(),
                                  onTap: _uploadingMedia ? null : _pickAvatar,
                                  child: SizedBox.square(
                                    dimension: 28,
                                    child: Icon(
                                      Icons.photo_camera_rounded,
                                      size: 16,
                                      color: cs.onPrimary,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      Positioned(
                        right: 10,
                        top: 10,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            _OverlayMediaBtn(
                              icon: Icons.wallpaper_rounded,
                              label: hasBanner
                                  ? tr('Alterar capa')
                                  : tr('Adicionar capa'),
                              onTap: _uploadingMedia ? null : _pickBanner,
                            ),
                            if (hasBanner) ...[
                              const SizedBox(width: 6),
                              _OverlayMediaBtn(
                                icon: Icons.delete_outline_rounded,
                                tooltip: tr('Remover capa'),
                                onTap: _uploadingMedia ? null : _removeBanner,
                              ),
                            ],
                            if (hasAvatar) ...[
                              const SizedBox(width: 6),
                              _OverlayMediaBtn(
                                icon: Icons.person_off_outlined,
                                tooltip: tr('Remover avatar'),
                                onTap: _uploadingMedia ? null : _removeAvatar,
                              ),
                            ],
                          ],
                        ),
                      ),
                      if (_uploadingMedia)
                        const ColoredBox(
                          color: Colors.black45,
                          child: Center(child: PolyLiquidLoader()),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _nameCtrl,
                decoration: InputDecoration(
                  labelText: tr('Nome'),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(16),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _bioCtrl,
                minLines: 2,
                maxLines: 4,
                maxLength: 300,
                decoration: InputDecoration(
                  labelText: tr('Sobre você'),
                  hintText: tr('Algumas palavras sobre você e a sua música'),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(16),
                  ),
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: 6),
                Text(
                  _error!,
                  style: TextStyle(fontSize: 13, color: cs.error),
                ),
              ],
              const SizedBox(height: 16),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: _saving
                        ? null
                        : () => Navigator.of(context).pop(),
                    child: Text(tr('Cancelar')),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: _saving ? null : _save,
                    child: _saving
                        ? const SizedBox.square(
                            dimension: 18,
                            child: PolyLiquidLoader(strokeWidth: 2),
                          )
                        : Text(tr('Salvar')),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    ),
    );
  }
}

class _OverlayMediaBtn extends StatelessWidget {
  const _OverlayMediaBtn({
    required this.icon,
    this.label,
    this.tooltip,
    this.onTap,
  });

  final IconData icon;
  final String? label;
  final String? tooltip;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final child = Material(
      color: Colors.black.withValues(alpha: 0.62),
      borderRadius: BorderRadius.circular(999),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: label != null ? 12 : 8,
            vertical: 7,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 16, color: Colors.white),
              if (label != null) ...[
                const SizedBox(width: 6),
                Text(
                  label!,
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: Colors.white,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
    return tooltip != null ? Tooltip(message: tooltip!, child: child) : child;
  }
}

// ─────────────────────────────────── Dialog 2: Showcase Picker (favorites + history)

class _ShowcasePickerDialog extends StatefulWidget {
  const _ShowcasePickerDialog({
    required this.initialPicked,
    required this.initialFavorites,
  });

  final List<Track> initialPicked;
  final List<Track> initialFavorites;

  @override
  State<_ShowcasePickerDialog> createState() => _ShowcasePickerDialogState();
}

class _ShowcasePickerDialogState extends State<_ShowcasePickerDialog> {
  final TextEditingController _searchCtrl = TextEditingController();
  late final List<Track> _picked = List.of(widget.initialPicked);
  late List<Track> _pool = List.of(widget.initialFavorites);
  late Set<String> _favKeys = likedKeysWith(widget.initialFavorites);
  bool _loadingHistory = true;
  int _tab = 0; // 0 = Biblioteca, 1 = Busca global
  String _query = '';
  Timer? _globalDebounce;
  int _globalSeq = 0;
  bool _searchingGlobal = false;
  List<Track> _globalResults = const [];
  String _lastGlobalQuery = '';

  @override
  void initState() {
    super.initState();
    _loadPool();
  }

  @override
  void dispose() {
    _globalDebounce?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  void _switchTab(int next) {
    if (_tab == next) return;
    setState(() => _tab = next);
    if (next == 1) {
      final q = _query.trim();
      if (q.length >= 2 && q != _lastGlobalQuery) {
        _scheduleGlobalSearch(q, immediate: true);
      }
    }
  }

  void _onQueryChanged(String raw) {
    setState(() => _query = raw);
    if (_tab == 1) {
      _scheduleGlobalSearch(raw);
    }
  }

  void _scheduleGlobalSearch(String raw, {bool immediate = false}) {
    _globalDebounce?.cancel();
    final q = raw.trim();
    if (q.length < 2) {
      _globalSeq++;
      setState(() {
        _searchingGlobal = false;
        _globalResults = const [];
        _lastGlobalQuery = '';
      });
      return;
    }
    setState(() => _searchingGlobal = true);
    Future<void> run() async {
      final seq = ++_globalSeq;
      final res = await Future.wait<List<Track>>([
        searchWithSelectedSource(query: q, source: 'soundcloud')
            .catchError((_) => <Track>[]),
        searchWithSelectedSource(query: q, source: 'youtube')
            .catchError((_) => <Track>[]),
        searchWithSelectedSource(query: q, source: 'spotify')
            .catchError((_) => <Track>[]),
      ]);
      if (!mounted || seq != _globalSeq) return;
      final sc = res[0];
      final yt = res[1];
      final sp = res[2];
      final merged = <Track>[];
      final seen = <String>{};
      final maxLen = math.max(sc.length, math.max(yt.length, sp.length));
      for (var i = 0; i < maxLen; i++) {
        for (final list in [sc, yt, sp]) {
          if (i < list.length) {
            final t = list[i];
            if (seen.add('${t.source}:${t.id}')) merged.add(t);
          }
        }
      }
      setState(() {
        _searchingGlobal = false;
        _globalResults = merged;
        _lastGlobalQuery = q;
      });
    }

    if (immediate) {
      unawaited(run());
    } else {
      _globalDebounce = Timer(const Duration(milliseconds: 320), () {
        unawaited(run());
      });
    }
  }

  Future<void> _loadPool() async {
    List<Track> favs = widget.initialFavorites;
    List<(Track, DateTime)> hist = const [];
    try {
      final res = await Future.wait([
        favorites().catchError((_) => widget.initialFavorites),
        listenHistory().catchError((_) => const <(Track, DateTime)>[]),
      ]);
      favs = res[0] as List<Track>;
      hist = res[1] as List<(Track, DateTime)>;
    } catch (_) {}

    final merged = <Track>[];
    final seen = <String>{};
    for (final t in [...favs, for (final (ht, _) in hist) ht, ..._picked]) {
      final k = '${t.source}:${t.id}';
      if (seen.add(k)) merged.add(t);
    }

    if (!mounted) return;
    setState(() {
      _favKeys = likedKeysWith(favs);
      _pool = merged;
      _loadingHistory = false;
    });
  }

  void _toggleTrack(Track t) {
    final k = '${t.source}:${t.id}';
    final idx = _picked.indexWhere((x) => '${x.source}:${x.id}' == k);
    setState(() {
      if (idx >= 0) {
        _picked.removeAt(idx);
      } else if (_picked.length < showcaseMax) {
        _picked.add(t);
      } else {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(
            content: Text(
              tr('A vitrine aceita no máximo {n} faixas')
                  .replaceAll('{n}', '$showcaseMax'),
            ),
          ),
        );
      }
    });
  }

  void _moveUp(int idx) {
    if (idx <= 0 || idx >= _picked.length) return;
    setState(() {
      final tmp = _picked[idx - 1];
      _picked[idx - 1] = _picked[idx];
      _picked[idx] = tmp;
    });
  }

  Widget _buildUnderlineTab({
    required String label,
    required bool active,
    required Color ink,
    required bool isDark,
    required VoidCallback onTap,
  }) {
    final fg = active ? ink : ink.withValues(alpha: isDark ? 0.48 : 0.54);
    return InkWell(
      onTap: onTap,
      splashFactory: NoSplash.splashFactory,
      highlightColor: Colors.transparent,
      hoverColor: Colors.transparent,
      child: Padding(
        padding: const EdgeInsets.only(top: 4),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                color: fg,
              ),
            ),
            const SizedBox(height: 8),
            AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeOutCubic,
              height: 2.0,
              width: active ? 32.0 : 0.0,
              decoration: BoxDecoration(
                color: ink,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final ink = isDark ? const Color(0xFFF6F6F8) : const Color(0xFF111214);
    final hairline = ink.withValues(alpha: isDark ? 0.09 : 0.10);
    final subtleFill = ink.withValues(alpha: isDark ? 0.055 : 0.045);
    final chipFill = isDark ? const Color(0xFF14161C) : const Color(0xFFE7E5DD);
    final qTrim = _query.trim();
    final qLower = qTrim.toLowerCase();
    final isGlobal = _tab == 1;
    final visible = isGlobal
        ? _globalResults
        : (qLower.isEmpty
            ? _pool
            : [
                for (final t in _pool)
                  if ('${t.title} ${t.artist}'.toLowerCase().contains(qLower))
                    t,
              ]);

    return Theme(
      data: _opaqueProfileDialogTheme(context),
      child: Dialog(
        backgroundColor: DesktopTokens.dialogSurface(context),
        surfaceTintColor: Colors.transparent,
        shape: DesktopTokens.dialogShape(context),
        clipBehavior: Clip.antiAlias,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560, maxHeight: 700),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(22, 20, 22, 18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        tr('Vitrine'),
                        style: const TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: tr('Fechar'),
                      onPressed: () => Navigator.of(context).pop(),
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
                Text(
                  tr('Até {n} faixas. A primeira vira o cartão principal da vitrine.')
                      .replaceAll('{n}', '$showcaseMax'),
                  style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant),
                ),
                const SizedBox(height: 12),
                // Picked chips summary
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: subtleFill,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: hairline, width: 1),
                  ),
                child: _picked.isEmpty
                    ? Row(
                        children: [
                          Expanded(
                            child: Text(
                              tr('Toque nas faixas abaixo em ordem — a nº 1 será a faixa principal da vitrine'),
                              style: TextStyle(
                                fontSize: 12.5,
                                color: cs.onSurfaceVariant,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            '0 / $showcaseMax',
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                              color: cs.onSurfaceVariant,
                              fontFeatures: const [FontFeature.tabularFigures()],
                            ),
                          ),
                        ],
                      )
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Text(
                                '${tr('Fixadas')}: ${_picked.length} / $showcaseMax',
                                style: const TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              const Spacer(),
                              TextButton(
                                style: TextButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                  ),
                                ),
                                onPressed: () => setState(() => _picked.clear()),
                                child: Text(tr('Limpar')),
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: [
                              for (var i = 0; i < _picked.length; i++)
                                Container(
                                  height: 30,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                  ),
                                  decoration: BoxDecoration(
                                    color: i == 0
                                        ? ink.withValues(
                                            alpha: isDark ? 0.14 : 0.10,
                                          )
                                        : chipFill,
                                    borderRadius: BorderRadius.circular(999),
                                    border: Border.all(
                                      color: i == 0
                                          ? ink.withValues(alpha: 0.36)
                                          : hairline,
                                      width: 1,
                                    ),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Container(
                                        width: 20,
                                        height: 20,
                                        alignment: Alignment.center,
                                        decoration: BoxDecoration(
                                          color: ink,
                                          shape: BoxShape.circle,
                                        ),
                                        child: Text(
                                          '${i + 1}',
                                          style: TextStyle(
                                            fontSize: 11,
                                            fontWeight: FontWeight.w800,
                                            color: isDark
                                                ? const Color(0xFF000000)
                                                : const Color(0xFFFFFFFF),
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      ConstrainedBox(
                                        constraints: const BoxConstraints(
                                          maxWidth: 160,
                                        ),
                                        child: Text(
                                          _picked[i].title,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontSize: 12.5,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                      if (i > 0)
                                        InkWell(
                                          borderRadius:
                                              BorderRadius.circular(999),
                                          onTap: () => _moveUp(i),
                                          child: const Padding(
                                            padding: EdgeInsets.all(2),
                                            child: Icon(
                                              Icons.arrow_back_rounded,
                                              size: 14,
                                            ),
                                          ),
                                        ),
                                      InkWell(
                                        borderRadius:
                                            BorderRadius.circular(999),
                                        onTap: () => setState(
                                          () => _picked.removeAt(i),
                                        ),
                                        child: const Padding(
                                          padding: EdgeInsets.all(2),
                                          child: Icon(
                                            Icons.close_rounded,
                                            size: 14,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ),
              ),
              const SizedBox(height: 12),
              Container(
                decoration: BoxDecoration(
                  border: Border(bottom: BorderSide(color: hairline, width: 1)),
                ),
                child: Row(
                  children: [
                    _buildUnderlineTab(
                      label: tr('Biblioteca'),
                      active: _tab == 0,
                      ink: ink,
                      isDark: isDark,
                      onTap: () => _switchTab(0),
                    ),
                    const SizedBox(width: 22),
                    _buildUnderlineTab(
                      label: tr('Busca global'),
                      active: _tab == 1,
                      ink: ink,
                      isDark: isDark,
                      onTap: () => _switchTab(1),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _searchCtrl,
                onChanged: _onQueryChanged,
                decoration: InputDecoration(
                  hintText: isGlobal
                      ? tr('Encontrar qualquer faixa (SoundCloud, YouTube, Spotify)…')
                      : tr('Buscar nas curtidas e no histórico…'),
                  prefixIcon: const Icon(Icons.search_rounded, size: 20),
                  suffixIcon: _query.isNotEmpty
                      ? IconButton(
                          icon: const Icon(Icons.close_rounded, size: 18),
                          onPressed: () {
                            _searchCtrl.clear();
                            _onQueryChanged('');
                          },
                        )
                      : null,
                  filled: true,
                  fillColor: subtleFill,
                  contentPadding: const EdgeInsets.symmetric(horizontal: 14),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(999),
                    borderSide: BorderSide(color: hairline, width: 1),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(999),
                    borderSide: BorderSide(color: hairline, width: 1),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(999),
                    borderSide: BorderSide(
                      color: ink.withValues(alpha: 0.30),
                      width: 1,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Expanded(
                child: isGlobal && _searchingGlobal
                    ? const Center(child: PolyLiquidLoader())
                    : visible.isEmpty
                        ? Center(
                            child: !isGlobal && _loadingHistory
                                ? const PolyLiquidLoader()
                                : Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      if (isGlobal && qTrim.length < 2)
                                        Padding(
                                          padding:
                                              const EdgeInsets.only(bottom: 8),
                                          child: Icon(
                                            Icons.travel_explore_rounded,
                                            size: 32,
                                            color: cs.onSurfaceVariant
                                                .withValues(alpha: 0.7),
                                          ),
                                        ),
                                      Text(
                                        isGlobal
                                            ? (qTrim.length < 2
                                                ? tr('Digite o nome da faixa ou do artista')
                                                : tr('Nada encontrado'))
                                            : (_pool.isEmpty
                                                ? tr('Curta ou ouça faixas para adicioná-las à vitrine')
                                                : tr('Nada encontrado')),
                                        textAlign: TextAlign.center,
                                        style: TextStyle(
                                          color: cs.onSurfaceVariant,
                                        ),
                                      ),
                                    ],
                                  ),
                          )
                        : ListView.separated(
                            itemCount: visible.length,
                            separatorBuilder: (_, _) =>
                                const SizedBox(height: 4),
                            itemBuilder: (context, i) {
                              final t = visible[i];
                              final k = '${t.source}:${t.id}';
                              final pickIdx = _picked.indexWhere(
                                (x) => '${x.source}:${x.id}' == k,
                              );
                              final picked = pickIdx >= 0;
                              final isFav = _favKeys.contains(k);
                              final dur = _fmtDur(t.durationSec);
                              final subtitle = isGlobal
                                  ? [
                                      t.artist,
                                      artistSourceDisplayLabel(t.source),
                                      if (dur.isNotEmpty) dur,
                                    ].join(' · ')
                                  : (isFav
                                      ? t.artist
                                      : '${t.artist} · ${tr('Histórico')}');
                              return Material(
                                color: picked
                                    ? cs.primaryContainer
                                        .withValues(alpha: 0.38)
                                    : Colors.transparent,
                                borderRadius: BorderRadius.circular(14),
                                clipBehavior: Clip.antiAlias,
                                child: InkWell(
                                  onTap: () => _toggleTrack(t),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 7,
                                    ),
                                    decoration: picked
                                        ? BoxDecoration(
                                            borderRadius:
                                                BorderRadius.circular(14),
                                            border: Border.all(
                                              color: cs.primary,
                                              width: 1.2,
                                            ),
                                          )
                                        : null,
                                    child: Row(
                                      children: [
                                        _TrackCoverThumb(
                                          url: t.artwork,
                                          size: 40,
                                          borderRadius: 10,
                                        ),
                                        const SizedBox(width: 12),
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Text(
                                                t.title,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: const TextStyle(
                                                  fontSize: 13.5,
                                                  fontWeight: FontWeight.w700,
                                                ),
                                              ),
                                              Text(
                                                subtitle,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyle(
                                                  fontSize: 12,
                                                  color: cs.onSurfaceVariant,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                        const SizedBox(width: 8),
                                        Container(
                                          width: 28,
                                          height: 28,
                                          alignment: Alignment.center,
                                          decoration: BoxDecoration(
                                            color: picked ? ink : chipFill,
                                            shape: BoxShape.circle,
                                            border: picked
                                                ? null
                                                : Border.all(
                                                    color: hairline,
                                                    width: 1,
                                                  ),
                                          ),
                                          child: picked
                                              ? Text(
                                                  '${pickIdx + 1}',
                                                  style: TextStyle(
                                                    fontSize: 13,
                                                    fontWeight: FontWeight.w800,
                                                    color: isDark
                                                        ? const Color(0xFF000000)
                                                        : const Color(0xFFFFFFFF),
                                                  ),
                                                )
                                              : null,
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              );
                            },
                          ),
              ),
              const SizedBox(height: 14),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: Text(tr('Cancelar')),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: () => Navigator.of(context).pop(_picked),
                    child: Text(tr('Salvar')),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    ),
    );
  }
}

// ─────────────────────────────────── Dialog 3: Followed artists

class _FollowedArtistsDialog extends StatefulWidget {
  const _FollowedArtistsDialog({required this.artists, required this.nav});

  final List<FollowedArtist> artists;
  final DesktopNavController nav;

  @override
  State<_FollowedArtistsDialog> createState() => _FollowedArtistsDialogState();
}

class _FollowedArtistsDialogState extends State<_FollowedArtistsDialog> {
  /// Stay in the list until it closes, so an unfollow can be undone.
  final Set<String> _unfollowed = {};

  Future<void> _toggle(FollowedArtist a) async {
    tick();
    final follow = _unfollowed.contains(a.name);
    setState(() => follow ? _unfollowed.remove(a.name) : _unfollowed.add(a.name));
    try {
      await toggleArtistFollow(source: a.source, name: a.name, avatar: a.avatar, follow: follow);
    } catch (_) {
      if (mounted) {
        setState(() => follow ? _unfollowed.add(a.name) : _unfollowed.remove(a.name));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Theme(
      data: _opaqueProfileDialogTheme(context),
      child: Dialog(
        backgroundColor: DesktopTokens.dialogSurface(context),
        surfaceTintColor: Colors.transparent,
        shape: DesktopTokens.dialogShape(context),
        clipBehavior: Clip.antiAlias,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460, maxHeight: 560),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 22, 24, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        tr('Artistas que você segue'),
                        style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800),
                      ),
                    ),
                    IconButton(
                      tooltip: tr('Fechar'),
                      onPressed: () => Navigator.of(context).pop(),
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                if (widget.artists.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 20),
                    child: Text(
                      tr('Você ainda não segue nenhum artista'),
                      style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant),
                    ),
                  )
                else
                  Flexible(
                    child: ListView.builder(
                      shrinkWrap: true,
                      itemCount: widget.artists.length,
                      itemBuilder: (context, i) {
                        final a = widget.artists[i];
                        return ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: _ProfileCircleAvatar(
                            url: a.avatar ?? _DesktopProfileViewState._artistAvatars[a.name],
                            size: 40,
                            letter: a.name.characters.first.toUpperCase(),
                          ),
                          title: Text(a.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                          subtitle: Text(artistSourceDisplayLabel(a.source)),
                          trailing: TextButton(
                            onPressed: () => _toggle(a),
                            child: Text(
                              _unfollowed.contains(a.name) ? tr('Seguir') : tr('Deixar de seguir'),
                            ),
                          ),
                          onTap: () {
                            Navigator.of(context).pop();
                            widget.nav.openArtistView(a.name, source: a.source);
                          },
                        );
                      },
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

String _fmtDur(double sec) {
  final s = sec.round();
  if (s <= 0) return '';
  final m = s ~/ 60;
  final rem = (s % 60).toString().padLeft(2, '0');
  return '$m:$rem';
}
