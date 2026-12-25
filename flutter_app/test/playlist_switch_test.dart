import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:waveform/audio.dart';
import 'package:waveform/desktop/win_just_audio.dart';
import 'package:waveform/src/rust/api/core.dart' show Track;
import 'package:waveform/src/rust/frb_generated.dart' show RustLib;

import 'support/web_core.dart' show WebRustCore;

class _Core extends WebRustCore {
  final saved = <Map<String, dynamic>>[];

  @override
  Future<void> crateApiLibrarySetSetting({required String key, required String value}) async {
    if (key == lastPlaybackSettingKey) saved.add(jsonDecode(value) as Map<String, dynamic>);
  }
}

/// Takes [loadTime] to open a song, as the network does.
class _SlowEngine implements WinAudioBridge {
  Duration loadTime = Duration.zero;
  final loaded = <String>[];
  bool playing = false;

  @override
  Future<double> load(int deck, String url, double pos) async {
    loaded.add(url.split('/').last);
    await Future<void>.delayed(loadTime);
    return 180;
  }

  @override
  Future<void> play(int deck) async => playing = true;
  @override
  Future<void> pause(int deck) async => playing = false;
  @override
  Future<void> stop(int deck) async => playing = false;
  @override
  Future<WinAudioDeckSnapshot> poll(int deck) async => WinAudioDeckSnapshot(
      playing: playing, completed: false, loading: false, positionSec: 1, durationSec: 180);
  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}

List<Track> _playlist(String name, int n) => [
      for (var i = 0; i < n; i++)
        Track(
          source: 'youtube',
          id: '$name$i',
          title: '$name$i',
          artist: 'A',
          durationSec: 180,
          url: 'http://127.0.0.1:1/$name$i',
        ),
    ];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final core = _Core();
  setUpAll(() => RustLib.initMock(api: core));

  test('switching playlists far into one starts the other as chosen', () async {
    final engine = _SlowEngine();
    registerWindowsJustAudio(bridge: engine);
    final audio = PolyAudioHandler();

    await audio.playList(_playlist('a', 60), 0);
    for (var i = 0; i < 40; i++) {
      await audio.skipToNext();
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    await Future<void>.delayed(const Duration(milliseconds: 400));
    core.saved.clear();
    engine.loaded.clear();

    engine.loadTime = const Duration(milliseconds: 700);
    final shown = <String?>[];
    final sub = audio.mediaItem.listen((m) => shown.add(m?.title));
    await Future<void>.delayed(Duration.zero);
    shown.clear();
    await audio.playList(_playlist('b', 30), 0, shuffle: true);
    await Future<void>.delayed(const Duration(milliseconds: 500));

    final first = audio.tracks.first.title;
    expect(engine.loaded, [first]);
    expect(shown.toSet(), {first});
    expect(audio.queueFromWindow, hasLength(30));
    for (final s in core.saved) {
      expect((s['tracks'] as List)[s['idx'] as int]['t'], first);
    }
    await sub.cancel();
    await audio.pause();
  });

  test('a long shuffled session always shows the song that plays', () async {
    final engine = _SlowEngine();
    registerWindowsJustAudio(bridge: engine);
    final audio = PolyAudioHandler();
    await audio.playList(_playlist('c', 30), 0, shuffle: true);
    final shown = <String>[];
    final sub = audio.mediaItem.listen((m) => shown.add(m!.title));
    engine.loaded.clear();
    await Future<void>.delayed(Duration.zero);
    shown.clear();
    for (var i = 0; i < 150; i++) {
      await audio.skipToNext();
      await Future<void>.delayed(const Duration(milliseconds: 5));
      expect(audio.current?.title, engine.loaded.last);
    }
    expect(engine.loaded, hasLength(150));
    final changes = [
      for (final (i, t) in shown.indexed)
        if (i == 0 || t != shown[i - 1]) t,
    ];
    expect(changes, engine.loaded);
    expect(audio.tracks.length, lessThan(110), reason: 'the played songs are dropped');
    await sub.cancel();
    await audio.pause();
  });
}
