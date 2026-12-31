import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import '../src/rust/api/library.dart' show getSetting, setSetting;
import '../src/rust/api/win_audio.dart' show winAudioListenTo;
import '../i18n.dart' show tr;
import 'win_just_audio.dart';
import 'win_platform_service.dart';

const soloistDeviceName = 'Waveform';
const _enabledKey = 'soloist_enabled';
const _exeKey = 'soloist_exe';
const _checkedKey = 'soloist_checked';

/// Always Spotify's current build. The program cannot be shipped with the app.
const _download = 'https://soloist-builds.spotifycdn.com/soloist_release_windows_x86_64.zip';

/// A build stops working 90 days after it is made; the last 30 look for the next one.
const _renewAfter = Duration(days: 60);

/// When a build was made, from "soloist 1.4.0.32 build 1796191297 (20261202) ...".
int? soloistBuild(String version) =>
    int.tryParse(RegExp(r'^soloist \S+ build (\d+)').firstMatch(version.trim())?[1] ?? '');

enum SoloistState { off, downloading, noProgram, noKey, starting, pairing, ready, expired, error }

/// Music started from another Spotify app, as the player shows and controls it.
abstract interface class RemotePlayback {
  /// There is such music to show now.
  bool get remote;
  String get status;
  String get itemUri;
  String get title;
  String get artist;
  String? get artwork;
  double get durationSec;
  double get positionSec;
  void resume();
  void pause();
  void seek(double sec);
  void skipNext();
  void skipPrevious();
  void setVolume(double v);

  /// Silences it, because the app plays its own music now.
  void endRemote();
}

/// Runs Spotify Soloist (Spotify's official headless Connect player) and talks to
/// its loopback WebSocket. The program and the API key are supplied by the user.
class SoloistService extends ChangeNotifier implements RemotePlayback {
  SoloistService({this.settleTime = const Duration(milliseconds: 1500)});
  static final instance = SoloistService();

  SoloistState state = SoloistState.off;
  String? exePath;

  /// Windows endpoint id of the output to play on; null follows the system.
  String? audioDevice;

  /// Last failure worth showing to the user.
  String? detail;

  bool active = false;
  @override
  String status = 'idle';
  @override
  String itemUri = '';

  /// Grows on every item change, so a player can tell a new item from a stale one.
  int itemSeq = 0;
  @override
  double durationSec = 0;
  @override
  String title = '';
  @override
  String artist = '';
  @override
  String? artwork;

  /// Soloist plays something that was started from another Spotify app.
  @override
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

  @override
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
    await _cleanBuilds().catchError((Object e) => debugPrint('old soloist builds: $e'));
    if (await getSetting(key: _enabledKey) == '1') await start();
    Timer.periodic(const Duration(hours: 24), (_) => unawaited(_keepFresh()));
    await _keepFresh();
  }

  /// Fetches the next build before this one expires; it is used from the next start on.
  Future<void> _keepFresh() async {
    if (!enabled) return;
    if (state == SoloistState.noProgram || state == SoloistState.expired) return start();
    try {
      final exe = exePath;
      final build = exe == null ? null : await _buildOf(exe);
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      if (build == null || now - build < _renewAfter.inSeconds) return;
      final checked = int.tryParse(await getSetting(key: _checkedKey) ?? '') ?? 0;
      if (now - checked < const Duration(hours: 20).inSeconds) return;
      await _fetch();
      await setSetting(key: _checkedKey, value: '$now');
    } catch (e) {
      debugPrint('soloist update: $e');
    }
  }

  Future<int?> _buildOf(String exe) async {
    final r = await Process.run(exe, const ['--version']).timeout(const Duration(seconds: 10));
    return soloistBuild('${r.stdout}');
  }

  Future<bool>? _fetching;

  /// Downloads Spotify's current build and makes it the program to use.
  /// Returns false when it is not newer than the one in use.
  // shortcut: a new build that crashes stays in use, go back to the previous one if that ever happens.
  Future<bool> _fetch() => _fetching ??= () async {
        final dir = Directory('${(await getApplicationSupportDirectory()).path}\\soloist-app')
          ..createSync(recursive: true);
        final tmp = dir.createTempSync('new');
        try {
          final res = await http.get(Uri.parse(_download)).timeout(const Duration(minutes: 5));
          if (res.statusCode != 200) throw HttpException('${res.statusCode}');
          final zip = File('${tmp.path}\\soloist.zip')..writeAsBytesSync(res.bodyBytes);
          // Windows' own tar opens zip files.
          final tar = await Process.run(
            '${Platform.environment['SystemRoot']}\\System32\\tar.exe',
            ['-xf', zip.path, '-C', tmp.path, 'soloist.exe'],
          );
          if (tar.exitCode != 0) throw FileSystemException('${tar.stderr}'.trim());
          final next = File('${tmp.path}\\soloist.exe');
          final build = await _buildOf(next.path);
          if (build == null) throw const FormatException('soloist --version');
          final current = exePath;
          if (current != null &&
              File(current).existsSync() &&
              build <= (await _buildOf(current).catchError((_) => null) ?? 0)) {
            return false;
          }
          final exe = '${dir.path}\\soloist-$build.exe';
          if (!File(exe).existsSync()) next.renameSync(exe);
          await setSetting(key: _exeKey, value: exe);
          exePath = exe;
          notifyListeners();
          return true;
        } finally {
          // The antivirus may still be reading them; the next start tries again.
          await tmp.delete(recursive: true).catchError((_) => tmp);
        }
      }()
          .whenComplete(() => _fetching = null);

  /// Removes the builds that are no longer used.
  Future<void> _cleanBuilds() async {
    final dir = Directory('${(await getApplicationSupportDirectory()).path}\\soloist-app');
    if (!dir.existsSync()) return;
    for (final f in dir.listSync()) {
      if (f.path != exePath) await f.delete(recursive: true).catchError((_) => f);
    }
  }

  /// Gets a program that works and starts it; [without] tells what is left when there is none.
  Future<void> _renew(int run, String? failed, SoloistState without) async {
    _set(SoloistState.downloading);
    var ok = false;
    String? why;
    try {
      // The next build may have come while this one still ran.
      ok = await _fetch() || exePath != failed;
    } catch (e) {
      why = '$e';
    }
    if (run != _run) return;
    return ok ? start() : _set(without, why);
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
      return _renew(run, exe, SoloistState.noProgram);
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
        if (code == 10) return _renew(run, exe, SoloistState.expired);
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
        // Without an item, the position is the previous track's.
        if (_uriOf(e['item']).isNotEmpty) _position(e['position']);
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

  static String _uriOf(Object? item) => item is Map ? '${item['uri'] ?? ''}' : '';

  void _item(Object? item) {
    // A play command is first answered "playing" with an empty item.
    final uri = _uriOf(item);
    if (item is! Map || uri.isEmpty) return;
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
  @override
  void endRemote() {
    if (!remote) return;
    pause();
    setRemote(false);
  }

  @override
  void skipNext() => _control('skip_next');
  @override
  void skipPrevious() => _control('skip_prev');

  void playUri(String uri) {
    _lastError = null;
    detail = null;
    if (!active) _send('activate');
    _control('play', {'uri': uri});
  }

  @override
  void resume() => _control('play');
  @override
  void pause() => _control('pause');

  @override
  void seek(double sec) {
    _send('seek', {'position_ms': (sec * 1000).round()});
    _posSec = sec;
    _posAt = DateTime.now();
  }

  @override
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

/// An episode's id comes as `episode:<id>`.
String? _trackUri(String? id) {
  if (id == null || !RegExp(r'^(episode:)?[A-Za-z0-9]{22}$').hasMatch(id)) return null;
  return id.startsWith('episode:') ? 'spotify:$id' : 'spotify:track:$id';
}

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
    // A late event of the previous track can come before the requested one.
    if (_svc.itemUri == d.uri) d.actual = d.uri;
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
    // The other sources only have songs.
    if (d.uri.startsWith('spotify:episode:')) {
      throw Exception(tr('O Spotify não conseguiu tocar este episódio'));
    }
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
      if (spotifyUriFromProxy(urlOrPath)?.startsWith('spotify:episode:') ?? false) {
        throw Exception(tr('O Spotify não conseguiu tocar este episódio'));
      }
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
