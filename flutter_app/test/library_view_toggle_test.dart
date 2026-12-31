import 'dart:async';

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
  final ValueNotifier<ShuffleMode> shuffleShown = ValueNotifier(ShuffleMode.off);
  @override
  bool isSuggested(Track t) => false;
  @override
  Track? remoteTrack;
  @override
  final PolyPlayerView player = _StubAudioPlayer();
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
    Duration startAt = Duration.zero,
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
  });

  tearDown(() {
    themePreset.value = defaultThemePresetId;
  });

}
