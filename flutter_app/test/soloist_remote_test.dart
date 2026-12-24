import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart' show LoopMode;
import 'package:waveform/audio.dart';
import 'package:waveform/desktop/soloist.dart';
import 'package:waveform/desktop/win_just_audio.dart';
import 'package:waveform/src/rust/api/core.dart' show Track;
import 'package:waveform/src/rust/frb_generated.dart' show RustLib;

import 'support/web_core.dart' show WebRustCore;

class _LoopbackOverrides extends HttpOverrides {}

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

/// Answers like the real program: it plays one song, and after its end
/// goes on to one of its own choice.
class _FakeSoloist {
  _FakeSoloist(this.ws) {
    ws.listen((m) => _on(jsonDecode(m as String) as Map<String, dynamic>));
  }
  final WebSocket ws;
  final played = <String>[];
  String uri = '';
  String status = 'idle';
  int pos = 0;

  void _on(Map<String, dynamic> c) {
    switch (c['command']) {
      case 'play':
        if (c['uri'] != null) {
          ws.add(jsonEncode({'type': 'playback_state', 'status': 'playing', 'is_active': true, 'item': {}}));
          uri = c['uri'] as String;
          pos = 0;
          played.add(uri.split(':').last.substring(21));
        }
        status = 'playing';
      case 'pause':
        status = 'paused';
      case 'seek':
        pos = c['position_ms'] as int;
      case 'get_state':
        break;
      default:
        return;
    }
    report();
  }

  void report() => ws.add(jsonEncode({
        'type': 'playback_state',
        'status': status,
        'is_active': true,
        'item': {
          'uri': uri,
          'decorations': {
            'identity': {'name': uri},
            'playback': {'duration_ms': 100000},
          },
        },
        'position': {'position_ms': pos, 'speed': 1},
      }));

  Future<void> finish() async {
    pos = 99500;
    report();
    await _wait(150);
    uri = 'spotify:track:autoplay00000000000000';
    pos = 0;
    report();
    await _wait(500);
  }
}

Future<void> _wait(int ms) => Future<void>.delayed(Duration(milliseconds: ms));

Track _song(int n) {
  final id = '${'0' * 21}$n';
  return Track(
    source: 'spotify',
    id: id,
    title: 'Song $n',
    artist: 'A',
    durationSec: 100,
    url: 'http://127.0.0.1:1/t/k/spotify/${id.codeUnits.map((c) => c.toRadixString(16)).join()}',
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    HttpOverrides.global = _LoopbackOverrides();
    RustLib.initMock(api: _Core());
  });

  test('a queue of Spotify songs behaves like any other queue', () async {
    final server = await HttpServer.bind('127.0.0.1', 0);
    final socket = Completer<WebSocket>();
    server.transform(WebSocketTransformer()).listen(socket.complete);
    final svc = SoloistService.instance;
    registerWindowsJustAudio(bridge: SoloistBridge(_Engine(), svc));
    final audio = PolyAudioHandler();
    await svc.connect(Uri.parse('ws://127.0.0.1:${server.port}'));
    final spotify = _FakeSoloist(await socket.future);
    spotify.ws.add(jsonEncode({'type': 'auth_state', 'logged_in': true, 'is_active': true}));
    await _wait(80);

    await audio.playList([_song(1), _song(2), _song(3)], 0);
    await _wait(500);
    expect(spotify.played, ['1']);
    expect(spotify.status, 'playing');
    expect(audio.player.duration, const Duration(seconds: 100));

    await audio.seek(const Duration(seconds: 40));
    await _wait(200);
    expect(spotify.pos, 40000);
    expect(audio.player.position.inSeconds, inInclusiveRange(39, 41));

    await audio.pause();
    await _wait(200);
    expect(spotify.status, 'paused');
    await audio.play();
    await _wait(700);
    expect((spotify.status, audio.player.playing), ('playing', true));
    expect(spotify.played, ['1'], reason: 'resuming does not restart the song');

    await spotify.finish();
    expect(spotify.played, ['1', '2'], reason: 'the queue goes on');
    expect(audio.current?.title, 'Song 2');
    expect(audio.remoteTrack, isNull, reason: "Soloist's own choice is not shown");

    await audio.skipToNext();
    await _wait(500);
    expect((spotify.played.last, audio.current?.title), ('3', 'Song 3'));
    await audio.skipToPrevious();
    await _wait(500);
    expect((spotify.played.last, audio.current?.title), ('2', 'Song 2'));

    await audio.player.setLoopMode(LoopMode.one);
    await spotify.finish();
    expect(spotify.played, ['1', '2', '3', '2', '2'], reason: 'repeats the song');
    expect(audio.player.playing, isTrue);

    await audio.player.setLoopMode(LoopMode.off);
    await audio.skipToQueueItem(2);
    await _wait(500);
    await spotify.finish();
    expect(spotify.played, ['1', '2', '3', '2', '2', '3'], reason: 'the queue ends');
    expect(spotify.status, 'paused');
    expect(audio.remoteTrack, isNull);

    await svc.stop();
    await server.close(force: true);
  });

  test('the player shows and controls what another Spotify app plays here', () async {
    await _wait(1600); // The shared service still settles from the test before.
    final sent = <Map<String, dynamic>>[];
    final server = await HttpServer.bind('127.0.0.1', 0);
    final socket = Completer<WebSocket>();
    server.transform(WebSocketTransformer()).listen((ws) {
      ws.listen((m) => sent.add(jsonDecode(m as String) as Map<String, dynamic>));
      socket.complete(ws);
    });
    final svc = SoloistService.instance;
    final engine = _Engine();
    registerWindowsJustAudio(bridge: SoloistBridge(engine, svc));
    final audio = PolyAudioHandler();
    await svc.connect(Uri.parse('ws://127.0.0.1:${server.port}'));
    final peer = await socket.future;
    Future<void> emit(Map<String, Object?> e) async {
      peer.add(jsonEncode(e));
      await Future<void>.delayed(const Duration(milliseconds: 80));
    }

    Future<void> state(String status, int ms) => emit({
          'type': 'playback_state',
          'status': status,
          'is_active': true,
          'item': {
            'uri': 'spotify:track:4fQMGlCawbTkH9yPPZ49kP',
            'decorations': {
              'identity': {'name': 'Green Onions'},
              'playback': {'duration_ms': 175000},
            },
          },
          'position': {'position_ms': ms, 'speed': 1},
        });
    String last() => '${sent.lastWhere((c) => c['command'] != 'get_state')['command']}';

    const local = Track(source: 'youtube', id: 'a', title: 'Local', artist: 'A', durationSec: 180, url: 'https://x/a');
    await audio.playList([local], 0);
    expect(audio.player.playing, isTrue);
    await emit({'type': 'auth_state', 'logged_in': true, 'is_active': true});

    final positions = <Duration>[];
    final sub = audio.player.positionStream.listen(positions.add);
    await state('playing', 80000);
    await Future<void>.delayed(const Duration(milliseconds: 600));
    expect(audio.current?.title, 'Green Onions');
    expect(audio.mediaItem.value?.title, 'Green Onions');
    expect(audio.playbackState.value.playing, isTrue);
    expect(audio.player.duration, const Duration(seconds: 175));
    expect(engine.playing, isFalse, reason: 'the app stops its own track');
    expect(positions.last.inSeconds, 80);
    expect(positions.toSet().length, greaterThan(2), reason: 'the progress bar moves');

    await audio.pause();
    await state('paused', 81000);
    expect(last(), 'pause');
    expect(audio.player.playing, isFalse);
    expect(audio.current?.title, 'Green Onions');
    await audio.play();
    await audio.skipToNext();
    await state('playing', 81000);
    expect(last(), 'skip_next');

    await audio.playList([local], 0);
    expect(audio.current?.title, 'Local');
    expect(audio.mediaItem.value?.title, 'Local');
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(last(), 'pause');
    expect(engine.playing, isTrue);

    await sub.cancel();
    await audio.pause();
    await svc.stop();
    await server.close(force: true);
  });
}
