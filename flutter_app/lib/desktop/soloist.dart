import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../src/rust/api/library.dart' show getSetting, setSetting;
import '../src/rust/api/win_audio.dart' show winAudioListenTo;
import 'win_just_audio.dart';
import 'win_platform_service.dart';

const soloistDeviceName = 'Waveform';
const _enabledKey = 'soloist_enabled';
const _exeKey = 'soloist_exe';

enum SoloistState { off, noProgram, noKey, starting, pairing, ready, expired, error }

/// Runs Spotify Soloist (Spotify's official headless Connect player) and talks to
/// its loopback WebSocket. The program and the API key are supplied by the user.
class SoloistService extends ChangeNotifier {
  SoloistService({this.settleTime = const Duration(milliseconds: 1500)});
  static final instance = SoloistService();

  SoloistState state = SoloistState.off;
  String? exePath;

  /// Windows endpoint id of the output to play on; null follows the system.
  String? audioDevice;

  /// Last failure worth showing to the user.
  String? detail;

  bool active = false;
  String status = 'idle';
  String itemUri = '';

  /// Grows on every item change, so a player can tell a new item from a stale one.
  int itemSeq = 0;
  double durationSec = 0;
  String title = '';
  String artist = '';
  String? artwork;

  /// Soloist plays something that was started from another Spotify app.
  bool remote = false;

  double _posSec = 0;
  double _speed = 1;
  DateTime _posAt = DateTime.now();

  /// What Soloist reports right after a command may still be the state before it.
  final Duration settleTime;
  DateTime _commandAt = DateTime.fromMillisecondsSinceEpoch(0);
  Timer? _settleTimer;
  bool get settled => DateTime.now().difference(_commandAt) >= settleTime;

  Process? _proc;
  WebSocket? _ws;
  int? _sentVolume;
  int _run = 0;

  bool get enabled => state != SoloistState.off;
  bool get ready => state == SoloistState.ready;

  double get positionSec {
    if (status != 'playing') return _posSec;
    final elapsed = DateTime.now().difference(_posAt).inMilliseconds / 1000.0;
    final pos = _posSec + elapsed * _speed;
    return durationSec > 0 ? math.min(pos, durationSec) : pos;
  }

  Future<Directory> get _dataDir async => Directory(
        '${(await getApplicationSupportDirectory()).path}\\soloist',
      ).create(recursive: true);

  void _set(SoloistState next, [String? why]) {
    state = next;
    detail = why;
    notifyListeners();
  }

  /// Tells the user that a Spotify track had to use the app's other sources.
  void reportFallback() {
    if (!ready) return;
    detail = _lastError ?? '';
    notifyListeners();
  }

  String? _lastError;

  Future<void> init() async {
    exePath = await getSetting(key: _exeKey);
    // Not awaited by the app's start: the program may take its time.
    unawaited(_open());
  }

  Future<void> _open() async {
    if (exePath == null) {
      try {
        await _adoptOldCyder();
      } catch (e) {
        debugPrint('old soloist: $e');
      }
    }
    if (await getSetting(key: _enabledKey) == '1') await start();
  }

  /// The Cyder before 0.15 set Soloist up on its own: takes over its program, key and
  /// pairing, so who updates keeps playing through Spotify.
  Future<void> _adoptOldCyder() async {
    final env = Platform.environment;
    final old = '${env['LOCALAPPDATA']}\\cyder\\soloist';
    final exe = '$old\\soloist.exe';
    if (!File(exe).existsSync()) return;
    final data = await _dataDir;
    if (data.listSync().isEmpty) copyPairing(Directory('$old\\data'), data);
    final key = File('${env['APPDATA']}\\cyder\\soloist-key');
    if (key.existsSync()) await _storeKey(exe, key.readAsStringSync().trim());
    await setSetting(key: _exeKey, value: exe);
    exePath = exe;
    notifyListeners();
  }

  /// Copies the files of [from] to [to], without the lock of the program that used them.
  @visibleForTesting
  static void copyPairing(Directory from, Directory to) {
    if (!from.existsSync()) return;
    for (final f in from.listSync(recursive: true).whereType<File>()) {
      final name = f.path.substring(from.path.length + 1);
      if (name == '.lock' || name == 'ws.port') continue;
      final copy = File('${to.path}\\$name');
      copy.parent.createSync(recursive: true);
      f.copySync(copy.path);
    }
  }

  /// Soloist only takes its output when it starts.
  Future<void> setAudioDevice(String? id) async {
    if (id == audioDevice) return;
    audioDevice = id;
    if (_proc != null) await start();
  }

  Future<void> setEnabled(bool on) async {
    await setSetting(key: _enabledKey, value: on ? '1' : '0');
    if (on) {
      await start();
    } else {
      await stop();
      _set(SoloistState.off);
    }
  }

  /// Returns false when [path] is not the Soloist program.
  Future<bool> setExe(String path) async {
    if (!path.toLowerCase().endsWith('soloist.exe')) return false;
    final r = await Process.run(path, const ['--version']);
    if (!'${r.stdout}${r.stderr}'.contains('soloist ')) return false;
    exePath = path;
    await setSetting(key: _exeKey, value: path);
    if (enabled) await start();
    return true;
  }

  /// Hands the key to Soloist through stdin; the app itself never stores it.
  Future<bool> saveKey(String key) async {
    final exe = exePath;
    if (exe == null) return false;
    await stop();
    final ok = await _storeKey(exe, key);
    await start();
    return ok;
  }

  Future<bool> _storeKey(String exe, String key) async {
    if (!RegExp(r'^[!-~]{1,4096}$').hasMatch(key)) return false;
    final p = await Process.start(
      exe,
      ['setup-api-key', '--data-dir', (await _dataDir).path],
    );
    unawaited(p.stdout.drain<void>());
    unawaited(p.stderr.drain<void>());
    p.stdin.writeln(key);
    await p.stdin.close();
    return await p.exitCode == 0;
  }

  Future<void> start() async {
    await stop();
    final run = ++_run;
    final exe = exePath;
    if (exe == null || exe.isEmpty || !File(exe).existsSync()) {
      _set(SoloistState.noProgram);
      return;
    }
    _set(SoloistState.starting);
    try {
      final data = (await _dataDir).path;
      final port = File('$data\\ws.port');
      if (port.existsSync()) port.deleteSync();
      final p = await Process.start(exe, [
        '-n', soloistDeviceName,
        '--data-dir', data,
        '--cache-dir', '$data\\cache',
        '--ws', '127.0.0.1:0',
        '--integrator-name', 'Waveform',
        if (audioDevice case final id?) ...['--audio-device', id],
      ]);
      if (run != _run) {
        p.kill();
        return;
      }
      _proc = p;
      // Closes Soloist with the app, even if the app is killed.
      unawaited(WinPlatformService.instance.tieProcess(p.pid));
      // The sound comes out of Soloist, so the background hears its beat there.
      winAudioListenTo(pid: p.pid);
      var err = '';
      unawaited(p.stdout.drain<void>());
      p.stderr
          .transform(const Utf8Decoder(allowMalformed: true))
          .listen((s) => err = '$err$s'.substring(math.max(0, err.length + s.length - 2000)));
      var exited = false;
      unawaited(p.exitCode.then((code) async {
        exited = true;
        // Let the last stderr line arrive.
        await Future<void>.delayed(const Duration(milliseconds: 100));
        if (run != _run) return;
        _proc = null;
        winAudioListenTo(pid: 0);
        if (code == 10) return _set(SoloistState.expired);
        if (err.contains('setup-api-key')) return _set(SoloistState.noKey);
        final lines = err.trim().split('\n');
        _set(SoloistState.error, lines.last.trim().isEmpty ? '$code' : lines.last.trim());
      }));
      for (var i = 0; i < 75 && !exited && run == _run; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 200));
        final n = port.existsSync() ? int.tryParse(port.readAsStringSync().trim()) : null;
        if (n != null) {
          await connect(Uri.parse('ws://127.0.0.1:$n'), run);
          return;
        }
      }
      if (!exited && run == _run) {
        p.kill();
        _set(SoloistState.error, 'timeout');
      }
    } catch (e) {
      if (run == _run) _set(SoloistState.error, '$e');
    }
  }

  @visibleForTesting
  Future<void> connect(Uri uri, [int? forRun]) async {
    final run = forRun ?? ++_run;
    final ws = await WebSocket.connect(
      '$uri',
      // Loopback must skip the system proxy.
      customClient: HttpClient()..findProxy = (_) => 'DIRECT',
    );
    if (run != _run) {
      await ws.close();
      return;
    }
    _ws = ws;
    _sentVolume = null;
    ws.listen(
      (raw) {
        if (run != _run || raw is! String) return;
        try {
          _onEvent(jsonDecode(raw) as Map<String, dynamic>);
        } catch (e) {
          debugPrint('soloist event: $e');
        }
      },
      onDone: () {
        if (run != _run) return;
        _ws = null;
        // Process exit reports the precise reason right after this.
        if (ready || state == SoloistState.pairing) _set(SoloistState.error, 'WebSocket');
      },
    );
  }

  void _onEvent(Map<String, dynamic> e) {
    switch (e['type']) {
      case 'auth_state':
        active = e['is_active'] == true;
        _set(e['logged_in'] == true ? SoloistState.ready : SoloistState.pairing);
        _send('get_state');
        return;
      case 'device_changed':
        active = e['is_active'] == true;
        _send('get_state');
      case 'playback_state':
        if (e['is_active'] is bool) active = e['is_active'] as bool;
        _item(e['item']);
        _status(e['status']);
        _position(e['position']);
      case 'track_changed':
        _item(e['item']);
        // The event may lack the title and cover.
        _send('get_state');
      case 'playback_changed':
        _status(e['status']);
      case 'position_sync':
        _position(e['position']);
      case 'error':
        _lastError = '${e['message']}';
      default:
        return;
    }
    notifyListeners();
  }

  void _status(Object? s) {
    if (s is! String || s == status) return;
    _posSec = positionSec;
    _posAt = DateTime.now();
    status = s;
  }

  void _item(Object? item) {
    if (item is! Map) return;
    final uri = '${item['uri'] ?? ''}';
    if (uri != itemUri) {
      itemUri = uri;
      itemSeq++;
      durationSec = 0;
      title = artist = '';
      artwork = null;
      _posSec = 0;
      _posAt = DateTime.now();
    }
    final d = item['decorations'];
    if (d is! Map) return;
    final ms = (d['playback'] as Map?)?['duration_ms'];
    if (ms is num && ms > 0) durationSec = ms / 1000.0;
    title = _nameOf(d) ?? title;
    final artists = [
      for (final c in d['creators'] as List? ?? const [])
        ?_nameOf(((c as Map)['entity'] as Map?)?['decorations']),
    ];
    if (artists.isNotEmpty) artist = artists.join(', ');
    final covers = (d['visual_identity'] as Map?)?['cover'] as List? ?? const [];
    for (final size in const ['small', 'default', 'large']) {
      for (final c in covers) {
        if ((c as Map)['size'] == size && c['url'] is String) artwork = c['url'] as String;
      }
    }
  }

  static String? _nameOf(Object? decorations) =>
      ((decorations as Map?)?['identity'] as Map?)?['name'] as String?;

  void _position(Object? p) {
    if (p is! Map || p['position_ms'] is! num) return;
    _posSec = (p['position_ms'] as num) / 1000.0;
    _speed = (p['speed'] as num?)?.toDouble() ?? 1;
    if (_speed <= 0) _speed = 1;
    _posAt = DateTime.now();
  }

  void _send(String command, [Map<String, Object> args = const {}]) =>
      _ws?.add(jsonEncode({'type': 'command', 'command': command, ...args}));

  /// A command after which the reported state takes a moment to follow.
  void _control(String command, [Map<String, Object> args = const {}]) {
    _send(command, args);
    _commandAt = DateTime.now();
    _settleTimer?.cancel();
    _settleTimer = Timer(settleTime, notifyListeners);
  }

  void setRemote(bool on) {
    if (on == remote) return;
    remote = on;
    notifyListeners();
  }

  /// Silences what another Spotify app started, because the app plays its own now.
  void endRemote() {
    if (!remote) return;
    pause();
    setRemote(false);
  }

  void skipNext() => _control('skip_next');
  void skipPrevious() => _control('skip_prev');

  void playUri(String uri) {
    _lastError = null;
    detail = null;
    if (!active) _send('activate');
    _control('play', {'uri': uri});
  }

  void resume() => _control('play');
  void pause() => _control('pause');

  void seek(double sec) {
    _send('seek', {'position_ms': (sec * 1000).round()});
    _posSec = sec;
    _posAt = DateTime.now();
  }

  void setVolume(double v) {
    final n = (v * 100).round().clamp(0, 100);
    if (n == _sentVolume) return;
    _sentVolume = n;
    _send('set_volume', {'volume': n});
  }

  Future<void> stop() async {
    _run++;
    final p = _proc;
    _proc = null;
    unawaited(_ws?.close());
    _ws = null;
    active = false;
    status = 'idle';
    itemUri = '';
    _settleTimer?.cancel();
    setRemote(false);
    if (p != null) {
      winAudioListenTo(pid: 0);
      p.kill();
      await p.exitCode.timeout(const Duration(seconds: 3), onTimeout: () => -1);
    }
  }
}

/// The source and id behind a local proxy URL (`/t/<token>/<source>/<hex id>`), else null.
(String, String)? trackFromProxy(String url) {
  final s = Uri.tryParse(url)?.pathSegments ?? const <String>[];
  if (s.length != 4 || s[0] != 't') return null;
  final hex = s[3];
  if (!RegExp(r'^([0-9a-f]{2})+$').hasMatch(hex)) return null;
  final id = utf8.decode([
    for (var i = 0; i < hex.length; i += 2) int.parse(hex.substring(i, i + 2), radix: 16),
  ], allowMalformed: true);
  return (s[2], id);
}

String? _trackUri(String? id) =>
    id != null && RegExp(r'^[A-Za-z0-9]{22}$').hasMatch(id) ? 'spotify:track:$id' : null;

/// `spotify:track:<id>` for the proxy URL of a Spotify track, else null.
String? spotifyUriFromProxy(String url) {
  final t = trackFromProxy(url);
  return t?.$1 == 'spotify' ? _trackUri(t!.$2) : null;
}

class _SpotifyDeck {
  _SpotifyDeck(this.uri, this.url, this.pos);
  final String uri;
  final String url;
  double pos;
  double duration = 0;

  /// What Soloist really plays for [uri]; Spotify may swap in an equivalent track.
  String? actual;
  int seqAtPlay = 0;
  DateTime? waitingSince;
  bool paused = true;
  bool completed = false;
}

/// Sends Spotify tracks to Soloist and everything else to the app's own engine.
/// When Soloist cannot play, the track goes to the app's engine from where it was.
class SoloistBridge implements WinAudioBridge {
  SoloistBridge(
    this._inner,
    this._svc, {
    this.startTimeout = const Duration(seconds: 10),
    this.findOnSpotify,
  }) {
    _svc.addListener(_sync);
  }

  final WinAudioBridge _inner;
  final SoloistService _svc;
  final Duration startTimeout;

  /// The Spotify id of another source's track; returns null while that is off.
  final Future<String?>? Function(String source, String id)? findOnSpotify;
  final List<Future<void>?> _loading = [null, null];
  final List<_SpotifyDeck?> _decks = [null, null];
  final List<double> _volumes = [1, 1];
  final List<int> _gen = [0, 0];
  final List<bool> _wantPlay = [false, false];

  /// Another Spotify app paused or resumed the app's own track.
  static void Function(bool playing)? onRemoteControl;

  /// Deck that Soloist's single output currently belongs to.
  int? _owner;

  void _sync() {
    final d = _owner == null ? null : _decks[_owner!];
    if (d == null) {
      final playing = _svc.status == 'playing' || _svc.status == 'buffering';
      _svc.setRemote(_svc.ready &&
          _svc.active &&
          _svc.itemUri.isNotEmpty &&
          (_svc.remote ? _svc.status != 'idle' : playing && _svc.settled));
      return;
    }
    if (d.completed || !_svc.ready) return;
    if (d.actual == null) {
      final ours = _svc.itemUri == d.uri || _svc.itemSeq > d.seqAtPlay;
      if (d.waitingSince == null || !ours || _svc.status != 'playing') return;
      d.actual = _svc.itemUri;
      d.waitingSince = null;
      if (d.pos > 0.5) _svc.seek(d.pos);
    }
    if (_svc.itemUri != d.actual || _svc.status == 'idle') {
      final ended = d.duration <= 0 || d.pos >= d.duration - 3;
      if (_svc.active && (ended || _svc.status == 'idle')) {
        // The track ended; Soloist would go on to a track of its own choice.
        d.completed = true;
        d.pos = d.duration;
        _owner = null;
        _svc.pause();
        return;
      }
      // Another Spotify app chose something else, or moved to another device.
      d.actual = null;
      d.paused = true;
      _owner = null;
      onRemoteControl?.call(false);
      _sync();
      return;
    }
    if (_svc.durationSec > 0) d.duration = _svc.durationSec;
    d.pos = _svc.positionSec;
    if (_svc.status == 'playing') {
      d.waitingSince = null;
      if (d.paused && _svc.settled) {
        d.paused = false;
        onRemoteControl?.call(true);
      }
    } else if (_svc.status == 'paused' &&
        !d.paused &&
        d.waitingSince == null &&
        d.duration > 0 &&
        d.pos >= d.duration - 1.5) {
      d.completed = true;
      _owner = null;
    } else if (_svc.status == 'paused' && !d.paused && d.waitingSince == null && _svc.settled) {
      d.paused = true;
      onRemoteControl?.call(false);
    }
  }

  void _release(int deck) {
    if (_owner != deck) return;
    _owner = null;
    _svc.pause();
  }

  Future<void> _fallback(int deck) async {
    final d = _decks[deck]!;
    final gen = ++_gen[deck];
    _svc.reportFallback();
    _decks[deck] = null;
    _release(deck);
    await _inner.load(deck, d.url, d.pos);
    if (gen == _gen[deck] && _wantPlay[deck]) await _inner.play(deck);
  }

  @override
  Future<double> load(int deck, String urlOrPath, double initialPosSec) async {
    _gen[deck]++;
    _release(deck);
    final usable = _svc.ready || _svc.state == SoloistState.starting;
    var uri = usable ? spotifyUriFromProxy(urlOrPath) : null;
    final other = usable && uri == null ? trackFromProxy(urlOrPath) : null;
    final search = other == null || other.$1 == 'local' ? null : findOnSpotify?.call(other.$1, other.$2);
    _loading[deck] = null;
    if (search != null) {
      final gen = _gen[deck];
      final done = Completer<void>();
      _loading[deck] = done.future;
      _decks[deck] = null;
      try {
        final id = search
            .timeout(const Duration(seconds: 5))
            .then<String?>((id) => id, onError: (_) => null);
        await _inner.stop(deck);
        uri = _trackUri(await id);
        if (gen != _gen[deck]) return 0; // Another track was loaded meanwhile.
        if (uri == null) return await _inner.load(deck, urlOrPath, initialPosSec);
        _decks[deck] = _SpotifyDeck(uri, urlOrPath, initialPosSec);
        return 0;
      } finally {
        if (identical(_loading[deck], done.future)) _loading[deck] = null;
        done.complete();
      }
    }
    if (uri == null) {
      _decks[deck] = null;
      return _inner.load(deck, urlOrPath, initialPosSec);
    }
    _decks[deck] = _SpotifyDeck(uri, urlOrPath, initialPosSec);
    await _inner.stop(deck);
    return 0; // Unknown until Soloist starts; poll reports it.
  }

  @override
  Future<void> play(int deck) async {
    _wantPlay[deck] = true;
    while (_loading[deck] != null) {
      await _loading[deck];
      if (!_wantPlay[deck]) return;
    }
    final d = _decks[deck];
    if (d == null) {
      _svc.endRemote();
      return _inner.play(deck);
    }
    d.paused = false;
    if (!_svc.ready) return _fallback(deck);
    final other = _owner == null || _owner == deck ? null : _decks[_owner!];
    if (other != null) {
      other.actual = null;
      other.paused = true;
    }
    _owner = deck;
    _svc.setRemote(false);
    d.completed = false;
    d.waitingSince = DateTime.now();
    _svc.setVolume(_volumes[deck]);
    if (d.actual != null && d.actual == _svc.itemUri) {
      _svc.resume();
    } else {
      d.actual = null;
      d.seqAtPlay = _svc.itemSeq;
      _svc.playUri(d.uri);
    }
  }

  @override
  Future<void> pause(int deck) async {
    final d = _decks[deck];
    _wantPlay[deck] = false;
    if (d == null) return _inner.pause(deck);
    _sync();
    d.paused = true;
    d.waitingSince = null;
    if (_owner == deck) _svc.pause();
  }

  @override
  Future<void> stop(int deck) async {
    _gen[deck]++;
    _release(deck);
    _decks[deck] = null;
    await _inner.stop(deck);
  }

  @override
  Future<void> seek(int deck, double positionSec) async {
    final d = _decks[deck];
    if (d == null) return _inner.seek(deck, positionSec);
    d.pos = positionSec;
    if (d.completed) {
      d.completed = false;
      d.actual = null;
    } else if (_owner == deck && d.actual != null) {
      _svc.seek(positionSec);
    }
  }

  @override
  Future<void> setVolume(int deck, double volume) async {
    _volumes[deck] = volume;
    if (_owner == deck) _svc.setVolume(volume);
    await _inner.setVolume(deck, volume);
  }

  @override
  Future<void> setSpeed(int deck, double speed) => _inner.setSpeed(deck, speed);

  @override
  Future<void> setEq(int deck, double bassDb, double midDb, double trebleDb) =>
      _inner.setEq(deck, bassDb, midDb, trebleDb);

  @override
  Future<WinAudioDeckSnapshot> poll(int deck) async {
    _sync();
    final d = _decks[deck];
    if (_loading[deck] != null) {
      return const WinAudioDeckSnapshot(
        playing: false,
        completed: false,
        loading: true,
        positionSec: 0,
        durationSec: 0,
      );
    }
    if (d == null) return _inner.poll(deck);
    final since = d.waitingSince;
    final stuck = since != null && DateTime.now().difference(since) > startTimeout;
    if (!d.paused && !d.completed && (!_svc.ready || stuck)) {
      try {
        await _fallback(deck);
      } catch (e) {
        return WinAudioDeckSnapshot(
          playing: false,
          completed: false,
          loading: false,
          positionSec: d.pos,
          durationSec: d.duration,
          error: '$e',
        );
      }
      return _inner.poll(deck);
    }
    return WinAudioDeckSnapshot(
      playing: _owner == deck && _svc.status == 'playing' && d.actual != null,
      completed: d.completed,
      loading: d.waitingSince != null || (_owner == deck && _svc.status == 'buffering'),
      positionSec: d.pos,
      durationSec: d.duration,
    );
  }
}
