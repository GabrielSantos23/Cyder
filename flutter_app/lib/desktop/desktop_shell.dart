import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:audio_service/audio_service.dart';
import 'package:flutter/gestures.dart' show DragStartBehavior, kBackMouseButton, kForwardMouseButton;
import 'package:flutter/material.dart';
import '../poly_liquid_loader.dart' show PolyLiquidLoader;
import 'package:flutter/services.dart';

import '../ambient_pulse.dart';
import 'audio_devices.dart' show AudioDevicesButton;
import '../artist_page.dart' show DesktopTrackMenuAnchor;
import '../album_page.dart' show peekCachedCatalogAlbum;
import '../anim_settings.dart'
    show AnimPausePolicy, animPausePolicy, isAnimationsOff;
import '../api.dart';
import '../app_gradient.dart' show AppGradient, appGradient;
import '../apple_artist_art.dart' show appleArtistArt;
import '../art.dart';
import '../audio.dart' show PolyAudioHandler;
import '../avatar.dart';
import '../client_album_resolver.dart' show ArtistAlbumSummary;
import '../confirm_dialog.dart';
import '../downloads_page.dart' show downloadsTileId;
import '../feedback_sheet.dart' show showDesktopFeedbackDialog;
import '../flow_surface.dart'
    show FlowPlasmaTarget, FlowSurfaceCanvas, FlowSurfaceMode;
import '../history.dart' show historyVersion, listenHistory;
import '../i18n.dart';
import '../lava_glass.dart';
import '../library_page.dart' show playlistsVersion;
import '../main.dart' show audio;
import '../maintenance.dart' show MaintenanceBanner, MaintenanceController;
import '../notifications.dart' show initNotifications, unreadNotifications;
import '../offline_manager.dart' show OfflineManager;
import '../player_extras.dart' show favoritesVersion;
import '../profile_model.dart' show ProfileUser;
import '../profile_page.dart' show profileVersion;
import '../profile_view.dart' show relTime;
import '../search_source_preset.dart'
    show
        activeSearchSource,
        ensureSearchSourcePrefsLoaded,
        resolveQuickSearchSources;
import '../settings_page.dart' show tick;
import '../silk_wave.dart'
    show DesktopCrossPaneSilkWaveOverlay, DesktopWaveBridge;
import '../shared_playlist_page.dart' show sharePlaylist;
import '../smart_wave.dart' show likedKeysWith, toggleTrackFavoriteWithWave;
import '../snow_overlay.dart';
import '../social.dart' show loadFriends;
import '../spotify_mode.dart';
import '../src/rust/api/core.dart';
import '../src/rust/api/library.dart';
import '../src/rust/api/spotify.dart' show SpotifyItem, spotifyOpen;
import '../sync.dart' show scheduleSync, syncVersion;
import '../poly_minimal_icons.dart' show PolyIconKind, PolyMinimalIcon;
import '../theme.dart' show isFlowSurfacePreset, isLavaGlassPreset, themePreset;
import '../tile_order.dart' show TileOrder;
import '../together.dart' show Together, TogetherLobbyHero, joinRoom;
import '../wave_collection_page.dart' show DesktopWaveCollectionView;
import '../wave_collections.dart' show WaveCollection;
import 'desktop_account_view.dart';
import 'desktop_dialogs.dart' show desktopSolidDialogTheme;
import 'desktop_fullscreen_player.dart';
import 'desktop_history_view.dart';
import 'desktop_home_view.dart';
import 'desktop_hotkeys.dart';
import 'desktop_library_view.dart';
import 'desktop_motion.dart';
import 'desktop_notifications_view.dart';
import 'desktop_player_bar.dart';
import 'desktop_progress_bar.dart' show DesktopPlayerBarBus;
import 'desktop_profile_view.dart';
import 'desktop_search_and_detail_views.dart';
import 'desktop_settings_view.dart';
import 'desktop_side_panel.dart';
import 'desktop_theme_tokens.dart';
import 'desktop_week_view.dart';
import 'desktop_window_chrome.dart';
import 'library_shelf.dart';
import 'update_toast.dart';
import 'win_platform_service.dart'
    show WinDeepLink, WinDeepLinkKind, WinPlatformService;

/// Opens the desktop «Ouvir junto» lobby modal matching `/desktop`'s dialog.
Future<void> showDesktopTogetherDialog(BuildContext context) {
  return showDialog<void>(
    context: context,
    builder: (ctx) => Theme(
      data: desktopSolidDialogTheme(ctx),
      child: ValueListenableBuilder<Map<String, dynamic>?>(
        valueListenable: Together.instance.room,
        builder: (ctx, room, _) {
          final inRoom = room != null;
          final dark = Theme.of(ctx).brightness == Brightness.dark;
          final bg = dark ? const Color(0xFF000000) : const Color(0xFFF4F3EE);
          final borderCol = dark
              ? Colors.white.withValues(alpha: 0.10)
              : Colors.black.withValues(alpha: 0.10);
          final content = ConstrainedBox(
            constraints: inRoom
                ? const BoxConstraints(maxWidth: 680, maxHeight: 620)
                : const BoxConstraints(maxWidth: 480),
            child: const _DesktopTogetherView(inDialog: true),
          );
          return Dialog(
            backgroundColor: bg,
            surfaceTintColor: Colors.transparent,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(18),
              side: BorderSide(color: borderCol, width: 1),
            ),
            clipBehavior: Clip.antiAlias,
            child: content,
          );
        },
      ),
    ),
  );
}

/// Core 3-column + bottom-dock desktop shell mirroring `/desktop` for Windows.
class DesktopShell extends StatefulWidget {
  const DesktopShell({super.key});

  @override
  State<DesktopShell> createState() => _DesktopShellState();
}

class _DesktopShellState extends State<DesktopShell> {
  final DesktopNavController _nav = DesktopNavController();
  final FocusNode _shellFocus = FocusNode(debugLabel: 'DesktopShellFocus');
  final FocusNode _searchFocus = FocusNode(debugLabel: 'DesktopSearchFocus');
  final TextEditingController _searchCtrl = TextEditingController();
  final Object _searchTapGroup = Object();
  final ValueNotifier<double> _scrollProgress = ValueNotifier<double>(0.0);
  DesktopNavTab? _lastScrollTab;

  static final RegExp _quickNonWordRe = RegExp(
    r'[^\p{L}\p{N}]+',
    unicode: true,
  );

  final Map<DesktopNavTab, GlobalKey> _navKeys = {
    for (final t in DesktopNavTab.values) t: GlobalKey(),
  };
  final GlobalKey _panesStackKey = GlobalKey();
  final TextEditingController _shelfSearch = TextEditingController();
  late final Listenable _shelfListenable = Listenable.merge([
    _shelfSearch,
    _nav,
    pinnedShelf,
    recentShelf,
    closedShelves,
    spotifyActive,
    spotifyLibrary,
    spotifyLibraryFailed,
  ]);

  static const double _minMainPaneWidth = 460.0;
  double _logicalWidth = 0;

  /// Widths that leave the page its minimum: the right panel shrinks first, then the
  /// library, which hides when even its smallest size doesn't fit.
  ({
    bool navShown,
    double navWidth,
    double sideWidth,
    double maxNavWidth,
    double maxSideWidth,
  }) _paneLayout() {
    const gap = DesktopTokens.shellGap;
    const navMin = DesktopTokens.navMinWidth;
    const sideMin = DesktopTokens.sideMinWidth;
    final side = _sideOpen;
    final room = _logicalWidth - _minMainPaneWidth - (side ? gap : 0);
    final navRoom = room - gap - (side ? sideMin : 0);
    final navShown = !_nav.navHidden && navRoom >= navMin;
    final navWidth = navShown
        ? _nav.navWidth.clamp(navMin, math.min(navRoom, DesktopTokens.navMaxWidth)).toDouble()
        : DesktopTokens.railWidth;
    final maxSide = (room - navWidth - (navShown ? gap : 0))
        .clamp(sideMin, DesktopTokens.sideMaxWidth)
        .toDouble();
    final sideWidth = _nav.sideWidth.clamp(sideMin, maxSide).toDouble();
    return (
      navShown: navShown,
      navWidth: navWidth,
      sideWidth: sideWidth,
      maxNavWidth: (room - gap - (side ? sideWidth : 0))
          .clamp(navMin, DesktopTokens.navMaxWidth)
          .toDouble(),
      maxSideWidth: maxSide,
    );
  }

  List<PlaylistInfo> _playlists = const [];
  Set<String> _likedTrackKeys = const {};
  final ValueNotifier<_SearchOverlayData> _searchOverlay =
      ValueNotifier<_SearchOverlayData>(const _SearchOverlayData());
  final ValueNotifier<String?> _ambientArt = ValueNotifier<String?>(null);
  late final Listenable _searchBoxListenable = Listenable.merge([
    _searchFocus,
    _searchCtrl,
  ]);
  late final Listenable _suggestionsOverlayListenable = Listenable.merge([
    _searchOverlay,
    _nav,
  ]);
  bool _sideInitDone = false;
  VoidCallback? _togetherClosedCb;

  void _onPendingDeepLinkChanged() {
    _drainPendingDeepLink();
  }

  void _drainPendingDeepLink() {
    final link = WinPlatformService.instance.pendingDeepLink.value;
    if (link == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final cur = WinPlatformService.instance.pendingDeepLink.value;
      if (!identical(cur, link)) return;
      WinPlatformService.instance.pendingDeepLink.value = null;
      unawaited(_handleDesktopDeepLink(link));
    });
  }
  bool _draggingNav = false;
  bool _draggingSide = false;
  double _dragNavWidth = DesktopTokens.navWidth;
  double _dragSideWidth = DesktopTokens.sideWidth;
  Timer? _suggestDebounce;
  Timer? _quickTrackDebounce;
  List<Track>? _cachedFavorites;
  List<Track>? _cachedHistory;
  Future<void>? _localPoolFuture;
  int _suggestGen = 0;
  int _searchSubmitSeq = 0;
  bool _syncingSearchText = false;
  StreamSubscription<MediaItem?>? _mediaSub;
  StreamSubscription<bool>? _playingSub;

  bool get _isWidgetTest =>
      WidgetsBinding.instance.runtimeType.toString().contains('Test');

  PolyAudioHandler? get _safeAudio {
    try {
      return audio;
    } catch (_) {
      return null;
    }
  }

  late final Listenable _ambientPauseListenable = Listenable.merge([
    WinPlatformService.instance.hiddenToTray,
    WinPlatformService.instance.windowMinimized,
    WinPlatformService.instance.windowFocused,
    animPausePolicy,
  ]);

  void _syncDesktopAmbientPause() {
    AmbientPulse.instance.setPaused(
      !WinPlatformService.instance.shouldRunAmbientMotion,
    );
  }

  @override
  void initState() {
    super.initState();
    DesktopWaveBridge.shellPanesKey = _panesStackKey;
    _ambientPauseListenable.addListener(_syncDesktopAmbientPause);
    _syncDesktopAmbientPause();
    unawaited(initDesktopUiZoom());
    unawaited(_nav.loadPersistedState());
    unawaited(loadLibraryShelf());
    unawaited(ensureSearchSourcePrefsLoaded());
    unawaited(DesktopLocalHotkeys.instance.ensureLoaded());
    WinPlatformService.instance.onMediaActionHook = _handleNativeMediaAction;
    WinPlatformService.instance.onDeepLink = _handleDesktopDeepLink;
    WinPlatformService.instance.pendingDeepLink.addListener(
      _onPendingDeepLinkChanged,
    );
    _drainPendingDeepLink();
    _nav.addListener(_onNavChanged);
    _searchFocus.addListener(_onSearchFocusChanged);
    HardwareKeyboard.instance.addHandler(_handleHardwareKey);
    playlistsVersion.addListener(_loadPlaylists);
    syncVersion.addListener(_loadPlaylists);
    favoritesVersion.addListener(_invalidateLocalTrackCache);
    historyVersion.addListener(_invalidateLocalTrackCache);
    syncVersion.addListener(_invalidateLocalTrackCache);
    unawaited(_loadPlaylists());

    final a = _safeAudio;
    if (a != null) {
      _ambientArt.value = _resolveCurrentArt(a);
      WinPlatformService.instance.syncMediaState(
        item: a.mediaItem.valueOrNull,
        playing: a.player.playing,
      );
      _mediaSub = a.mediaItem.listen((item) {
        if (!mounted) return;
        final nextArt = _resolveCurrentArt(a);
        if (nextArt != _ambientArt.value) {
          _ambientArt.value = nextArt;
        }
        WinPlatformService.instance.syncMediaState(
          item: item,
          playing: a.player.playing,
        );
      });
      _playingSub = a.player.playingStream.distinct().listen((playing) {
        if (!mounted) return;
        WinPlatformService.instance.syncMediaState(
          item: a.mediaItem.valueOrNull,
          playing: playing,
        );
      });
    }

    if (!_isWidgetTest) {
      MaintenanceController.instance.startMonitoring();
      _togetherClosedCb = () {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(tr('Sala fechada'))),
          );
        }
      };
      Together.instance.onClosed = _togetherClosedCb;
      initNotifications(onOpen: _handleNotificationPayload).catchError((_) {});
    }
  }

  Future<void> _handleDesktopDeepLink(WinDeepLink link) async {
    if (!mounted) return;
    unawaited(WinPlatformService.instance.showMainWindow());
    switch (link.kind) {
      case WinDeepLinkKind.playlist:
        final code = link.code;
        if (code != null && code.isNotEmpty) {
          _nav.openSharedPlaylistView(code);
        }
      case WinDeepLinkKind.profile:
        final username = link.username;
        if (username != null && username.isNotEmpty) {
          _nav.openUserProfileView(username);
        }
      case WinDeepLinkKind.shortTrack:
      case WinDeepLinkKind.track:
        await WinPlatformService.instance.dispatchDeepLink(link);
    }
  }

  void _handleNotificationPayload(String payload) {
    if (!mounted) return;
    if (payload.startsWith('u:')) {
      final handle = payload.substring(2).trim();
      if (handle.isNotEmpty) {
        _nav.openUserProfileView(handle);
      }
    } else if (payload.startsWith('r:')) {
      final code = payload.substring(2).trim();
      if (code.isNotEmpty) {
        unawaited(
          joinRoom(context, code).then((_) {
            if (mounted && Together.instance.room.value != null) {
              _selectTab(DesktopNavTab.together);
            }
          }).catchError((_) {}),
        );
      }
    } else if (payload.startsWith('p:')) {
      final code = payload.substring(2).trim();
      if (code.isNotEmpty) {
        _nav.openSharedPlaylistView(code);
      }
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_sideInitDone) {
      _sideInitDone = true;
      if (_nav.rightSideEnabled &&
          MediaQuery.sizeOf(context).width >= 1240 &&
          _nav.sideMode == DesktopSideMode.none) {
        _nav.setSideMode(DesktopSideMode.queue);
      }
    }
  }

  @override
  void dispose() {
    if (DesktopWaveBridge.shellPanesKey == _panesStackKey) {
      DesktopWaveBridge.shellPanesKey = null;
      DesktopWaveBridge.clear();
    }
    _ambientPauseListenable.removeListener(_syncDesktopAmbientPause);
    HardwareKeyboard.instance.removeHandler(_handleHardwareKey);
    _suggestDebounce?.cancel();
    _quickTrackDebounce?.cancel();
    _mediaSub?.cancel();
    _playingSub?.cancel();
    if (WinPlatformService.instance.onMediaActionHook ==
        _handleNativeMediaAction) {
      WinPlatformService.instance.onMediaActionHook = null;
    }
    WinPlatformService.instance.pendingDeepLink.removeListener(
      _onPendingDeepLinkChanged,
    );
    if (WinPlatformService.instance.onDeepLink == _handleDesktopDeepLink) {
      WinPlatformService.instance.onDeepLink = null;
    }
    if (_togetherClosedCb != null &&
        identical(Together.instance.onClosed, _togetherClosedCb)) {
      Together.instance.onClosed = null;
    }
    playlistsVersion.removeListener(_loadPlaylists);
    syncVersion.removeListener(_loadPlaylists);
    favoritesVersion.removeListener(_invalidateLocalTrackCache);
    historyVersion.removeListener(_invalidateLocalTrackCache);
    syncVersion.removeListener(_invalidateLocalTrackCache);
    _nav.removeListener(_onNavChanged);
    _scrollProgress.dispose();
    _searchFocus.removeListener(_onSearchFocusChanged);
    _searchOverlay.dispose();
    _ambientArt.dispose();
    _searchCtrl.dispose();
    _shelfSearch.dispose();
    _searchFocus.dispose();
    _shellFocus.dispose();
    _nav.dispose();
    super.dispose();
  }

  String? _resolveCurrentArt(PolyAudioHandler a) {
    try {
      return a.mediaItem.valueOrNull?.artUri?.toString() ?? a.current?.artwork;
    } catch (_) {
      return null;
    }
  }

  Future<void> _loadPlaylists() async {
    try {
      await TileOrder.instance.load().catchError((_) {});
      final raw = await playlists();
      final orderMap = <String, int>{
        for (var i = 0; i < TileOrder.instance.order.length; i++)
          TileOrder.instance.order[i]: i,
      };
      final list = List<PlaylistInfo>.of(raw)
        ..sort((a, b) => (orderMap[a.id] ?? 9999).compareTo(orderMap[b.id] ?? 9999));
      if (!mounted) return;
      setState(() => _playlists = list);
    } catch (_) {}
  }

  void _onNavChanged() {
    if (!mounted) return;
    if (_lastScrollTab != _nav.tab) {
      _lastScrollTab = _nav.tab;
      if (_scrollProgress.value != 0.0) {
        _scrollProgress.value = 0.0;
      }
    }
    _noteOpenedPage();
    if (_nav.tab == DesktopNavTab.player) {
      final ov = _searchOverlay.value;
      if (ov.show || ov.suggestions.isNotEmpty || ov.quickTracks.isNotEmpty) {
        _hideSuggestions();
      }
      if (_searchFocus.hasFocus) {
        _searchFocus.unfocus();
      }
    }
    if (_nav.searchQuery != _searchCtrl.text && !_syncingSearchText) {
      _syncingSearchText = true;
      _searchCtrl.value = TextEditingValue(
        text: _nav.searchQuery,
        selection: TextSelection.collapsed(offset: _nav.searchQuery.length),
      );
      _syncingSearchText = false;
    }
  }

  void _onSearchFocusChanged() {
    final ov = _searchOverlay.value;
    if (!_searchFocus.hasFocus && ov.show) {
      _searchOverlay.value = ov.copyWith(show: false);
    } else if (_searchFocus.hasFocus &&
        !_isLocalSearchContext &&
        (ov.suggestions.isNotEmpty || ov.quickTracks.isNotEmpty) &&
        !ov.show) {
      _searchOverlay.value = ov.copyWith(show: true);
    }
  }

  bool get _isLocalSearchContext =>
      _nav.tab == DesktopNavTab.library ||
      _nav.tab == DesktopNavTab.favorites ||
      _nav.tab == DesktopNavTab.history;

  void _invalidateLocalTrackCache() {
    _cachedFavorites = null;
    _cachedHistory = null;
    final ov = _searchOverlay.value;
    if (ov.show && ov.quickTracks.isNotEmpty) {
      unawaited(_ensureLocalTrackCache().then((_) {
        if (mounted) {
          _searchOverlay.value = _searchOverlay.value.copyWith(
            likedTrackKeys: Set<String>.of(_likedTrackKeys),
          );
        }
      }));
    }
  }

  Future<void> _ensureLocalTrackCache() {
    if (_cachedFavorites != null && _cachedHistory != null) {
      return Future<void>.value();
    }
    return _localPoolFuture ??= () async {
      try {
        final results = await Future.wait<List<Track>>([
          _cachedFavorites != null
              ? Future<List<Track>>.value(_cachedFavorites!)
              : favorites().catchError((_) => <Track>[]),
          _cachedHistory != null
              ? Future<List<Track>>.value(_cachedHistory!)
              : listenHistory()
                  .then((items) => [for (final (t, _) in items) t])
                  .catchError((_) => <Track>[]),
        ]);
        _cachedFavorites = results[0];
        _cachedHistory = results[1];
        _likedTrackKeys = likedKeysWith(results[0]);
      } finally {
        _localPoolFuture = null;
      }
    }();
  }

  List<Track> _collectInMemoryLocalTracks({bool includeCurrentQuick = false}) {
    final out = <Track>[];
    final seen = <String>{};
    void addAll(Iterable<Track>? items) {
      if (items == null) return;
      for (final t in items) {
        if (seen.add('${t.source}:${t.id}')) {
          out.add(t);
        }
      }
    }

    addAll(_cachedFavorites);
    addAll(_cachedHistory);
    for (final p in _playlists) {
      addAll(p.tracks);
    }
    final curQuick = _searchOverlay.value.quickTracks;
    if (includeCurrentQuick && curQuick.isNotEmpty) {
      addAll(curQuick);
    }
    return out;
  }

  static String _normalizeQuickText(String input) {
    return input
        .toLowerCase()
        .replaceAll('ё', 'е')
        .replaceAll(_quickNonWordRe, ' ')
        .trim();
  }

  static List<String> _tokenizeQuickText(String normalized) {
    if (normalized.isEmpty) return const <String>[];
    return normalized.split(' ').where((t) => t.isNotEmpty).toList();
  }

  static int _scoreQuickTrack(String rawQuery, Track track) {
    final nq = _normalizeQuickText(rawQuery);
    if (nq.isEmpty) return 0;
    final nt = _normalizeQuickText(track.title);
    if (nt.isEmpty) return 0;
    final na = _normalizeQuickText(track.artist);
    final combined = na.isEmpty ? nt : '$na $nt';

    if (nq.length < 3) {
      if (nt == nq) return 100;
      if (nt.startsWith(nq)) return 90;
      final titleTokens = _tokenizeQuickText(nt);
      if (titleTokens.any((tt) => tt.startsWith(nq))) return 76;
      if (na.isNotEmpty) {
        if (na.startsWith(nq)) return 72;
        final artistTokens = _tokenizeQuickText(na);
        if (artistTokens.any((at) => at.startsWith(nq))) return 64;
      }
      return 0;
    }

    if (nt == nq) return 100;
    if (na.isNotEmpty && (combined == nq || '$nt $na' == nq)) return 95;
    if (nt.startsWith(nq) || (na.isNotEmpty && combined.startsWith(nq))) {
      return 80;
    }

    final qTokens = _tokenizeQuickText(nq).where((t) => t.length >= 2).toList();
    if (qTokens.isNotEmpty) {
      final combinedTokens = _tokenizeQuickText(combined);
      final titleTokens = _tokenizeQuickText(nt);
      final allMatch = qTokens.every(
        (qt) => combinedTokens.any((ct) => ct.startsWith(qt)),
      );
      if (allMatch) {
        final hasTitleToken = qTokens.any(
          (qt) => titleTokens.any((tt) => tt.startsWith(qt)),
        );
        if (hasTitleToken) return 75;
      }
    }

    if (nq.length >= 4 && nt.contains(nq)) return 65;
    return 0;
  }

  static List<Track> _rankQuickTracks(
    String rawQuery,
    Iterable<Track> pool, {
    int limit = 5,
  }) {
    final nq = _normalizeQuickText(rawQuery);
    if (nq.isEmpty) return const <Track>[];

    final scored = <({
      Track track,
      int score,
      int titleStarts,
      int hasArt,
      int hasDur,
    })>[];
    final seenIds = <String>{};
    final seenMeta = <String>{};

    for (final track in pool) {
      if (!seenIds.add('${track.source}:${track.id}')) continue;
      final score = _scoreQuickTrack(rawQuery, track);
      if (score < 60) continue;

      final metaKey =
          '${_normalizeQuickText(track.title)}|${_normalizeQuickText(track.artist)}';
      if (!seenMeta.add(metaKey)) continue;

      final titleStarts = _normalizeQuickText(track.title).startsWith(nq)
          ? 1
          : 0;
      final hasArt =
          (track.artwork != null && track.artwork!.isNotEmpty) ? 1 : 0;
      final hasDur = track.durationSec > 0 ? 1 : 0;
      scored.add((
        track: track,
        score: score,
        titleStarts: titleStarts,
        hasArt: hasArt,
        hasDur: hasDur,
      ));
    }

    scored.sort((a, b) {
      final s = b.score.compareTo(a.score);
      if (s != 0) return s;
      final ts = b.titleStarts.compareTo(a.titleStarts);
      if (ts != 0) return ts;
      final art = b.hasArt.compareTo(a.hasArt);
      if (art != 0) return art;
      return b.hasDur.compareTo(a.hasDur);
    });
    return [for (final item in scored.take(limit)) item.track];
  }

  static Future<List<Track>> _safeSearchIn(String query, String source) async {
    try {
      return await searchIn(query: query, source: source)
          .timeout(const Duration(milliseconds: 2800), onTimeout: () => <Track>[])
          .catchError((_) => <Track>[]);
    } catch (_) {
      return const <Track>[];
    }
  }

  Future<void> _loadLocalTrackCacheAndMatch(String q, int gen) async {
    await _ensureLocalTrackCache();
    if (!mounted || gen != _suggestGen) return;
    if (_searchCtrl.text.trim() != q) return;
    final ranked = _rankQuickTracks(
      q,
      _collectInMemoryLocalTracks(includeCurrentQuick: true),
      limit: 5,
    );
    if (ranked.isEmpty) return;
    final ov = _searchOverlay.value;
    _searchOverlay.value = ov.copyWith(
      quickTracks: ranked,
      likedTrackKeys: Set<String>.of(_likedTrackKeys),
      show: _searchFocus.hasFocus ? true : ov.show,
    );
  }

  Future<void> _searchQuickTrackOnline(String q, int gen) async {
    await ensureSearchSourcePrefsLoaded();
    if (!mounted || gen != _suggestGen) return;
    final quickSources = resolveQuickSearchSources(
      activeSearchSource.value,
      includeSpotify: false,
    );
    final onlineFuture = Future.wait<List<Track>>([
      for (final s in quickSources) _safeSearchIn(q, s),
    ]);
    await _ensureLocalTrackCache();
    final onlineLists = await onlineFuture;
    if (!mounted || gen != _suggestGen) return;
    if (_searchCtrl.text.trim() != q) return;

    final candidates = <Track>[
      ..._collectInMemoryLocalTracks(),
      for (final list in onlineLists) ...list,
    ];
    final ranked = _rankQuickTracks(q, candidates, limit: 5);
    final ov = _searchOverlay.value;
    final nextShow =
        (ov.suggestions.isNotEmpty || ranked.isNotEmpty) &&
        _searchFocus.hasFocus;
    _searchOverlay.value = ov.copyWith(
      quickTracks: ranked,
      likedTrackKeys: Set<String>.of(_likedTrackKeys),
      show: nextShow,
    );
  }

  Future<void> _toggleQuickTrackLike(Track track) async {
    tick();
    final key = '${track.source}:${track.id}';
    final wasLiked = _likedTrackKeys.contains(key);
    final optimistic = Set<String>.of(_likedTrackKeys);
    if (wasLiked) {
      optimistic.remove(key);
    } else {
      optimistic.add(key);
    }
    _likedTrackKeys = optimistic;
    _searchOverlay.value = _searchOverlay.value.copyWith(
      likedTrackKeys: optimistic,
    );
    try {
      final liked = await toggleTrackFavoriteWithWave(track);
      favoritesVersion.value++;
      scheduleSync();
      if (!mounted) return;
      final next = Set<String>.of(_likedTrackKeys);
      if (liked) {
        next.add(key);
      } else {
        next.remove(key);
      }
      _likedTrackKeys = next;
      _searchOverlay.value = _searchOverlay.value.copyWith(
        likedTrackKeys: next,
      );
    } catch (_) {
      if (!mounted) return;
      final next = Set<String>.of(_likedTrackKeys);
      if (wasLiked) {
        next.add(key);
      } else {
        next.remove(key);
      }
      _likedTrackKeys = next;
      _searchOverlay.value = _searchOverlay.value.copyWith(
        likedTrackKeys: next,
      );
    }
  }

  void _playQuickTrack(Track track) {
    tick();
    _hideSuggestions();
    _searchFocus.unfocus();
    final a = _safeAudio;
    if (a == null) return;
    final cur = a.current;
    if (cur != null && cur.source == track.source && cur.id == track.id) {
      if (a.player.playing) {
        unawaited(a.pause().catchError((_) {}));
      } else {
        unawaited(a.play().catchError((_) {}));
      }
      return;
    }
    unawaited(a.playList([track], 0).catchError((_) {}));
  }

  void _selectTab(DesktopNavTab next) {
    tick();
    _hideSuggestions();
    if (_nav.tab != next || _nav.activePlaylistId != null) {
      _syncSearchText('');
      _nav.setSearchQuery('');
    }
    _nav.selectTab(next);
    if (next == DesktopNavTab.search) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _nav.tab == DesktopNavTab.search) {
          _searchFocus.requestFocus();
        }
      });
    } else if (_searchFocus.hasFocus) {
      _searchFocus.unfocus();
    }
  }

  void _openPlaylist(String id) {
    tick();
    _hideSuggestions();
    if (_nav.activePlaylistId != id) {
      _syncSearchText('');
      _nav.setSearchQuery('');
    }
    _nav.openPlaylist(id);
  }

  void _syncSearchText(String text) {
    _syncingSearchText = true;
    _searchCtrl.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    _syncingSearchText = false;
  }

  void _hideSuggestions() {
    _suggestDebounce?.cancel();
    _quickTrackDebounce?.cancel();
    _suggestGen++;
    final ov = _searchOverlay.value;
    if (ov.show || ov.suggestions.isNotEmpty || ov.quickTracks.isNotEmpty) {
      _searchOverlay.value = ov.copyWith(
        show: false,
        suggestions: const [],
        quickTracks: const [],
      );
    }
  }

  void _onSearchChanged(String raw) {
    if (_syncingSearchText) return;
    if (_isLocalSearchContext) {
      _hideSuggestions();
      _nav.setSearchQuery(raw);
      return;
    }
    _suggestDebounce?.cancel();
    _quickTrackDebounce?.cancel();
    final q = raw.trim();
    if (q.isEmpty) {
      _suggestGen++;
      final ov = _searchOverlay.value;
      if (ov.show || ov.suggestions.isNotEmpty || ov.quickTracks.isNotEmpty) {
        _searchOverlay.value = ov.copyWith(
          show: false,
          suggestions: const [],
          quickTracks: const [],
        );
      }
      return;
    }
    final gen = ++_suggestGen;
    final instantQuick = _rankQuickTracks(
      q,
      _collectInMemoryLocalTracks(includeCurrentQuick: true),
      limit: 5,
    );
    final curOv = _searchOverlay.value;
    final nextShow = instantQuick.isNotEmpty && _searchFocus.hasFocus
        ? true
        : (curOv.suggestions.isEmpty && instantQuick.isEmpty
            ? false
            : curOv.show);
    _searchOverlay.value = curOv.copyWith(
      quickTracks: instantQuick,
      likedTrackKeys: Set<String>.of(_likedTrackKeys),
      show: nextShow,
    );

    _suggestDebounce = Timer(const Duration(milliseconds: 180), () async {
      List<String> hints = const [];
      try {
        hints = await suggest(prefix: q);
      } catch (_) {}
      if (!mounted || gen != _suggestGen) return;
      if (_searchCtrl.text.trim() != q) return;
      final ov = _searchOverlay.value;
      final nextHints = hints.take(4).toList();
      _searchOverlay.value = ov.copyWith(
        suggestions: nextHints,
        show: (nextHints.isNotEmpty || ov.quickTracks.isNotEmpty) &&
            _searchFocus.hasFocus,
      );
    });

    if (_cachedFavorites == null || _cachedHistory == null) {
      unawaited(_loadLocalTrackCacheAndMatch(q, gen));
    }
    _quickTrackDebounce = Timer(const Duration(milliseconds: 260), () {
      unawaited(_searchQuickTrackOnline(q, gen));
    });
  }

  void _submitGlobalSearch(String raw) {
    final q = raw.trim();
    _hideSuggestions();
    if (_isLocalSearchContext) {
      _nav.setSearchQuery(raw);
      return;
    }
    _syncSearchText(q);
    _searchFocus.unfocus();
    _nav.setSearchQuery(q);
    if (_nav.tab == DesktopNavTab.search) {
      setState(() => _searchSubmitSeq++);
    } else {
      _searchSubmitSeq++;
      if (q.isNotEmpty) {
        _nav.selectTab(DesktopNavTab.search);
      }
    }
  }

  void _clearSearch() {
    _hideSuggestions();
    _syncSearchText('');
    _nav.setSearchQuery('');
    if (_nav.tab == DesktopNavTab.search) {
      setState(() {});
    }
  }

  Future<void> _showCreatePlaylistDialog() async {
    final name = await showDesktopPlaylistNameDialog(
      context,
      title: tr('Nova playlist'),
      confirmLabel: tr('Criar'),
      maxLength: 80,
      trimResult: true,
      dialogTheme: desktopSolidDialogTheme(context),
      backgroundColor: DesktopTokens.dialogSurface(context),
      shape: DesktopTokens.dialogShape(context),
    );
    if (name == null || name.isEmpty || !mounted) return;
    try {
      final created = await createPlaylist(name: name);
      playlistsVersion.value++;
      scheduleSync();
      if (mounted) _openPlaylist(created.id);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(tr('Não foi possível criar a playlist'))),
        );
      }
    }
  }

  Future<void> _playPlaylist(PlaylistInfo p) async {
    tick();
    final a = _safeAudio;
    if (p.tracks.isEmpty || a == null) {
      _openPlaylist(p.id);
      return;
    }
    try {
      await a.playList(p.tracks, 0);
    } catch (_) {}
  }

  Future<void> _renamePlaylist(PlaylistInfo p) async {
    tick();
    final nextName = await showDesktopPlaylistNameDialog(
      context,
      title: tr('Renomear'),
      confirmLabel: tr('Salvar'),
      initialValue: p.name,
      maxLength: 120,
      dialogTheme: desktopSolidDialogTheme(context),
      backgroundColor: DesktopTokens.dialogSurface(context),
      shape: DesktopTokens.dialogShape(context),
    );
    if (nextName == null || !mounted) return;
    final clean = nextName.replaceAll(RegExp(r'[\x1f\x1e\r\n]'), ' ').trim();
    if (clean.isEmpty || clean == p.name) return;

    try {
      final ok = await renameDesktopPlaylistSafely(p.id, clean);
      if (!ok) return;
      playlistsVersion.value++;
      profileVersion.value++;
      scheduleSync();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(tr('Salvo'))),
        );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(tr('Não deu certo'))),
        );
      }
    }
  }

  Future<void> _deletePlaylist(PlaylistInfo p) async {
    tick();
    final ok = await showPolyConfirmDialog(
      context,
      title: tr('Excluir a playlist?'),
      message: tr('A playlist «{name}» será excluída sem possibilidade de recuperação.')
          .replaceAll('{name}', p.name),
      yesLabel: tr('Excluir'),
      isDanger: true,
    );
    if (!ok || !mounted) return;
    try {
      await deletePlaylist(id: p.id);
      unawaited(OfflineManager.instance.removePlaylistAutoDownloadId(p.id));
      if (!_isWidgetTest) {
        await TileOrder.instance.removeTile(p.id);
      }
      if (_nav.tab == DesktopNavTab.library && _nav.activePlaylistId == p.id) {
        _nav.selectTab(DesktopNavTab.library);
      }
      playlistsVersion.value++;
      profileVersion.value++;
      scheduleSync();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(tr('Não deu certo'))),
        );
      }
    }
  }

  bool _handleHardwareKey(KeyEvent event) {
    if (!mounted ||
        event is! KeyDownEvent ||
        event.logicalKey != LogicalKeyboardKey.escape) {
      return false;
    }
    final nav = Navigator.maybeOf(context);
    if (nav != null && nav.canPop()) {
      return false;
    }
    if (ModalRoute.of(context)?.isCurrent != true) {
      return false;
    }
    if (_searchOverlay.value.show) {
      _hideSuggestions();
      _searchFocus.unfocus();
      return true;
    }
    if (_searchFocus.hasFocus) {
      _searchFocus.unfocus();
      _shellFocus.requestFocus();
      return true;
    }
    if (_nav.fullscreenPlayer ||
        _nav.tab == DesktopNavTab.player ||
        _nav.tab == DesktopNavTab.userProfile ||
        _nav.tab == DesktopNavTab.artist ||
        _nav.tab == DesktopNavTab.sharedPlaylist ||
        _nav.tab == DesktopNavTab.album ||
        _nav.tab == DesktopNavTab.collection) {
      tick();
      _nav.goBack();
      return true;
    }
    return false;
  }

  void _goBack() {
    if (!_nav.canGoBack) return;
    tick();
    _hideSuggestions();
    _nav.goBack();
  }

  void _goForward() {
    if (!_nav.canGoForward) return;
    tick();
    _hideSuggestions();
    _nav.goForward();
  }

  KeyEventResult _handleGlobalKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    WinPlatformService.instance.markUserActivity();
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape &&
        event is KeyDownEvent &&
        Navigator.of(context).canPop()) {
      unawaited(Navigator.of(context).maybePop());
      return KeyEventResult.handled;
    }
    if (ModalRoute.of(context)?.isCurrent != true) {
      return KeyEventResult.ignored;
    }

    final primaryFocus = FocusManager.instance.primaryFocus;
    final inEditable = primaryFocus?.context?.widget is EditableText ||
        primaryFocus?.context?.findAncestorWidgetOfExactType<EditableText>() !=
            null;

    if (key == LogicalKeyboardKey.escape) {
      if (event is KeyRepeatEvent) return KeyEventResult.ignored;
      if (_searchOverlay.value.show) {
        _hideSuggestions();
        return KeyEventResult.handled;
      }
      if (_nav.fullscreenPlayer ||
          _nav.tab == DesktopNavTab.player ||
          _nav.tab == DesktopNavTab.userProfile ||
          _nav.tab == DesktopNavTab.artist ||
          _nav.tab == DesktopNavTab.sharedPlaylist ||
          _nav.tab == DesktopNavTab.album ||
          _nav.tab == DesktopNavTab.collection) {
        _nav.goBack();
        return KeyEventResult.handled;
      }
      if (_searchCtrl.text.isNotEmpty || _nav.searchQuery.isNotEmpty) {
        _clearSearch();
        return KeyEventResult.handled;
      }
      if (_searchFocus.hasFocus) {
        _searchFocus.unfocus();
        _shellFocus.requestFocus();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

    final hw = HardwareKeyboard.instance;
    final matched = DesktopLocalHotkeys.instance.matchEvent(
      event,
      ctrl: hw.isControlPressed,
      alt: hw.isAltPressed,
      shift: hw.isShiftPressed,
      meta: hw.isMetaPressed,
      inEditable: inEditable,
    );
    if (matched != null) {
      return _executeLocalHotkey(matched, event);
    }

    final hasModifier =
        hw.isControlPressed || hw.isMetaPressed || hw.isAltPressed;
    if (inEditable || hasModifier) {
      return KeyEventResult.ignored;
    }

    if (key == LogicalKeyboardKey.slash &&
        !hw.isShiftPressed &&
        event is KeyDownEvent) {
      if (_nav.tab != DesktopNavTab.search) {
        _selectTab(DesktopNavTab.search);
      } else {
        _searchFocus.requestFocus();
      }
      return KeyEventResult.handled;
    }

    return KeyEventResult.ignored;
  }

  KeyEventResult _executeLocalHotkey(
    LocalHotkeyAction action,
    KeyEvent event,
  ) {
    final isRepeat = event is KeyRepeatEvent;
    switch (action) {
      case LocalHotkeyAction.quickSearch:
        if (isRepeat) return KeyEventResult.ignored;
        if (_nav.tab != DesktopNavTab.search) {
          _selectTab(DesktopNavTab.search);
        } else {
          _searchFocus.requestFocus();
        }
        return KeyEventResult.handled;
      case LocalHotkeyAction.toggleSidebar:
        if (isRepeat) return KeyEventResult.ignored;
        tick();
        _nav.toggleNavHidden();
        return KeyEventResult.handled;
      case LocalHotkeyAction.playPause:
        if (isRepeat) return KeyEventResult.ignored;
        final a = _safeAudio;
        if (a == null) return KeyEventResult.ignored;
        try {
          if (a.player.playing) {
            unawaited(a.pause().catchError((_) {}));
          } else {
            unawaited(a.play().catchError((_) {}));
          }
        } catch (_) {}
        return KeyEventResult.handled;
      case LocalHotkeyAction.prevTrack:
        if (isRepeat) return KeyEventResult.ignored;
        final a = _safeAudio;
        if (a == null) return KeyEventResult.ignored;
        try {
          unawaited(a.skipToPrevious().catchError((_) {}));
        } catch (_) {}
        return KeyEventResult.handled;
      case LocalHotkeyAction.nextTrack:
        if (isRepeat) return KeyEventResult.ignored;
        final a = _safeAudio;
        if (a == null) return KeyEventResult.ignored;
        try {
          unawaited(a.skipToNext().catchError((_) {}));
        } catch (_) {}
        return KeyEventResult.handled;
      case LocalHotkeyAction.seekBack:
      case LocalHotkeyAction.seekForward:
        final a = _safeAudio;
        if (a == null) return KeyEventResult.ignored;
        try {
          final pos = a.player.position;
          final cur = a.current;
          final dur = a.player.duration ??
              (cur != null && cur.durationSec > 0
                  ? Duration(milliseconds: (cur.durationSec * 1000).round())
                  : null);
          final delta = Duration(
            seconds: action == LocalHotkeyAction.seekForward ? 5 : -5,
          );
          var next = pos + delta;
          if (next < Duration.zero) next = Duration.zero;
          if (dur != null && next > dur) next = dur;
          if (action == LocalHotkeyAction.seekBack) {
            DesktopPlayerBarBus.notifyRewind();
          }
          unawaited(a.seek(next).catchError((_) {}));
        } catch (_) {}
        return KeyEventResult.handled;
      case LocalHotkeyAction.volumeUp:
      case LocalHotkeyAction.volumeDown:
        final a = _safeAudio;
        if (a == null) return KeyEventResult.ignored;
        try {
          final curVol = a.masterVolume.value;
          final delta = action == LocalHotkeyAction.volumeUp ? 0.05 : -0.05;
          final nextVol = (curVol + delta).clamp(0.0, 1.0);
          unawaited(a.setMasterVolume(nextVol).catchError((_) {}));
        } catch (_) {}
        return KeyEventResult.handled;
      case LocalHotkeyAction.mute:
        if (isRepeat) return KeyEventResult.ignored;
        final a = _safeAudio;
        if (a == null) return KeyEventResult.ignored;
        try {
          unawaited(a.toggleMute().catchError((_) {}));
        } catch (_) {}
        return KeyEventResult.handled;
      case LocalHotkeyAction.likeTrack:
        if (isRepeat) return KeyEventResult.ignored;
        unawaited(_toggleLikeCurrentTrack());
        return KeyEventResult.handled;
    }
  }

  Future<void> _toggleLikeCurrentTrack() async {
    final a = _safeAudio;
    final cur = a?.current;
    if (cur == null) return;
    await _toggleQuickTrackLike(cur);
  }

  Future<bool> _handleNativeMediaAction(String action) async {
    final a = _safeAudio;
    if (a == null) return false;
    try {
      switch (action) {
        case 'playPause':
          if (a.player.playing) {
            await a.pause();
          } else {
            await a.play();
          }
          return true;
        case 'play':
          await a.play();
          return true;
        case 'pause':
          await a.pause();
          return true;
        case 'next':
        case 'nextTrack':
          await a.skipToNext();
          return true;
        case 'previous':
        case 'prevTrack':
          await a.skipToPrevious();
          return true;
        case 'stop':
          await a.stop();
          return true;
        case 'volumeUp':
          final nextUp = (a.masterVolume.value + 0.05).clamp(0.0, 1.0);
          await a.setMasterVolume(nextUp);
          return true;
        case 'volumeDown':
          final nextDown = (a.masterVolume.value - 0.05).clamp(0.0, 1.0);
          await a.setMasterVolume(nextDown);
          return true;
        case 'mute':
          await a.toggleMute();
          return true;
        case 'likeTrack':
          await _toggleLikeCurrentTrack();
          return true;
      }
    } catch (_) {}
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final outerSize = MediaQuery.sizeOf(context);
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (e) {
        DesktopTrackMenuAnchor.lastPointer = e.position;
        if (e.buttons & kBackMouseButton != 0) _goBack();
        if (e.buttons & kForwardMouseButton != 0) _goForward();
      },
      child: DesktopNavScope(
      nav: _nav,
      child: ValueListenableBuilder<String>(
        valueListenable: appLang,
        builder: (context, _, _) => ValueListenableBuilder<String>(
          valueListenable: themePreset,
          builder: (context, _, _) => ValueListenableBuilder<AppGradient>(
          valueListenable: appGradient,
          builder: (context, grad, _) => ValueListenableBuilder<double>(
            valueListenable: desktopUiZoom,
            builder: (context, zoom, _) {
              final lava = isLavaGlassPreset();
              final flow = isFlowSurfacePreset();
              final glass = DesktopTokens.isGlass(grad);
              final uiScale = DesktopTokens.computeUiScale(outerSize, zoom);
              final hasSize = outerSize.width > 0 && outerSize.height > 0;
              final applyScale = hasSize && (uiScale - 1.0).abs() > 0.001;
              final logicalSize = applyScale
                  ? Size(
                      outerSize.width / uiScale,
                      outerSize.height / uiScale,
                    )
                  : outerSize;
              _logicalWidth = logicalSize.width;
              // The window's buttons are outside the scaled part.
              final strip = DesktopTokens.topRowHeight / uiScale;

              Widget shell = ScrollConfiguration(
                behavior: ScrollConfiguration.of(context).copyWith(
                  scrollbars: false,
                ),
                child: Focus(
                  focusNode: _shellFocus,
                  autofocus: true,
                  onKeyEvent: _handleGlobalKey,
                  child: Scaffold(
                    backgroundColor: lava
                        ? LavaGlassPalette.obsidianVoid
                        : (flow
                            ? Theme.of(context).colorScheme.surface
                            : DesktopTokens.shellBackground(
                                context,
                                glass: glass,
                              )),
                    body: ValueListenableBuilder<String?>(
                      valueListenable: _ambientArt,
                      builder: (context, artUrl, shellChild) => lava
                          ? ColoredBox(
                              color: LavaGlassPalette.obsidianVoid,
                              child: shellChild!,
                            )
                          : (flow
                              ? ColoredBox(
                                  color: Theme.of(context).colorScheme.surface,
                                  child: shellChild!,
                                )
                              : DesktopShellBackdrop(
                                  artworkUrl: artUrl,
                                  child: shellChild!,
                                )),
                      child: Stack(
                        clipBehavior: Clip.none,
                        children: [
                          Padding(
                            padding: const EdgeInsets.all(DesktopTokens.shellPadding),
                            child: Column(
                              children: [
                            Expanded(
                              child: Stack(
                                key: _panesStackKey,
                                children: [
                                  if (lava)
                                    Positioned.fill(
                                      child: IgnorePointer(
                                        child: _NavSelector<bool>(
                                          nav: _nav,
                                          selector: (n) =>
                                              n.tab == DesktopNavTab.home,
                                          builder: (context, isHome, _) =>
                                              DesktopCrossPaneLavaBackdrop(
                                            isHomeTab: isHome,
                                          ),
                                        ),
                                      ),
                                    ),
                                  Row(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                  RepaintBoundary(
                                    child: _navPane(
                                      glass: glass,
                                      lava: lava,
                                      child: _buildRail(strip: strip),
                                    ),
                                  ),
                                  _NavSelector<(bool, double)>(
                                    nav: _nav,
                                    selector: (_) {
                                      final l = _paneLayout();
                                      return (l.navShown, l.navShown ? l.navWidth : _nav.navWidth);
                                    },
                                    child: RepaintBoundary(
                                      child: _navPane(
                                        glass: glass,
                                        lava: lava,
                                        child: _buildLibraryColumn(strip: strip),
                                      ),
                                    ),
                                    builder: (context, state, library) {
                                      final (shown, navWidth) = state;
                                      return DesktopCollapsibleSidePane(
                                        open: shown,
                                        width: navWidth -
                                            DesktopTokens.railWidth +
                                            DesktopTokens.shellGap,
                                        fromLeft: true,
                                        dragging: _draggingNav,
                                        child: Row(
                                          crossAxisAlignment: CrossAxisAlignment.stretch,
                                          children: [
                                            Expanded(child: library!),
                                            _DesktopColumnResizer(
                                              key: const ValueKey('desktop_nav_resizer'),
                                              width: DesktopTokens.shellGap,
                                              onDragStart: () {
                                                _dragNavWidth = navWidth;
                                                if (mounted && !_draggingNav) {
                                                  setState(() => _draggingNav = true);
                                                }
                                              },
                                              onDragDelta: (dx) {
                                                _dragNavWidth = (_dragNavWidth + dx)
                                                    .clamp(
                                                      DesktopTokens.navMinWidth,
                                                      _paneLayout().maxNavWidth,
                                                    )
                                                    .toDouble();
                                                _nav.setNavWidth(_dragNavWidth);
                                              },
                                              onDragEnd: () {
                                                if (mounted && _draggingNav) {
                                                  setState(() => _draggingNav = false);
                                                }
                                                _nav.setNavWidth(_dragNavWidth, persist: true);
                                              },
                                              onDoubleTap: () {
                                                tick();
                                                _nav.resetNavWidth();
                                              },
                                            ),
                                          ],
                                        ),
                                      );
                                    },
                                  ),
                                  Expanded(
                                    child: Stack(
                                      clipBehavior: Clip.none,
                                      children: [
                                        Positioned.fill(
                                          child: RepaintBoundary(
                                            child: _buildMainPane(
                                              context,
                                              glass: glass,
                                              lava: lava,
                                              strip: strip,
                                            ),
                                          ),
                                        ),
                                        Positioned(
                                          left: DesktopTokens.barMargin,
                                          right: DesktopTokens.barMargin,
                                          bottom: DesktopTokens.barMargin -
                                              DesktopPlayerBar
                                                  .defaultBottomHeadroom,
                                          child: _buildPlayerBar(),
                                        ),
                                      ],
                                    ),
                                  ),
                                  _NavSelector<(bool, double)>(
                                    nav: _nav,
                                    selector: (_) => (_sideOpen, _paneLayout().sideWidth),
                                    child: RepaintBoundary(
                                      child: lava
                                          ? LavaGlassPane(
                                              borderRadius:
                                                  DesktopTokens.panelRadius,
                                              isCenterStage: false,
                                              child: Material(
                                                type: MaterialType.transparency,
                                                child: DesktopSidePanel(
                                                  nav: _nav,
                                                  topStrip: strip,
                                                ),
                                              ),
                                            )
                                          : DecoratedBox(
                                              decoration:
                                                  DesktopTokens.panelDecoration(
                                                context,
                                                color:
                                                    DesktopTokens.sideSurface(
                                                  context,
                                                  glass: glass,
                                                ),
                                                glass: glass,
                                              ),
                                              child: ClipRect(
                                                child: Material(
                                                  type:
                                                      MaterialType.transparency,
                                                  child: DesktopSidePanel(
                                                    nav: _nav,
                                                    topStrip: strip,
                                                  ),
                                                ),
                                              ),
                                            ),
                                    ),
                                    builder: (context, state, sideChild) {
                                      final (showSide, effectiveSideW) = state;
                                      return DesktopCollapsibleSidePane(
                                        open: showSide,
                                        width: effectiveSideW +
                                            DesktopTokens.shellGap,
                                        fromLeft: false,
                                        dragging: _draggingSide,
                                        child: Row(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.stretch,
                                          children: [
                                            _DesktopColumnResizer(
                                              key: const ValueKey(
                                                'desktop_side_resizer',
                                              ),
                                              width: DesktopTokens.shellGap,
                                              onDragStart: () {
                                                _dragSideWidth = effectiveSideW;
                                                if (mounted && !_draggingSide) {
                                                  setState(
                                                    () => _draggingSide = true,
                                                  );
                                                }
                                              },
                                              onDragDelta: (dx) {
                                                _dragSideWidth =
                                                    (_dragSideWidth - dx)
                                                        .clamp(
                                                          DesktopTokens
                                                              .sideMinWidth,
                                                          _paneLayout()
                                                              .maxSideWidth,
                                                        )
                                                        .toDouble();
                                                _nav.setSideWidth(
                                                  _dragSideWidth,
                                                );
                                              },
                                              onDragEnd: () {
                                                if (mounted && _draggingSide) {
                                                  setState(
                                                    () => _draggingSide = false,
                                                  );
                                                }
                                                _nav.setSideWidth(
                                                  _dragSideWidth,
                                                  persist: true,
                                                );
                                              },
                                              onDoubleTap: () {
                                                tick();
                                                _nav.resetSideWidth();
                                              },
                                            ),
                                            Expanded(child: sideChild!),
                                          ],
                                        ),
                                      );
                                    },
                                  ),
                                ],
                              ),
                                  Positioned.fill(
                                    child: IgnorePointer(
                                      child: _NavSelector<bool>(
                                        nav: _nav,
                                        selector: (n) =>
                                            n.tab == DesktopNavTab.home,
                                        builder: (context, isHome, _) =>
                                            DesktopCrossPaneSilkWaveOverlay(
                                          isHomeTab: isHome,
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                          const Positioned.fill(child: SnowOverlay()),
                          const Positioned(right: 24, bottom: 24, child: UpdateToast()),
                        ],
                      ),
                    ),
                  ),
                ),
              );

              if (applyScale) {
                final innerShell = shell;
                shell = SizedBox.expand(
                  child: FittedBox(
                    fit: BoxFit.fill,
                    alignment: Alignment.topLeft,
                    child: SizedBox(
                      width: logicalSize.width,
                      height: logicalSize.height,
                      child: Builder(
                        builder: (ctx) {
                          final mq = MediaQuery.of(ctx);
                          return MediaQuery(
                            data: mq.copyWith(
                              size: logicalSize,
                              devicePixelRatio: mq.devicePixelRatio * uiScale,
                              padding: mq.padding / uiScale,
                              viewPadding: mq.viewPadding / uiScale,
                              viewInsets: mq.viewInsets / uiScale,
                            ),
                            child: innerShell,
                          );
                        },
                      ),
                    ),
                  ),
                );
              }

              final winSvc = WinPlatformService.instance;
              return ListenableBuilder(
                listenable: Listenable.merge([
                  winSvc.hiddenToTray,
                  winSvc.windowMinimized,
                  winSvc.windowFocused,
                  winSvc.userIdle,
                  animPausePolicy,
                ]),
                builder: (context, _) {
                  final windowVisible = winSvc.isWindowVisible;
                  final enableTickers =
                      animPausePolicy.value == AnimPausePolicy.never
                          ? true
                          : windowVisible;
                  return Listener(
                    behavior: HitTestBehavior.translucent,
                    onPointerDown: (_) {
                      if (winSvc.hiddenToTray.value) {
                        winSvc.hiddenToTray.value = false;
                      }
                      if (winSvc.windowMinimized.value) {
                        winSvc.windowMinimized.value = false;
                      }
                      if (!winSvc.windowFocused.value) {
                        winSvc.windowFocused.value = true;
                      }
                      winSvc.markUserActivity();
                    },
                    onPointerMove: (_) {
                      if (winSvc.hiddenToTray.value) {
                        winSvc.hiddenToTray.value = false;
                      }
                      if (winSvc.windowMinimized.value) {
                        winSvc.windowMinimized.value = false;
                      }
                      winSvc.markUserActivity();
                    },
                    onPointerHover: (_) {
                      if (winSvc.hiddenToTray.value) {
                        winSvc.hiddenToTray.value = false;
                      }
                      if (winSvc.windowMinimized.value) {
                        winSvc.windowMinimized.value = false;
                      }
                      winSvc.markUserActivity();
                    },
                    onPointerSignal: (_) => winSvc.markUserActivity(),
                    child: TickerMode(
                      enabled: enableTickers,
                      child: DesktopSmoothScrollWrapper(
                        child: DesktopWindowFrame(
                          stripHeight: DesktopTokens.topRowHeight,
                          dragStrip: false,
                          child: shell,
                        ),
                      ),
                    ),
                  );
                },
              );
            },
          ),
        ),
        ),
      ),
    ),
    );
  }

  /// Background of the icons and of the library beside them.
  Widget _navPane({required bool glass, required bool lava, required Widget child}) {
    final body = Material(type: MaterialType.transparency, child: child);
    if (lava) {
      return LavaGlassPane(
        borderRadius: DesktopTokens.panelRadius,
        isCenterStage: false,
        child: body,
      );
    }
    return DecoratedBox(
      decoration: DesktopTokens.panelDecoration(
        context,
        color: DesktopTokens.navSurface(context, glass: glass),
        glass: glass,
      ),
      child: ClipRect(child: body),
    );
  }

  /// The column of icons that opens the app's pages.
  Widget _buildRail({required double strip}) {
    final cs = Theme.of(context).colorScheme;

    Widget button(
      PolyIconKind icon,
      String label, {
      DesktopNavTab? tab,
      VoidCallback? onTap,
      Widget? badge,
    }) {
      final active = tab != null && _nav.tab == tab;
      return Tooltip(
        message: label,
        child: InkWell(
          key: tab == null ? null : _navKeys[tab],
          borderRadius: BorderRadius.circular(10),
          splashFactory: NoSplash.splashFactory,
          highlightColor: Colors.transparent,
          hoverColor: active ? Colors.transparent : cs.onSurface.withValues(alpha: 0.07),
          onTap: onTap ?? () => _selectTab(tab!),
          child: SizedBox.square(
            dimension: 40,
            child: Stack(
              alignment: Alignment.center,
              children: [
                PolyMinimalIcon(
                  icon,
                  size: 18.5,
                  color: active ? cs.onPrimary : cs.onSurface.withValues(alpha: 0.86),
                  active: active,
                ),
                if (badge != null) Positioned(top: 7, right: 7, child: badge),
              ],
            ),
          ),
        ),
      );
    }

    Widget divider() => Padding(
          padding: const EdgeInsets.symmetric(vertical: 7),
          child: Container(width: 24, height: 1, color: cs.onSurface.withValues(alpha: 0.12)),
        );

    return DecoratedBox(
      position: DecorationPosition.foreground,
      decoration: BoxDecoration(
        border: Border(right: BorderSide(color: cs.onSurface.withValues(alpha: 0.085))),
      ),
      child: SizedBox(
        width: DesktopTokens.railWidth,
        child: Padding(
          padding: EdgeInsets.only(top: math.max(0, (strip - 40) / 2), bottom: 12),
          child: Column(
            children: [
              Expanded(
                child: SingleChildScrollView(
                  child: _NavSelector<DesktopNavTab>(
                    nav: _nav,
                    selector: (n) => n.tab,
                    builder: (context, tab, _) => DesktopNavGlider(
                      activeKey: _navKeys[tab],
                      borderRadius: 10,
                      color: cs.primary,
                      child: SizedBox(
                        width: DesktopTokens.railWidth,
                        child: Column(
                          children: [
                            button(PolyIconKind.search, tr('Busca'), tab: DesktopNavTab.search),
                            divider(),
                            button(PolyIconKind.home, tr('Início'), tab: DesktopNavTab.home),
                            button(PolyIconKind.library, tr('Biblioteca'),
                                tab: DesktopNavTab.library),
                            button(PolyIconKind.week, tr('Minha semana'), tab: DesktopNavTab.week),
                            ListenableBuilder(
                              listenable: Listenable.merge([
                                Together.instance.room,
                                Together.instance.unreadChat,
                              ]),
                              builder: (context, _) {
                                final unread = Together.instance.unreadChat.value > 0;
                                return button(
                                  PolyIconKind.together,
                                  tr('Ouvir junto'),
                                  tab: DesktopNavTab.together,
                                  onTap: () {
                                    tick();
                                    unawaited(showDesktopTogetherDialog(context));
                                  },
                                  badge: !unread && Together.instance.room.value == null
                                      ? null
                                      : Container(
                                          width: 8,
                                          height: 8,
                                          decoration: BoxDecoration(
                                            color: unread ? cs.error : cs.primary,
                                            shape: BoxShape.circle,
                                          ),
                                        ),
                                );
                              },
                            ),
                            divider(),
                            button(PolyIconKind.history, tr('Histórico'),
                                tab: DesktopNavTab.history),
                            button(PolyIconKind.heart, tr('Curtidas'),
                                tab: DesktopNavTab.favorites),
                            button(PolyIconKind.profile, tr('Perfil'), tab: DesktopNavTab.profile),
                            divider(),
                            button(
                              PolyIconKind.feedback,
                              tr('Feedback'),
                              onTap: () {
                                tick();
                                unawaited(showDesktopFeedbackDialog(context));
                              },
                            ),
                            button(PolyIconKind.settings, tr('Configurações'),
                                tab: DesktopNavTab.settings),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              ValueListenableBuilder<Account?>(
                valueListenable: Api.instance.account,
                builder: (context, acc, _) => Tooltip(
                  message: acc?.title ?? tr('Conta'),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(12),
                    onTap: () => _selectTab(DesktopNavTab.account),
                    child: Padding(
                      padding: const EdgeInsets.all(4),
                      child: AccountAvatar(account: acc, radius: 16),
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

  /// Pinned and recent items and every playlist.
  Widget _buildLibraryColumn({required double strip}) {
    final cs = Theme.of(context).colorScheme;
    final faint = cs.onSurfaceVariant.withValues(alpha: 0.78);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: strip,
          child: Stack(
            children: [
              const Positioned.fill(child: DesktopWindowDragArea()),
              Positioned.fill(
                left: 14,
                right: 8,
                child: Row(
                  children: [
                    Expanded(
                      child: IgnorePointer(
                        child: Text(
                          tr('Biblioteca'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                            letterSpacing: -0.2,
                            color: cs.onSurface,
                          ),
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: tr('Nova playlist'),
                      onPressed: _showCreatePlaylistDialog,
                      constraints: const BoxConstraints.tightFor(width: 34, height: 34),
                      padding: EdgeInsets.zero,
                      icon: PolyMinimalIcon(PolyIconKind.plus, size: 18, color: cs.onSurface),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(10, 2, 10, 6),
          child: ListenableBuilder(
            listenable: _shelfSearch,
            builder: (context, _) => TextField(
              controller: _shelfSearch,
              style: TextStyle(fontSize: 13, color: cs.onSurface),
              textAlignVertical: TextAlignVertical.center,
              decoration: InputDecoration(
                isDense: true,
                filled: true,
                fillColor: cs.onSurface.withValues(alpha: 0.06),
                hintText: tr('Buscar playlists'),
                hintStyle: TextStyle(fontSize: 13, color: faint),
                contentPadding: const EdgeInsets.symmetric(vertical: 8),
                prefixIcon: Center(
                  widthFactor: 1,
                  heightFactor: 1,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    child: PolyMinimalIcon(PolyIconKind.search, size: 14, color: faint),
                  ),
                ),
                prefixIconConstraints: const BoxConstraints(minHeight: 32),
                suffixIconConstraints: const BoxConstraints(minHeight: 32),
                suffixIcon: _shelfSearch.text.isEmpty
                    ? null
                    : IconButton(
                        tooltip: tr('Limpar'),
                        onPressed: _shelfSearch.clear,
                        constraints: const BoxConstraints.tightFor(width: 30, height: 30),
                        padding: EdgeInsets.zero,
                        icon: Icon(Icons.close_rounded, size: 16, color: faint),
                      ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(9),
                  borderSide: BorderSide.none,
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(9),
                  borderSide: BorderSide.none,
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(9),
                  borderSide: BorderSide(color: cs.primary.withValues(alpha: 0.7)),
                ),
              ),
            ),
          ),
        ),
        Expanded(
          child: StreamBuilder<MediaItem?>(
            stream: _safeAudio?.mediaItem,
            builder: (context, _) => ListenableBuilder(
              listenable: _shelfListenable,
              builder: (context, _) => ListView(
                key: const ValueKey('desktop_library_list'),
                padding: const EdgeInsets.fromLTRB(6, 0, 6, 16),
                children: _shelfRows(faint),
              ),
            ),
          ),
        ),
      ],
    );
  }

  List<Widget> _shelfRows(Color faint) {
    final spotify = [
      if (spotifyActive.value)
        for (final i in spotifyLibrary.value ?? const <SpotifyItem>[])
          ShelfItem.catalog(spotifySummary(i)),
    ];
    final own = [for (final p in _playlists) ShelfItem.playlist(p.id, p.name)];
    final pinned = pinnedShelf.value;
    final query = _shelfSearch.text.trim();

    Widget note(String text) => Padding(
          padding: const EdgeInsets.all(8),
          child: Text(text, style: TextStyle(fontSize: 12.5, height: 1.35, color: faint)),
        );

    if (query.isNotEmpty) {
      final found = {...own, ...spotify, ...pinned.where((i) => i.isPlaylist)}
          .where((i) => shelfMatches(i.title, query));
      final rows = [for (final i in found) ?_shelfRow(i)];
      return rows.isEmpty ? [note(tr('Nenhuma playlist encontrada'))] : rows;
    }

    List<Widget> section(String title, Iterable<ShelfItem> items, {int? limit, Widget? extra}) {
      final closed = closedShelves.value.contains(title);
      final rows = [for (final i in items) ?_shelfRow(i)];
      if (rows.isEmpty && extra == null) return const [];
      return [
        Semantics(
          button: true,
          expanded: !closed,
          child: InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: () {
              tick();
              toggleShelfClosed(title);
            },
            child: SizedBox(
              height: 32,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        tr(title),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: faint),
                      ),
                    ),
                    PolyMinimalIcon(
                      closed ? PolyIconKind.chevronRight : PolyIconKind.chevronDown,
                      size: 13,
                      color: faint,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        if (!closed) ...[...rows.take(limit ?? rows.length), ?extra],
        const SizedBox(height: 6),
      ];
    }

    return [
      ...section('Fixadas', pinned),
      ...section('Recentes', recentShelf.value.where((i) => !pinned.contains(i)), limit: 5),
      ...section(
        'Playlists do Spotify',
        spotify,
        extra: spotifyActive.value && spotifyLibraryFailed.value
            ? Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () => unawaited(loadSpotifyLibrary()),
                  icon: const Icon(Icons.refresh_rounded, size: 16),
                  label: Text(tr('Carregar playlists de novo')),
                ),
              )
            : null,
      ),
      ...section(
        'Playlists',
        own,
        extra: own.isEmpty ? note(tr('Crie a primeira com o botão +')) : null,
      ),
    ];
  }

  /// Null for what can't be opened now: a deleted playlist, Spotify turned off.
  Widget? _shelfRow(ShelfItem item) {
    final own = item.kind == ShelfKind.playlist
        ? _playlists.where((p) => p.id == item.id).firstOrNull
        : null;
    if (item.kind == ShelfKind.playlist && own == null) return null;
    if (item.source == 'spotify' && !spotifyActive.value) return null;
    final catalog = item.catalog;
    final kind = switch (item.kind) {
      ShelfKind.artist => tr('Artista'),
      _ when item.isPlaylist => tr('Playlist'),
      _ => tr('Álbum'),
    };
    return _ShelfRow(
      name: own?.name ?? item.title,
      subtitle: item.by.isEmpty ? kind : '$kind · ${item.by}',
      artwork: own == null
          ? item.artwork
          : TileOrder.instance.playlistCover(own.id) ??
              own.tracks.where((t) => t.artwork?.isNotEmpty ?? false).firstOrNull?.artwork,
      icon: item.id == 'spotify:playlist:collection'
          ? Icons.favorite_rounded
          : switch (item.kind) {
              ShelfKind.artist => Icons.person_rounded,
              _ when item.isPlaylist => Icons.queue_music_rounded,
              _ => Icons.album_rounded,
            },
      round: item.kind == ShelfKind.artist,
      active: switch (item.kind) {
        ShelfKind.playlist =>
          _nav.tab == DesktopNavTab.library && _nav.activePlaylistId == item.id,
        ShelfKind.album => _nav.tab == DesktopNavTab.album &&
            (catalog != null
                ? _nav.activeCatalogAlbum?.id == item.id
                : _nav.activeCatalogAlbum == null &&
                    item.id == 'of:${_nav.activeAlbumSeed?.source}:${_nav.activeAlbumSeed?.id}'),
        ShelfKind.artist => _nav.tab == DesktopNavTab.artist && _nav.activeArtistName == item.title,
      },
      playing: _isQueue(
        own?.tracks ?? (catalog == null ? null : peekCachedCatalogAlbum(catalog)?.tracks),
      ),
      pinned: pinnedShelf.value.contains(item),
      onTap: () => _openShelfItem(item),
      onPin: () {
        tick();
        togglePinned(item);
      },
      onPlay: own != null
          ? () => unawaited(_playPlaylist(own))
          : (catalog != null && catalog.source == 'spotify'
              ? () => unawaited(_playSpotify(catalog))
              : null),
      onRename: own == null ? null : () => unawaited(_renamePlaylist(own)),
      onShare: own == null ? null : () => unawaited(sharePlaylist(context, own)),
      onDelete: own == null ? null : () => unawaited(_deletePlaylist(own)),
    );
  }

  /// Whether the queue is made of [tracks].
  bool _isQueue(List<Track>? tracks) {
    final a = _safeAudio;
    final now = a?.current;
    return now != null &&
        tracks != null &&
        a!.tracks.length == tracks.length &&
        tracks.any((t) => t.source == now.source && t.id == now.id);
  }

  void _openShelfItem(ShelfItem item) {
    if (item.kind == ShelfKind.playlist) return _openPlaylist(item.id);
    tick();
    _hideSuggestions();
    if (item.kind == ShelfKind.artist) {
      _nav.openArtistView(item.title, source: item.source);
    } else if (item.catalog case final album?) {
      _nav.openCatalogAlbumView(album);
    } else if (item.track case final track?) {
      _nav.openAlbumView(track);
    }
  }

  /// Adds the page just opened to the recent ones. An album opened from a song is
  /// added by its own page, which knows the album's name.
  void _noteOpenedPage() {
    switch (_nav.tab) {
      case DesktopNavTab.library:
        final p = _playlists.where((p) => p.id == _nav.activePlaylistId).firstOrNull;
        if (p != null) noteRecent(ShelfItem.playlist(p.id, p.name));
      case DesktopNavTab.album:
        final album = _nav.activeCatalogAlbum;
        if (album != null) noteRecent(ShelfItem.catalog(album));
      case DesktopNavTab.artist:
        final name = _nav.activeArtistName ?? '';
        final source = _nav.activeArtistSource;
        if (name.isEmpty) return;
        // The page asks for the same picture, so this makes no request of its own.
        unawaited(appleArtistArt(name).then(
          (art) => noteRecent(ShelfItem.artist(name, source, artwork: art?.hero)),
        ));
      default:
    }
  }

  Future<void> _playSpotify(ArtistAlbumSummary item) async {
    tick();
    final messenger = ScaffoldMessenger.of(context);
    try {
      final found = await spotifyOpen(kind: item.kind, id: item.catalogId);
      if (found.tracks.isNotEmpty) await _safeAudio?.playList(found.tracks, 0);
    } catch (e) {
      debugPrint('spotify play: $e');
      messenger.showSnackBar(
        SnackBar(content: Text(tr('Não foi possível abrir a playlist do Spotify'))),
      );
    }
  }

  static FlowPlasmaTarget _plasmaTargetForTab(
    DesktopNavTab tab, {
    bool profileHasBanner = false,
    bool accountHasBanner = false,
  }) =>
      switch (tab) {
        DesktopNavTab.home => FlowPlasmaTarget.home,
        DesktopNavTab.search => FlowPlasmaTarget.search,
        DesktopNavTab.library ||
        DesktopNavTab.favorites ||
        DesktopNavTab.sharedPlaylist ||
        DesktopNavTab.album ||
        DesktopNavTab.collection =>
          FlowPlasmaTarget.library,
        DesktopNavTab.profile || DesktopNavTab.userProfile =>
          profileHasBanner
              ? FlowPlasmaTarget.hidden
              : FlowPlasmaTarget.profile,
        DesktopNavTab.account =>
          accountHasBanner
              ? FlowPlasmaTarget.hidden
              : FlowPlasmaTarget.profile,
        DesktopNavTab.artist ||
        DesktopNavTab.week ||
        DesktopNavTab.player =>
          FlowPlasmaTarget.hidden,
        DesktopNavTab.settings => FlowPlasmaTarget.settings,
        _ => FlowPlasmaTarget.ambient,
      };

  /// The artist's picture goes up to the window's top edge.
  static bool _coversTitleStrip(DesktopNavController n) =>
      n.tab == DesktopNavTab.artist;

  static bool _hasSearchBar(DesktopNavTab tab) =>
      tab == DesktopNavTab.search ||
      tab == DesktopNavTab.library ||
      tab == DesktopNavTab.favorites ||
      tab == DesktopNavTab.history;

  static double _topBarHeight(DesktopNavTab tab, double strip) =>
      strip + (_hasSearchBar(tab) ? DesktopTokens.searchRowHeight : 6.0);

  Widget _buildPlayerBar() => _NavSelector<bool>(
        nav: _nav,
        selector: (n) => n.tab != DesktopNavTab.player && !n.fullscreenPlayer,
        child: Center(
          heightFactor: 1,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: DesktopTokens.barMaxWidth),
            child: DesktopPlayerBar(
              nav: _nav,
              topHeadroom: DesktopPlayerBar.defaultTopHeadroom,
              bottomHeadroom: DesktopPlayerBar.defaultBottomHeadroom,
              onOpenTogether: () => unawaited(showDesktopTogetherDialog(context)),
            ),
          ),
        ),
        builder: (context, show, bar) => show ? bar! : const SizedBox.shrink(),
      );

  Widget _buildMainPane(
    BuildContext context, {
    required bool glass,
    bool lava = false,
    required double strip,
  }) {
    final cs = Theme.of(context).colorScheme;
    final isLight = Theme.of(context).brightness == Brightness.light;
    final mainStack = Stack(
          children: [
              // Continuous GPU-morphing Flow Surface plasma shared across all tabs.
              // Smoothly glides, reshapes, and adapts intensity on every tab switch.
              if (!lava)
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  height: 396,
                  child: IgnorePointer(
                    child: ValueListenableBuilder<Account?>(
                      valueListenable: Api.instance.account,
                      builder: (context, acc, _) {
                        final accHasBanner = acc?.bannerUrl != null &&
                            acc!.bannerUrl!.trim().isNotEmpty;
                        return ValueListenableBuilder<bool>(
                          valueListenable: desktopProfileHasBanner,
                          builder: (context, hasProfileBanner, _) =>
                              ValueListenableBuilder<double>(
                            valueListenable: _scrollProgress,
                            builder: (context, scrollP, _) =>
                                _NavSelector<DesktopNavTab>(
                              nav: _nav,
                              selector: (n) => n.tab,
                              builder: (context, activeTab, _) =>
                                  FlowSurfaceCanvas(
                                mode: FlowSurfaceMode.halftoneWave,
                                isLight: isLight,
                                plasmaTarget: _plasmaTargetForTab(
                                  activeTab,
                                  profileHasBanner: hasProfileBanner,
                                  accountHasBanner: accHasBanner,
                                ).withScroll(scrollP),
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ),
              _NavSelector<(bool, double)>(
                nav: _nav,
                selector: (n) => (_coversTitleStrip(n), _topBarHeight(n.tab, strip)),
                builder: (context, state, view) => Positioned.fill(
                  top: state.$1 ? 0 : state.$2,
                  child: view!,
                ),
                child: Column(
                  children: [
                    const MaintenanceBanner(desktop: true),
                    Expanded(
                child: NotificationListener<ScrollNotification>(
                      onNotification: (n) {
                        if (n.depth == 0 && n.metrics.axis == Axis.vertical) {
                          final p = (n.metrics.pixels / 240.0).clamp(0.0, 1.0);
                          if ((p - _scrollProgress.value).abs() > 0.015 ||
                              (p == 0.0 && _scrollProgress.value != 0.0)) {
                            _scrollProgress.value = p;
                          }
                        }
                        return false;
                      },
                      child: _NavSelector<
                          (
                            DesktopNavTab,
                            String,
                            String,
                            String,
                            String,
                            String,
                            String,
                            Object?,
                          )>(
                        nav: _nav,
                        selector: (n) => (
                          n.tab,
                          n.activePlaylistId ?? '',
                          n.activeUserHandle ?? '',
                          n.activeArtistName ?? '',
                          n.activeArtistSource ?? '',
                          n.activeSharedCode ?? '',
                          n.activeAlbumSeed == null
                              ? (n.activeCatalogAlbum?.id ?? '')
                              : '${n.activeCatalogAlbum?.id ?? ''}|${n.activeAlbumSeed!.source}:${n.activeAlbumSeed!.id}',
                          n.activeCollection,
                        ),
                        builder: (context, routeKey, _) => DesktopViewTransition(
                          viewKey: routeKey,
                          orderIndex: _routeOrderIndex(),
                          child: _buildCenterView(context),
                        ),
                      ),
                    ),
                    ),
                  ],
                ),
              ),
              ListenableBuilder(
                listenable: _nav,
                builder: (context, _) => Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: RepaintBoundary(
                    child: Material(
                      type: MaterialType.transparency,
                      child: _buildTopBar(
                        context,
                        glass: glass,
                        lava: lava,
                        strip: strip,
                      ),
                    ),
                  ),
                ),
              ),
              Positioned(
                top: _topBarHeight(DesktopNavTab.search, strip) - 6,
                left: 0,
                right: 0,
                child: ListenableBuilder(
                  listenable: _suggestionsOverlayListenable,
                  builder: (context, _) {
                    final ov = _searchOverlay.value;
                    if (!ov.show ||
                        (ov.suggestions.isEmpty && ov.quickTracks.isEmpty)) {
                      return const SizedBox.shrink();
                    }
                    return Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 22),
                      child: TapRegion(
                        groupId: _searchTapGroup,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(
                            minWidth: 260,
                            maxHeight: 460,
                          ),
                          child: ValueListenableBuilder<Color?>(
                            valueListenable: DesktopTokens.activeBackdropColor,
                            builder: (context, _, _) => Material(
                              color: DesktopTokens.menuSurface(context),
                              surfaceTintColor: Colors.transparent,
                              elevation: 12,
                              shadowColor: Colors.black.withValues(alpha: 0.60),
                              shape: DesktopTokens.menuShape(context, radius: 20),
                              clipBehavior: Clip.antiAlias,
                              child: SingleChildScrollView(
                                padding: const EdgeInsets.all(6),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  crossAxisAlignment: CrossAxisAlignment.stretch,
                                  children: [
                                    for (final s in ov.suggestions)
                                      InkWell(
                                        borderRadius: BorderRadius.circular(12),
                                        onTap: () => _submitGlobalSearch(s),
                                        child: Padding(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 10,
                                            vertical: 7,
                                          ),
                                          child: Row(
                                            children: [
                                              Container(
                                                width: 34,
                                                height: 34,
                                                decoration: BoxDecoration(
                                                  color: cs.onSurface
                                                      .withValues(alpha: 0.08),
                                                  shape: BoxShape.circle,
                                                ),
                                                alignment: Alignment.center,
                                                child: Icon(
                                                  Icons.search_rounded,
                                                  size: 17,
                                                  color: cs.onSurfaceVariant,
                                                ),
                                              ),
                                              const SizedBox(width: 12),
                                              Expanded(
                                                child:
                                                    _buildHighlightedSuggestion(
                                                  context,
                                                  s,
                                                  _searchCtrl.text.trim(),
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                    if (ov.quickTracks.isNotEmpty) ...[
                                      if (ov.suggestions.isNotEmpty)
                                        Padding(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 10,
                                            vertical: 4,
                                          ),
                                          child: Divider(
                                            height: 1,
                                            thickness: 1,
                                            color: cs.outlineVariant.withValues(
                                              alpha: 0.20,
                                            ),
                                          ),
                                        ),
                                      for (final track in ov.quickTracks)
                                        _buildQuickTrackRow(
                                          context,
                                          track,
                                          ov.likedTrackKeys,
                                        ),
                                    ],
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          );
    if (lava) {
      return LavaGlassPane(
        borderRadius: DesktopTokens.panelRadius,
        isCenterStage: true,
        child: mainStack,
      );
    }
    return DecoratedBox(
      decoration: DesktopTokens.panelDecoration(
        context,
        color: DesktopTokens.mainSurface(context, glass: glass),
        glass: glass,
      ),
      child: ClipRect(child: mainStack),
    );
  }

  Widget _buildHighlightedSuggestion(
    BuildContext context,
    String text,
    String query,
  ) {
    final cs = Theme.of(context).colorScheme;
    final q = query.trim();
    final normalText = text.toLowerCase().replaceAll('ё', 'е');
    final normalQ = q.toLowerCase().replaceAll('ё', 'е');
    if (normalQ.isNotEmpty && normalText.startsWith(normalQ) && q.length <= text.length) {
      return Text.rich(
        TextSpan(
          children: [
            TextSpan(
              text: text.substring(0, q.length),
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
                color: cs.onSurface,
              ),
            ),
            TextSpan(
              text: text.substring(q.length),
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w400,
                color: cs.onSurfaceVariant,
              ),
            ),
          ],
        ),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      );
    }
    return Text(
      text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: 13.5,
        fontWeight: FontWeight.w500,
        color: cs.onSurface,
      ),
    );
  }

  bool _canLoadQuickArtUrl(String? url) {
    if (url == null || url.isEmpty || _isWidgetTest) return false;
    return url.startsWith('https://') ||
        url.startsWith('http://') ||
        url.startsWith('file://') ||
        url.startsWith('/avatars/');
  }

  static String _fmtQuickDuration(double sec) {
    if (!sec.isFinite || sec <= 0) return '';
    final total = sec.round();
    if (total <= 0) return '';
    return '${total ~/ 60}:${(total % 60).toString().padLeft(2, '0')}';
  }

  Widget _buildQuickTrackRow(
    BuildContext context,
    Track track,
    Set<String> likedTrackKeys,
  ) {
    final cs = Theme.of(context).colorScheme;
    final a = _safeAudio;
    final cur = a?.current;
    final isCurrent =
        cur != null && cur.source == track.source && cur.id == track.id;
    final isPlaying = isCurrent && (a?.player.playing ?? false);
    final durText = _fmtQuickDuration(track.durationSec);
    final liked = likedTrackKeys.contains('${track.source}:${track.id}');
    final hasArtist = track.artist.trim().isNotEmpty;

    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () => _playQuickTrack(track),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
        child: Row(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: SizedBox.square(
                dimension: 42,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (_canLoadQuickArtUrl(track.artwork))
                      artImage(track.artwork!, size: 42)
                    else
                      ColoredBox(
                        color: cs.surfaceContainerHigh,
                        child: Center(
                          child: Icon(
                            Icons.music_note_rounded,
                            size: 20,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      ),
                    if (isCurrent)
                      ColoredBox(
                        color: Colors.black.withValues(alpha: 0.42),
                        child: Center(
                          child: Icon(
                            isPlaying
                                ? Icons.pause_rounded
                                : Icons.play_arrow_rounded,
                            size: 20,
                            color: Colors.white,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    track.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                      color: isCurrent ? cs.primary : cs.onSurface,
                    ),
                  ),
                  const SizedBox(height: 1),
                  Row(
                    children: [
                      Text(
                        hasArtist ? '${tr('Faixa')} • ' : tr('Faixa'),
                        style: TextStyle(
                          fontSize: 12,
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                      if (hasArtist)
                        Flexible(
                          child: Text(
                            track.artist,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
            if (durText.isNotEmpty) ...[
              const SizedBox(width: 8),
              Text(
                durText,
                style: TextStyle(
                  fontSize: 11.5,
                  color: cs.onSurfaceVariant.withValues(alpha: 0.80),
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
            const SizedBox(width: 4),
            IconButton(
              tooltip: liked ? tr('Remover das curtidas') : tr('Curtir'),
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints.tightFor(width: 34, height: 34),
              onPressed: () => _toggleQuickTrackLike(track),
              icon: Icon(
                liked
                    ? Icons.check_circle_rounded
                    : Icons.add_circle_outline_rounded,
                size: 21,
                color: liked ? const Color(0xFF1ED760) : cs.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _searchPlaceholder() {
    if (_nav.tab == DesktopNavTab.library &&
        _nav.activePlaylistId == downloadsTileId) {
      return tr('Buscar nas faixas baixadas');
    }
    if (_nav.tab == DesktopNavTab.library && _nav.activePlaylistId != null) {
      return tr('Buscar na playlist…');
    }
    if (_nav.tab == DesktopNavTab.favorites) {
      return tr('Buscar nas curtidas…');
    }
    if (_nav.tab == DesktopNavTab.history) {
      return tr('Buscar no histórico…');
    }
    if (_nav.tab == DesktopNavTab.library) {
      return tr('Buscar na biblioteca…');
    }
    return tr('Faixa, artista ou link');
  }

  String? _searchContextBadge() {
    if (_nav.tab == DesktopNavTab.library &&
        _nav.activePlaylistId == downloadsTileId) {
      return tr('Baixados');
    }
    if (_nav.tab == DesktopNavTab.library && _nav.activePlaylistId != null) {
      return tr('Playlist');
    }
    if (_nav.tab == DesktopNavTab.favorites) {
      return tr('Curtidas');
    }
    if (_nav.tab == DesktopNavTab.history) {
      return tr('Histórico');
    }
    if (_nav.tab == DesktopNavTab.library) {
      return tr('Biblioteca');
    }
    return null;
  }

  bool get _sideOpen =>
      _nav.rightSideEnabled &&
      _nav.sideMode != DesktopSideMode.none &&
      (_nav.tab != DesktopNavTab.player || _nav.playerSideOpen);

  void _toggleLibrary() {
    tick();
    if (_paneLayout().navShown) return _nav.setNavHidden(true);
    _nav.setNavHidden(false);
    // No room for both: the panel on the right makes way.
    if (!_paneLayout().navShown && _sideOpen) {
      _nav.tab == DesktopNavTab.player
          ? _nav.togglePlayerSide()
          : _nav.setSideMode(DesktopSideMode.none);
    }
  }

  void _toggleSide(DesktopSideMode mode) {
    tick();
    if (_nav.tab != DesktopNavTab.player) {
      _nav.toggleSide(mode);
    } else if (_sideOpen && _nav.sideMode != mode) {
      _nav.setSideMode(mode);
    } else {
      _nav.togglePlayerSide(mode);
    }
  }

  Widget _buildTopBar(
    BuildContext context, {
    required bool glass,
    required bool lava,
    required double strip,
  }) {
    final navShown = _paneLayout().navShown;

    Widget button(
      PolyIconKind kind,
      String tooltip,
      VoidCallback? onPressed, {
      bool active = false,
      int badge = 0,
    }) =>
        _TopBarIconButton(
          tooltip: tooltip,
          icon: (fg) => PolyMinimalIcon(kind, size: 17, color: fg, active: active),
          active: active,
          badgeCount: badge,
          onPressed: onPressed,
        );

    Widget side(PolyIconKind kind, String tooltip, DesktopSideMode mode) => button(
          kind,
          tooltip,
          () => _toggleSide(mode),
          active: _sideOpen && _nav.sideMode == mode,
        );

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          height: strip,
          child: Stack(
            children: [
              const Positioned.fill(child: DesktopWindowDragArea()),
              Positioned.fill(
                child: AnimatedPadding(
                  duration: isAnimationsOff ? Duration.zero : const Duration(milliseconds: 210),
                  curve: Curves.easeOutCubic,
                  // Clear of the window's buttons unless the panel is under them.
                  padding: EdgeInsets.only(
                    left: 12,
                    right: _sideOpen
                        ? 12
                        : 8 + DesktopTokens.windowButtonsWidth * strip / DesktopTokens.topRowHeight,
                  ),
                  child: Row(
                    children: [
                      _GlassPill(
                        children: [
                          _TopBarIconButton(
                            tooltip: tr('Voltar'),
                            icon: (fg) => Icon(Icons.chevron_left_rounded, size: 21, color: fg),
                            onPressed: _nav.canGoBack ? _goBack : null,
                          ),
                          _TopBarIconButton(
                            tooltip: tr('Ir para a frente'),
                            icon: (fg) => Icon(Icons.chevron_right_rounded, size: 21, color: fg),
                            onPressed: _nav.canGoForward ? _goForward : null,
                          ),
                        ],
                      ),
                      const SizedBox(width: 8),
                      _GlassPill(
                        children: [
                          _TopBarIconButton(
                            tooltip: navShown
                                ? tr('Ocultar painel lateral')
                                : tr('Mostrar painel lateral'),
                            icon: (fg) => SidebarToggleIcon(
                              isLeft: true,
                              isOpen: navShown,
                              color: fg,
                              size: 17,
                            ),
                            onPressed: _toggleLibrary,
                          ),
                        ],
                      ),
                      const Spacer(),
                      if (_nav.tab == DesktopNavTab.player) ...[
                        _GlassPill(
                          children: [
                            button(PolyIconKind.collapse, tr('Recolher'), () {
                              tick();
                              _nav.setFullscreenPlayer(false);
                            }),
                          ],
                        ),
                        const SizedBox(width: 8),
                      ],
                      _GlassPill(
                        children: [
                          ValueListenableBuilder<int>(
                            valueListenable: unreadNotifications,
                            builder: (context, n, _) => button(
                              PolyIconKind.bell,
                              tr('Notificações'),
                              () => _selectTab(DesktopNavTab.notifications),
                              active: _nav.tab == DesktopNavTab.notifications,
                              badge: n,
                            ),
                          ),
                          const AudioDevicesButton(),
                        ],
                      ),
                      if (_nav.rightSideEnabled) ...[
                        const SizedBox(width: 8),
                        _GlassPill(
                          children: [
                            side(PolyIconKind.lyrics, tr('Painel da letra'), DesktopSideMode.lyrics),
                            side(PolyIconKind.queue, tr('Painel da fila'), DesktopSideMode.queue),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
        if (_hasSearchBar(_nav.tab))
          SizedBox(
            height: DesktopTokens.searchRowHeight,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(22, 8, 22, 8),
              child: _buildSearchField(context, glass: glass, lava: lava),
            ),
          ),
      ],
    );
  }

  Widget _buildSearchField(
    BuildContext context, {
    required bool glass,
    required bool lava,
  }) {
    final cs = Theme.of(context).colorScheme;
    final ctxBadge = _searchContextBadge();
    return TweenAnimationBuilder<double>(
        key: const ValueKey('top_search_fade'),
        tween: Tween<double>(
          begin: isAnimationsOff ? 1.0 : 0.0,
          end: 1.0,
        ),
        duration: isAnimationsOff
            ? Duration.zero
            : const Duration(milliseconds: 160),
        curve: Curves.easeOutCubic,
        builder: (context, opacity, child) =>
            Opacity(opacity: opacity, child: child),
        child: TapRegion(
          key: const ValueKey('top_search_visible'),
          groupId: _searchTapGroup,
          child: ListenableBuilder(
            listenable: _searchBoxListenable,
            child: TextField(
              controller: _searchCtrl,
              focusNode: _searchFocus,
              groupId: _searchTapGroup,
              textInputAction: TextInputAction.search,
              onChanged: _onSearchChanged,
              onSubmitted: _submitGlobalSearch,
              style: TextStyle(
                fontSize: 14,
                color: cs.onSurface,
              ),
              decoration: InputDecoration(
                isDense: true,
                border: InputBorder.none,
                contentPadding: EdgeInsets.zero,
                hintText: _searchPlaceholder(),
                hintStyle: TextStyle(
                  fontSize: 14,
                  color: cs.onSurfaceVariant,
                ),
              ),
            ),
            builder: (context, searchField) {
              final hasFocus = _searchFocus.hasFocus;
              final hasText = _searchCtrl.text.isNotEmpty;
              return AnimatedContainer(
                duration: const Duration(milliseconds: 160),
                width: double.infinity,
                height: DesktopTokens.searchBarHeight,
                decoration: BoxDecoration(
                  color: lava
                      ? Colors.white.withValues(
                          alpha: hasFocus ? 0.072 : 0.038,
                        )
                      : DesktopTokens.searchSurface(
                          context,
                          glass: glass,
                          ambient: true,
                        ),
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(
                    color: lava
                        ? Colors.white.withValues(
                            alpha: hasFocus ? 0.18 : 0.065,
                          )
                        : (hasFocus
                            ? cs.primary.withValues(alpha: 0.78)
                            : (glass
                                ? Colors.white
                                    .withValues(alpha: 0.10)
                                : cs.outlineVariant
                                    .withValues(alpha: 0.18))),
                    width: lava
                        ? (hasFocus ? 1.0 : 0.85)
                        : (hasFocus ? 1.5 : 1.0),
                  ),
                ),
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                ),
                child: Row(
                  children: [
                    PolyMinimalIcon(
                      PolyIconKind.search,
                      size: 17,
                      color: hasFocus
                          ? cs.primary
                          : cs.onSurfaceVariant,
                      active: hasFocus,
                    ),
                    const SizedBox(width: 10),
                    Expanded(child: searchField!),
                    if (hasText)
                      IconButton(
                        tooltip: tr('Limpar'),
                        visualDensity: VisualDensity.compact,
                        padding: EdgeInsets.zero,
                        constraints:
                            const BoxConstraints.tightFor(
                          width: 28,
                          height: 28,
                        ),
                        icon: const Icon(
                          Icons.close_rounded,
                          size: 18,
                        ),
                        onPressed: _clearSearch,
                      ),
                    if (ctxBadge != null) ...[
                      const SizedBox(width: 8),
                      Container(
                        height: 24,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                        ),
                        decoration: BoxDecoration(
                          color: cs.primaryContainer
                              .withValues(alpha: 0.65),
                          borderRadius:
                              BorderRadius.circular(999),
                        ),
                        alignment: Alignment.center,
                        child: Text(
                          ctxBadge,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: cs.onPrimaryContainer,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              );
            },
          ),
        ));
  }

  int _routeOrderIndex() {
    switch (_nav.tab) {
      case DesktopNavTab.home:
        return 0;
      case DesktopNavTab.search:
        return 1;
      case DesktopNavTab.library:
        final pid = _nav.activePlaylistId;
        if (pid != null && pid.isNotEmpty) {
          final idx = _playlists.indexWhere((p) => p.id == pid);
          return 10 + (idx >= 0 ? idx : 0);
        }
        return 2;
      case DesktopNavTab.favorites:
        return 3;
      case DesktopNavTab.week:
        return 4;
      case DesktopNavTab.history:
        return 5;
      case DesktopNavTab.notifications:
        return 50;
      case DesktopNavTab.together:
        return 51;
      case DesktopNavTab.userProfile:
      case DesktopNavTab.artist:
      case DesktopNavTab.sharedPlaylist:
      case DesktopNavTab.album:
        return 60;
      case DesktopNavTab.collection:
        return 61;
      case DesktopNavTab.profile:
        return 70;
      case DesktopNavTab.account:
        return 71;
      case DesktopNavTab.settings:
        return 72;
      case DesktopNavTab.player:
        return 80;
    }
  }

  Widget _buildCenterView(BuildContext context) {
    return switch (_nav.tab) {
      DesktopNavTab.home => DesktopHomeView(nav: _nav),
      DesktopNavTab.search => DesktopSearchView(
          nav: _nav,
          submitSeq: _searchSubmitSeq,
          onClearSearch: _clearSearch,
        ),
      DesktopNavTab.library => DesktopLibraryView(
          nav: _nav,
          favoritesOnly: false,
          playlistId: _nav.activePlaylistId,
        ),
      DesktopNavTab.favorites => DesktopLibraryView(
          nav: _nav,
          favoritesOnly: true,
          playlistId: null,
        ),
      DesktopNavTab.week => DesktopWeekView(nav: _nav),
      DesktopNavTab.history => DesktopHistoryView(nav: _nav),
      DesktopNavTab.notifications => const DesktopNotificationsView(),
      DesktopNavTab.together => const Padding(
          padding: EdgeInsets.only(bottom: DesktopTokens.pageEndPadding - 16),
          child: _DesktopTogetherView(),
        ),
      DesktopNavTab.profile => DesktopProfileView(nav: _nav),
      DesktopNavTab.userProfile => DesktopProfileView(
          nav: _nav,
          handle: _nav.activeUserHandle,
        ),
      DesktopNavTab.account => DesktopAccountView(nav: _nav),
      DesktopNavTab.settings => DesktopSettingsView(nav: _nav),
      DesktopNavTab.player => DesktopPlayerView(nav: _nav),
      DesktopNavTab.artist => DesktopArtistView(
          nav: _nav,
          artistName: _nav.activeArtistName ?? '',
          source: _nav.activeArtistSource,
        ),
      DesktopNavTab.sharedPlaylist => DesktopSharedPlaylistView(
          nav: _nav,
          code: _nav.activeSharedCode ?? '',
        ),
      DesktopNavTab.album => (_nav.activeAlbumSeed != null ||
              _nav.activeCatalogAlbum != null)
          ? DesktopAlbumView(
              nav: _nav,
              seedTrack: _nav.activeAlbumSeed ??
                  _nav.activeCatalogAlbum!.toSyntheticSeedTrack(),
              catalogAlbum: _nav.activeCatalogAlbum,
            )
          : DesktopHomeView(nav: _nav),
      DesktopNavTab.collection => _nav.activeCollection is WaveCollection
          ? DesktopWaveCollectionView(
              nav: _nav,
              collection: _nav.activeCollection! as WaveCollection,
            )
          : DesktopHomeView(nav: _nav),
    };
  }
}

/// Translucent capsule holding buttons over the page.
class _GlassPill extends StatelessWidget {
  const _GlassPill({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final pill = DecoratedBox(
      decoration: ShapeDecoration(
        color: cs.onSurface.withValues(alpha: 0.10),
        shape: StadiumBorder(side: BorderSide(color: cs.onSurface.withValues(alpha: 0.15))),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: children),
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(_TopBarIconButton.size / 2),
      child: isAnimationsOff
          ? pill
          : BackdropFilter(filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16), child: pill),
    );
  }
}

/// Round button inside a [_GlassPill].
class _TopBarIconButton extends StatelessWidget {
  const _TopBarIconButton({
    required this.tooltip,
    required this.icon,
    required this.onPressed,
    this.active = false,
    this.badgeCount = 0,
  });

  static const double size = 34;

  final String tooltip;
  final Widget Function(Color fg) icon;
  final bool active;

  /// Null when there is nothing to do.
  final VoidCallback? onPressed;
  final int badgeCount;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Tooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        selected: active,
        child: Material(
          color: active ? cs.onSurface.withValues(alpha: 0.18) : Colors.transparent,
          shape: const CircleBorder(),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onPressed,
            hoverColor: cs.onSurface.withValues(alpha: 0.10),
            child: SizedBox.square(
              dimension: size,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  icon(cs.onSurface.withValues(alpha: onPressed == null ? 0.34 : 0.92)),
                  if (badgeCount > 0)
                    Positioned(
                      top: 7,
                      right: 7,
                      child: Semantics(
                        label: '$badgeCount',
                        child: Container(
                          width: 8,
                          height: 8,
                          decoration: BoxDecoration(color: cs.error, shape: BoxShape.circle),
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

/// A playlist, album or artist in the sidebar.
class _ShelfRow extends StatefulWidget {
  const _ShelfRow({
    required this.name,
    required this.subtitle,
    required this.artwork,
    required this.icon,
    required this.round,
    required this.active,
    required this.playing,
    required this.pinned,
    required this.onTap,
    required this.onPin,
    this.onPlay,
    this.onRename,
    this.onShare,
    this.onDelete,
  });

  final String name;
  final String subtitle;
  final String? artwork;
  final IconData icon;
  final bool round;

  /// Its page is open.
  final bool active;
  final bool playing;
  final bool pinned;
  final VoidCallback onTap;
  final VoidCallback onPin;
  final VoidCallback? onPlay;
  final VoidCallback? onRename;
  final VoidCallback? onShare;
  final VoidCallback? onDelete;

  @override
  State<_ShelfRow> createState() => _ShelfRowState();
}

class _ShelfRowState extends State<_ShelfRow> {
  final GlobalKey<PopupMenuButtonState<VoidCallback>> _menuKey = GlobalKey();
  bool _hovered = false;
  bool _menuOpen = false;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final faint = cs.onSurfaceVariant.withValues(alpha: 0.80);
    final art = widget.artwork ?? '';

    PopupMenuItem<VoidCallback> item(
      VoidCallback action,
      IconData icon,
      String label, {
      Color? color,
    }) =>
        PopupMenuItem(
          value: action,
          child: Row(
            children: [
              Icon(icon, size: 18, color: color),
              const SizedBox(width: 10),
              Text(label, style: TextStyle(color: color)),
            ],
          ),
        );

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Material(
        color: widget.active ? cs.onSurface.withValues(alpha: 0.09) : Colors.transparent,
        borderRadius: BorderRadius.circular(9),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          splashFactory: NoSplash.splashFactory,
          highlightColor: Colors.transparent,
          hoverColor: cs.onSurface.withValues(alpha: 0.055),
          onTap: widget.onTap,
          onSecondaryTap: () => _menuKey.currentState?.showButtonMenu(),
          child: SizedBox(
            height: 50,
            child: Padding(
              padding: const EdgeInsets.only(left: 8, right: 4),
              child: Row(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(widget.round ? 19 : 6),
                    child: SizedBox.square(
                      dimension: 38,
                      child: art.isNotEmpty
                          ? artImage(art, size: 38)
                          : ColoredBox(
                              color: cs.onSurface.withValues(alpha: 0.10),
                              child: Icon(widget.icon, size: 19, color: faint),
                            ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          widget.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                            letterSpacing: -0.1,
                            color: widget.playing ? cs.primary : cs.onSurface,
                          ),
                        ),
                        const SizedBox(height: 1),
                        Text(
                          widget.subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 11.5, color: faint),
                        ),
                      ],
                    ),
                  ),
                  if (_hovered || _menuOpen)
                    PopupMenuButton<VoidCallback>(
                      key: _menuKey,
                      tooltip: tr('Mais'),
                      padding: EdgeInsets.zero,
                      shape: DesktopTokens.menuShape(context, radius: 16),
                      color: DesktopTokens.menuSurface(context),
                      surfaceTintColor: Colors.transparent,
                      elevation: 12,
                      shadowColor: Colors.black.withValues(alpha: 0.60),
                      icon: Icon(Icons.more_horiz_rounded, size: 17, color: faint),
                      onOpened: () => setState(() => _menuOpen = true),
                      onCanceled: () {
                        if (mounted) setState(() => _menuOpen = false);
                      },
                      onSelected: (action) {
                        if (mounted) setState(() => _menuOpen = false);
                        action();
                      },
                      itemBuilder: (_) => [
                        if (widget.onPlay case final play?)
                          item(play, Icons.play_arrow_rounded, tr('Ouvir')),
                        item(
                          widget.onPin,
                          widget.pinned ? Icons.push_pin_rounded : Icons.push_pin_outlined,
                          widget.pinned ? tr('Desafixar') : tr('Fixar'),
                        ),
                        if (widget.onRename case final rename?)
                          item(rename, Icons.edit_outlined, tr('Renomear')),
                        if (widget.onShare case final share?)
                          item(share, Icons.share_rounded, tr('Compartilhar')),
                        if (widget.onDelete case final delete?) ...[
                          const PopupMenuDivider(),
                          item(delete, Icons.delete_outline_rounded, tr('Excluir'),
                              color: cs.error),
                        ],
                      ],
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

/// Inline desktop «Ouvir junto» lobby, chat, queue & friend invite view.
class _DesktopTogetherView extends StatefulWidget {
  const _DesktopTogetherView({this.inDialog = false});

  final bool inDialog;

  @override
  State<_DesktopTogetherView> createState() => _DesktopTogetherViewState();
}

class _DesktopTogetherViewState extends State<_DesktopTogetherView> {
  int _tab = 0;
  bool _busy = false;
  final Set<String> _invited = <String>{};
  late final Future<List<ProfileUser>> _friends = _safeFriends();
  final TextEditingController _chatCtrl = TextEditingController();
  final ScrollController _chatScroll = ScrollController();
  final TextEditingController _searchCtrl = TextEditingController();
  Timer? _searchDebounce;
  bool _searching = false;
  List<Track>? _searchResults;
  late final Future<List<Track>> _likesFuture = _safeFavorites();
  final Set<String> _addedKeys = <String>{};
  bool _sendingChat = false;
  int _lastMsgId = 0;

  static Future<List<ProfileUser>> _safeFriends() async {
    try {
      return (await loadFriends()).friends;
    } catch (_) {
      return const <ProfileUser>[];
    }
  }

  static Future<List<Track>> _safeFavorites() async {
    try {
      return await favorites();
    } catch (_) {
      return const <Track>[];
    }
  }

  @override
  void initState() {
    super.initState();
    Together.instance.setChatVisible(false);
  }

  @override
  void dispose() {
    Together.instance.setChatVisible(false);
    _searchDebounce?.cancel();
    _chatCtrl.dispose();
    _chatScroll.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() fn) async {
    setState(() => _busy = true);
    try {
      await fn();
    } on ApiException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(tr('Não deu certo — verifique a internet'))),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _selectTab(int idx) {
    tick();
    setState(() => _tab = idx);
    Together.instance.setChatVisible(idx == 1);
  }

  Future<void> _confirmLeave(Together tg) async {
    final closing = tg.isHost;
    if (!await showPolyConfirmDialog(
      context,
      title: closing ? tr('Fechar a sala?') : tr('Sair da sala?'),
      message: closing
          ? tr('A sala será encerrada para todos os participantes.')
          : tr('Você sairá da audição compartilhada.'),
    )) {
      return;
    }
    if (!mounted || _busy) return;
    await _run(tg.leave);
  }

  Future<void> _submitChat() async {
    final text = _chatCtrl.text.trim();
    if (text.isEmpty || _sendingChat) return;
    setState(() => _sendingChat = true);
    try {
      await Together.instance.sendChat(text);
      if (!mounted) return;
      _chatCtrl.clear();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _chatScroll.hasClients) {
          _chatScroll.animateTo(
            _chatScroll.position.maxScrollExtent,
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
          );
        }
      });
    } on ApiException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(tr('Não foi possível enviar a mensagem'))),
        );
      }
    } finally {
      if (mounted) setState(() => _sendingChat = false);
    }
  }

  void _onSearchChanged(String raw) {
    _searchDebounce?.cancel();
    final q = raw.trim();
    if (q.isEmpty) {
      setState(() {
        _searching = false;
        _searchResults = null;
      });
      return;
    }
    setState(() => _searching = true);
    _searchDebounce = Timer(const Duration(milliseconds: 300), () async {
      try {
        final found = await searchIn(query: q, source: 'all');
        if (!mounted || _searchCtrl.text.trim() != q) return;
        setState(() {
          _searching = false;
          _searchResults = found;
        });
      } catch (_) {
        if (!mounted || _searchCtrl.text.trim() != q) return;
        setState(() {
          _searching = false;
          _searchResults = const [];
        });
      }
    });
  }

  Future<void> _addTrackToRoom(Track t, String position) async {
    tick();
    final markKey = '${t.source}:${t.id}:$position';
    try {
      await Together.instance.addTracks([t], position: position);
      if (!mounted) return;
      setState(() => _addedKeys.add(markKey));
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          duration: const Duration(milliseconds: 1400),
          content: Text(
            position == 'after_next'
                ? tr('Adicionado depois da próxima faixa')
                : tr('Adicionado ao fim da fila'),
          ),
        ),
      );
    } on ApiException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(tr('Não deu certo — verifique a internet'))),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final tg = Together.instance;

    return ValueListenableBuilder<String>(
      valueListenable: appLang,
      builder: (context, _, _) => ValueListenableBuilder<Map<String, dynamic>?>(
        valueListenable: tg.room,
        builder: (context, room, _) {
          final cs = Theme.of(context).colorScheme;
          final t = Theme.of(context);

          if (room == null) {
            final lobbyHero = TogetherLobbyHero(
              busy: _busy,
              inDialog: widget.inDialog,
              onCreate: () => _run(tg.create),
              onJoinCode: (code) => _run(() => tg.join(code)),
              onClose:
                  widget.inDialog ? () => Navigator.of(context).pop() : null,
            );
            if (widget.inDialog) {
              return SingleChildScrollView(child: lobbyHero);
            }
            return Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(20),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 500),
                  child: DesktopCascadeItem(
                    index: 0,
                    child: lobbyHero,
                  ),
                ),
              ),
            );
          }

          final memberCount =
              (room['members'] as List? ?? const []).whereType<Map>().length;

          return Padding(
            padding: widget.inDialog
                ? const EdgeInsets.fromLTRB(24, 20, 24, 18)
                : const EdgeInsets.fromLTRB(22, 8, 22, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        tr('Ouvir junto'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: (widget.inDialog
                                ? t.textTheme.titleLarge
                                : t.textTheme.headlineMedium)
                            ?.copyWith(fontWeight: FontWeight.w800),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 4,
                      ),
                      decoration: ShapeDecoration(
                        color: cs.primary.withValues(alpha: 0.14),
                        shape: const StadiumBorder(),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 7,
                            height: 7,
                            decoration: BoxDecoration(
                              color: cs.primary,
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Text(
                            '$memberCount',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w800,
                              color: cs.primary,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const Spacer(),
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: cs.onSurface,
                        side: BorderSide(
                          color: cs.primary.withValues(alpha: 0.28),
                        ),
                      ),
                      onPressed: _busy ? null : () => _confirmLeave(tg),
                      icon: Icon(
                        Icons.logout_rounded,
                        size: 18,
                        color: cs.primary,
                      ),
                      label: Text(
                        tg.isHost
                            ? tr('Fechar sala')
                            : tr('Sair da sala'),
                      ),
                    ),
                    if (widget.inDialog) ...[
                      const SizedBox(width: 8),
                      IconButton(
                        tooltip: tr('Fechar'),
                        onPressed: () => Navigator.of(context).pop(),
                        style: IconButton.styleFrom(
                          backgroundColor: cs.surfaceContainerHigh,
                        ),
                        icon: Icon(
                          Icons.close_rounded,
                          size: 19,
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 12),
                Align(
                  alignment: Alignment.centerLeft,
                  child: ValueListenableBuilder<int>(
                    valueListenable: tg.unreadChat,
                    builder: (_, unread, _) {
                      final flow = isFlowSurfacePreset();
                      final items = [
                        (Icons.queue_music_rounded, tr('Fila')),
                        (
                          Icons.chat_bubble_outline_rounded,
                          unread > 0 ? '${tr('Chat')} ($unread)' : tr('Chat'),
                        ),
                        (Icons.add_rounded, tr('+ Faixa')),
                      ];
                      final lineColor = flow
                          ? cs.onSurface.withValues(alpha: 0.10)
                          : cs.outlineVariant.withValues(alpha: 0.25);
                      return Container(
                        decoration: BoxDecoration(
                          border: Border(
                            bottom: BorderSide(color: lineColor, width: 1),
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            for (var i = 0; i < items.length; i++)
                              InkWell(
                                onTap: () => _selectTab(i),
                                borderRadius: const BorderRadius.vertical(
                                  top: Radius.circular(6),
                                ),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 14,
                                    vertical: 10,
                                  ),
                                  decoration: BoxDecoration(
                                    border: Border(
                                      bottom: BorderSide(
                                        color: _tab == i
                                            ? cs.onSurface
                                            : Colors.transparent,
                                        width: 2,
                                      ),
                                    ),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        items[i].$1,
                                        size: 16,
                                        color: _tab == i
                                            ? cs.onSurface
                                            : cs.onSurfaceVariant,
                                      ),
                                      const SizedBox(width: 6),
                                      Text(
                                        items[i].$2,
                                        style: TextStyle(
                                          fontSize: 13.5,
                                          fontWeight: _tab == i
                                              ? FontWeight.w700
                                              : FontWeight.w500,
                                          color: _tab == i
                                              ? cs.onSurface
                                              : cs.onSurfaceVariant,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
                const SizedBox(height: 12),
                Expanded(
                  child: switch (_tab) {
                    1 => _buildChat(context, room),
                    2 => _buildAddTrack(context),
                    _ => _buildQueueAndMembers(context, room),
                  },
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildQueueAndMembers(
    BuildContext context,
    Map<String, dynamic> room,
  ) {
    final cs = Theme.of(context).colorScheme;
    final t = Theme.of(context);
    final tg = Together.instance;
    final members = [
      for (final m in (room['members'] as List? ?? const []))
        if (m is Map) m,
    ];
    final rawQueue = [
      for (final q in (room['queue'] as List? ?? const []))
        if (q is Map) q,
    ];
    final curIdx = rawQueue.isEmpty
        ? 0
        : ((room['index'] as num?)?.toInt() ?? 0).clamp(0, rawQueue.length - 1);

    return ListView(
      children: [
        Text(
          tr('Na sala agora'),
          style: t.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800),
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 12,
          runSpacing: 8,
          children: [
            for (final m in members)
              Chip(
                backgroundColor: cs.surfaceContainerHigh,
                side: BorderSide(color: cs.primary.withValues(alpha: 0.20)),
                avatar: CircleAvatar(
                  backgroundColor: cs.primaryContainer,
                  child: Text(
                    (() {
                      final raw = ((m['name'] as String?) ?? '').trim();
                      return raw.isNotEmpty
                          ? raw.characters.first.toUpperCase()
                          : '?';
                    })(),
                    style: TextStyle(
                      color: cs.onPrimaryContainer,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                label: Text(
                  m['name'] as String? ?? '',
                  style: TextStyle(color: cs.onSurface),
                ),
              ),
          ],
        ),
        const SizedBox(height: 16),
        Text(
          tr('Chamar amigos'),
          style: t.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800),
        ),
        const SizedBox(height: 6),
        FutureBuilder<List<ProfileUser>>(
          future: _friends,
          builder: (context, snap) {
            final inRoomIds = {
              for (final m in members)
                if (m['id'] != null) m['id'],
            };
            final list = [
              for (final u in snap.data ?? const <ProfileUser>[])
                if (u.handle.isNotEmpty && !inRoomIds.contains(u.id)) u,
            ];
            if (snap.connectionState != ConnectionState.done) {
              return const Padding(
                padding: EdgeInsets.all(12),
                child: PolyLiquidLoader(),
              );
            }
            if (list.isEmpty) {
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Text(
                  tr('Ninguém para chamar — adicione amigos no perfil'),
                  style: TextStyle(color: cs.onSurfaceVariant),
                ),
              );
            }
            return Column(
              children: [
                for (final u in list.take(8))
                  Container(
                    margin: const EdgeInsets.only(bottom: 6),
                    decoration: BoxDecoration(
                      color: cs.surfaceContainer,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(
                        color: cs.outlineVariant.withValues(alpha: 0.28),
                      ),
                    ),
                    child: ListTile(
                      tileColor: Colors.transparent,
                      dense: true,
                      leading: CircleAvatar(
                        radius: 17,
                        backgroundColor: cs.primaryContainer,
                        child: Text(
                          (u.name.isEmpty ? '?' : u.name.characters.first)
                              .toUpperCase(),
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: cs.onPrimaryContainer,
                          ),
                        ),
                      ),
                      title: Text(u.name),
                      trailing: _invited.contains(u.handle)
                          ? Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 5,
                              ),
                              decoration: ShapeDecoration(
                                color: cs.primary.withValues(alpha: 0.14),
                                shape: const StadiumBorder(),
                              ),
                              child: Text(
                                tr('Chamado'),
                                style: TextStyle(
                                  color: cs.primary,
                                  fontWeight: FontWeight.w700,
                                  fontSize: 12,
                                ),
                              ),
                            )
                          : FilledButton.tonal(
                              onPressed: _busy
                                  ? null
                                  : () => _run(() async {
                                        await tg.invite(u.handle);
                                        _invited.add(u.handle);
                                      }),
                              child: Text(tr('Chamar')),
                            ),
                    ),
                  ),
              ],
            );
          },
        ),
        const SizedBox(height: 16),
        Row(
          children: [
            Expanded(
              child: Text(
                tr('Fila da sala'),
                style: t.textTheme.titleMedium
                    ?.copyWith(fontWeight: FontWeight.w800),
              ),
            ),
            TextButton.icon(
              onPressed: () => _selectTab(2),
              icon: const Icon(Icons.add_rounded, size: 18),
              label: Text(tr('Adicionar faixa')),
            ),
          ],
        ),
        const SizedBox(height: 6),
        if (rawQueue.isEmpty)
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: cs.surfaceContainer,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(
                color: cs.outlineVariant.withValues(alpha: 0.28),
              ),
            ),
            child: Column(
              children: [
                Icon(
                  Icons.queue_music_rounded,
                  size: 32,
                  color: cs.primary,
                ),
                const SizedBox(height: 8),
                Text(
                  tr('A fila está vazia — adicione a primeira faixa para todos'),
                  textAlign: TextAlign.center,
                  style: TextStyle(color: cs.onSurfaceVariant),
                ),
                const SizedBox(height: 12),
                FilledButton.tonalIcon(
                  onPressed: () => _selectTab(2),
                  icon: const Icon(Icons.search_rounded, size: 18),
                  label: Text(tr('Encontrar faixa')),
                ),
              ],
            ),
          )
        else
          for (var qi = curIdx; qi < math.min(rawQueue.length, curIdx + 40); qi++)
            Builder(builder: (_) {
              final item = rawQueue[qi];
              final isCurrent = qi == curIdx;
              final art = sanitizeRemoteArtUrl(item['artwork'] as String?);
              final flow = isFlowSurfacePreset();
              final itemBg = flow
                  ? (isCurrent
                      ? cs.onSurface.withValues(alpha: 0.08)
                      : Colors.transparent)
                  : (isCurrent ? cs.secondaryContainer : cs.surfaceContainer);
              final itemFg = flow
                  ? cs.onSurface
                  : (isCurrent ? cs.onSecondaryContainer : cs.onSurface);
              final itemSubFg = flow
                  ? cs.onSurfaceVariant
                  : (isCurrent
                      ? cs.onSecondaryContainer.withValues(alpha: 0.80)
                      : cs.onSurfaceVariant);
              return Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Material(
                  color: itemBg,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(flow ? 10 : 16),
                    side: flow
                        ? BorderSide(
                            color: cs.onSurface.withValues(
                              alpha: isCurrent ? 0.18 : 0.08,
                            ),
                          )
                        : (isCurrent
                            ? BorderSide(color: cs.primary.withValues(alpha: 0.30))
                            : BorderSide.none),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: ListTile(
                    tileColor: Colors.transparent,
                    onTap: () {
                      tick();
                      tg.local('jump', index: qi);
                    },
                    leading: ClipRRect(
                      borderRadius: BorderRadius.circular(10),
                      child: SizedBox.square(
                        dimension: 42,
                        child: art == null || art.isEmpty
                            ? ColoredBox(
                                color: cs.surfaceContainerHigh,
                                child: const Icon(Icons.music_note_rounded),
                              )
                            : artImage(art, size: 42),
                      ),
                    ),
                    title: Text(
                      item['title'] as String? ?? '',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontWeight:
                            isCurrent ? FontWeight.w700 : FontWeight.w500,
                        color: itemFg,
                      ),
                    ),
                    subtitle: Text(
                      item['artist'] as String? ?? '',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: itemSubFg,
                      ),
                    ),
                    trailing: isCurrent
                        ? Icon(
                            Icons.graphic_eq_rounded,
                            color: flow ? cs.onSurface : cs.primary,
                          )
                        : null,
                  ),
                ),
              );
            }),
      ],
    );
  }

  Widget _buildChat(BuildContext context, Map<String, dynamic> room) {
    final cs = Theme.of(context).colorScheme;
    final msgs = Together.instance.messagesOf(room);
    final myId = Api.instance.account.value?.id ?? 0;
    if (msgs.isNotEmpty && msgs.last.id != _lastMsgId) {
      _lastMsgId = msgs.last.id;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_chatScroll.hasClients) {
          _chatScroll.jumpTo(_chatScroll.position.maxScrollExtent);
        }
      });
    }
    return Column(
      children: [
        Expanded(
          child: msgs.isEmpty
              ? Center(
                  child: Text(
                    tr('Escreva no chat — todos na sala verão a mensagem'),
                    style: TextStyle(color: cs.onSurfaceVariant),
                  ),
                )
              : ListView.builder(
                  controller: _chatScroll,
                  itemCount: msgs.length,
                  itemBuilder: (_, i) {
                    final m = msgs[i];
                    final mine = myId > 0 && m.userId == myId;
                    final flow = isFlowSurfacePreset();
                    final bubbleBg = flow
                        ? (mine
                            ? cs.onSurface
                            : DesktopTokens.cardSurface(context))
                        : (mine ? cs.primaryContainer : cs.surfaceContainerHigh);
                    final bubbleFg = flow
                        ? (mine ? cs.surface : cs.onSurface)
                        : (mine ? cs.onPrimaryContainer : cs.onSurface);
                    final bubbleMetaFg = flow
                        ? (mine
                            ? cs.surface.withValues(alpha: 0.72)
                            : cs.onSurfaceVariant)
                        : (mine
                            ? cs.onPrimaryContainer.withValues(alpha: 0.80)
                            : cs.primary);
                    return Align(
                      alignment:
                          mine ? Alignment.centerRight : Alignment.centerLeft,
                      child: Container(
                        margin: const EdgeInsets.only(bottom: 8),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 10,
                        ),
                        decoration: BoxDecoration(
                          color: bubbleBg,
                          borderRadius: BorderRadius.circular(flow ? 12 : 18),
                          border: flow
                              ? Border.all(
                                  color: cs.onSurface.withValues(alpha: 0.10),
                                )
                              : (mine
                                  ? Border.all(
                                      color: cs.primary.withValues(alpha: 0.25),
                                    )
                                  : null),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '${mine ? tr('Você') : m.name} · ${relTime(m.createdAt)}',
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                                color: bubbleMetaFg,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              m.text,
                              style: TextStyle(
                                color: bubbleFg,
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _chatCtrl,
                onSubmitted: (_) => _submitChat(),
                decoration: InputDecoration(
                  hintText: tr('Mensagem para a sala…'),
                  filled: true,
                  fillColor: cs.surfaceContainerHigh,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(22),
                    borderSide: BorderSide.none,
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(22),
                    borderSide: BorderSide(
                      color: cs.outlineVariant.withValues(alpha: 0.30),
                    ),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(22),
                    borderSide: BorderSide(color: cs.primary, width: 1.4),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            IconButton.filled(
              onPressed: _sendingChat ? null : _submitChat,
              icon: const Icon(Icons.send_rounded),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildAddTrack(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    Widget buildList(List<Track> tracks) {
      if (tracks.isEmpty) {
        return Center(
          child: Text(
            tr('Nada encontrado'),
            style: TextStyle(color: cs.onSurfaceVariant),
          ),
        );
      }
      return ListView.builder(
        itemCount: tracks.length,
        itemBuilder: (_, idx) {
          final trk = tracks[idx];
          final key = '${trk.source}:${trk.id}';
          final nextAdded = _addedKeys.contains('$key:after_next');
          final endAdded = _addedKeys.contains('$key:end');
          return ListTile(
            tileColor: Colors.transparent,
            leading: ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: SizedBox.square(
                dimension: 42,
                child: trk.artwork == null
                    ? ColoredBox(
                        color: cs.surfaceContainerHigh,
                        child: const Icon(Icons.music_note_rounded),
                      )
                    : artImage(trk.artwork!, size: 42),
              ),
            ),
            title: Text(trk.title, maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle:
                Text(trk.artist, maxLines: 1, overflow: TextOverflow.ellipsis),
            trailing: Wrap(
              spacing: 6,
              children: [
                FilledButton.tonalIcon(
                  onPressed: () => _addTrackToRoom(trk, 'after_next'),
                  icon: Icon(
                    nextAdded ? Icons.check_rounded : Icons.playlist_play_rounded,
                    size: 17,
                  ),
                  label: Text(tr('Após a próx.')),
                ),
                OutlinedButton.icon(
                  onPressed: () => _addTrackToRoom(trk, 'end'),
                  icon: Icon(
                    endAdded ? Icons.check_rounded : Icons.add_to_queue_rounded,
                    size: 16,
                  ),
                  label: Text(tr('No fim')),
                ),
              ],
            ),
          );
        },
      );
    }

    return Column(
      children: [
        TextField(
          controller: _searchCtrl,
          onChanged: _onSearchChanged,
          decoration: InputDecoration(
            hintText: tr('Encontrar uma faixa para a fila da sala…'),
            prefixIcon: const Icon(Icons.search_rounded),
            filled: true,
            fillColor: cs.surfaceContainerHigh,
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(20),
              borderSide: BorderSide.none,
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(20),
              borderSide: BorderSide(
                color: cs.outlineVariant.withValues(alpha: 0.30),
              ),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(20),
              borderSide: BorderSide(color: cs.primary, width: 1.4),
            ),
          ),
        ),
        const SizedBox(height: 10),
        Expanded(
          child: _searching
              ? const Center(child: PolyLiquidLoader())
              : _searchResults != null
                  ? buildList(_searchResults!)
                  : FutureBuilder<List<Track>>(
                      future: _likesFuture,
                      builder: (context, snap) => buildList(
                        (snap.data ?? const <Track>[])
                            .where((t) => t.source != 'local')
                            .take(25)
                            .toList(),
                      ),
                    ),
        ),
      ],
    );
  }
}

class _SearchOverlayData {
  const _SearchOverlayData({
    this.show = false,
    this.suggestions = const <String>[],
    this.quickTracks = const <Track>[],
    this.likedTrackKeys = const <String>{},
  });

  final bool show;
  final List<String> suggestions;
  final List<Track> quickTracks;
  final Set<String> likedTrackKeys;

  _SearchOverlayData copyWith({
    bool? show,
    List<String>? suggestions,
    List<Track>? quickTracks,
    Set<String>? likedTrackKeys,
  }) => _SearchOverlayData(
    show: show ?? this.show,
    suggestions: suggestions ?? this.suggestions,
    quickTracks: quickTracks ?? this.quickTracks,
    likedTrackKeys: likedTrackKeys ?? this.likedTrackKeys,
  );
}

class _NavSelector<T> extends StatefulWidget {
  const _NavSelector({
    required this.nav,
    required this.selector,
    required this.builder,
    this.child,
  });

  final DesktopNavController nav;
  final T Function(DesktopNavController nav) selector;
  final Widget Function(BuildContext context, T value, Widget? child) builder;
  final Widget? child;

  @override
  State<_NavSelector<T>> createState() => _NavSelectorState<T>();
}

class _NavSelectorState<T> extends State<_NavSelector<T>> {
  late T _value;

  @override
  void initState() {
    super.initState();
    _value = widget.selector(widget.nav);
    widget.nav.addListener(_onChanged);
  }

  @override
  void didUpdateWidget(covariant _NavSelector<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.nav != widget.nav) {
      oldWidget.nav.removeListener(_onChanged);
      widget.nav.addListener(_onChanged);
    }
    _value = widget.selector(widget.nav);
  }

  @override
  void dispose() {
    widget.nav.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    if (!mounted) return;
    final next = widget.selector(widget.nav);
    if (next != _value) {
      setState(() => _value = next);
    }
  }

  @override
  Widget build(BuildContext context) =>
      widget.builder(context, _value, widget.child);
}

/// Interactive horizontal column-width resizer placed seamlessly inside the
/// `DesktopTokens.shellGap` gutter between desktop shell panes.
class _DesktopColumnResizer extends StatefulWidget {
  const _DesktopColumnResizer({
    super.key,
    required this.width,
    required this.onDragDelta,
    this.onDragStart,
    this.onDragEnd,
    this.onDoubleTap,
  });

  final double width;
  final ValueChanged<double> onDragDelta;
  final VoidCallback? onDragStart;
  final VoidCallback? onDragEnd;
  final VoidCallback? onDoubleTap;

  @override
  State<_DesktopColumnResizer> createState() => _DesktopColumnResizerState();
}

class _DesktopColumnResizerState extends State<_DesktopColumnResizer> {
  bool _hovered = false;
  bool _dragging = false;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final active = _hovered || _dragging;
    final animOff = isAnimationsOff ||
        MediaQuery.disableAnimationsOf(context) ||
        !TickerMode.valuesOf(context).enabled;
    final pillColor = _dragging
        ? cs.primary
        : (_hovered
            ? cs.outlineVariant.withValues(alpha: 0.92)
            : Colors.transparent);
    final pillHeight = _dragging ? 64.0 : 44.0;

    return MouseRegion(
      cursor: SystemMouseCursors.resizeColumn,
      onEnter: (_) {
        if (!_hovered) setState(() => _hovered = true);
      },
      onExit: (_) {
        if (_hovered) setState(() => _hovered = false);
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        dragStartBehavior: DragStartBehavior.down,
        onHorizontalDragStart: (_) {
          if (!_dragging) {
            setState(() => _dragging = true);
          }
          widget.onDragStart?.call();
        },
        onHorizontalDragUpdate: (details) {
          if (!_dragging) return;
          widget.onDragDelta(details.delta.dx);
        },
        onHorizontalDragEnd: (_) {
          if (!_dragging) return;
          setState(() => _dragging = false);
          widget.onDragEnd?.call();
        },
        onHorizontalDragCancel: () {
          if (!_dragging) return;
          setState(() => _dragging = false);
          widget.onDragEnd?.call();
        },
        onDoubleTap: widget.onDoubleTap,
        child: SizedBox(
          width: widget.width,
          child: Stack(
            alignment: Alignment.center,
            children: [
              // Permanent crisp 1px architectural hairline between flush panes
              Container(
                width: 1.0,
                color: cs.onSurface.withValues(alpha: 0.085),
              ),
              AnimatedContainer(
                duration: animOff
                    ? Duration.zero
                    : const Duration(milliseconds: 140),
                curve: Curves.easeOutCubic,
                width: 3.0,
                height: pillHeight,
                decoration: BoxDecoration(
                  color: active ? pillColor : Colors.transparent,
                  borderRadius: BorderRadius.circular(999),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
