import 'dart:async';
import 'dart:math' as math;

import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:url_launcher/url_launcher.dart' show LaunchMode, launchUrl;
import '../artist_names.dart' show ArtistNames, artistsOf, splitArtists;
import '../library_page.dart' show tracksWord;
import '../local_profile.dart' show profileVersion, toggleArtistFollow;
import '../poly_liquid_loader.dart' show PolyLiquidLoader;

import '../album_page.dart'
    show
        AlbumData,
        fetchCatalogAlbum,
        fetchTrackAlbum,
        forgetSpotifyPlaylist,
        peekCachedCatalogAlbum,
        peekCachedTrackAlbum;
import '../apple_artist_art.dart'
    show AppleArtistArt, appleAlbumMotion, appleArtistArt, appleVideoFile;
import '../art.dart' show artImage, artProvider, sanitizeRemoteArtUrl;
import '../artist_page.dart'
    show compactCount, findArtist, showTrackMenu;
import '../audio.dart' show PolyAudioHandler;
import '../client_album_resolver.dart'
    show ArtistAlbumSummary, fetchArtistAlbums;
import '../confirm_dialog.dart' show showPolyConfirmDialog;
import '../flow_surface.dart' show FlowTextVeil, FlowTrackRowHighlight;
import '../history.dart' show historyVersion, listenHistory;
import '../i18n.dart' show appLang, tr;
import '../library_page.dart' show playlistsVersion;
import '../search_source_preset.dart'
    show
        activeSearchSource,
        customSearchPreset,
        ensureSearchSourcePrefsLoaded,
        isSearchSourcePrefsLoaded,
        loadArtist,
        normalizeArtistSource,
        searchWithSelectedSource,
        setActiveSearchSource,
        showCustomSearchPresetSheet;
import '../search_source_wheel.dart'
    show SearchSourceOption, SearchSourceWheelPicker;
import '../lyric_hit.dart' show findLyricHit;
import '../main.dart'
    show
        audio,
        friendlyError,
        peekAmbientCoverGlow,
        resolveAmbientCoverGlow;
import '../offline_manager.dart' show OfflineManager;
import '../player_extras.dart' show favoritesVersion;
import '../search_extras.dart' show LyricHitCard, SearchSpotlightCard;
import '../settings_page.dart' show incognitoOn, tick;
import '../smart_wave.dart' show likedKeysWith, toggleTrackFavoriteWithWave;
import '../spotify_mode.dart';
import '../src/rust/api/core.dart'
    show Artist, Track;
import '../src/rust/api/library.dart'
    show
        addTracksToPlaylist,
        createPlaylist,
        favorites,
        followed,
        forgetSearch,
        playlists,
        rememberSearch,
        searchHistory;
import '../src/rust/api/spotify.dart'
    hide spotifyLibrary;
import 'desktop_dialogs.dart' show desktopSolidDialogTheme;
import 'desktop_library_view.dart' show showDesktopPlaylistNameDialog;
import 'desktop_motion.dart' show DesktopCascadeItem;
import 'desktop_theme_tokens.dart';
import 'motion_cover.dart' show MotionCover;
import 'library_shelf.dart' show ShelfItem, noteRecent;
import 'track_drag.dart';

part 'desktop_spotify_views.dart';

PolyAudioHandler? _safeAudio() {
  try {
    return audio;
  } catch (_) {
    return null;
  }
}

bool _isWidgetTest() =>
    WidgetsBinding.instance.runtimeType.toString().contains('Test');

bool _canLoadArtUrl(String? url) {
  if (url == null || url.isEmpty || _isWidgetTest()) return false;
  if (sanitizeRemoteArtUrl(url) != null) return true;
  return url.startsWith('file://');
}

String _fmtSec(double sec) {
  final total = sec.round();
  if (total <= 0) return '';
  return '${total ~/ 60}:${(total % 60).toString().padLeft(2, '0')}';
}

String _formatTotalDuration(List<Track> list) {
  final totalSec = list
      .fold<double>(
        0.0,
        (sum, t) => sum + (t.durationSec > 0 ? t.durationSec : 0.0),
      )
      .round();
  if (totalSec <= 0) return '';
  final totalMin = (totalSec / 60).round();
  final h = totalMin ~/ 60;
  final m = totalMin % 60;
  if (h > 0) {
    return '$h h $m min';
  }
  return '$m min';
}

/// Shared audio playback state and optimistic track-favorites synchronization
/// used by desktop search, artist, shared playlist, and album views.
mixin _TrackAudioFavoritesMixin<T extends StatefulWidget> on State<T> {
  Set<String> _likedKeys = const {};
  String? _playingUrl;
  String? _playingKey;
  bool _isPlaying = false;
  StreamSubscription<MediaItem?>? _mediaSub;
  StreamSubscription<bool>? _playSub;

  void _initTrackAudioAndFavs() {
    favoritesVersion.addListener(_loadLikedKeys);
    _syncAudioState();
    _hookAudio();
    unawaited(_loadLikedKeys());
  }

  void _disposeTrackAudioAndFavs() {
    favoritesVersion.removeListener(_loadLikedKeys);
    _mediaSub?.cancel();
    _playSub?.cancel();
  }

  void _syncAudioState() {
    final h = _safeAudio();
    final cur = h?.current;
    _playingUrl = cur?.url;
    _playingKey = (cur != null && cur.source.isNotEmpty && cur.id.isNotEmpty)
        ? '${cur.source}:${cur.id}'
        : null;
    _isPlaying = h?.player.playing ?? false;
  }

  void _hookAudio() {
    final h = _safeAudio();
    if (h == null) return;
    _mediaSub = h.mediaItem.listen((_) {
      if (mounted) setState(_syncAudioState);
    });
    _playSub = h.player.playingStream.listen((_) {
      if (mounted) setState(_syncAudioState);
    });
  }

  Future<void> _loadLikedKeys() async {
    try {
      final favs = await favorites();
      if (mounted) {
        setState(() {
          _likedKeys = likedKeysWith(favs);
        });
      }
    } catch (_) {}
  }

  bool _isTrackCurrent(Track t) {
    if (_playingUrl != null && _playingUrl == t.url) return true;
    if (_playingKey != null &&
        t.source.isNotEmpty &&
        t.id.isNotEmpty &&
        _playingKey == '${t.source}:${t.id}') {
      return true;
    }
    return false;
  }

  bool _isTrackPlaying(Track t) => _isTrackCurrent(t) && _isPlaying;

  bool _isTrackLiked(Track t) => _likedKeys.contains('${t.source}:${t.id}');

  void _playListAt(List<Track> list, int idx) {
    tick();
    _safeAudio()?.playList(list, idx);
  }

  void _togglePlayOrStart(List<Track> list, int idx) {
    tick();
    final h = _safeAudio();
    if (h == null) return;
    final t = list[idx];
    if (_isTrackCurrent(t)) {
      _isPlaying ? h.pause() : h.play();
    } else {
      h.playList(list, idx);
    }
  }

  Future<void> _toggleFav(Track t) async {
    tick();
    final key = '${t.source}:${t.id}';
    final was = _likedKeys.contains(key);
    setState(() {
      _likedKeys = Set<String>.of(_likedKeys);
      if (was) {
        _likedKeys.remove(key);
      } else {
        _likedKeys.add(key);
      }
    });
    try {
      final res = await toggleTrackFavoriteWithWave(t);
      favoritesVersion.value++;
      if (res) {
        unawaited(OfflineManager.instance.onTrackAddedToFavorites(t));
      }
      if (mounted) {
        setState(() {
          _likedKeys = Set<String>.of(_likedKeys);
          if (res) {
            _likedKeys.add(key);
          } else {
            _likedKeys.remove(key);
          }
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _likedKeys = Set<String>.of(_likedKeys);
          if (was) {
            _likedKeys.add(key);
          } else {
            _likedKeys.remove(key);
          }
        });
      }
    }
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// DesktopSearchView (`V.search`)
// ═══════════════════════════════════════════════════════════════════════════

class DesktopSearchView extends StatefulWidget {
  const DesktopSearchView({
    super.key,
    required this.nav,
    required this.submitSeq,
    required this.onClearSearch,
  });

  final DesktopNavController nav;
  final int submitSeq;
  final VoidCallback onClearSearch;

  @override
  State<DesktopSearchView> createState() => _DesktopSearchViewState();
}

enum _SpotifyTab {
  tracks,
  artists,
  albums,
  playlists,
  podcasts;

  String get label => switch (this) {
        tracks => tr('Faixas'),
        artists => tr('Artistas'),
        albums => tr('Álbuns'),
        playlists => tr('Playlists'),
        podcasts => tr('Podcasts'),
      };
}

class _DesktopSearchViewState extends State<DesktopSearchView>
    with _TrackAudioFavoritesMixin<DesktopSearchView> {
  String _source = activeSearchSource.value;
  String _lastQuery = '';
  int _lastSubmitSeq = -1;
  int _searchSeq = 0;
  int? _lastResultCount;
  String _lastAutoNavQuery = '';
  DateTime _lastAutoNavAt = DateTime.fromMillisecondsSinceEpoch(0);

  List<Track> _recentTracks = const [];
  List<String> _recentQueries = const [];

  Future<List<Track>>? _resultsFuture;
  Future<(Artist, String)?>? _artistFuture;
  Future<(Track, String)?>? _lyricFuture;
  Future<SpotifySearch>? _spotifyFuture;
  _SpotifyTab _spotifyTab = _SpotifyTab.tracks;

  @override
  void initState() {
    super.initState();
    _lastQuery = widget.nav.searchQuery.trim();
    _lastSubmitSeq = widget.submitSeq;

    widget.nav.addListener(_onNavChanged);
    historyVersion.addListener(_loadIdleData);
    customSearchPreset.addListener(_onPresetChanged);
    activeSearchSource.addListener(_onActiveSourceChanged);
    _initTrackAudioAndFavs();
    unawaited(_loadIdleData());
    if (isSearchSourcePrefsLoaded) {
      if (_lastQuery.isNotEmpty) {
        _runSearch(_lastQuery);
      }
    } else {
      unawaited(ensureSearchSourcePrefsLoaded().then((_) {
        if (!mounted) return;
        final next = activeSearchSource.value;
        if (_source != next) {
          setState(() => _source = next);
        }
        if (_lastQuery.isNotEmpty) {
          _runSearch(_lastQuery);
        }
      }));
    }
  }

  @override
  void didUpdateWidget(covariant DesktopSearchView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.nav != widget.nav) {
      oldWidget.nav.removeListener(_onNavChanged);
      widget.nav.addListener(_onNavChanged);
    }
    final q = widget.nav.searchQuery.trim();
    final submitChanged = widget.submitSeq != _lastSubmitSeq;
    if (q != _lastQuery || submitChanged) {
      final duplicateSubmit = q == _lastQuery &&
          submitChanged &&
          q.isNotEmpty &&
          q == _lastAutoNavQuery &&
          DateTime.now().difference(_lastAutoNavAt) <
              const Duration(milliseconds: 250);
      _lastQuery = q;
      _lastSubmitSeq = widget.submitSeq;
      if (duplicateSubmit) return;
      if (q.isEmpty) {
        _searchSeq++;
        setState(() {
          _lastResultCount = null;
          _resultsFuture = null;
          _artistFuture = null;
          _lyricFuture = null;
        });
        unawaited(_loadIdleData());
      } else {
        _runSearch(q);
      }
    }
  }

  @override
  void dispose() {
    widget.nav.removeListener(_onNavChanged);
    historyVersion.removeListener(_loadIdleData);
    customSearchPreset.removeListener(_onPresetChanged);
    activeSearchSource.removeListener(_onActiveSourceChanged);
    _disposeTrackAudioAndFavs();
    super.dispose();
  }

  void _onNavChanged() {
    if (!mounted) return;
    final q = widget.nav.searchQuery.trim();
    if (q != _lastQuery) {
      _lastQuery = q;
      if (q.isEmpty) {
        _searchSeq++;
        setState(() {
          _lastResultCount = null;
          _resultsFuture = null;
          _artistFuture = null;
          _lyricFuture = null;
        });
        unawaited(_loadIdleData());
      } else {
        _lastAutoNavQuery = q;
        _lastAutoNavAt = DateTime.now();
        _runSearch(q);
      }
    }
  }

  Future<void> _loadIdleData() async {
    try {
      final hist = await listenHistory().catchError((_) => <(Track, DateTime)>[]);
      final seen = <String>{};
      final rec = <Track>[];
      for (final (t, _) in hist) {
        if (seen.add('${t.source}:${t.id}')) {
          rec.add(t);
          if (rec.length >= 8) break;
        }
      }
      final queries = await searchHistory().catchError((_) => <String>[]);
      if (mounted) {
        setState(() {
          _recentTracks = rec;
          _recentQueries = queries;
        });
      }
    } catch (_) {}
  }

  void _onPresetChanged() {
    if (!mounted) return;
    setState(() {});
  }

  void _onActiveSourceChanged() {
    if (!mounted) return;
    final next = activeSearchSource.value;
    if (next == _source) return;
    setState(() => _source = next);
  }

  Future<void> _openCustomPresetSheet() async {
    final saved = await showCustomSearchPresetSheet(context);
    if (!mounted || saved == null) return;
    setState(() => _source = 'custom');
    final q = widget.nav.searchQuery.trim();
    if (q.isNotEmpty) {
      _runSearch(q);
    }
  }

  void _runSearch(String q) {
    final words = q.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).length;
    final src = _source;
    final seq = ++_searchSeq;
    final fut = searchWithSelectedSource(query: q, source: src);
    fut.then((list) {
      if (mounted && seq == _searchSeq) {
        setState(() => _lastResultCount = list.length);
      }
    }).catchError((_) {});
    setState(() {
      _lastResultCount = null;
      _resultsFuture = fut;
      _artistFuture = findArtist(q, src);
      _spotifyFuture = spotifyActive.value ? spotifySearch(query: q) : null;
      _spotifyTab = _SpotifyTab.tracks;
      _lyricFuture =
          words >= 4 ? findLyricHit(q).catchError((_) => null) : null;
    });
    if (!incognitoOn.value) {
      rememberSearch(query: q)
          .then((_) {
            return searchHistory();
          })
          .then((queries) {
            if (mounted) setState(() => _recentQueries = queries);
          })
          .catchError((_) {});
    }
  }

  void _selectSource(String src) {
    if (_source == src) return;
    tick();
    setState(() => _source = src);
    unawaited(setActiveSearchSource(src));
    final q = widget.nav.searchQuery.trim();
    if (q.isNotEmpty) {
      _runSearch(q);
    }
  }

  Future<void> _forgetQuery(String q) async {
    tick();
    try {
      await forgetSearch(query: q);
      final next = await searchHistory().catchError((_) => <String>[]);
      if (mounted) setState(() => _recentQueries = next);
    } catch (_) {}
  }

  Future<void> _clearAllQueries() async {
    tick();
    if (!await showPolyConfirmDialog(
      context,
      title: tr('Limpar o histórico de busca?'),
      message: tr('Todas as buscas recentes serão excluídas.'),
    )) {
      return;
    }
    try {
      for (final q in _recentQueries.toList()) {
        await forgetSearch(query: q);
      }
      if (mounted) setState(() => _recentQueries = const []);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final cs = t.colorScheme;
    final q = widget.nav.searchQuery.trim();

    return CustomScrollView(
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(22, 10, 22, 16),
          sliver: SliverToBoxAdapter(
            child: DesktopCascadeItem(
              index: 0,
              child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 12,
                runSpacing: 10,
                children: [
                  FlowTextVeil(
                    padX: 28,
                    padY: 14,
                    child: Text(
                      tr('Busca'),
                      style: t.textTheme.headlineMedium?.copyWith(
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.6,
                      ),
                    ),
                  ),
                  if (spotifyActive.value)
                    q.isEmpty ? const SizedBox.shrink() : _buildSpotifyTabs()
                  else
                    SearchSourceWheelPicker(
                      selectedId: _source,
                      resultCount: q.isNotEmpty ? _lastResultCount : null,
                      enableCustomPreset: true,
                      customLabel: customSearchPreset.value.wheelLabel,
                      customTooltip: customSearchPreset.value.tooltipText,
                      onConfigureCustom: () => unawaited(_openCustomPresetSheet()),
                      onSelected: _selectSource,
                    ),
                ],
              ),
            ),
          ),
        ),
        if (q.isEmpty)
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(22, 0, 22, DesktopTokens.pageEndPadding),
            sliver: SliverList.list(children: _buildIdleBody(context, t, cs)),
          )
        else
          ..._buildResultsSlivers(context, t, cs, q),
      ],
    );
  }

  Widget _buildSpotifyTabs() => Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final tab in _SpotifyTab.values)
            ChoiceChip(
              label: Text(tab.label),
              selected: _spotifyTab == tab,
              showCheckmark: false,
              onSelected: (_) {
                tick();
                setState(() => _spotifyTab = tab);
              },
            ),
        ],
      );

  Widget _buildSpotifyItems(ColorScheme cs) {
    Widget message(String text) => SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 40, horizontal: 24),
            child: Center(
              child: Text(
                text,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 14.5, color: cs.onSurfaceVariant),
              ),
            ),
          ),
        );
    return FutureBuilder<SpotifySearch>(
      future: _spotifyFuture,
      builder: (context, snap) {
        if (snap.connectionState != ConnectionState.done) {
          return const SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.all(48),
              child: Center(child: PolyLiquidLoader()),
            ),
          );
        }
        if (snap.hasError) return message(friendlyError(snap.error!));
        final found = snap.data;
        final episodes =
            _spotifyTab == _SpotifyTab.podcasts ? found!.episodes : const <SpotifyEpisode>[];
        final items = switch (_spotifyTab) {
          _SpotifyTab.artists => found?.artists,
          _SpotifyTab.albums => found?.albums,
          _SpotifyTab.podcasts => found?.shows,
          _ => found?.playlists,
        };
        if (items == null || (items.isEmpty && episodes.isEmpty)) {
          return message(tr('Nada encontrado'));
        }
        if (episodes.isNotEmpty) {
          return SliverPadding(
            padding: const EdgeInsets.fromLTRB(22, 0, 22, DesktopTokens.pageEndPadding),
            sliver: SliverMainAxisGroup(
              slivers: [
                SpotifyItemsGrid(items: items, nav: widget.nav),
                SliverPadding(
                  padding: EdgeInsets.only(top: items.isEmpty ? 0 : 28, bottom: 8),
                  sliver: SliverToBoxAdapter(
                    child: Text(tr('Episódios'), style: _spotifyHeading(context)),
                  ),
                ),
                SliverList.builder(
                  itemCount: episodes.length,
                  itemBuilder: (context, i) => _EpisodeRow(
                    episode: episodes[i],
                    showName: true,
                    current: _isTrackCurrent(episodes[i].track),
                    playing: _isTrackPlaying(episodes[i].track),
                    onTap: () => playSpotifyEpisodes(
                      [episodes[i]],
                      0,
                      playing: _isPlaying,
                      current: _isTrackCurrent,
                    ),
                  ),
                ),
              ],
            ),
          );
        }
        return SliverPadding(
          padding: const EdgeInsets.fromLTRB(22, 0, 22, DesktopTokens.pageEndPadding),
          sliver: SpotifyItemsGrid(items: items, nav: widget.nav),
        );
      },
    );
  }

  List<Widget> _buildIdleBody(
    BuildContext context,
    ThemeData t,
    ColorScheme cs,
  ) {
    final emptyAll = _recentTracks.isEmpty &&
        _recentQueries.isEmpty;

    if (emptyAll) {
      if (spotifyActive.value) return [_SpotifyBrowseStart(nav: widget.nav)];
      return [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 64, horizontal: 16),
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.search_rounded,
                  size: 46,
                  color: cs.outline,
                ),
                const SizedBox(height: 12),
                Text(
                  tr('Encontre uma faixa, um artista ou um verso de uma música'),
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 14.5,
                    color: cs.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
      ];
    }

    return [
      if (_recentTracks.isNotEmpty) ...[
        DesktopCascadeItem(
          index: 2,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                tr('Recentes'),
                style: t.textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 8),
              for (var i = 0; i < _recentTracks.length; i++)
                _DesktopTrackRow(
                  displayNumber: i + 1,
                  track: _recentTracks[i],
                  isCurrent: _isTrackCurrent(_recentTracks[i]),
                  isPlaying: _isTrackPlaying(_recentTracks[i]),
                  isLiked: _isTrackLiked(_recentTracks[i]),
                  onPlay: () => _playListAt(_recentTracks, i),
                  onPlayPause: () => _togglePlayOrStart(_recentTracks, i),
                  onToggleLike: () => _toggleFav(_recentTracks[i]),
                  onArtistTap: (name) {
                    tick();
                    widget.nav.openArtistView(
                      name,
                      source: _recentTracks[i].source,
                    );
                  },
                  onMenu: () {
                    tick();
                    showTrackMenu(context, _recentTracks[i]);
                  },
                ),
              const SizedBox(height: 22),
            ],
          ),
        ),
      ],
      if (_recentQueries.isNotEmpty)
        DesktopCascadeItem(
          index: 3,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      tr('Buscas recentes'),
                      style: t.textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  TextButton(
                    style: TextButton.styleFrom(
                      shape: const StadiumBorder(),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 6,
                      ),
                    ),
                    onPressed: _clearAllQueries,
                    child: Text(tr('Limpar tudo')),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              for (final query in _recentQueries)
                _RecentQueryRow(
                  query: query,
                  onTap: () {
                    tick();
                    widget.nav.setSearchQuery(query);
                  },
                  onDelete: () => unawaited(_forgetQuery(query)),
                ),
            ],
          ),
        ),
      if (spotifyActive.value) ...[
        const SizedBox(height: 28),
        _SpotifyBrowseStart(nav: widget.nav),
      ],
    ];
  }

  List<Widget> _buildResultsSlivers(
    BuildContext context,
    ThemeData t,
    ColorScheme cs,
    String q,
  ) {
    return [
      SliverPadding(
        padding: const EdgeInsets.fromLTRB(22, 0, 22, 12),
        sliver: SliverToBoxAdapter(
          child: DesktopCascadeItem(
            index: 1,
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    '${tr('Resultados para')} «$q»',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: t.textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                TextButton.icon(
                  style: TextButton.styleFrom(shape: const StadiumBorder()),
                  onPressed: () {
                    tick();
                    widget.onClearSearch();
                  },
                  icon: const Icon(Icons.history_rounded, size: 17),
                  label: Text(tr('Buscas recentes')),
                ),
              ],
            ),
          ),
        ),
      ),
      if (spotifyActive.value && _spotifyTab != _SpotifyTab.tracks)
        _buildSpotifyItems(cs)
      else
      FutureBuilder<List<Track>>(
        future: _resultsFuture,
        builder: (context, snap) {
          if (snap.connectionState != ConnectionState.done) {
            return const SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.all(48),
                child: Center(child: PolyLiquidLoader()),
              ),
            );
          }
          if (snap.hasError) {
            return SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 40, horizontal: 24),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 460),
                    child: Text(
                      friendlyError(snap.error!),
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 14.5,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
              ),
            );
          }
          final found = snap.data ?? const <Track>[];
          final firstArtistMatch = found.isNotEmpty &&
                  found.first.artist.trim().toLowerCase() == q.toLowerCase()
              ? (found.first.artist.trim(), found.first.source)
              : null;

          return SliverMainAxisGroup(
            slivers: [
              SliverPadding(
                padding: EdgeInsets.fromLTRB(
                  22,
                  0,
                  22,
                  found.isEmpty ? 32 : 2,
                ),
                sliver: SliverToBoxAdapter(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (_lyricFuture != null)
                        FutureBuilder<(Track, String)?>(
                          future: _lyricFuture,
                          builder: (context, hit) => hit.data == null
                              ? const SizedBox.shrink()
                              : Padding(
                                  padding: const EdgeInsets.only(bottom: 4),
                                  child: LyricHitCard(
                                    track: hit.data!.$1,
                                    line: hit.data!.$2,
                                    query: q,
                                  ),
                                ),
                        ),
                      FutureBuilder<(Artist, String)?>(
                        future: _artistFuture,
                        builder: (context, hit) {
                          final artistHit = hit.data;
                          if (artistHit != null) {
                            final tracks = artistHit.$1.tracks;
                            final curIdx = tracks.indexWhere(_isTrackCurrent);
                            final srcLabel = switch (artistHit.$2) {
                              'youtube' => 'YouTube Music',
                              'spotify' => 'Spotify',
                              'bandcamp' => 'Bandcamp',
                              _ => 'SoundCloud',
                            };
                            final followers = artistHit.$1.followers;
                            final subtitle = [
                              tr('Artista'),
                              srcLabel,
                              if (followers != null && followers.isNotEmpty)
                                '${compactCount(followers)} ${tr('inscritos')}',
                            ].join(' · ');
                            return Padding(
                              padding: const EdgeInsets.only(bottom: 4),
                              child: SearchSpotlightCard(
                                title: artistHit.$1.name,
                                subtitle: subtitle,
                                artworkUrl: artistHit.$1.avatar,
                                circularArtwork: true,
                                fallbackIcon: Icons.person_rounded,
                                isPlaying: curIdx >= 0 && _isPlaying,
                                playTooltip: tr('Ouvir'),
                                onTap: () {
                                  tick();
                                  widget.nav.openArtistView(
                                    artistHit.$1.name,
                                    source: artistHit.$2,
                                  );
                                },
                                onPlayTap: tracks.isEmpty
                                    ? null
                                    : () {
                                        if (curIdx >= 0) {
                                          _togglePlayOrStart(tracks, curIdx);
                                        } else {
                                          _playListAt(tracks, 0);
                                        }
                                      },
                              ),
                            );
                          }
                          if (firstArtistMatch != null) {
                            final srcLabel = switch (firstArtistMatch.$2) {
                              'youtube' => 'YouTube Music',
                              'spotify' => 'Spotify',
                              'bandcamp' => 'Bandcamp',
                              _ => 'SoundCloud',
                            };
                            return Padding(
                              padding: const EdgeInsets.only(bottom: 4),
                              child: SearchSpotlightCard(
                                title: firstArtistMatch.$1,
                                subtitle: '${tr('Artista')} · $srcLabel',
                                circularArtwork: true,
                                fallbackIcon: Icons.person_rounded,
                                onTap: () {
                                  tick();
                                  widget.nav.openArtistView(
                                    firstArtistMatch.$1,
                                    source: firstArtistMatch.$2,
                                  );
                                },
                              ),
                            );
                          }
                          return const SizedBox.shrink();
                        },
                      ),
                      if (found.isEmpty)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 40),
                          child: Center(
                            child: Text(
                              tr('Nada encontrado'),
                              style: TextStyle(
                                fontSize: 14.5,
                                color: cs.onSurfaceVariant,
                              ),
                            ),
                          ),
                        )
                      else
                        _DesktopTrackTableHeader(cs: cs),
                    ],
                  ),
                ),
              ),
              if (found.isNotEmpty)
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(22, 0, 22, DesktopTokens.pageEndPadding),
                  sliver: SliverList.builder(
                    itemCount: found.length,
                    itemBuilder: (context, i) => _cascadeTrackRow(
                      i,
                      _DesktopTrackRow(
                        displayNumber: i + 1,
                        track: found[i],
                        isCurrent: _isTrackCurrent(found[i]),
                        isPlaying: _isTrackPlaying(found[i]),
                        isLiked: _isTrackLiked(found[i]),
                        // Songs like this one follow it, not the other results.
                        onPlay: () => _playListAt([found[i]], 0),
                        onPlayPause: () => _togglePlayOrStart([found[i]], 0),
                        onToggleLike: () => _toggleFav(found[i]),
                        onArtistTap: (name) {
                          tick();
                          widget.nav.openArtistView(
                            name,
                            source: found[i].source,
                          );
                        },
                        onMenu: () {
                          tick();
                          showTrackMenu(context, found[i]);
                        },
                      ),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    ];
  }
}

class _RecentQueryRow extends StatefulWidget {
  const _RecentQueryRow({
    required this.query,
    required this.onTap,
    required this.onDelete,
  });

  final String query;
  final VoidCallback onTap;
  final VoidCallback onDelete;

  @override
  State<_RecentQueryRow> createState() => _RecentQueryRowState();
}

class _RecentQueryRowState extends State<_RecentQueryRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Material(
        color: _hovered
            ? cs.onSurface.withValues(alpha: 0.06)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: widget.onTap,
          child: SizedBox(
            height: 46,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 6, 0),
              child: Row(
                children: [
                  Icon(
                    Icons.history_rounded,
                    size: 20,
                    color: cs.outline,
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Text(
                      widget.query,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w500,
                        color: cs.onSurface,
                      ),
                    ),
                  ),
                  AnimatedOpacity(
                    duration: const Duration(milliseconds: 120),
                    opacity: _hovered ? 1.0 : 0.45,
                    child: IconButton(
                      tooltip: tr('Excluir'),
                      style: IconButton.styleFrom(
                        fixedSize: const Size.square(34),
                        minimumSize: const Size.square(34),
                        padding: EdgeInsets.zero,
                      ),
                      onPressed: widget.onDelete,
                      icon: Icon(
                        Icons.close_rounded,
                        size: 18,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// DesktopArtistView (`V.artist`)
// ═══════════════════════════════════════════════════════════════════════════

class DesktopArtistView extends StatefulWidget {
  const DesktopArtistView({
    super.key,
    required this.nav,
    required this.artistName,
    this.source,
  });

  final DesktopNavController nav;
  final String artistName;
  final String? source;

  @override
  State<DesktopArtistView> createState() => _DesktopArtistViewState();
}

class _DesktopArtistViewState extends State<DesktopArtistView>
    with _TrackAudioFavoritesMixin<DesktopArtistView> {
  late String _source;
  Artist? _artist;
  List<ArtistAlbumSummary> _albums = const [];
  final ScrollController _scrollCtrl = ScrollController();
  final ScrollController _albumsScrollCtrl = ScrollController();
  List<SpotifyItem> _playlists = const [];
  final ScrollController _playlistsScrollCtrl = ScrollController();
  final ScrollController _tracksScrollCtrl = ScrollController();
  int _albumsReqSeq = 0;
  int _artistReqSeq = 0;
  bool _loading = true;
  bool _error = false;
  bool _followed = false;
  String? _tintUrl;
  Color? _ambientRawColor;

  /// Apple's picture and wordmark; [_appleReady] tells «not there» from «not yet».
  AppleArtistArt? _apple;
  bool _appleReady = false;

  static String _normalizeArtistSource(String? raw) =>
      normalizeArtistSource(raw);

  static const List<SearchSourceOption> _artistSourceOptions = [
    SearchSourceOption(
      id: 'spotify',
      label: 'Spotify',
      badgeColor: Color(0xFF1DB954),
    ),
    SearchSourceOption(
      id: 'soundcloud',
      label: 'SoundCloud',
      badgeColor: Color(0xFFFF5500),
    ),
    SearchSourceOption(
      id: 'youtube',
      label: 'YouTube',
      badgeColor: Color(0xFFFF1F3D),
    ),
  ];

  @override
  void initState() {
    super.initState();
    _source = _normalizeArtistSource(widget.source);
    _initTrackAudioAndFavs();
    profileVersion.addListener(_refreshFollowState);
    spotifyLibrary.addListener(_refreshFollowState);
    unawaited(_loadArtist(allowFallback: true));
    unawaited(_loadAlbums(widget.artistName));
    unawaited(_loadPlaylists());
    unawaited(_loadApple(widget.artistName));
  }

  @override
  void didUpdateWidget(covariant DesktopArtistView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.artistName != widget.artistName ||
        oldWidget.source != widget.source) {
      _source = _normalizeArtistSource(widget.source);
      _tintUrl = null;
      _ambientRawColor = null;
      if (oldWidget.artistName != widget.artistName) {
        _artist = null;
        _followed = false;
        _error = false;
        _loading = true;
        _albums = const [];
        _playlists = const [];
        _apple = null;
        _appleReady = false;
        if (_scrollCtrl.hasClients && _scrollCtrl.offset != 0.0) {
          _scrollCtrl.jumpTo(0.0);
        }
        unawaited(_loadAlbums(widget.artistName));
        unawaited(_loadPlaylists());
        unawaited(_loadApple(widget.artistName));
      }
      unawaited(_loadArtist(allowFallback: true));
    }
  }

  @override
  void dispose() {
    _scrollCtrl.dispose();
    _albumsScrollCtrl.dispose();
    _playlistsScrollCtrl.dispose();
    _tracksScrollCtrl.dispose();
    profileVersion.removeListener(_refreshFollowState);
    spotifyLibrary.removeListener(_refreshFollowState);
    _disposeTrackAudioAndFavs();
    super.dispose();
  }

  Future<void> _loadAlbums(String artistName) async {
    final clean = artistName.trim();
    if (clean.isEmpty) return;
    final seq = ++_albumsReqSeq;
    try {
      final list = await fetchArtistAlbums(clean);
      if (!mounted || seq != _albumsReqSeq) return;
      setState(() => _albums = list);
    } catch (_) {}
  }

  Future<void> _loadPlaylists() async {
    if (!spotifyActive.value) return;
    final name = widget.artistName;
    try {
      final list = await spotifyArtistPlaylists(name: name);
      if (mounted && widget.artistName == name) setState(() => _playlists = list);
    } catch (e) {
      debugPrint('artist playlists: $e');
    }
  }

  Future<void> _loadApple(String artistName) async {
    final opened = widget.artistName;
    final art = await appleArtistArt(artistName);
    if (!mounted || widget.artistName != opened) return;
    setState(() {
      _apple = art;
      _appleReady = true;
    });
    _resolveArtistTint(_heroUrl);
  }

  String? get _heroUrl => _apple?.hero ?? (_appleReady ? _artist?.avatar : null);

  void _scrollShelf(ScrollController shelf, int direction) {
    if (!shelf.hasClients) return;
    final pos = shelf.position;
    final target = (pos.pixels + direction * pos.viewportDimension)
        .clamp(0.0, pos.maxScrollExtent);
    unawaited(
      shelf.animateTo(
        target,
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOutCubic,
      ),
    );
  }

  void _resolveArtistTint(String? url) {
    if (_tintUrl == url) return;
    _tintUrl = url;
    if (!_canLoadArtUrl(url)) {
      if (_ambientRawColor != null && mounted) {
        setState(() => _ambientRawColor = null);
      } else {
        _ambientRawColor = null;
      }
      return;
    }
    final cached = peekAmbientCoverGlow(url);
    if (cached != null) {
      if (_ambientRawColor != cached && mounted) {
        setState(() => _ambientRawColor = cached);
      } else {
        _ambientRawColor = cached;
      }
      return;
    }
    _ambientRawColor = null;
    resolveAmbientCoverGlow(url!).then((c) {
      if (!mounted || _tintUrl != url || c == null) return;
      if (_ambientRawColor != c) {
        setState(() => _ambientRawColor = c);
      }
    }).catchError((_) {});
  }

  Future<void> _refreshFollowState() async {
    try {
      final list = await followed();
      final primary = (_artist?.name ?? widget.artistName).trim().toLowerCase();
      final fallback = widget.artistName.trim().toLowerCase();
      final flw = followsOnSpotify(primary) ||
          list.any((a) {
        final norm = a.name.trim().toLowerCase();
        return norm == primary || norm == fallback;
      });
      if (mounted && flw != _followed) {
        setState(() => _followed = flw);
      }
    } catch (_) {}
  }

  Future<void> _loadArtist({required bool allowFallback}) async {
    final seq = ++_artistReqSeq;
    final name = widget.artistName;
    final requestedSrc = _source;
    setState(() {
      _loading = true;
      _error = false;
    });

    Artist? info;
    String usedSrc = requestedSrc;
    try {
      info = await loadArtist(
        source: requestedSrc,
        name: name,
      );
    } catch (_) {}
    if (!mounted || seq != _artistReqSeq || widget.artistName != name) return;

    if ((info == null || info.tracks.isEmpty) && allowFallback) {
      for (final altSrc in const ['spotify', 'soundcloud', 'youtube']) {
        if (altSrc == requestedSrc) continue;
        if (!mounted || seq != _artistReqSeq || widget.artistName != name) {
          return;
        }
        try {
          final alt = await loadArtist(
            source: altSrc,
            name: name,
          );
          if (!mounted || seq != _artistReqSeq || widget.artistName != name) {
            return;
          }
          if (alt.tracks.isNotEmpty) {
            info = alt;
            usedSrc = altSrc;
            break;
          }
          info ??= alt;
        } catch (_) {}
      }
    }

    bool flw = false;
    try {
        final list = await followed();
        if (!mounted || seq != _artistReqSeq || widget.artistName != name) {
          return;
        }
        final primary = (info?.name ?? name).trim().toLowerCase();
        final fallback = name.trim().toLowerCase();
        flw = followsOnSpotify(primary) || list.any((a) {
          final norm = a.name.trim().toLowerCase();
          return norm == primary || norm == fallback;
        });
      } catch (_) {}

    if (!mounted || seq != _artistReqSeq || widget.artistName != name) return;
    setState(() {
      _source = usedSrc;
      _artist = info;
      _followed = flw;
      _loading = false;
      _error = info == null;
    });
    _resolveArtistTint(_heroUrl);
    final canonical = info?.name.trim() ?? '';
    if (canonical.isNotEmpty &&
        canonical.toLowerCase() != name.trim().toLowerCase()) {
      if (_albums.isEmpty) unawaited(_loadAlbums(canonical));
      if (_apple == null) unawaited(_loadApple(canonical));
    }
  }

  Future<void> _toggleFollow() async {
    if ((_loading && _artist == null)) return;
    tick();
    final targetSeq = _artistReqSeq;
    final targetArtist = _artist?.name ?? widget.artistName;
    final targetAvatar = _artist?.avatar;
    final targetSource = _source;
    final want = !_followed;
    setState(() => _followed = want);
    try {
      await toggleArtistFollow(
        source: targetSource,
        name: targetArtist,
        avatar: targetAvatar,
        follow: want,
      );
    } catch (_) {
      if (mounted && targetSeq == _artistReqSeq) {
        setState(() => _followed = !want);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final cs = t.colorScheme;
    final isDark = t.brightness == Brightness.dark;
    final tracks = _artist?.tracks ?? const <Track>[];
    final glow = _glow;

    return LayoutBuilder(
      builder: (context, box) {
        final width = box.maxWidth;
        final heroHeight = (width * 0.36).clamp(360.0, 600.0).toDouble();
        final inner = math.max(0.0, width - _side * 2);
        return SingleChildScrollView(
          controller: _scrollCtrl,
          child: Stack(
            children: [
              if (glow != null)
                Positioned(
                  top: heroHeight * 0.45,
                  left: 0,
                  right: 0,
                  height: heroHeight * 1.5,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          glow.withValues(alpha: 0),
                          glow.withValues(alpha: isDark ? 0.42 : 0.26),
                          glow.withValues(alpha: 0),
                        ],
                        stops: const [0.0, 0.36, 1.0],
                      ),
                    ),
                  ),
                ),
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                    height: heroHeight,
                    child: _buildHero(context, tracks, isDark: isDark),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                      _side,
                      20,
                      _side,
                      DesktopTokens.pageEndPadding,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (_loading)
                          const Padding(
                            padding: EdgeInsets.all(48),
                            child: Center(child: PolyLiquidLoader()),
                          )
                        else if (_error && tracks.isEmpty)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 42),
                            child: Center(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(Icons.music_off_rounded, size: 42, color: cs.outline),
                                  const SizedBox(height: 12),
                                  Text(
                                    tr('Artista não encontrado'),
                                    style: TextStyle(color: cs.onSurfaceVariant),
                                  ),
                                ],
                              ),
                            ),
                          )
                        else if (tracks.isEmpty)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 40),
                            child: Center(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(Icons.music_off_rounded, size: 42, color: cs.outline),
                                  const SizedBox(height: 12),
                                  Text(
                                    tr('Nenhuma faixa deste artista foi encontrada'),
                                    style: TextStyle(color: cs.onSurfaceVariant),
                                  ),
                                  const SizedBox(height: 14),
                                  Builder(
                                    builder: (ctx) {
                                      final isDark = Theme.of(ctx).brightness == Brightness.dark;
                                      final ink = isDark ? Colors.white : const Color(0xFF101012);
                                      return Material(
                                        color: ink.withValues(alpha: isDark ? 0.055 : 0.045),
                                        shape: StadiumBorder(
                                          side: BorderSide(
                                            color: ink.withValues(alpha: 0.12),
                                            width: 1,
                                          ),
                                        ),
                                        clipBehavior: Clip.antiAlias,
                                        child: InkWell(
                                          onTap: () {
                                            tick();
                                            widget.nav.setSearchQuery(widget.artistName);
                                            widget.nav.selectTab(DesktopNavTab.search);
                                          },
                                          child: Padding(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 16,
                                              vertical: 9,
                                            ),
                                            child: Row(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                Icon(
                                                  Icons.search_rounded,
                                                  size: 16.5,
                                                  color: ink.withValues(alpha: 0.86),
                                                ),
                                                const SizedBox(width: 7),
                                                Text(
                                                  '${tr('Buscar')} «${widget.artistName}»',
                                                  style: TextStyle(
                                                    fontSize: 13,
                                                    fontWeight: FontWeight.w500,
                                                    color: ink.withValues(alpha: 0.90),
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        ),
                                      );
                                    },
                                  ),
                                ],
                              ),
                            ),
                          )
                        else
                          _buildTopSongs(context, tracks, inner),
                        if (_albums.isNotEmpty) ...[
                          const SizedBox(height: 30),
                          _shelfHeader(context, tr('Álbuns'), _albumsScrollCtrl),
                          const SizedBox(height: 12),
                          SizedBox(
                            height: _albumSide + 48,
                            child: ListView.separated(
                              controller: _albumsScrollCtrl,
                              scrollDirection: Axis.horizontal,
                              itemCount: _albums.length,
                              separatorBuilder: (_, _) =>
                                  const SizedBox(width: 16),
                              itemBuilder: (context, i) => DesktopArtistAlbumCard(
                                album: _albums[i],
                                width: _albumSide,
                                onTap: () => _openAlbum(_albums[i]),
                                onMenu: _albums[i].source == 'spotify'
                                    ? (at) => unawaited(_showSpotifyActions(
                                          context, spotifyItemOf(_albums[i]), at))
                                    : null,
                              ),
                            ),
                          ),
                        ],
                        if (_playlists.isNotEmpty) ...[
                          const SizedBox(height: 30),
                          _shelfHeader(context, tr('Playlists recomendadas'), _playlistsScrollCtrl),
                          const SizedBox(height: 12),
                          SizedBox(
                            height: _albumSide + 48,
                            child: ListView.separated(
                              controller: _playlistsScrollCtrl,
                              scrollDirection: Axis.horizontal,
                              itemCount: _playlists.length,
                              separatorBuilder: (_, _) =>
                                  const SizedBox(width: 16),
                              itemBuilder: (context, i) => DesktopArtistAlbumCard(
                                album: spotifySummary(_playlists[i]),
                                width: _albumSide,
                                onTap: () => openSpotifyItem(widget.nav, _playlists[i]),
                                onMenu: (at) => unawaited(
                                  _showSpotifyActions(context, _playlists[i], at),
                                ),
                              ),
                            ),
                          ),
                        ],
                        if (spotifyActive.value)
                          _ArtistConcerts(
                            key: ValueKey(widget.artistName),
                            artist: widget.artistName,
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }

  /// Apple's colours are close to black; the page needs a lighter, calmer one.
  Color? get _glow {
    final rgb = _apple?.heroColor;
    if (rgb == null) return _ambientRawColor;
    final hsl = HSLColor.fromColor(Color(0xFF000000 | rgb));
    return hsl
        .withSaturation(math.min(hsl.saturation, 0.32))
        .withLightness(hsl.lightness.clamp(0.34, 0.6))
        .toColor();
  }

  static const double _side = 24.0;
  static const double _albumSide = 196.0;
  static const double _songHeight = 60.0;

  void _openAlbum(ArtistAlbumSummary album) {
    tick();
    widget.nav.openCatalogAlbumView(album);
  }

  /// The picture fades into the page; the wordmark and the buttons sit on it.
  Widget _buildHero(
    BuildContext context,
    List<Track> tracks, {
    required bool isDark,
  }) {
    final info = _artist;
    final name =
        (info?.name.trim().isNotEmpty == true) ? info!.name : widget.artistName;
    final followers = info?.followers ?? '';
    final url = _heroUrl;
    const white = Colors.white;
    // Faces are in the upper part of these pictures.
    const framing = Alignment(0, -0.5);

    Widget picture = _canLoadArtUrl(url)
        ? Image(
            image: artProvider(url!, size: double.infinity),
            fit: BoxFit.cover,
            alignment: framing,
            excludeFromSemantics: true,
            errorBuilder: (_, _, _) => const SizedBox.shrink(),
            frameBuilder: (_, child, frame, sync) => sync
                ? child
                : AnimatedOpacity(
                    opacity: frame == null ? 0 : 1,
                    duration: const Duration(milliseconds: 260),
                    child: child,
                  ),
          )
        : const SizedBox.shrink();
    final video = _apple?.heroVideo;
    if (video != null) {
      picture = MotionCover(
        key: ValueKey(video),
        find: () => appleVideoFile(video, 1920),
        alignment: framing,
        child: picture,
      );
    }
    picture = Stack(
      fit: StackFit.expand,
      children: [
        picture,
        // Keeps the wordmark and the window buttons readable on bright pictures.
        const DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.bottomLeft,
              end: Alignment(0.2, -0.7),
              colors: [Color(0x99000000), Color(0x00000000)],
            ),
          ),
        ),
        const DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment(0, -0.5),
              colors: [Color(0x8C000000), Color(0x00000000)],
            ),
          ),
        ),
      ],
    );
    if (isDark) {
      picture = ShaderMask(
        blendMode: BlendMode.dstIn,
        shaderCallback: (r) => const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [white, white, Colors.transparent],
          stops: [0.0, 0.5, 1.0],
        ).createShader(r),
        child: picture,
      );
    }

    return Stack(
      fit: StackFit.expand,
      children: [
        if (!isDark) const ColoredBox(color: Color(0xFF1B1B1E)),
        picture,
        Positioned(
          left: _side,
          right: _side,
          top: 88,
          child: Row(
            children: [
              _DesktopBackPill(onTap: () {
                tick();
                widget.nav.goBack();
              }),
              const Spacer(),
              if (!spotifyActive.value)
                SearchSourceWheelPicker(
                  selectedId: _source,
                  compact: true,
                  options: _artistSourceOptions,
                  onSelected: (next) {
                    if (_source == next) return;
                    tick();
                    setState(() => _source = next);
                    unawaited(_loadArtist(allowFallback: false));
                  },
                ),
            ],
          ),
        ),
        Positioned(
          left: _side,
          right: _side,
          bottom: 24,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (followers.isNotEmpty) ...[
                Text(
                  '${compactCount(followers)} ${tr('inscritos')}',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: white.withValues(alpha: 0.86),
                  ),
                ),
                const SizedBox(height: 10),
              ],
              _buildName(name),
              const SizedBox(height: 20),
              Row(
                children: [
                  _ArtistHeroButton(
                    tooltip: tr('Embaralhar'),
                    icon: Icons.shuffle_rounded,
                    onPressed: tracks.isEmpty
                        ? null
                        : () {
                            tick();
                            _safeAudio()?.playList(tracks, 0, shuffle: true);
                          },
                  ),
                  const SizedBox(width: 16),
                  _ArtistHeroButton(
                    tooltip: tr('Ouvir'),
                    icon: Icons.play_arrow_rounded,
                    primary: true,
                    onPressed: tracks.isEmpty
                        ? null
                        : () {
                            tick();
                            _safeAudio()?.playList(tracks, 0, shuffle: false);
                          },
                  ),
                  ...[
                    const SizedBox(width: 16),
                    _ArtistHeroButton(
                      tooltip: _followed ? tr('Seguindo') : tr('Seguir'),
                      icon: _followed
                          ? Icons.star_rounded
                          : Icons.star_border_rounded,
                      onPressed:
                          (_loading && _artist == null) ? null : _toggleFollow,
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// The artist's own wordmark, or the name in plain type when there is none.
  Widget _buildName(String name) {
    // Empty until Apple answers, so that the plain name doesn't flash first.
    if (!_appleReady) return const SizedBox(height: 72);
    final text = Text(
      name,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: const TextStyle(
        fontSize: 56,
        height: 1.08,
        fontWeight: FontWeight.w800,
        letterSpacing: -1.6,
        color: Colors.white,
      ),
    );
    final logo = _apple?.logo;
    if (!_canLoadArtUrl(logo)) return text;
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 380, maxHeight: 130),
      child: Image(
        image: artProvider(logo!, size: double.infinity),
        fit: BoxFit.contain,
        alignment: Alignment.bottomLeft,
        semanticLabel: name,
        color: _apple!.darkLogo ? Colors.white : null,
        colorBlendMode: _apple!.darkLogo ? BlendMode.srcIn : null,
        errorBuilder: (_, _, _) => text,
      ),
    );
  }

  Widget _shelfHeader(BuildContext context, String title, ScrollController shelf) {
    final t = Theme.of(context);
    Widget arrow(String tooltip, IconData icon, int direction) => IconButton(
          tooltip: tooltip,
          visualDensity: VisualDensity.compact,
          onPressed: () => _scrollShelf(shelf, direction),
          icon: Icon(icon, size: 20, color: t.colorScheme.onSurfaceVariant),
        );
    return Row(
      children: [
        Expanded(
          child: Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: t.textTheme.titleLarge?.copyWith(
              fontSize: 19,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        arrow(tr('Voltar'), Icons.chevron_left_rounded, -1),
        arrow(tr('Avançar'), Icons.chevron_right_rounded, 1),
      ],
    );
  }

  /// The newest release beside the popular songs, three to a column.
  Widget _buildTopSongs(BuildContext context, List<Track> tracks, double width) {
    final release = width >= 760 && _albums.isNotEmpty
        ? _albums.reduce((a, b) => (b.year ?? 0) > (a.year ?? 0) ? b : a)
        : null;
    const releaseWidth = 288.0;
    const gap = 28.0;
    final songsWidth = release == null ? width : width - releaseWidth - gap;
    final columns = math.max(1, (songsWidth / 290).floor());
    final rows = math.min(3, tracks.length);

    final songs = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _shelfHeader(context, tr('Faixas populares'), _tracksScrollCtrl),
        const SizedBox(height: 6),
        SizedBox(
          height: rows * _songHeight,
          child: GridView.builder(
            controller: _tracksScrollCtrl,
            scrollDirection: Axis.horizontal,
            itemCount: tracks.length,
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: rows,
              mainAxisExtent: songsWidth / columns,
            ),
            itemBuilder: (context, i) => _TopSongTile(
              track: tracks[i],
              isCurrent: _isTrackCurrent(tracks[i]),
              isPlaying: _isTrackPlaying(tracks[i]),
              isLiked: _isTrackLiked(tracks[i]),
              onPlay: () => _togglePlayOrStart(tracks, i),
              onToggleLike: () => _toggleFav(tracks[i]),
              onMenu: () {
                tick();
                showTrackMenu(context, tracks[i]);
              },
            ),
          ),
        ),
      ],
    );
    if (release == null) return songs;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: releaseWidth,
          child: _LatestRelease(album: release, onOpen: () => _openAlbum(release)),
        ),
        const SizedBox(width: gap),
        Expanded(child: songs),
      ],
    );
  }
}

class _LatestRelease extends StatelessWidget {
  const _LatestRelease({required this.album, required this.onOpen});

  final ArtistAlbumSummary album;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final soft = TextStyle(fontSize: 12, color: cs.onSurfaceVariant);
    final count = album.trackCount ?? 0;
    return Row(
      children: [
        Material(
          color: cs.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(10),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onOpen,
            child: SizedBox.square(
              dimension: 164,
              child: _canLoadArtUrl(album.artwork)
                  ? artImage(album.artwork!, size: 164)
                  : Icon(Icons.album_rounded, size: 44, color: cs.onSurfaceVariant),
            ),
          ),
        ),
        const SizedBox(width: 16),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                [tr('Mais recente'), if (album.year != null) '${album.year}'].join(' · '),
                style: soft,
              ),
              const SizedBox(height: 4),
              Text(
                album.title,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 15,
                  height: 1.25,
                  fontWeight: FontWeight.w600,
                  color: cs.onSurface,
                ),
              ),
              if (count > 1) ...[
                const SizedBox(height: 3),
                Text(tr('{n} faixas').replaceAll('{n}', '$count'), style: soft),
              ],
              const SizedBox(height: 12),
              FilledButton.tonal(
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  backgroundColor: cs.onSurface.withValues(alpha: 0.1),
                  foregroundColor: cs.onSurface,
                ),
                onPressed: onOpen,
                child: Text(tr('Abrir')),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// A round button over the artist's picture; [primary] is the big play button.
class _ArtistHeroButton extends StatelessWidget {
  const _ArtistHeroButton({
    required this.tooltip,
    required this.icon,
    required this.onPressed,
    this.primary = false,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback? onPressed;
  final bool primary;

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null;
    return IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      style: IconButton.styleFrom(
        fixedSize: Size.square(primary ? 54 : 40),
        backgroundColor:
            primary ? Colors.white : Colors.black.withValues(alpha: 0.46),
        disabledBackgroundColor: primary
            ? Colors.white.withValues(alpha: 0.4)
            : Colors.black.withValues(alpha: 0.3),
      ),
      icon: Icon(
        icon,
        size: primary ? 32 : 20,
        color: primary
            ? Colors.black
            : Colors.white.withValues(alpha: enabled ? 1 : 0.5),
      ),
    );
  }
}

class _TopSongTile extends StatefulWidget {
  const _TopSongTile({
    required this.track,
    required this.isCurrent,
    required this.isPlaying,
    required this.isLiked,
    required this.onPlay,
    required this.onToggleLike,
    required this.onMenu,
  });

  final Track track;
  final bool isCurrent;
  final bool isPlaying;
  final bool isLiked;
  final VoidCallback onPlay;
  final VoidCallback onToggleLike;
  final VoidCallback onMenu;

  @override
  State<_TopSongTile> createState() => _TopSongTileState();
}

class _TopSongTileState extends State<_TopSongTile> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final t = widget.track;
    final duration = _fmtSec(t.durationSec);
    final style = IconButton.styleFrom(
      fixedSize: const Size.square(32),
      minimumSize: const Size.square(32),
      padding: EdgeInsets.zero,
    );
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onSecondaryTapDown: (_) => widget.onMenu(),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: widget.onPlay,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(6, 6, 10, 6),
              child: Row(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(5),
                    child: SizedBox.square(
                      dimension: 44,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          if (_canLoadArtUrl(t.artwork))
                            artImage(t.artwork!, size: 44)
                          else
                            ColoredBox(
                              color: cs.surfaceContainerHigh,
                              child: Icon(
                                Icons.music_note_rounded,
                                size: 20,
                                color: cs.onSurfaceVariant,
                              ),
                            ),
                          if (_hovered || widget.isCurrent)
                            ColoredBox(
                              color: const Color(0x8C000000),
                              child: Icon(
                                _hovered
                                    ? (widget.isPlaying
                                        ? Icons.pause_rounded
                                        : Icons.play_arrow_rounded)
                                    : (widget.isPlaying
                                        ? Icons.graphic_eq_rounded
                                        : Icons.pause_rounded),
                                size: 24,
                                color: Colors.white,
                              ),
                            ),
                        ],
                      ),
                    ),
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
                            fontSize: 13.5,
                            fontWeight: widget.isCurrent
                                ? FontWeight.w800
                                : FontWeight.w600,
                            color: cs.onSurface,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          [
                            if (t.artist.trim().isNotEmpty) t.artist,
                            if (duration.isNotEmpty) duration,
                          ].join(' · '),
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
                  IconButton(
                    style: style,
                    tooltip: widget.isLiked
                        ? tr('Remover das curtidas')
                        : tr('Curtir'),
                    onPressed: widget.onToggleLike,
                    icon: Icon(
                      widget.isLiked
                          ? Icons.favorite_rounded
                          : Icons.favorite_border_rounded,
                      size: 17,
                      color: widget.isLiked ? cs.onSurface : cs.onSurfaceVariant,
                    ),
                  ),
                  IconButton(
                    style: style,
                    tooltip: tr('Mais'),
                    onPressed: widget.onMenu,
                    icon: Icon(
                      Icons.more_horiz_rounded,
                      size: 19,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Spotify artists, albums and playlists as cards that open their own screens.
class SpotifyItemsGrid extends StatelessWidget {
  const SpotifyItemsGrid({super.key, required this.items, required this.nav, this.onOpen});

  final List<SpotifyItem> items;
  final DesktopNavController nav;

  /// Instead of opening the item's own page.
  final ValueChanged<SpotifyItem>? onOpen;

  @override
  Widget build(BuildContext context) => SliverLayoutBuilder(
        builder: (context, constraints) =>
            _grid(context, constraints.crossAxisExtent),
      );

  Widget _grid(BuildContext context, double width) {
    const gap = 14.0;
    final columns = ((width + gap) / (176 + gap)).ceil();
    final cover = (width - gap * (columns - 1)) / columns;
    return SliverGrid.builder(
      itemCount: items.length,
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: columns,
        mainAxisExtent: cover + 10 + MediaQuery.textScalerOf(context).scale(38),
        mainAxisSpacing: 18,
        crossAxisSpacing: gap,
      ),
      itemBuilder: (context, i) {
        return DesktopArtistAlbumCard(
          album: spotifySummary(items[i]),
          onTap: () => onOpen != null ? onOpen!(items[i]) : openSpotifyItem(nav, items[i]),
          onMenu: (at) => unawaited(_showSpotifyActions(context, items[i], at)),
        );
      },
    );
  }
}

/// Opens an artist, album or playlist of Spotify in the app's own screens.
void openSpotifyItem(DesktopNavController nav, SpotifyItem item) {
  tick();
  if (item.kind == 'artist') {
    nav.openArtistView(item.name, source: 'spotify');
  } else {
    nav.openCatalogAlbumView(spotifySummary(item));
  }
}

class DesktopArtistAlbumCard extends StatefulWidget {
  const DesktopArtistAlbumCard({
    required this.album,
    required this.onTap,
    this.onMenu,
    this.width = 146,
  });

  final ArtistAlbumSummary album;
  final VoidCallback onTap;

  /// A right click, with where it was.
  final ValueChanged<Offset>? onMenu;
  final double width;

  @override
  State<DesktopArtistAlbumCard> createState() =>
      _DesktopArtistAlbumCardState();
}

class _DesktopArtistAlbumCardState extends State<DesktopArtistAlbumCard> {
  bool _hovered = false;

  String _kindLabel(String k) => switch (k.toLowerCase()) {
        'ep' => tr('EP'),
        'single' => tr('Single'),
        'playlist' => tr('Playlist'),
        'artist' => tr('Artista'),
        'show' => tr('Podcast'),
        'audiobook' => tr('Audiolivro'),
        'folder' => tr('Pasta'),
        _ => tr('Álbum'),
      };

  IconData get _icon => switch (widget.album.kind) {
        'artist' => Icons.person_rounded,
        'playlist' => Icons.queue_music_rounded,
        'show' => Icons.podcasts_rounded,
        'audiobook' => Icons.menu_book_rounded,
        'folder' => Icons.folder_rounded,
        _ => Icons.album_rounded,
      };

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final ink = isDark ? Colors.white : const Color(0xFF101012);
    final alb = widget.album;
    final canArt = _canLoadArtUrl(alb.artwork);
    final subParts = <String>[
      if (alb.year != null && alb.year! > 0) '${alb.year}',
      _kindLabel(alb.kind),
      if (const {'playlist', 'show', 'audiobook'}.contains(alb.kind) && alb.artist.isNotEmpty)
        alb.artist,
    ];
    final subtitle = subParts.join(' · ');

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onTap,
        onSecondaryTapUp: widget.onMenu == null ? null : (d) => widget.onMenu!(d.globalPosition),
        child: SizedBox(
          width: widget.width,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: AspectRatio(
                  aspectRatio: 1,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      AnimatedContainer(
                        duration: const Duration(milliseconds: 160),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: ink.withValues(
                              alpha: _hovered ? 0.28 : 0.10,
                            ),
                            width: 1,
                          ),
                        ),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(9),
                          child: canArt
                              ? artImage(alb.artwork!, size: widget.width + 6)
                              : DecoratedBox(
                                  decoration: BoxDecoration(
                                    color: isDark
                                        ? const Color(0xFF141417)
                                        : const Color(0xFFE6E5DF),
                                  ),
                                  child: Center(
                                    child: Icon(
                                      _icon,
                                      size: 40,
                                      color: ink.withValues(alpha: 0.34),
                                    ),
                                  ),
                                ),
                        ),
                      ),
                      Positioned(
                        right: 8,
                        bottom: 8,
                        child: AnimatedOpacity(
                          duration: const Duration(milliseconds: 140),
                          opacity: _hovered ? 1.0 : 0.0,
                          child: Container(
                            width: 34,
                            height: 34,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: isDark
                                  ? Colors.white
                                  : const Color(0xFF101012),
                              boxShadow: [
                                BoxShadow(
                                  color: Colors.black.withValues(alpha: 0.36),
                                  blurRadius: 10,
                                  offset: const Offset(0, 4),
                                ),
                              ],
                            ),
                            child: Icon(
                              Icons.play_arrow_rounded,
                              size: 20,
                              color: isDark ? Colors.black : Colors.white,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Text(
                alb.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                  color: cs.onSurface,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                subtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11.5,
                  color: cs.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// DesktopSharedPlaylistView (`V.shared`)
// ═══════════════════════════════════════════════════════════════════════════

// ═══════════════════════════════════════════════════════════════════════════
// DesktopAlbumView (`DesktopNavTab.album`)
// ═══════════════════════════════════════════════════════════════════════════

class DesktopAlbumView extends StatefulWidget {
  const DesktopAlbumView({
    super.key,
    required this.nav,
    required this.seedTrack,
    this.catalogAlbum,
  });

  final DesktopNavController nav;
  final Track seedTrack;
  final ArtistAlbumSummary? catalogAlbum;

  @override
  State<DesktopAlbumView> createState() => _DesktopAlbumViewState();
}

class _DesktopAlbumViewState extends State<DesktopAlbumView>
    with _TrackAudioFavoritesMixin<DesktopAlbumView> {
  AlbumData? _album;
  bool _loading = true;
  bool _saving = false;
  String? _savedPlaylistId;
  int _loadSeq = 0;

  @override
  void initState() {
    super.initState();
    _initTrackAudioAndFavs();
    spotifyLibrary.addListener(_onLibrary);
    _startLoad();
  }

  void _onLibrary() => setState(() {});

  /// What the page shows, as the Spotify account knows it.
  SpotifyItem? get _onSpotify {
    final album = _album;
    final id = album?.id.split(':') ?? const [];
    if (!spotifyActive.value || id.length != 3 || id[0] != 'spotify') return null;
    return savedPlaylist(id[2]) ??
        SpotifyItem(
          id: id[2],
          kind: id[1],
          name: album!.title,
          by: album.artist,
          artwork: album.artwork,
          year: album.year,
          canEdit: false,
          own: false,
          folder: '',
        );
  }

  Future<void> _removeSong(SpotifyItem playlist, Track track) async {
    await _onAccount(context, () async {
      await spotifyRemoveFromPlaylist(playlist: playlist.id, ids: [track.id]);
      forgetSpotifyPlaylist(playlist.id);
      final album = _album;
      if (!mounted || album == null) return;
      setState(() => _album = album.withTracks([
            for (final t in album.tracks)
              if (t.id != track.id) t,
          ]));
    });
  }

  /// Puts [song] where [target] is; the order comes back when Spotify refuses it.
  Future<void> _moveSong(SpotifyItem playlist, Track song, Track target) async {
    final before = _album;
    if (before == null) return;
    final from = before.tracks.indexWhere((t) => t.id == song.id);
    final to = before.tracks.indexWhere((t) => t.id == target.id);
    if (from < 0 || to < 0 || from == to) return;
    final next = [...before.tracks];
    next.insert(to, next.removeAt(from));
    final moved = before.withTracks(next);
    setState(() => _album = moved);
    final ok = await _onAccount(context, () async {
      await spotifyMoveInPlaylist(playlist: playlist.id, id: song.id, target: target.id);
      forgetSpotifyPlaylist(playlist.id);
    });
    if (!ok && mounted && _album == moved) setState(() => _album = before);
  }

  @override
  void didUpdateWidget(covariant DesktopAlbumView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.catalogAlbum?.id != oldWidget.catalogAlbum?.id ||
        widget.seedTrack.source != oldWidget.seedTrack.source ||
        widget.seedTrack.id != oldWidget.seedTrack.id ||
        widget.seedTrack.title != oldWidget.seedTrack.title) {
      _savedPlaylistId = null;
      _startLoad();
    }
  }

  @override
  void dispose() {
    spotifyLibrary.removeListener(_onLibrary);
    _disposeTrackAudioAndFavs();
    super.dispose();
  }

  void _startLoad({bool forceRefresh = false}) {
    if (!forceRefresh) {
      final cached = widget.catalogAlbum != null
          ? peekCachedCatalogAlbum(widget.catalogAlbum!)
          : peekCachedTrackAlbum(widget.seedTrack);
      if (cached != null) {
        ++_loadSeq;
        if (mounted) {
          setState(() {
            _album = cached;
            _loading = false;
          });
        } else {
          _album = cached;
          _loading = false;
        }
        _albumShown(cached);
        return;
      }
    }
    unawaited(_load(forceRefresh: forceRefresh));
  }

  Future<void> _load({bool forceRefresh = false}) async {
    final seq = ++_loadSeq;
    if (mounted) {
      setState(() {
        _loading = true;
        if (forceRefresh) {
          _album = null;
          _savedPlaylistId = null;
        }
      });
    } else {
      _loading = true;
    }

    final res = widget.catalogAlbum != null
        ? await fetchCatalogAlbum(
            widget.catalogAlbum!,
            forceRefresh: forceRefresh,
          )
        : await fetchTrackAlbum(
            widget.seedTrack,
            forceRefresh: forceRefresh,
          );
    if (!mounted || seq != _loadSeq) return;
    setState(() {
      _album = res;
      _loading = false;
    });
    if (res != null) _albumShown(res);
  }

  void _albumShown(AlbumData album) {
    unawaited(_detectSavedPlaylist(album));
    if (widget.catalogAlbum != null) return;
    // Opened from a song: only now is the album's name known.
    final item = ShelfItem.albumOf(
      widget.seedTrack,
      title: album.title,
      artist: album.artist,
      artwork: album.artwork,
    );
    // The sidebar listens, and this may run while the page is being built.
    WidgetsBinding.instance.addPostFrameCallback((_) => noteRecent(item));
  }

  Future<void> _detectSavedPlaylist(AlbumData album) async {
    if (album.tracks.isEmpty) return;
    try {
      final sig = [for (final t in album.tracks) '${t.source}:${t.id}'].join('|');
      String? existingId;
      for (final p in await playlists()) {
        if (p.name.trim() == album.title.trim() &&
            p.tracks.length == album.tracks.length) {
          final pSig =
              [for (final t in p.tracks) '${t.source}:${t.id}'].join('|');
          if (pSig == sig) {
            existingId = p.id;
            break;
          }
        }
      }
      if (mounted && _album == album && existingId != _savedPlaylistId) {
        setState(() => _savedPlaylistId = existingId);
      }
    } catch (_) {}
  }

  Future<void> _saveAsPlaylist(AlbumData album) async {
    if (_savedPlaylistId != null) {
      tick();
      widget.nav.openPlaylist(_savedPlaylistId!);
      return;
    }
    if (_saving || album.tracks.isEmpty) return;
    tick();
    setState(() => _saving = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final p = await createPlaylist(name: album.title);
      await addTracksToPlaylist(id: p.id, tracks: album.tracks);
      playlistsVersion.value++;
      unawaited(
        OfflineManager.instance.onTracksAddedToPlaylist(
          album.tracks,
          playlistId: p.id,
          playlistName: p.name,
        ),
      );
      if (mounted) setState(() => _savedPlaylistId = p.id);
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            tr('Playlist «{name}» salva na biblioteca')
                .replaceAll('{name}', album.title),
          ),
          action: SnackBarAction(
            label: tr('Abrir'),
            onPressed: () => widget.nav.openPlaylist(p.id),
          ),
        ),
      );
    } catch (_) {
      messenger.showSnackBar(
        SnackBar(content: Text(tr('Não foi possível salvar'))),
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _openSeedArtist(String artistName, {String? source}) {
    final trimmed = artistName.trim();
    if (trimmed.isEmpty) return;
    tick();
    widget.nav.openArtistView(
      trimmed,
      source: (source != null && source.isNotEmpty)
          ? source
          : widget.seedTrack.source,
    );
  }

  void _searchSeedInApp() {
    tick();
    final q = [
      widget.seedTrack.artist.trim(),
      widget.seedTrack.title.trim(),
    ].where((s) => s.isNotEmpty).join(' ');
    if (q.isNotEmpty) {
      widget.nav.setSearchQuery(q);
    }
    widget.nav.selectTab(DesktopNavTab.search);
  }

  Widget _buildAlbumCover(
    ColorScheme cs, {
    required String? artUrl,
    required double coverDim,
    required BorderRadius coverRadius,
    AlbumData? album,
  }) {
    final canArt = _canLoadArtUrl(artUrl);
    Widget cover = canArt ? artImage(artUrl!, size: coverDim) : const SizedBox.shrink();
    if (album != null && widget.catalogAlbum?.kind != 'playlist') {
      cover = MotionCover(
        key: ValueKey(album.id),
        find: () => appleAlbumMotion(album.title, splitArtists(album.artist).firstOrNull ?? ''),
        child: cover,
      );
    }
    return Container(
      width: coverDim,
      height: coverDim,
      decoration: BoxDecoration(
        borderRadius: coverRadius,
        color: canArt ? cs.surfaceContainerHigh : null,
        gradient: canArt
            ? null
            : LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [cs.primary, cs.tertiaryContainer],
              ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.36),
            blurRadius: 26,
            offset: const Offset(0, 12),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: canArt
          ? ClipRRect(
              borderRadius: coverRadius,
              child: SizedBox.expand(
                child: cover,
              ),
            )
          : Center(
              child: Icon(
                Icons.album_rounded,
                size: coverDim * 0.42,
                color: cs.onPrimary,
              ),
            ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final cs = t.colorScheme;
    final album = _album;

    if (_loading) {
      final seedArtist = widget.seedTrack.artist.trim();
      return ListView(
        padding: const EdgeInsets.fromLTRB(22, 8, 22, DesktopTokens.pageEndPadding),
        children: [
          Align(
            alignment: Alignment.centerLeft,
            child: _DesktopBackPill(
              onTap: () {
                tick();
                widget.nav.goBack();
              },
            ),
          ),
          const SizedBox(height: 16),
          LayoutBuilder(
            builder: (context, c) {
              final compact = c.maxWidth < 600;
              final coverDim = compact ? 128.0 : 168.0;
              final coverRadius = BorderRadius.circular(compact ? 22 : 26);
              final coverWidget = _buildAlbumCover(
                cs,
                artUrl: widget.seedTrack.artwork,
                coverDim: coverDim,
                coverRadius: coverRadius,
              );
              final metaSkeleton = FlowTextVeil(
                padX: 26,
                padY: 14,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      (widget.catalogAlbum?.kind == 'playlist'
                              ? tr('Playlist')
                              : tr('Álbum'))
                          .toUpperCase(),
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 1.0,
                        color: cs.primary,
                      ),
                    ),
                    const SizedBox(height: 10),
                    if (widget.catalogAlbum != null)
                      Text(
                        widget.catalogAlbum!.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: t.textTheme.headlineMedium?.copyWith(
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.6,
                        ),
                      )
                    else
                      Container(
                        width: compact ? 200 : 280,
                        height: 30,
                        decoration: BoxDecoration(
                          color: cs.onSurface.withValues(alpha: 0.10),
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                    if (seedArtist.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      ArtistNames(
                        names: artistsOf(widget.seedTrack),
                        onTap: _openSeedArtist,
                        hoverColor: cs.primary,
                        style: TextStyle(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w700,
                          color: cs.onSurface,
                        ),
                      ),
                    ],
                  ],
                ),
              );

              if (compact) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    coverWidget,
                    const SizedBox(height: 16),
                    metaSkeleton,
                  ],
                );
              }
              return Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  coverWidget,
                  const SizedBox(width: 24),
                  Expanded(child: metaSkeleton),
                ],
              );
            },
          ),
          const Padding(
            padding: EdgeInsets.all(56),
            child: Center(child: PolyLiquidLoader()),
          ),
        ],
      );
    }

    if (album == null) {
      final hasArtist = widget.seedTrack.artist.trim().isNotEmpty;
      return ListView(
        padding: const EdgeInsets.fromLTRB(22, 8, 22, DesktopTokens.pageEndPadding),
        children: [
          Align(
            alignment: Alignment.centerLeft,
            child: _DesktopBackPill(
              onTap: () {
                tick();
                widget.nav.goBack();
              },
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 56, horizontal: 16),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 460),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _buildAlbumCover(
                      cs,
                      artUrl: widget.seedTrack.artwork,
                      coverDim: 120,
                      coverRadius: BorderRadius.circular(22),
                    ),
                    const SizedBox(height: 20),
                    Text(
                      tr('Álbum não encontrado'),
                      textAlign: TextAlign.center,
                      style: t.textTheme.headlineSmall?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      tr('Parece que esta faixa foi lançada separadamente ou sem álbum'),
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 14,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 22),
                    Wrap(
                      spacing: 10,
                      runSpacing: 10,
                      alignment: WrapAlignment.center,
                      children: [
                        if (hasArtist)
                          FilledButton.icon(
                            style: FilledButton.styleFrom(
                              minimumSize: const Size(0, 42),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 18,
                              ),
                              shape: const StadiumBorder(),
                            ),
                            onPressed: () =>
                                _openSeedArtist(artistsOf(widget.seedTrack).firstOrNull ?? ''),
                            icon: const Icon(Icons.person_rounded, size: 18),
                            label: Text(tr('Abrir artista')),
                          ),
                        FilledButton.tonalIcon(
                          style: FilledButton.styleFrom(
                            minimumSize: const Size(0, 42),
                            padding: const EdgeInsets.symmetric(horizontal: 18),
                            shape: const StadiumBorder(),
                          ),
                          onPressed: _searchSeedInApp,
                          icon: const Icon(Icons.search_rounded, size: 18),
                          label: Text(tr('Procurar na busca')),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    TextButton.icon(
                      onPressed: () {
                        tick();
                        _startLoad(forceRefresh: true);
                      },
                      icon: const Icon(Icons.refresh_rounded, size: 18),
                      label: Text(tr('Tentar de novo')),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      );
    }

    final tracks = album.tracks;
    final spotify = _onSpotify;
    final editable = spotify != null && spotify.canEdit && spotify.id != 'collection';
    final durStr = _formatTotalDuration(tracks);
    final metaLine = [
      tracksWord(tracks.length),
      if (durStr.isNotEmpty) durStr,
    ].join(' · ');
    final artUrl = album.artwork ??
        (tracks.isNotEmpty ? tracks.first.artwork : null) ??
        widget.seedTrack.artwork;
    final hasArtist = album.artist.trim().isNotEmpty;
    final heroArt =
        (album.artwork != null && album.artwork!.isNotEmpty)
            ? album.artwork
            : artUrl;

    return ListView(
      padding: const EdgeInsets.fromLTRB(22, 8, 22, DesktopTokens.pageEndPadding),
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: _DesktopBackPill(
            onTap: () {
              tick();
              widget.nav.goBack();
            },
          ),
        ),
        const SizedBox(height: 16),
        LayoutBuilder(
          builder: (context, c) {
            final compact = c.maxWidth < 600;
            final coverDim = compact ? 128.0 : 156.0;
            final coverRadius = BorderRadius.circular(12);
            final coverWidget = _buildAlbumCover(
              cs,
              album: album,
              artUrl: artUrl,
              coverDim: coverDim,
              coverRadius: coverRadius,
            );

            final body = Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                FlowTextVeil(
                  padX: 26,
                  padY: 14,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        album.kicker.toUpperCase(),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 1.0,
                          color: cs.primary,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        // Renamed here, the page still has the old name.
                        spotify != null && spotify.own && spotify.name.isNotEmpty
                            ? spotify.name
                            : album.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: t.textTheme.headlineLarge?.copyWith(
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.8,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          if (hasArtist) ...[
                            ArtistNames(
                        names: splitArtists(album.artist),
                        onTap: (name) => _openSeedArtist(name, source: album.source),
                        hoverColor: cs.primary,
                        style: TextStyle(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w700,
                          color: cs.onSurface,
                        ),
                      ),
                            if (metaLine.isNotEmpty)
                              Text(
                                '·',
                                style: TextStyle(
                                  fontSize: 14,
                                  color: cs.onSurfaceVariant,
                                ),
                              ),
                          ],
                          if (metaLine.isNotEmpty)
                            Text(
                              metaLine,
                              style: TextStyle(
                                fontSize: 14,
                                color: cs.onSurfaceVariant,
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    _HeroPlayCircleButton(
                      enabled: tracks.isNotEmpty,
                      onPressed: () {
                        tick();
                        _safeAudio()?.playList(tracks, 0, shuffle: false);
                      },
                    ),
                    _HeroTonalIconButton(
                      tooltip: tr('Aleatório'),
                      icon: Icons.shuffle_rounded,
                      enabled: tracks.isNotEmpty,
                      onPressed: () {
                        tick();
                        _safeAudio()?.playList(tracks, 0, shuffle: true);
                      },
                    ),
                    if (spotify != null) _SpotifyHeroActions(item: spotify, nav: widget.nav),
                    Builder(
                      builder: (ctx) {
                        final isDark =
                            Theme.of(ctx).brightness == Brightness.dark;
                        final ink =
                            isDark ? Colors.white : const Color(0xFF101012);
                        final disabled = tracks.isEmpty || _saving;
                        final saved = _savedPlaylistId != null;
                        return Material(
                          color: saved
                              ? ink.withValues(alpha: isDark ? 0.14 : 0.10)
                              : ink.withValues(alpha: isDark ? 0.055 : 0.045),
                          shape: StadiumBorder(
                            side: BorderSide(
                              color: ink.withValues(alpha: saved ? 0.24 : 0.11),
                              width: 1,
                            ),
                          ),
                          clipBehavior: Clip.antiAlias,
                          child: InkWell(
                            onTap: disabled ? null : () => _saveAsPlaylist(album),
                            child: SizedBox(
                              height: 38,
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 15,
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    if (_saving)
                                      const SizedBox.square(
                                        dimension: 15,
                                        child: PolyLiquidLoader(strokeWidth: 2),
                                      )
                                    else
                                      Icon(
                                        saved
                                            ? Icons.check_rounded
                                            : Icons.playlist_add_rounded,
                                        size: 17,
                                        color: ink.withValues(
                                          alpha: disabled ? 0.34 : 0.88,
                                        ),
                                      ),
                                    const SizedBox(width: 7),
                                    Text(
                                      _saving
                                          ? tr('Salvando…')
                                          : (saved
                                              ? '${tr('Salvo')} · ${tr('Abrir')}'
                                              : tr('Salvar como playlist')),
                                      style: TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w500,
                                        color: ink.withValues(
                                          alpha: disabled ? 0.34 : 0.90,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ],
                ),
              ],
            );

            if (compact) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  coverWidget,
                  const SizedBox(height: 16),
                  body,
                ],
              );
            }
            return Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                coverWidget,
                const SizedBox(width: 24),
                Expanded(child: body),
              ],
            );
          },
        ),
        const SizedBox(height: 22),
        if (tracks.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 42),
            child: Center(
              child: Text(
                spotify?.kind == 'playlist'
                    ? tr('Esta playlist ainda não tem músicas')
                    : tr('O álbum não tem faixas'),
                style: TextStyle(color: cs.onSurfaceVariant),
              ),
            ),
          )
        else ...[
          _DesktopTrackTableHeader(cs: cs),
          const SizedBox(height: 2),
          for (var i = 0; i < tracks.length; i++)
            _cascadeTrackRow(
              i,
              _DesktopTrackRow(
                displayNumber: i + 1,
                track: tracks[i],
                showArt: true,
                fallbackArt: heroArt,
                isCurrent: _isTrackCurrent(tracks[i]),
                isPlaying: _isTrackPlaying(tracks[i]),
                isLiked: _isTrackLiked(tracks[i]),
                onPlay: () => _playListAt(tracks, i),
                onPlayPause: () => _togglePlayOrStart(tracks, i),
                onToggleLike: () => _toggleFav(tracks[i]),
                onArtistTap: tracks[i].artist.trim().isEmpty
                    ? null
                    : (name) {
                        tick();
                        widget.nav.openArtistView(
                          name,
                          source: tracks[i].source,
                        );
                      },
                onMenu: () {
                  tick();
                  showTrackMenu(
                    context,
                    tracks[i],
                    onRemove: editable ? () => _removeSong(spotify, tracks[i]) : null,
                  );
                },
                onMoveHere:
                    editable ? (song) => unawaited(_moveSong(spotify, song, tracks[i])) : null,
              ),
            ),
        ],
      ],
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// Shared Desktop Table & Action Widgets
// ═══════════════════════════════════════════════════════════════════════════

Widget _cascadeTrackRow(int idx, Widget row) =>
    idx < 12 ? DesktopCascadeItem(index: 2 + idx, child: row) : row;

class _DesktopBackPill extends StatelessWidget {
  const _DesktopBackPill({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final ink = isDark ? Colors.white : const Color(0xFF101012);
    return Material(
      color: ink.withValues(alpha: isDark ? 0.055 : 0.045),
      shape: StadiumBorder(
        side: BorderSide(color: ink.withValues(alpha: 0.11), width: 1),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: SizedBox(
          height: 32,
          child: Padding(
            padding: const EdgeInsets.only(left: 10, right: 13),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.arrow_back_rounded,
                  size: 15.5,
                  color: ink.withValues(alpha: 0.86),
                ),
                const SizedBox(width: 6),
                Text(
                  tr('Voltar'),
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                    color: ink.withValues(alpha: 0.88),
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

class _HeroPlayCircleButton extends StatelessWidget {
  const _HeroPlayCircleButton({
    required this.enabled,
    required this.onPressed,
  });

  final bool enabled;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bg = enabled
        ? (isDark ? Colors.white : const Color(0xFF101012))
        : (isDark
            ? Colors.white.withValues(alpha: 0.10)
            : const Color(0xFF101012).withValues(alpha: 0.08));
    final fg = enabled
        ? (isDark ? Colors.black : Colors.white)
        : (isDark
            ? Colors.white.withValues(alpha: 0.34)
            : const Color(0xFF101012).withValues(alpha: 0.34));
    return Material(
      color: bg,
      shape: const StadiumBorder(),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: enabled ? onPressed : null,
        child: SizedBox(
          height: 38,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.play_arrow_rounded, size: 18.5, color: fg),
                const SizedBox(width: 6),
                Text(
                  tr('Ouvir'),
                  style: TextStyle(
                    fontSize: 13.2,
                    fontWeight: FontWeight.w600,
                    color: fg,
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

class _HeroTonalIconButton extends StatelessWidget {
  const _HeroTonalIconButton({
    required this.tooltip,
    required this.icon,
    required this.onPressed,
    this.enabled = true,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback onPressed;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final ink = isDark ? Colors.white : const Color(0xFF101012);
    return Tooltip(
      message: tooltip,
      child: Material(
        color: ink.withValues(alpha: isDark ? 0.055 : 0.045),
        shape: CircleBorder(
          side: BorderSide(color: ink.withValues(alpha: 0.11), width: 1),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: enabled ? onPressed : null,
          child: SizedBox.square(
            dimension: 38,
            child: Center(
              child: Icon(
                icon,
                size: 18,
                color: ink.withValues(alpha: enabled ? 0.86 : 0.30),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _DesktopTrackTableHeader extends StatelessWidget {
  const _DesktopTrackTableHeader({required this.cs});

  final ColorScheme cs;

  @override
  Widget build(BuildContext context) {
    final style = TextStyle(
      fontSize: 11.5,
      fontWeight: FontWeight.w700,
      letterSpacing: 0.8,
      color: cs.onSurfaceVariant.withValues(alpha: 0.72),
    );
    return Container(
      padding: const EdgeInsets.fromLTRB(10, 4, 10, 8),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(color: cs.outlineVariant.withValues(alpha: 0.20)),
        ),
      ),
      child: Row(
        children: [
          SizedBox(
            width: 34,
            child: Text('#', textAlign: TextAlign.center, style: style),
          ),
          const SizedBox(width: 10),
          Expanded(child: Text(tr('Título').toUpperCase(), style: style)),
          const SizedBox(width: 40),
          SizedBox(
            width: 52,
            child: Align(
              alignment: Alignment.centerRight,
              child: Icon(
                Icons.schedule_rounded,
                size: 15,
                color: cs.onSurfaceVariant.withValues(alpha: 0.72),
              ),
            ),
          ),
          const SizedBox(width: 38),
        ],
      ),
    );
  }
}

class _DesktopTrackRow extends StatefulWidget {
  const _DesktopTrackRow({
    required this.displayNumber,
    required this.track,
    required this.isCurrent,
    required this.isPlaying,
    required this.isLiked,
    required this.onPlay,
    required this.onPlayPause,
    required this.onToggleLike,
    this.onArtistTap,
    required this.onMenu,
    this.showArt = true,
    this.fallbackArt,
    this.onMoveHere,
  });

  final int displayNumber;
  final Track track;
  final bool isCurrent;
  final bool isPlaying;
  final bool isLiked;
  final VoidCallback onPlay;
  final VoidCallback onPlayPause;
  final VoidCallback onToggleLike;
  final ValueChanged<String>? onArtistTap;
  final VoidCallback onMenu;
  final bool showArt;
  final String? fallbackArt;

  /// Another song was dropped here, to take this place.
  final ValueChanged<Track>? onMoveHere;

  @override
  State<_DesktopTrackRow> createState() => _DesktopTrackRowState();
}

class _DesktopTrackRowState extends State<_DesktopTrackRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final t = widget.track;
    final durStr = _fmtSec(t.durationSec);
    final hasArtist = t.artist.trim().isNotEmpty;
    final artUrl = (t.artwork != null && t.artwork!.isNotEmpty)
        ? t.artwork
        : widget.fallbackArt;
    final canArt = _canLoadArtUrl(artUrl);

    final row = MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onSecondaryTapDown: (_) => widget.onMenu(),
        child: FlowTrackRowHighlight(
          active: widget.isCurrent,
          hovered: _hovered,
          showBottomHairline: true,
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: widget.onPlay,
              hoverColor: Colors.transparent,
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: widget.showArt ? 7 : 9,
                ),
              child: Row(
                children: [
                  SizedBox(
                    width: 34,
                    height: 34,
                    child: Center(
                      child: _hovered
                          ? IconButton(
                              style: IconButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                                fixedSize: const Size.square(32),
                                minimumSize: const Size.square(32),
                                padding: EdgeInsets.zero,
                              ),
                              onPressed: widget.onPlayPause,
                              icon: Icon(
                                widget.isPlaying
                                    ? Icons.pause_rounded
                                    : Icons.play_arrow_rounded,
                                size: 20,
                                color: widget.isCurrent
                                    ? cs.primary
                                    : cs.onSurface,
                              ),
                            )
                          : widget.isCurrent
                              ? Icon(
                                  widget.isPlaying
                                      ? Icons.graphic_eq_rounded
                                      : Icons.pause_rounded,
                                  size: 18,
                                  color: cs.primary,
                                )
                              : Text(
                                  '${widget.displayNumber}',
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                    color: cs.onSurfaceVariant,
                                    fontFeatures: const [
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                                ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  if (widget.showArt) ...[
                    ClipRRect(
                      borderRadius: BorderRadius.circular(6),
                      child: SizedBox.square(
                        dimension: 42,
                        child: canArt
                            ? artImage(artUrl!, size: 42)
                            : ColoredBox(
                                color: cs.surfaceContainerHigh,
                                child: Icon(
                                  Icons.music_note_rounded,
                                  size: 20,
                                  color: cs.onSurfaceVariant,
                                ),
                              ),
                      ),
                    ),
                    const SizedBox(width: 12),
                  ],
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          t.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 14.5,
                            fontWeight: widget.isCurrent
                                ? FontWeight.w800
                                : FontWeight.w600,
                            color: widget.isCurrent ? cs.primary : cs.onSurface,
                          ),
                        ),
                        const SizedBox(height: 2),
                        if (hasArtist && widget.onArtistTap != null)
                          ArtistNames(
                            names: artistsOf(t),
                            onTap: widget.onArtistTap!,
                            style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant),
                          )
                        else if (hasArtist)
                          Text(
                            t.artist,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12.5,
                              color: cs.onSurfaceVariant,
                            ),
                          )
                        else
                          Text(
                            tr('Desconhecido'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12.5,
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                      ],
                    ),
                  ),
                  SizedBox(
                    width: 40,
                    child: AnimatedOpacity(
                      duration: const Duration(milliseconds: 120),
                      opacity: (widget.isLiked || _hovered) ? 1.0 : 0.0,
                      child: IconButton(
                        style: IconButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          fixedSize: const Size.square(34),
                          minimumSize: const Size.square(34),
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
                          size: 18,
                          color: widget.isLiked
                              ? cs.primary
                              : cs.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ),
                  SizedBox(
                    width: 52,
                    child: Text(
                      durStr,
                      textAlign: TextAlign.right,
                      style: TextStyle(
                        fontSize: 12.5,
                        color: widget.isCurrent
                            ? cs.primary
                            : cs.onSurfaceVariant,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  SizedBox(
                    width: 34,
                    child: AnimatedOpacity(
                      duration: const Duration(milliseconds: 120),
                      opacity: _hovered ? 1.0 : 0.45,
                      child: IconButton(
                        style: IconButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          fixedSize: const Size.square(32),
                          minimumSize: const Size.square(32),
                          padding: EdgeInsets.zero,
                        ),
                        tooltip: tr('Mais'),
                        onPressed: widget.onMenu,
                        icon: Icon(
                          Icons.more_horiz_rounded,
                          size: 19,
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
      ),
    );
    return TrackDrag(track: t, onMoveHere: widget.onMoveHere, child: row);
  }
}
