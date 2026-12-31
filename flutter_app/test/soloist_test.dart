import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:waveform/desktop/soloist.dart';
import 'package:waveform/desktop/win_just_audio.dart';

const _id = '2JRo0gjbX4GrCqBYdRohoo';
const _uri = 'spotify:track:$_id';
final _url = 'http://127.0.0.1:1/t/token/spotify/'
    '${_id.codeUnits.map((c) => c.toRadixString(16)).join()}';

class _Inner implements WinAudioBridge {
  final calls = <String>[];
  @override
  Future<double> load(int deck, String url, double pos) async {
    calls.add('load $url $pos');
    return 180;
  }

  @override
  Future<void> play(int deck) async => calls.add('play');
  @override
  Future<void> pause(int deck) async => calls.add('pause');
  @override
  Future<void> stop(int deck) async => calls.add('stop');
  @override
  Future<void> seek(int deck, double positionSec) async {}
  @override
  Future<void> setVolume(int deck, double volume) async {}
  @override
  Future<void> setSpeed(int deck, double speed) async {}
  @override
  Future<void> setEq(int deck, double b, double m, double t) async {}
  @override
  Future<WinAudioDeckSnapshot> poll(int deck) async => const WinAudioDeckSnapshot(
        playing: true,
        completed: false,
        loading: false,
        positionSec: 1,
        durationSec: 180,
      );
}

void main() {
  late HttpServer server;
  late WebSocket peer;
  late SoloistService svc;
  late _Inner inner;
  late SoloistBridge bridge;
  final sent = <Map<String, dynamic>>[];

  Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 60));
  Future<void> emit(Map<String, Object?> e) async {
    peer.add(jsonEncode(e));
    await settle();
  }

  Map<String, Object?> state(String status, String uri, int ms, {String? title}) => {
        'type': 'playback_state',
        'status': status,
        'item': {
          'uri': uri,
          'decorations': {
            'playback': {'duration_ms': 200000},
            if (title != null) ...{
              'identity': {'name': title},
              'creators': [
                for (final a in ['Booker T.', 'The MGs'])
                  {
                    'entity': {
                      'decorations': {
                        'identity': {'name': a},
                      },
                    },
                  },
              ],
              'visual_identity': {
                'cover': [
                  {'size': 'large', 'url': 'https://i.scdn.co/image/l'},
                  {'size': 'small', 'url': 'https://i.scdn.co/image/s'},
                ],
              },
            },
          },
        },
        'position': {'position_ms': ms, 'speed': 1.0},
      };
  List<Object?> commands() => [for (final c in sent) c['command']];

  setUp(() async {
    sent.clear();
    server = await HttpServer.bind('127.0.0.1', 0);
    final connected = Completer<void>();
    server.transform(WebSocketTransformer()).listen((ws) {
      peer = ws;
      ws.listen((m) => sent.add(jsonDecode(m as String) as Map<String, dynamic>));
      connected.complete();
    });
    svc = SoloistService(settleTime: const Duration(milliseconds: 100));
    inner = _Inner();
    bridge = SoloistBridge(inner, svc, startTimeout: const Duration(milliseconds: 1000));
    await svc.connect(Uri.parse('ws://127.0.0.1:${server.port}'));
    await connected.future;
    await emit({'type': 'auth_state', 'logged_in': true, 'is_active': true});
  });
  tearDown(() async {
    await svc.stop();
    await server.close(force: true);
  });

  test('the build date is read from the version', () {
    expect(
      soloistBuild('soloist 1.4.0.32 build 1796191297 (20261202) (gcedbef4d51) (windows/x86_64)\n'),
      1796191297,
    );
    expect(soloistBuild('other 1.0 build 5'), isNull);
    expect(soloistBuild(''), isNull);
  });

  test('the pairing of the old Cyder is copied without its lock', () {
    final tmp = Directory.systemTemp.createTempSync('soloist');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final from = Directory('${tmp.path}\\old')..createSync();
    final to = Directory('${tmp.path}\\new')..createSync();
    File('${from.path}\\.lock').createSync();
    File('${from.path}\\cache\\user_settings')
      ..createSync(recursive: true)
      ..writeAsStringSync('x');

    SoloistService.copyPairing(from, to);
    expect(File('${to.path}\\cache\\user_settings').readAsStringSync(), 'x');
    expect(File('${to.path}\\.lock').existsSync(), isFalse);
    SoloistService.copyPairing(Directory('${tmp.path}\\none'), to);
  });

  test('only Spotify proxy URLs become Spotify URIs', () {
    expect(spotifyUriFromProxy(_url), _uri);
    expect(spotifyUriFromProxy(_url.replaceFirst('/spotify/', '/youtube/')), isNull);
    expect(spotifyUriFromProxy('http://127.0.0.1:1/t/token/spotify/zz'), isNull);
    expect(spotifyUriFromProxy(r'C:\music\a.mp3'), isNull);
  });

  test('plays, resumes at the saved position, and completes when Soloist moves on', () async {
    await bridge.load(0, _url, 30);
    await bridge.play(0);
    await settle();
    expect(sent.last, {'type': 'command', 'command': 'play', 'uri': _uri});
    expect((await bridge.poll(0)).loading, isTrue);

    await emit(state('playing', _uri, 0));
    expect(sent.last, {'type': 'command', 'command': 'seek', 'position_ms': 30000});
    final playing = await bridge.poll(0);
    expect(playing.playing, isTrue);
    expect(playing.durationSec, 200);
    expect(playing.positionSec, closeTo(30, 1));

    await emit(state('playing', _uri, 199000));
    await emit(state('playing', 'spotify:track:autoplay', 0));
    await settle();
    expect(commands().last, 'pause');
    expect((await bridge.poll(0)).completed, isTrue);
    expect(inner.calls, ['stop']);
  });

  test('the empty item and late track reported after play do not skip the track', () async {
    for (var i = 0; i < 2; i++) {
      await bridge.load(0, _url, 0);
      await bridge.play(0);
      await emit({'type': 'playback_changed', 'status': 'playing'});
      await emit({...state('playing', '', 4143), 'item': <String, Object?>{}});
      expect((await bridge.poll(0)).loading, isTrue);
      if (i == 1) await emit(state('playing', 'spotify:track:autoplay', 0));
      await emit({
        'type': 'track_changed',
        'item': {'uri': _uri},
      });
      await emit(state('buffering', _uri, 0));
      await emit(state('playing', _uri, 5));
      final s = await bridge.poll(0);
      expect((s.playing, s.completed), (true, false));
      await bridge.stop(0);
      await emit(state('paused', 'spotify:track:old', 0));
    }
  });

  test('pausing is not taken for the end of the track', () async {
    await bridge.load(0, _url, 0);
    await bridge.play(0);
    await emit(state('playing', _uri, 199500));
    await bridge.pause(0);
    await emit(state('paused', _uri, 199600));
    final s = await bridge.poll(0);
    expect(s.completed, isFalse);
    expect(s.playing, isFalse);
  });

  group('another Spotify app', () {
    final heard = <bool>[];
    setUp(() {
      heard.clear();
      SoloistBridge.onRemoteControl = heard.add;
    });
    tearDown(() => SoloistBridge.onRemoteControl = null);
    Future<void> settled() => Future<void>.delayed(const Duration(milliseconds: 150));

    test('plays here: the item is shown, controlled, and silenced by local playback', () async {
      await emit(state('playing', 'spotify:track:other', 5000, title: 'Green Onions'));
      expect(svc.remote, isTrue);
      expect((svc.title, svc.artist), ('Green Onions', 'Booker T., The MGs'));
      expect(svc.artwork, endsWith('/l'));
      await emit(state('paused', 'spotify:track:other', 6000));
      expect(svc.remote, isTrue);
      expect(svc.title, 'Green Onions');
      await bridge.load(0, r'C:\music\a.mp3', 0);
      await bridge.play(0);
      expect(svc.remote, isFalse);
      // Soloist's answer from before the pause does not bring it back.
      await emit(state('playing', 'spotify:track:other', 6100));
      expect(svc.remote, isFalse);
      expect(commands().last, 'pause');
    });

    test('takes over in the middle of a track without being paused', () async {
      await bridge.load(0, _url, 0);
      await bridge.play(0);
      await emit(state('playing', _uri, 50000));
      await settled();
      await emit(state('playing', 'spotify:track:other', 0));
      expect(svc.remote, isTrue);
      expect(heard, [false]);
      expect(commands(), isNot(contains('pause')));
      final s = await bridge.poll(0);
      expect((s.playing, s.completed), (false, false));
      expect(s.positionSec, closeTo(50, 1));
    });

    test('pauses and resumes the app\'s own track', () async {
      await bridge.load(0, _url, 0);
      await bridge.play(0);
      await emit(state('playing', _uri, 50000));
      await settled();
      await emit(state('paused', _uri, 51000));
      expect(heard, [false]);
      await emit(state('playing', _uri, 51000));
      expect(heard, [false, true]);
      expect(svc.remote, isFalse);
    });

    test('moving to another device stops the app and is not the end of the track', () async {
      await bridge.load(0, _url, 0);
      await bridge.play(0);
      await emit(state('playing', _uri, 50000));
      await emit({...state('idle', _uri, 50000), 'is_active': false});
      expect(heard, [false]);
      expect((await bridge.poll(0)).completed, isFalse);
      expect(svc.remote, isFalse);
    });
  });

  test('an episode plays on Soloist, and never as something else', () async {
    final url = 'http://127.0.0.1:1/t/token/spotify/'
        '${'episode:$_id'.codeUnits.map((c) => c.toRadixString(16)).join()}';
    expect(spotifyUriFromProxy(url), 'spotify:episode:$_id');
    final off = SoloistBridge(inner, SoloistService());
    await expectLater(off.load(0, url, 0), throwsException);
    expect(inner.calls, isEmpty);
  });

  test('uses the app engine when Soloist does not start the track', () async {
    await bridge.load(0, _url, 12);
    await bridge.play(0);
    await Future<void>.delayed(const Duration(milliseconds: 1100));
    await bridge.poll(0);
    expect(inner.calls, ['stop', 'load $_url 12.0', 'play']);
    expect(svc.detail, isNotNull);
  });

  test('other sources go to the app engine and silence Soloist', () async {
    await bridge.load(0, _url, 0);
    await bridge.play(0);
    await emit(state('playing', _uri, 0));
    await bridge.load(0, 'http://127.0.0.1:1/t/token/youtube/aa', 0);
    await bridge.play(0);
    await settle();
    expect(commands().last, 'pause');
    expect(inner.calls.last, 'play');
  });

  group('tracks of other sources', () {
    final other = 'http://127.0.0.1:1/t/token/youtube/'
        '${'dQw4w9WgXcQ'.codeUnits.map((c) => c.toRadixString(16)).join()}';

    SoloistBridge withFinder(Future<String?>? Function(String, String) find) =>
        SoloistBridge(inner, svc, findOnSpotify: find);

    test('play on Spotify when found there, even if play comes first', () async {
      final asked = <(String, String)>[];
      final id = Completer<String?>();
      final b = withFinder((source, track) {
        asked.add((source, track));
        return id.future;
      });
      final load = b.load(0, other, 0);
      final play = b.play(0);
      expect((await b.poll(0)).loading, isTrue);
      id.complete(_id);
      await Future.wait([load, play]);
      await settle();
      expect(asked, [('youtube', 'dQw4w9WgXcQ')]);
      expect(sent.last, {'type': 'command', 'command': 'play', 'uri': _uri});
      expect(inner.calls, ['stop']);
    });

    test('keep their source when Spotify lacks them, fails, or is off', () async {
      for (final find in <Future<String?>? Function(String, String)>[
        (_, _) async => null,
        (_, _) async => throw 'offline',
        (_, _) => null,
      ]) {
        inner.calls.clear();
        final b = withFinder(find);
        await b.load(0, other, 7);
        await b.play(0);
        expect(inner.calls.where((c) => c != 'stop'), ['load $other 7.0', 'play']);
      }
      expect(commands(), isNot(contains('play')));
    });

    test('a slow answer does not replace a newer track', () async {
      final id = Completer<String?>();
      final b = withFinder((_, _) => id.future);
      final slow = b.load(0, other, 0);
      await b.load(0, r'C:\music\a.mp3', 0);
      id.complete(_id);
      await slow;
      await b.play(0);
      expect(inner.calls.last, 'play');
      expect(commands(), isNot(contains('play')));
    });
  });
}
