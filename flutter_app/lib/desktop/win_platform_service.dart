// Windows desktop OS integration over MethodChannel('poly/windows'):
// tray icon & tooltip, close-to-tray lifecycle and global media hotkeys.
import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../anim_settings.dart' show AnimPausePolicy, animPausePolicy;
import '../art.dart' show configureArtCache, resolveAllowedLocalArtFilePath, sanitizeRemoteArtUrl;
import '../i18n.dart' show appLang, tr;
import '../main.dart' show audio;
import '../player_extras.dart' show favoritesVersion;
import '../smart_wave.dart' show toggleTrackFavoriteWithWave;
import '../src/rust/api/library.dart' show getSetting, setSetting;
import 'desktop_hotkeys.dart';

class WinPlatformService {
  WinPlatformService._();
  static final WinPlatformService instance = WinPlatformService._();

  static const MethodChannel _channel = MethodChannel('poly/windows');
  static const String _closeToTrayKey = 'win_close_to_tray';
  static const String _globalHotkeysKey = 'win_global_hotkeys';
  static const String _globalHotkeysBindingsKey =
      'win_global_hotkeys_bindings_v1';
  static const Duration idleTimeout = Duration(seconds: 10);

  final ValueNotifier<bool> closeToTray = ValueNotifier<bool>(true);
  final ValueNotifier<bool> globalHotkeys = ValueNotifier<bool>(true);
  final ValueNotifier<Map<GlobalHotkeyAction, DesktopHotkeyCombo?>>
      globalHotkeyBindings =
      ValueNotifier<Map<GlobalHotkeyAction, DesktopHotkeyCombo?>>(
        defaultGlobalHotkeys(),
      );
  final ValueNotifier<Map<GlobalHotkeyAction, bool>> globalHotkeyStatus =
      ValueNotifier<Map<GlobalHotkeyAction, bool>>(const {});
  final ValueNotifier<bool> hiddenToTray = ValueNotifier<bool>(false);
  final ValueNotifier<bool> windowMaximized = ValueNotifier<bool>(false);
  final ValueNotifier<bool> windowMinimized = ValueNotifier<bool>(false);
  final ValueNotifier<bool> windowFocused = ValueNotifier<bool>(true);
  final ValueNotifier<bool> userIdle = ValueNotifier<bool>(false);

  /// The window is the small always-on-top player.
  final ValueNotifier<bool> miniPlayer = ValueNotifier<bool>(false);

  /// Windows opens the app when the user signs in.
  final ValueNotifier<bool> openAtLogin = ValueNotifier<bool>(false);
  /// Optional hook for executing media/global hotkey actions in DesktopShell
  /// (returns true if handled).
  FutureOr<bool> Function(String action)? onMediaActionHook;

  bool _inited = false;
  bool _hotkeysSuspendedForCapture = false;
  @visibleForTesting
  int debugForegroundRepaintCount = 0;
  StreamSubscription<MediaItem?>? _mediaSub;
  StreamSubscription<bool>? _playingSub;
  int _smtcMetaSeq = 0;
  String? _lastTitle;
  String? _lastArtist;
  String? _lastAlbum;
  String? _lastArtworkUrl;
  String? _lastArtworkPath;
  bool? _lastPlaying;
  bool? _lastStopped;
  int _lastActivityMs = 0;
  Timer? _idleTimer;

  bool get _isWidgetTest =>
      WidgetsBinding.instance.runtimeType.toString().contains('Test');

  bool get isWindowVisible => !hiddenToTray.value && !windowMinimized.value;

  bool get isWindowForeground => isWindowVisible && windowFocused.value;

  bool get shouldRunAmbientMotion => switch (animPausePolicy.value) {
    AnimPausePolicy.never => true,
    AnimPausePolicy.minimized => isWindowVisible,
    AnimPausePolicy.unfocused => isWindowForeground,
  };

  int scrubDistinctStepMs({
    required bool reducedMotion,
    required bool interactive,
    int activeMs = 250,
  }) {
    if (!windowFocused.value) return 1000;
    if (reducedMotion || userIdle.value) return 500;
    if (interactive) return 50;
    return activeMs;
  }

  void _setSkiaCacheBytes(int bytes) {
    if (_isWidgetTest) return;
    unawaited(
      SystemChannels.skia
          .invokeMethod<void>('Skia.setResourceCacheMaxBytes', bytes)
          .catchError((_) {}),
    );
  }

  void markUserActivity() {
    _lastActivityMs = DateTime.now().millisecondsSinceEpoch;
    if (userIdle.value) {
      userIdle.value = false;
    }
    if (_idleTimer == null &&
        isWindowForeground &&
        !_isWidgetTest) {
      _scheduleIdleCheck(idleTimeout);
    }
  }

  void _scheduleIdleCheck(Duration delay) {
    _idleTimer?.cancel();
    _idleTimer = Timer(delay, () {
      _idleTimer = null;
      if (!isWindowForeground) return;
      final elapsed = DateTime.now().millisecondsSinceEpoch - _lastActivityMs;
      if (elapsed >= idleTimeout.inMilliseconds) {
        if (!userIdle.value) {
          userIdle.value = true;
        }
      } else {
        _scheduleIdleCheck(
          Duration(milliseconds: idleTimeout.inMilliseconds - elapsed),
        );
      }
    });
  }

  void _cancelIdleTimer() {
    _idleTimer?.cancel();
    _idleTimer = null;
  }

  void _scheduleForegroundRepaint() {
    debugForegroundRepaintCount++;
    try {
      WidgetsBinding.instance.scheduleForcedFrame();
    } catch (_) {}
    if (!_isWidgetTest) {
      unawaited(_invoke<void>('forceRedraw'));
    }
  }

  void _applyWindowStateMap(Map<Object?, Object?> m) {
    final wasVisible = isWindowVisible;
    final wasForeground = isWindowForeground;
    final maxVal = m['maximized'];
    if (maxVal is bool && windowMaximized.value != maxVal) {
      windowMaximized.value = maxVal;
    }
    final minVal = m['minimized'];
    final prevMin = windowMinimized.value;
    if (minVal is bool && prevMin != minVal) {
      windowMinimized.value = minVal;
      if (minVal) {
        _setSkiaCacheBytes(8 * 1024 * 1024);
      } else if (!_isWidgetTest) {
        configureArtCache();
      }
    }
    final focusedVal = m['focused'];
    if (focusedVal is bool && windowFocused.value != focusedVal) {
      windowFocused.value = focusedVal;
    }
    final visibleVal = m['visible'];
    if (hiddenToTray.value &&
        (visibleVal == true || (minVal == false && focusedVal == true))) {
      hiddenToTray.value = false;
      if (!windowMinimized.value && !_isWidgetTest) {
        configureArtCache();
      }
    }
    if (isWindowForeground) {
      markUserActivity();
    } else {
      _cancelIdleTimer();
    }
    if ((!wasVisible && isWindowVisible) || (!wasForeground && isWindowForeground)) {
      _scheduleForegroundRepaint();
    }
  }

  Future<T?> _invoke<T>(String method, [dynamic arguments]) async {
    try {
      return await _channel.invokeMethod<T>(method, arguments);
    } catch (_) {
      return null;
    }
  }

  Future<bool> canPlayVideo() async => await _invoke<bool>('canPlayVideo') ?? false;

  Future<void> init() async {
    if (_inited) return;
    _inited = true;
    _channel.setMethodCallHandler(_handleMethodCall);

    try {
      closeToTray.value = (await getSetting(key: _closeToTrayKey)) != '0';
    } catch (_) {}
    try {
      globalHotkeys.value = (await getSetting(key: _globalHotkeysKey)) != '0';
    } catch (_) {}
    try {
      final rawBindings = await getSetting(key: _globalHotkeysBindingsKey);
      globalHotkeyBindings.value = decodeGlobalHotkeys(rawBindings);
    } catch (_) {}
    await DesktopLocalHotkeys.instance.ensureLoaded();

    await _invoke<void>('initTray', {'tooltip': 'Waveform'});
    await _invoke<void>('setCloseToTray', {'enabled': closeToTray.value});
    await _syncLabels();
    appLang.addListener(_syncLabels);
    openAtLogin.value = await _invoke<bool>('getAutostart') ?? false;
    await _syncHotkeysToNative();
    final stateNow = await _invoke<Map<Object?, Object?>>('getWindowState');
    if (stateNow != null) {
      _applyWindowStateMap(stateNow);
    } else {
      final maxNow = await _invoke<bool>('isWindowMaximized');
      if (maxNow != null && windowMaximized.value != maxNow) {
        windowMaximized.value = maxNow;
      }
      if (isWindowForeground) {
        markUserActivity();
      }
    }
    // Re-check native window focus once after cold-boot window activation
    // settles so animations never remain paused from an early unfocused probe.
    if (!_isWidgetTest) {
      Timer(const Duration(milliseconds: 650), () {
        unawaited(
          _invoke<Map<Object?, Object?>>('getWindowState').then((st) {
            if (st != null) _applyWindowStateMap(st);
          }),
        );
      });
    }

    try {
      _mediaSub ??= audio.mediaItem.listen((_) => _pushTrayState());
      _playingSub ??=
          audio.player.playingStream.distinct().listen((_) => _pushTrayState());
      _pushTrayState(force: true);
    } catch (_) {
      // `audio` may be uninitialized in isolated widget tests.
    }
  }

  /// Texts Windows itself shows: the tray menu and the taskbar buttons.
  Future<void> _syncLabels() => _invoke<void>('setLabels', {
        'open': tr('Abrir Waveform'),
        'playPause': tr('Reproduzir / Pausar'),
        'previous': tr('Faixa anterior'),
        'play': tr('Reproduzir'),
        'pause': tr('Pausar'),
        'next': tr('Próxima faixa'),
        'quit': tr('Sair'),
      });

  Future<void> setMiniPlayer(bool on, Size size) async {
    if (miniPlayer.value == on) return;
    final resize = {
      'enabled': on,
      'width': size.width.round(),
      'height': size.height.round(),
    };
    // The full app is never laid out at the small size.
    if (on) miniPlayer.value = true;
    await _invoke<void>('setMiniPlayer', resize);
    if (!on) {
      if (!_isWidgetTest) await WidgetsBinding.instance.endOfFrame;
      miniPlayer.value = false;
    }
  }

  /// False when Windows refused.
  Future<bool> setOpenAtLogin(bool on) async {
    final ok = await _invoke<bool>('setAutostart', {'enabled': on}) ?? false;
    openAtLogin.value = await _invoke<bool>('getAutostart') ?? false;
    return ok;
  }

  Future<void> setCloseToTray(bool enabled) async {
    if (closeToTray.value != enabled) {
      closeToTray.value = enabled;
    }
    try {
      await setSetting(key: _closeToTrayKey, value: enabled ? '1' : '0');
    } catch (_) {}
    await _invoke<void>('setCloseToTray', {'enabled': enabled});
  }

  Future<Map<GlobalHotkeyAction, bool>> _syncHotkeysToNative() async {
    final enabled = globalHotkeys.value && !_hotkeysSuspendedForCapture;
    final payload = enabled
        ? toNativeGlobalBindingsPayload(globalHotkeyBindings.value)
        : const <Map<String, Object>>[];
    final raw = await _invoke<Object?>('registerHotkeys', {
      'enabled': enabled,
      'bindings': payload,
    });
    if (!enabled) {
      if (!_hotkeysSuspendedForCapture) {
        globalHotkeyStatus.value = const {};
      }
      return const {};
    }
    final status = parseNativeHotkeyStatus(raw);
    globalHotkeyStatus.value = status;
    return status;
  }

  Future<void> setGlobalHotkeys(bool enabled) async {
    if (globalHotkeys.value != enabled) {
      globalHotkeys.value = enabled;
    }
    try {
      await setSetting(key: _globalHotkeysKey, value: enabled ? '1' : '0');
    } catch (_) {}
    await _syncHotkeysToNative();
  }

  Future<Map<GlobalHotkeyAction, bool>> setGlobalHotkeyBinding(
    GlobalHotkeyAction action,
    DesktopHotkeyCombo? combo,
  ) async {
    final next =
        Map<GlobalHotkeyAction, DesktopHotkeyCombo?>.of(globalHotkeyBindings.value);
    if (combo != null) {
      for (final other in GlobalHotkeyAction.values) {
        if (other != action && next[other] == combo) {
          next[other] = null;
        }
      }
    }
    next[action] = combo;
    globalHotkeyBindings.value = next;
    try {
      await setSetting(
        key: _globalHotkeysBindingsKey,
        value: encodeGlobalHotkeys(next),
      );
    } catch (_) {}
    return _syncHotkeysToNative();
  }

  Future<Map<GlobalHotkeyAction, bool>> resetGlobalHotkeyBindings() async {
    final defaults = defaultGlobalHotkeys();
    globalHotkeyBindings.value = defaults;
    try {
      await setSetting(
        key: _globalHotkeysBindingsKey,
        value: encodeGlobalHotkeys(defaults),
      );
    } catch (_) {}
    return _syncHotkeysToNative();
  }

  /// Temporarily unregisters native Win32 global hotkeys while the user is
  /// recording a new key combo inside the Keybinds dialog so existing combos
  /// do not get intercepted by Windows before reaching Flutter.
  Future<void> suspendGlobalHotkeysForCapture(bool suspended) async {
    if (_hotkeysSuspendedForCapture == suspended) return;
    _hotkeysSuspendedForCapture = suspended;
    await _syncHotkeysToNative();
  }

  Future<void> updateSmtcMetadata({
    required String title,
    required String artist,
    String album = '',
    String artworkUrl = '',
    String artworkPath = '',
  }) async {
    await _invoke<void>('updateSmtcMetadata', {
      'title': title,
      'artist': artist,
      'album': album,
      'artworkUrl': artworkUrl,
      'artworkPath': artworkPath,
    });
  }

  Future<void> updateSmtcPlaybackState({
    required bool playing,
    bool stopped = false,
  }) async {
    await _invoke<void>('updateSmtcPlaybackState', {
      'playing': playing,
      'stopped': stopped,
    });
  }

  /// Synchronizes tray tooltip and Windows SMTC metadata/playback state from
  /// the active [MediaItem] and playing flag.
  void syncMediaState({
    MediaItem? item,
    required bool playing,
    bool force = false,
  }) {
    final title = item?.title ?? '';
    final artist = item?.artist ?? '';
    final album = item?.album ?? '';
    var artworkUrl = '';
    var artworkPath = '';
    String? rawFileArtUri;
    final artUri = item?.artUri;
    if (artUri != null) {
      final scheme = artUri.scheme.toLowerCase();
      if (scheme == 'file') {
        // Block UNC file://host/share before touching the filesystem.
        if (artUri.host.isEmpty) {
          rawFileArtUri = artUri.toString();
        }
      } else if (scheme == 'https' || scheme == 'http') {
        artworkUrl = sanitizeRemoteArtUrl(artUri.toString()) ?? '';
      }
    }
    final stopped = !playing && title.isEmpty && artist.isEmpty;
    final effectiveArtKey = rawFileArtUri ?? '';

    final trayChanged = force ||
        title != _lastTitle ||
        artist != _lastArtist ||
        playing != _lastPlaying;
    final metaChanged = force ||
        title != _lastTitle ||
        artist != _lastArtist ||
        album != _lastAlbum ||
        artworkUrl != _lastArtworkUrl ||
        effectiveArtKey != _lastArtworkPath;
    final stateChanged =
        force || playing != _lastPlaying || stopped != _lastStopped;

    _lastTitle = title;
    _lastArtist = artist;
    _lastAlbum = album;
    _lastArtworkUrl = artworkUrl;
    _lastArtworkPath = effectiveArtKey;
    _lastPlaying = playing;
    _lastStopped = stopped;

    if (trayChanged) {
      unawaited(_invoke<void>('updateTrayState', {
        'title': title,
        'artist': artist,
        'playing': playing,
      }));
    }
    if (metaChanged) {
      final metaSeq = ++_smtcMetaSeq;
      if (rawFileArtUri != null) {
        final fileUri = rawFileArtUri;
        unawaited(() async {
          final safePath = await resolveAllowedLocalArtFilePath(fileUri);
          if (metaSeq != _smtcMetaSeq) return;
          await updateSmtcMetadata(
            title: title,
            artist: artist,
            album: album,
            artworkUrl: '',
            artworkPath: safePath ?? '',
          );
        }());
      } else {
        unawaited(updateSmtcMetadata(
          title: title,
          artist: artist,
          album: album,
          artworkUrl: artworkUrl,
          artworkPath: artworkPath,
        ));
      }
    }
    if (stateChanged) {
      unawaited(updateSmtcPlaybackState(
        playing: playing,
        stopped: stopped,
      ));
    }
  }

  Future<void> showMainWindow() async {
    hiddenToTray.value = false;
    await _invoke<void>('showWindow');
  }

  Future<void> quitApp() async {
    try {
      await audio.flushPlaybackState().timeout(const Duration(seconds: 1));
    } catch (_) {}
    await _invoke<void>('quitApp');
  }

  /// Makes Windows end process [pid] when this app ends, however it ends.
  Future<void> tieProcess(int pid) => _invoke<void>('tieProcess', {'pid': pid});

  Future<void> startWindowDrag() async {
    await _invoke<void>('startWindowDrag');
  }

  Future<void> startWindowResize(int htCode) async {
    await _invoke<void>('startWindowResize', {'ht': htCode});
  }

  Future<void> minimizeWindow() async {
    await _invoke<void>('minimizeWindow');
  }

  Future<void> toggleMaximizeWindow() async {
    await _invoke<void>('toggleMaximizeWindow');
  }

  Future<void> closeWindow() async {
    await _invoke<void>('closeWindow');
  }

  /// Updates the native Windows taskbar AppUserModelID/RelaunchCommand and
  /// repairs any stale taskbar/Start Menu/Desktop `.lnk` shortcuts that point
  /// to ephemeral extracted `runtime/v-*` or `ota_update` binaries.
  Future<void> syncTaskbarShortcuts(String launcherPath) async {
    if (launcherPath.trim().isEmpty) return;
    await _invoke<void>('syncTaskbarShortcuts', {
      'launcherPath': launcherPath.trim(),
    });
  }

  void _pushTrayState({bool force = false}) {
    MediaItem? item;
    var playing = false;
    try {
      item = audio.mediaItem.valueOrNull;
      playing = audio.player.playing;
    } catch (_) {
      return;
    }
    syncMediaState(item: item, playing: playing, force: force);
  }

  @visibleForTesting
  Future<dynamic> handleMethodCall(MethodCall call) => _handleMethodCall(call);

  @visibleForTesting
  Future<dynamic> debugHandleMethodCall(MethodCall call) =>
      _handleMethodCall(call);

  Future<dynamic> _handleMethodCall(MethodCall call) async {
    switch (call.method) {
      case 'onMediaAction':
        final action = switch (call.arguments) {
          final String s => s,
          final Map m => m['action'] as String?,
          _ => null,
        };
        if (action != null) {
          await _handleMediaAction(action);
        }
        return null;
      case 'onTrayShow':
        hiddenToTray.value = false;
        windowMinimized.value = false;
        windowFocused.value = true;
        markUserActivity();
        _pushTrayState(force: true);
        if (!_isWidgetTest) {
          configureArtCache();
        }
        _scheduleForegroundRepaint();
        try {
          FocusManager.instance.primaryFocus?.requestFocus();
        } catch (_) {}
        return null;
      case 'onHiddenToTray':
        hiddenToTray.value = true;
        windowFocused.value = false;
        _cancelIdleTimer();
        _setSkiaCacheBytes(8 * 1024 * 1024);
        try {
          unawaited(audio.flushPlaybackState().catchError((_) {}));
        } catch (_) {}
        return null;
      case 'onWindowStateChanged':
        if (call.arguments case final Map m) {
          _applyWindowStateMap(m);
        }
        return null;
      default:
        return null;
    }
  }

  Future<void> _handleMediaAction(String action) async {
    final hook = onMediaActionHook;
    if (hook != null) {
      try {
        final handled = await hook(action);
        if (handled) return;
      } catch (_) {}
    }
    try {
      switch (action) {
        case 'playPause':
          if (audio.player.playing) {
            await audio.pause();
          } else {
            await audio.play();
          }
        case 'play':
          await audio.play();
        case 'pause':
          await audio.pause();
        case 'next':
        case 'nextTrack':
          await audio.skipToNext();
        case 'previous':
        case 'prevTrack':
          await audio.skipToPrevious();
        case 'stop':
          await audio.stop();
        case 'volumeUp':
          final nextUp = (audio.masterVolume.value + 0.05).clamp(0.0, 1.0);
          await audio.setMasterVolume(nextUp);
        case 'volumeDown':
          final nextDown = (audio.masterVolume.value - 0.05).clamp(0.0, 1.0);
          await audio.setMasterVolume(nextDown);
        case 'mute':
          await audio.toggleMute();
        case 'likeTrack':
          final cur = audio.current;
          if (cur != null) {
            await toggleTrackFavoriteWithWave(cur);
            favoritesVersion.value++;
          }
      }
    } catch (_) {}
  }

  @visibleForTesting
  void debugResetWindowState() {
    _cancelIdleTimer();
    _lastActivityMs = 0;
    hiddenToTray.value = false;
    windowMinimized.value = false;
    windowMaximized.value = false;
    windowFocused.value = true;
    userIdle.value = false;
  }

  @visibleForTesting
  Future<void> resetForTest() async {
    await _mediaSub?.cancel();
    await _playingSub?.cancel();
    _mediaSub = null;
    _playingSub = null;
    _inited = false;
    _hotkeysSuspendedForCapture = false;
    _lastTitle = null;
    _lastArtist = null;
    _lastAlbum = null;
    _lastArtworkUrl = null;
    _lastArtworkPath = null;
    _lastPlaying = null;
    _lastStopped = null;
    onMediaActionHook = null;
    closeToTray.value = true;
    globalHotkeys.value = true;
    globalHotkeyBindings.value = defaultGlobalHotkeys();
    globalHotkeyStatus.value = const {};
    miniPlayer.value = false;
    openAtLogin.value = false;
    appLang.removeListener(_syncLabels);
    debugResetWindowState();
    _channel.setMethodCallHandler(null);
  }
}
