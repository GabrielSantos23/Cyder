import 'dart:async';
import 'dart:convert';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:waveform/audio.dart';
import 'package:waveform/i18n.dart';
import 'package:waveform/main.dart' show audio;
import 'package:waveform/src/rust/api/core.dart';
import 'package:waveform/src/rust/api/library.dart';
import 'package:waveform/src/rust/frb_generated.dart';
import 'package:waveform/theme.dart' show defaultThemePresetId, themePreset;
import 'package:waveform/tile_order.dart';
import 'package:waveform/wave_feedback.dart';
import 'support/web_core.dart';

const List<Track> _testTracks = [
  Track(
    source: 'soundcloud',
    id: 'sc-1',
    title: 'Судно',
    artist: 'Молчат Дома',
    artwork: null,
    durationSec: 215,
    url: 'http://127.0.0.1:0/sc-1',
  ),
  Track(
    source: 'youtube',
    id: 'yt-2',
    title: 'Heaven or Las Vegas',
    artist: 'Cocteau Twins',
    artwork: null,
    durationSec: 298,
    url: 'http://127.0.0.1:0/yt-2',
  ),
  Track(
    source: 'bandcamp',
    id: 'bc-3',
    title: 'На заре',
    artist: 'Альянс',
    artwork: null,
    durationSec: 342,
    url: 'http://127.0.0.1:0/bc-3',
  ),
  Track(
    source: 'local',
    id: 'loc-4',
    title: 'Ночной бит',
    artist: 'Poly',
    artwork: null,
    durationSec: 120,
    url: 'http://127.0.0.1:0/loc-4',
  ),
];

class _StubAudioPlayer implements AudioPlayer, PolyPlayerView {
  @override
  Stream<Duration> get positionStream => const Stream<Duration>.empty();
  @override
  Stream<bool> get playingStream => const Stream<bool>.empty();
  @override
  Duration? get duration => const Duration(seconds: 215);
  @override
  Duration get position => Duration.zero;
  @override
  Duration get bufferedPosition => Duration.zero;
  @override
  bool get playing => false;
  @override
  int? get currentIndex => 0;
  @override
  double get speed => 1.0;
  @override
  LoopMode get loopMode => LoopMode.off;
  @override
  bool get hasNext => false;
  @override
  bool get hasPrevious => false;
  @override
  Future<void> play() async {}
  @override
  Future<void> pause() async {}
  @override
  Future<void> stop() async {}
  @override
  Future<void> seek(Duration? position, {int? index}) async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _StubAudioHandler extends BaseAudioHandler
    with QueueHandler, SeekHandler
    implements PolyAudioHandler {
  @override
  Track? remoteTrack;
  @override
  final PolyPlayerView player = _StubAudioPlayer();
  @override
  RoomLink? room;
  @override
  int windowStart = 0;
  @override
  int get globalIndex => 0;
  @override
  List<Track> get queueFromWindow => tracks;
  @override
  List<Track> tracks = List<Track>.of(_testTracks);
  @override
  Track? get current => tracks.isEmpty ? null : tracks.first;
  @override
  DateTime? sleepAt;
  @override
  int? sleepAfterTracks;
  @override
  set messenger(ScaffoldMessengerState? m) {}
  @override
  int fadeSec = 0;
  @override
  bool isWave = false;
  @override
  final ValueNotifier<bool> shuffleOn = ValueNotifier<bool>(false);
  @override
  final ValueNotifier<bool> fast = ValueNotifier<bool>(false);
  @override
  String? loopKey;
  @override
  bool loopOn(Track t) => loopKey == '${t.source}:${t.id}';
  @override
  Future<void> playList(
    List<Track> list,
    int index, {
    Future<List<Track>> Function()? more,
    bool remote = false,
    bool wave = false,
    bool? shuffle,
    bool applySourceOverrides = true,
  }) async {
    tracks = List<Track>.of(list);
    isWave = wave;
    if (shuffle != null) shuffleOn.value = shuffle;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _TestLibraryCore extends WebRustCore {
  final Map<String, String> settings = {'import_offered': '1'};
  final Set<String> downloadedKeys = {'youtube:yt-2'};

  @override
  Future<String?> crateApiLibraryGetSetting({required String key}) async => settings[key];

  @override
  Future<void> crateApiLibrarySetSetting({
    required String key,
    required String value,
  }) async {
    settings[key] = value;
  }

  @override
  Future<List<Track>> crateApiLibraryFavorites() async => _testTracks;

  @override
  Future<List<PlaylistInfo>> crateApiLibraryPlaylists() async => [
        PlaylistInfo(
          id: 'pl-alpha',
          name: 'Пост-панк волна',
          tracks: [_testTracks[0], _testTracks[2]],
        ),
        PlaylistInfo(
          id: 'pl-beta',
          name: 'Dream pop',
          tracks: [_testTracks[1]],
        ),
        PlaylistInfo(
          id: 'pl-gamma',
          name: 'Пустой плейлист',
          tracks: const [],
        ),
      ];

  @override
  Future<bool> crateApiCoreIsDownloaded({
    required String source,
    required String id,
  }) async =>
      downloadedKeys.contains('$source:$id');

  @override
  Future<Stats> crateApiLibraryStats() async =>
      const Stats(plays: 120, hours: 8.5, topArtist: 'Молчат Дома');

  @override
  Future<List<(String, int)>> crateApiLibraryTopArtists({required int limit}) async => const [
        ('Молчат Дома', 50),
      ];
}

void main() {
  late _TestLibraryCore fakeCore;

  setUpAll(() {
    fakeCore = _TestLibraryCore();
    RustLib.initMock(api: fakeCore);
    audio = _StubAudioHandler();
  });

  setUp(() {
    appLang.value = 'pt';
    themePreset.value = 'obsidian_violet';
    fakeCore.settings
      ..clear()
      ..['import_offered'] = '1';
    TileOrder.instance.resetForTest();
    WaveFeedback.clear();
  });

  tearDown(() {
    themePreset.value = defaultThemePresetId;
  });

  test('TileOrder sync JSON round-trips view mode and preserves extra web fields', () async {
    await TileOrder.instance.setFavVisual(icon: 'bolt', style: '#3b82f6');
    await TileOrder.instance.setView('list');

    final exported = jsonDecode(TileOrder.instance.exportSyncJson()) as Map<String, dynamic>;
    expect(exported['view'], 'list');
    expect((exported['fav'] as Map)['icon'], 'bolt');

    // Simulate incoming payload from Web with view='grid' and an extra unknown top-level field.
    final webPayload = jsonEncode({
      'order': ['pl-alpha', favTileId],
      'pinned': ['pl-alpha'],
      'fav': {'icon': 'diamond', 'style': 'emerald', 'cover': ''},
      'covers': {'pl-alpha': 'https://music.polyhrome.online/avatars/c1.jpg'},
      'view': 'grid',
      'web_custom_meta': {'compact': true},
    });

    await TileOrder.instance.importSyncJson(webPayload);
    expect(TileOrder.instance.view, 'grid');
    expect(TileOrder.instance.isListView, isFalse);
    expect(TileOrder.instance.favIcon, 'diamond');
    expect(TileOrder.instance.favStyle, 'emerald');
    expect(fakeCore.settings['tiles_view'], 'grid');

    // Flipping back to 'list' on mobile must preserve web_custom_meta on export!
    await TileOrder.instance.setView('list');
    final reExported = jsonDecode(TileOrder.instance.exportSyncJson()) as Map<String, dynamic>;
    expect(reExported['view'], 'list');
    expect(reExported['web_custom_meta'], equals({'compact': true}));
    expect(reExported['pinned'], equals(['pl-alpha']));

    // Backward compatibility: older payload without 'view' keeps existing view.
    await TileOrder.instance.importSyncJson(jsonEncode({
      'order': [favTileId, 'pl-alpha'],
    }));
    expect(TileOrder.instance.view, 'list');
  });

  test('WaveFeedback.claim prevents duplicate skip dispatch across concurrent wave & feedback calls', () {
    WaveFeedback.note('soundcloud', 'sc-1', 'Судно', 'Молчат Дома', 'skip', inWave: true);

    final firstClaim = WaveFeedback.claim();
    expect(firstClaim, hasLength(1));

    // Concurrent caller while first HTTP call is in-flight gets empty claim, preventing double-skip!
    final secondClaim = WaveFeedback.claim();
    expect(secondClaim, isEmpty);

    // New event arriving while first is in-flight can be claimed independently.
    WaveFeedback.note('youtube', 'yt-2', 'Heaven or Las Vegas', 'Cocteau Twins', 'like', inWave: true);
    final thirdClaim = WaveFeedback.claim();
    expect(thirdClaim, hasLength(1));
    expect(thirdClaim.single['id'], 'yt-2');

    // Releasing a failed batch makes it claimable again; consuming removes only completed events.
    WaveFeedback.release(firstClaim);
    WaveFeedback.consume(thirdClaim);
    final retryClaim = WaveFeedback.claim();
    expect(retryClaim, hasLength(1));
    expect(retryClaim.single['id'], 'sc-1');

    WaveFeedback.consume(retryClaim);
    expect(WaveFeedback.peek(), isEmpty);
  });

}
