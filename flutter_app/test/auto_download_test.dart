import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart' show AudioPlayer;
import 'package:waveform/audio.dart' show PolyAudioHandler, PolyPlayerView;
import 'package:waveform/desktop/desktop_library_view.dart'
    show DesktopLibraryView, resetDesktopLibraryMemoryCache;
import 'package:waveform/desktop/desktop_theme_tokens.dart'
    show DesktopNavController;
import 'package:waveform/downloads_page.dart'
    show AutoDownloadControlPanel;
import 'package:waveform/i18n.dart' show appLang;
import 'package:waveform/library_page.dart'
    show FavoritesPage, PlaylistPage, playlistsVersion;
import 'package:waveform/main.dart' as app_main;
import 'package:waveform/offline_manager.dart' show OfflineManager;
import 'package:waveform/player_extras.dart' show favoritesVersion;
import 'package:waveform/src/rust/api/core.dart' show Track;
import 'package:waveform/src/rust/api/library.dart' show PlaylistInfo;
import 'package:waveform/src/rust/frb_generated.dart';
import 'package:waveform/theme.dart'
    show flowDarkPresetId, flowLightPresetId, themePreset;
import 'support/web_core.dart';

class _FakeAutoDownloadCore extends WebRustCore {
  final Map<String, String> settings = {};
  final List<Track> rawFavorites = [];
  final List<PlaylistInfo> storedPlaylists = [];
  final Map<String, Track> downloadedByKey = {};
  final List<String> downloadCalls = [];

  void resetState() {
    settings.clear();
    rawFavorites.clear();
    storedPlaylists.clear();
    downloadedByKey.clear();
    downloadCalls.clear();
  }

  @override
  Future<String?> crateApiLibraryGetSetting({required String key}) async =>
      settings[key];

  @override
  Future<void> crateApiLibrarySetSetting({
    required String key,
    required String value,
  }) async {
    settings[key] = value;
  }

  @override
  Future<List<Track>> crateApiLibraryFavorites() async =>
      List<Track>.of(rawFavorites);

  @override
  Future<List<PlaylistInfo>> crateApiLibraryPlaylists() async =>
      List<PlaylistInfo>.of(storedPlaylists);

  @override
  Future<String> crateApiLibraryDownloadsExport() async {
    final buf = StringBuffer();
    for (final t in downloadedByKey.values) {
      buf.writeln(
        '${t.source}\x1f${t.id}\x1f${t.title}\x1f${t.artist}\x1f${t.artwork ?? ''}\x1f${t.durationSec}',
      );
    }
    return buf.toString();
  }

  @override
  Future<void> crateApiCoreDownload({
    required String source,
    required String id,
  }) async {
    final key = '$source:$id';
    downloadCalls.add(key);
    downloadedByKey.putIfAbsent(
      key,
      () => Track(
        source: source,
        id: id,
        title: id,
        artist: 'Artist',
        artwork: null,
        durationSec: 180,
        url: 'https://example.com/$source/$id',
      ),
    );
  }

  @override
  Future<void> crateApiLibraryRememberDownload({required Track track}) async {
    downloadedByKey['${track.source}:${track.id}'] = track;
  }

  @override
  Future<bool> crateApiCoreIsDownloaded({
    required String source,
    required String id,
  }) async =>
      downloadedByKey.containsKey('$source:$id');

  @override
  Future<(int, double)> crateApiCoreDownloadsSize() async =>
      (downloadedByKey.length, downloadedByKey.length * 3.5);

  @override
  Future<(int, double)> crateApiCoreCacheSize() async => (0, 0.0);
}

class _StubPlayer implements AudioPlayer, PolyPlayerView {
  @override
  bool get playing => false;

  @override
  Stream<bool> get playingStream => const Stream<bool>.empty();

  @override
  int? get currentIndex => null;

  @override
  Stream<int?> get currentIndexStream => const Stream<int?>.empty();

  @override
  Duration get position => Duration.zero;

  @override
  Stream<Duration> get positionStream => const Stream<Duration>.empty();

  @override
  Duration? get duration => null;

  @override
  Stream<Duration?> get durationStream => const Stream<Duration?>.empty();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _StubAutoDownloadAudioHandler extends BaseAudioHandler
    with QueueHandler, SeekHandler
    implements PolyAudioHandler {
  @override
  Track? remoteTrack;
  final _StubPlayer _player = _StubPlayer();

  @override
  PolyPlayerView get player => _player;

  @override
  bool isWave = false;

  @override
  List<Track> tracks = const [];

  @override
  String? loopKey;

  @override
  bool loopOn(Track t) => false;

  @override
  Track? get current => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Track _track(String source, String id, {String title = 'Song'}) => Track(
      source: source,
      id: id,
      title: title,
      artist: 'Artist',
      artwork: null,
      durationSec: 200,
      url: 'https://example.com/$source/$id',
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeAutoDownloadCore fakeCore;

  setUpAll(() {
    fakeCore = _FakeAutoDownloadCore();
    RustLib.initMock(api: fakeCore);
    app_main.audio = _StubAutoDownloadAudioHandler();
  });

  setUp(() {
    fakeCore.resetState();
    appLang.value = 'pt';
    themePreset.value = flowDarkPresetId;
    OfflineManager.instance.resetForTests();
    OfflineManager.instance.autoDebounceDuration =
        const Duration(milliseconds: 25);
    OfflineManager.instance.startupSyncDelay = const Duration(milliseconds: 50);
  });

  tearDown(() {
    OfflineManager.instance.resetForTests();
  });

  group('OfflineManager auto-download persistence & network policy', () {
    test('persists autoOfflineFavs, autoOfflinePlaylists, and autoOfflineWifiOnly', () async {
      final mgr = OfflineManager.instance;
      expect(mgr.autoOfflineFavs.value, isFalse);
      expect(mgr.autoOfflinePlaylists.value, isFalse);
      expect(mgr.autoOfflineWifiOnly.value, isFalse);

      await mgr.setAutoOfflineFavs(true);
      await mgr.setAutoOfflinePlaylists(true);
      await mgr.setAutoOfflineWifiOnly(true);

      expect(fakeCore.settings[OfflineManager.autoFavSettingKey], '1');
      expect(fakeCore.settings[OfflineManager.autoPlaylistsSettingKey], '1');
      expect(fakeCore.settings[OfflineManager.autoWifiOnlySettingKey], '1');

      // Re-initialize from persisted settings (simulating cold restart).
      mgr.resetForTests();
      mgr.startupSyncDelay = const Duration(hours: 1);
      await mgr.init();

      expect(mgr.autoOfflineFavs.value, isTrue);
      expect(mgr.autoOfflinePlaylists.value, isTrue);
      expect(mgr.autoOfflineWifiOnly.value, isTrue);

      // Flipping back to false persists '0'.
      await mgr.setAutoOfflineFavs(false);
      await mgr.setAutoOfflinePlaylists(false);
      await mgr.setAutoOfflineWifiOnly(false);
      expect(fakeCore.settings[OfflineManager.autoFavSettingKey], '0');
      expect(fakeCore.settings[OfflineManager.autoPlaylistsSettingKey], '0');
      expect(fakeCore.settings[OfflineManager.autoWifiOnlySettingKey], '0');
    });

    test('defaults autoOfflineWifiOnly to false when unset', () async {
      final mgr = OfflineManager.instance;
      mgr.startupSyncDelay = const Duration(hours: 1);
      await mgr.init();
      expect(mgr.autoOfflineWifiOnly.value, isFalse);
      mgr.unmeteredWifiOverride = () async => false;
      expect(await mgr.canAutoDownloadNow(), isTrue);
    });
  });

  group('OfflineManager auto-download triggers, deduplication & gating', () {
    test('no-op when both auto-download toggles are OFF', () async {
      final mgr = OfflineManager.instance;
      mgr.startupSyncDelay = const Duration(hours: 1);
      await mgr.init();

      final t1 = _track('soundcloud', 'sc_off_1');
      final t2 = _track('youtube', 'yt_off_2');
      fakeCore.rawFavorites.add(t1);
      fakeCore.storedPlaylists.add(
        PlaylistInfo(id: 'pl1', name: 'Chill', tracks: [t2]),
      );

      await mgr.onTrackAddedToFavorites(t1);
      await mgr.onTrackAddedToPlaylist(t2, playlistName: 'Chill');
      favoritesVersion.value++;
      playlistsVersion.value++;
      await Future<void>.delayed(const Duration(milliseconds: 60));

      expect(fakeCore.downloadCalls, isEmpty);
    });

    test('downloads on favorite add when autoOfflineFavs is ON, skips local & already-downloaded', () async {
      final mgr = OfflineManager.instance;
      mgr.unmeteredWifiOverride = () async => false; // mobile data allowed when wifiOnly == false
      await mgr.setAutoOfflineFavs(true);

      final already = _track('soundcloud', 'sc_already');
      fakeCore.downloadedByKey['soundcloud:sc_already'] = already;
      final localTrack = _track('local', 'local_1');
      final fresh = _track('youtube', 'yt_fresh_fav');

      await mgr.onTrackAddedToFavorites(already);
      await mgr.onTrackAddedToFavorites(localTrack);
      await mgr.onTrackAddedToFavorites(fresh);

      expect(fakeCore.downloadCalls, ['youtube:yt_fresh_fav']);
      // Calling again for same track is deduplicated via updated cache.
      await mgr.onTrackAddedToFavorites(fresh);
      expect(fakeCore.downloadCalls, ['youtube:yt_fresh_fav']);
    });

    test('downloads on playlist add when autoOfflinePlaylists is ON, skips local & already-downloaded', () async {
      final mgr = OfflineManager.instance;
      mgr.unmeteredWifiOverride = () async => false;
      await mgr.setAutoOfflinePlaylists(true);

      final already = _track('youtube', 'yt_done');
      fakeCore.downloadedByKey['youtube:yt_done'] = already;
      final localTrack = _track('local', 'local_pl');
      final t1 = _track('soundcloud', 'sc_pl_1');
      final t2 = _track('youtube', 'yt_pl_2');

      await mgr.onTrackAddedToPlaylist(t1, playlistName: 'Road');
      await mgr.onTracksAddedToPlaylist(
        [already, localTrack, t2],
        playlistName: 'Road',
      );

      expect(fakeCore.downloadCalls, ['soundcloud:sc_pl_1', 'youtube:yt_pl_2']);
    });

    test('favoritesVersion & playlistsVersion listeners trigger debounced syncs', () async {
      final mgr = OfflineManager.instance;
      mgr.startupSyncDelay = const Duration(hours: 1);
      mgr.unmeteredWifiOverride = () async => true;
      await mgr.init();
      await mgr.setAutoOfflineFavs(true);
      await mgr.setAutoOfflinePlaylists(true);

      fakeCore.rawFavorites.add(_track('soundcloud', 'fav_v1'));
      favoritesVersion.value++;
      await Future<void>.delayed(const Duration(milliseconds: 90));
      expect(fakeCore.downloadCalls, contains('soundcloud:fav_v1'));

      fakeCore.storedPlaylists.add(
        PlaylistInfo(
          id: 'p_sync',
          name: 'Night',
          tracks: [
            _track('youtube', 'pl_v1'),
            _track('local', 'skip_local'),
          ],
        ),
      );
      playlistsVersion.value++;
      await Future<void>.delayed(const Duration(milliseconds: 90));
      expect(fakeCore.downloadCalls, contains('youtube:pl_v1'));
      expect(fakeCore.downloadCalls, isNot(contains('local:skip_local')));
    });

    test('Wi-Fi-only gating blocks mobile data and resumes on Wi-Fi or when disabled', () async {
      final mgr = OfflineManager.instance;
      var onWifi = false;
      mgr.unmeteredWifiOverride = () async => onWifi;

      await mgr.setAutoOfflineWifiOnly(true);
      await mgr.setAutoOfflineFavs(true);
      await mgr.setAutoOfflinePlaylists(true);

      final favTrack = _track('soundcloud', 'wifi_fav');
      final plTrack = _track('youtube', 'wifi_pl');
      fakeCore.rawFavorites.add(favTrack);
      fakeCore.storedPlaylists.add(
        PlaylistInfo(id: 'pw', name: 'WifiMix', tracks: [plTrack]),
      );

      // Blocked while on mobile data with Wi-Fi-only enabled.
      await mgr.onTrackAddedToFavorites(favTrack);
      await mgr.onTrackAddedToPlaylist(plTrack, playlistName: 'WifiMix');
      await mgr.syncAutoOfflineFavorites();
      await mgr.syncAutoOfflinePlaylists();
      expect(fakeCore.downloadCalls, isEmpty);

      // Allowed once connected to unmetered Wi-Fi.
      onWifi = true;
      await mgr.onTrackAddedToFavorites(favTrack);
      expect(fakeCore.downloadCalls, ['soundcloud:wifi_fav']);

      // Back to mobile data, disabling Wi-Fi-only resumes playlist sync.
      onWifi = false;
      await mgr.setAutoOfflineWifiOnly(false);
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(fakeCore.downloadCalls, contains('youtube:wifi_pl'));
    });

    test('resetForAccountSwitch cancels pending debounced auto-downloads', () async {
      final mgr = OfflineManager.instance;
      mgr.startupSyncDelay = const Duration(hours: 1);
      mgr.autoDebounceDuration = const Duration(milliseconds: 60);
      await mgr.init();
      await mgr.setAutoOfflineFavs(true);
      await mgr.setAutoOfflinePlaylists(true);

      fakeCore.rawFavorites.add(_track('soundcloud', 'pending_fav'));
      fakeCore.storedPlaylists.add(
        PlaylistInfo(id: 'p_cancel', name: 'CancelMe', tracks: [_track('youtube', 'pending_pl')]),
      );
      favoritesVersion.value++;
      playlistsVersion.value++;

      mgr.resetForAccountSwitch();
      await Future<void>.delayed(const Duration(milliseconds: 110));
      expect(fakeCore.downloadCalls, isEmpty);
    });
  });

  group('Auto-download UI plaques & settings controls', () {
    testWidgets(
      'AutoDownloadControlPanel hides Wi-Fi-only switch on Desktop Windows',
      variant: TargetPlatformVariant.only(TargetPlatform.windows),
      (tester) async {
        await OfflineManager.instance.setAutoOfflineFavs(true);
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark(useMaterial3: true),
            home: const Scaffold(
              body: Padding(
                padding: EdgeInsets.all(16),
                child: AutoDownloadControlPanel(),
              ),
            ),
          ),
        );
        await tester.pump();

        expect(find.text('Download automático das curtidas'), findsOneWidget);
        expect(find.text('Download automático de playlists'), findsOneWidget);
        expect(find.text('Somente por Wi-Fi'), findsNothing);
      },
    );

  });

  group('Per-playlist auto-download selection & persistence', () {
    test('selecting specific playlist IDs downloads ONLY matching playlistId and skips others', () async {
      final mgr = OfflineManager.instance;
      mgr.unmeteredWifiOverride = () async => false;

      final tPeak = _track('soundcloud', 'sc_peak_1', title: 'Peak Track');
      final tOther = _track('youtube', 'yt_other_1', title: 'Other Track');
      final tSynced = _track('soundcloud', 'sc_peak_sync', title: 'Synced Peak');
      final tOtherSync = _track('youtube', 'yt_other_sync', title: 'Other Sync');

      fakeCore.storedPlaylists.addAll([
        PlaylistInfo(id: 'pl_peak', name: 'peak', tracks: [tSynced]),
        PlaylistInfo(id: 'pl_other', name: 'other', tracks: [tOtherSync]),
      ]);

      await mgr.setPlaylistAutoDownload('pl_peak', true);
      await Future<void>.delayed(const Duration(milliseconds: 40));

      expect(mgr.autoOfflinePlaylists.value, isFalse);
      expect(mgr.hasAnyPlaylistAutoDownload, isTrue);
      expect(mgr.isPlaylistAutoDownloadEnabled('pl_peak'), isTrue);
      expect(mgr.isPlaylistAutoDownloadEnabled('pl_other'), isFalse);
      // Startup/toggle sync downloads only tracks in selected playlist.
      expect(fakeCore.downloadCalls, contains('soundcloud:sc_peak_sync'));
      expect(fakeCore.downloadCalls, isNot(contains('youtube:yt_other_sync')));

      fakeCore.downloadCalls.clear();

      // Direct track additions: only pl_peak triggers auto-download.
      await mgr.maybeAutoDownloadPlaylistTrack(tOther, playlistId: 'pl_other');
      await mgr.onTrackAddedToPlaylist(tOther, playlistId: 'pl_other');
      await mgr.onTrackAddedToPlaylist(tOther); // null playlistId falls back to global (false)
      expect(fakeCore.downloadCalls, isEmpty);

      await mgr.maybeAutoDownloadPlaylistTrack(tPeak, playlistId: 'pl_peak');
      expect(fakeCore.downloadCalls, ['soundcloud:sc_peak_1']);
    });

    test('disabling one playlist when global autoOfflinePlaylists is ON converts cleanly to remaining allPlaylistIds', () async {
      final mgr = OfflineManager.instance;
      fakeCore.storedPlaylists.addAll([
        PlaylistInfo(id: 'pl_a', name: 'Alpha', tracks: const []),
        PlaylistInfo(id: 'pl_b', name: 'Beta', tracks: const []),
        PlaylistInfo(id: 'pl_c', name: 'Gamma', tracks: const []),
      ]);

      await mgr.setAutoOfflinePlaylists(true);
      expect(mgr.autoOfflinePlaylists.value, isTrue);
      expect(mgr.isPlaylistAutoDownloadEnabled('pl_a'), isTrue);
      expect(mgr.isPlaylistAutoDownloadEnabled('pl_b'), isTrue);
      expect(mgr.isPlaylistAutoDownloadEnabled('pl_c'), isTrue);

      // Exclude pl_b with explicit allPlaylistIds.
      await mgr.setPlaylistAutoDownload(
        'pl_b',
        false,
        allPlaylistIds: const ['pl_a', 'pl_b', 'pl_c'],
      );

      expect(mgr.autoOfflinePlaylists.value, isFalse);
      expect(fakeCore.settings[OfflineManager.autoPlaylistsSettingKey], '0');
      expect(mgr.autoOfflinePlaylistIds.value, equals({'pl_a', 'pl_c'}));
      expect(mgr.isPlaylistAutoDownloadEnabled('pl_a'), isTrue);
      expect(mgr.isPlaylistAutoDownloadEnabled('pl_b'), isFalse);
      expect(mgr.isPlaylistAutoDownloadEnabled('pl_c'), isTrue);

      // Turn global back ON, then exclude pl_c without passing allPlaylistIds (falls back to playlists()).
      await mgr.setAutoOfflinePlaylists(true);
      await mgr.setPlaylistAutoDownload('pl_c', false);
      expect(mgr.autoOfflinePlaylists.value, isFalse);
      expect(mgr.autoOfflinePlaylistIds.value, equals({'pl_a', 'pl_b'}));
    });

    test('persists auto_download_playlist_ids_v1 across cold reload and prunes deleted playlists', () async {
      final mgr = OfflineManager.instance;
      await mgr.setAutoDownloadPlaylistIds({'pl_2', 'pl_1'});

      expect(fakeCore.settings[OfflineManager.autoPlaylistsSettingKey], '0');
      expect(
        fakeCore.settings[OfflineManager.autoPlaylistIdsSettingKey],
        '["pl_1","pl_2"]',
      );

      // Simulate cold restart.
      mgr.resetForTests();
      mgr.startupSyncDelay = const Duration(hours: 1);
      await mgr.init();

      expect(mgr.autoOfflinePlaylists.value, isFalse);
      expect(mgr.autoOfflinePlaylistIds.value, equals({'pl_1', 'pl_2'}));
      expect(mgr.hasAnyPlaylistAutoDownload, isTrue);
      expect(mgr.isPlaylistAutoDownloadEnabled('pl_1'), isTrue);
      expect(mgr.isPlaylistAutoDownloadEnabled('pl_2'), isTrue);
      expect(mgr.isPlaylistAutoDownloadEnabled('pl_3'), isFalse);

      // Prune deleted playlist ID.
      await mgr.removePlaylistAutoDownloadId('pl_1');
      expect(mgr.autoOfflinePlaylistIds.value, equals({'pl_2'}));
      expect(
        fakeCore.settings[OfflineManager.autoPlaylistIdsSettingKey],
        '["pl_2"]',
      );

      // Master switch OFF clears remaining selection cleanly.
      await mgr.setAutoOfflinePlaylists(false);
      expect(mgr.hasAnyPlaylistAutoDownload, isFalse);
      expect(mgr.autoOfflinePlaylistIds.value, isEmpty);
      expect(fakeCore.settings[OfflineManager.autoPlaylistIdsSettingKey], '');
    });

    testWidgets(
      'AutoDownloadControlPanel opens playlist picker, selects specific playlists, and updates dynamic subtitle',
      variant: TargetPlatformVariant.only(TargetPlatform.windows),
      (tester) async {
        themePreset.value = flowDarkPresetId;
        fakeCore.storedPlaylists.addAll([
          PlaylistInfo(id: 'pl_1', name: 'peak', tracks: [_track('soundcloud', 's1')]),
          PlaylistInfo(id: 'pl_2', name: 'чота крутое', tracks: const []),
          PlaylistInfo(id: 'pl_3', name: 'Madrugada', tracks: const []),
        ]);

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark(useMaterial3: true),
            home: const Scaffold(
              backgroundColor: Color(0xFF000000),
              body: Padding(
                padding: EdgeInsets.all(16),
                child: AutoDownloadControlPanel(),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Baixar faixas ao adicionar à playlist'), findsOneWidget);
        expect(find.text('Escolher playlists'), findsOneWidget);

        // Open picker via sub-row.
        await tester.tap(find.byKey(const ValueKey('auto_download_panel_pick_playlists')));
        await tester.pumpAndSettle();

        expect(find.text('Todas as playlists'), findsOneWidget);
        expect(find.text('peak'), findsOneWidget);
        expect(find.text('чота крутое'), findsOneWidget);

        // Pick 2 specific playlists.
        await tester.tap(find.byKey(const ValueKey('auto_dl_picker_item_pl_1')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('auto_dl_picker_item_pl_2')));
        await tester.pumpAndSettle();

        // Close picker.
        await tester.tap(find.text('Concluído'));
        await tester.pumpAndSettle();

        expect(OfflineManager.instance.autoOfflinePlaylists.value, isFalse);
        expect(OfflineManager.instance.autoOfflinePlaylistIds.value, equals({'pl_1', 'pl_2'}));
        expect(find.text('Selecionadas: peak, чота крутое'), findsOneWidget);

        // Select 3rd playlist -> switches to count subtitle.
        await OfflineManager.instance.setPlaylistAutoDownload('pl_3', true);
        await tester.pumpAndSettle();
        expect(find.text('Playlists selecionadas: 3'), findsOneWidget);

        // Turning master switch OFF clears specific selection.
        await tester.tap(find.byKey(const ValueKey('auto_download_panel_playlists_switch')));
        await tester.pumpAndSettle();
        expect(OfflineManager.instance.hasAnyPlaylistAutoDownload, isFalse);
        expect(find.text('Baixar faixas ao adicionar à playlist'), findsOneWidget);
      },
    );

    testWidgets(
      'Playlist picker shows empty state when user has no playlists yet',
      variant: TargetPlatformVariant.only(TargetPlatform.windows),
      (tester) async {
        themePreset.value = flowDarkPresetId;
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark(useMaterial3: true),
            home: const Scaffold(
              body: Padding(
                padding: EdgeInsets.all(16),
                child: AutoDownloadControlPanel(),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const ValueKey('auto_download_panel_pick_playlists')));
        await tester.pumpAndSettle();

        expect(find.text('Todas as playlists'), findsOneWidget);
        expect(find.text('Ainda não há playlists'), findsOneWidget);
      },
    );
  });

  group('Favorites & Playlist pages: auto-download inside ⋮ menu + Flow monochrome controls', () {
    testWidgets(
      'FavoritesPage removes inline AutoDownloadPlaque, declutters AppBar to 🔍 + ⋮, uses Flow monochrome circles, and toggles auto-download live in ⋮ menu',
      variant: TargetPlatformVariant.only(TargetPlatform.windows),
      (tester) async {
        themePreset.value = flowLightPresetId;
        final sampleFavs = [
          _track('soundcloud', 'f1', title: 'Hurt Me (speed up)'),
          _track('youtube', 'f2', title: 'Antarctica'),
        ];
        fakeCore.rawFavorites.addAll(sampleFavs);

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.light(useMaterial3: true),
            home: FavoritesPage(favoritesLoader: () async => sampleFavs),
          ),
        );
        await tester.pumpAndSettle();

        // Inline banner is gone!
        // AppBar is clean: no inline palette or pin buttons, only search + ⋮
        expect(find.descendant(of: find.byType(AppBar), matching: find.byIcon(Icons.palette_outlined)), findsNothing);
        expect(find.descendant(of: find.byType(AppBar), matching: find.byIcon(Icons.push_pin_outlined)), findsNothing);
        expect(find.byKey(const ValueKey('favorites_more_btn')), findsOneWidget);

        // Flow Paper monochrome action buttons: solid obsidian Play + 1px hairline ghost Shuffle
        final playBtn = tester.widget<IconButton>(find.byKey(const ValueKey('favorites_play_btn')));
        expect(
          playBtn.style?.backgroundColor?.resolve(const <WidgetState>{}),
          const Color(0xFF101012),
        );
        final shuffleBtn = tester.widget<IconButton>(find.byKey(const ValueKey('favorites_shuffle_btn')));
        expect(
          shuffleBtn.style?.backgroundColor?.resolve(const <WidgetState>{}),
          Colors.transparent,
        );
        expect(
          shuffleBtn.style?.side?.resolve(const <WidgetState>{})?.width,
          1.0,
        );

        // Open ⋮ menu -> verify live auto-download toggle + Cover + Pin
        await tester.tap(find.byKey(const ValueKey('favorites_more_btn')));
        await tester.pumpAndSettle();

        expect(find.text('Download automático das curtidas'), findsOneWidget);
        expect(find.text('Aparência do bloco'), findsOneWidget);
        expect(find.text('Fixar'), findsOneWidget);
        expect(OfflineManager.instance.autoOfflineFavs.value, isFalse);

        await tester.tap(find.byKey(const ValueKey('favorites_menu_auto_download_switch')));
        await tester.pumpAndSettle();
        expect(OfflineManager.instance.autoOfflineFavs.value, isTrue);
        expect(fakeCore.settings[OfflineManager.autoFavSettingKey], '1');
      },
    );

    testWidgets(
      'PlaylistPage removes inline AutoDownloadPlaque, declutters AppBar to 🔍 + ⋮, and toggles per-playlist auto-download live in ⋮ menu',
      variant: TargetPlatformVariant.only(TargetPlatform.windows),
      (tester) async {
        themePreset.value = flowDarkPresetId;
        fakeCore.storedPlaylists.addAll([
          PlaylistInfo(
            id: 'pl_flow_1',
            name: 'наши дыхания',
            tracks: [_track('soundcloud', 's1', title: 'наши дыхания (speed up)')],
          ),
          PlaylistInfo(id: 'pl_flow_2', name: 'Other', tracks: const []),
        ]);

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark(useMaterial3: true),
            home: const PlaylistPage(id: 'pl_flow_1'),
          ),
        );
        await tester.pumpAndSettle();

        // Inline banner removed & top bar decluttered
        expect(find.descendant(of: find.byType(AppBar), matching: find.byIcon(Icons.photo_camera_outlined)), findsNothing);
        expect(find.descendant(of: find.byType(AppBar), matching: find.byIcon(Icons.share_rounded)), findsNothing);
        expect(find.descendant(of: find.byType(AppBar), matching: find.byIcon(Icons.delete_outline_rounded)), findsNothing);
        expect(find.byKey(const ValueKey('playlist_more_btn')), findsOneWidget);

        // Open ⋮ menu -> toggle per-playlist auto-download live
        await tester.tap(find.byKey(const ValueKey('playlist_more_btn')));
        await tester.pumpAndSettle();

        expect(find.text('Download automático desta playlist'), findsOneWidget);
        expect(find.text('Alterar capa'), findsOneWidget);
        expect(find.text('Compartilhar'), findsOneWidget);
        expect(find.text('Excluir playlist'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('playlist_menu_auto_download_switch')));
        await tester.pumpAndSettle();
        expect(OfflineManager.instance.isPlaylistAutoDownloadEnabled('pl_flow_1'), isTrue);
        expect(OfflineManager.instance.isPlaylistAutoDownloadEnabled('pl_flow_2'), isFalse);
      },
    );

    testWidgets(
      'DesktopLibraryView removes inline AutoDownloadPlaque and exposes auto-download toggle inside ⋯ collection menu',
      variant: TargetPlatformVariant.only(TargetPlatform.windows),
      (tester) async {
        resetDesktopLibraryMemoryCache();
        themePreset.value = flowDarkPresetId;
        fakeCore.rawFavorites.add(_track('soundcloud', 'df1', title: 'Track 1'));
        final nav = DesktopNavController();
        addTearDown(nav.dispose);

        await tester.binding.setSurfaceSize(const Size(1200, 800));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark(useMaterial3: true),
            home: Scaffold(
              backgroundColor: const Color(0xFF000000),
              body: DesktopLibraryView(nav: nav, favoritesOnly: true),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('desktop_collection_more_btn')), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('desktop_collection_more_btn')));
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('desktop_collection_menu_auto_dl')), findsOneWidget);
        expect(find.text('Download automático das curtidas'), findsOneWidget);
        expect(OfflineManager.instance.autoOfflineFavs.value, isFalse);

        await tester.tap(find.byKey(const ValueKey('desktop_collection_menu_auto_dl')));
        await tester.pumpAndSettle();
        expect(OfflineManager.instance.autoOfflineFavs.value, isTrue);
      },
    );
  });
}
