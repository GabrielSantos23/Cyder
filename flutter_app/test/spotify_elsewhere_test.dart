import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart' show LoopMode;
import 'package:waveform/audio.dart';
import 'package:waveform/desktop/win_just_audio.dart';
import 'package:waveform/spotify_mode.dart';
import 'package:waveform/src/rust/api/core.dart' show Track;
import 'package:waveform/src/rust/api/spotify.dart';
import 'package:waveform/src/rust/frb_generated.dart' show RustLib;

import 'support/web_core.dart' show WebRustCore;

final _sent = <String>[];

class _Core extends WebRustCore {
  @override
  Future<Track> crateApiCoreTrackFromLink({
    required String source,
    required String id,
    required String title,
    required String artist,
    String? artwork,
  }) async =>
      Track(source: source, id: id, title: title, artist: artist, artwork: artwork, durationSec: 0, url: 'http://127.0.0.1:1/$id');

  @override
  Future<void> crateApiSpotifySpotifyControl({
    required String deviceId,
    required String command,
    int? value,
  }) async =>
      _sent.add([deviceId, command, ?value].join(' '));

  @override
  Future<void> crateApiSpotifySpotifySetVolume({required String deviceId, required double volume}) async =>
      _sent.add('$deviceId volume $volume');
}

class _Engine implements WinAudioBridge {
  bool playing = false;
  @override
  Future<double> load(int deck, String url, double pos) async => 180;
  @override
  Future<void> play(int deck) async => playing = true;
  @override
  Future<void> pause(int deck) async => playing = false;
  @override
  Future<void> stop(int deck) async => playing = false;
  @override
  Future<WinAudioDeckSnapshot> poll(int deck) async => WinAudioDeckSnapshot(
      playing: playing, completed: false, loading: false, positionSec: 10, durationSec: 180);
  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}

Future<void> _report({bool shuffle = false, bool repeat = false, bool repeatOne = false, bool playing = true, String title = 'Telegrama', double position = 128, bool active = true}) {
  spotifyPlayback.value = SpotifyPlayback(
    devices: [SpotifyDevice(id: 'phone', name: 'iPhone', kind: 'phone', active: active, volume: 0.25)],
    playing: playing,
    uri: 'spotify:track:$title',
    title: title,
    artist: 'Zeca Baleiro',
    durationSec: 266,
    positionSec: position,
    shuffle: shuffle,
    repeat: repeat,
    repeatOne: repeatOne,
  );
  return Future<void>.delayed(const Duration(milliseconds: 60));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('smart shuffle puts a suggestion after every third song', () {
    Track t(String id) => Track(source: 's', id: id, title: id, artist: 'A', durationSec: 1, url: '');
    List<String> mix(int songs, int more) => [
          for (final x in mixSuggestions(
              [for (var i = 0; i < songs; i++) t('$i')], [for (var i = 0; i < more; i++) t('+$i')]))
            x.id,
        ];
    expect(mix(7, 9), ['0', '1', '2', '+0', '3', '4', '5', '+1', '6']);
    expect(mix(7, 1), ['0', '1', '2', '+0', '3', '4', '5', '6']);
    expect(mix(0, 3), isEmpty);
  });

  test('the player shows and controls what the phone plays', () async {
    RustLib.initMock(api: _Core());
    final engine = _Engine();
    registerWindowsJustAudio(bridge: engine);
    final audio = PolyAudioHandler();
    audio.masterVolume.value = 0.8;

    await _report(playing: false);
    expect(audio.current, isNull, reason: 'a phone left paused is not shown');

    await _report();
    expect(audio.current?.title, 'Telegrama');
    expect(audio.player.playing, isTrue);
    expect(audio.player.position.inSeconds, 128);
    expect(audio.player.duration, const Duration(seconds: 266));
    expect(audio.masterVolume.value, 0.25, reason: "the control shows the phone's volume");

    await audio.pause();
    expect(audio.player.playing, isFalse, reason: 'at once, before the phone answers');
    await _report(playing: false);
    expect(audio.current?.title, 'Telegrama', reason: 'it can be resumed from here');
    await audio.play();
    await audio.seek(const Duration(seconds: 60));
    expect(audio.player.position.inSeconds, 60);
    await audio.skipToNext();
    await audio.skipToPrevious();
    await audio.setMasterVolume(0.4);
    await audio.setMasterVolume(0.5);
    await Future<void>.delayed(const Duration(milliseconds: 250));
    expect(_sent, [
      'phone pause',
      'phone resume',
      'phone seek_to 60000',
      'phone skip_next',
      'phone skip_prev',
      'phone volume 0.5',
    ]);
    await _report(title: 'Samurai', position: 0);
    expect(audio.current?.title, 'Samurai');

    // Shuffle and repeat are the phone's own.
    _sent.clear();
    await audio.cycleShuffle();
    await audio.cycleRepeat();
    await _report(title: 'Samurai', shuffle: true, repeat: true);
    expect(audio.shuffleShown.value, ShuffleMode.on);
    expect(audio.player.loopMode, LoopMode.all);
    await audio.cycleShuffle();
    await audio.cycleRepeat();
    await _report(title: 'Samurai', repeatOne: true);
    expect(audio.player.loopMode, LoopMode.one);
    await audio.cycleRepeat();
    expect(_sent, [
      'phone set_shuffling_context 1',
      'phone set_repeating_context 1',
      'phone set_shuffling_context 0',
      'phone set_repeating_track 1',
      'phone set_repeating_track 0',
      'phone set_repeating_context 0',
    ]);

    // The app's own music silences the phone and comes back with its own volume.
    _sent.clear();
    const local = Track(source: 'youtube', id: 'a', title: 'Local', artist: 'A', durationSec: 180, url: 'https://x/a');
    await audio.playList([local], 0);
    await _report(title: 'Samurai', position: 1);
    expect((audio.current?.title, engine.playing), ('Local', true));
    expect(_sent, ['phone pause']);
    expect(audio.masterVolume.value, 0.8);
    await _report(playing: false);
    await _report(title: 'Fora Da Lei');
    expect(audio.current?.title, 'Local', reason: 'the phone does not cut the app off');

    await audio.pause();
    await _report(title: 'Dois Beijinhos');
    expect(audio.current?.title, 'Dois Beijinhos');
    await _report(active: false, playing: false);
    expect(audio.current?.title, 'Local', reason: 'the phone went away');
    expect(audio.masterVolume.value, 0.8);
  });
}
